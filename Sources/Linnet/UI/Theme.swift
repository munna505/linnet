import SwiftUI
import AppKit
import Observation

@Observable
final class ThemeSettings {
    static let shared = ThemeSettings()
    var baseSize: CGFloat

    private init() {
        let v = UserDefaults.standard.double(forKey: "fontSize")
        self.baseSize = v > 0 ? v : 16
    }
}

enum Theme {
    static let bg = Color(hex: 0x292929)
    static let sidebar = Color(hex: 0x1F1F1F)
    static let titlebar = Color(hex: 0x242424)        // title strip: a subtle step darker than the chat bg (#292929)
    static let titlebarBorder = Color(hex: 0x313131)
    static let surface = Color(hex: 0x333333)
    static let surface2 = Color(hex: 0x404040)
    static let well = Color(hex: 0x232323)      // code/output wells inside cards
    static let border = Color(hex: 0x484848)
    static let text = Color(hex: 0xD6D6D6)
    static let dim = Color(hex: 0xA7A7A7)
    static let faint = Color(hex: 0x858585)
    static let accent = Color(hex: 0xE08A6C)     // warm coral
    static let accent2 = Color(hex: 0xF2B880)    // amber
    static let user = Color(hex: 0x8FB4FF)       // soft blue
    static let green = Color(hex: 0x86D9A7)
    static let red = Color(hex: 0xF08585)
    static let purple = Color(hex: 0xB79CFF)

    // Prose + sidebar match Cursor's chat: macOS system font (SF Pro), Regular body, Semibold for bold.
    // Code, paths and tool output stay in Iosevka Charon Mono.
    static let monoName = "IosevkaCharonMono-Regular"
    static let monoBoldName = "IosevkaCharonMono-Medium"

    static func font(_ size: CGFloat) -> Font { .system(size: size, weight: .regular) }
    static func bold(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
    static func mono(_ size: CGFloat) -> Font { .custom(monoName, size: size) }

    static func nsFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }
    static func nsMono(_ size: CGFloat) -> NSFont {
        NSFont(name: monoName, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static var baseSize: CGFloat { ThemeSettings.shared.baseSize }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

struct HoverHighlight: ViewModifier {
    @State private var hover = false
    var radius: CGFloat = 8
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(hover ? Theme.surface2 : .clear))
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = 8) -> some View { modifier(HoverHighlight(radius: radius)) }
}
