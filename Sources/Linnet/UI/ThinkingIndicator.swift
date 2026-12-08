import SwiftUI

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
                PuzzleCubeSpinner()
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
