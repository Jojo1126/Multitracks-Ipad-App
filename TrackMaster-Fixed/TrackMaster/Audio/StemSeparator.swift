import Foundation
import AVFoundation
import Accelerate

// MARK: - Native Stem Separator v8 (Dynamic Instrument Detection)
//
// v8: Dynamische Instrumentenerkennung
// - Spectral Flux pro Frequenzband → Percussive vs. Sustained
// - Harmonic Product Spectrum → Grundfrequenz-Erkennung
// - Temporal Envelope Correlation → Bins mit gleichem Verhalten clustern
// - N erkannte Instrumente → N Wiener-Masken → N Stems
// - Minimum 3 Stems (Percussion, Bass, Rest) als Fallback

class StemSeparator {

    enum SeparationQuality: String {
        case fast, standard, hq
    }

    // MARK: - Detected Instrument

    struct DetectedInstrument {
        let name: String
        let category: String          // maps to StemCategory rawValue
        let freqRange: ClosedRange<Float>
        let isPercussive: Bool
        let stereoBias: Float         // -1 = full left/side, 0 = center/mid, 1 = full right/side
        let energyRatio: Float        // relative energy contribution
    }

    // MARK: - Frequency Band Definition

    struct FrequencyBand {
        let name: String
        let lowHz: Float
        let highHz: Float
        let category: String
    }

    private static let analysiBands: [FrequencyBand] = [
        FrequencyBand(name: "Sub-Bass",   lowHz: 20,   highHz: 80,   category: "bass"),
        FrequencyBand(name: "Bass",       lowHz: 80,   highHz: 250,  category: "bass"),
        FrequencyBand(name: "Low-Mid",    lowHz: 250,  highHz: 800,  category: "guitar"),
        FrequencyBand(name: "Mid",        lowHz: 800,  highHz: 2500, category: "vocals"),
        FrequencyBand(name: "Upper-Mid",  lowHz: 2500, highHz: 5000, category: "vocals"),
        FrequencyBand(name: "Presence",   lowHz: 5000, highHz: 10000, category: "other"),
        FrequencyBand(name: "Brilliance", lowHz: 10000, highHz: 20000, category: "other"),
    ]

    // LIVE PERFORMANCE: Sample-Rate je nach Gerät
    private func sampleRate(for quality: SeparationQuality) -> Double {
        return 44_100
    }
    var isModelAvailable: Bool { true }

    // A13 CHIP OPTIMIERT - Schnelle Verarbeitung bei voller Qualität
    // Ziel: 3-Minuten Song in max. 30 Sekunden verarbeiten
    private func fftSize(for quality: SeparationQuality) -> Int {
        switch quality { 
        case .fast: return 2048    // Schnell, gute Qualität
        case .standard: return 2048 // Standard = Fast für A13
        case .hq: return 4096      // Nur für neuere Chips
        }
    }

    private func hopSize(for quality: SeparationQuality) -> Int {
        switch quality { 
        case .fast: return 1024    // 50% Overlap - schneller
        case .standard: return 1024 // 50% Overlap
        case .hq: return 512       // 75% Overlap - langsamer
        }
    }

    private func medianKernel(for quality: SeparationQuality) -> Int {
        switch quality { 
        case .fast: return 5
        case .standard: return 9
        case .hq: return 11
        }
    }

    private func maskPower(for quality: SeparationQuality) -> Float {
        switch quality { case .fast: return 1.5; case .standard: return 2.0; case .hq: return 2.5 }
    }
    
    // A13 CHIP: 15-Sekunden Chunks für schnellere Verarbeitung
    // Kleinere Chunks = weniger RAM pro Chunk = schnellere Freigabe
    private let maxChunkSeconds: Double = 15.0

    // Dynamic stem names — set after detection
    private(set) var detectedStemNames: [String] = []

    // MARK: - Public API

    typealias ProgressCallback = (Double, String) -> Void

    func separate(audioURL: URL, outputDir: URL, quality: String,
                  progress: ProgressCallback? = nil) async -> Bool {
        let qualityMode = SeparationQuality(rawValue: quality) ?? .standard

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.separateSync(audioURL: audioURL, outputDir: outputDir,
                                               quality: qualityMode, progress: progress)
                continuation.resume(returning: result)
            }
        }
    }

    // MARK: - LIVE PERFORMANCE VERSION
    // Frequenzband-basierte Trennung - RAM-effizient und stabil
    // Verarbeitet in 30-Sekunden Chunks für Speichersicherheit
    
    private func effectiveProfile(for audioURL: URL, requested quality: SeparationQuality) -> (quality: SeparationQuality, sampleRate: Double, estimatedRAMMB: Double, message: String?) {
        guard let file = try? AVAudioFile(forReading: audioURL) else {
            let sr = sampleRate(for: quality)
            return (quality, sr, 0, nil)
        }

        let duration = Double(file.length) / max(file.processingFormat.sampleRate, 1)
        let effectiveSampleRate = 44_100.0
        let fft = fftSize(for: quality)
        
        // Chunk-basierte RAM-Schätzung (nur 30 Sekunden auf einmal)
        let chunkFrames = min(Int(maxChunkSeconds * effectiveSampleRate), Int(file.length))
        let halfFFT = fft / 2 + 1
        let hop = hopSize(for: quality)
        let stftFrames = max(1, (chunkFrames - fft) / hop + 1)
        
        // RAM nur für einen Chunk
        let estimatedRAM = Double(halfFFT * stftFrames * 4 * 6) / (1024 * 1024)  // 6 Arrays
        
        print("[StemSeparator] Song: \(Int(duration))s, Chunk: \(Int(maxChunkSeconds))s, RAM/Chunk: \(Int(estimatedRAM))MB")
        
        var message: String? = nil
        if duration > 180 {
            message = "Langer Song (\(Int(duration/60))min) - dauert etwas länger"
        }

        return (quality, effectiveSampleRate, estimatedRAM, message)
    }

    private func estimatedWorkingSetMB(
        sourceFrames: AVAudioFramePosition,
        sourceSampleRate: Double,
        targetSampleRate: Double,
        fftSize: Int,
        hopSize: Int,
        expectedStemCount: Int
    ) -> Double {
        let estimatedFrames = max(1, Int(Double(sourceFrames) * (targetSampleRate / max(sourceSampleRate, 1))))
        let halfFFT = fftSize / 2 + 1
        let stftFrames = max(1, (estimatedFrames - fftSize) / max(hopSize, 1) + 1)
        let totalBins = max(1, halfFFT * stftFrames)

        // Grobe RAM-Schätzung für Hauptmatrizen + Stem-Masken + Rekonstruktionspuffer
        let spectralArrays = 12 // mag/phase/hpss/masks M+S
        let maskArrays = max(2, expectedStemCount * 2)
        let timeDomainArrays = max(4, expectedStemCount * 2)
        let totalFloatArrays = spectralArrays + maskArrays + timeDomainArrays

        let bytes = Double(totalBins * totalFloatArrays * MemoryLayout<Float>.size)
        return bytes / (1024 * 1024)
    }

    // MARK: - Main Pipeline - MEMORY SAFE VERSION
    // Verwendet Frequenzband-Trennung statt HPSS für iPad-Stabilität

    private func separateSync(audioURL: URL, outputDir: URL, quality: SeparationQuality,
                              progress: ProgressCallback?) -> Bool {
        
        // TIMING: Startzeit für Performance-Messung
        let startTime = CFAbsoluteTimeGetCurrent()
        var lastChunkTime = startTime
        
        func logStep(_ percent: Double, _ message: String) {
            let pct = Int(percent * 100)
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let logMsg = "STEM \(pct)%: \(message) [\(String(format: "%.1f", elapsed))s]"
            print("[StemSeparator] \(logMsg)")
            CrashReporter.shared.log(type: "debug", message: logMsg)
            progress?(percent, message)
        }
        
        func logChunkTiming(_ chunkIdx: Int, _ numChunks: Int) {
            let now = CFAbsoluteTimeGetCurrent()
            let chunkTime = now - lastChunkTime
            let totalElapsed = now - startTime
            let avgPerChunk = totalElapsed / Double(chunkIdx + 1)
            let remaining = avgPerChunk * Double(numChunks - chunkIdx - 1)
            lastChunkTime = now
            
            let msg = "Chunk \(chunkIdx+1)/\(numChunks) in \(String(format: "%.1f", chunkTime))s - ETA: \(String(format: "%.0f", remaining))s"
            print("[StemSeparator] \(msg)")
            CrashReporter.shared.log(type: "debug", message: msg)
        }
        
        do {
            logStep(0.01, "Initialisiere...")
            
            let profile = effectiveProfile(for: audioURL, requested: quality)
            logStep(0.02, "RAM/Chunk: ~\(Int(profile.estimatedRAMMB))MB")
            
            if let msg = profile.message {
                logStep(0.03, msg)
            }

            let fft = fftSize(for: profile.quality)
            let hop = hopSize(for: profile.quality)
            let targetSR = profile.sampleRate

            logStep(0.05, "Lade Audio...")
            let (leftChannel, rightChannel, totalFrames) = try loadAudioChannels(url: audioURL, targetSampleRate: targetSR)
            
            let durationSec = Double(totalFrames) / targetSR
            logStep(0.08, "Audio: \(Int(durationSec))s @ \(Int(targetSR))Hz")

            // DYNAMISCHE INSTRUMENTENERKENNUNG
            // Nur Instrumente die wirklich im Song vorhanden sind werden als Stems ausgegeben
            // Drums = EIN Stem (nicht aufgeteilt in kick/snare/hihat)
            // Gitarre = acoustic ODER electric je nach Erkennung
            //
            // Mögliche Stems (werden nach Energie-Analyse gefiltert):
            // - drums (komplettes Schlagzeug)
            // - bass
            // - vocals  
            // - acoustic_guitar ODER electric_guitar
            // - piano
            // - synthesizer
            // - strings
            // - brass
            // - woodwind
            // - other (nur wenn signifikanter Rest)
            
            // Alle möglichen Instrumente mit Frequenzbereichen für Energie-Analyse
            let allInstruments: [(name: String, lowHz: Float, highHz: Float, isPercussive: Bool, minEnergy: Float)] = [
                ("drums", 20, 16000, true, 0.05),           // Schlagzeug komplett
                ("bass", 30, 300, false, 0.08),             // Bass
                ("vocals", 150, 4500, false, 0.10),         // Gesang
                ("acoustic_guitar", 80, 5000, false, 0.06), // Akustik-Gitarre
                ("electric_guitar", 80, 8000, false, 0.06), // E-Gitarre
                ("piano", 27, 4200, false, 0.05),           // Piano/Keys
                ("synthesizer", 50, 12000, false, 0.04),    // Synthesizer
                ("strings", 200, 8000, false, 0.04),        // Streicher
                ("brass", 80, 6000, false, 0.03),           // Bläser
                ("woodwind", 250, 5000, false, 0.03),       // Holzbläser
            ]
            
            logStep(0.08, "Analysiere Instrumente...")
            
            // ENERGIE-ANALYSE: Welche Instrumente sind im Song vorhanden?
            // Berechne Energie pro Frequenzband für einen kurzen Sample (erste 10 Sekunden)
            let analyseSamples = min(totalFrames, Int(10.0 * targetSR))
            let analyseChunkL = Array(leftChannel[0..<analyseSamples])
            let analyseChunkR = Array(rightChannel[0..<analyseSamples])
            
            // Mid-Signal für Analyse
            var analyseMid = [Float](repeating: 0, count: analyseSamples)
            var half: Float = 0.5
            vDSP_vadd(analyseChunkL, 1, analyseChunkR, 1, &analyseMid, 1, vDSP_Length(analyseSamples))
            vDSP_vsmul(analyseMid, 1, &half, &analyseMid, 1, vDSP_Length(analyseSamples))
            
            // STFT für Analyse
            let analyseResult = stft(samples: analyseMid, fftSize: fft, hopSize: hop)
            let analyseFrames = analyseResult.frameCount
            let analyseBins = fft / 2 + 1
            
            // binHz muss HIER definiert werden (vor der Energie-Analyse)
            let binHz = Float(targetSR) / Float(fft)
            
            // Berechne Gesamtenergie
            var totalEnergy: Float = 0
            vDSP_sve(analyseResult.magnitudes, 1, &totalEnergy, vDSP_Length(analyseResult.magnitudes.count))
            totalEnergy = max(totalEnergy, 0.0001)
            
            // Erkenne vorhandene Instrumente basierend auf Energie im Frequenzband
            var detectedInstruments: [(name: String, energy: Float, lowHz: Float, highHz: Float, isPercussive: Bool)] = []
            
            for inst in allInstruments {
                let lowBin = max(0, Int(inst.lowHz / binHz))
                let highBin = min(analyseBins - 1, Int(inst.highHz / binHz))
                
                var bandEnergy: Float = 0
                for frame in 0..<analyseFrames {
                    let frameOffset = frame * analyseBins
                    for bin in lowBin...highBin {
                        bandEnergy += analyseResult.magnitudes[frameOffset + bin]
                    }
                }
                
                let energyRatio = bandEnergy / totalEnergy
                
                // Nur hinzufügen wenn genug Energie vorhanden
                if energyRatio > inst.minEnergy {
                    detectedInstruments.append((inst.name, energyRatio, inst.lowHz, inst.highHz, inst.isPercussive))
                    print("[StemSeparator] Erkannt: \(inst.name) (Energie: \(String(format: "%.1f", energyRatio * 100))%)")
                }
            }
            
            // Entferne Duplikate: Wenn acoustic UND electric guitar erkannt, behalte die mit mehr Energie
            if let acousticIdx = detectedInstruments.firstIndex(where: { $0.name == "acoustic_guitar" }),
               let electricIdx = detectedInstruments.firstIndex(where: { $0.name == "electric_guitar" }) {
                if detectedInstruments[acousticIdx].energy > detectedInstruments[electricIdx].energy {
                    detectedInstruments.remove(at: electricIdx)
                } else {
                    detectedInstruments.remove(at: acousticIdx)
                }
            }
            
            // Sortiere nach Energie (wichtigste zuerst)
            detectedInstruments.sort { $0.energy > $1.energy }
            
            // Mindestens 2 Stems, maximal 8
            if detectedInstruments.count < 2 {
                // Fallback: Mindestens drums und other
                detectedInstruments = [
                    ("drums", 0.3, 20, 16000, true),
                    ("other", 0.7, 20, 20000, false)
                ]
            } else if detectedInstruments.count > 8 {
                detectedInstruments = Array(detectedInstruments.prefix(8))
            }
            
            // Füge "other" hinzu für den Rest
            detectedInstruments.append(("other", 0.1, 20, 20000, false))
            
            let stemNames = detectedInstruments.map { $0.name }
            detectedStemNames = stemNames
            
            logStep(0.12, "Erkannte Instrumente: \(stemNames.joined(separator: ", "))")
            
            // Prüfe Cache
            if stemsCached(in: outputDir, names: stemNames) {
                logStep(1.0, "Cache gefunden")
                return true
            }

            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            
            let halfFFT = fft / 2 + 1
            // binHz wurde bereits oben definiert
            
            logStep(0.10, "FFT vorbereiten (FFT=\(fft), \(stemNames.count) Stems)...")
            
            // Chunk-Größe: 30 Sekunden
            let chunkSamples = Int(maxChunkSeconds * targetSR)
            let numChunks = (totalFrames + chunkSamples - 1) / chunkSamples
            
            logStep(0.12, "\(numChunks) Chunks à \(Int(maxChunkSeconds))s")
            
            // Ausgabe-Arrays für ALLE Stems - verwende vDSP für schnelle Initialisierung
            var stemOutputsL: [[Float]] = stemNames.map { _ in [Float](repeating: 0, count: totalFrames) }
            var stemOutputsR: [[Float]] = stemNames.map { _ in [Float](repeating: 0, count: totalFrames) }
            
            for chunkIdx in 0..<numChunks {
                let chunkProgress = 0.15 + 0.60 * Double(chunkIdx) / Double(numChunks)
                logStep(chunkProgress, "Chunk \(chunkIdx + 1)/\(numChunks)...")
                
                autoreleasepool {
                    let startSample = chunkIdx * chunkSamples
                    let endSample = min(startSample + chunkSamples, totalFrames)
                    let chunkLength = endSample - startSample
                    
                    // Extrahiere Chunk - OPTIMIERT mit Slice statt Array-Kopie
                    let chunkL = Array(leftChannel[startSample..<endSample])
                    let chunkR = Array(rightChannel[startSample..<endSample])
                    
                    // Mid/Side - OPTIMIERT mit vDSP
                    var midChunk = [Float](repeating: 0, count: chunkLength)
                    var sideChunk = [Float](repeating: 0, count: chunkLength)
                    var half: Float = 0.5
                    vDSP_vadd(chunkL, 1, chunkR, 1, &midChunk, 1, vDSP_Length(chunkLength))
                    vDSP_vsmul(midChunk, 1, &half, &midChunk, 1, vDSP_Length(chunkLength))
                    vDSP_vsub(chunkR, 1, chunkL, 1, &sideChunk, 1, vDSP_Length(chunkLength))
                    vDSP_vsmul(sideChunk, 1, &half, &sideChunk, 1, vDSP_Length(chunkLength))
                    
                    // STFT für diesen Chunk
                    let midResult = stft(samples: midChunk, fftSize: fft, hopSize: hop)
                    let sideResult = stft(samples: sideChunk, fftSize: fft, hopSize: hop)
                    
                    let numFrames = midResult.frameCount
                    let totalBins = halfFFT * numFrames
                    
                    // OPTIMIERT: Berechne Frame-Energien mit vDSP
                    var frameEnergies = [Float](repeating: 0, count: numFrames)
                    for frame in 0..<numFrames {
                        let startIdx = frame * halfFFT
                        var sumSq: Float = 0
                        vDSP_svesq(Array(midResult.magnitudes[startIdx..<startIdx+halfFFT]), 1, &sumSq, vDSP_Length(halfFFT))
                        frameEnergies[frame] = sqrt(sumSq)
                    }
                    
                    // Durchschnittliche Energie mit vDSP
                    var avgEnergy: Float = 0
                    vDSP_meanv(frameEnergies, 1, &avgEnergy, vDSP_Length(numFrames))
                    let transientThreshold = avgEnergy * 1.5
                    
                    // PARALLEL: Alle Stems gleichzeitig auf verschiedenen CPU-Kernen verarbeiten
                    // Mit 1250MB RAM (A13 Chip Limit) können wir das sicher tun
                    let stemCount = stemNames.count
                    
                    // Vorberechne Stereo-Width Array mit vDSP (SCHNELL!)
                    var stereoWidth = [Float](repeating: 0, count: totalBins)
                    var tempDiv = [Float](repeating: 0.0001, count: totalBins)
                    vDSP_vmax(midResult.magnitudes, 1, tempDiv, 1, &tempDiv, 1, vDSP_Length(totalBins))
                    vDSP_vdiv(tempDiv, 1, sideResult.magnitudes, 1, &stereoWidth, 1, vDSP_Length(totalBins))
                    
                    // Thread-sichere temporäre Arrays für parallele Verarbeitung
                    var tempStemMidResults = [[Float]](repeating: [Float](), count: stemCount)
                    var tempStemSideResults = [[Float]](repeating: [Float](), count: stemCount)
                    
                    // PARALLEL mit GCD - alle Stems gleichzeitig
                    // DYNAMISCH basierend auf erkannten Instrumenten!
                    DispatchQueue.concurrentPerform(iterations: stemCount) { stemIdx in
                        autoreleasepool {
                            let instrument = detectedInstruments[stemIdx]
                            let instName = instrument.name
                            let lowBin = max(0, Int(instrument.lowHz / binHz))
                            let highBin = min(halfFFT - 1, Int(instrument.highHz / binHz))
                            let isPercussive = instrument.isPercussive
                            
                            var mask = [Float](repeating: 0, count: totalBins)
                            
                            // Dynamische Masken-Berechnung basierend auf Instrument-Typ
                            for frame in 0..<numFrames {
                                let frameOffset = frame * halfFFT
                                let isTransient = frameEnergies[frame] > transientThreshold
                                
                                // Basis-Faktor je nach Instrument
                                let baseFactor: Float
                                let transientBoost: Float
                                let stereoFactor: Float
                                
                                switch instName {
                                case "drums":
                                    // Drums: Gesamtes Spektrum, bevorzugt Transienten
                                    baseFactor = 0.75
                                    transientBoost = isTransient ? 1.4 : 0.7
                                    stereoFactor = 1.0 // Drums sind meist mono/center
                                    
                                case "bass":
                                    baseFactor = 0.8
                                    transientBoost = isTransient ? 0.8 : 1.2
                                    stereoFactor = 1.0 // Bass ist meist mono
                                    
                                case "vocals":
                                    baseFactor = 0.75
                                    transientBoost = isTransient ? 0.85 : 1.15
                                    stereoFactor = 1.0 // Vocals meist center
                                    
                                case "acoustic_guitar":
                                    baseFactor = 0.65
                                    transientBoost = isTransient ? 1.1 : 0.95
                                    stereoFactor = 1.1 // Leicht breiteres Stereo
                                    
                                case "electric_guitar":
                                    baseFactor = 0.6
                                    transientBoost = isTransient ? 1.0 : 1.0
                                    stereoFactor = 1.3 // E-Gitarre oft breit gepannt
                                    
                                case "piano":
                                    baseFactor = 0.6
                                    transientBoost = isTransient ? 1.1 : 0.95
                                    stereoFactor = 1.2
                                    
                                case "synthesizer":
                                    baseFactor = 0.55
                                    transientBoost = isTransient ? 0.9 : 1.1
                                    stereoFactor = 1.4 // Synths oft sehr breit
                                    
                                case "strings":
                                    baseFactor = 0.5
                                    transientBoost = isTransient ? 0.7 : 1.3
                                    stereoFactor = 1.3
                                    
                                case "brass":
                                    baseFactor = 0.55
                                    transientBoost = isTransient ? 1.2 : 0.9
                                    stereoFactor = 1.1
                                    
                                case "woodwind":
                                    baseFactor = 0.5
                                    transientBoost = isTransient ? 0.9 : 1.1
                                    stereoFactor = 1.0
                                    
                                default: // "other"
                                    baseFactor = 0.3
                                    transientBoost = 1.0
                                    stereoFactor = 1.0
                                }
                                
                                // Wende Maske nur auf relevante Frequenz-Bins an
                                for bin in lowBin...highBin {
                                    let idx = frameOffset + bin
                                    let sw = stereoWidth[idx]
                                    
                                    // Stereo-Gewichtung: Breite Instrumente bei hohem Stereo-Width bevorzugen
                                    let stereoWeight: Float
                                    if stereoFactor > 1.0 {
                                        stereoWeight = sw > 0.3 ? stereoFactor : 0.7
                                    } else {
                                        stereoWeight = sw < 0.3 ? 1.2 : 0.6
                                    }
                                    
                                    mask[idx] = baseFactor * transientBoost * stereoWeight
                                }
                            }
                            
                            // ISTFT für diesen Stem
                            let maskedMidMag = self.applyMask(magnitudes: midResult.magnitudes, mask: mask, count: totalBins)
                            let maskedSideMag = self.applyMask(magnitudes: sideResult.magnitudes, mask: mask, count: totalBins)
                            
                            let stemMid = self.istft(magnitudes: maskedMidMag, phases: midResult.phases, frames: numFrames, originalLength: chunkLength, fftSize: fft, hopSize: hop)
                            let stemSide = self.istft(magnitudes: maskedSideMag, phases: sideResult.phases, frames: numFrames, originalLength: chunkLength, fftSize: fft, hopSize: hop)
                            
                            tempStemMidResults[stemIdx] = stemMid
                            tempStemSideResults[stemIdx] = stemSide
                        }
                    }
                    
                    // Kopiere Ergebnisse in Output-Arrays (sequentiell, da Schreibzugriff)
                    for stemIdx in 0..<stemCount {
                        let stemMid = tempStemMidResults[stemIdx]
                        let stemSide = tempStemSideResults[stemIdx]
                        for i in 0..<chunkLength {
                            let outIdx = startSample + i
                            stemOutputsL[stemIdx][outIdx] = stemMid[i] + stemSide[i]
                            stemOutputsR[stemIdx][outIdx] = stemMid[i] - stemSide[i]
                        }
                    }
                }
                
                // Timing-Log für diesen Chunk
                logChunkTiming(chunkIdx, numChunks)
                CrashReporter.shared.logMemoryUsage(context: "Nach Chunk \(chunkIdx + 1)")
            }
            
            // Finale Zeitanzeige
            let totalTime = CFAbsoluteTimeGetCurrent() - startTime
            logStep(0.78, "Schreibe \(stemNames.count) Stems... (Gesamt: \(String(format: "%.1f", totalTime))s)")
            
            // Schreibe alle Stems
            for (i, name) in stemNames.enumerated() {
                let url = outputDir.appendingPathComponent("\(name).wav")
                try writeWavStereo(left: stemOutputsL[i], right: stemOutputsR[i], sampleRate: targetSR, to: url)
                logStep(0.78 + 0.20 * Double(i + 1) / Double(stemNames.count), "\(name) ✓")
            }
            
            logStep(1.0, "Fertig: \(stemNames.count) Stems")
            return true

        } catch {
            let errorMsg = "FEHLER: \(error.localizedDescription)"
            CrashReporter.shared.log(type: "error", message: errorMsg)
            print("[StemSeparator] \(errorMsg)")
            progress?(0.0, errorMsg)
            return fallbackCopy(audioURL: audioURL, outputDir: outputDir)
        }
    }
    
    // MARK: - Original HPSS Pipeline (Deaktiviert - zu RAM-intensiv für iPad)
    // Der alte HPSS-basierte Algorithmus wurde durch Frequenzband-Trennung ersetzt.
    // Bei Bedarf kann der Code reaktiviert werden, aber nur für Geräte mit >8GB RAM.

    // MARK: - Dynamic Instrument Detection

    private enum DetectionModel: String {
        case dynamicV8 = "dynamic-v8"
        case exhaustiveV9 = "exhaustive-v9"
    }

    private func detectInstrumentsWithFallback(
        magnitudes: [Float], magnitudesSide: [Float],
        harmonicMask: [Float], percussiveMask: [Float],
        freqBins: Int, frames: Int, sr: Float, fftSize: Int,
        quality: SeparationQuality
    ) -> (model: DetectionModel, instruments: [DetectedInstrument]) {
        let primary = detectInstrumentsDynamicV8(
            magnitudes: magnitudes,
            magnitudesSide: magnitudesSide,
            harmonicMask: harmonicMask,
            percussiveMask: percussiveMask,
            freqBins: freqBins,
            frames: frames,
            sr: sr,
            fftSize: fftSize,
            quality: quality
        )

        let primaryCoverage = primary.reduce(0) { $0 + $1.energyRatio }
        let shouldFallback = primary.count < 6 || primaryCoverage < 1.05
        guard shouldFallback else {
            return (.dynamicV8, primary)
        }

        let fallback = detectInstrumentsExhaustiveV9(
            magnitudes: magnitudes,
            magnitudesSide: magnitudesSide,
            harmonicMask: harmonicMask,
            percussiveMask: percussiveMask,
            freqBins: freqBins,
            frames: frames,
            sr: sr,
            fftSize: fftSize
        )

        print("[StemSeparator] Fallback model triggered (primary=\(primary.count), fallback=\(fallback.count))")
        if fallback.count >= primary.count {
            return (.exhaustiveV9, fallback)
        }
        return (.dynamicV8, primary)
    }

    private func detectInstrumentsDynamicV8(
        magnitudes: [Float], magnitudesSide: [Float],
        harmonicMask: [Float], percussiveMask: [Float],
        freqBins: Int, frames: Int, sr: Float, fftSize: Int,
        quality: SeparationQuality
    ) -> [DetectedInstrument] {

        let binWidth = sr / Float(fftSize)
        var instruments: [DetectedInstrument] = []

        // --- Step 1: Spectral Flux per frequency band (Onset detection) ---
        var bandFlux: [Float] = []       // average spectral flux per band
        var bandEnergy: [Float] = []     // total energy per band
        var bandPercRatio: [Float] = []  // ratio of percussive vs harmonic energy

        for band in Self.analysiBands {
            let lowBin = max(0, Int(band.lowHz / binWidth))
            let highBin = min(freqBins - 1, Int(band.highHz / binWidth))
            guard highBin > lowBin else {
                bandFlux.append(0); bandEnergy.append(0); bandPercRatio.append(0)
                continue
            }

            var totalFlux: Float = 0
            var totalEnergy: Float = 0
            var percEnergy: Float = 0
            var harmEnergy: Float = 0

            for f in 1..<frames {
                let currOffset = f * freqBins
                let prevOffset = (f - 1) * freqBins
                for b in lowBin...highBin {
                    let diff = magnitudes[currOffset + b] - magnitudes[prevOffset + b]
                    totalFlux += max(0, diff)  // half-wave rectified flux
                    totalEnergy += magnitudes[currOffset + b] * magnitudes[currOffset + b]
                    percEnergy += percussiveMask[currOffset + b] * magnitudes[currOffset + b]
                    harmEnergy += harmonicMask[currOffset + b] * magnitudes[currOffset + b]
                }
            }

            let bandBins = Float(highBin - lowBin + 1)
            let frameFloat = Float(max(1, frames - 1))
            bandFlux.append(totalFlux / (bandBins * frameFloat))
            bandEnergy.append(totalEnergy / (bandBins * frameFloat))
            let totalHP = percEnergy + harmEnergy + 1e-10
            bandPercRatio.append(percEnergy / totalHP)
        }

        // --- Step 2: Identify active instruments from band analysis ---
        let totalEnergy = bandEnergy.reduce(0, +) + 1e-10

        // Mid/Side energy ratio per band for stereo positioning
        var bandStereo: [Float] = []
        for band in Self.analysiBands {
            let lowBin = max(0, Int(band.lowHz / binWidth))
            let highBin = min(freqBins - 1, Int(band.highHz / binWidth))
            guard highBin > lowBin else { bandStereo.append(0); continue }

            var midE: Float = 0, sideE: Float = 0
            for f in 0..<frames {
                let offset = f * freqBins
                for b in lowBin...highBin {
                    midE += magnitudes[offset + b] * magnitudes[offset + b]
                    sideE += magnitudesSide[offset + b] * magnitudesSide[offset + b]
                }
            }
            let total = midE + sideE + 1e-10
            bandStereo.append((sideE - midE) / total)
        }

        print("[StemSeparator] Band energies: \(bandEnergy.map { String(format: "%.4f", $0 / totalEnergy) })")
        print("[StemSeparator] Band perc ratios: \(bandPercRatio.map { String(format: "%.2f", $0) })")

        // --- Step 3: IMMER mindestens 4 Basis-Stems (Drums, Bass, Vocals, Melodie) ---
        // Plus dynamische Extras bei höherer Qualität

        // Drums: Percussive content in low frequencies
        instruments.append(DetectedInstrument(
            name: "Drums", category: "drums",
            freqRange: 20...300, isPercussive: true,
            stereoBias: bandStereo[0],
            energyRatio: (bandEnergy[0] + bandEnergy[1]) / totalEnergy
        ))

        // Bass: Harmonic content in sub-bass + bass range
        instruments.append(DetectedInstrument(
            name: "Bass", category: "bass",
            freqRange: 20...300, isPercussive: false,
            stereoBias: 0,
            energyRatio: (bandEnergy[0] + bandEnergy[1]) / totalEnergy
        ))

        // Vocals: Mid + upper-mid harmonic content
        let vocalEnergy = (bandEnergy[3] + bandEnergy[4]) / totalEnergy
        instruments.append(DetectedInstrument(
            name: "Vocals", category: "vocals",
            freqRange: 200...5000, isPercussive: false,
            stereoBias: 0,
            energyRatio: vocalEnergy
        ))

        // Melodie / Instrumente: Low-mid to presence
        let melodieEnergy = (bandEnergy[2] + bandEnergy[3] + bandEnergy[4]) / totalEnergy
        instruments.append(DetectedInstrument(
            name: "Melodie", category: "guitar",
            freqRange: 250...8000, isPercussive: false,
            stereoBias: bandStereo[2],
            energyRatio: melodieEnergy
        ))

        // --- Dynamische Extras (nur bei standard/hq) ---
        if quality != .fast {
            // Keys/Synth: wenn mid-range Energy hoch und moderate percussive ratio
            let keysEnergy = (bandEnergy[2] + bandEnergy[3]) / totalEnergy
            let keysPerc = (bandPercRatio[2] + bandPercRatio[3]) / 2.0
            if keysEnergy > 0.01 && keysPerc > 0.15 && keysPerc < 0.6 {
                instruments.append(DetectedInstrument(
                    name: "Keys / Synth", category: "synth_keys",
                    freqRange: 180...10000, isPercussive: false,
                    stereoBias: bandStereo[3], energyRatio: keysEnergy
                ))
            }

            // FX/Ambient: Höhen
            let fxEnergy = (bandEnergy[5] + bandEnergy[6]) / totalEnergy
            if fxEnergy > 0.005 {
                instruments.append(DetectedInstrument(
                    name: "FX / Ambient", category: "fx_ambient",
                    freqRange: 5000...20000, isPercussive: false,
                    stereoBias: bandStereo[6], energyRatio: fxEnergy
                ))
            }
        }

        // Remove duplicate categories
        var seen = Set<String>()
        instruments = instruments.filter { inst in
            if seen.contains(inst.category) { return false }
            seen.insert(inst.category)
            return true
        }

        return instruments
    }

    private func detectInstrumentsExhaustiveV9(
        magnitudes: [Float], magnitudesSide: [Float],
        harmonicMask: [Float], percussiveMask: [Float],
        freqBins: Int, frames: Int, sr: Float, fftSize: Int
    ) -> [DetectedInstrument] {
        let specs: [(name: String, category: String, range: ClosedRange<Float>, percussive: Bool, threshold: Float)] = [
            ("Drums", "drums", 20...14000, true, 0.010),
            ("Bass", "bass", 20...260, false, 0.008),
            ("Guitar", "guitar", 180...2800, false, 0.006),
            ("Vocals", "vocals", 180...7000, false, 0.006),
            ("Keys", "synth_keys", 220...10000, false, 0.004),
            ("Strings", "strings", 280...9000, false, 0.003),
            ("Brass", "brass", 350...6500, false, 0.003),
            ("FX", "fx_ambient", 5000...20000, false, 0.002)
        ]

        let totalBins = max(1, freqBins * frames)
        var totalEnergy: Float = 0
        for i in 0..<totalBins {
            totalEnergy += magnitudes[i] * magnitudes[i]
        }
        totalEnergy = max(totalEnergy, 1e-10)

        var instruments: [DetectedInstrument] = []

        for spec in specs {
            let response = spectralResponse(
                range: spec.range,
                magnitudes: magnitudes,
                magnitudesSide: magnitudesSide,
                harmonicMask: harmonicMask,
                percussiveMask: percussiveMask,
                freqBins: freqBins,
                frames: frames,
                sr: sr,
                fftSize: fftSize,
                totalEnergy: totalEnergy,
                percussive: spec.percussive
            )

            if response.energyRatio >= spec.threshold {
                instruments.append(DetectedInstrument(
                    name: spec.name,
                    category: spec.category,
                    freqRange: spec.range,
                    isPercussive: spec.percussive,
                    stereoBias: response.stereoBias,
                    energyRatio: response.energyRatio
                ))
            }
        }

        if !instruments.contains(where: { $0.category == "drums" }) {
            instruments.append(DetectedInstrument(name: "Drums", category: "drums", freqRange: 20...14000, isPercussive: true, stereoBias: 0, energyRatio: 0.01))
        }
        if !instruments.contains(where: { $0.category == "bass" }) {
            instruments.append(DetectedInstrument(name: "Bass", category: "bass", freqRange: 20...260, isPercussive: false, stereoBias: 0, energyRatio: 0.01))
        }
        if !instruments.contains(where: { $0.category == "vocals" }) {
            instruments.append(DetectedInstrument(name: "Vocals", category: "vocals", freqRange: 180...7000, isPercussive: false, stereoBias: 0, energyRatio: 0.01))
        }
        if !instruments.contains(where: { $0.category == "guitar" }) {
            instruments.append(DetectedInstrument(name: "Melodie", category: "guitar", freqRange: 180...2800, isPercussive: false, stereoBias: 0, energyRatio: 0.01))
        }

        var seen = Set<String>()
        instruments = instruments.filter { inst in
            if seen.contains(inst.category) { return false }
            seen.insert(inst.category)
            return true
        }

        return instruments
    }

    private func spectralResponse(
        range: ClosedRange<Float>,
        magnitudes: [Float], magnitudesSide: [Float],
        harmonicMask: [Float], percussiveMask: [Float],
        freqBins: Int, frames: Int, sr: Float, fftSize: Int,
        totalEnergy: Float,
        percussive: Bool
    ) -> (energyRatio: Float, stereoBias: Float) {
        let binWidth = sr / Float(fftSize)
        let lowBin = max(0, Int(range.lowerBound / binWidth))
        let highBin = min(freqBins - 1, Int(range.upperBound / binWidth))
        guard highBin > lowBin else { return (0, 0) }

        var midEnergy: Float = 0
        var sideEnergy: Float = 0

        for f in 0..<frames {
            let offset = f * freqBins
            for b in lowBin...highBin {
                let idx = offset + b
                let mag = magnitudes[idx]
                let mask = percussive ? percussiveMask[idx] : harmonicMask[idx]
                let weighted = mag * mag * mask
                midEnergy += weighted
                sideEnergy += magnitudesSide[idx] * magnitudesSide[idx]
            }
        }

        let ratio = midEnergy / totalEnergy
        let stereo = (sideEnergy - midEnergy) / (sideEnergy + midEnergy + 1e-10)
        return (ratio, stereo)
    }


    // MARK: - Build Adaptive Masks

    private func buildAdaptiveMasks(
        for instruments: [DetectedInstrument],
        hMaskM: [Float], pMaskM: [Float],
        hMaskS: [Float], pMaskS: [Float],
        freqBins: Int, frames: Int, sr: Float, fftSize: Int,
        totalBins: Int
    ) -> ([[Float]], [[Float]]) {

        var stemMidMasks: [[Float]] = []
        var stemSideMasks: [[Float]] = []

        for inst in instruments {
            // Build frequency band mask for this instrument
            let bandMask1D = smoothBandPassMask(
                lowHz: inst.freqRange.lowerBound,
                highHz: inst.freqRange.upperBound,
                transitionHz: (inst.freqRange.upperBound - inst.freqRange.lowerBound) * 0.1,
                freqBins: freqBins, sr: sr, fftSize: fftSize
            )
            let bandMask2D = broadcastMask(bandMask1D, freqBins: freqBins, frames: frames)

            if inst.isPercussive {
                // Percussive instruments: use percussive mask weighted by band
                let midMask = multiplyMasks(pMaskM, bandMask2D, count: totalBins)
                let sideMask = multiplyMasks(pMaskS, bandMask2D, count: totalBins)
                stemMidMasks.append(midMask)
                stemSideMasks.append(sideMask)
            } else {
                // Harmonic instruments: use harmonic mask weighted by band
                let midMask = multiplyMasks(hMaskM, bandMask2D, count: totalBins)

                // Stereo positioning: instruments near center get less side signal
                let sideScale = max(0.05, min(1.0, abs(inst.stereoBias) + 0.1))
                let sideMask = scaleMask(
                    multiplyMasks(hMaskS, bandMask2D, count: totalBins),
                    by: sideScale, count: totalBins
                )

                stemMidMasks.append(midMask)
                stemSideMasks.append(sideMask)
            }
        }

        return (stemMidMasks, stemSideMasks)
    }

    // MARK: - STFT

    private func stft(samples: [Float], fftSize: Int, hopSize: Int) -> (magnitudes: [Float], phases: [Float], frameCount: Int) {
        let halfFFT = fftSize / 2 + 1
        let halfN = fftSize / 2
        let log2n = vDSP_Length(log2(Float(fftSize)))

        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return ([], [], 0)
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let frameCount = max(1, (samples.count - fftSize) / hopSize + 1)
        var allMagnitudes = [Float](repeating: 0, count: halfFFT * frameCount)
        var allPhases = [Float](repeating: 0, count: halfFFT * frameCount)

        DispatchQueue.concurrentPerform(iterations: frameCount) { f in
            let start = f * hopSize
            let end = min(start + fftSize, samples.count)

            var frame = [Float](repeating: 0, count: fftSize)
            var realp = [Float](repeating: 0, count: halfN)
            var imagp = [Float](repeating: 0, count: halfN)

            let copyCount = end - start
            frame.withUnsafeMutableBufferPointer { dst in
                samples.withUnsafeBufferPointer { src in
                    memcpy(dst.baseAddress!, src.baseAddress! + start, copyCount * MemoryLayout<Float>.size)
                }
            }

            vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(fftSize))

            realp.withUnsafeMutableBufferPointer { realBuf in
                imagp.withUnsafeMutableBufferPointer { imagBuf in
                    var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    frame.withUnsafeBufferPointer { frameBuf in
                        frameBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { ptr in
                            vDSP_ctoz(ptr, 2, &split, 1, vDSP_Length(halfN))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                    let baseIdx = f * halfFFT
                    withUnsafeMutablePointer(to: &allMagnitudes[baseIdx]) { magPtr in
                        vDSP_zvabs(&split, 1, magPtr, 1, vDSP_Length(halfN))
                    }
                    withUnsafeMutablePointer(to: &allPhases[baseIdx]) { phasePtr in
                        vDSP_zvphas(&split, 1, phasePtr, 1, vDSP_Length(halfN))
                    }
                    allMagnitudes[baseIdx + halfN] = abs(imagBuf[0])
                    allPhases[baseIdx + halfN] = imagBuf[0] >= 0 ? 0 : .pi
                    allMagnitudes[baseIdx] = abs(realBuf[0])
                    allPhases[baseIdx] = realBuf[0] >= 0 ? 0 : .pi
                }
            }
        }
        return (allMagnitudes, allPhases, frameCount)
    }

    // MARK: - ISTFT (Overlap-Add)

    private func istft(magnitudes: [Float], phases: [Float], frames: Int, originalLength: Int,
                       fftSize: Int, hopSize: Int) -> [Float] {
        let halfFFT = fftSize / 2 + 1
        let halfN = fftSize / 2
        let log2n = vDSP_Length(log2(Float(fftSize)))

        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return [Float](repeating: 0, count: originalLength)
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let outputLength = (frames - 1) * hopSize + fftSize
        let segmentSize = max(fftSize, hopSize * 8)
        let numSegments = max(1, (outputLength + segmentSize - 1) / segmentSize)
        let locks = (0..<numSegments).map { _ in NSLock() }

        var output = [Float](repeating: 0, count: outputLength)
        var windowSum = [Float](repeating: 0, count: outputLength)

        DispatchQueue.concurrentPerform(iterations: frames) { f in
            var realp = [Float](repeating: 0, count: halfN)
            var imagp = [Float](repeating: 0, count: halfN)
            var localFrame = [Float](repeating: 0, count: fftSize)

            let baseIdx = f * halfFFT
            realp[0] = magnitudes[baseIdx] * cosf(phases[baseIdx])
            imagp[0] = magnitudes[baseIdx + halfN] * cosf(phases[baseIdx + halfN])

            for k in 1..<halfN {
                let mag = magnitudes[baseIdx + k]
                let phase = phases[baseIdx + k]
                realp[k] = mag * cosf(phase)
                imagp[k] = mag * sinf(phase)
            }

            realp.withUnsafeMutableBufferPointer { realBuf in
                imagp.withUnsafeMutableBufferPointer { imagBuf in
                    var split = DSPSplitComplex(realp: realBuf.baseAddress!, imagp: imagBuf.baseAddress!)
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_INVERSE))

                    localFrame.withUnsafeMutableBufferPointer { frameBuf in
                        frameBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { ptr in
                            vDSP_ztoc(&split, 1, ptr, 2, vDSP_Length(halfN))
                        }
                    }

                    var scale = 1.0 / Float(fftSize * 2)
                    vDSP_vsmul(localFrame, 1, &scale, &localFrame, 1, vDSP_Length(fftSize))
                    vDSP_vmul(localFrame, 1, window, 1, &localFrame, 1, vDSP_Length(fftSize))

                    let outStart = f * hopSize
                    let outEnd = min(outStart + fftSize, outputLength)
                    let startSegment = outStart / segmentSize
                    let endSegment = min((outEnd - 1) / segmentSize, numSegments - 1)

                    for s in startSegment...endSegment { locks[s].lock() }
                    for i in 0..<fftSize where outStart + i < outputLength {
                        output[outStart + i] += localFrame[i]
                        windowSum[outStart + i] += window[i] * window[i]
                    }
                    for s in (startSegment...endSegment).reversed() { locks[s].unlock() }
                }
            }
        }

        for i in 0..<min(outputLength, originalLength) {
            if windowSum[i] > 1e-8 { output[i] /= windowSum[i] }
        }

        if output.count > originalLength {
            return Array(output.prefix(originalLength))
        } else if output.count < originalLength {
            return output + [Float](repeating: 0, count: originalLength - output.count)
        }
        return output
    }

    // MARK: - Median Filters

    private func medianFilterTime(_ mags: [Float], freqBins: Int, frames: Int, kernel: Int) -> [Float] {
        var result = [Float](repeating: 0, count: freqBins * frames)
        let halfK = kernel / 2

        DispatchQueue.concurrentPerform(iterations: freqBins) { b in
            var window = [Float](repeating: 0, count: kernel)

            for f in 0..<frames {
                let lo = max(0, f - halfK)
                let hi = min(frames - 1, f + halfK)
                let count = hi - lo + 1

                for i in 0..<count {
                    window[i] = mags[(lo + i) * freqBins + b]
                }

                var sortCount = vDSP_Length(count)
                vDSP_vsort(&window, sortCount, 1)

                result[f * freqBins + b] = window[count / 2]
            }
        }
        return result
    }

    private func medianFilterFreq(_ mags: [Float], freqBins: Int, frames: Int, kernel: Int) -> [Float] {
        var result = [Float](repeating: 0, count: freqBins * frames)
        let halfK = kernel / 2

        DispatchQueue.concurrentPerform(iterations: frames) { f in
            var window = [Float](repeating: 0, count: kernel)
            let offset = f * freqBins

            for b in 0..<freqBins {
                let lo = max(0, b - halfK)
                let hi = min(freqBins - 1, b + halfK)
                let count = hi - lo + 1

                window.withUnsafeMutableBufferPointer { dst in
                    mags.withUnsafeBufferPointer { src in
                        memcpy(dst.baseAddress!, src.baseAddress! + offset + lo, count * MemoryLayout<Float>.size)
                    }
                }

                var sortCount = vDSP_Length(count)
                vDSP_vsort(&window, sortCount, 1)

                result[offset + b] = window[count / 2]
            }
        }
        return result
    }

    // MARK: - Wiener Masks

    private func wienerMasks(harmonic: [Float], percussive: [Float], freqBins: Int, frames: Int,
                             power p: Float) -> ([Float], [Float]) {
        let count = freqBins * frames
        var hMask = [Float](repeating: 0, count: count)
        var pMask = [Float](repeating: 0, count: count)

        if abs(p - 2.0) < 1e-4 {
            var hPow = [Float](repeating: 0, count: count)
            var pPow = [Float](repeating: 0, count: count)
            var total = [Float](repeating: 0, count: count)

            vDSP_vsq(harmonic, 1, &hPow, 1, vDSP_Length(count))
            vDSP_vsq(percussive, 1, &pPow, 1, vDSP_Length(count))
            vDSP_vadd(hPow, 1, pPow, 1, &total, 1, vDSP_Length(count))
            var eps: Float = 1e-10
            vDSP_vsadd(total, 1, &eps, &total, 1, vDSP_Length(count))
            vDSP_vdiv(total, 1, hPow, 1, &hMask, 1, vDSP_Length(count))
            vDSP_vdiv(total, 1, pPow, 1, &pMask, 1, vDSP_Length(count))
        } else {
            DispatchQueue.concurrentPerform(iterations: count / 4096 + 1) { chunk in
                let start = chunk * 4096
                let end = min(start + 4096, count)
                for i in start..<end {
                    let hPow = powf(harmonic[i], p)
                    let pPow = powf(percussive[i], p)
                    let total = hPow + pPow + 1e-10
                    hMask[i] = hPow / total
                    pMask[i] = pPow / total
                }
            }
        }
        return (hMask, pMask)
    }

    // MARK: - Mask Utilities

    private func applyMask(magnitudes: [Float], mask: [Float], count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        vDSP_vmul(magnitudes, 1, mask, 1, &result, 1, vDSP_Length(count))
        return result
    }

    private func smoothLowPassMask(cutoffHz: Float, transitionHz: Float, freqBins: Int, sr: Float, fftSize: Int) -> [Float] {
        var mask = [Float](repeating: 0, count: freqBins)
        let binWidth = sr / Float(fftSize)
        let steepness: Float = 6.0 / max(transitionHz, 1.0)
        for b in 0..<freqBins {
            mask[b] = 1.0 / (1.0 + expf(steepness * (Float(b) * binWidth - cutoffHz)))
        }
        return mask
    }

    private func smoothHighPassMask(cutoffHz: Float, transitionHz: Float, freqBins: Int, sr: Float, fftSize: Int) -> [Float] {
        var mask = [Float](repeating: 0, count: freqBins)
        let binWidth = sr / Float(fftSize)
        let steepness: Float = 6.0 / max(transitionHz, 1.0)
        for b in 0..<freqBins {
            mask[b] = 1.0 / (1.0 + expf(steepness * (cutoffHz - Float(b) * binWidth)))
        }
        return mask
    }

    private func smoothBandPassMask(lowHz: Float, highHz: Float, transitionHz: Float, freqBins: Int, sr: Float, fftSize: Int) -> [Float] {
        var mask = [Float](repeating: 0, count: freqBins)
        let binWidth = sr / Float(fftSize)
        let steepness: Float = 6.0 / max(transitionHz, 1.0)
        for b in 0..<freqBins {
            let freq = Float(b) * binWidth
            mask[b] = (1.0 / (1.0 + expf(steepness * (freq - highHz)))) * (1.0 / (1.0 + expf(steepness * (lowHz - freq))))
        }
        return mask
    }

    private func broadcastMask(_ mask1D: [Float], freqBins: Int, frames: Int) -> [Float] {
        var result = [Float](repeating: 0, count: freqBins * frames)
        mask1D.withUnsafeBufferPointer { srcPtr in
            result.withUnsafeMutableBufferPointer { dstPtr in
                let bytesPerRow = freqBins * MemoryLayout<Float>.size
                for f in 0..<frames {
                    memcpy(dstPtr.baseAddress! + f * freqBins, srcPtr.baseAddress!, bytesPerRow)
                }
            }
        }
        return result
    }

    private func multiplyMasks(_ a: [Float], _ b: [Float], count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        vDSP_vmul(a, 1, b, 1, &result, 1, vDSP_Length(count))
        return result
    }

    private func addMasks(_ a: [Float], _ b: [Float], count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        vDSP_vadd(a, 1, b, 1, &result, 1, vDSP_Length(count))
        return result
    }

    private func scaleMask(_ mask: [Float], by scalar: Float, count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        var s = scalar
        vDSP_vsmul(mask, 1, &s, &result, 1, vDSP_Length(count))
        return result
    }

    private func invertMask(_ mask: [Float], count: Int, amount: Float) -> [Float] {
        var scaled = [Float](repeating: 0, count: count)
        var amt = amount
        vDSP_vsmul(mask, 1, &amt, &scaled, 1, vDSP_Length(count))
        var result = [Float](repeating: 0, count: count)
        var negOne: Float = -1.0
        var one: Float = 1.0
        vDSP_vsmul(scaled, 1, &negOne, &result, 1, vDSP_Length(count))
        vDSP_vsadd(result, 1, &one, &result, 1, vDSP_Length(count))
        return result
    }

    // MARK: - Stereo Helpers

    private func mixChannels(_ a: [Float], _ b: [Float], scaleA: Float, scaleB: Float) -> [Float] {
        let count = min(a.count, b.count)
        var scaledA = [Float](repeating: 0, count: count)
        var scaledB = [Float](repeating: 0, count: count)
        var result = [Float](repeating: 0, count: count)
        var sA = scaleA; var sB = scaleB
        vDSP_vsmul(a, 1, &sA, &scaledA, 1, vDSP_Length(count))
        vDSP_vsmul(b, 1, &sB, &scaledB, 1, vDSP_Length(count))
        vDSP_vadd(scaledA, 1, scaledB, 1, &result, 1, vDSP_Length(count))
        return result
    }

    private func hasTrueStereo(left: [Float], right: [Float]) -> Bool {
        let step = max(1, left.count / 1000)
        var diffEnergy: Float = 0; var totalEnergy: Float = 0
        for i in stride(from: 0, to: left.count, by: step) {
            let diff = left[i] - right[i]
            diffEnergy += diff * diff
            totalEnergy += left[i] * left[i] + right[i] * right[i]
        }
        return totalEnergy > 1e-10 && diffEnergy > totalEnergy * 0.001
    }

    // MARK: - Audio I/O

    private func loadAudioChannels(url: URL, targetSampleRate: Double) throws -> (left: [Float], right: [Float], frames: Int) {
        let file = try AVAudioFile(forReading: url)
        let targetFormat = AVAudioFormat(standardFormatWithSampleRate: targetSampleRate, channels: 2)!
        let frameCount = AVAudioFrameCount(file.length)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            throw NSError(domain: "StemSeparator", code: 1)
        }
        try file.read(into: buffer)

        let workBuffer: AVAudioPCMBuffer
        if buffer.format.sampleRate != targetSampleRate || buffer.format.channelCount != 2 {
            guard let converter = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                throw NSError(domain: "StemSeparator", code: 2)
            }
            let ratio = targetSampleRate / buffer.format.sampleRate
            let outFrameCount = AVAudioFrameCount(Double(buffer.frameLength) * ratio)
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrameCount) else {
                throw NSError(domain: "StemSeparator", code: 3)
            }
            var error: NSError?
            converter.convert(to: outBuffer, error: &error) { _, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            if let error = error { throw error }
            workBuffer = outBuffer
        } else {
            workBuffer = buffer
        }

        guard let channelData = workBuffer.floatChannelData else {
            throw NSError(domain: "StemSeparator", code: 4)
        }
        let frames = Int(workBuffer.frameLength)
        let left = Array(UnsafeBufferPointer(start: channelData[0], count: frames))
        let right = workBuffer.format.channelCount >= 2
            ? Array(UnsafeBufferPointer(start: channelData[1], count: frames))
            : left
        return (left, right, frames)
    }

    private func writeWavStereo(left: [Float], right: [Float], sampleRate: Double, to url: URL) throws {
        let frameCount = min(left.count, right.count)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            throw NSError(domain: "StemSeparator", code: 5)
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        guard let channelData = buffer.floatChannelData else {
            throw NSError(domain: "StemSeparator", code: 6)
        }
        memcpy(channelData[0], left, frameCount * MemoryLayout<Float>.size)
        memcpy(channelData[1], right, frameCount * MemoryLayout<Float>.size)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private func stemsCached(in dir: URL, names: [String]) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return false }
        let existing = Set(files.map { $0.deletingPathExtension().lastPathComponent })
        return names.allSatisfy { existing.contains($0) }
    }

    private func fallbackCopy(audioURL: URL, outputDir: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
            let dest = outputDir.appendingPathComponent("other.wav")
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.copyItem(at: audioURL, to: dest)
            }
            return true
        } catch { return false }
    }
}
