import Foundation
import AppKit
import Observation

/// Global usage limits, shared by all sessions. Persisted so the footer shows something at launch.
@Observable
final class UsageStore {
    static let shared = UsageStore()
    var fiveHour: RateWindow?
    var sevenDay: RateWindow?

    init() {
        let d = UserDefaults.standard
        if let a = d.data(forKey: "usage.5h") { fiveHour = try? JSONDecoder().decode(RateWindow.self, from: a) }
        if let b = d.data(forKey: "usage.7d") { sevenDay = try? JSONDecoder().decode(RateWindow.self, from: b) }
    }

    func update(_ info: JSON) {
        guard let w = info["unifiedWindows"] as? JSON else { return }
        func win(_ k: String) -> RateWindow? {
            guard let o = w[k] as? JSON, let u = o["utilization"] as? Double else { return nil }
            return RateWindow(utilization: u, resetsAt: o["resetsAt"] as? Double ?? 0)
        }
        if let f = win("five_hour") { fiveHour = f; UserDefaults.standard.set(try? JSONEncoder().encode(f), forKey: "usage.5h") }
        if let s = win("seven_day") { sevenDay = s; UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "usage.7d") }
    }
}

@Observable
final class LiveSession: Identifiable {
    let id: String
    var cwd: String
    var title: String
    var items: [ChatItem] = []
    var isRunning = false
    var turnStarted: Date?
    var liveText = ""
    var liveThinking = ""
    var liveToolName: String?
    var pendingPermission: PermissionRequest?
    var model: String?
    var effort: String? = UserDefaults.standard.string(forKey: "defaultEffort")
    var permissionMode: PermissionMode = PermissionMode(rawValue: UserDefaults.standard.string(forKey: "defaultPermissionMode") ?? "") ?? .manual
    var slashCommands: [String] = []
    var costUSD: Double = 0
    var contextTokens: Int = 0
    var outputTokensThisTurn = 0
    var queued: [String] = []
    var historyLoaded = false
    var onTurnFinished: ((LiveSession) -> Void)?

    @ObservationIgnored private var process: ClaudeProcess?
    @ObservationIgnored private var existsOnDisk: Bool
    @ObservationIgnored private var needsRestart = false
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingThinking = ""
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var toolIndex: [String: ToolCall] = [:]
    @ObservationIgnored private var liveBlockType: String?

    init(id: String, cwd: String, title: String, existsOnDisk: Bool) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.existsOnDisk = existsOnDisk
        self.model = UserDefaults.standard.string(forKey: "defaultModel")
    }

    // MARK: history

    func loadHistory(from url: URL) {
        guard !historyLoaded else { return }
        historyLoaded = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = TranscriptLoader.load(url: url)
            DispatchQueue.main.async {
                for case .tool(let t) in loaded.items.map(\.kind) { self.toolIndex[t.id] = t }
                self.items = loaded.items + self.items
                if self.model == nil { self.model = loaded.model }
            }
        }
    }

    // MARK: process

    private func ensureProcess() -> ClaudeProcess? {
        if let p = process, p.isRunning, !needsRestart || isRunning { return p }
        process?.terminate()
        needsRestart = false
        do {
            let p = try ClaudeProcess(options: .init(cwd: cwd, sessionID: id, resume: existsOnDisk,
                                                     model: model, effort: effort,
                                                     permissionMode: permissionMode.rawValue))
            p.onEvent = { [weak self] e in self?.handle(e) }
            p.onExit = { [weak self, weak p] code, err in
                guard let self, let p, self.process === p else { return }
                self.process = nil
                if self.isRunning {
                    self.isRunning = false
                    let msg = err.isEmpty ? "Claude exited (code \(code))." : err.trimmingCharacters(in: .whitespacesAndNewlines)
                    let hint = msg.lowercased().contains("login") || msg.lowercased().contains("auth")
                        ? "\n\nRun `claude` in a terminal once to log in." : ""
                    self.items.append(ChatItem(id: UUID().uuidString, kind: .notice(msg + hint, isError: true)))
                }
            }
            process = p
            existsOnDisk = true
            return p
        } catch {
            items.append(ChatItem(id: UUID().uuidString, kind: .notice(error.localizedDescription, isError: true)))
            return nil
        }
    }

    func send(text: String, attachments: [Attachment]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        guard let p = ensureProcess() else { return }
        items.append(ChatItem(id: UUID().uuidString, kind: .user(text: trimmed, images: attachments.map(\.thumbnail))))
        if title == "New session" { title = String(trimmed.prefix(60)) }
        var content: [JSON] = attachments.map {
            ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
        }
        if !trimmed.isEmpty { content.append(["type": "text", "text": trimmed]) }
        if !isRunning {
            isRunning = true
            turnStarted = Date()
            outputTokensThisTurn = 0
        }
        p.sendUser(content: content)
    }

    func interrupt() {
        guard isRunning, let p = process else { return }
        p.control(["subtype": "interrupt"])
        if let perm = pendingPermission {
            p.respond(requestID: perm.id, response: ["behavior": "deny", "message": "Interrupted by user"])
            pendingPermission = nil
        }
    }

    func setModel(_ m: String) {
        model = m
        UserDefaults.standard.set(m, forKey: "defaultModel")
        if let p = process, p.isRunning { p.control(["subtype": "set_model", "model": m]) }
    }

    func setEffort(_ e: String?) {
        effort = e
        UserDefaults.standard.set(e, forKey: "defaultEffort")
        if process != nil { needsRestart = true }
    }

    func setPermissionMode(_ m: PermissionMode) {
        permissionMode = m
        UserDefaults.standard.set(m.rawValue, forKey: "defaultPermissionMode")
        if let p = process, p.isRunning { p.control(["subtype": "set_permission_mode", "mode": m.rawValue]) }
    }

    func answerPermission(allow: Bool, always: Bool = false) {
        guard let perm = pendingPermission, let p = process else { return }
        if allow {
            var r: JSON = ["behavior": "allow", "updatedInput": perm.input]
            if always, !perm.suggestions.isEmpty { r["updatedPermissions"] = perm.suggestions }
            p.respond(requestID: perm.id, response: r)
        } else {
            p.respond(requestID: perm.id, response: ["behavior": "deny", "message": "The user denied this action."])
        }
        pendingPermission = nil
    }

    func shutdown() {
        process?.terminate()
        process = nil
        isRunning = false
    }

    // MARK: event reducer

    private func handle(_ e: JSON) {
        let type = e["type"] as? String ?? ""
        let parent = e["parent_tool_use_id"] as? String
        switch type {
        case "system":
            if e["subtype"] as? String == "init" {
                if let m = e["model"] as? String { model = m }
                slashCommands = (e["slash_commands"] as? [String]) ?? slashCommands
            }
        case "stream_event":
            guard parent == nil, let ev = e["event"] as? JSON else { return }
            handleStream(ev)
        case "assistant":
            flushLive()
            liveText = ""; liveThinking = ""; liveToolName = nil; liveBlockType = nil
            guard let msg = e["message"] as? JSON, let blocks = msg["content"] as? [JSON] else { return }
            if parent == nil, let usage = msg["usage"] as? JSON { updateContext(usage) }
            for b in blocks { appendBlock(b, parent: parent) }
        case "user":
            guard let msg = e["message"] as? JSON else { return }
            if parent == nil, let kind = TranscriptLoader.injectedKind(e, msg["content"]),
               let n = TranscriptLoader.injectedNotice(kind: kind, content: msg["content"]) {
                flushLive()
                items.append(ChatItem(id: e["uuid"] as? String ?? UUID().uuidString, kind: .notice(n, isError: false)))
                return
            }
            guard let blocks = msg["content"] as? [JSON] else { return }
            for b in blocks where b["type"] as? String == "tool_result" {
                guard let tid = b["tool_use_id"] as? String, let t = toolIndex[tid] else { continue }
                t.result = TranscriptLoader.resultText(b["content"])
                t.isError = b["is_error"] as? Bool ?? false
            }
        case "control_request":
            guard let req = e["request"] as? JSON, let rid = e["request_id"] as? String else { return }
            if req["subtype"] as? String == "can_use_tool" {
                pendingPermission = PermissionRequest(
                    id: rid,
                    toolName: req["tool_name"] as? String ?? "tool",
                    input: req["input"] as? JSON ?? [:],
                    description: req["description"] as? String ?? "",
                    suggestions: req["permission_suggestions"] as? [Any] ?? [])
            }
        case "rate_limit_event":
            if let info = e["rate_limit_info"] as? JSON { UsageStore.shared.update(info) }
        case "result":
            flushLive()
            liveText = ""; liveThinking = ""; liveToolName = nil
            isRunning = false
            turnStarted = nil
            pendingPermission = nil
            if let c = e["total_cost_usd"] as? Double { costUSD += c }
            if e["is_error"] as? Bool == true {
                let msg = (e["result"] as? String) ?? (e["errors"] as? [String])?.joined(separator: "\n") ?? "Error"
                items.append(ChatItem(id: UUID().uuidString, kind: .notice(msg, isError: true)))
            }
            onTurnFinished?(self)
        default:
            break
        }
    }

    private func updateContext(_ usage: JSON) {
        let i = usage["input_tokens"] as? Int ?? 0
        let c1 = usage["cache_creation_input_tokens"] as? Int ?? 0
        let c2 = usage["cache_read_input_tokens"] as? Int ?? 0
        let total = i + c1 + c2
        if total > 0 { contextTokens = total }
    }

    private func handleStream(_ ev: JSON) {
        switch ev["type"] as? String {
        case "content_block_start":
            flushLive()
            let block = ev["content_block"] as? JSON
            liveBlockType = block?["type"] as? String
            if liveBlockType == "tool_use" { liveToolName = block?["name"] as? String }
        case "content_block_delta":
            guard let d = ev["delta"] as? JSON else { return }
            switch d["type"] as? String {
            case "text_delta": pendingText += d["text"] as? String ?? ""
            case "thinking_delta": pendingThinking += d["thinking"] as? String ?? ""
            default: return
            }
            scheduleFlush()
        case "message_delta":
            if let u = (ev["usage"] as? JSON)?["output_tokens"] as? Int { outputTokensThisTurn += u }
        default: break
        }
    }

    /// Coalesce deltas to ~30 UI updates per second.
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self] in self?.flushLive() }
    }

    private func flushLive() {
        flushScheduled = false
        if !pendingText.isEmpty { liveText += pendingText; pendingText = "" }
        if !pendingThinking.isEmpty { liveThinking += pendingThinking; pendingThinking = "" }
    }

    private func appendBlock(_ b: JSON, parent: String?) {
        let uid = UUID().uuidString
        switch b["type"] as? String {
        case "text":
            let t = b["text"] as? String ?? ""
            if !t.isEmpty { items.append(ChatItem(id: uid, kind: .text(t), parentToolID: parent)) }
        case "thinking":
            let t = b["thinking"] as? String ?? ""
            if !t.isEmpty && parent == nil { items.append(ChatItem(id: uid, kind: .thinking(t))) }
        case "tool_use":
            let tid = b["id"] as? String ?? uid
            let t = ToolCall(id: tid, name: b["name"] as? String ?? "tool", input: b["input"] as? JSON ?? [:], parentID: parent)
            toolIndex[tid] = t
            items.append(ChatItem(id: tid, kind: .tool(t), parentToolID: parent))
        default: break
        }
    }
}
