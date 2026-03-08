import AVFoundation

// MARK: - Metronome (Standalone tone generator — no separate AVAudioEngine)
//
// Uses AVAudioPlayer with pre-generated WAV data to avoid conflicts
// with the main AudioEngine's AVAudioEngine instance.

class Metronome {
    private var highClickPlayer: AVAudioPlayer?
    private var lowClickPlayer: AVAudioPlayer?

    private var bpm: Double = 120
    private var volume: Float = 0.5
    private var isRunning = false
    private var clickTimer: DispatchSourceTimer?
    private var beatCounter = 0

    init() {
        generateClickSounds()
    }

    private func generateClickSounds() {
        highClickPlayer = generateClickPlayer(frequency: 1200, duration: 0.04)
        lowClickPlayer = generateClickPlayer(frequency: 800, duration: 0.04)
    }

    private func generateClickPlayer(frequency: Float, duration: Float) -> AVAudioPlayer? {
        let sampleRate: Float = 44100
        let frameCount = Int(duration * sampleRate)

        // Generate raw PCM samples
        var samples = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let t = Float(i) / sampleRate
            let wave = sinf(2.0 * .pi * frequency * t)
            let envelope = expf(-t * 40.0)
            samples[i] = wave * envelope * volume
        }

        // Build WAV data in memory
        let wavData = createWavData(samples: samples, sampleRate: Int(sampleRate))
        guard let data = wavData else { return nil }

        let player = try? AVAudioPlayer(data: data)
        player?.prepareToPlay()
        player?.volume = volume
        return player
    }

    private func createWavData(samples: [Float], sampleRate: Int) -> Data? {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * Int(blockAlign))
        let fileSize = 36 + dataSize

        var data = Data()

        // RIFF header
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        data.append(contentsOf: withUnsafeBytes(of: fileSize.littleEndian) { Array($0) })
        data.append(contentsOf: [UInt8]("WAVE".utf8))

        // fmt chunk
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian) { Array($0) }) // PCM
        data.append(contentsOf: withUnsafeBytes(of: numChannels.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: byteRate.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: blockAlign.littleEndian) { Array($0) })
        data.append(contentsOf: withUnsafeBytes(of: bitsPerSample.littleEndian) { Array($0) })

        // data chunk
        data.append(contentsOf: [UInt8]("data".utf8))
        data.append(contentsOf: withUnsafeBytes(of: dataSize.littleEndian) { Array($0) })

        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let int16Val = Int16(clamped * 32767)
            data.append(contentsOf: withUnsafeBytes(of: int16Val.littleEndian) { Array($0) })
        }

        return data
    }

    func setBPM(_ bpm: Double) {
        self.bpm = max(20, min(300, bpm))
        if isRunning {
            // Restart timer with new interval
            stop()
            start()
        }
    }

    func setVolume(_ volume: Float) {
        self.volume = max(0, min(1, volume))
        highClickPlayer?.volume = self.volume
        lowClickPlayer?.volume = self.volume
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        beatCounter = 0

        let interval = 60.0 / bpm
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.playClick()
        }
        timer.resume()
        clickTimer = timer
    }

    func stop() {
        isRunning = false
        clickTimer?.cancel()
        clickTimer = nil
    }

    private func playClick() {
        guard isRunning else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            if self.beatCounter % 4 == 0 {
                self.highClickPlayer?.currentTime = 0
                self.highClickPlayer?.play()
            } else {
                self.lowClickPlayer?.currentTime = 0
                self.lowClickPlayer?.play()
            }
            self.beatCounter += 1
        }
    }
}
