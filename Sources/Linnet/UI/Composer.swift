import SwiftUI
import AppKit
import UniformTypeIdentifiers

@Observable
final class ComposerState {
    var text = ""
    var attachments: [Attachment] = []
    var history: [String] = []
    let dictation = Dictation()

    /// Start/stop speech-to-text. Spoken words are appended after whatever is already typed.
    func toggleDictation() {
        let base = text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? text : text + " "
        dictation.toggle { [weak self] spoken in
            guard let self else { return }
            self.text = base + spoken
            self.lastDictated = self.text
        }
    }

    /// Last text written by dictation; any other change while listening is a keyboard edit.
    private var lastDictated: String?

    /// Called on every text change: typing while the mic is on stops dictation so the edit sticks.
    func textChanged(to new: String) {
        guard dictation.isActive, new != lastDictated else { return }
        dictation.stop()
    }

    func add(images: [NSImage]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let built = images.compactMap { Attachment.from(image: $0) }
            DispatchQueue.main.async { self.attachments.append(contentsOf: built) }
        }
    }
    func add(urls: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let built = urls.compactMap { Attachment.from(fileURL: $0) }
            DispatchQueue.main.async { self.attachments.append(contentsOf: built) }
        }
    }
}

struct Composer: View {
    @Bindable var session: LiveSession
    @Bindable var state: ComposerState
    @FocusState private var focused: Bool
    @State private var slashIndex = 0

    private var slashMatches: [String] {
        guard state.text.hasPrefix("/"), !state.text.contains(" "), !state.text.contains("\n") else { return [] }
        let q = state.text.dropFirst().lowercased()
        return session.slashCommands.filter { q.isEmpty || $0.lowercased().contains(q) }.prefix(8).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !session.queued.isEmpty {
                QueueBanner(items: session.queued,
                            isRunning: session.isRunning,
                            onSendNow: { session.sendQueuedNow(id: $0) },
                            onRemove: { session.removeQueued(id: $0) })
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let sq = session.sideQuestion {
                SideQuestionCard(state: sq) { session.sideQuestion = nil }
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !slashMatches.isEmpty {
                SlashMenu(items: slashMatches, selected: slashIndex) { pick($0) }
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 10) {
                if !state.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(state.attachments) { a in
                                Image(nsImage: a.thumbnail).resizable().scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                    .onTapGesture { Lightbox.shared.show(a.thumbnail) }
                                    .overlay(alignment: .topTrailing) {
                                        Button { withAnimation { state.attachments.removeAll { $0.id == a.id } } } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(Color.white, Color.black.opacity(0.7))
                                        }
                                        .buttonStyle(.plain).padding(3)
                                    }
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    if state.text.isEmpty {
                        Text(placeholder)
                            .font(Theme.font(Theme.baseSize))
                            .foregroundStyle(Theme.faint)
                            .padding(.leading, 5).padding(.top, 1)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $state.text)
                        .font(Theme.font(Theme.baseSize))
                        .lineSpacing(5)   // ~1.5 line height like Cursor's input; matches transcript text
                        .foregroundStyle(Theme.text)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.never)
                        .focused($focused)
                        .frame(minHeight: 24, maxHeight: 220)
                        .fixedSize(horizontal: false, vertical: true)
                        .onKeyPress(.return, phases: .down) { press in
                            // Return while composing (Bangla, Japanese… input methods) confirms the word.
                            if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
                            if !slashMatches.isEmpty { pick(slashMatches[min(slashIndex, slashMatches.count - 1)]); return .handled }
                            let typed = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let perm = session.pendingPermission, perm.isQuestion {
                                // Typing a reply answers a single question; otherwise Enter submits the card's picks.
                                if perm.questions.count == 1, !typed.isEmpty, state.attachments.isEmpty {
                                    session.answerQuestions([perm.questions[0].question: typed])
                                    state.history.append(state.text)
                                    state.text = ""
                                } else if let a = perm.draft.answers(for: perm.questions) {
                                    session.answerQuestions(a)
                                }
                                return .handled
                            }
                            if session.pendingPermission != nil, typed.isEmpty, state.attachments.isEmpty {
                                session.answerPermission(allow: true)
                                return .handled
                            }
                            submit(); return .handled
                        }
                        .onKeyPress(.tab) {
                            guard !slashMatches.isEmpty else { return .ignored }
                            pick(slashMatches[min(slashIndex, slashMatches.count - 1)]); return .handled
                        }
                        .onKeyPress(.upArrow) {
                            if !slashMatches.isEmpty { slashIndex = max(0, slashIndex - 1); return .handled }
                            if state.text.isEmpty, let last = state.history.last { state.text = last; return .handled }
                            return .ignored
                        }
                        .onKeyPress(.downArrow) {
                            guard !slashMatches.isEmpty else { return .ignored }
                            slashIndex = min(slashMatches.count - 1, slashIndex + 1); return .handled
                        }
                        .onKeyPress(.escape) {
                            if session.sideQuestion != nil { session.sideQuestion = nil; return .handled }
                            if session.isRunning { session.interrupt(); return .handled }
                            return .ignored
                        }
                }
                    // Sits directly above the send arrow.
                    MicButton(dictation: state.dictation) { state.toggleDictation(); focused = true }
                        .frame(width: 30)
                        .offset(y: -4)
                }
                HStack(spacing: 6) {
                    ModelMenu(session: session)
                    EffortMenu(session: session)
                    ModeMenu(session: session)
                    Button { pickImages() } label: {
                        Image(systemName: "photo.badge.plus").font(.system(size: 13)).foregroundStyle(Theme.dim)
                            .padding(6).hoverHighlight(radius: 6)
                    }
                    .buttonStyle(.plain).help("Attach images")
                    CacheChip(session: session)
                    AgentsChip(session: session)
                    Spacer(minLength: 0)
                    sendButton
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(focused ? AnyShapeStyle(LinearGradient(colors: [Theme.accent.opacity(0.7), Theme.accent2.opacity(0.4)],
                                                                    startPoint: .leading, endPoint: .trailing))
                                    : AnyShapeStyle(Theme.border), lineWidth: 1.2)
            )
            .shadow(color: focused ? Theme.accent.opacity(0.10) : .clear, radius: 18)
            .animation(.easeOut(duration: 0.2), value: focused)
        }
        .animation(.spring(duration: 0.3), value: slashMatches)
        .animation(.spring(duration: 0.3), value: session.sideQuestion?.id)
        .animation(.spring(duration: 0.3), value: state.attachments.count)
        .animation(.spring(duration: 0.25), value: session.queued.count)
        .onChange(of: state.text) { _, new in slashIndex = 0; state.textChanged(to: new) }
        .onAppear { focused = true }
        .onChange(of: session.id) { _, _ in slashIndex = 0; focused = true }
    }

    private var placeholder: String {
        switch state.dictation.phase {
        case .listening: return "Listening… speak now"
        case .starting: return "Starting microphone…"
        case .error(let msg): return msg
        case .idle: return session.isRunning ? "Queue a follow-up…" : "Message Claude…"
        }
    }

    private var sendButton: some View {
        Group {
            if session.isRunning && state.text.isEmpty && state.attachments.isEmpty {
                Button { session.interrupt() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.bg)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.text))
                }
                .help("Stop (Esc)")
            } else {
                let ready = !state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.attachments.isEmpty
                Button { submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(ready ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Theme.faint)))
                        .scaleEffect(ready ? 1 : 0.92)
                        .animation(.spring(duration: 0.25, bounce: 0.4), value: ready)
                }
                .disabled(!ready)
            }
        }
        .buttonStyle(.plain)
    }

    private func pick(_ cmd: String) {
        state.text = "/" + cmd + " "
    }

    private func submit() {
        if state.dictation.isActive { state.dictation.stop() }
        if state.text.trimmingCharacters(in: .whitespacesAndNewlines) == "/voice" {
            state.text = ""
            state.toggleDictation()
            return
        }
        let t = state.text
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.attachments.isEmpty else { return }
        guard session.send(text: t, attachments: state.attachments) else { return } // keep the draft
        if !t.isEmpty { state.history.append(t) }
        state.text = ""
        state.attachments = []
    }

    private func pickImages() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image]
        if p.runModal() == .OK { state.add(urls: p.urls) }
    }
}

struct MicButton: View {
    let dictation: Dictation
    let action: () -> Void
    var body: some View {
        let active = dictation.isActive
        Button(action: action) {
            Image(systemName: active ? "mic.fill" : "mic")
                .font(.system(size: 13))
                .foregroundStyle(active ? Theme.red : Theme.text.opacity(0.85))
                .padding(6)
                .background(
                    Circle().fill(Theme.red.opacity(active ? 0.15 + Double(dictation.level) * 0.35 : 0))
                        .scaleEffect(active ? 1 + CGFloat(dictation.level) * 0.35 : 1)
                        .animation(.easeOut(duration: 0.1), value: dictation.level)
                )
                .hoverHighlight(radius: 6)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .help(active ? "Stop dictation (⇧⌘D)" : "Dictate (⇧⌘D)")
    }
}

struct SlashMenu: View {
    let items: [String]
    let selected: Int
    let pick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element) { i, c in
                Button { pick(c) } label: {
                    HStack {
                        Text("/" + c).font(Theme.font(Theme.baseSize - 1))
                            .foregroundStyle(i == selected ? Theme.textStrong : Theme.text)
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(i == selected ? Theme.accent.opacity(0.18) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
    }
}

struct ChipLabel: View {
    let icon: String
    let text: String
    var tint: Color = Theme.text.opacity(0.85)
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(text).font(Theme.font(Theme.baseSize - 3))
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Capsule().fill(Theme.surface2))
        .overlay(Capsule().stroke(Theme.border))
    }
}

struct ModelMenu: View {
    let session: LiveSession
    var body: some View {
        Menu {
            ForEach(ModelOption.all) { m in
                Button { session.setModel(m.id) } label: {
                    if m.matches(session.shownModel) { Label(m.label, systemImage: "checkmark") } else { Text(m.label) }
                }
            }
        } label: {
            ChipLabel(icon: "cpu", text: ModelOption.label(for: session.shownModel), tint: Theme.text.opacity(0.85))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Model")
    }
}

struct SideQuestionCard: View {
    let state: SideQuestionState
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("/btw")
                    .font(Theme.bold(Theme.baseSize - 4))
                    .foregroundStyle(Theme.accent)
                Text(state.question)
                    .font(Theme.font(Theme.baseSize - 2))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.dim).padding(4).hoverHighlight(radius: 4)
                }
                .buttonStyle(.plain).help("Dismiss (Esc)")
            }
            if let a = state.answer {
                ScrollView {
                    MarkdownView(text: a, size: Theme.baseSize - 1, useCache: false)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
            } else if let e = state.error {
                Text(e).font(Theme.font(Theme.baseSize - 2)).foregroundStyle(.red).textSelection(.enabled)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Thinking on the side…").font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.faint)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
    }
}

struct QueueBanner: View {
    let items: [QueuedMessage]
    let isRunning: Bool
    let onSendNow: (UUID) -> Void
    let onRemove: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Queued (\(items.count))")
                .font(Theme.bold(Theme.baseSize - 4))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 4)
            ForEach(items) { q in
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent2)
                    Text(q.text.isEmpty ? "[\(q.attachments.count) image\(q.attachments.count == 1 ? "" : "s")]" : q.text)
                        .font(Theme.font(Theme.baseSize - 2))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if !q.text.isEmpty && !q.attachments.isEmpty {
                        Text("+\(q.attachments.count)")
                            .font(Theme.font(Theme.baseSize - 4))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 0)
                    if !isRunning {
                        Button("Send") { onSendNow(q.id) }
                            .buttonStyle(.plain)
                            .font(Theme.bold(Theme.baseSize - 3))
                            .foregroundStyle(Theme.accent)
                    }
                    Button { onRemove(q.id) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.dim)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from queue")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            }
        }
    }
}

struct EffortMenu: View {
    let session: LiveSession
    static let levels = ["low", "medium", "high", "xhigh", "max"]
    var body: some View {
        let available = ModelOption.effortLevels(for: session.shownModel)
        Menu {
            Button("Default") { session.setEffort(nil) }
            ForEach(available, id: \.self) { l in
                Button { session.setEffort(l) } label: {
                    if session.shownEffort == l { Label(l, systemImage: "checkmark") } else { Text(l) }
                }
            }
        } label: {
            ChipLabel(icon: "gauge.with.dots.needle.50percent", text: session.shownEffort ?? "effort")
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Effort — applies from the next message")
    }
}

struct ModeMenu: View {
    let session: LiveSession
    var body: some View {
        Menu {
            ForEach(PermissionMode.allCases) { m in
                Button { session.setPermissionMode(m) } label: {
                    if session.permissionMode == m { Label(m.label, systemImage: "checkmark") } else { Label(m.label, systemImage: m.icon) }
                }
            }
        } label: {
            ChipLabel(icon: session.permissionMode.icon, text: session.permissionMode.label,
                      tint: session.permissionMode == .bypassPermissions ? Theme.red : Theme.text.opacity(0.85))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Permission mode (⇧Tab)")
    }
}
