import SwiftUI

// MARK: - Settings View

struct SettingsView: View {
    @EnvironmentObject var session: SessionManager
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            Form {
                // Quality Mode
                Section("Stem-Trennung") {
                    Picker("Qualität", selection: $session.qualityMode) {
                        Text("Standard").tag("standard")
                        Text("Hoch").tag("high")
                        Text("Maximum").tag("max")
                    }
                    .pickerStyle(.segmented)

                    Text(qualityDescription)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                }

                // BPM Override
                Section("Tempo") {
                    HStack {
                        Text("BPM")
                            .foregroundColor(Theme.textPrimary)
                        Spacer()
                        Text("\(Int(session.detectedBPM))")
                            .font(.system(size: 15, design: .monospaced))
                            .foregroundColor(Theme.primary)
                    }

                    Slider(
                        value: Binding(
                            get: { session.detectedBPM },
                            set: { session.setBPM($0) }
                        ),
                        in: 40...300,
                        step: 1
                    )
                    .tint(Theme.primary)

                    Toggle("Metronom", isOn: Binding(
                        get: { session.metronomeEnabled },
                        set: { _ in session.toggleMetronome() }
                    ))
                }

                // Pitch / Key Transposition
                Section("Tonhöhe") {
                    HStack {
                        Text("Transposition")
                        Spacer()
                        Text("\(session.pitchSemitones > 0 ? "+" : "")\(session.pitchSemitones) Halbtöne")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(Theme.primary)
                    }

                    Stepper(
                        value: Binding(
                            get: { session.pitchSemitones },
                            set: { session.setPitchSemitones($0) }
                        ),
                        in: -12...12
                    ) {
                        HStack {
                            Text("Key: \(session.detectedKey) \(session.detectedMode)")
                                .font(.system(size: 13))
                                .foregroundColor(Theme.textPrimary)
                        }
                    }

                    if session.pitchShiftProgress > 0 {
                        ProgressView(value: session.pitchShiftProgress, total: 1.0)
                            .tint(Theme.primary)
                    }
                }

                // Cache Management
                Section("Cache") {
                    Button(role: .destructive) {
                        session.clearStemCache()
                    } label: {
                        HStack {
                            Image(systemName: "trash")
                            Text("Stem-Cache für aktuellen Song löschen")
                        }
                    }
                    .disabled(session.currentSong == nil)

                    Button(role: .destructive) {
                        session.clearAllStemCaches()
                    } label: {
                        HStack {
                            Image(systemName: "trash.fill")
                            Text("Alle Stem-Caches löschen")
                        }
                    }

                    Text("Nach dem Löschen werden Stems beim nächsten Laden neu getrennt.")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textSecondary)
                }

                // Info
                Section("Info") {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text("v8.0")
                            .foregroundColor(Theme.textSecondary)
                    }
                    HStack {
                        Text("Engine")
                        Spacer()
                        Text("AVAudioEngine + Spectral v8")
                            .foregroundColor(Theme.textSecondary)
                            .font(.system(size: 12))
                    }
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }

    private var qualityDescription: String {
        switch session.qualityMode {
        case "high": return "Höhere Qualität, längere Verarbeitung"
        case "max": return "Maximale Qualität, deutlich längere Verarbeitung"
        default: return "Schnelle Verarbeitung, gute Qualität"
        }
    }
}
