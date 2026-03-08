import SwiftUI

// MARK: - Setlist View

struct SetlistView: View {
    @EnvironmentObject var session: SessionManager
    @Environment(\.dismiss) var dismiss
    @State private var newSetlistName = ""
    @State private var selectedSetlistID: UUID?

    var body: some View {
        NavigationStack {
            List {
                // Create new setlist
                Section("Neue Setlist") {
                    HStack {
                        TextField("Name", text: $newSetlistName)
                            .textFieldStyle(.roundedBorder)

                        Button("Erstellen") {
                            guard !newSetlistName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            session.setlistManager.createSetlist(name: newSetlistName)
                            newSetlistName = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.primary)
                        .disabled(newSetlistName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }

                // Existing setlists
                Section("Setlists") {
                    if session.setlistManager.setlists.isEmpty {
                        Text("Keine Setlists vorhanden")
                            .foregroundColor(Theme.textSecondary)
                    } else {
                        ForEach(session.setlistManager.setlists) { setlist in
                            Button {
                                session.loadSetlist(setlist)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(setlist.name)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundColor(Theme.textPrimary)
                                        Text("\(setlist.entries.count) Songs")
                                            .font(.system(size: 12))
                                            .foregroundColor(Theme.textSecondary)
                                    }
                                    Spacer()
                                    if session.currentSetlistID == setlist.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(Theme.primary)
                                    }
                                }
                            }
                        }
                        .onDelete { indexSet in
                            for i in indexSet {
                                let id = session.setlistManager.setlists[i].id
                                session.setlistManager.deleteSetlist(id: id)
                            }
                        }
                    }
                }

                // Add current song
                if session.currentSong != nil {
                    Section("Aktueller Song") {
                        ForEach(session.setlistManager.setlists) { setlist in
                            Button {
                                session.addCurrentSongToSetlist(setlist.id)
                            } label: {
                                Label("Zu \"\(setlist.name)\" hinzufügen", systemImage: "plus.circle")
                                    .foregroundColor(Theme.primary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Setlists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}
