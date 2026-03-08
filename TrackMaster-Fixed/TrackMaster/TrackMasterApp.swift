import SwiftUI

@main
struct TrackMasterApp: App {
    @StateObject private var session = SessionManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
                .preferredColorScheme(.dark)
                .onAppear {
                    // CrashReporter konfigurieren - URL anpassen!
                    // WICHTIG: Diese URL durch deine eigene Backend-URL ersetzen
                    CrashReporter.shared.configure(
                        endpoint: "https://music-stem-manager.preview.emergentagent.com/api/logs"
                    )
                }
        }
    }
}
