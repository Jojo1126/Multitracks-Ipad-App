import AVFoundation
import Accelerate

// MARK: - Audio Engine (AVAudioEngine-based multi-stem playback)
//
// v5 LIVE PERFORMANCE VERSION (Juli 2025):
// - VOLLE QUALITÄT: Keine Sample-Rate-Reduzierung
// - STREAMING: Audio wird von Disk gestreamt statt komplett in RAM geladen
// - RAM-OPTIMIERT: Nur aktive Stem-Segmente im Speicher
// - Thread-Safe: Alle Operationen über engineQueue

class AudioEngine {
    private let engine = AVAudioEngine()
    private let mainMixer: AVAudioMixerNode

    // Streaming-basierte Wiedergabe - KEIN voller Buffer im RAM
    private var stemPlayers: [String: AVAudioPlayerNode] = [:]
    private var stemMixers: [String: AVAudioMixerNode] = [:]
    private var stemFiles: [String: AVAudioFile] = [:]  // Für Streaming
    private var stemFileURLs: [String: URL] = [:]
    private var stemFormats: [String: AVAudioFormat] = [:]
    private var stemLengths: [String: AVAudioFramePosition] = [:]
    
    // Stem-States
    private var stemVolumes: [String: Float] = [:]
    private var stemMutes: [String: Bool] = [:]
    private var stemSolos: [String: Bool] = [:]

    private var isPlaying = false
    private var currentPlaybackPosition: AVAudioFramePosition = 0
    private let sampleRate: Double = 44100  // IMMER volle Qualität!

    // Streaming-Konfiguration
    private let streamingBufferSize: AVAudioFrameCount = 65536  // ~1.5 Sekunden bei 44.1kHz
    private var streamingTimers: [String: Timer] = [:]

    private let engineQueue = DispatchQueue(label: "com.trackmaster.audioengine", qos: .userInitiated)

    private(set) var waveformSamples: [Float] = []
    
    // Debug logging
    var onLog: ((String) -> Void)?
    
    private func log(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let logMessage = "[AudioEngine \(timestamp)] \(message)"
        print(logMessage)
        onLog?(logMessage)
    }

    init() {
        mainMixer = engine.mainMixerNode
        configureAudioSession()
        log("AudioEngine initialisiert - LIVE PERFORMANCE MODE (volle Qualität)")
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Optimiert für Live-Performance
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredSampleRate(sampleRate)
            try session.setPreferredIOBufferDuration(0.005)  // Niedrige Latenz
            try session.setActive(true)
            log("Audio Session: \(sampleRate) Hz, Low-Latency Mode")
        } catch {
            log("Audio Session Fehler: \(error.localizedDescription)")
        }
    }

    // MARK: - Stem Loading (Streaming-basiert - RAM-sparend)
    
    /// Lädt einen einzelnen Stem (für Original-Datei als Fallback)
    func loadStem(name: String, url: URL) {
        loadStemsBatch(stemInfos: [(name: name, url: url)], progress: nil)
    }

    func loadStemsBatch(stemInfos: [(name: String, url: URL)], progress: ((Double, String) -> Void)? = nil) {
        clearStems()

        let totalStems = stemInfos.count
        guard totalStems > 0 else { return }

        log("Lade \(totalStems) Stems im Streaming-Modus (volle Qualität)...")
        DispatchQueue.main.async { progress?(0.05, "Initialisiere Audio-Streams...") }

        engineQueue.sync {
            for (index, stemInfo) in stemInfos.enumerated() {
                do {
                    // Öffne Datei für Streaming (NICHT in RAM laden!)
                    let audioFile = try AVAudioFile(forReading: stemInfo.url)
                    let format = audioFile.processingFormat
                    let frameCount = audioFile.length
                    
                    log("Stem \(stemInfo.name): \(frameCount) frames @ \(format.sampleRate) Hz")
                    
                    // Erstelle Player und Mixer
                    let player = AVAudioPlayerNode()
                    let mixer = AVAudioMixerNode()

                    engine.attach(player)
                    engine.attach(mixer)
                    engine.connect(player, to: mixer, format: format)
                    engine.connect(mixer, to: mainMixer, format: format)

                    // Speichere Referenzen (NICHT den Buffer!)
                    stemPlayers[stemInfo.name] = player
                    stemMixers[stemInfo.name] = mixer
                    stemFiles[stemInfo.name] = audioFile
                    stemFileURLs[stemInfo.name] = stemInfo.url
                    stemFormats[stemInfo.name] = format
                    stemLengths[stemInfo.name] = frameCount
                    stemVolumes[stemInfo.name] = 0.8
                    stemMutes[stemInfo.name] = false
                    stemSolos[stemInfo.name] = false
                    mixer.outputVolume = 0.8

                    // Waveform nur vom ersten Stem (einmalig, kleiner Buffer)
                    if index == 0 {
                        waveformSamples = generateWaveformFromFile(audioFile, targetCount: 500)
                    }

                    DispatchQueue.main.async {
                        progress?(Double(index + 1) / Double(totalStems), "Stream bereit: \(stemInfo.name)")
                    }
                    
                } catch {
                    self.log("Fehler bei \(stemInfo.name): \(error.localizedDescription)")
                }
            }

            if !engine.isRunning {
                try? engine.start()
                self.log("Engine gestartet")
            }
        }
        
        log("Alle \(stemPlayers.count) Stems bereit (Streaming-Modus)")
        DispatchQueue.main.async { progress?(1.0, "Bereit für Wiedergabe") }
    }

    func clearStems() {
        log("Stems werden freigegeben...")
        
        // Stoppe alle Streaming-Timer
        for timer in streamingTimers.values {
            timer.invalidate()
        }
        streamingTimers.removeAll()
        
        engineQueue.sync {
            for player in stemPlayers.values {
                player.stop()
            }
            isPlaying = false

            for (name, player) in stemPlayers {
                engine.detach(player)
                if let mixer = stemMixers[name] {
                    engine.detach(mixer)
                }
            }
            
            stemPlayers.removeAll()
            stemMixers.removeAll()
            stemFiles.removeAll()  // Dateien schließen
            stemFileURLs.removeAll()
            stemFormats.removeAll()
            stemLengths.removeAll()
            stemVolumes.removeAll()
            stemMutes.removeAll()
            stemSolos.removeAll()
        }

        waveformSamples.removeAll()
        currentPlaybackPosition = 0
        log("Stems freigegeben")
    }

    // MARK: - Transport (Streaming-basiert)

    func play() {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.stemPlayers.isEmpty else {
                self.log("Keine Stems zum Abspielen")
                return
            }

            if !self.engine.isRunning {
                try? self.engine.start()
            }

            self.log("Play ab Position: \(self.currentPlaybackPosition)")
            
            // Starte Streaming für alle Stems
            for (name, player) in self.stemPlayers {
                self.startStreamingForStem(name: name, player: player)
            }

            self.isPlaying = true
            self.updateMixerVolumesInternal()
        }
    }
    
    private func startStreamingForStem(name: String, player: AVAudioPlayerNode) {
        guard let fileURL = stemFileURLs[name],
              let format = stemFormats[name],
              let totalLength = stemLengths[name] else {
            log("Kann Streaming für \(name) nicht starten - Daten fehlen")
            return
        }
        
        // Öffne neue Datei-Instanz für diesen Stream
        guard let audioFile = try? AVAudioFile(forReading: fileURL) else {
            log("Kann Datei nicht öffnen: \(name)")
            return
        }
        
        // Setze Leseposition
        audioFile.framePosition = currentPlaybackPosition
        
        // Erstelle initialen Buffer und starte Wiedergabe
        scheduleNextBuffer(name: name, player: player, file: audioFile, format: format, totalLength: totalLength)
    }
    
    private func scheduleNextBuffer(name: String, player: AVAudioPlayerNode, file: AVAudioFile, format: AVAudioFormat, totalLength: AVAudioFramePosition) {
        let remainingFrames = totalLength - file.framePosition
        guard remainingFrames > 0, isPlaying else {
            log("\(name): Ende erreicht oder gestoppt")
            return
        }
        
        let framesToRead = min(AVAudioFrameCount(remainingFrames), streamingBufferSize)
        
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesToRead) else {
            log("\(name): Buffer-Erstellung fehlgeschlagen")
            return
        }
        
        do {
            try file.read(into: buffer)
            
            // Schedule buffer mit Completion-Handler für nächsten Buffer
            player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
                guard let self = self, self.isPlaying else { return }
                
                // Nächsten Buffer auf engineQueue schedulen
                self.engineQueue.async {
                    self.scheduleNextBuffer(name: name, player: player, file: file, format: format, totalLength: totalLength)
                }
            }
            
            if !player.isPlaying {
                player.play()
            }
            
        } catch {
            log("\(name): Lesefehler - \(error.localizedDescription)")
        }
    }

    func pause() {
        engineQueue.sync {
            guard isPlaying else { return }
            
            // Speichere aktuelle Position
            if let firstPlayer = stemPlayers.values.first,
               let nodeTime = firstPlayer.lastRenderTime,
               let playerTime = firstPlayer.playerTime(forNodeTime: nodeTime) {
                currentPlaybackPosition += playerTime.sampleTime
            }

            for player in stemPlayers.values {
                player.pause()
            }
            isPlaying = false
        }
        log("Pausiert bei Position: \(currentPlaybackPosition)")
    }

    func stop() {
        engineQueue.sync {
            for player in stemPlayers.values {
                player.stop()
            }
            isPlaying = false
            currentPlaybackPosition = 0
        }
        log("Gestoppt")
    }

    func seek(to seconds: Double) {
        let targetFrame = AVAudioFramePosition(seconds * sampleRate)
        
        engineQueue.sync {
            let wasPlaying = isPlaying
            
            // Stoppe alle Player
            for player in stemPlayers.values {
                player.stop()
            }
            isPlaying = false
            
            // Setze neue Position
            currentPlaybackPosition = targetFrame
            
            // Starte neu wenn vorher gespielt wurde
            if wasPlaying {
                DispatchQueue.main.async { [weak self] in
                    self?.play()
                }
            }
        }
        log("Seek zu: \(seconds)s (Frame: \(targetFrame))")
    }

    // MARK: - Position / Duration

    func getPosition() -> Double {
        var position: Double = 0
        engineQueue.sync {
            if isPlaying, let firstPlayer = stemPlayers.values.first,
               let nodeTime = firstPlayer.lastRenderTime,
               let playerTime = firstPlayer.playerTime(forNodeTime: nodeTime) {
                position = Double(currentPlaybackPosition + playerTime.sampleTime) / sampleRate
            } else {
                position = Double(currentPlaybackPosition) / sampleRate
            }
        }
        return position
    }

    func getDuration() -> Double {
        var maxDuration: Double = 0
        engineQueue.sync {
            for length in stemLengths.values {
                let duration = Double(length) / sampleRate
                maxDuration = max(maxDuration, duration)
            }
        }
        return maxDuration
    }

    // MARK: - Stem Controls (Thread-Safe)

    func setStemVolume(name: String, volume: Float) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            
            // DEBUG: Zeige alle verfügbaren Stem-Namen
            let availableNames = Array(self.stemMixers.keys)
            
            // Suche case-insensitive nach dem Mixer
            let searchName = name.lowercased()
            var foundMixer: AVAudioMixerNode?
            var foundName: String?
            
            for (mixerName, mixer) in self.stemMixers {
                if mixerName.lowercased() == searchName || mixerName == name {
                    foundMixer = mixer
                    foundName = mixerName
                    break
                }
            }
            
            if foundMixer == nil {
                self.log("⚠️ setStemVolume: Mixer nicht gefunden für '\(name)'")
                self.log("   Verfügbare Mixer: \(availableNames.joined(separator: ", "))")
                return
            }
            
            self.stemVolumes[foundName!] = volume
            
            let isMuted = self.stemMutes[foundName!] ?? false
            let isSoloed = self.stemSolos[foundName!] ?? false
            let anySoloed = self.stemSolos.values.contains(true)
            let shouldPlay = !isMuted && (!anySoloed || isSoloed)
            
            let effectiveVolume = shouldPlay ? volume : 0.0
            foundMixer!.outputVolume = effectiveVolume
            
            self.log("✓ Volume: \(foundName!) = \(effectiveVolume)")
        }
    }

    func setStemMute(name: String, muted: Bool) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Suche case-insensitive
            let searchName = name.lowercased()
            var foundName: String?
            
            for mixerName in self.stemMixers.keys {
                if mixerName.lowercased() == searchName || mixerName == name {
                    foundName = mixerName
                    break
                }
            }
            
            if let found = foundName {
                self.stemMutes[found] = muted
                self.updateMixerVolumesInternal()
                self.log("✓ Mute: \(found) = \(muted)")
            } else {
                self.log("⚠️ Mute: Stem nicht gefunden: \(name)")
            }
        }
    }

    func setStemSolo(name: String, soloed: Bool) {
        engineQueue.async { [weak self] in
            guard let self = self else { return }
            
            // Suche case-insensitive
            let searchName = name.lowercased()
            var foundName: String?
            
            for mixerName in self.stemMixers.keys {
                if mixerName.lowercased() == searchName || mixerName == name {
                    foundName = mixerName
                    break
                }
            }
            
            if let found = foundName {
                self.stemSolos[found] = soloed
                self.updateMixerVolumesInternal()
                self.log("✓ Solo: \(found) = \(soloed)")
            } else {
                self.log("⚠️ Solo: Stem nicht gefunden: \(name)")
            }
        }
    }

    private func updateMixerVolumesInternal() {
        let anySoloed = stemSolos.values.contains(true)

        for (name, mixer) in stemMixers {
            let isMuted = stemMutes[name] ?? false
            let isSoloed = stemSolos[name] ?? false
            let baseVolume = stemVolumes[name] ?? 0.8
            
            let shouldPlay = !isMuted && (!anySoloed || isSoloed)
            let effectiveVolume = shouldPlay ? baseVolume : 0.0
            
            mixer.outputVolume = effectiveVolume
        }
    }

    // MARK: - Pitch Shifting (Offline-Processing, volle Qualität)

    func pitchShiftAllStems(semitones: Int, progress: ((Int, Int) -> Void)? = nil) async {
        let wasPlaying = isPlaying
        if wasPlaying { 
            engineQueue.sync { 
                for player in stemPlayers.values { player.stop() }
                isPlaying = false 
            }
        }

        let total = stemFileURLs.count
        log("Pitch Shift: \(semitones) Halbtöne für \(total) Stems (volle Qualität)")

        if semitones == 0 {
            // Reset - keine Aktion nötig, Streaming liest Original
            log("Pitch Reset - Original-Dateien werden verwendet")
            progress?(total, total)
        } else {
            // Pitch Shift erfordert Offline-Processing
            // Erstelle temporäre pitch-shifted Dateien
            for (i, (name, url)) in stemFileURLs.enumerated() {
                autoreleasepool {
                    if let shiftedURL = pitchShiftFile(url: url, semitones: Float(semitones), name: name) {
                        engineQueue.sync {
                            self.stemFileURLs[name] = shiftedURL
                            // Aktualisiere Datei-Referenz
                            if let newFile = try? AVAudioFile(forReading: shiftedURL) {
                                self.stemFiles[name] = newFile
                                self.stemLengths[name] = newFile.length
                            }
                        }
                    }
                }
                progress?(i + 1, total)
            }
        }

        if wasPlaying { play() }
        log("Pitch Shift abgeschlossen")
    }

    private func pitchShiftFile(url: URL, semitones: Float, name: String) -> URL? {
        guard let inputFile = try? AVAudioFile(forReading: url) else { return nil }
        
        let format = inputFile.processingFormat
        let frameCount = inputFile.length
        
        // Temporäre Ausgabedatei
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)_shifted_\(Int(semitones)).wav")
        
        // Lösche alte temporäre Datei
        try? FileManager.default.removeItem(at: outputURL)
        
        // Erstelle Offline-Engine für Pitch-Shift
        let offlineEngine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitchUnit = AVAudioUnitTimePitch()
        pitchUnit.pitch = semitones * 100

        offlineEngine.attach(player)
        offlineEngine.attach(pitchUnit)
        offlineEngine.connect(player, to: pitchUnit, format: format)
        offlineEngine.connect(pitchUnit, to: offlineEngine.mainMixerNode, format: format)

        do {
            try offlineEngine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            try offlineEngine.start()
            
            // Ausgabedatei erstellen
            let outputFile = try AVAudioFile(forWriting: outputURL, settings: format.settings)
            
            // Chunk-weise verarbeiten (RAM-sparend)
            let chunkSize: AVAudioFrameCount = 65536
            var processedFrames: AVAudioFramePosition = 0
            
            while processedFrames < frameCount {
                let framesToRead = min(chunkSize, AVAudioFrameCount(frameCount - processedFrames))
                
                guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesToRead) else { break }
                try inputFile.read(into: inputBuffer)
                
                player.scheduleBuffer(inputBuffer, completionHandler: nil)
                player.play()
                
                // Render output
                var renderedFrames: AVAudioFrameCount = 0
                while renderedFrames < inputBuffer.frameLength {
                    let framesToRender = min(4096, inputBuffer.frameLength - renderedFrames)
                    guard let renderBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: framesToRender) else { break }
                    
                    let status = try offlineEngine.renderOffline(framesToRender, to: renderBuffer)
                    if status == .success {
                        try outputFile.write(from: renderBuffer)
                        renderedFrames += renderBuffer.frameLength
                    } else {
                        break
                    }
                }
                
                player.stop()
                processedFrames += AVAudioFramePosition(framesToRead)
            }
            
            offlineEngine.stop()
            return outputURL
            
        } catch {
            log("Pitch shift Fehler für \(name): \(error)")
            return nil
        }
    }

    // MARK: - Waveform Generation (aus Datei, RAM-sparend)

    private func generateWaveformFromFile(_ file: AVAudioFile, targetCount: Int) -> [Float] {
        let frameCount = Int(file.length)
        let channelCount = Int(file.processingFormat.channelCount)
        
        guard frameCount > 0, channelCount > 0 else { return [] }
        
        let samplesPerBin = max(1, frameCount / targetCount)
        var result: [Float] = []
        result.reserveCapacity(targetCount)
        
        // Lese in Chunks
        let chunkSize: AVAudioFrameCount = 8192
        var currentFrame = 0
        var binSamples: [Float] = []
        
        file.framePosition = 0
        
        while currentFrame < frameCount {
            let framesToRead = min(chunkSize, AVAudioFrameCount(frameCount - currentFrame))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: framesToRead),
                  let channelData = buffer.floatChannelData else { break }
            
            do {
                try file.read(into: buffer)
                
                for i in 0..<Int(buffer.frameLength) {
                    var maxVal: Float = 0
                    for ch in 0..<channelCount {
                        maxVal = max(maxVal, abs(channelData[ch][i]))
                    }
                    binSamples.append(maxVal)
                    
                    if binSamples.count >= samplesPerBin {
                        let binMax = binSamples.max() ?? 0
                        result.append(binMax)
                        binSamples.removeAll(keepingCapacity: true)
                        
                        if result.count >= targetCount { break }
                    }
                }
                
                currentFrame += Int(buffer.frameLength)
                if result.count >= targetCount { break }
                
            } catch {
                break
            }
        }
        
        // Restliche Samples
        if !binSamples.isEmpty && result.count < targetCount {
            result.append(binSamples.max() ?? 0)
        }
        
        file.framePosition = 0  // Reset für späteres Streaming
        return result
    }
    
    // MARK: - Debug Info
    
    func getDebugInfo() -> [String: Any] {
        var info: [String: Any] = [:]
        engineQueue.sync {
            info["mode"] = "STREAMING (Full Quality)"
            info["sampleRate"] = sampleRate
            info["bufferSize"] = streamingBufferSize
            info["stemCount"] = stemPlayers.count
            info["stemNames"] = Array(stemPlayers.keys)
            info["isPlaying"] = isPlaying
            info["engineRunning"] = engine.isRunning
            info["currentPosition"] = currentPlaybackPosition
            
            var ramEstimate = 0
            // Nur Waveform + kleine Streaming-Buffer im RAM
            ramEstimate += waveformSamples.count * 4  // Waveform
            ramEstimate += stemPlayers.count * Int(streamingBufferSize) * 4 * 2  // Stereo-Buffer pro Stem
            info["estimatedRAM_MB"] = Double(ramEstimate) / (1024 * 1024)
        }
        return info
    }
}
