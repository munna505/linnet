import Foundation
import AppKit
import Observation

struct SessionMeta: Identifiable, Hashable {
    let id: String
    let url: URL
    var cwd: String
    var title: String
    var modified: Date
    var projectName: String { (cwd as NSString).lastPathComponent }
}

/// Scans ~/.claude/projects for session files. Reads only the head (cwd) and tail (titles).
@Observable
final class SessionIndex {
    var sessions: [SessionMeta] = []
    @ObservationIgnored private var cache: [URL: (Date, SessionMeta)] = [:]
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
                self.scanning = false
            }
        }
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
        var lastPrompt: String?
        let tailLen: UInt64 = 262144
        try? h.seek(toOffset: size > tailLen ? size - tailLen : 0)
        let tail = h.readData(ofLength: Int(min(size, tailLen)))
        for line in tail.split(separator: 0x0A) {
            guard line.count < 20000,
                  let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            switch o["type"] as? String {
            case "ai-title": title = o["aiTitle"] as? String ?? title
            case "custom-title": title = o["customTitle"] as? String ?? title
            case "last-prompt": lastPrompt = o["lastPrompt"] as? String ?? lastPrompt
            case "user", "assistant": hasConversation = true
            default: break
            }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
        }
        guard hasConversation, let cwd else { return nil }
        let t = (title ?? lastPrompt ?? firstPrompt ?? "Untitled")
            .replacingOccurrences(of: "\n", with: " ")
        return SessionMeta(id: url.deletingPathExtension().lastPathComponent, url: url, cwd: cwd,
                           title: String(t.prefix(90)), modified: modified)
    }
}

/// Turns a session JSONL file into chat items.
enum TranscriptLoader {
    struct Loaded { var items: [ChatItem]; var model: String? }

    static func load(url: URL) -> Loaded {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return Loaded(items: [], model: nil) }
        var items: [ChatItem] = []
        var tools: [String: ToolCall] = [:]
        var model: String?
        for line in data.split(separator: 0x0A) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant",
                  o["isSidechain"] as? Bool != true,
                  let msg = o["message"] as? JSON else { continue }
            let uid = o["uuid"] as? String ?? UUID().uuidString
            if type == "assistant" {
                if let m = msg["model"] as? String, m.hasPrefix("claude") { model = m }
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
        return Loaded(items: items, model: model)
    }

    /// Hides harness wrappers; shows slash commands as "/name args".
    static func cleanUserText(_ s: String) -> String? {
        if s.contains("<command-name>") {
            let name = between(s, "<command-name>", "</command-name>") ?? ""
            let args = between(s, "<command-args>", "</command-args>") ?? ""
            return (name + " " + args).trimmingCharacters(in: .whitespaces)
        }
        if s.hasPrefix("<local-command") || s.hasPrefix("<system-reminder>") || s.hasPrefix("[Request interrupted") { return nil }
        if s.hasPrefix("Caveat:") { return nil }
        return s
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
