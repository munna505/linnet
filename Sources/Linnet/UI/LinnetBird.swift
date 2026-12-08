import SwiftUI

/// Linnet's mark, drawn in code so it can come alive: the same round songbird as the app icon
/// (see scripts/make-icon.swift — keep the geometry in sync).
///
/// Geometry lives in a unit square with y pointing down. Motion is a few small, natural behaviours
/// on different rhythms so it never reads as a mechanical loop: breathing, a curious head tilt,
/// blinking, wing/tail ruffles, a periodic hop, and (at larger sizes) song notes drifting up.
enum LinnetBird {
    struct Palette {
        let body, wing, tail, breast, beak, eye, perch, note: Color

        static func make(dark: Bool) -> Palette {
            Palette(
                body: Color(hex: dark ? 0xC9D6DF : 0xA9BAC6),
                wing: Color(hex: dark ? 0x7E92A0 : 0x6C8191),
                tail: Color(hex: dark ? 0x8FA3B0 : 0x7F94A3),
                breast: Color(hex: dark ? 0xE08A6C : 0xC2603F),
                beak: Color(hex: 0xE9B872),
                eye: Color(hex: 0x0E141A),
                perch: Color(hex: dark ? 0x5A6A75 : 0x9AA8B2),
                note: Color(hex: dark ? 0xE08A6C : 0xC2603F)
            )
        }
    }

    /// A 0→1→0 bump lasting `duration` seconds, repeating every `period` seconds.
    private static func pulse(_ t: Double, period: Double, duration: Double, offset: Double = 0) -> Double {
        let phase = (t + offset).truncatingRemainder(dividingBy: period)
        guard phase >= 0, phase < duration else { return 0 }
        return sin(phase / duration * .pi)
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    /// Rotation about a pivot, as a transform to apply to unit-space paths.
    private static func rotation(_ angle: Double, around p: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: p.x, y: p.y).rotated(by: angle).translatedBy(x: -p.x, y: -p.y)
    }

    static func draw(in context: GraphicsContext, size: CGSize, t: Double, animated: Bool, notes: Bool, dark: Bool) {
        let pal = Palette.make(dark: dark)
        var g = context
        // Map the unit square so the bird (not the icon tile) fills the frame.
        let side = min(size.width, size.height)
        let k: CGFloat = 1.3
        g.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
        g.scaleBy(x: side, y: side)
        g.translateBy(x: 0.5, y: 0.5)
        g.scaleBy(x: k, y: k)
        g.translateBy(x: -0.50, y: -0.48)

        let breath = animated ? sin(t * 2.4) : 0
        let hop = animated ? pulse(t, period: 3.4, duration: 0.42) : 0
        let glance = animated ? pulse(t, period: 5.1, duration: 0.7, offset: 1.7) : 0
        let blink = animated ? pulse(t, period: 3.9, duration: 0.16, offset: 0.9) : 0
        let headTilt = animated ? 0.07 * sin(t * 1.1) - 0.20 * glance : 0
        let wingLift = -0.05 * breath - 0.38 * hop
        let tailFlick = (animated ? 0.07 * sin(t * 2.4 - 1.6) : 0) + 0.28 * hop

        // Perch stays put while the bird hops.
        g.fill(Path(roundedRect: CGRect(x: 0.22, y: 0.755, width: 0.50, height: 0.03), cornerRadius: 0.015), with: .color(pal.perch))

        // Whole bird: hop up, breathe from the feet.
        var b = g
        b.translateBy(x: 0, y: -0.07 * hop)
        let feet = CGPoint(x: 0.47, y: 0.75)
        b.translateBy(x: feet.x, y: feet.y)
        b.scaleBy(x: 1 + 0.012 * breath, y: 1 + 0.022 * breath + 0.03 * hop)
        b.translateBy(x: -feet.x, y: -feet.y)

        // Tail
        var tail = Path()
        tail.move(to: CGPoint(x: 0.56, y: 0.60))
        tail.addQuadCurve(to: CGPoint(x: 0.80, y: 0.77), control: CGPoint(x: 0.70, y: 0.62))
        tail.addQuadCurve(to: CGPoint(x: 0.52, y: 0.70), control: CGPoint(x: 0.66, y: 0.76))
        tail.closeSubpath()
        b.fill(tail.applying(rotation(-tailFlick, around: CGPoint(x: 0.56, y: 0.64))), with: .color(pal.tail))

        // Body
        let body = circle(0.47, 0.55, 0.20)
        b.fill(body, with: .color(pal.body))

        // Head (tilts about the neck), with its throat patch
        let headT = rotation(headTilt, around: CGPoint(x: 0.40, y: 0.46))
        let head = circle(0.37, 0.37, 0.12).applying(headT)
        b.fill(head, with: .color(pal.body))
        var throat = b
        throat.clip(to: head)
        throat.fill(circle(0.30, 0.47, 0.08).applying(headT), with: .color(pal.breast))

        // Rosy breast, clipped to the body
        var breast = b
        breast.clip(to: body)
        breast.fill(circle(0.33, 0.58, 0.16), with: .color(pal.breast))

        // Beak and eye ride with the head
        var beak = Path()
        beak.move(to: CGPoint(x: 0.265, y: 0.35))
        beak.addLine(to: CGPoint(x: 0.19, y: 0.385))
        beak.addLine(to: CGPoint(x: 0.27, y: 0.40))
        beak.closeSubpath()
        b.fill(beak.applying(headT), with: .color(pal.beak))
        let eyeC = CGPoint(x: 0.345, y: 0.35).applying(headT)
        let eyeH = 0.022 * (1 - 0.85 * blink)
        b.fill(Path(ellipseIn: CGRect(x: eyeC.x - 0.022, y: eyeC.y - eyeH, width: 0.044, height: 2 * eyeH)), with: .color(pal.eye))
        if blink < 0.5 {
            b.fill(circle(eyeC.x + 0.007, eyeC.y - 0.007, 0.007), with: .color(.white))
        }

        // Wing (lifts about the shoulder)
        var wing = Path()
        wing.move(to: CGPoint(x: 0.42, y: 0.50))
        wing.addCurve(to: CGPoint(x: 0.72, y: 0.66), control1: CGPoint(x: 0.55, y: 0.40), control2: CGPoint(x: 0.72, y: 0.50))
        wing.addCurve(to: CGPoint(x: 0.42, y: 0.50), control1: CGPoint(x: 0.60, y: 0.70), control2: CGPoint(x: 0.46, y: 0.62))
        b.fill(wing.applying(rotation(wingLift, around: CGPoint(x: 0.44, y: 0.51))), with: .color(pal.wing))

        // Song notes drifting up and away from the beak (large sizes only).
        guard notes, animated else { return }
        for n in 0..<2 {
            let life = 2.6
            let p = (t + Double(n) * life / 2).truncatingRemainder(dividingBy: life) / life
            let x = 0.24 - 0.10 * p + 0.025 * sin(p * 2 * .pi + Double(n))
            let y = 0.30 - 0.20 * p
            let alpha = sin(p * .pi) * 0.9
            let s = 0.022 + 0.008 * p
            var note = g
            note.opacity = alpha
            note.fill(Path(ellipseIn: CGRect(x: x - s, y: y - s * 0.75, width: 2 * s, height: 1.5 * s)), with: .color(pal.note))
            note.fill(Path(roundedRect: CGRect(x: x + s * 0.65, y: y - s * 3.2, width: s * 0.38, height: s * 3.2), cornerRadius: s * 0.19),
                      with: .color(pal.note))
        }
    }
}

/// Linnet's thinking/loading indicator: the bird from the app icon, alive.
struct LinnetSpinner: View {
    var size: CGFloat = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, sz in
                LinnetBird.draw(in: g, size: sz, t: t, animated: !reduceMotion, notes: size >= 30, dark: colorScheme == .dark)
            }
            .frame(width: size, height: size)
        }
    }
}
