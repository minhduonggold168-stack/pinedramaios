import SwiftUI

/// Minimalist Apple HIG technical palette: neutral graphite surfaces, hairline borders,
/// semantic status colors only, monospaced digits for metrics. Zero neon gradients or glow.
enum PinePocketTheme {
    static let canvas = Color(red: 0.06, green: 0.06, blue: 0.07)
    static let surface = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let surfaceElevated = Color(red: 0.15, green: 0.15, blue: 0.17)
    static let hairline = Color.white.opacity(0.11)

    static let primaryText = Color(white: 0.96)
    static let secondaryText = Color(white: 0.64)
    static let tertiaryText = Color(white: 0.45)

    static let accent = Color(red: 0.24, green: 0.56, blue: 0.92)       // calm system steel blue
    static let statusOK = Color(red: 0.22, green: 0.72, blue: 0.44)     // clean technical green
    static let statusWarn = Color(red: 0.92, green: 0.64, blue: 0.16)   // amber warning
    static let statusDanger = Color(red: 0.90, green: 0.30, blue: 0.28) // muted crimson

    // Gemini-inspired dark surfaces for the unified PineRing AI experience.
    static let geminiCanvas = Color(red: 0.055, green: 0.059, blue: 0.071)      // #0E0F12
    static let geminiSurface = Color(red: 0.106, green: 0.110, blue: 0.125)     // #1B1C20
    static let geminiPill = Color(red: 0.137, green: 0.145, blue: 0.165)        // #23252A
    static let geminiUserBubble = Color(red: 0.157, green: 0.165, blue: 0.188)  // #282A30
    static let geminiAccent = Color(red: 0.541, green: 0.706, blue: 0.973)      // #8AB4F8

    static func cardStyle() -> some ViewModifier {
        CardSurfaceModifier()
    }
}

private struct CardSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .background(PinePocketTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(PinePocketTheme.hairline, lineWidth: 0.6)
            )
    }
}

extension View {
    func technicalCard() -> some View {
        modifier(PinePocketTheme.cardStyle())
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(0.32), lineWidth: 0.5))
    }
}
