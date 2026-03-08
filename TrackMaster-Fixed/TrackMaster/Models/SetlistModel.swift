import Foundation

// MARK: - Setlist Models

struct Setlist: Identifiable, Codable {
    let id: UUID
    var name: String
    var entries: [SetlistSongEntry]
    var dateCreated: Date

    init(name: String) {
        self.id = UUID()
        self.name = name
        self.entries = []
        self.dateCreated = Date()
    }
}

struct SetlistSongEntry: Identifiable, Codable {
    let id: UUID
    var name: String
    var originalFileName: String
    var stemDirectoryName: String
    var bpm: Double?
    var detectedKey: String?
    var detectedMode: String?
    var pitchSemitones: Int
    var stemCount: Int

    init(from song: Song, stemCount: Int) {
        self.id = song.id
        self.name = song.name
        self.originalFileName = song.originalFileName
        self.stemDirectoryName = song.stemDirectoryName
        self.bpm = song.bpm
        self.detectedKey = song.detectedKey
        self.detectedMode = song.detectedMode
        self.pitchSemitones = song.pitchSemitones
        self.stemCount = stemCount
    }
}

// MARK: - Setlist Manager

class SetlistManager: ObservableObject, Codable {
    @Published var setlists: [Setlist] = []

    enum CodingKeys: CodingKey {
        case setlists
    }

    init() {
        load()
    }

    required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        setlists = try container.decode([Setlist].self, forKey: .setlists)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(setlists, forKey: .setlists)
    }

    func createSetlist(name: String) {
        setlists.append(Setlist(name: name))
        save()
    }

    func deleteSetlist(id: UUID) {
        setlists.removeAll { $0.id == id }
        save()
    }

    func addSong(_ entry: SetlistSongEntry, to setlistID: UUID) {
        guard let idx = setlists.firstIndex(where: { $0.id == setlistID }) else { return }
        if !setlists[idx].entries.contains(where: { $0.id == entry.id }) {
            setlists[idx].entries.append(entry)
            save()
        }
    }

    func removeSong(entryID: UUID, from setlistID: UUID) {
        guard let idx = setlists.firstIndex(where: { $0.id == setlistID }) else { return }
        setlists[idx].entries.removeAll { $0.id == entryID }
        save()
    }

    func moveSongs(in setlistID: UUID, from source: IndexSet, to destination: Int) {
        guard let idx = setlists.firstIndex(where: { $0.id == setlistID }) else { return }
        setlists[idx].entries.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: - Persistence

    private var storageURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("setlists.json")
    }

    private func save() {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: storageURL)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let loaded = try? JSONDecoder().decode(SetlistManager.self, from: data) else { return }
        setlists = loaded.setlists
    }
}
