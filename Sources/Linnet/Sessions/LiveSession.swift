import Foundation
import AppKit
import Observation

/// Global usage limits, shared by all sessions. Persisted so the footer shows something at launch.
@Observable
final class UsageStore {
    static let shared = UsageStore()
    var fiveHour: RateWindow?
    var sevenDay: RateWindow?
    var fable: NamedRateWindow?

    init() {
        let d = UserDefaults.standard
        if let a = d.data(forKey: "usage.5h") { fiveHour = try? JSONDecoder().decode(RateWindow.self, from: a) }
        if let b = d.data(forKey: "usage.7d") { sevenDay = try? JSONDecoder().decode(RateWindow.self, from: b) }
        if let c = d.data(forKey: "usage.fable") { fable = try? JSONDecoder().decode(NamedRateWindow.self, from: c) }
    }

    func update(_ info: JSON) {
        guard let w = info["unifiedWindows"] as? JSON else { return }
        func win(_ k: String) -> RateWindow? {
            guard let o = w[k] as? JSON, let u = o["utilization"] as? Double else { return nil }
            return RateWindow(utilization: u, resetsAt: o["resetsAt"] as? Double ?? 0)
        }
        if let f = win("five_hour") { fiveHour = f; UserDefaults.standard.set(try? JSONEncoder().encode(f), forKey: "usage.5h") }
        if let s = win("seven_day") { sevenDay = s; UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "usage.7d") }
        if let fb = win("seven_day_overage_included") {
            let named = NamedRateWindow(label: "Fable", utilization: fb.utilization, resetsAt: fb.resetsAt)
            fable = named
            UserDefaults.standard.set(try? JSONEncoder().encode(named), forKey: "usage.fable")
        }
    }

    func updateFromUsageResponse(_ resp: JSON) {
        guard let rl = resp["rate_limits"] as? JSON else { return }
        func parseISO(_ s: String?) -> Double {
            guard let s, let d = AgentFiles.parseISO(s) else { return 0 }
            return d.timeIntervalSince1970
        }
        func win(_ k: String) -> RateWindow? {
            guard let o = rl[k] as? JSON, let u = o["utilization"] as? Double else { return nil }
            return RateWindow(utilization: u / 100.0, resetsAt: parseISO(o["resets_at"] as? String))
        }
        if let f = win("five_hour") { fiveHour = f; UserDefaults.standard.set(try? JSONEncoder().encode(f), forKey: "usage.5h") }
        if let s = win("seven_day") { sevenDay = s; UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "usage.7d") }
        if let scoped = rl["model_scoped"] as? [JSON] {
            if let first = scoped.first, let u = first["utilization"] as? Double {
                let name = (first["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Fable"
                let named = NamedRateWindow(label: name, utilization: u / 100.0, resetsAt: parseISO(first["resets_at"] as? String))
                fable = named
                UserDefaults.standard.set(try? JSONEncoder().encode(named), forKey: "usage.fable")
            } else {
                // Endpoint explicitly returned [] -> user does not have Fable / per-model weekly access.
                fable = nil
                UserDefaults.standard.removeObject(forKey: "usage.fable")
            }
        }
    }

    func clear() {
        fiveHour = nil
        sevenDay = nil
        fable = nil
        UserDefaults.standard.removeObject(forKey: "usage.5h")
        UserDefaults.standard.removeObject(forKey: "usage.7d")
        UserDefaults.standard.removeObject(forKey: "usage.fable")
    }
}

@Observable
final class LiveSession: Identifiable {
    let id: String
    let createdAt = Date()
    var lastAccessed = Date()
    var cwd: String
    var title: String
    var items: [ChatItem] = []
    var liveAppendTick = 0
    var isRunning = false
    var turnStarted: Date?
    var liveText = ""
    var liveThinking = ""
    var liveToolName: String?
    /// Requests waiting for an answer, oldest first. Parallel subagents can ask at the same moment, and the
    /// CLI blocks each one until it is answered, so none may be dropped.
    private(set) var pendingPermissions: [PermissionRequest] = []
    /// The one shown in the transcript.
    var pendingPermission: PermissionRequest? { pendingPermissions.first }
    var model: String?
    var effort: String? = {
        let e = UserDefaults.standard.string(forKey: "defaultEffort")
        return (e?.isEmpty == false) ? e : nil
    }()
    var permissionMode: PermissionMode = PermissionMode(rawValue: UserDefaults.standard.string(forKey: "defaultPermissionMode") ?? "") ?? .manual
    var slashCommands: [String] = []
    /// The latest `/btw` side question; shown above the composer, never added to the transcript.
    var sideQuestion: SideQuestionState?
    var outputTokensThisTurn = 0
    var queued: [QueuedMessage] = []
    var historyLoaded = false
    /// True while the on-disk transcript is being read; the transcript stays hidden meanwhile.
    var loadingHistory = false
    /// Subagents spawned in this session, oldest first.
    var agents: [AgentTask] = []
    /// Last time the main thread hit the API (writes/refreshes the prompt cache), and that cache's TTL.
    var cacheTouch: Date?
    var cacheTTL: TimeInterval = 3600
    /// What the running CLI reports it is actually using (from get_settings).
    var appliedModel: String?
    var appliedEffort: String?
    var shownModel: String? { model ?? appliedModel ?? ResolvedSettings.shared.model }
    var shownEffort: String? { effort ?? appliedEffort ?? ResolvedSettings.shared.effort }
    var hasLiveProcess: Bool { process?.isRunning == true || isRunning || !queued.isEmpty || pendingPermission != nil }
    var onTurnFinished: ((LiveSession) -> Void)?

    @ObservationIgnored private var process: ClaudeProcess?
    /// Transcript row heights, kept here so reopening this session skips re-measuring.
    @ObservationIgnored let rowHeights = RowHeightCache()
    @ObservationIgnored private var existsOnDisk: Bool
    @ObservationIgnored private var needsRestart = false
    @ObservationIgnored private var startedWithoutModelOverride = false
    @ObservationIgnored private var wasInterrupted = false
    @ObservationIgnored private var pendingText = ""
    @ObservationIgnored private var pendingThinking = ""
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var toolIndex: [String: ToolCall] = [:]
    @ObservationIgnored private var seenItemIDs: Set<String> = []
    @ObservationIgnored private var liveBlockType: String?
    /// Disclosure state for transcript rows, kept off-view so recycled cells preserve open/expanded state.
    @ObservationIgnored var expandedItemIDs: Set<String> = []
    @ObservationIgnored var showAllResultIDs: Set<String> = []
    @ObservationIgnored var showAllDiffIDs: Set<String> = []

    init(id: String, cwd: String, title: String, existsOnDisk: Bool) {
        self.id = id
        self.cwd = cwd
        self.title = title
        self.existsOnDisk = existsOnDisk
        let m = UserDefaults.standard.string(forKey: "defaultModel")
        self.model = (m?.isEmpty == false) ? m : nil
    }

    // MARK: history

    func loadHistory(from url: URL) {
        guard !historyLoaded else { return }
        historyLoaded = true
        loadingHistory = true
        let agentDir = AgentFiles.dir(cwd: cwd, sessionID: id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tLoad = CFAbsoluteTimeGetCurrent()
            let loaded = TranscriptLoader.loadTail(url: url)
            OpenTiming.loadMs = Int((CFAbsoluteTimeGetCurrent() - tLoad) * 1000)
            DispatchQueue.main.async {
                guard let self else { return }
                let tailCount = loaded.items.count
                for it in loaded.items {
                    self.seenItemIDs.insert(it.id)
                    if case .tool(let t) = it.kind { self.toolIndex[t.id] = t }
                }
                self.items = loaded.items + self.items
                self.loadingHistory = false
                if self.model == nil && self.appliedModel == nil { self.appliedModel = loaded.model }
                if self.cacheTouch == nil, let t = loaded.lastAPICall {
                    self.cacheTouch = t
                    self.cacheTTL = loaded.cacheTTL
                }
                if loaded.isPartial {
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        // Stop where the tail load stopped: anything written since is already in `items` live.
                        let full = TranscriptLoader.load(url: url, upTo: loaded.fileSize)
                        DispatchQueue.main.async {
                            guard let self else { return }
                            let liveSuffix = Array(self.items.dropFirst(tailCount))
                            for it in full.items {
                                self.seenItemIDs.insert(it.id)
                                if case .tool(let t) = it.kind {
                                    // These rows replace the tail's, so results must land on the new objects.
                                    if t.result == nil, let old = self.toolIndex[t.id], old.result != nil {
                                        t.result = old.result
                                        t.isError = old.isError
                                    }
                                    self.toolIndex[t.id] = t
                                }
                            }
                            self.items = full.items + liveSuffix
                            if self.model == nil && self.appliedModel == nil { self.appliedModel = full.model }
                        }
                    }
                }
            }
            let old = AgentFiles.loadAll(dir: agentDir)
            DispatchQueue.main.async {
                guard let self else { return }
                let known = Set(self.agents.map(\.toolUseID))
                self.agents = old.filter { !known.contains($0.toolUseID) } + self.agents
            }
        }
    }

    // MARK: process

    private func ensureProcess() -> ClaudeProcess? {
        // Restarting (effort change) would kill background agents, so it waits until they're done.
        let busy = isRunning || agents.contains { $0.status == .running }
        if let p = process, p.isRunning, !needsRestart || busy { return p }
        process?.terminate()
        needsRestart = false
        guard FileManager.default.fileExists(atPath: cwd) else {
            appendItem(ChatItem(id: UUID().uuidString, kind: .notice("Folder does not exist: \(cwd)", isError: true)))
            return nil
        }
        startedWithoutModelOverride = (model == nil)
        do {
            let p = try ClaudeProcess(options: .init(cwd: cwd, sessionID: id, resume: existsOnDisk,
                                                     model: model, effort: effort,
                                                     permissionMode: permissionMode.rawValue))
            p.onEvent = { [weak self, weak p] e in
                guard let self, let p, self.process === p else { return }
                self.handle(e)
            }
            p.onExit = { [weak self, weak p] code, err in
                guard let self, let p, self.process === p else { return }
                self.process = nil
                self.pendingPermissions = []   // nobody is left to answer
                self.clearLive()
                for a in self.agents where a.status == .running { a.finish(.stopped) }
                if self.isRunning {
                    self.isRunning = false
                    self.turnStarted = nil
                    let msg = err.isEmpty ? "Claude exited (code \(code))." : err.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isAuthErr = Self.looksLikeAuthError(msg)
                    if isAuthErr { AuthManager.shared.check() }
                    let hint = isAuthErr ? "\n\nSign in to continue." : ""
                    self.appendItem(ChatItem(id: UUID().uuidString, kind: .notice(msg + hint, isError: true)))
                }
            }
            process = p
            existsOnDisk = true
            p.control(["subtype": "initialize"])
            p.control(["subtype": "get_settings"])
            p.control(["subtype": "get_usage", "skip_behaviors": true, "detached": true])
            return p
        } catch {
            appendItem(ChatItem(id: UUID().uuidString, kind: .notice(error.localizedDescription, isError: true)))
            return nil
        }
    }

    /// False when the message couldn't be handed to Claude (missing folder or CLI), so the caller can keep it.
    @discardableResult
    func send(text: String, attachments: [Attachment]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return false }
        lastAccessed = Date()
        if let q = Self.btwQuestion(trimmed) {
            askSideQuestion(q)
            return true
        }
        if isRunning {
            queued.append(QueuedMessage(text: trimmed, attachments: attachments))
            return true
        }
        return sendNow(text: trimmed, attachments: attachments)
    }

    /// Returns the question if `text` is a `/btw …` command.
    static func btwQuestion(_ text: String) -> String? {
        guard text.lowercased().hasPrefix("/btw") else { return nil }
        let rest = text.dropFirst(4)
        guard rest.isEmpty || rest.first!.isWhitespace else { return nil }
        return rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func askSideQuestion(_ q: String) {
        guard !q.isEmpty else {
            sideQuestion = SideQuestionState(question: "", answer: nil, error: "Usage: /btw <question>")
            return
        }
        let state = SideQuestionState(question: q)
        sideQuestion = state
        SideQuestion.ask(q, sessionID: existsOnDisk ? id : nil, cwd: cwd, model: shownModel) { [weak self] r in
            guard let self, self.sideQuestion?.id == state.id else { return }
            switch r {
            case .success(let a): self.sideQuestion?.answer = a
            case .failure(let e): self.sideQuestion?.error = e.localizedDescription
            }
        }
    }

    func removeQueued(id: UUID) {
        queued.removeAll { $0.id == id }
    }

    func sendQueuedNow(id: UUID) {
        guard !isRunning, let msg = queued.first(where: { $0.id == id }) else { return }
        if sendNow(text: msg.text, attachments: msg.attachments) { removeQueued(id: id) }
    }

    @discardableResult
    private func sendNow(text trimmed: String, attachments: [Attachment]) -> Bool {
        guard let p = ensureProcess() else { return false }
        appendItem(ChatItem(id: UUID().uuidString, kind: .user(text: trimmed, images: attachments.map(\.thumbnail))))
        if title == "New session", !trimmed.isEmpty { title = String(trimmed.prefix(60)) }
        isRunning = true
        turnStarted = Date()
        outputTokensThisTurn = 0
        wasInterrupted = false
        if attachments.isEmpty {
            let content: [JSON] = [["type": "text", "text": trimmed]]
            p.sendUser(content: content)
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                var content: [JSON] = attachments.map {
                    ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
                }
                if !trimmed.isEmpty { content.append(["type": "text", "text": trimmed]) }
                p.sendUser(content: content)
            }
        }
        return true
    }

    func interrupt() {
        guard isRunning, let p = process else { return }
        wasInterrupted = true
        p.control(["subtype": "interrupt"])
        // Background agents outlive the interrupted turn, so their requests stay up.
        for perm in pendingPermissions where !isFromBackgroundAgent(perm) {
            p.respond(requestID: perm.id, response: ["behavior": "deny", "message": "Interrupted by user"])
        }
        pendingPermissions.removeAll { !isFromBackgroundAgent($0) }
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
        pendingPermissions.removeAll { $0.id == perm.id }
    }

    /// Answers an AskUserQuestion request. The CLI reads the picks from `updatedInput.answers`,
    /// keyed by question text; a plain allow comes back to Claude as "no answer".
    func answerQuestions(_ answers: [String: String]) {
        guard let perm = pendingPermission, perm.isQuestion, let p = process else { return }
        var input = perm.input
        input["answers"] = answers
        p.respond(requestID: perm.id, response: ["behavior": "allow", "updatedInput": input])
        pendingPermissions.removeAll { $0.id == perm.id }
    }

    private func isFromBackgroundAgent(_ r: PermissionRequest) -> Bool {
        guard let id = r.agentID else { return false }
        return agents.last { $0.agentID == id }?.isBackground ?? false
    }

    /// Description of the subagent asking, for the permission card.
    func agentName(for r: PermissionRequest) -> String? {
        r.agentID.flatMap { id in agents.last { $0.agentID == id }?.description }
    }

    private func clearLive() {
        flushLive()
        liveText = ""; liveThinking = ""; liveToolName = nil; liveBlockType = nil
    }

    func shutdown() {
        process?.terminate()
        process = nil
        isRunning = false
        turnStarted = nil
        pendingPermissions = []
        clearLive()
    }

    // MARK: event reducer

    private static func looksLikeAuthError(_ msg: String) -> Bool {
        let lower = msg.lowercased()
        return lower.contains("/login") || lower.contains("not logged in")
            || lower.contains("invalid api key") || lower.contains("please run `claude`")
            || lower.contains("authentication") || lower.contains("unauthorized")
    }

    private func handle(_ e: JSON) {
        let type = e["type"] as? String ?? ""
        let parent = e["parent_tool_use_id"] as? String
        switch type {
        case "system":
            if e["subtype"] as? String == "init" {
                if let m = e["model"] as? String {
                    if model != nil { model = m } else { appliedModel = m }
                }
                slashCommands = (e["slash_commands"] as? [String]) ?? slashCommands
                if !slashCommands.contains("btw") { slashCommands.insert("btw", at: 0) }
                // `init` opens every turn, including ones the CLI starts itself when a background agent
                // reports back. Show those as running so follow-ups queue and Stop works.
                if !isRunning {
                    isRunning = true
                    turnStarted = Date()
                    outputTokensThisTurn = 0
                    wasInterrupted = false
                }
            } else if e["subtype"] as? String == "status" {
                // The CLI changes mode itself when a plan is approved or "Always allow" switches to accept-edits.
                if let raw = e["permissionMode"] as? String, let m = PermissionMode(cli: raw) { permissionMode = m }
            } else {
                handleTaskEvent(e)
            }
        case "stream_event":
            guard parent == nil, let ev = e["event"] as? JSON else { return }
            handleStream(ev)
        case "assistant":
            // A background agent's message must not wipe the reply the main thread is still streaming.
            if parent == nil { clearLive() }
            guard let msg = e["message"] as? JSON, let blocks = msg["content"] as? [JSON] else { return }
            if parent == nil, let usage = msg["usage"] as? JSON { touchCache(usage) }
            for b in blocks { appendBlock(b, parent: parent) }
        case "user":
            guard let msg = e["message"] as? JSON else { return }
            if parent == nil, let kind = TranscriptLoader.injectedKind(e, msg["content"]),
               let n = TranscriptLoader.injectedNotice(kind: kind, content: msg["content"]) {
                flushLive()
                appendItem(ChatItem(id: uniqueID(e["uuid"] as? String ?? UUID().uuidString), kind: .notice(n, isError: false)))
                return
            }
            guard let blocks = msg["content"] as? [JSON] else { return }
            for b in blocks where b["type"] as? String == "tool_result" {
                guard let tid = b["tool_use_id"] as? String, let t = toolIndex[tid] else { continue }
                t.result = TranscriptLoader.resultText(b["content"])
                t.isError = b["is_error"] as? Bool ?? false
                if parent == nil, let a = agent(tid) { agentResult(a, meta: e["tool_use_result"] as? JSON, isError: t.isError) }
            }
        case "control_request":
            guard let req = e["request"] as? JSON, let rid = e["request_id"] as? String else { return }
            if req["subtype"] as? String == "can_use_tool" {
                pendingPermissions.append(PermissionRequest(
                    id: rid,
                    toolName: req["tool_name"] as? String ?? "tool",
                    input: req["input"] as? JSON ?? [:],
                    description: req["description"] as? String ?? "",
                    suggestions: req["permission_suggestions"] as? [Any] ?? [],
                    agentID: req["agent_id"] as? String))
            }
        case "control_cancel_request":
            if let rid = e["request_id"] as? String { pendingPermissions.removeAll { $0.id == rid } }
        case "control_response":
            if let applied = ResolvedSettings.applied(from: e) {
                appliedModel = applied["model"] as? String
                appliedEffort = applied["effort"] as? String
                if startedWithoutModelOverride && effort == nil { ResolvedSettings.shared.apply(applied) }
            }
            if let models = ResolvedSettings.models(from: e) {
                ResolvedSettings.shared.applyModels(models)
            }
            if let inner = (e["response"] as? JSON)?["response"] as? JSON, inner["rate_limits"] != nil {
                UsageStore.shared.updateFromUsageResponse(inner)
            }
        case "rate_limit_event":
            if let info = e["rate_limit_info"] as? JSON { UsageStore.shared.update(info) }
        case "result":
            clearLive()
            isRunning = false
            turnStarted = nil
            pendingPermissions.removeAll { $0.agentID == nil }   // subagents may still be waiting
            if let u = e["usage"] as? JSON { touchCache(u) }
            let resultText = e["result"] as? String ?? ""
            if wasInterrupted || resultText.hasPrefix("[ede_diagnostic]") {
                // A user stop comes back as an error result carrying an internal diagnostic; show a quiet marker instead.
                appendItem(ChatItem(id: UUID().uuidString, kind: .notice("Interrupted", isError: false)))
            } else if e["is_error"] as? Bool == true {
                let msg = (e["result"] as? String) ?? (e["errors"] as? [String])?.joined(separator: "\n") ?? "Error"
                if Self.looksLikeAuthError(msg) { AuthManager.shared.check() }
                appendItem(ChatItem(id: UUID().uuidString, kind: .notice(msg, isError: true)))
            }
            onTurnFinished?(self)
            if !wasInterrupted, let next = queued.first {
                if sendNow(text: next.text, attachments: next.attachments) { removeQueued(id: next.id) }
            } else {
                wasInterrupted = false
            }
        default:
            break
        }
    }

    /// Reading or writing the cache resets its TTL. 1h vs 5m is visible in which bucket got written.
    private func touchCache(_ usage: JSON) {
        cacheTouch = Date()
        if let cc = usage["cache_creation"] as? JSON {
            if (cc["ephemeral_1h_input_tokens"] as? Int ?? 0) > 0 { cacheTTL = 3600 }
            else if (cc["ephemeral_5m_input_tokens"] as? Int ?? 0) > 0 { cacheTTL = 300 }
        }
    }

    // MARK: agents

    private func agent(_ toolUseID: String) -> AgentTask? { agents.last { $0.toolUseID == toolUseID } }

    private func handleTaskEvent(_ e: JSON) {
        guard let sub = e["subtype"] as? String, sub.hasPrefix("task_") else { return }
        let tid = e["tool_use_id"] as? String
        var a = tid.flatMap(agent)
        if a == nil, let taskID = e["task_id"] as? String { a = agents.last { $0.agentID == taskID } }
        switch sub {
        case "task_started":
            guard e["task_type"] as? String == "local_agent", let tid else { return }
            let t = a ?? {
                let n = AgentTask(toolUseID: tid, input: [:])
                agents.append(n); return n
            }()
            t.agentID = e["task_id"] as? String ?? t.agentID
            if let d = e["description"] as? String { t.description = d }
            if let s = e["subagent_type"] as? String { t.agentType = s }
            if let p = e["prompt"] as? String, !p.isEmpty { t.prompt = p }
            t.isBackground = e["is_backgrounded"] as? Bool ?? t.isBackground
        case "task_progress":
            guard let a else { return }
            applyUsage(a, e["usage"] as? JSON)
            if let l = e["last_tool_name"] as? String { a.lastTool = l }
        case "task_updated":
            guard let a, let s = (e["patch"] as? JSON)?["status"] as? String else { return }
            let st = AgentTask.Status(cli: s)
            if st != .running { a.finish(st) }
        case "task_notification":
            guard let a else { return }
            applyUsage(a, e["usage"] as? JSON)
            if let s = e["summary"] as? String, !s.isEmpty { a.summary = s }
            a.finish(AgentTask.Status(cli: e["status"] as? String ?? "completed"))
            a.lastTool = nil
        default: break
        }
    }

    private func applyUsage(_ a: AgentTask, _ u: JSON?) {
        guard let u else { return }
        if let t = u["total_tokens"] as? Int, t > 0 { a.tokens = t }
        if let n = u["tool_uses"] as? Int { a.toolUses = n }
    }

    private func agentResult(_ a: AgentTask, meta: JSON?, isError: Bool) {
        if let id = meta?["agentId"] as? String { a.agentID = id }
        if let m = meta?["resolvedModel"] as? String { a.model = m }
        if meta?["status"] as? String == "async_launched" { a.isBackground = true; return }
        if let t = meta?["totalTokens"] as? Int { a.tokens = t }
        if let n = meta?["totalToolUseCount"] as? Int { a.toolUses = n }
        if let r = (meta?["handbackReport"] as? JSON)?["message"] as? String { a.summary = r }
        a.lastTool = nil
        a.finish(isError ? .failed : AgentTask.Status(cli: meta?["status"] as? String ?? "completed"))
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

    private func uniqueID(_ raw: String) -> String {
        if seenItemIDs.insert(raw).inserted { return raw }
        let alt = "\(raw)-\(items.count)"
        seenItemIDs.insert(alt)
        return alt
    }

    private func appendItem(_ item: ChatItem) {
        seenItemIDs.insert(item.id)
        items.append(item)
        liveAppendTick += 1
    }

    private func appendBlock(_ b: JSON, parent: String?) {
        let uid = UUID().uuidString
        switch b["type"] as? String {
        case "text":
            let t = b["text"] as? String ?? ""
            if !t.isEmpty { appendItem(ChatItem(id: uniqueID(uid), kind: .text(t), parentToolID: parent)) }
        case "thinking":
            let t = b["thinking"] as? String ?? ""
            if !t.isEmpty && parent == nil { appendItem(ChatItem(id: uniqueID(uid), kind: .thinking(t))) }
        case "tool_use":
            let tid = b["id"] as? String ?? uid
            let t = ToolCall(id: tid, name: b["name"] as? String ?? "tool", input: b["input"] as? JSON ?? [:], parentID: parent)
            toolIndex[tid] = t
            appendItem(ChatItem(id: uniqueID(tid), kind: .tool(t), parentToolID: parent))
            if parent == nil, t.name == "Agent" || t.name == "Task", agent(tid) == nil {
                agents.append(AgentTask(toolUseID: tid, input: t.input))
            }
        default: break
        }
    }
}

struct SideQuestionState: Identifiable {
    let id = UUID()
    let question: String
    var answer: String?
    var error: String?
    var isLoading: Bool { answer == nil && error == nil }
}
