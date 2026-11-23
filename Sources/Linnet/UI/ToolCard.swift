import SwiftUI

struct ToolCard: View {
    let tool: ToolCall
    @State private var open = false
    @State private var showAll = false

    private var statusColor: Color {
        if tool.result == nil { return Theme.accent2 }
        return tool.isError ? Theme.red : Theme.green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.spring(duration: 0.3)) { open.toggle() } } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(statusColor.opacity(0.15)).frame(width: 24, height: 24)
                        Image(systemName: tool.icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(statusColor)
                    }
                    Text(tool.displayName)
                        .font(Theme.bold(Theme.baseSize - 2))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text(tool.summary)
                        .font(Theme.font(Theme.baseSize - 2))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if tool.result == nil {
                        ProgressView().controlSize(.mini).tint(Theme.accent2)
                    } else if let diff = diffStat {
                        Text(diff).font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.dim)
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
                VStack(alignment: .leading, spacing: 10) {
                    detail
                    if let r = tool.result, !r.isEmpty {
                        let lines = r.split(separator: "\n", omittingEmptySubsequences: false)
                        let shown = showAll ? r : lines.prefix(30).joined(separator: "\n")
                        Text(shown)
                            .font(Theme.font(Theme.baseSize - 3))
                            .foregroundStyle(tool.isError ? Theme.red : Theme.dim)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                        if lines.count > 30 && !showAll {
                            Button("Show all \(lines.count) lines") { showAll = true }
                                .buttonStyle(.plain)
                                .font(Theme.font(Theme.baseSize - 3))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
    }

    private var diffStat: String? {
        guard tool.name == "Edit", let o = tool.input["old_string"] as? String, let n = tool.input["new_string"] as? String else { return nil }
        let a = o.split(separator: "\n").count, b = n.split(separator: "\n").count
        return "+\(b) −\(a)"
    }

    @ViewBuilder private var detail: some View {
        if tool.name == "Edit", let o = tool.input["old_string"] as? String, let n = tool.input["new_string"] as? String {
            DiffView(old: o, new: n)
        } else if tool.name == "Write", let c = tool.input["content"] as? String {
            CodeBlock(lang: ((tool.input["file_path"] as? String) as NSString?)?.pathExtension ?? "", code: String(c.prefix(6000)), size: Theme.baseSize - 2)
        } else if tool.name == "Bash", let c = tool.input["command"] as? String {
            CodeBlock(lang: "bash", code: c, size: Theme.baseSize - 2)
        } else if let path = tool.input["file_path"] as? String {
            Text(path).font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.dim).textSelection(.enabled)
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
    var body: some View {
        let o = old.split(separator: "\n", omittingEmptySubsequences: false)
        let n = new.split(separator: "\n", omittingEmptySubsequences: false)
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(o.enumerated()), id: \.offset) { _, l in line("−", String(l), Theme.red) }
                ForEach(Array(n.enumerated()), id: \.offset) { _, l in line("+", String(l), Theme.green) }
            }
            .padding(.vertical, 6)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
    }
    private func line(_ sign: String, _ s: String, _ c: Color) -> some View {
        HStack(spacing: 8) {
            Text(sign).foregroundStyle(c)
            Text(s.isEmpty ? " " : s).foregroundStyle(Theme.text).textSelection(.enabled)
        }
        .font(Theme.font(Theme.baseSize - 3))
        .padding(.horizontal, 10).padding(.vertical, 1)
        .frame(minWidth: 600, alignment: .leading)
        .background(c.opacity(0.08))
    }
}

struct PermissionCard: View {
    let request: PermissionRequest
    let session: LiveSession

    var body: some View {
        let tool = ToolCall(id: request.id, name: request.toolName, input: request.input, parentID: nil)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.accent2)
                Text("Allow \(tool.displayName)?").font(Theme.bold(Theme.baseSize)).foregroundStyle(Color.white)
                Text(request.description.isEmpty ? tool.summary : request.description)
                    .font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            if request.toolName == "Bash", let c = request.input["command"] as? String {
                CodeBlock(lang: "bash", code: c, size: Theme.baseSize - 2)
            } else if request.toolName == "Edit", let o = request.input["old_string"] as? String, let n = request.input["new_string"] as? String {
                DiffView(old: o, new: n)
            } else if let p = request.input["file_path"] as? String {
                Text(p).font(Theme.font(Theme.baseSize - 2)).foregroundStyle(Theme.text)
            }
            HStack(spacing: 10) {
                pill("Allow", key: "↩", color: Theme.green, filled: true) { session.answerPermission(allow: true) }
                    .keyboardShortcut(.return, modifiers: [])
                if !request.suggestions.isEmpty {
                    pill("Always allow", key: "⌘↩", color: Theme.green, filled: false) { session.answerPermission(allow: true, always: true) }
                        .keyboardShortcut(.return, modifiers: .command)
                }
                pill("Deny", key: "⌫", color: Theme.red, filled: false) { session.answerPermission(allow: false) }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.accent2.opacity(0.45), lineWidth: 1.2))
        .shadow(color: Theme.accent2.opacity(0.12), radius: 14)
    }

    private func pill(_ title: String, key: String, color: Color, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(Theme.bold(Theme.baseSize - 2))
                Text(key).font(Theme.font(Theme.baseSize - 4)).opacity(0.6)
            }
            .foregroundStyle(filled ? Color.black : color)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Capsule().fill(filled ? color : color.opacity(0.1)))
            .overlay(Capsule().stroke(color.opacity(filled ? 0 : 0.4)))
        }
        .buttonStyle(.plain)
    }
}
