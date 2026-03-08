import SwiftUI
import UniformTypeIdentifiers

// MARK: - File Importer Helper

struct AudioFileImporter: ViewModifier {
    @Binding var isPresented: Bool
    let onImport: (URL) -> Void

    static let supportedTypes: [UTType] = [
        .mp3, .wav, .aiff, .audio,
        UTType(filenameExtension: "flac") ?? .audio,
        UTType(filenameExtension: "m4a") ?? .audio,
        UTType(filenameExtension: "ogg") ?? .audio,
    ]

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: Self.supportedTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    guard url.startAccessingSecurityScopedResource() else {
                        print("[FileImporter] Security-scoped access denied")
                        return
                    }
                    let tempDir = FileManager.default.temporaryDirectory
                    let tempURL = tempDir.appendingPathComponent(url.lastPathComponent)
                    do {
                        if FileManager.default.fileExists(atPath: tempURL.path) {
                            try FileManager.default.removeItem(at: tempURL)
                        }
                        try FileManager.default.copyItem(at: url, to: tempURL)
                        url.stopAccessingSecurityScopedResource()
                        onImport(tempURL)
                    } catch {
                        url.stopAccessingSecurityScopedResource()
                        print("[FileImporter] Copy error: \(error)")
                    }
                case .failure(let error):
                    print("[FileImporter] Error: \(error)")
                }
            }
    }
}

extension View {
    func audioFileImporter(isPresented: Binding<Bool>, onImport: @escaping (URL) -> Void) -> some View {
        modifier(AudioFileImporter(isPresented: isPresented, onImport: onImport))
    }
}
