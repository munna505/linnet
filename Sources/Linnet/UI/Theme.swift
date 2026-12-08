import SwiftUI
import AppKit
import Observation

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, dark, light

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

@Observable
final class ThemeSettings {
    static let shared = ThemeSettings()
    static let defaultSize: CGFloat = 16

    var baseSize: CGFloat {
        didSet {
            let clamped = min(24, max(11, baseSize))
            if clamped != baseSize { baseSize = clamped; return }
            UserDefaults.standard.set(Double(clamped), forKey: "fontSize")
        }
    }

    var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            applyAppearance()
        }
    }

    private init() {
        let v = UserDefaults.standard.double(forKey: "fontSize")
        self.baseSize = v > 0 ? min(24, max(11, v)) : Self.defaultSize
        let raw = ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_APPEARANCE"]
            ?? UserDefaults.standard.string(forKey: "appearance")
            ?? AppAppearance.system.rawValue
        self.appearance = AppAppearance(rawValue: raw) ?? .system
    }

    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }
}

enum Theme {
    private static func dynamic(_ darkHex: UInt32, _ lightHex: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { app in
            let isDark = app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? NSColor(hex: darkHex, alpha: darkAlpha) : NSColor(hex: lightHex, alpha: lightAlpha)
        }
    }

    // Dynamic NSColors (used directly by AppKit views and wrapped by SwiftUI Colors below).
    static let nsBg = dynamic(0x292929, 0xFFFFFF)
    static let nsSidebar = dynamic(0x1F1F1F, 0xF4F4F5)
    static let nsTitlebar = dynamic(0x242424, 0xECECEE)
    static let nsTitlebarBorder = dynamic(0x313131, 0xDCDCE0)
    static let nsSurface = dynamic(0x333333, 0xF6F6F7)
    static let nsSurface2 = dynamic(0x404040, 0xEAEAEF)
    static let nsWell = dynamic(0x232323, 0xF2F2F5)
    static let nsBorder = dynamic(0x484848, 0xD8D8DF)
    static let nsText = dynamic(0xD6D6D6, 0x242426)
    static let nsTextStrong = dynamic(0xFFFFFF, 0x111113)
    static let nsDim = dynamic(0xA7A7A7, 0x5A5A62)
    static let nsFaint = dynamic(0x858585, 0x888890)
    static let nsAccent = dynamic(0xE08A6C, 0xC2603F)   // warm coral
    static let nsAccent2 = dynamic(0xF2B880, 0xB9772F)  // amber
    static let nsOnAccent = dynamic(0x111111, 0xFFFFFF)
    static let nsUser = dynamic(0x8FB4FF, 0x2B6CB0)
    static let nsGreen = dynamic(0x86D9A7, 0x1D7D47)
    static let nsRed = dynamic(0xF08585, 0xC93636)
    static let nsPurple = dynamic(0xB79CFF, 0x6E48C9)
    static let nsUserBubbleStart = dynamic(0x8FB4FF, 0x2B6CB0, darkAlpha: 0.16, lightAlpha: 0.12)
    static let nsUserBubbleEnd = dynamic(0x8FB4FF, 0x2B6CB0, darkAlpha: 0.08, lightAlpha: 0.06)
    static let nsUserBubbleBorder = dynamic(0x8FB4FF, 0x2B6CB0, darkAlpha: 0.18, lightAlpha: 0.22)

    static let bg = Color(nsColor: nsBg)
    static let sidebar = Color(nsColor: nsSidebar)
    static let titlebar = Color(nsColor: nsTitlebar)
    static let titlebarBorder = Color(nsColor: nsTitlebarBorder)
    static let surface = Color(nsColor: nsSurface)
    static let surface2 = Color(nsColor: nsSurface2)
    static let well = Color(nsColor: nsWell)
    static let border = Color(nsColor: nsBorder)
    static let text = Color(nsColor: nsText)
    static let textStrong = Color(nsColor: nsTextStrong)
    static let dim = Color(nsColor: nsDim)
    static let faint = Color(nsColor: nsFaint)
    static let accent = Color(nsColor: nsAccent)
    static let accent2 = Color(nsColor: nsAccent2)
    static let onAccent = Color(nsColor: nsOnAccent)
    static let user = Color(nsColor: nsUser)
    static let green = Color(nsColor: nsGreen)
    static let red = Color(nsColor: nsRed)
    static let purple = Color(nsColor: nsPurple)
    static let userBubbleStart = Color(nsColor: nsUserBubbleStart)
    static let userBubbleEnd = Color(nsColor: nsUserBubbleEnd)
    static let userBubbleBorder = Color(nsColor: nsUserBubbleBorder)

    // Prose + sidebar use macOS system font (SF Pro); code, paths and tool output use Iosevka Charon Mono
    // when installed, falling back cleanly to SF Mono so code is always monospaced on any Mac.
    static let monoName = "IosevkaCharonMono-Regular"
    static let monoBoldName = "IosevkaCharonMono-Medium"
    private static let hasCharonMono: Bool = NSFont(name: monoName, size: 12) != nil

    static func font(_ size: CGFloat) -> Font { .system(size: size, weight: .regular) }
    static func bold(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
    static func mono(_ size: CGFloat) -> Font {
        hasCharonMono ? .custom(monoName, size: size) : .system(size: size, design: .monospaced)
    }

    static func nsFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }
    static func nsMono(_ size: CGFloat) -> NSFont {
        if hasCharonMono, let f = NSFont(name: monoName, size: size) { return f }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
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
