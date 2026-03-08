import Foundation

struct Song: Identifiable, Codable {
    let id: UUID
    var name: String
    var originalFileName: String
    var bpm: Double?
    var detectedKey: String?
    var detectedMode: String?
    var pitchSemitones: Int
    var keyDisplay: String?
    var stems: [Stem]
    var dateAdded: Date
    var stemDirectoryName: String

    init(name: String, originalFileName: String, stemDirectoryName: String) {
        self.id = UUID(); self.name = name; self.originalFileName = originalFileName
        self.bpm = nil; self.detectedKey = nil; self.detectedMode = nil
        self.pitchSemitones = 0; self.keyDisplay = nil; self.stems = []
        self.dateAdded = Date(); self.stemDirectoryName = stemDirectoryName
    }
}

struct StemImportResult {
    let song: Song
    let stemFiles: [URL]
}
