import Foundation
import Observation

/// One subagent spawned by the main thread (Agent/Task tool), foreground or background.
@Observable
final class AgentTask: Identifiable {
    enum Status { case running, completed, failed, stopped
        var label: String {
            switch self { case .running: "Running"; case .completed: "Finished"; case .failed: "Failed"; case .stopped: "Stopped" }
        }
        init(cli s: String) {
            switch s {
            case "running", "pending", "async_launched": self = .running
            case "completed", "finished": self = .completed
            case "failed", "error": self = .failed
            default: self = .stopped
            }
        }
    }

    let toolUseID: String
    var id: String { toolUseID }
    var agentID: String?
    var description: String
    var agentType: String
    var model: String?
    var prompt: String
    var isBackground = false
    var status: Status = .running
    var started: Date
    var ended: Date?
    var tokens: Int = 0
    var toolUses: Int = 0
    var lastTool: String?
    var summary: String?

    init(toolUseID: String, description: String, agentType: String, model: String?, prompt: String, started: Date = Date()) {
        self.toolUseID = toolUseID; self.description = description; self.agentType = agentType
        self.model = model; self.prompt = prompt; self.started = started
    }

    convenience init(toolUseID: String, input: JSON) {
        self.init(toolUseID: toolUseID,
                  description: input["description"] as? String ?? "Agent",
                  agentType: input["subagent_type"] as? String ?? "general-purpose",
                  model: input["model"] as? String,
                  prompt: input["prompt"] as? String ?? "")
        isBackground = input["run_in_background"] as? Bool ?? false
    }

    var duration: TimeInterval { (ended ?? Date()).timeIntervalSince(started) }

    func finish(_ s: Status, at date: Date = Date()) {
        status = s
        if ended == nil { ended = date }
    }
}

/// What the agent did, read from its own transcript (`<session>/subagents/agent-<id>.jsonl`).
struct AgentDetail {
    var tools: [ToolCall] = []
    var report: String?
    var prompt: String?
    var tokens = 0
    var first: Date?
    var last: Date?
}

enum AgentFiles {
    private static let isoWithFrac = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoPlain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Thread-safe ISO-8601 timestamp parser (safe for concurrent background use).
    static func parseISO(_ s: String) -> Date? {
        (try? isoWithFrac.parse(s)) ?? (try? isoPlain.parse(s))
    }

    /// ~/.claude/projects/<cwd with non-alphanumerics → "-">/<session>/subagents
    static func dir(cwd: String, sessionID: String) -> URL {
        let enc = String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        return SessionIndex.root.appendingPathComponent(enc).appendingPathComponent(sessionID).appendingPathComponent("subagents")
    }

    /// Agents recorded for a session on disk (used when opening an old session).
    static func loadAll(dir: URL) -> [AgentTask] {
        let fm = FileManager.default
        let metas = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".meta.json") }
        var out: [AgentTask] = []
        for m in metas {
            guard let d = try? Data(contentsOf: m), let o = try? JSONSerialization.jsonObject(with: d) as? JSON,
                  let tid = o["toolUseId"] as? String else { continue }
            let aid = m.lastPathComponent.replacingOccurrences(of: ".meta.json", with: "").replacingOccurrences(of: "agent-", with: "")
            let detail = loadDetail(url: dir.appendingPathComponent("agent-\(aid).jsonl"))
            let a = AgentTask(toolUseID: tid,
                              description: o["description"] as? String ?? "Agent",
                              agentType: o["agentType"] as? String ?? "general-purpose",
                              model: (o["model"] ?? o["pickedEffortModel"]) as? String,
                              prompt: detail.prompt ?? "",
                              started: detail.first ?? Date.distantPast)
            a.agentID = aid
            a.isBackground = o["requestShape"] as? String == "background"
            a.tokens = detail.tokens
            a.toolUses = detail.tools.count
            a.summary = detail.report
            a.finish(o["finished"] as? Bool == true ? .completed : .stopped, at: detail.last ?? a.started)
            out.append(a)
        }
        return out.sorted { $0.started < $1.started }
    }

    static func loadDetail(url: URL) -> AgentDetail {
        var d = AgentDetail()
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return d }
        var index: [String: ToolCall] = [:]
        var lastText: String?
        data.forEachLine { line in
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { return }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant", let msg = o["message"] as? JSON else { return }
            if let ts = o["timestamp"] as? String, let t = parseISO(ts) {
                if d.first == nil { d.first = t }
                d.last = t
            }
            let blocks = msg["content"] as? [JSON] ?? []
            if type == "assistant" {
                if let u = msg["usage"] as? JSON {
                    let total = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                        .reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                    if total > 0 { d.tokens = total }
                }
                for b in blocks {
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lastText = t }
                    case "tool_use":
                        let tid = b["id"] as? String ?? UUID().uuidString
                        let input = b["input"] as? JSON ?? [:]
                        let t = ToolCall(id: tid, name: b["name"] as? String ?? "tool", input: input, parentID: nil)
                        if t.name == "SubagentHandback", let m = input["message"] as? String { d.report = m }
                        index[tid] = t
                        d.tools.append(t)
                    default: break
                    }
                }
            } else {
                if d.prompt == nil {
                    d.prompt = msg["content"] as? String
                        ?? blocks.first { $0["type"] as? String == "text" }?["text"] as? String
                }
                for b in blocks where b["type"] as? String == "tool_result" {
                    guard let tid = b["tool_use_id"] as? String, let t = index[tid] else { continue }
                    t.result = TranscriptLoader.resultText(b["content"])
                    t.isError = b["is_error"] as? Bool ?? false
                }
            }
        }
        if d.report == nil { d.report = lastText }
        return d
    }
}
