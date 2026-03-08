import Foundation
import SwiftUI

// MARK: - Stem Categories (v4 - Dynamische Instrumentenerkennung)
// 
// WICHTIG:
// - Drums ist EIN Stem (nicht aufgeteilt)
// - Gitarre wird als acoustic_guitar ODER electric_guitar erkannt
// - Nur Instrumente die im Song vorhanden sind werden als Stems ausgegeben

enum StemCategory: String, Codable, CaseIterable, Identifiable {
    // Drums & Percussion - ALS GANZES
    case drums
    case percussion
    
    // Bass
    case bass
    
    // Vocals
    case vocals
    
    // Gitarren - ENTWEDER acoustic ODER electric
    case acousticGuitar = "acoustic_guitar"
    case electricGuitar = "electric_guitar"
    
    // Keys & Synths
    case piano
    case synthesizer
    
    // Orchester
    case strings
    case brass
    case woodwind
    
    // Sonstiges
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .drums: return "Drums"
        case .percussion: return "Percussion"
        case .bass: return "Bass"
        case .vocals: return "Vocals"
        case .acousticGuitar: return "Akustik-Gitarre"
        case .electricGuitar: return "E-Gitarre"
        case .piano: return "Piano"
        case .synthesizer: return "Synthesizer"
        case .strings: return "Streicher"
        case .brass: return "Brass / Bläser"
        case .woodwind: return "Holzbläser"
        case .other: return "Other"
        }
    }

    /// Erkennt Kategorie aus Dateinamen
    static func fromFileName(_ name: String) -> StemCategory {
        let lower = name.lowercased()
        
        // Drums
        if lower.contains("drum") || lower.contains("kick") || lower.contains("snare") || lower.contains("hihat") { 
            return .drums 
        }
        if lower.contains("percussion") || lower.contains("perc") { return .percussion }
        
        // Vocals
        if lower.contains("vocal") || lower.contains("voice") || lower.contains("gesang") || lower.contains("singer") { 
            return .vocals 
        }
        
        // Gitarren
        if lower.contains("acoustic_guitar") || lower.contains("acoustic guitar") || lower.contains("akustik") { 
            return .acousticGuitar 
        }
        if lower.contains("electric_guitar") || lower.contains("electric guitar") || lower.contains("e-gitarre") || lower.contains("egitarre") { 
            return .electricGuitar 
        }
        
        // Bass
        if lower.contains("bass") && !lower.contains("drum") { return .bass }
        
        // Keys & Synths
        if lower.contains("piano") || lower.contains("klavier") { return .piano }
        if lower.contains("synthesizer") || lower.contains("synth") { return .synthesizer }
        
        // Orchester
        if lower.contains("string") || lower.contains("streicher") || lower.contains("violin") || lower.contains("cello") { 
            return .strings 
        }
        if lower.contains("brass") || lower.contains("bläser") || lower.contains("trumpet") || lower.contains("trombone") || lower.contains("horn") { 
            return .brass 
        }
        if lower.contains("woodwind") || lower.contains("flute") || lower.contains("clarinet") || lower.contains("sax") || lower.contains("oboe") { 
            return .woodwind 
        }
        
        // Fallback
        return .other
    }

    var iconName: String {
        switch self {
        case .drums, .percussion: return "drum.fill"
        case .bass: return "speaker.wave.3.fill"
        case .vocals: return "mic.fill"
        case .acousticGuitar, .electricGuitar: return "guitars.fill"
        case .piano, .synthesizer: return "pianokeys"
        case .strings: return "waveform.path"
        case .brass, .woodwind: return "horn.fill"
        case .other: return "waveform.path.ecg"
        }
    }

    var color: Color {
        switch self {
        case .drums: return Color(hex: 0xF97316)
        case .percussion: return Color(hex: 0xFB7185)
        case .bass: return Color(hex: 0x8B5CF6)
        case .vocals: return Color(hex: 0x06B6D4)
        case .acousticGuitar: return Color(hex: 0x4ADE80)
        case .electricGuitar: return Color(hex: 0x16A34A)
        case .piano: return Color(hex: 0xEAB308)
        case .synthesizer: return Color(hex: 0x84CC16)
        case .strings: return Color(hex: 0xA855F7)
        case .brass: return Color(hex: 0xF59E0B)
        case .woodwind: return Color(hex: 0x14B8A6)
        case .other: return Color(hex: 0x94A3B8)
        }
    }
}

struct Stem: Identifiable, Codable {
    let id: UUID
    var category: StemCategory
    var displayName: String
    var fileName: String
    var volume: Float
    var isMuted: Bool
    var isSoloed: Bool
    var confidence: Float?

    init(category: StemCategory, displayName: String, fileName: String, volume: Float = 0.8, confidence: Float? = nil) {
        self.id = UUID()
        self.category = category
        self.fileName = fileName
        self.displayName = displayName
        self.volume = volume
        self.isMuted = false
        self.isSoloed = false
        self.confidence = confidence
    }
}
