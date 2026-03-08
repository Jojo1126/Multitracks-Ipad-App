import SwiftUI
import Combine
import AVFoundation
import CryptoKit

// MARK: - Session Manager (Main App State)
//
// v4 FIXES (Juli 2025):
// - Stem-Steuerung korrigiert: Verwendet jetzt einheitliche Namen
// - Debug-Logging hinzugefügt
// - Thread-sichere Kommunikation mit AudioEngine

@MainActor
class SessionManager: ObservableObject {
    // MARK: - Published State

    @Published var songs: [Song] = []
    @Published var currentSong: Song?

    @Published var isPlaying: Bool = false
    @Published var currentPosition: Double = 0
    @Published var duration: Double = 0

    @Published var detectedBPM: Double = 120.0
    @Published var detectedKey: String = "--"
    @Published var detectedMode: String = ""
    @Published var pitchSemitones: Int = 0
    @Published var metronomeEnabled: Bool = false

    @Published var stems: [Stem] = []

    @Published var waveformSamples: [Float] = []

    @Published var isAnalyzing: Bool = false
    @Published var isLoading: Bool = false
    @Published var statusMessage: String = "Bereit"
    @Published var pitchShiftProgress: Double = 0
    @Published var separationProgress: Double = 0
    @Published var estimatedTimeRemaining: TimeInterval = 0  // Sekunden
    @Published var separationPhase: String = ""  // Aktuelle Phase
    
    // Für Zeitberechnung
    private var separationStartTime: Date?
    private var lastProgressUpdate: Date?
    private var lastProgress: Double = 0
    private var progressRate: Double = 0  // Progress pro Sekunde

    @Published var qualityMode: String = "standard"

    @Published var setlistManager = SetlistManager()
    @Published var currentSetlistID: UUID?
    @Published var currentSetlistSongIDs: [UUID] = []
    
    // Debug logs für Web-Dashboard
    @Published var debugLogs: [String] = []
    private let maxLogEntries = 500

    // MARK: - Sub-systems
    let audioEngine = AudioEngine()
    let bpmDetector = BPMDetector()
    let keyDetector = KeyDetector()
    let metronome = Metronome()
    let stemSeparator = StemSeparator()

    private var positionTimer: Timer?

    private var uploadsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("uploads")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var exportsDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("exports")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        loadSongLibrary()
        setupAudioEngineLogging()
        log("SessionManager initialisiert")
    }
    
    private func setupAudioEngineLogging() {
        audioEngine.onLog = { [weak self] message in
            Task { @MainActor in
                self?.addLog(message)
            }
        }
    }
    
    private func log(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let logMessage = "[Session \(timestamp)] \(message)"
        print(logMessage)
        addLog(logMessage)
    }
    
    private func addLog(_ message: String) {
        debugLogs.append(message)
        if debugLogs.count > maxLogEntries {
            debugLogs.removeFirst(debugLogs.count - maxLogEntries)
        }
        
        // Sende an Remote-Logger
        CrashReporter.shared.log(type: "debug", message: message)
    }

    private func computeFileHash(url: URL) -> String {
        var sha = SHA256()
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        sha.update(data: Data(String(fileSize).utf8))
        if let handle = try? FileHandle(forReadingFrom: url) {
            let chunk = handle.readData(ofLength: 65536)
            sha.update(data: chunk)
            handle.closeFile()
        }
        let digest = sha.finalize()
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Song Import

    func importAudioFile(url: URL) {
        isLoading = true
        statusMessage = "Importiere..."
        log("Importiere: \(url.lastPathComponent)")

        Task {
            do {
                let destURL = uploadsDir.appendingPathComponent(url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: destURL.path) {
                    try FileManager.default.copyItem(at: url, to: destURL)
                }

                let stemDirName = computeFileHash(url: destURL)
                let stemDir = exportsDir.appendingPathComponent(stemDirName)
                try? FileManager.default.createDirectory(at: stemDir, withIntermediateDirectories: true)

                var song = Song(
                    name: url.deletingPathExtension().lastPathComponent,
                    originalFileName: url.lastPathComponent,
                    stemDirectoryName: stemDirName
                )

                // BPM + Key detection PARALLEL
                async let bpmTask = bpmDetector.detect(url: destURL)
                async let keyTask = keyDetector.detect(url: destURL)
                let (bpmResult, keyResult) = await (bpmTask, keyTask)

                song.bpm = bpmResult.bpm
                song.detectedKey = keyResult.key
                song.detectedMode = keyResult.mode
                song.keyDisplay = "\(keyResult.key) \(keyResult.mode)"

                songs.append(song)
                saveSongLibrary()

                currentSong = song
                detectedBPM = song.bpm ?? 120.0
                detectedKey = song.detectedKey ?? "--"
                detectedMode = song.detectedMode ?? ""

                isLoading = false
                log("Import abgeschlossen: \(song.name)")
                await autoSeparateAndLoad(song: song)
            } catch {
                statusMessage = "Import fehlgeschlagen: \(error.localizedDescription)"
                log("Import Fehler: \(error.localizedDescription)")
                isLoading = false
            }
        }
    }

    func clearStemCache(for song: Song? = nil) {
        let target = song ?? currentSong
        guard let s = target else { return }
        let outputDir = exportsDir.appendingPathComponent(s.stemDirectoryName)
        try? FileManager.default.removeItem(at: outputDir)
        statusMessage = "Stem-Cache gelöscht für \(s.name)"
        log("Stem-Cache gelöscht: \(s.name)")
    }

    func clearAllStemCaches() {
        try? FileManager.default.removeItem(at: exportsDir)
        try? FileManager.default.createDirectory(at: exportsDir, withIntermediateDirectories: true)
        statusMessage = "Alle Stem-Caches gelöscht"
        log("Alle Stem-Caches gelöscht")
    }

    private func autoSeparateAndLoad(song: Song) async {
        let originalURL = uploadsDir.appendingPathComponent(song.originalFileName)
        let outputDir = exportsDir.appendingPathComponent(song.stemDirectoryName)

        let existingStems = (try? FileManager.default.contentsOfDirectory(at: outputDir, includingPropertiesForKeys: nil))?.filter {
            ["wav", "mp3", "flac", "m4a"].contains($0.pathExtension.lowercased())
        } ?? []

        if existingStems.count > 1 {
            log("Lade \(existingStems.count) existierende Stems")
            loadStemFiles(song: song, stemFiles: existingStems)
            return
        }

        // Ermittle Song-Dauer für initiale Schätzung
        var initialEstimate: TimeInterval = 60  // Default 1 Minute
        if let audioFile = try? AVAudioFile(forReading: originalURL) {
            let songDuration = Double(audioFile.length) / audioFile.processingFormat.sampleRate
            // Grobe Schätzung: ~15 Sekunden pro Minute Song bei voller Qualität
            initialEstimate = songDuration * 0.25
            log("Song-Dauer: \(Int(songDuration))s, geschätzte Trennzeit: \(Int(initialEstimate))s")
        }

        isAnalyzing = true
        separationProgress = 0
        estimatedTimeRemaining = initialEstimate
        separationPhase = "Initialisiere..."
        lastProgress = 0
        progressRate = 0
        separationStartTime = Date()
        lastProgressUpdate = Date()
        statusMessage = "Stems werden getrennt..."
        log("Starte Stem-Trennung für \(song.name)")

        let success = await stemSeparator.separate(
            audioURL: originalURL,
            outputDir: outputDir,
            quality: qualityMode
        ) { [weak self] progress, message in
            Task { @MainActor in
                guard let self = self else { return }
                
                let now = Date()
                self.separationProgress = progress
                self.statusMessage = message
                self.separationPhase = self.extractPhase(from: message)
                
                // Berechne Progress-Rate
                if let lastUpdate = self.lastProgressUpdate, progress > self.lastProgress {
                    let elapsed = now.timeIntervalSince(lastUpdate)
                    if elapsed > 0.5 {  // Mindestens 0.5s zwischen Updates
                        let newRate = (progress - self.lastProgress) / elapsed
                        // Glättung: 70% alter Wert, 30% neuer Wert
                        if self.progressRate > 0 {
                            self.progressRate = self.progressRate * 0.7 + newRate * 0.3
                        } else {
                            self.progressRate = newRate
                        }
                        self.lastProgress = progress
                        self.lastProgressUpdate = now
                    }
                }
                
                // Berechne geschätzte Restzeit
                if progress > 0.02, self.progressRate > 0 {
                    let remaining = 1.0 - progress
                    self.estimatedTimeRemaining = max(1, remaining / self.progressRate)
                }
            }
        }

        if success {
            let stemFiles = (try? FileManager.default.contentsOfDirectory(at: outputDir, includingPropertiesForKeys: nil))?.filter {
                ["wav", "mp3", "flac", "m4a"].contains($0.pathExtension.lowercased())
            } ?? []

            if stemFiles.count > 1 {
                log("Stem-Trennung erfolgreich: \(stemFiles.count) Stems")
                loadStemFiles(song: song, stemFiles: stemFiles)
            } else {
                log("Keine Stems erzeugt, lade Original")
                loadOriginalAsStem(song: song)
            }
        } else {
            statusMessage = "Trennung fehlgeschlagen"
            log("Stem-Trennung fehlgeschlagen")
            loadOriginalAsStem(song: song)
        }

        isAnalyzing = false
        separationProgress = 0
        estimatedTimeRemaining = 0
        separationPhase = ""
        lastProgress = 0
        progressRate = 0
        separationStartTime = nil
    }
    
    /// Extrahiert die aktuelle Phase aus der Status-Message
    private func extractPhase(from message: String) -> String {
        if message.contains("Analyse") || message.contains("Detect") {
            return "Analyse"
        } else if message.contains("FFT") || message.contains("Spektr") {
            return "FFT"
        } else if message.contains("Mask") || message.contains("Wiener") {
            return "Maskierung"
        } else if message.contains("Schreib") || message.contains("Export") || message.contains("WAV") {
            return "Export"
        } else if message.contains("Lade") || message.contains("Load") {
            return "Laden"
        }
        return ""
    }

    private func loadStemFiles(song: Song, stemFiles: [URL]) {
        audioEngine.clearStems()
        waveformSamples = []

        var loadedStems: [Stem] = []
        var stemInfos: [(name: String, url: URL)] = []

        log("Lade Stem-Dateien:")
        for file in stemFiles {
            let stemName = file.deletingPathExtension().lastPathComponent
            let category = StemCategory.fromFileName(stemName)
            
            // WICHTIG: Verwende den Dateinamen (ohne Extension) als Key
            // Das ist konsistent mit wie StemSeparator die Dateien benennt
            let stemKey = stemName
            
            let stem = Stem(
                category: category,
                displayName: stemKey,  // Verwendet Dateinamen als Key
                fileName: file.lastPathComponent
            )
            loadedStems.append(stem)
            stemInfos.append((name: stemKey, url: file))  // Gleicher Key!
            
            log("  - \(file.lastPathComponent) -> Key: '\(stemKey)' (Kategorie: \(category.displayName))")
        }

        audioEngine.loadStemsBatch(stemInfos: stemInfos) { [weak self] progress, message in
            Task { @MainActor in
                self?.statusMessage = message
            }
        }

        stems = loadedStems
        duration = audioEngine.getDuration()
        waveformSamples = audioEngine.waveformSamples
        currentPosition = 0
        statusMessage = "\(song.name) — \(loadedStems.count) Stems"
        
        log("Stems geladen: \(loadedStems.map { $0.displayName })")
        logAudioEngineState()
    }
    
    private func logAudioEngineState() {
        let info = audioEngine.getDebugInfo()
        log("AudioEngine Status: \(info)")
    }

    private func loadOriginalAsStem(song: Song) {
        let originalURL = uploadsDir.appendingPathComponent(song.originalFileName)
        audioEngine.clearStems()
        waveformSamples = []

        let stem = Stem(
            category: .other,
            displayName: song.name,
            fileName: song.originalFileName
        )
        stems = [stem]
        audioEngine.loadStem(name: stem.displayName, url: originalURL)
        duration = audioEngine.getDuration()
        waveformSamples = audioEngine.waveformSamples
        currentPosition = 0
        statusMessage = song.name
        log("Original als Stem geladen: \(song.name)")
    }

    // MARK: - Load Song

    func loadSong(_ song: Song) {
        stop()
        audioEngine.clearStems()
        waveformSamples = []

        currentSong = song
        detectedBPM = song.bpm ?? 120.0
        detectedKey = song.detectedKey ?? "--"
        detectedMode = song.detectedMode ?? ""
        pitchSemitones = song.pitchSemitones

        statusMessage = "Lade \(song.name)..."
        isLoading = true
        log("Lade Song: \(song.name)")

        Task {
            let stemDir = exportsDir.appendingPathComponent(song.stemDirectoryName)
            let stemFiles = (try? FileManager.default.contentsOfDirectory(at: stemDir, includingPropertiesForKeys: nil))?.filter {
                ["wav", "mp3", "flac", "m4a"].contains($0.pathExtension.lowercased())
            } ?? []

            isLoading = false

            if stemFiles.count > 1 {
                loadStemFiles(song: song, stemFiles: stemFiles)
            } else {
                await autoSeparateAndLoad(song: song)
            }
        }
    }

    // MARK: - Transport Controls

    func play() {
        log("Play")
        audioEngine.play()
        isPlaying = true
        startPositionTimer()

        if metronomeEnabled {
            metronome.setBPM(detectedBPM)
            metronome.start()
        }
    }

    func pause() {
        log("Pause")
        audioEngine.pause()
        isPlaying = false
        stopPositionTimer()
        metronome.stop()
    }

    func stop() {
        log("Stop")
        audioEngine.stop()
        isPlaying = false
        currentPosition = 0
        stopPositionTimer()
        metronome.stop()
    }

    func seek(to position: Double) {
        audioEngine.seek(to: position)
        currentPosition = position
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    // MARK: - Stem Controls (KORRIGIERT)

    func setStemVolume(_ stem: Stem, volume: Float) {
        guard let idx = stems.firstIndex(where: { $0.id == stem.id }) else {
            log("⚠️ setStemVolume: Stem nicht gefunden: \(stem.id)")
            return
        }
        
        stems[idx].volume = volume
        
        // WICHTIG: Verwende displayName als Key (muss mit AudioEngine übereinstimmen)
        let stemKey = stems[idx].displayName
        log("setStemVolume: '\(stemKey)' -> \(volume)")
        audioEngine.setStemVolume(name: stemKey, volume: volume)
    }

    func toggleStemMute(_ stem: Stem) {
        guard let idx = stems.firstIndex(where: { $0.id == stem.id }) else {
            log("⚠️ toggleStemMute: Stem nicht gefunden: \(stem.id)")
            return
        }
        
        stems[idx].isMuted.toggle()
        
        let stemKey = stems[idx].displayName
        let newMuteState = stems[idx].isMuted
        log("toggleStemMute: '\(stemKey)' -> \(newMuteState)")
        audioEngine.setStemMute(name: stemKey, muted: newMuteState)
    }

    func toggleStemSolo(_ stem: Stem) {
        guard let idx = stems.firstIndex(where: { $0.id == stem.id }) else {
            log("⚠️ toggleStemSolo: Stem nicht gefunden: \(stem.id)")
            return
        }
        
        stems[idx].isSoloed.toggle()
        
        let stemKey = stems[idx].displayName
        let newSoloState = stems[idx].isSoloed
        log("toggleStemSolo: '\(stemKey)' -> \(newSoloState)")
        audioEngine.setStemSolo(name: stemKey, soloed: newSoloState)
    }

    // MARK: - Pitch / Key Transposition

    func setPitchSemitones(_ semitones: Int) {
        let clamped = max(-12, min(12, semitones))
        pitchSemitones = clamped
        pitchShiftProgress = 0
        log("Pitch Shift: \(clamped) Halbtöne")

        Task {
            await audioEngine.pitchShiftAllStems(semitones: clamped) { [weak self] current, total in
                Task { @MainActor in
                    self?.pitchShiftProgress = Double(current) / Double(total)
                }
            }

            if let song = currentSong {
                let transposedKey = keyDetector.transpose(
                    key: song.detectedKey ?? "C",
                    mode: song.detectedMode ?? "Major",
                    semitones: clamped
                )
                detectedKey = transposedKey.key
                statusMessage = "\(song.name) [\(clamped > 0 ? "+" : "")\(clamped) Halbtöne]"
            }

            pitchShiftProgress = 0
        }
    }

    // MARK: - Metronome

    func toggleMetronome() {
        metronomeEnabled.toggle()
        if metronomeEnabled && isPlaying {
            metronome.setBPM(detectedBPM)
            metronome.start()
        } else {
            metronome.stop()
        }
    }

    func setBPM(_ bpm: Double) {
        detectedBPM = max(20, min(300, bpm))
        metronome.setBPM(detectedBPM)
    }

    // MARK: - Stem Separation (manual trigger)

    func separateStems() {
        guard let song = currentSong else { return }

        Task {
            await autoSeparateAndLoad(song: song)
        }
    }

    // MARK: - Setlist Management

    func loadSetlist(_ setlist: Setlist) {
        currentSetlistID = setlist.id
        currentSetlistSongIDs = setlist.entries.map { $0.id }
    }

    func addCurrentSongToSetlist(_ setlistID: UUID) {
        guard let song = currentSong else { return }
        let entry = SetlistSongEntry(from: song, stemCount: stems.count)
        setlistManager.addSong(entry, to: setlistID)
        if currentSetlistID == setlistID {
            currentSetlistSongIDs = setlistManager.setlists.first(where: { $0.id == setlistID })?.entries.map { $0.id } ?? []
        }
        log("Song zur Setlist hinzugefügt: \(song.name)")
    }
    
    /// NEUE FUNKTION: Song aus Setlist entfernen
    func removeSongFromSetlist(entryID: UUID, setlistID: UUID) {
        setlistManager.removeSong(entryID: entryID, from: setlistID)
        
        // Aktualisiere lokale IDs
        if currentSetlistID == setlistID {
            currentSetlistSongIDs = setlistManager.setlists.first(where: { $0.id == setlistID })?.entries.map { $0.id } ?? []
        }
        log("Song aus Setlist entfernt: \(entryID)")
    }

    @discardableResult
    func nextSetlistSong() -> Bool {
        guard let setlistID = currentSetlistID,
              let setlist = setlistManager.setlists.first(where: { $0.id == setlistID }),
              let currentID = currentSong?.id,
              let currentIndex = setlist.entries.firstIndex(where: { $0.id == currentID }),
              currentIndex + 1 < setlist.entries.count else { return false }

        let nextEntry = setlist.entries[currentIndex + 1]
        if let song = songs.first(where: { $0.id == nextEntry.id }) {
            loadSong(song)
            return true
        }
        loadSongFromEntry(nextEntry)
        return true
    }

    @discardableResult
    func previousSetlistSong() -> Bool {
        guard let setlistID = currentSetlistID,
              let setlist = setlistManager.setlists.first(where: { $0.id == setlistID }),
              let currentID = currentSong?.id,
              let currentIndex = setlist.entries.firstIndex(where: { $0.id == currentID }),
              currentIndex > 0 else { return false }

        let prevEntry = setlist.entries[currentIndex - 1]
        if let song = songs.first(where: { $0.id == prevEntry.id }) {
            loadSong(song)
            return true
        }
        loadSongFromEntry(prevEntry)
        return true
    }

    private func loadSongFromEntry(_ entry: SetlistSongEntry) {
        let song = Song(
            name: entry.name,
            originalFileName: entry.originalFileName,
            stemDirectoryName: entry.stemDirectoryName
        )
        var mutableSong = song
        mutableSong.bpm = entry.bpm
        mutableSong.detectedKey = entry.detectedKey
        mutableSong.detectedMode = entry.detectedMode
        mutableSong.pitchSemitones = entry.pitchSemitones
        loadSong(mutableSong)
    }

    var currentSetlistIndex: Int {
        guard let setlistID = currentSetlistID,
              let setlist = setlistManager.setlists.first(where: { $0.id == setlistID }),
              let currentID = currentSong?.id else { return -1 }
        return setlist.entries.firstIndex(where: { $0.id == currentID }) ?? -1
    }

    var currentSetlistCount: Int {
        guard let setlistID = currentSetlistID,
              let setlist = setlistManager.setlists.first(where: { $0.id == setlistID }) else { return 0 }
        return setlist.entries.count
    }

    // MARK: - Position Timer

    private func startPositionTimer() {
        stopPositionTimer()
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isPlaying else { return }
                self.currentPosition = self.audioEngine.getPosition()
                if self.currentPosition >= self.duration {
                    self.stop()
                }
            }
        }
    }

    private func stopPositionTimer() {
        positionTimer?.invalidate()
        positionTimer = nil
    }

    // MARK: - Persistence

    private var songLibraryURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("song_library.json")
    }

    private func saveSongLibrary() {
        if let data = try? JSONEncoder().encode(songs) {
            try? data.write(to: songLibraryURL)
        }
    }

    private func loadSongLibrary() {
        guard let data = try? Data(contentsOf: songLibraryURL),
              let loaded = try? JSONDecoder().decode([Song].self, from: data) else { return }
        songs = loaded
    }
}
