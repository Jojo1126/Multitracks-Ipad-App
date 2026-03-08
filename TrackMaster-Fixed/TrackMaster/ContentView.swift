import SwiftUI

// MARK: - Content View (Main Layout — Reference-style with side panels)
// 
// v2 FIXES (Juli 2025):
// - Song aus Setlist löschen (Swipe-to-delete)
// - Verbesserte Play-Funktion
// - RAM-Anzeige im Status

struct ContentView: View {
    @EnvironmentObject var session: SessionManager
    @State private var showFileImporter = false
    @State private var showSettings = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                // Top bar
                TopBarView(
                    showFileImporter: $showFileImporter,
                    showSettings: $showSettings
                )

                // Main content area
                HStack(spacing: 0) {
                    // === LEFT: Waveform + Stem Grid ===
                    VStack(spacing: 4) {
                        // Waveform display
                        WaveformView()
                            .frame(height: 140)
                            .padding(.horizontal, 6)
                            .padding(.top, 4)

                        // Stem grid (2 rows)
                        StemGridView()
                            .padding(.horizontal, 6)
                            .padding(.bottom, 6)
                    }

                    // === RIGHT: Setlist + Key Selector ===
                    VStack(spacing: 0) {
                        // Setlist panel
                        SetlistSidePanel()
                            .frame(maxHeight: .infinity)

                        // Divider
                        Rectangle()
                            .fill(Color(hex: 0x2A2A2E))
                            .frame(height: 1)

                        // Key quick-select grid
                        KeySelectorPanel()
                    }
                    .frame(width: 280)
                    .background(Color(hex: 0x111113))
                }
            }
            .background(Theme.background)

            // Progress overlay during separation
            if session.isAnalyzing {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()

                VStack(spacing: 16) {
                    ProgressView(value: session.separationProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(Theme.primary)
                        .frame(width: 300)

                    Text(session.statusMessage)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                    
                    // Phase-Anzeige
                    if !session.separationPhase.isEmpty {
                        Text(session.separationPhase)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Theme.primary.opacity(0.7))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Theme.primary.opacity(0.15))
                            )
                    }

                    HStack(spacing: 20) {
                        Text("\(Int(session.separationProgress * 100))%")
                            .font(.custom("Courier", size: 24).bold())
                            .foregroundColor(Theme.primary)
                        
                        // Zeitanzeige - immer sichtbar wenn > 0
                        if session.estimatedTimeRemaining > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.system(size: 14))
                                Text("~\(formatTimeRemaining(session.estimatedTimeRemaining))")
                                    .font(.custom("Courier", size: 18))
                            }
                            .foregroundColor(Theme.textSecondary)
                        }
                    }
                }
                .padding(32)
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color(hex: 0x1C1C20))
                        .shadow(color: .black.opacity(0.5), radius: 20)
                )
            }
        }
        .audioFileImporter(isPresented: $showFileImporter) { url in
            session.importAudioFile(url: url)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(session)
        }
        .edgesIgnoringSafeArea(.bottom)
    }
    
    /// Formatiert Sekunden in lesbare Zeit (z.B. "1:30" oder "45s")
    private func formatTimeRemaining(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return "\(Int(seconds))s"
        } else {
            let mins = Int(seconds) / 60
            let secs = Int(seconds) % 60
            return "\(mins):\(String(format: "%02d", secs))"
        }
    }
}

// MARK: - Setlist Side Panel (with create/add/DELETE functionality)

struct SetlistSidePanel: View {
    @EnvironmentObject var session: SessionManager
    @State private var showingNewSetlistAlert = false
    @State private var newSetlistName = ""
    @State private var showingSetlistPicker = false
    @State private var showingDeleteConfirm = false
    @State private var songToDelete: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header with buttons
            HStack {
                Text("Setlist")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Theme.textSecondary)
                    .textCase(.uppercase)
                    .tracking(1)
                
                Spacer()
                
                // Add current song to setlist
                if session.currentSong != nil {
                    Button {
                        if let setlistID = session.currentSetlistID {
                            session.addCurrentSongToSetlist(setlistID)
                        } else if let firstSetlist = session.setlistManager.setlists.first {
                            session.addCurrentSongToSetlist(firstSetlist.id)
                        }
                    } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.primary)
                    }
                    .buttonStyle(.plain)
                    .opacity(session.setlistManager.setlists.isEmpty ? 0.3 : 1)
                }
                
                // Create new setlist
                Button {
                    showingNewSetlistAlert = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.primary)
                }
                .buttonStyle(.plain)
                
                // Select setlist
                if !session.setlistManager.setlists.isEmpty {
                    Menu {
                        ForEach(session.setlistManager.setlists) { setlist in
                            Button {
                                session.loadSetlist(setlist)
                            } label: {
                                HStack {
                                    Text(setlist.name)
                                    if session.currentSetlistID == setlist.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                        Divider()
                        Button("Alle Songs anzeigen") {
                            session.currentSetlistID = nil
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            
            // Current setlist name
            if let setlistID = session.currentSetlistID,
               let setlist = session.setlistManager.setlists.first(where: { $0.id == setlistID }) {
                HStack {
                    Text(setlist.name)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.primary)
                    Spacer()
                    Text("\(setlist.entries.count) Songs")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Theme.textDim)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }

            // Song list with DELETE support
            ScrollView {
                VStack(spacing: 2) {
                    if let setlistID = session.currentSetlistID,
                       let setlist = session.setlistManager.setlists.first(where: { $0.id == setlistID }) {
                        ForEach(setlist.entries) { entry in
                            SetlistSideRow(
                                entry: entry,
                                isActive: session.currentSong?.id == entry.id,
                                onDelete: {
                                    // DELETE: Song aus Setlist entfernen
                                    session.removeSongFromSetlist(entryID: entry.id, setlistID: setlistID)
                                }
                            )
                            .onTapGesture {
                                if let song = session.songs.first(where: { $0.id == entry.id }) {
                                    session.loadSong(song)
                                }
                            }
                        }
                    } else if !session.songs.isEmpty {
                        // Show song library if no setlist active
                        ForEach(session.songs) { song in
                            SongLibraryRow(
                                song: song,
                                isActive: session.currentSong?.id == song.id
                            )
                            .onTapGesture {
                                session.loadSong(song)
                            }
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 24))
                                .foregroundColor(Theme.textDim)
                            Text("Keine Songs")
                                .font(.system(size: 12))
                                .foregroundColor(Theme.textDim)
                            Text("Tippe + oben um Songs zu importieren")
                                .font(.system(size: 10))
                                .foregroundColor(Theme.textDim)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 30)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .alert("Neue Setlist", isPresented: $showingNewSetlistAlert) {
            TextField("Name", text: $newSetlistName)
            Button("Erstellen") {
                if !newSetlistName.isEmpty {
                    session.setlistManager.createSetlist(name: newSetlistName)
                    // Lade die neu erstellte Setlist
                    if let newSetlist = session.setlistManager.setlists.last {
                        session.loadSetlist(newSetlist)
                    }
                    newSetlistName = ""
                }
            }
            Button("Abbrechen", role: .cancel) {
                newSetlistName = ""
            }
        } message: {
            Text("Name für die neue Setlist eingeben")
        }
    }
}

// MARK: - Setlist Row with DELETE Button

struct SetlistSideRow: View {
    let entry: SetlistSongEntry
    let isActive: Bool
    let onDelete: () -> Void
    
    @State private var showDeleteConfirm = false

    var body: some View {
        HStack(spacing: 8) {
            // Active indicator
            Circle()
                .fill(isActive ? Theme.primary : Color.clear)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 13, weight: isActive ? .bold : .medium))
                    .foregroundColor(isActive ? .white : Theme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("Original")
                        .font(.system(size: 9))
                        .foregroundColor(Theme.textDim)
                    Text("• \(entry.detectedKey ?? "--")")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.keyPurple)
                    Text("• \(Int(entry.bpm ?? 120)) BPM")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.bpmGold)
                }
            }

            Spacer()
            
            // DELETE Button
            Button {
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(.red.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.white.opacity(0.06) : Color.clear)
        )
        .alert("Song entfernen?", isPresented: $showDeleteConfirm) {
            Button("Entfernen", role: .destructive) {
                onDelete()
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("\"\(entry.name)\" aus der Setlist entfernen?")
        }
    }
}

struct SongLibraryRow: View {
    let song: Song
    let isActive: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isActive ? Theme.primary : Color.clear)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                    .font(.system(size: 13, weight: isActive ? .bold : .medium))
                    .foregroundColor(isActive ? .white : Theme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("Original")
                        .font(.system(size: 9))
                        .foregroundColor(Theme.textDim)
                    Text("• \(song.detectedKey ?? "--")")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.keyPurple)
                    Text("• \(Int(song.bpm ?? 120)) BPM")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Theme.bpmGold)
                }
            }

            Spacer()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.white.opacity(0.06) : Color.clear)
        )
    }
}

// MARK: - Key Selector Panel

struct KeySelectorPanel: View {
    @EnvironmentObject var session: SessionManager

    private let keys = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    var body: some View {
        VStack(spacing: 6) {
            // Header
            HStack {
                Text("Tonart")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.textSecondary)
                    .textCase(.uppercase)
                    .tracking(1)

                Spacer()

                // Current key display
                Text("\(session.detectedKey) \(session.detectedMode)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Theme.keyPurple)

                // Pitch offset
                if session.pitchSemitones != 0 {
                    Text("\(session.pitchSemitones > 0 ? "+" : "")\(session.pitchSemitones)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.orange)
                }
            }
            .padding(.horizontal, 12)

            // Key grid (2 rows of 6)
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(keys.prefix(6), id: \.self) { key in
                        keyButton(key)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(keys.suffix(6), id: \.self) { key in
                        keyButton(key)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
    }

    private func keyButton(_ key: String) -> some View {
        let isCurrentKey = (session.detectedKey == key)
        let semitones = semitonesTo(key)

        return Button {
            session.setPitchSemitones(semitones)
        } label: {
            Text(key)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isCurrentKey ? Theme.primary.opacity(0.8) : Color(hex: 0x222226))
                )
                .foregroundColor(isCurrentKey ? .white : Theme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private func semitonesTo(_ targetKey: String) -> Int {
        guard let currentIdx = keys.firstIndex(of: session.detectedKey),
              let targetIdx = keys.firstIndex(of: targetKey) else { return 0 }
        let diff = targetIdx - currentIdx
        // Return shortest path
        if diff > 6 { return diff - 12 }
        if diff < -6 { return diff + 12 }
        return diff
    }
}
