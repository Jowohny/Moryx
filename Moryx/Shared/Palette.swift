import SwiftUI

// MARK: - Tunables
/// Moryx's colours. Change a value here and every screen that uses it follows.
enum Palette {
    /// Resting, listening and speaking colour (hex RGB).
    static let glacierHex: UInt32 = 0xA8C5FF
    /// Thinking and tool-call colour (hex RGB).
    static let amberHex: UInt32 = 0xFFC58A
    /// Speaking colour (hex RGB).
    static let sageHex: UInt32 = 0xB5DBA8

    static let glacier = Color(hex: glacierHex)
    static let amber = Color(hex: amberHex)
    static let sage = Color(hex: sageHex)
    /// Soft cards: dark outlines and door/window fills, the deeper blue of shaded sides, and lit windows.
    static let inkHex: UInt32 = 0x2B3654
    static let deepHex: UInt32 = 0x5D74B0
    static let creamHex: UInt32 = 0xFFE7C7
    static let ink = Color(hex: inkHex)
    static let deep = Color(hex: deepHex)
    static let cream = Color(hex: creamHex)
    /// Background behind the harness.
    static let background = Color.black
}

// MARK: - Helpers

extension Color {
    /// `Color(hex: 0xA8C5FF)`
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// Linear RGB components (0...1) of a hex colour, for blending per frame.
func rgbComponents(_ hex: UInt32) -> SIMD3<Double> {
    SIMD3(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF)) / 255
}
