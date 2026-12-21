import SwiftUI

/// The "Instrument" look: dark, technical, one lime accent and monospaced numbers.
/// Used by the iPhone and the watch app.
enum Theme {
    /// App background.
    static let background = Color(red: 0x0E / 255, green: 0x11 / 255, blue: 0x16 / 255)
    /// Cards and panels.
    static let surface = Color(red: 0x16 / 255, green: 0x1B / 255, blue: 0x22 / 255)
    /// Card borders and separators.
    static let line = Color(red: 0x2A / 255, green: 0x31 / 255, blue: 0x3B / 255)
    /// The accent: buttons, highlights and live values.
    static let accent = Color(red: 0xC6 / 255, green: 0xF4 / 255, blue: 0x32 / 255)
    /// Main text.
    static let text = Color(red: 0xE8 / 255, green: 0xEA / 255, blue: 0xED / 255)
    /// Labels and secondary text.
    static let secondary = Color(red: 0x8B / 255, green: 0x94 / 255, blue: 0x9E / 255)
    /// The recording dot.
    static let recording = Color(red: 1, green: 0x5F / 255, blue: 0x56 / 255)
    /// The live LiDAR mesh where no photo covers it yet. Only for the mesh in the camera view, the
    /// complement of the lime accent so it stands out on any wall; never for buttons, text or lists.
    static let uncovered = Color(red: 0xF0 / 255, green: 0x48 / 255, blue: 0xC8 / 255)

    /// Monospaced text for numbers, sizes and small caps labels.
    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// A small caps section label, e.g. "NEW SCAN".
struct SectionLabel: View {
    let text: LocalizedStringKey
    var trailing: String?

    init(_ text: LocalizedStringKey, trailing: String? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(text).textCase(.uppercase)
            Spacer()
            if let trailing { Text(trailing).textCase(.uppercase) }
        }
        .font(Theme.mono(12))
        .kerning(0.8)
        .foregroundStyle(Theme.secondary)
    }
}

/// The app icon's triangulated mesh surface, drawn as lines. Used as a logo inside the app.
struct MeshGlyph: Shape {
    var divisions = 4

    func path(in rect: CGRect) -> Path {
        let n = divisions
        func point(_ i: Int, _ j: Int) -> CGPoint {
            let u = Double(i) / Double(n), v = Double(j) / Double(n)
            let bump = 0.8 * exp(-(pow((u - 0.5) / 0.3, 2) + pow((v - 0.5) / 0.38, 2)))
            let h = bump + 0.18 * sin(u * 6.3) * v
            let depth = 0.55 + 0.45 * v
            // The same projection as docs/AppIcon.svg, on a 200 × 200 canvas.
            let x = 100 + (u - 0.5) * 150 * depth
            let y = 66 + v * 84 - h * 40
            return CGPoint(x: rect.minX + (x - 20) / 160 * rect.width,
                           y: rect.minY + (y - 30) / 140 * rect.height)
        }
        var path = Path()
        for i in 0...n {
            for j in 0...n {
                if i < n { path.move(to: point(i, j)); path.addLine(to: point(i + 1, j)) }
                if j < n { path.move(to: point(i, j)); path.addLine(to: point(i, j + 1)) }
                if i < n && j < n { path.move(to: point(i, j + 1)); path.addLine(to: point(i + 1, j)) }
            }
        }
        return path
    }
}

/// A filled lime button with dark text, for the main action on a screen.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
    }
}
