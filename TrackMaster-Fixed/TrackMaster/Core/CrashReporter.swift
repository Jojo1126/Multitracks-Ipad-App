import Foundation
import UIKit

// MARK: - Crash Reporter
// Sends logs, crashes, and memory warnings to the backend
//
// v2 FIXES (Juli 2025):
// - Konfigurierbare Backend-URL
// - Verbesserte Fehlerbehandlung
// - Unterstützung für Debug-Logs

class CrashReporter {
    static let shared = CrashReporter()

    // WICHTIG: Diese URL auf dein Backend setzen!
    // Format: https://deine-domain.com/api/logs
    private var endpoint: String = "" {
        didSet {
            print("[CrashReporter] Endpoint gesetzt: \(endpoint)")
        }
    }
    
    private var apiKey: String = ""

    private let deviceID: String
    private var logBuffer: [[String: Any]] = []
    private let bufferLock = NSLock()
    private var flushTimer: Timer?
    private var isConfigured = false

    private init() {
        deviceID = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        setupCrashHandling()
        setupMemoryWarning()
        startFlushTimer()
        
        // Versuche Konfiguration aus UserDefaults zu laden
        loadConfiguration()
    }
    
    // MARK: - Configuration
    
    /// Konfiguriere den CrashReporter mit Backend-URL und API-Key
    func configure(endpoint: String, apiKey: String = "") {
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.isConfigured = true
        
        // Speichere Konfiguration
        UserDefaults.standard.set(endpoint, forKey: "CrashReporter.endpoint")
        UserDefaults.standard.set(apiKey, forKey: "CrashReporter.apiKey")
        
        log(type: "log", message: "CrashReporter konfiguriert für \(endpoint)")
    }
    
    private func loadConfiguration() {
        if let savedEndpoint = UserDefaults.standard.string(forKey: "CrashReporter.endpoint"),
           !savedEndpoint.isEmpty {
            self.endpoint = savedEndpoint
            self.apiKey = UserDefaults.standard.string(forKey: "CrashReporter.apiKey") ?? ""
            self.isConfigured = true
        }
    }

    // MARK: - Public API

    func log(type: String = "log", message: String, metadata: [String: Any]? = nil) {
        let entry = buildEntry(type: type, message: message, stackTrace: nil, metadata: metadata)
        bufferLock.lock()
        logBuffer.append(entry)
        bufferLock.unlock()

        // Bei Crashes sofort senden
        if type == "crash" || type == "error" {
            flush()
        }
    }

    func logError(_ error: Error, context: String? = nil) {
        let msg = context != nil ? "\(context!): \(error.localizedDescription)" : error.localizedDescription
        log(type: "error", message: msg, metadata: ["errorDomain": String(describing: error)])
    }

    func logMemoryUsage(context: String = "") {
        let mb = currentMemoryMB()
        log(type: "log", message: "RAM: \(String(format: "%.1f", mb)) MB \(context)",
            metadata: ["memory_mb": mb])
    }

    // MARK: - Crash Handling

    private func setupCrashHandling() {
        NSSetUncaughtExceptionHandler { exception in
            let trace = exception.callStackSymbols.joined(separator: "\n")
            CrashReporter.shared.sendSync(
                type: "crash",
                message: "Uncaught Exception: \(exception.name.rawValue) — \(exception.reason ?? "")",
                stackTrace: trace
            )
        }

        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGTRAP] {
            signal(sig) { sigNum in
                let trace = Thread.callStackSymbols.joined(separator: "\n")
                CrashReporter.shared.sendSync(
                    type: "crash",
                    message: "Signal \(sigNum) empfangen",
                    stackTrace: trace
                )
                signal(sigNum, SIG_DFL)
                raise(sigNum)
            }
        }
    }

    private func setupMemoryWarning() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            let mb = self?.currentMemoryMB() ?? 0
            self?.log(type: "memory_warning",
                      message: "Memory Warning bei \(String(format: "%.0f", mb)) MB",
                      metadata: ["memory_mb": mb])
            self?.flush()
        }
    }

    // MARK: - Flush Timer

    private func startFlushTimer() {
        DispatchQueue.main.async { [weak self] in
            self?.flushTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
                self?.flush()
            }
        }
    }

    func flush() {
        guard isConfigured, !endpoint.isEmpty else {
            // Nicht konfiguriert - nur lokal loggen
            return
        }
        
        bufferLock.lock()
        let entries = logBuffer
        logBuffer = []
        bufferLock.unlock()

        guard !entries.isEmpty else { return }
        sendBatch(entries)
    }

    // MARK: - Networking

    private func sendBatch(_ entries: [[String: Any]]) {
        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue(apiKey, forHTTPHeaderField: "apikey")
        }
        
        request.timeoutInterval = 10

        guard let body = try? JSONSerialization.data(withJSONObject: entries) else { return }
        request.httpBody = body

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                print("[CrashReporter] Send failed: \(error.localizedDescription)")
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                print("[CrashReporter] Server returned \(http.statusCode)")
            }
        }.resume()
    }

    private func sendSync(type: String, message: String, stackTrace: String?) {
        guard isConfigured, !endpoint.isEmpty else { return }
        
        let entry = buildEntry(type: type, message: message, stackTrace: stackTrace, metadata: nil)
        guard let url = URL(string: endpoint),
              let body = try? JSONSerialization.data(withJSONObject: [entry]) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        
        request.timeoutInterval = 5
        request.httpBody = body

        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, _, _ in
            semaphore.signal()
        }.resume()
        _ = semaphore.wait(timeout: .now() + 3)
    }

    // MARK: - Helpers

    private func buildEntry(type: String, message: String, stackTrace: String?, metadata: [String: Any]?) -> [String: Any] {
        var entry: [String: Any] = [
            "device_id": deviceID,
            "device_model": modelName(),
            "os_version": UIDevice.current.systemVersion,
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "log_type": type,
            "message": message,
            "memory_usage_mb": currentMemoryMB(),
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]
        if let st = stackTrace { entry["stack_trace"] = st }
        if let md = metadata, let jsonData = try? JSONSerialization.data(withJSONObject: md),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            entry["metadata"] = jsonStr
        }
        return entry
    }

    private func currentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.resident_size) / (1024 * 1024) : 0
    }

    private func modelName() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? "unknown"
            }
        }
    }
}
