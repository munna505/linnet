import SwiftUI

// MARK: prompt cache

/// "60m" countdown of how long the prompt cache stays warm, like Cursor's Claude Code extension.
struct CacheChip: View {
    let session: LiveSession

    var body: some View {
        if let touch = session.cacheTouch {
            TimelineView(.periodic(from: .now, by: 5)) { ctx in
                let left = session.isRunning ? session.cacheTTL : touch.addingTimeInterval(session.cacheTTL).timeIntervalSince(ctx.date)
                let warm = left > 0
                let mins = Int(ceil(left / 60))
                let low = warm && left < 5 * 60 && session.cacheTTL > 5 * 60
                HStack(spacing: 5) {
                    Image(systemName: warm ? "clock" : "snowflake").font(.system(size: 12, weight: .medium))
                    Text(warm ? (left < 60 ? "<1m" : "\(mins)m") : "cold")
                        .font(Theme.font(Theme.baseSize - 3)).monospacedDigit()
                }
                .foregroundStyle(warm ? (low ? Theme.accent2 : Theme.dim) : Theme.faint)
                .padding(.horizontal, 6).padding(.vertical, 5)
                .hoverHighlight(radius: 6)
                .help(warm
                      ? (session.isRunning ? "Prompt cache warm (refreshing while Claude works)."
                                           : "Prompt cache warm, about \(mins) min left.")
                      : "Prompt cache expired. The next message re-writes the whole context, so it's slower and uses more of your limit.")
            }
        }
    }
}

// MARK: agents chip

struct AgentsChip: View {
    let session: LiveSession
    @State private var open = false
    @State private var room: CGFloat = 560

    var body: some View {
        if !session.agents.isEmpty {
            let running = session.agents.filter { $0.status == .running }.count
            let n = session.agents.count
            Button {
                if !open { room = Self.roomAbovePointer() }
                open.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 12, weight: .medium))
                    StatusDot(status: running > 0 ? .running : .completed, size: 6)
                    Text(running > 0 ? "\(running) running" : "\(n) agent\(n == 1 ? "" : "s")")
                        .font(Theme.font(Theme.baseSize - 3)).monospacedDigit()
                }
                .foregroundStyle(running > 0 ? Theme.text : Theme.dim)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Capsule().fill(Theme.surface2))
                .overlay(Capsule().stroke(running > 0 ? Theme.green.opacity(0.35) : Theme.border))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Subagents in this session")
            .demoTarget("agentsChip")
            .popover(isPresented: $open, arrowEdge: .top) {
                AgentMap(session: session, room: room)
                    .frame(width: 460)
                    .preferredColorScheme(ThemeSettings.shared.appearance.colorScheme)
            }
        }
    }
}

extension AgentsChip {
    /// Height the popover can use above the chip (the pointer is on it when it's clicked), minus the arrow and a margin.
    static func roomAbovePointer() -> CGFloat {
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return 560 }
        return screen.visibleFrame.maxY - p.y - 40
    }
}

struct StatusDot: View {
    let status: AgentTask.Status
    var size: CGFloat = 7
    @State private var pulse = false

    var color: Color {
        switch status { case .running: Theme.green; case .completed: Theme.faint; case .failed: Theme.red; case .stopped: Theme.accent2 }
    }

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .overlay {
                if status == .running {
                    Circle().stroke(Theme.green, lineWidth: 1.5)
                        .scaleEffect(pulse ? 2.4 : 1).opacity(pulse ? 0 : 0.8)
                        .onAppear { withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true } }
                }
            }
    }
}

// MARK: agent map popover

struct AgentMap: View {
    let session: LiveSession
    /// Height available above the chip. The popover takes one fixed height for both the list and the detail:
    /// NSPopover keeps its top edge when its content grows, so going list -> detail pushed it off the bottom of the screen.
    var room: CGFloat = 560
    @State private var selected: AgentTask?

    var body: some View {
        Group {
            if let a = selected {
                AgentDetailView(session: session, agent: a) { withAnimation(.easeOut(duration: 0.18)) { selected = nil } }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                list.transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(height: min(540, max(260, room)), alignment: .top)
        .background(Theme.bg)
        .onAppear {
            if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_AGENTMAP"] == "detail" { selected = sorted.first }
        }
    }

    private var sorted: [AgentTask] {
        session.agents.sorted {
            if ($0.status == .running) != ($1.status == .running) { return $0.status == .running }
            return $0.started > $1.started
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agent map").font(Theme.bold(Theme.baseSize))
                let n = session.agents.count, r = session.agents.filter { $0.status == .running }.count
                Text("\(n) agent\(n == 1 ? "" : "s")\(r > 0 ? " · \(r) running" : "") · click an agent for details")
                    .font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            Divider().overlay(Theme.titlebarBorder)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(sorted) { a in
                        Button { withAnimation(.easeOut(duration: 0.18)) { selected = a } } label: { AgentRow(agent: a) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
        }
        .foregroundStyle(Theme.text)
    }
}

struct AgentRow: View {
    let agent: AgentTask
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            StatusDot(status: agent.status).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.description).font(Theme.bold(Theme.baseSize - 2)).lineLimit(1)
                if agent.status == .running {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(AgentFormat.line(agent))
                            .font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint).lineLimit(1)
                    }
                } else {
                    Text(AgentFormat.line(agent))
                        .font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint).lineLimit(1)
                }
                if agent.status == .running, let t = agent.lastTool {
                    Text("Using \(AgentFormat.toolName(t))…").font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.green.opacity(0.85))
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).padding(.top, 5)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .contentShape(Rectangle())
        .hoverHighlight(radius: 8)
    }
}

enum AgentFormat {
    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
    static func tokens(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk tokens", Double(n) / 1000) : "\(n) tokens"
    }
    static func toolName(_ n: String) -> String {
        ToolCall.formatDisplayName(n)
    }
    static func line(_ a: AgentTask) -> String {
        var parts = [a.agentType]
        if a.model != nil { parts.append(ModelOption.label(for: a.model)) }
        if a.started != .distantPast { parts.append(duration(a.duration)) }
        if a.tokens > 0 { parts.append(tokens(a.tokens)) }
        if a.toolUses > 0 { parts.append("\(a.toolUses) tool\(a.toolUses == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

struct AgentDetailView: View {
    let session: LiveSession
    let agent: AgentTask
    let back: () -> Void
    @State private var detail = AgentDetail()
    @State private var showPrompt = false
    @State private var showTools = false
    @State private var lastFileStamp: String?

    private var dir: URL { AgentFiles.dir(cwd: session.cwd, sessionID: session.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: back) {
                    Image(systemName: "arrow.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                        .frame(width: 24, height: 24).hoverHighlight(radius: 6)
                }.buttonStyle(.plain)
                StatusDot(status: agent.status)
                Text(agent.description).font(Theme.bold(Theme.baseSize)).lineLimit(2)
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text([agent.status.label, agent.agentType, agent.model.map { ModelOption.label(for: $0) },
                              agent.isBackground ? "background" : "foreground"].compactMap { $0 }.joined(separator: " · "))
                        if agent.status == .running {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text([agent.started != .distantPast ? AgentFormat.duration(agent.duration) : nil,
                                      agent.tokens > 0 ? AgentFormat.tokens(agent.tokens) : (detail.tokens > 0 ? AgentFormat.tokens(detail.tokens) : nil)]
                                    .compactMap { $0 }.joined(separator: " · "))
                            }
                        } else {
                            Text([agent.started != .distantPast ? AgentFormat.duration(agent.duration) : nil,
                                  agent.tokens > 0 ? AgentFormat.tokens(agent.tokens) : (detail.tokens > 0 ? AgentFormat.tokens(detail.tokens) : nil)]
                                .compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                    .font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.dim)

                    let prompt = agent.prompt.isEmpty ? (detail.prompt ?? "") : agent.prompt
                    if !prompt.isEmpty {
                        section("Prompt", open: $showPrompt) {
                            Text(prompt).font(Theme.mono(Theme.baseSize - 4)).foregroundStyle(Theme.dim)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8).background(RoundedRectangle(cornerRadius: 6).fill(Theme.well))
                        }
                    }

                    section("Tool calls (\(detail.tools.count))", open: $showTools) {
                        if detail.tools.isEmpty {
                            Text(agent.status == .running ? "Waiting for the first tool call…" : "No tool calls.")
                                .font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(detail.tools) { t in
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    Image(systemName: t.icon).font(.system(size: 10)).foregroundStyle(t.isError ? Theme.red : Theme.faint).frame(width: 14)
                                    Text(t.displayName).font(Theme.bold(Theme.baseSize - 4)).foregroundStyle(Theme.text)
                                    Text(t.summary).font(Theme.mono(Theme.baseSize - 5)).foregroundStyle(Theme.faint).lineLimit(1).truncationMode(.middle)
                                    if t.result == nil && agent.status == .running {
                                        ProgressView().controlSize(.mini)
                                    }
                                }
                            }
                        }
                    }
                    if let report = agent.summary ?? detail.report, !report.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Report").font(Theme.bold(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
                            MarkdownView(text: report, size: Theme.baseSize - 2).textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.well))
                    }

                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
        .foregroundStyle(Theme.text)
        .task(id: agent.id) {
            while !Task.isCancelled {
                await reload()
                if agent.status != .running { break }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func reload() async {
        let dir = self.dir
        let a = agent
        let prevStamp = lastFileStamp
        let result: (detail: AgentDetail?, stamp: String?) = await Task.detached(priority: .userInitiated) {
            var aid = a.agentID
            if aid == nil {
                // Foreground agents don't report their id until they finish; find it via the meta file.
                let fm = FileManager.default
                for m in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                where m.lastPathComponent.hasSuffix(".meta.json") {
                    if let data = try? Data(contentsOf: m), let o = try? JSONSerialization.jsonObject(with: data) as? JSON,
                       o["toolUseId"] as? String == a.toolUseID {
                        aid = m.lastPathComponent.replacingOccurrences(of: ".meta.json", with: "").replacingOccurrences(of: "agent-", with: "")
                    }
                }
            }
            guard let aid else { return (AgentDetail(), nil) }
            let url = dir.appendingPathComponent("agent-\(aid).jsonl")
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let stamp = "\(vals?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0):\(vals?.fileSize ?? 0)"
            if stamp == prevStamp { return (nil, stamp) }
            return (AgentFiles.loadDetail(url: url), stamp)
        }.value
        if let d = result.detail { detail = d }
        if let s = result.stamp { lastFileStamp = s }
    }

    private func section<C: View>(_ title: String, open: Binding<Bool>, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.wrappedValue.toggle() } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
                    Text(title).font(Theme.bold(Theme.baseSize - 3))
                }
                .foregroundStyle(Theme.dim).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open.wrappedValue { content() }
        }
    }
}
