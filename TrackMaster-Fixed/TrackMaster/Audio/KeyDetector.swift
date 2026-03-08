import AVFoundation
import Accelerate

// MARK: - Key Detector (Krumhansl-Schmuckler algorithm via chroma features)

struct KeyResult {
    let key: String
    let mode: String
    let display: String
    let confidence: Double
}

class KeyDetector {

    private static let majorProfile: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09,
                                                  2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53,
                                                  2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    private static let keyNames = ["C", "C#", "D", "D#", "E", "F",
                                    "F#", "G", "G#", "A", "A#", "B"]

    private static let keyDisplay: [String: String] = [
        "C": "C", "C#": "C#/Db", "D": "D", "D#": "D#/Eb",
        "E": "E", "F": "F", "F#": "F#/Gb", "G": "G",
        "G#": "G#/Ab", "A": "A", "A#": "A#/Bb", "B": "B/H",
    ]

    func detect(url: URL) async -> KeyResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.detectSync(url: url)
                continuation.resume(returning: result)
            }
        }
    }

    private func detectSync(url: URL) -> KeyResult {
        guard let audioFile = try? AVAudioFile(forReading: url) else {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        let sr = Float(audioFile.processingFormat.sampleRate)
        let maxFrames = AVAudioFrameCount(min(Int64(sr * 60), audioFile.length))
        let format = audioFile.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maxFrames) else {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        do { try audioFile.read(into: buffer, frameCount: maxFrames) } catch {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        guard let channelData = buffer.floatChannelData else {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: Int(buffer.frameLength)))

        let chroma = computeChroma(samples: samples, sampleRate: sr)

        guard chroma.count == 12 else {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        struct KeyCandidate {
            let key: String
            let mode: String
            let display: String
            let correlation: Float
        }

        var candidates: [KeyCandidate] = []

        for i in 0..<12 {
            let majorRotated = Self.rotateProfile(Self.majorProfile, by: i)
            let minorRotated = Self.rotateProfile(Self.minorProfile, by: i)

            let corrMajor = Self.pearsonCorrelation(chroma, majorRotated)
            let corrMinor = Self.pearsonCorrelation(chroma, minorRotated)

            let keyName = Self.keyNames[i]
            let displayName = Self.keyDisplay[keyName] ?? keyName

            candidates.append(KeyCandidate(key: keyName, mode: "Major", display: "\(displayName) Major", correlation: corrMajor))
            candidates.append(KeyCandidate(key: keyName, mode: "Minor", display: "\(displayName) Minor", correlation: corrMinor))
        }

        candidates.sort { $0.correlation > $1.correlation }

        guard let best = candidates.first else {
            return KeyResult(key: "--", mode: "", display: "--", confidence: 0)
        }

        let confidence = max(0, min(1, (Double(best.correlation) - 0.5) * 2))

        return KeyResult(key: best.key, mode: best.mode, display: best.display, confidence: confidence)
    }

    private func computeChroma(samples: [Float], sampleRate: Float) -> [Float] {
        let fftSize = 4096
        let hopSize = 2048
        let halfFFT = fftSize / 2
        let log2n = vDSP_Length(log2(Float(fftSize)))

        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        var chromaAccum = [Float](repeating: 0, count: 12)
        var frameCount: Float = 0

        var frame = 0
        while frame + fftSize <= samples.count {
            var windowed = [Float](repeating: 0, count: fftSize)
            vDSP_vmul(Array(samples[frame..<frame + fftSize]), 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

            var realp = [Float](repeating: 0, count: halfFFT)
            var imagp = [Float](repeating: 0, count: halfFFT)

            realp.withUnsafeMutableBufferPointer { realBuf in
                imagp.withUnsafeMutableBufferPointer { imagBuf in
                    var splitComplex = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    windowed.withUnsafeBufferPointer { windowedBuf in
                        windowedBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfFFT) { complexPtr in
                            vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(halfFFT))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))

                    var magnitudes = [Float](repeating: 0, count: halfFFT)
                    vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfFFT))

                    for k in 1..<halfFFT {
                        let freq = Float(k) * sampleRate / Float(fftSize)
                        if freq < 60 || freq > 5000 { continue }
                        let midiNote = 12.0 * log2(freq / 440.0) + 69.0
                        let chromaBin = Int(round(midiNote)) % 12
                        let safeChromaBin = ((chromaBin % 12) + 12) % 12
                        chromaAccum[safeChromaBin] += magnitudes[k]
                    }
                }
            }

            frameCount += 1
            frame += hopSize
        }

        if frameCount > 0 {
            var scale = 1.0 / frameCount
            vDSP_vsmul(chromaAccum, 1, &scale, &chromaAccum, 1, vDSP_Length(12))
        }

        var sum: Float = 0
        vDSP_sve(chromaAccum, 1, &sum, vDSP_Length(12))
        if sum > 0 {
            var invSum = 1.0 / sum
            vDSP_vsmul(chromaAccum, 1, &invSum, &chromaAccum, 1, vDSP_Length(12))
        }

        return chromaAccum
    }

    private static func rotateProfile(_ profile: [Float], by positions: Int) -> [Float] {
        let n = profile.count
        return (0..<n).map { profile[($0 - positions + n) % n] }
    }

    private static func pearsonCorrelation(_ a: [Float], _ b: [Float]) -> Float {
        let n = vDSP_Length(a.count)
        var meanA: Float = 0, meanB: Float = 0
        vDSP_meanv(a, 1, &meanA, n)
        vDSP_meanv(b, 1, &meanB, n)

        var devA = [Float](repeating: 0, count: a.count)
        var devB = [Float](repeating: 0, count: b.count)
        var negMeanA = -meanA
        var negMeanB = -meanB
        vDSP_vsadd(a, 1, &negMeanA, &devA, 1, n)
        vDSP_vsadd(b, 1, &negMeanB, &devB, 1, n)

        var dotProduct: Float = 0
        vDSP_dotpr(devA, 1, devB, 1, &dotProduct, n)

        var sumSqA: Float = 0, sumSqB: Float = 0
        vDSP_svesq(devA, 1, &sumSqA, n)
        vDSP_svesq(devB, 1, &sumSqB, n)

        let denom = sqrt(sumSqA * sumSqB)
        return denom > 0 ? dotProduct / denom : 0
    }

    func transpose(key: String, mode: String, semitones: Int) -> KeyResult {
        guard let idx = Self.keyNames.firstIndex(of: key) else {
            return KeyResult(key: key, mode: mode, display: "\(key) \(mode)", confidence: 1)
        }
        let newIdx = ((idx + semitones) % 12 + 12) % 12
        let newKey = Self.keyNames[newIdx]
        let displayName = Self.keyDisplay[newKey] ?? newKey
        return KeyResult(key: newKey, mode: mode, display: "\(displayName) \(mode)", confidence: 1)
    }
}
