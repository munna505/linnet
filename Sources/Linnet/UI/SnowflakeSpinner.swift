import SwiftUI

/// The "thinking" indicator: a line-drawn six-armed snowflake that spins and rocks gently in 3D. A soft
/// wave runs around the arms — each chevron opens a touch and its arm lifts out of plane — drawn with
/// perspective, far strokes fading toward the background. Coral at the core to amber at the tips
/// (Theme.accent / accent2).
struct SnowflakeSpinner: View {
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
    private static func rotZ(_ p: V, _ a: Double) -> V { V(x: p.x * cos(a) - p.y * sin(a), y: p.x * sin(a) + p.y * cos(a), z: p.z) }

    private struct Seg { var a: V, b: V, c: Double, w: Double }   // c: colour mix 0 core → 1 tip; w: width scale

    /// A line-drawn snowflake: hexagon core with short spokes between the arms; each arm carries an inner
    /// and an outer chevron and ends in a small fork. Fine details drop out at tiny sizes.
    static func draw(_ g: GraphicsContext, side s: Double, t: Double, dark: Bool) {
        let core = RGB(dark ? 0xE08A6C : 0xC2603F), tip = RGB(dark ? 0xF2B880 : 0xB9772F)
        let bg = RGB(dark ? 0x292929 : 0xFFFFFF)
        let detailed = s >= 18
        var segs: [Seg] = []
        let hub = 0.17, reach = 0.97
        func at(_ ang: Double, _ r: Double, _ off: Double, _ z: Double) -> V {
            V(x: cos(ang) * r - sin(ang) * off, y: sin(ang) * r + cos(ang) * off, z: z)
        }
        for k in 0..<6 {
            let a = Double(k) * .pi / 3
            // A slow wave runs around the flake: each arm's chevrons open a touch and the arm lifts out of plane.
            let w = 0.5 + 0.5 * sin(t * 1.5 - Double(k) * .pi / 3)
            let e = w * w * (3 - 2 * w)
            let lift = 0.16 * (e - 0.5)
            func p(_ r: Double, _ off: Double = 0) -> V { at(a, r, off, lift * r) }
            func chevron(_ base: Double, _ len: Double, _ spread: Double, c: Double, w: Double) {
                for side in [-1.0, 1.0] {
                    segs.append(Seg(a: p(base), b: p(base + len * cos(spread), side * len * sin(spread)), c: c, w: w))
                }
            }
            segs.append(Seg(a: at(a, hub, 0, 0), b: at(a + .pi / 3, hub, 0, 0), c: 0, w: 0.85))   // hexagon core
            segs.append(Seg(a: p(hub), b: p(reach), c: 0.55, w: 1))                               // arm
            chevron(0.56, 0.3 + 0.05 * e, 0.6 + 0.1 * e, c: 0.9, w: 0.8)                            // outer V
            if detailed {
                chevron(0.3, 0.17 + 0.03 * e, 0.68 + 0.1 * e, c: 0.4, w: 0.7)                       // inner V
                chevron(0.83, 0.1 + 0.02 * e, 0.55, c: 1, w: 0.6)                                    // tip fork
                // Short spoke between this arm and the next, off the hexagon's edge midpoint.
                let mid = a + .pi / 6, r0 = hub * cos(.pi / 6)
                segs.append(Seg(a: at(mid, r0, 0, 0), b: at(mid, r0 + 0.13 + 0.03 * e, 0, 0), c: 0.2, w: 0.6))
            }
        }
        // Spin in plane and rock gently (never edge-on) so it reads as a flake but feels 3D.
        let spin = t * 0.4, rockY = 0.45 * sin(t * 0.7), tilt = 0.3 + 0.15 * sin(t * 0.5 + 1)
        func place(_ v: V) -> V { rotX(rotY(rotZ(v, spin), rockY), tilt) }
        func proj(_ v: V) -> CGPoint {
            let k = 1 / (1 - v.z * 0.22)
            return CGPoint(x: s / 2 + v.x * k * s * 0.46, y: s / 2 + v.y * k * s * 0.46)
        }
        let base = detailed ? 0.052 * s : 0.068 * s
        let placed = segs.map { Seg(a: place($0.a), b: place($0.b), c: $0.c, w: $0.w) }
        for seg in placed.sorted(by: { $0.a.z + $0.b.z < $1.a.z + $1.b.z }) {
            // Fade far strokes toward the background (opaque, so joints don't double up into dots).
            let depth = max(0, min(1, ((seg.a.z + seg.b.z) / 2 + 0.6) / 1.2))
            let col = core.blend(tip, seg.c).blend(bg, 0.22 * (1 - depth))
            var path = Path(); path.move(to: proj(seg.a)); path.addLine(to: proj(seg.b))
            g.stroke(path, with: .color(col.color),
                     style: StrokeStyle(lineWidth: max(0.9, base * seg.w), lineCap: .round))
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
