import SwiftUI

struct ToolCard: View {
    let tool: ToolCall
    var externalOpen: Bool? = nil
    var externalShowAllResult: Bool? = nil
    var externalShowAllDiff: Bool? = nil
    var onToggleOpen: (() -> Void)? = nil
    var onShowAllResult: (() -> Void)? = nil
    var onShowAllDiff: (() -> Void)? = nil

    @State private var localOpen = false

    private var open: Bool { externalOpen ?? localOpen }

    private var statusColor: Color {
        if tool.result == nil { return Theme.accent2 }
        return tool.isError ? Theme.red : Theme.green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if let onToggleOpen {
                    onToggleOpen()
                } else {
                    withAnimation(.spring(duration: 0.3)) { localOpen.toggle() }
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(statusColor.opacity(0.15)).frame(width: 24, height: 24)
                        Image(systemName: tool.icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(statusColor)
                    }
                    Text(tool.displayName)
                        .font(Theme.bold(Theme.baseSize - 2))
                        .foregroundStyle(Theme.textStrong.opacity(0.9))
                    Text(tool.summary)
                        .font(Theme.mono(Theme.baseSize - 2))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if tool.result == nil {
                        ProgressView().controlSize(.mini).tint(Theme.accent2)
                    } else if let diff = tool.diffStat {
                        Text(diff).font(Theme.mono(Theme.baseSize - 3)).foregroundStyle(Theme.dim)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                ToolCardDetailView(
                    tool: tool,
                    externalShowAllResult: externalShowAllResult,
                    externalShowAllDiff: externalShowAllDiff,
                    onShowAllResult: onShowAllResult,
                    onShowAllDiff: onShowAllDiff
                )
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
    }
}

struct ToolCardDetailView: View {
    let tool: ToolCall
    var externalShowAllResult: Bool? = nil
    var externalShowAllDiff: Bool? = nil
    var onShowAllResult: (() -> Void)? = nil
    var onShowAllDiff: (() -> Void)? = nil
    @State private var localShowAll = false

    private var showAll: Bool { externalShowAllResult ?? localShowAll }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            detail
            if let r = tool.result, !r.isEmpty {
                let preview = showAll ? (text: r, extraLines: 0, totalLines: 0, charTruncated: false)
                                      : Self.previewLines(r, limit: 30, maxChars: 6000)
                Text(preview.text)
                    .font(Theme.mono(Theme.baseSize - 3))
                    .foregroundStyle(tool.isError ? Theme.red : Theme.dim)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                if !showAll && (preview.extraLines > 0 || preview.charTruncated) {
                    let label = preview.extraLines > 0
                        ? "Show all \(preview.totalLines) lines"
                        : "Show full output"
                    Button(label) {
                        if let onShowAllResult { onShowAllResult() } else { localShowAll = true }
                    }
                    .buttonStyle(.plain)
                    .font(Theme.font(Theme.baseSize - 3))
                    .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private static func previewLines(_ s: String, limit: Int, maxChars: Int) -> (text: String, extraLines: Int, totalLines: Int, charTruncated: Bool) {
        var count = 0
        var cutIndex: String.UTF8View.Index?
        let utf8 = s.utf8
        var i = utf8.startIndex
        var bytes = 0
        var maxCharCut: String.UTF8View.Index?
        while i < utf8.endIndex {
            if utf8[i] == 0x0A {
                count += 1
                if count == limit && cutIndex == nil { cutIndex = i }
            }
            bytes += 1
            i = utf8.index(after: i)
            if bytes == maxChars && maxCharCut == nil { maxCharCut = i }
        }
        let total = count + 1
        let effectiveCut: String.UTF8View.Index?
        switch (cutIndex, maxCharCut) {
        case let (a?, b?): effectiveCut = a < b ? a : b
        case let (a?, nil): effectiveCut = a
        case let (nil, b?): effectiveCut = b
        case (nil, nil): effectiveCut = nil
        }
        guard let effectiveCut else { return (s, 0, total, false) }
        let shownText = String(decoding: utf8[..<effectiveCut], as: UTF8.self)
        return (shownText, max(0, total - limit), total, maxCharCut != nil && cutIndex == nil)
    }

    @ViewBuilder private var detail: some View {
        if tool.name == "Edit", let o = tool.input["old_string"] as? String, let n = tool.input["new_string"] as? String {
            DiffView(old: o, new: n, externalShowAll: externalShowAllDiff, onShowAll: onShowAllDiff)
        } else if tool.name == "Write", let c = tool.input["content"] as? String {
            CodeBlock(lang: ((tool.input["file_path"] as? String) as NSString?)?.pathExtension ?? "", code: String(c.prefix(6000)), size: Theme.baseSize - 2)
        } else if tool.name == "Bash", let c = tool.input["command"] as? String {
            CodeBlock(lang: "bash", code: c, size: Theme.baseSize - 2)
        } else if let path = tool.input["file_path"] as? String {
            Text(path).font(Theme.mono(Theme.baseSize - 3)).foregroundStyle(Theme.dim).textSelection(.enabled)
        } else if !tool.input.isEmpty,
                  let d = try? JSONSerialization.data(withJSONObject: tool.input, options: [.prettyPrinted, .sortedKeys]),
                  let s = String(data: d, encoding: .utf8) {
            CodeBlock(lang: "json", code: String(s.prefix(4000)), size: Theme.baseSize - 2)
        }
    }
}

struct DiffView: View {
    let old: String
    let new: String
    var externalShowAll: Bool? = nil
    var onShowAll: (() -> Void)? = nil
    @State private var localShowAll = false
    private let limit = 120

    private var showAll: Bool { externalShowAll ?? localShowAll }

    var body: some View {
        let o = old.split(separator: "\n", omittingEmptySubsequences: false)
        let n = new.split(separator: "\n", omittingEmptySubsequences: false)
        let truncated = !showAll && (o.count > limit || n.count > limit)
        let shownO = truncated ? o.prefix(limit) : o[...]
        let shownN = truncated ? n.prefix(limit) : n[...]
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    if !shownO.isEmpty {
                        diffBlock(sign: "−", lines: shownO, color: Theme.red)
                    }
                    if !shownN.isEmpty {
                        diffBlock(sign: "+", lines: shownN, color: Theme.green)
                    }
                }
                .padding(.vertical, 6)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            if truncated {
                Button("Show full diff (\(o.count + n.count) lines)") {
                    if let onShowAll { onShowAll() } else { localShowAll = true }
                }
                .buttonStyle(.plain)
                .font(Theme.font(Theme.baseSize - 3))
                .foregroundStyle(Theme.accent)
            }
        }
    }

    private func diffBlock(sign: String, lines: ArraySlice<Substring>, color: Color) -> some View {
        Text(Self.attributedLines(sign: sign, lines: lines, color: color))
            .font(Theme.mono(Theme.baseSize - 3))
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .frame(minWidth: 600, alignment: .leading)
            .background(color.opacity(0.08))
    }

    private static func attributedLines(sign: String, lines: ArraySlice<Substring>, color: Color) -> AttributedString {
        var result = AttributedString()
        for (idx, line) in lines.enumerated() {
            if idx > 0 { result.append(AttributedString("\n")) }
            var prefix = AttributedString("\(sign)  ")
            prefix.foregroundColor = color
            result.append(prefix)
            var body = AttributedString(line.isEmpty ? " " : String(line))
            body.foregroundColor = Theme.text
            result.append(body)
        }
        return result
    }
}

struct PermissionCard: View {
    let request: PermissionRequest
    let session: LiveSession

    var body: some View {
        if request.isQuestion {
            QuestionCard(request: request, draft: request.draft, session: session)
        } else {
            approvalCard
        }
    }

    private var approvalCard: some View {
        let tool = ToolCall(id: request.id, name: request.toolName, input: request.input, parentID: nil)
        let plan = request.toolName == "ExitPlanMode" ? request.input["plan"] as? String : nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.accent2)
                Text(plan != nil ? "Approve this plan?" : "Allow \(tool.displayName)?")
                    .font(Theme.bold(Theme.baseSize)).foregroundStyle(Theme.textStrong)
                if plan == nil {
                    Text(request.description.isEmpty ? tool.summary : request.description)
                        .font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                PermissionOrigin(request: request, session: session)
            }
            if request.toolName == "Bash", let c = request.input["command"] as? String {
                CodeBlock(lang: "bash", code: c, size: Theme.baseSize - 2)
            } else if request.toolName == "Edit", let o = request.input["old_string"] as? String, let n = request.input["new_string"] as? String {
                if let p = request.input["file_path"] as? String { pathLabel(p) }
                // State lives on the request: the row's height is measured on a separate copy of this view.
                DiffView(old: o, new: n, externalShowAll: request.draft.showFullDiff) { request.draft.showFullDiff = true }
            } else if let plan {
                MarkdownView(text: plan, size: Theme.baseSize - 1)
            } else if let p = request.input["file_path"] as? String {
                pathLabel(p)
                if let c = request.input["content"] as? String, !c.isEmpty {
                    CodeBlock(lang: (p as NSString).pathExtension, code: Self.preview(c), size: Theme.baseSize - 2)
                }
            } else if !request.input.isEmpty,
                      let d = try? JSONSerialization.data(withJSONObject: request.input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                CodeBlock(lang: "input", code: Self.preview(String(decoding: d, as: UTF8.self)), size: Theme.baseSize - 2)
            }
            HStack(spacing: 10) {
                pill("Allow", key: "↩", color: Theme.green, filled: true) { session.answerPermission(allow: true) }
                    .keyboardShortcut(.return, modifiers: [])
                    .demoTarget("permissionAllow")
                if !request.suggestions.isEmpty {
                    pill("Always allow", key: "⌘↩", color: Theme.green, filled: false) { session.answerPermission(allow: true, always: true) }
                        .keyboardShortcut(.return, modifiers: .command)
                }
                pill("Deny", key: "⌘⌫", color: Theme.red, filled: false) { session.answerPermission(allow: false) }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent2.opacity(0.45), lineWidth: 1.2))
        .shadow(color: Theme.accent2.opacity(0.12), radius: 14)
    }

    private func pathLabel(_ p: String) -> some View {
        Text(p).font(Theme.mono(Theme.baseSize - 2)).foregroundStyle(Theme.text)
    }

    /// Enough to judge the request without pushing the buttons off screen.
    private static func preview(_ s: String, lines limit: Int = 25) -> String {
        let all = s.split(separator: "\n", omittingEmptySubsequences: false)
        let head = all.prefix(limit).joined(separator: "\n")
        let cut = head.count > 4000 ? String(head.prefix(4000)) + "…" : head
        return all.count > limit ? cut + "\n… \(all.count - limit) more lines" : cut
    }

    private func pill(_ title: String, key: String, color: Color, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(Theme.bold(Theme.baseSize - 2))
                Text(key).font(Theme.font(Theme.baseSize - 4)).opacity(0.6)
            }
            .foregroundStyle(filled ? Theme.onAccent : color)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(filled ? color : color.opacity(0.1)))
            .overlay(Capsule().stroke(color.opacity(filled ? 0 : 0.4)))
        }
        .buttonStyle(.plain)
    }
}

/// Which subagent is asking, and how many more requests wait behind this one.
struct PermissionOrigin: View {
    let request: PermissionRequest
    let session: LiveSession
    var body: some View {
        let more = session.pendingPermissions.count - 1
        let parts = [session.agentName(for: request).map { "Agent: \($0)" }, more > 0 ? "+\(more) waiting" : nil].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.dim).lineLimit(1)
        }
    }
}

/// AskUserQuestion: lets the user pick an answer per question and sends the picks back to the CLI.
struct QuestionCard: View {
    let request: PermissionRequest
    @Bindable var draft: QuestionDraft
    let session: LiveSession

    private var answers: [String: String]? { draft.answers(for: request.questions) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.bubble.fill").foregroundStyle(Theme.accent2)
                Text(request.questions.count == 1 ? "Claude has a question" : "Claude has \(request.questions.count) questions")
                    .font(Theme.bold(Theme.baseSize)).foregroundStyle(Theme.textStrong)
                Spacer(minLength: 0)
                PermissionOrigin(request: request, session: session)
            }
            ForEach(request.questions) { q in questionView(q) }
            HStack(spacing: 10) {
                Button(action: submit) {
                    HStack(spacing: 6) {
                        Text("Submit").font(Theme.bold(Theme.baseSize - 2))
                        Text("↩").font(Theme.font(Theme.baseSize - 4)).opacity(0.6)
                    }
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.accent))
                    .opacity(answers == nil ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(answers == nil)
                .keyboardShortcut(.return, modifiers: [])
                Button { session.answerPermission(allow: false) } label: {
                    HStack(spacing: 6) {
                        Text("Skip").font(Theme.bold(Theme.baseSize - 2))
                        Text("⌘⌫").font(Theme.font(Theme.baseSize - 4)).opacity(0.6)
                    }
                    .foregroundStyle(Theme.dim)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.surface2.opacity(0.6)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.delete, modifiers: .command)
                if request.questions.contains(where: \.multiSelect) {
                    Text("Pick one or more").font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent2.opacity(0.45), lineWidth: 1.2))
        .shadow(color: Theme.accent2.opacity(0.12), radius: 14)
    }

    private func questionView(_ q: AskQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !q.header.isEmpty {
                    Text(q.header).font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.dim)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.surface2))
                }
                Text(q.question).font(Theme.bold(Theme.baseSize - 1)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(q.options) { o in optionRow(o, in: q) }
                HStack(spacing: 10) {
                    Image(systemName: "pencil").foregroundStyle(Theme.faint).frame(width: 18)
                    TextField("Other…", text: Binding(
                        get: { draft.other[q.question] ?? "" },
                        set: { v in
                            draft.other[q.question] = v
                            if !q.multiSelect, !v.isEmpty { draft.picked[q.question] = [] }
                        }))
                        .textFieldStyle(.plain)
                        .font(Theme.font(Theme.baseSize - 2))
                        .foregroundStyle(Theme.text)
                        .onSubmit(submit)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
            }
        }
    }

    private func optionRow(_ o: AskQuestion.Option, in q: AskQuestion) -> some View {
        let on = draft.picked[q.question]?.contains(o.label) == true
        let icon = q.multiSelect ? (on ? "checkmark.square.fill" : "square") : (on ? "largecircle.fill.circle" : "circle")
        return Button { draft.toggle(o.label, in: q) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(on ? Theme.accent : Theme.faint).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(o.label).font(Theme.bold(Theme.baseSize - 2)).foregroundStyle(on ? Theme.textStrong : Theme.text)
                    if !o.description.isEmpty {
                        Text(o.description).font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.accent.opacity(0.12) : Theme.well))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Theme.accent.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        guard let a = answers else { return }
        session.answerQuestions(a)
    }
}
