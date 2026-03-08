import AVFoundation
import Accelerate

// MARK: - BPM Detector v2 (Mel-band onset + weighted ACF + beat tracking)

struct BPMResult {
    let bpm: Double
    let confidence: Double
    let beatCount: Int
    let beatTimes: [Double]
}

class BPMDetector {

    private let hopSize = 512
    private let fftSize = 2048
    private let numMelBands = 40
    private let priorBPM: Double = 120.0
    private let priorSigma: Double = 40.0

    func detect(url: URL) async -> BPMResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.detectSync(url: url)
                continuation.resume(returning: result)
            }
        }
    }

    private func detectSync(url: URL) -> BPMResult {
        guard let (samples, sr) = loadMono(url: url), samples.count > fftSize * 2 else {
            return BPMResult(bpm: 120, confidence: 0, beatCount: 0, beatTimes: [])
        }

        let onset = computeOnsetStrength(samples: samples, sr: sr)
        guard onset.count > 20 else {
            return BPMResult(bpm: 120, confidence: 0, beatCount: 0, beatTimes: [])
        }

        let hopRate = Double(sr) / Double(hopSize)
        let (bpm, confidence) = estimateTempo(onset: onset, hopRate: hopRate)

        let duration = Double(samples.count) / Double(sr)
        let beatTimes = trackBeats(onset: onset, bpm: bpm, hopRate: hopRate, duration: duration)

        let finalConfidence: Double
        if beatTimes.count > 2 {
            let intervals = zip(beatTimes.dropFirst(), beatTimes).map { $0 - $1 }
            let meanInterval = intervals.reduce(0, +) / Double(intervals.count)
            if meanInterval > 0 {
                let std = sqrt(intervals.map { ($0 - meanInterval) * ($0 - meanInterval) }.reduce(0, +) / Double(intervals.count))
                let regularity = 1.0 - min(1.0, std / meanInterval)
                finalConfidence = (confidence + regularity) / 2.0
            } else {
                finalConfidence = confidence
            }
        } else {
            finalConfidence = confidence * 0.5
        }

        return BPMResult(
            bpm: round(bpm * 10) / 10,
            confidence: min(1.0, max(0.0, finalConfidence)),
            beatCount: beatTimes.count,
            beatTimes: beatTimes
        )
    }

    private func loadMono(url: URL) -> (samples: [Float], sr: Float)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sr = Float(file.processingFormat.sampleRate)
        let frames = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        do { try file.read(into: buffer) } catch { return nil }
        guard let data = buffer.floatChannelData else { return nil }

        let count = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)

        if channels == 1 {
            return (Array(UnsafeBufferPointer(start: data[0], count: count)), sr)
        }

        var mono = [Float](repeating: 0, count: count)
        for ch in 0..<channels {
            let chPtr = UnsafeBufferPointer(start: data[ch], count: count)
            for i in 0..<count { mono[i] += chPtr[i] }
        }
        var scale = 1.0 / Float(channels)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(count))

        return (mono, sr)
    }

    private func computeOnsetStrength(samples: [Float], sr: Float) -> [Float] {
        let halfFFT = fftSize / 2
        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let melBands = buildMelBands(numBands: numMelBands, fftSize: fftSize, sr: sr)

        var previousMelEnergies = [Float](repeating: 0, count: numMelBands)
        var onsetStrength: [Float] = []

        var frame = 0
        while frame + fftSize <= samples.count {
            var windowed = [Float](repeating: 0, count: fftSize)
            vDSP_vmul(Array(samples[frame..<frame + fftSize]), 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

            var realp = [Float](repeating: 0, count: halfFFT)
            var imagp = [Float](repeating: 0, count: halfFFT)
            var powerSpectrum = [Float](repeating: 0, count: halfFFT)

            realp.withUnsafeMutableBufferPointer { realBuf in
                imagp.withUnsafeMutableBufferPointer { imagBuf in
                    var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    windowed.withUnsafeBufferPointer { buf in
                        buf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfFFT) { ptr in
                            vDSP_ctoz(ptr, 2, &split, 1, vDSP_Length(halfFFT))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &powerSpectrum, 1, vDSP_Length(halfFFT))
                }
            }

            var melEnergies = [Float](repeating: 0, count: numMelBands)
            for (band, (lo, hi)) in melBands.enumerated() {
                var energy: Float = 0
                for b in lo..<min(hi, halfFFT) {
                    energy += powerSpectrum[b]
                }
                melEnergies[band] = log1p(energy)
            }

            var flux: Float = 0
            for b in 0..<numMelBands {
                let diff = melEnergies[b] - previousMelEnergies[b]
                if diff > 0 { flux += diff }
            }
            onsetStrength.append(flux)
            previousMelEnergies = melEnergies

            frame += hopSize
        }

        if let maxVal = onsetStrength.max(), maxVal > 0 {
            var mx = maxVal
            vDSP_vsdiv(onsetStrength, 1, &mx, &onsetStrength, 1, vDSP_Length(onsetStrength.count))
        }

        return onsetStrength
    }

    private func buildMelBands(numBands: Int, fftSize: Int, sr: Float) -> [(Int, Int)] {
        func hzToMel(_ hz: Float) -> Float { 2595.0 * log10f(1.0 + hz / 700.0) }
        func melToHz(_ mel: Float) -> Float { 700.0 * (powf(10.0, mel / 2595.0) - 1.0) }

        let minHz: Float = 30
        let maxHz = min(sr / 2, 16000)
        let minMel = hzToMel(minHz)
        let maxMel = hzToMel(maxHz)
        let binWidth = sr / Float(fftSize)

        var bands: [(Int, Int)] = []
        for i in 0..<numBands {
            let loMel = minMel + (maxMel - minMel) * Float(i) / Float(numBands)
            let hiMel = minMel + (maxMel - minMel) * Float(i + 1) / Float(numBands)
            let loBin = max(0, Int(melToHz(loMel) / binWidth))
            let hiBin = min(fftSize / 2, Int(melToHz(hiMel) / binWidth) + 1)
            bands.append((loBin, max(loBin + 1, hiBin)))
        }
        return bands
    }

    private func estimateTempo(onset: [Float], hopRate: Double) -> (bpm: Double, confidence: Double) {
        let minBPM = 50.0
        let maxBPM = 250.0
        let minLag = max(1, Int(hopRate * 60.0 / maxBPM))
        let maxLag = min(onset.count / 2, Int(hopRate * 60.0 / minBPM))

        guard minLag < maxLag else { return (120, 0) }

        var mean: Float = 0
        vDSP_meanv(onset, 1, &mean, vDSP_Length(onset.count))
        let centered = onset.map { $0 - mean }

        var energy: Float = 0
        vDSP_dotpr(centered, 1, centered, 1, &energy, vDSP_Length(centered.count))

        var acf = [Float](repeating: 0, count: maxLag - minLag + 1)
        for lagIdx in 0..<acf.count {
            let lag = minLag + lagIdx
            let n = onset.count - lag
            var corr: Float = 0
            vDSP_dotpr(centered, 1, Array(centered[lag...]), 1, &corr, vDSP_Length(n))
            acf[lagIdx] = energy > 0 ? corr / energy : 0
        }

        var weightedACF = [Float](repeating: 0, count: acf.count)
        for i in 0..<acf.count {
            let lag = minLag + i
            let lagBPM = hopRate * 60.0 / Double(lag)
            let diff = lagBPM - priorBPM
            let weight = Float(exp(-diff * diff / (2.0 * priorSigma * priorSigma)))
            weightedACF[i] = acf[i] * weight
        }

        var candidates: [(bpm: Double, score: Float)] = []
        for i in 1..<(acf.count - 1) {
            if weightedACF[i] > weightedACF[i-1] && weightedACF[i] > weightedACF[i+1] {
                let lag = minLag + i
                let bpm = hopRate * 60.0 / Double(lag)
                candidates.append((bpm, weightedACF[i]))
            }
        }
        candidates.sort { $0.score > $1.score }
        candidates = Array(candidates.prefix(5))

        if let top = candidates.first {
            for multiplier in [0.5, 2.0] {
                let altBPM = top.bpm * multiplier
                if altBPM >= 50 && altBPM <= 250 {
                    let altLag = Int(hopRate * 60.0 / altBPM)
                    let altIdx = altLag - minLag
                    if altIdx >= 0 && altIdx < acf.count {
                        candidates.append((altBPM, acf[altIdx]))
                    }
                }
            }
        }

        var bestBPM = 120.0
        var bestScore: Float = -1

        for candidate in candidates {
            let candidateLag = Int(hopRate * 60.0 / candidate.bpm)
            let baseIdx = candidateLag - minLag

            guard baseIdx >= 0 && baseIdx < acf.count else { continue }

            var combScore = acf[baseIdx]
            var combCount: Float = 1.0

            for m in 2...4 {
                let mLag = candidateLag * m
                let mIdx = mLag - minLag
                if mIdx >= 0 && mIdx < acf.count {
                    combScore += acf[mIdx] * (1.0 / Float(m))
                    combCount += 1.0 / Float(m)
                }
            }
            combScore /= combCount

            let diff = candidate.bpm - priorBPM
            let priorWeight = Float(exp(-diff * diff / (2.0 * priorSigma * priorSigma)))
            let finalScore = combScore * (0.6 + 0.4 * priorWeight)

            if finalScore > bestScore {
                bestScore = finalScore
                bestBPM = candidate.bpm
            }
        }

        while bestBPM < 60 { bestBPM *= 2 }
        while bestBPM > 200 { bestBPM /= 2 }

        let confidence = min(1.0, max(0.0, Double(bestScore) * 2.0))
        return (bestBPM, confidence)
    }

    private func trackBeats(onset: [Float], bpm: Double, hopRate: Double, duration: Double) -> [Double] {
        let beatPeriodFrames = hopRate * 60.0 / bpm
        let interval = 60.0 / bpm

        guard beatPeriodFrames > 1, duration > 0, interval > 0 else { return [] }

        let peaks = findOnsetPeaks(onset: onset, minDistance: Int(beatPeriodFrames * 0.4))

        let numPhaseSteps = 48
        let tolerance = Int(beatPeriodFrames * 0.15)
        var bestPhase = 0.0
        var bestAlignScore: Float = 0

        for step in 0..<numPhaseSteps {
            let phase = Double(step) / Double(numPhaseSteps) * interval
            var score: Float = 0
            var t = phase

            while t < duration {
                let onsetFrame = Int(t * hopRate)
                for offset in -tolerance...tolerance {
                    let checkFrame = onsetFrame + offset
                    if checkFrame >= 0 && checkFrame < onset.count {
                        let weight = 1.0 - Float(abs(offset)) / Float(tolerance + 1)
                        score += onset[checkFrame] * weight * weight
                    }
                }
                t += interval
            }

            if score > bestAlignScore {
                bestAlignScore = score
                bestPhase = phase
            }
        }

        var beats: [Double] = []
        var t = bestPhase
        while t < duration {
            beats.append(t)
            t += interval
        }

        return beats
    }

    private func findOnsetPeaks(onset: [Float], minDistance: Int) -> [Int] {
        guard onset.count > 2 else { return [] }

        var mean: Float = 0
        vDSP_meanv(onset, 1, &mean, vDSP_Length(onset.count))
        var variance: Float = 0
        for v in onset { variance += (v - mean) * (v - mean) }
        variance /= Float(onset.count)
        let threshold = mean + 0.3 * sqrtf(variance)

        var peaks: [Int] = []
        for i in 1..<(onset.count - 1) {
            if onset[i] > threshold && onset[i] > onset[i-1] && onset[i] >= onset[i+1] {
                if let lastPeak = peaks.last {
                    if i - lastPeak >= minDistance {
                        peaks.append(i)
                    } else if onset[i] > onset[lastPeak] {
                        peaks[peaks.count - 1] = i
                    }
                } else {
                    peaks.append(i)
                }
            }
        }
        return peaks
    }
}
