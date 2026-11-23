import SwiftUI

/// A blooming, breathing star: petals pulse in a wave while the whole thing slowly turns.
struct BloomSpinner: View {
    var size: CGFloat = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, sz in
                let c = CGPoint(x: sz.width / 2, y: sz.height / 2)
                let petals = 8
                let spin = reduceMotion ? 0 : t * 0.9
                for i in 0..<petals {
                    let phase = Double(i) / Double(petals)
                    let wave = reduceMotion ? 0.7 : (sin((t * 3.2) - phase * 2 * .pi) + 1) / 2
                    let angle = spin + phase * 2 * .pi
                    let len = sz.width * (0.22 + 0.24 * wave)
                    let w = sz.width * 0.13
                    var petal = Path(roundedRect: CGRect(x: -w / 2, y: -len - sz.width * 0.06, width: w, height: len),
                                     cornerRadius: w / 2)
                    petal = petal.applying(CGAffineTransform(rotationAngle: angle))
                        .applying(CGAffineTransform(translationX: c.x, y: c.y))
                    let color = i % 2 == 0 ? Theme.accent : Theme.accent2
                    g.fill(petal, with: .color(color.opacity(0.35 + 0.65 * wave)))
                }
                let core = sz.width * 0.12
                g.fill(Path(ellipseIn: CGRect(x: c.x - core, y: c.y - core, width: core * 2, height: core * 2)),
                       with: .color(Theme.accent2))
            }
            .frame(width: size, height: size)
        }
    }
}

struct ThinkingIndicator: View {
    let started: Date?
    let tokens: Int
    let toolName: String?
    let hasThinking: Bool

    private static let words = [
        "Thinking", "Pondering", "Brewing", "Noodling", "Cooking", "Tinkering", "Conjuring",
        "Mulling", "Percolating", "Untangling", "Wrangling", "Simmering", "Scheming", "Spelunking",
        "Doodling", "Marinating", "Crafting", "Puzzling", "Whirring", "Hatching",
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let elapsed = started.map { Int(ctx.date.timeIntervalSince($0)) } ?? 0
            let word = toolName.map { "Running \($0)" } ?? Self.words[(elapsed / 3) % Self.words.count]
            HStack(spacing: 12) {
                BloomSpinner()
                Text(word + "…")
                    .font(Theme.font(Theme.baseSize))
                    .foregroundStyle(
                        LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing)
                    )
                    .contentTransition(.interpolate)
                    .animation(.easeInOut(duration: 0.4), value: word)
                    .id(word)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
                Text(meta(elapsed))
                    .font(Theme.font(Theme.baseSize - 3))
                    .foregroundStyle(Theme.dim)
                Spacer()
            }
            .animation(.spring(duration: 0.45), value: word)
        }
        .padding(.vertical, 6)
    }

    private func meta(_ s: Int) -> String {
        var parts = [s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"]
        if tokens > 0 { parts.append("↓ \(tokens >= 1000 ? String(format: "%.1fk", Double(tokens) / 1000) : "\(tokens)") tokens") }
        parts.append("esc to interrupt")
        return parts.joined(separator: " · ")
    }
}
