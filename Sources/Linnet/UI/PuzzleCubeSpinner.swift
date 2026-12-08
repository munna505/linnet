import SwiftUI

/// The "thinking" indicator: a 3×3×3 puzzle cube of beads (corners + edges, no centres) that slowly
/// tumbles while each horizontal layer takes its turn twisting a quarter-turn, top to bottom. Flat fills;
/// depth comes from perspective size and opacity. Coral on the top layer to amber on the bottom
/// (same palette as Theme.accent / accent2).
struct PuzzleCubeSpinner: View {
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private struct V { var x, y, z: Double }
    private struct RGB {
        var r, g, b: Double
        init(_ h: UInt32) { r = Double((h >> 16) & 255) / 255; g = Double((h >> 8) & 255) / 255; b = Double(h & 255) / 255 }
        init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        func blend(_ o: RGB, _ k: Double) -> RGB { RGB(r: r + (o.r - r) * k, g: g + (o.g - g) * k, b: b + (o.b - b) * k) }
        var color: Color { Color(red: r, green: g, blue: b) }
    }

    private static func rotX(_ p: V, _ a: Double) -> V { V(x: p.x, y: p.y * cos(a) - p.z * sin(a), z: p.y * sin(a) + p.z * cos(a)) }
    private static func rotY(_ p: V, _ a: Double) -> V { V(x: p.x * cos(a) + p.z * sin(a), y: p.y, z: -p.x * sin(a) + p.z * cos(a)) }

    static func draw(_ g: GraphicsContext, side s: Double, t: Double, dark: Bool) {
        let top = RGB(dark ? 0xE08A6C : 0xC2603F), bottom = RGB(dark ? 0xF2B880 : 0xB9772F)
        var beads: [(V, RGB)] = []
        for x in -1...1 { for y in -1...1 { for z in -1...1 {
            if abs(x) + abs(y) + abs(z) < 2 { continue }          // corners and edges only
            // Layers twist in turn (top first), each a quarter-turn with smoothstep easing, then rest.
            let cycle = (t * 1.3 - Double(y + 1) * 0.45).truncatingRemainder(dividingBy: 2.2)
            let q = max(0, min(1, cycle / 0.8)), ease = q * q * (3 - 2 * q)
            var v = rotY(V(x: Double(x) * 0.62, y: Double(y) * 0.62, z: Double(z) * 0.62), -ease * .pi / 2)
            v = rotX(rotY(v, -(0.65 + t * 0.5)), 0.55)            // slow tumble, tilted to show the top
            beads.append((v, top.blend(bottom, Double(y + 1) / 2)))
        } } }
        for (p, c) in beads.sorted(by: { $0.0.z < $1.0.z }) {
            let k = 1 / (1 - p.z * 0.28), depth = max(0, min(1, (p.z + 1) / 2))
            let x = s / 2 + p.x * k * s * 0.36, y = s / 2 + p.y * k * s * 0.36
            let r = 0.082 * s * (0.6 + 0.6 * depth)
            g.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                   with: .color(c.color.opacity(0.35 + 0.65 * depth)))
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0.3 : ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, sz in
                var c = g
                c.translateBy(x: (sz.width - min(sz.width, sz.height)) / 2, y: (sz.height - min(sz.width, sz.height)) / 2)
                Self.draw(c, side: min(sz.width, sz.height), t: t, dark: colorScheme == .dark)
            }
            .frame(width: size, height: size)
        }
    }
}
