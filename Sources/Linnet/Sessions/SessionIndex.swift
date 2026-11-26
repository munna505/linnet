import Foundation
import AppKit
import Observation

struct SessionMeta: Identifiable, Hashable {
    let id: String
    let url: URL
    var cwd: String
    var title: String
    var modified: Date
    /// Named by the user (`/rename`); never replaced by a generated title.
    var hasCustomTitle = false
    var projectName: String { (cwd as NSString).lastPathComponent }
}

/// Scans ~/.claude/projects for session files. Reads only the head (cwd) and tail (titles).
@Observable
final class SessionIndex {
    var sessions: [SessionMeta] = []
    /// Lowercased chat text (user + assistant prose) per session id, for full-text sidebar search.
    var searchText: [String: [UInt8]] = [:]
    var searchReady = false
    @ObservationIgnored private var cache: [URL: (Date, SessionMeta)] = [:]
    @ObservationIgnored private var textCache: [URL: Date] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scanning = false

    static let root = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        let cache = self.cache
        DispatchQueue.global(qos: .utility).async {
            var newCache: [URL: (Date, SessionMeta)] = [:]
            let fm = FileManager.default
            let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
            for dir in dirs {
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
                for f in files where f.pathExtension == "jsonl" {
                    let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                    guard let mod = vals?.contentModificationDate, (vals?.fileSize ?? 0) > 0 else { continue }
                    if let c = cache[f], c.0 == mod { newCache[f] = c; continue }
                    if let meta = Self.readMeta(url: f, modified: mod) { newCache[f] = (mod, meta) }
                }
            }
            let list = newCache.values.map(\.1).sorted { $0.modified > $1.modified }
            DispatchQueue.main.async {
                self.cache = newCache
                if list != self.sessions { self.sessions = list }
            }
            // Second pass: full-text index for changed files only (published after the list so the sidebar isn't delayed).
            let textCache = DispatchQueue.main.sync { self.textCache }
            var newTextCache: [URL: Date] = [:]
            var updates: [String: [UInt8]] = [:]
            for (url, (mod, meta)) in newCache {
                newTextCache[url] = mod
                if textCache[url] != mod { updates[meta.id] = Self.readSearchText(url: url) }
            }
            let liveIDs = Set(newCache.values.map(\.1.id))
            DispatchQueue.main.async {
                self.textCache = newTextCache
                if !updates.isEmpty || self.searchText.keys.contains(where: { !liveIDs.contains($0) }) {
                    var t = self.searchText.filter { liveIDs.contains($0.key) }
                    t.merge(updates) { $1 }
                    self.searchText = t
                }
                if !self.searchReady { self.searchReady = true }
                self.scanning = false
            }
        }
    }

    /// Main-thread check: every whitespace-separated word must appear in the title, folder, or chat text.
    func matches(_ s: SessionMeta, words: [String]) -> Bool {
        let title = s.title.lowercased(), cwd = s.cwd.lowercased()
        return words.allSatisfy { w in
            if title.contains(w) || cwd.contains(w) { return true }
            guard let text = searchText[s.id], !text.isEmpty else { return false }
            // Raw byte search: both sides are lowercased UTF-8, so a byte match is a text match.
            return text.withUnsafeBytes { t in
                Array(w.utf8).withUnsafeBytes { n in memmem(t.baseAddress, t.count, n.baseAddress, n.count) != nil }
            }
        }
    }

    /// Extracts only conversational prose: user-typed text and assistant text blocks. Skips tool I/O, thinking, images.
    static func readSearchText(url: URL) -> [UInt8] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
        var parts: [String] = []
        let userTag = Data("\"type\":\"user\"".utf8), asstTag = Data("\"type\":\"assistant\"".utf8)
        for line in data.split(separator: 0x0A) {
            // Cheap pre-filter before JSON parsing.
            guard line.range(of: userTag) != nil || line.range(of: asstTag) != nil,
                  let o = try? JSONSerialization.jsonObject(with: line) as? JSON,
                  o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
                  let msg = o["message"] as? JSON else { continue }
            switch o["type"] as? String {
            case "user":
                if TranscriptLoader.injectedKind(o, msg["content"]) != nil { continue }
                if let s = msg["content"] as? String {
                    if let c = TranscriptLoader.cleanUserText(s) { parts.append(c) }
                } else if let blocks = msg["content"] as? [JSON] {
                    for b in blocks where b["type"] as? String == "text" {
                        if let t = b["text"] as? String, let c = TranscriptLoader.cleanUserText(t) { parts.append(c) }
                    }
                }
            case "assistant":
                for b in (msg["content"] as? [JSON]) ?? [] where b["type"] as? String == "text" {
                    if let t = b["text"] as? String { parts.append(t) }
                }
            default: break
            }
        }
        return Array(parts.joined(separator: "\n").lowercased().utf8)
    }

    private static func readMeta(url: URL, modified: Date) -> SessionMeta? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: 0)
        let head = h.readData(ofLength: 65536)
        var cwd: String?
        var firstPrompt: String?
        var hasConversation = false
        for line in head.split(separator: 0x0A) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
            if o["type"] as? String == "user", o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true {
                hasConversation = true
                if firstPrompt == nil, let m = o["message"] as? JSON, let t = m["content"] as? String, !t.hasPrefix("<") {
                    firstPrompt = t
                }
            }
            if cwd != nil && firstPrompt != nil { break }
        }
        var title: String?
        var custom = false
        var lastPrompt: String?
        let tailLen: UInt64 = 262144
        try? h.seek(toOffset: size > tailLen ? size - tailLen : 0)
        let tail = h.readData(ofLength: Int(min(size, tailLen)))
        for line in tail.split(separator: 0x0A) {
            guard line.count < 20000,
                  let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            switch o["type"] as? String {
            case "ai-title": if !custom { title = o["aiTitle"] as? String ?? title }
            case "custom-title":
                if let c = o["customTitle"] as? String { title = c; custom = true }
            case "last-prompt": lastPrompt = o["lastPrompt"] as? String ?? lastPrompt
            case "user", "assistant": hasConversation = true
            default: break
            }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
        }
        guard hasConversation, let cwd else { return nil }
        // First prompt before last: it says what the chat is about and doesn't change every message.
        let t = (title ?? firstPrompt ?? lastPrompt ?? "Untitled")
            .replacingOccurrences(of: "\n", with: " ")
        return SessionMeta(id: url.deletingPathExtension().lastPathComponent, url: url, cwd: cwd,
                           title: String(t.prefix(90)), modified: modified, hasCustomTitle: custom)
    }
}

/// Turns a session JSONL file into chat items.
enum TranscriptLoader {
    struct Loaded { var items: [ChatItem]; var model: String?; var lastAPICall: Date? = nil; var cacheTTL: TimeInterval = 3600 }

    static func load(url: URL) -> Loaded {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return Loaded(items: [], model: nil) }
        var items: [ChatItem] = []
        var tools: [String: ToolCall] = [:]
        var model: String?
        var lastAPICall: Date?
        var ttl: TimeInterval = 3600
        for line in data.split(separator: 0x0A) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant",
                  o["isSidechain"] as? Bool != true,
                  let msg = o["message"] as? JSON else { continue }
            let uid = o["uuid"] as? String ?? UUID().uuidString
            if type == "assistant" {
                if let m = msg["model"] as? String, m.hasPrefix("claude") { model = m }
                if let ts = o["timestamp"] as? String, let t = AgentFiles.iso.date(from: ts) { lastAPICall = t }
                if let cc = (msg["usage"] as? JSON)?["cache_creation"] as? JSON {
                    if (cc["ephemeral_1h_input_tokens"] as? Int ?? 0) > 0 { ttl = 3600 }
                    else if (cc["ephemeral_5m_input_tokens"] as? Int ?? 0) > 0 { ttl = 300 }
                }
                for (i, b) in ((msg["content"] as? [JSON]) ?? []).enumerated() {
                    let bid = "\(uid)-\(i)"
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, !t.isEmpty { items.append(ChatItem(id: bid, kind: .text(t))) }
                    case "thinking":
                        if let t = b["thinking"] as? String, !t.isEmpty { items.append(ChatItem(id: bid, kind: .thinking(t))) }
                    case "tool_use":
                        let tid = b["id"] as? String ?? bid
                        let t = ToolCall(id: tid, name: b["name"] as? String ?? "tool", input: b["input"] as? JSON ?? [:], parentID: nil)
                        tools[tid] = t
                        items.append(ChatItem(id: tid, kind: .tool(t)))
                    default: break
                    }
                }
            } else {
                if o["isMeta"] as? Bool == true { continue }
                if let kind = injectedKind(o, msg["content"]) {
                    if let n = injectedNotice(kind: kind, content: msg["content"]) {
                        items.append(ChatItem(id: uid, kind: .notice(n, isError: false)))
                    }
                    continue
                }
                if let s = msg["content"] as? String {
                    if let clean = cleanUserText(s) { items.append(ChatItem(id: uid, kind: .user(text: clean, images: []))) }
                } else if let blocks = msg["content"] as? [JSON] {
                    var text = ""
                    var images: [NSImage] = []
                    for b in blocks {
                        switch b["type"] as? String {
                        case "tool_result":
                            if let tid = b["tool_use_id"] as? String, let t = tools[tid] {
                                t.result = resultText(b["content"])
                                t.isError = b["is_error"] as? Bool ?? false
                            }
                        case "text":
                            if let t = b["text"] as? String, let c = cleanUserText(t) { text += (text.isEmpty ? "" : "\n") + c }
                        case "image":
                            if let src = b["source"] as? JSON, let d = src["data"] as? String,
                               let data = Data(base64Encoded: d), let img = NSImage(data: data) { images.append(img) }
                        default: break
                        }
                    }
                    if !text.isEmpty || !images.isEmpty {
                        items.append(ChatItem(id: uid, kind: .user(text: text, images: images)))
                    }
                }
            }
        }
        return Loaded(items: items, model: model, lastAPICall: lastAPICall, cacheTTL: ttl)
    }

    /// Hides harness wrappers; shows slash commands as "/name args".
    static func cleanUserText(_ s: String) -> String? {
        if s.contains("<command-name>") {
            let name = between(s, "<command-name>", "</command-name>") ?? ""
            let args = between(s, "<command-args>", "</command-args>") ?? ""
            return (name + " " + args).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("<local-command") || s.hasPrefix("<system-reminder>") || s.hasPrefix("<browser_instruction>")
            || s.hasPrefix("<task-notification>") || s.hasPrefix("[Request interrupted") { return nil }
        if s.hasPrefix("Caveat:") { return nil }
        return s
    }

    /// Non-nil when a "user" line was injected by the CLI (agent finished, peer message…) rather than typed.
    /// Uses `origin.kind` when present; falls back to the content tag for older CLI versions.
    static func injectedKind(_ o: JSON, _ content: Any?) -> String? {
        if let k = (o["origin"] as? JSON)?["kind"] as? String { return k == "human" ? nil : k }
        if let s = content as? String {
            if s.hasPrefix("<task-notification>") { return "task-notification" }
            if s.hasPrefix("Another Claude session sent a message:") { return "peer" }
        }
        return nil
    }

    static func injectedNotice(kind: String, content: Any?) -> String? {
        let s = content as? String ?? ""
        switch kind {
        case "task-notification":
            let summary = between(s, "<summary>", "</summary>") ?? "Background task finished"
            let status = between(s, "<status>", "</status>")
            return summary + (status != nil && status != "completed" ? " (\(status!))" : "")
        case "peer":
            return "Background agent sent its report"
        default:
            return nil
        }
    }

    private static func between(_ s: String, _ a: String, _ b: String) -> String? {
        guard let r1 = s.range(of: a), let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { return nil }
        return String(s[r1.upperBound..<r2.lowerBound])
    }

    static func resultText(_ c: Any?) -> String {
        if let s = c as? String { return s }
        if let arr = c as? [JSON] {
            return arr.compactMap { b -> String? in
                if b["type"] as? String == "text" { return b["text"] as? String }
                if b["type"] as? String == "image" { return "[image]" }
                return nil
            }.joined(separator: "\n")
        }
        return ""
    }
}
