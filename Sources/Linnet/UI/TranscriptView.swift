import SwiftUI
import AppKit

struct TranscriptView: View {
    @Bindable var session: LiveSession
    @State private var atBottom = true
    @State private var revealed = false
    /// How many of the most recent items to render. Rows are laid out eagerly (a LazyVStack
    /// with variable-height markdown rows mis-estimates heights, which makes bottom-anchored
    /// scrolling jitter and sometimes leaves a blank viewport), so cap what we build.
    @State private var visibleCount = 120
    private let bottomID = "bottom"
    private let pageSize = 120

    private var visibleItems: ArraySlice<ChatItem> { session.items.suffix(visibleCount) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if session.items.isEmpty && !session.isRunning {
                        EmptyState(cwd: session.cwd).padding(.top, 80)
                    }
                    if session.items.count > visibleCount {
                        Button("Show \(min(pageSize, session.items.count - visibleCount)) earlier messages") {
                            visibleCount += pageSize
                        }
                        .buttonStyle(.plain)
                        .font(Theme.font(Theme.baseSize - 2))
                        .foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(visibleItems) { item in
                        ItemRow(item: item)
                            .padding(.leading, item.parentToolID == nil ? 0 : 28)
                            .id(item.id)
                    }
                    if session.isRunning {
                        LiveBlock(session: session)
                    }
                    if let perm = session.pendingPermission {
                        PermissionCard(request: perm, session: session)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 8).id(bottomID)
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
                .animation(.spring(duration: 0.35), value: session.pendingPermission?.id)
            }
            .scrollIndicators(.automatic)
            // Following the bottom is done by SwiftUI during layout (sizeChanges anchor), not by
            // scrollTo from onChange: scrollTo runs against the pre-layout content size, and
            // combined with the anchor's own adjustment it overshoots past the end of the
            // content, which shows as a blank viewport until you scroll.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(atBottom ? .bottom : .top, for: .sizeChanges)
            .defaultScrollAnchor(.bottom, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) { g in
                g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 60
            } action: { _, new in atBottom = new }
            .onChange(of: session.items.count) { old, new in
                // Grow the window with new items instead of sliding it: sliding drops a row off
                // the top, which shifts everything under a fixed offset.
                if old > 0, new > old, new - old < pageSize { visibleCount += new - old }
            }
            .onChange(of: session.pendingPermission?.id) { _, id in
                if id != nil { scrollToBottom(proxy) }
            }
            .onChange(of: lastUserItemID) { _, _ in scrollToBottom(proxy) }
            .onChange(of: session.loadingHistory) { _, loading in
                if !loading { reveal(proxy) }
            }
            .onAppear { if !session.loadingHistory { reveal(proxy) } }
            .opacity(revealed ? 1 : 0)
            .overlay(alignment: .bottomTrailing) {
                if !atBottom {
                    Button { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(bottomID, anchor: .bottom) } } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Theme.surface2))
                            .overlay(Circle().stroke(Theme.border))
                    }
                    .buttonStyle(.plain)
                    .padding(18)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: atBottom)
        }
    }

    /// The newest message the user sent; sending always jumps to the bottom.
    private var lastUserItemID: String? {
        session.items.last(where: { if case .user = $0.kind { true } else { false } })?.id
    }

    /// Explicit jumps (send, permission prompt) wait for the update's layout to land first.
    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async { proxy.scrollTo(bottomID, anchor: .bottom) }
    }

    /// Show the transcript only once its rows have laid out at the bottom, so switching
    /// sessions doesn't show markdown rows settling (jitter).
    private func reveal(_ proxy: ScrollViewProxy) {
        guard !revealed else { return }
        DispatchQueue.main.async {
            proxy.scrollTo(bottomID, anchor: .bottom)
            DispatchQueue.main.async { revealed = true }
        }
    }
}

struct EmptyState: View {
    let cwd: String
    var body: some View {
        VStack(spacing: 14) {
            BloomSpinner(size: 44)
            Text("What are we building?")
                .font(Theme.bold(Theme.baseSize + 6))
                .foregroundStyle(Color.white)
            Text(cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(Theme.font(Theme.baseSize - 2))
                .foregroundStyle(Theme.dim)
            Text("Drop images anywhere · ⌘V to paste · / for commands")
                .font(Theme.font(Theme.baseSize - 3))
                .foregroundStyle(Theme.faint)
        }
        .frame(maxWidth: .infinity)
    }
}

struct LiveBlock: View {
    let session: LiveSession
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.liveThinking.isEmpty && session.liveText.isEmpty {
                Text(session.liveThinking.suffix(600))
                    .font(Theme.font(Theme.baseSize - 2))
                    .italic()
                    .foregroundStyle(Theme.dim)
                    .lineLimit(6)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.purple.opacity(0.5)).frame(width: 2) }
            }
            if !session.liveText.isEmpty {
                MarkdownView(text: session.liveText)
            }
            ThinkingIndicator(started: session.turnStarted,
                              tokens: session.outputTokensThisTurn,
                              toolName: session.liveToolName.map { ToolCall(id: "", name: $0, input: [:], parentID: nil).displayName },
                              hasThinking: !session.liveThinking.isEmpty)
        }
    }
}

struct ItemRow: View {
    let item: ChatItem
    var body: some View {
        switch item.kind {
        case .user(let text, let images): UserBubble(text: text, images: images)
        case .text(let t): AssistantText(text: t)
        case .thinking(let t): ThinkingBlock(text: t)
        case .tool(let t): ToolCard(tool: t)
        case .notice(let msg, let isError):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(isError ? Theme.red : Theme.dim)
                Text(msg).font(Theme.font(Theme.baseSize - 1)).foregroundStyle(isError ? Theme.red : Theme.dim)
                    .textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill((isError ? Theme.red : Theme.dim).opacity(0.08)))
        }
    }
}

struct UserBubble: View {
    let text: String
    let images: [NSImage]
    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 8) {
                if !images.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(images.enumerated()), id: \.offset) { _, img in
                            Image(nsImage: img).resizable().scaledToFill()
                                .frame(width: 120, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
                                .contentShape(Rectangle())
                                .onTapGesture { Lightbox.shared.show(img) }
                                .onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
                                .help("Click to enlarge")
                        }
                    }
                }
                if !text.isEmpty {
                    Text(text)
                        .font(Theme.font(Theme.baseSize))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .textSelection(.enabled)
                        .lineSpacing(5)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(LinearGradient(colors: [Theme.user.opacity(0.16), Theme.user.opacity(0.08)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                        )
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.user.opacity(0.18)))
                }
            }
        }
        .padding(.top, 6)
    }
}

struct AssistantText: View {
    let text: String
    @State private var hover = false
    @State private var copied = false
    var body: some View {
        MarkdownView(text: text)
            .overlay(alignment: .topTrailing) {
                if hover {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(copied ? Theme.green : Theme.dim)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surface2))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 8, y: -8)
                    .transition(.opacity)
                }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

struct ThinkingBlock: View {
    let text: String
    @State private var open = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.spring(duration: 0.3)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle").foregroundStyle(Theme.purple)
                    Text("Thought").foregroundStyle(Theme.dim)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(Theme.font(Theme.baseSize - 2))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .font(Theme.font(Theme.baseSize - 2))
                    .italic()
                    .foregroundStyle(Theme.dim)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.purple.opacity(0.4)).frame(width: 2) }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
