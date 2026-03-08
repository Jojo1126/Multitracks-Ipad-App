import SwiftUI

// MARK: - TrackMaster Dark Theme

enum Theme {
    static let background = Color(hex: 0x1E1E1E)
    static let surface = Color(hex: 0x2D2D30)
    static let surfaceLight = Color(hex: 0x3E3E42)
    static let topBarStart = Color(hex: 0x222226)
    static let topBarEnd = Color(hex: 0x161618)

    static let primary = Color(hex: 0x00C4CC)
    static let primaryDark = Color(hex: 0x00A0A8)
    static let secondary = Color(hex: 0x007ACC)

    static let playGreen = Color(hex: 0x98C379)
    static let pauseAmber = Color(hex: 0xE5C07B)
    static let stopRed = Color(hex: 0xE06C75)

    static let timeGreen = Color(hex: 0x00E5CC)
    static let bpmGold = Color(hex: 0xFFD93D)
    static let keyPurple = Color(hex: 0xC678DD)

    static let textPrimary = Color(hex: 0xD4D4D4)
    static let textSecondary = Color(hex: 0x888888)
    static let textDim = Color(hex: 0x555555)

    static let success = Color(hex: 0x4EC9B0)
    static let warning = Color(hex: 0xCE9178)
    static let error = Color(hex: 0xF48771)

    static let waveformTop = Color(hex: 0x00C4CC)
    static let waveformBottom = Color(hex: 0x00A0A8)
    static let cursor = Color(hex: 0xFF6B6B)

    static func stemColor(for category: StemCategory) -> Color {
        switch category {
        case .drums:          return Color(hex: 0xFF6B6B)
        case .percussion:     return Color(hex: 0xFF8787)
        case .bass:           return Color(hex: 0x4ECDC4)
        case .vocals:         return Color(hex: 0x45B7D1)
        case .acousticGuitar: return Color(hex: 0xFFB347)
        case .electricGuitar: return Color(hex: 0xFF8C42)
        case .piano:          return Color(hex: 0xFFD93D)
        case .synthesizer:    return Color(hex: 0xBC6FF1)
        case .strings:        return Color(hex: 0xE0A458)
        case .brass:          return Color(hex: 0xD4A017)
        case .woodwind:       return Color(hex: 0x8FBC8F)
        case .other:          return Color(hex: 0x95A5A6)
        }
    }

    static let monoFont = Font.custom("Menlo", size: 14)
    static let monoLarge = Font.custom("Menlo", size: 20)
    static let monoSmall = Font.custom("Menlo", size: 12)
    static let titleFont = Font.system(size: 16, weight: .bold)
    static let bodyFont = Font.system(size: 14)
    static let captionFont = Font.system(size: 11)
}
