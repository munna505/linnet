import SwiftUI

enum Theme {
    static let bg = Color(hex: 0x292929)
    static let sidebar = Color(hex: 0x1F1F1F)
    static let surface = Color(hex: 0x333333)
    static let surface2 = Color(hex: 0x404040)
    static let well = Color(hex: 0x232323)      // code/output wells inside cards
    static let border = Color(hex: 0x484848)
    static let text = Color(hex: 0xC6CCDC)
    static let dim = Color(hex: 0x9EA3AE)
    static let faint = Color(hex: 0x6E727A)
    static let accent = Color(hex: 0xE08A6C)     // warm coral
    static let accent2 = Color(hex: 0xF2B880)    // amber
    static let user = Color(hex: 0x8FB4FF)       // soft blue
    static let green = Color(hex: 0x86D9A7)
    static let red = Color(hex: 0xF08585)
    static let purple = Color(hex: 0xB79CFF)

    static let fontName = "IosevkaCharonMono-Medium"
    static let fontBold = "IosevkaCharonMono-Bold"

    static func font(_ size: CGFloat) -> Font { .custom(fontName, size: size) }
    static func bold(_ size: CGFloat) -> Font { .custom(fontBold, size: size) }

    static var baseSize: CGFloat {
        let v = UserDefaults.standard.double(forKey: "fontSize")
        return v > 0 ? v : 15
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
