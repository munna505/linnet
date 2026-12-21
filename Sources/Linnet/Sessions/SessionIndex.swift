import Foundation
import AppKit
import Observation

extension Data {
    /// Streams newline-delimited slices without allocating a `[Data]` array of all lines upfront.
    func forEachLine(_ body: (Data.SubSequence) -> Void) {
        var start = startIndex
        while start < endIndex {
            let end = self[start...].firstIndex(of: 0x0A) ?? endIndex
            if end > start { body(self[start..<end]) }
            if end == endIndex { break }
            start = index(after: end)
        }
    }

    /// Streams newline-delimited slices until `body` returns `false`.
    func forEachLineWhile(_ body: (Data.SubSequence) -> Bool) {
        var start = startIndex
        while start < endIndex {
            let end = self[start...].firstIndex(of: 0x0A) ?? endIndex
            if end > start, !body(self[start..<end]) { return }
            if end == endIndex { break }
            start = index(after: end)
        }
    }
}

struct SessionMeta: Identifiable, Hashable, Codable {
    let id: String
    let url: URL
    var cwd: String
    var title: String
    var modified: Date
    /// Named by the user (`/rename`); never replaced by a generated title.
    var hasCustomTitle = false
    var projectName: String { (cwd as NSString).lastPathComponent }
}

/// Persisted search + metadata index keyed by file path, mtime, and byte offset.
private struct DiskIndexCache: Codable {
    struct Entry: Codable {
        var meta: SessionMeta
        /// File mtime, for change detection only. `meta.modified` is the last message time.
        var fileModified: Date
        var fileSize: UInt64
        var indexedOffset: UInt64
        var searchBytes: Data
    }
    var version: Int = 3
    var entries: [String: Entry] = [:]
}

/// Scans the CLI's projects folder (~/.claude/projects) for session files. Reads only the head (cwd) and tail (titles),
/// and persists the full-text index to Caches so restarts and 4s polls stay fast.
@Observable
final class SessionIndex {
    var sessions: [SessionMeta] = []
    /// Lowercased chat text (user + assistant prose) per session id, for full-text sidebar search.
    var searchText: [String: [UInt8]] = [:]
    var searchReady = false
    @ObservationIgnored private var cache: [URL: (Date, UInt64, SessionMeta)] = [:]
    @ObservationIgnored private var diskEntries: [String: DiskIndexCache.Entry] = [:]
    @ObservationIgnored private var loadedDiskCache = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var cacheDirty = false
    @ObservationIgnored private var lastCacheSave = Date.distantPast
    @ObservationIgnored private let scanQueue = DispatchQueue(label: "claude.session.index", qos: .utility)

    static var root: URL { Paths.projectsDir }
    private static let cacheURL: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        return base.appendingPathComponent(Paths.cacheFolderName, isDirectory: true).appendingPathComponent("search-index-v2.plist")
    }()

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        scanQueue.async { [weak self] in
            guard let self, !self.scanning else { return }
            self.scanning = true
            defer { self.scanning = false }

            if !self.loadedDiskCache {
                self.loadedDiskCache = true
                if let saved = Self.loadDiskCache() {
                    self.diskEntries = saved.entries
                    var initialCache: [URL: (Date, UInt64, SessionMeta)] = [:]
                    var initialText: [String: [UInt8]] = [:]
                    for (_, entry) in saved.entries {
                        let url = entry.meta.url
                        initialCache[url] = (entry.fileModified, entry.fileSize, entry.meta)
                        initialText[entry.meta.id] = Array(entry.searchBytes)
                    }
                    self.cache = initialCache
                    let initialList = initialCache.values.map(\.2).sorted { $0.modified > $1.modified }
                    DispatchQueue.main.async {
                        if self.sessions.isEmpty { self.sessions = initialList }
                        if self.searchText.isEmpty { self.searchText = initialText }
                        if !self.searchReady && !initialList.isEmpty { self.searchReady = true }
                    }
                }
            }

            let fm = FileManager.default
            let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
            var found: [(url: URL, mod: Date, size: UInt64)] = []
            for dir in dirs {
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
                for f in files where f.pathExtension == "jsonl" {
                    let vals = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                    guard let mod = vals?.contentModificationDate, let rawSize = vals?.fileSize, rawSize > 0 else { continue }
                    found.append((f, mod, UInt64(rawSize)))
                }
            }

            var newCache: [URL: (Date, UInt64, SessionMeta)] = [:]
            var metaChanged = false
            for item in found {
                if let c = self.cache[item.url], c.0 == item.mod, c.1 == item.size {
                    newCache[item.url] = c
                    continue
                }
                if let meta = Self.readMeta(url: item.url, modified: item.mod) {
                    newCache[item.url] = (item.mod, item.size, meta)
                    metaChanged = true
                }
            }
            if newCache.count != self.cache.count { metaChanged = true }
            self.cache = newCache

            let list = newCache.values.map(\.2).sorted { $0.modified > $1.modified }
            if metaChanged {
                DispatchQueue.main.async {
                    if list != self.sessions { self.sessions = list }
                }
            }

            // Second pass: incremental full-text indexing for new or grown files.
            var work: [(url: URL, mod: Date, size: UInt64, meta: SessionMeta, existing: DiskIndexCache.Entry?)] = []
            var livePaths = Set<String>()
            for (url, (mod, size, meta)) in newCache {
                let key = url.path
                livePaths.insert(key)
                let prev = self.diskEntries[key]
                if prev?.fileModified == mod && prev?.fileSize == size { continue }
                work.append((url, mod, size, meta, prev))
            }

            let removedPaths = self.diskEntries.keys.filter { !livePaths.contains($0) }
            for p in removedPaths { self.diskEntries.removeValue(forKey: p) }

            var updates: [String: [UInt8]] = [:]
            if !work.isEmpty {
                let resultsLock = NSLock()
                var updatedEntries: [(String, DiskIndexCache.Entry)] = []
                updatedEntries.reserveCapacity(work.count)

                let worker: (Int) -> Void = { idx in
                    let w = work[idx]
                    let startOffset: UInt64
                    var baseBytes: Data
                    if let prev = w.existing, w.size >= prev.indexedOffset, prev.indexedOffset > 0 {
                        startOffset = prev.indexedOffset
                        baseBytes = prev.searchBytes
                    } else {
                        startOffset = 0
                        baseBytes = Data()
                    }
                    let (delta, nextOffset) = Self.readSearchText(url: w.url, fromOffset: startOffset)
                    if !delta.isEmpty {
                        if !baseBytes.isEmpty { baseBytes.append(0x0A) }
                        baseBytes.append(contentsOf: delta)
                    }
                    let entry = DiskIndexCache.Entry(meta: w.meta, fileModified: w.mod, fileSize: w.size, indexedOffset: nextOffset, searchBytes: baseBytes)
                    resultsLock.lock()
                    updatedEntries.append((w.url.path, entry))
                    updates[w.meta.id] = Array(baseBytes)
                    resultsLock.unlock()
                }
                if work.count >= 4 {
                    DispatchQueue.concurrentPerform(iterations: work.count, execute: worker)
                } else {
                    for i in 0..<work.count { worker(i) }
                }
                for (path, entry) in updatedEntries {
                    self.diskEntries[path] = entry
                }
            }

            let liveIDs = Set(newCache.values.map(\.2.id))
            if !work.isEmpty || !removedPaths.isEmpty { self.cacheDirty = true }
            // The whole index (many MB) is rewritten each time, and an active chat changes it on every 4s
            // poll. Anything unsaved at quit is just re-indexed from its last offset.
            if self.cacheDirty, Date().timeIntervalSince(self.lastCacheSave) > 60 {
                self.cacheDirty = false
                self.lastCacheSave = Date()
                Self.saveDiskCache(DiskIndexCache(entries: self.diskEntries))
            }

            DispatchQueue.main.async {
                if !updates.isEmpty || !removedPaths.isEmpty {
                    var t = self.searchText.filter { liveIDs.contains($0.key) }
                    t.merge(updates) { $1 }
                    self.searchText = t
                }
                if !self.searchReady { self.searchReady = true }
            }
        }
    }

    private static func loadDiskCache() -> DiskIndexCache? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        guard let decoded = try? PropertyListDecoder().decode(DiskIndexCache.self, from: data),
              decoded.version == 3 else { return nil }
        return decoded
    }

    private static func saveDiskCache(_ cache: DiskIndexCache) {
        let dir = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        guard let data = try? enc.encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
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

    /// Extracts only conversational prose from `fromOffset` to EOF and returns the byte offset of the last complete newline.
    static func readSearchText(url: URL, fromOffset: UInt64 = 0) -> (bytes: [UInt8], nextOffset: UInt64) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return ([], fromOffset) }
        defer { try? h.close() }
        let fileSize = (try? h.seekToEnd()) ?? 0
        guard fileSize > fromOffset else { return ([], fromOffset) }
        try? h.seek(toOffset: fromOffset)
        let data = h.readDataToEndOfFile()
        guard !data.isEmpty else { return ([], fromOffset) }

        // Only consume up to the final newline so an in-progress write isn't partially skipped.
        let validEnd: Int
        if let lastNL = data.lastIndex(of: 0x0A) {
            validEnd = lastNL + 1
        } else {
            return ([], fromOffset)
        }
        let slice = data[data.startIndex..<data.index(data.startIndex, offsetBy: validEnd)]
        var parts: [String] = []
        let userTag = Data("\"type\":\"user\"".utf8), asstTag = Data("\"type\":\"assistant\"".utf8)
        slice.forEachLine { line in
            // Cheap pre-filter before JSON parsing.
            guard line.range(of: userTag) != nil || line.range(of: asstTag) != nil,
                  let o = try? JSONSerialization.jsonObject(with: line) as? JSON,
                  o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
                  let msg = o["message"] as? JSON else { return }
            switch o["type"] as? String {
            case "user":
                if TranscriptLoader.injectedKind(o, msg["content"]) != nil { return }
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
        let nextOffset = fromOffset + UInt64(validEnd)
        if parts.isEmpty { return ([], nextOffset) }
        return (Array(parts.joined(separator: "\n").lowercased().utf8), nextOffset)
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
        head.forEachLineWhile { line in
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { return true }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
            if o["type"] as? String == "user", o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true {
                hasConversation = true
                if firstPrompt == nil, let m = o["message"] as? JSON, let t = m["content"] as? String, !t.hasPrefix("<") {
                    firstPrompt = t
                }
            }
            return cwd == nil || firstPrompt == nil
        }
        var title: String?
        var custom = false
        var lastPrompt: String?
        // The CLI appends bookkeeping lines (session-owner, cost-state, mode...) on resume and exit,
        // which bumps the file's mtime without any new chat. Last active = last real message.
        var lastMessage: Date?
        let tailLen: UInt64 = 262144
        let tailStart = size > tailLen ? size - tailLen : 0
        try? h.seek(toOffset: tailStart)
        let rawTail = h.readData(ofLength: Int(min(size, tailLen)))
        let tail: Data.SubSequence
        if tailStart > 0, let nl = rawTail.firstIndex(of: 0x0A) {
            tail = rawTail[rawTail.index(after: nl)...]
        } else {
            tail = rawTail[...]
        }
        tail.forEachLine { line in
            guard line.count < 20000 || cwd == nil || !hasConversation,
                  let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { return }
            switch o["type"] as? String {
            case "ai-title": if !custom { title = o["aiTitle"] as? String ?? title }
            case "custom-title":
                if let c = o["customTitle"] as? String { title = c; custom = true }
            case "last-prompt": lastPrompt = o["lastPrompt"] as? String ?? lastPrompt
            case "user", "assistant":
                hasConversation = true
                if let ts = o["timestamp"] as? String, let d = AgentFiles.parseISO(ts),
                   d > (lastMessage ?? .distantPast) { lastMessage = d }
            default: break
            }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
        }
        // Fallback if head/tail didn't locate cwd or conversation (e.g., giant leading/trailing blocks).
        if cwd == nil || !hasConversation, let mapped = try? Data(contentsOf: url, options: .mappedIfSafe) {
            mapped.forEachLineWhile { line in
                guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { return true }
                if cwd == nil, let c = o["cwd"] as? String { cwd = c }
                let t = o["type"] as? String
                if t == "user" || t == "assistant" { hasConversation = true }
                return cwd == nil || !hasConversation
            }
        }
        guard hasConversation, let cwd else { return nil }
        // First prompt before last: it says what the chat is about and doesn't change every message.
        let t = (title ?? firstPrompt ?? lastPrompt ?? "Untitled")
            .replacingOccurrences(of: "\n", with: " ")
        return SessionMeta(id: url.deletingPathExtension().lastPathComponent, url: url, cwd: cwd,
                           title: String(t.prefix(90)), modified: lastMessage ?? modified, hasCustomTitle: custom)
    }
}

/// Turns a session JSONL file into chat items.
enum TranscriptLoader {
    struct Loaded {
        var items: [ChatItem]
        var model: String?
        var lastAPICall: Date? = nil
        var cacheTTL: TimeInterval = 3600
        var fileSize: UInt64 = 0
        var isPartial: Bool = false
    }

    /// `upTo` limits the read to the first that many bytes.
    static func load(url: URL, upTo: UInt64? = nil) -> Loaded {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return Loaded(items: [], model: nil) }
        return parse(slice: data.prefix(upTo.map { Int($0) } ?? data.count), fileSize: UInt64(data.count), isPartial: false)
    }

    /// Fast tail-only load for large transcripts (> `tailBytes`); returns `isPartial == true` when truncated.
    static func loadTail(url: URL, tailBytes: Int = 2_000_000) -> Loaded {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Loaded(items: [], model: nil) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size <= UInt64(tailBytes) {
            return load(url: url)
        }
        let start = size - UInt64(tailBytes)
        try? h.seek(toOffset: start)
        let raw = h.readDataToEndOfFile()
        let slice: Data.SubSequence
        if let nl = raw.firstIndex(of: 0x0A) {
            slice = raw[raw.index(after: nl)...]
        } else {
            slice = raw[...]
        }
        return parse(slice: slice, fileSize: size, isPartial: true)
    }

    private static func parse(slice: Data.SubSequence, fileSize: UInt64, isPartial: Bool) -> Loaded {
        var items: [ChatItem] = []
        var tools: [String: ToolCall] = [:]
        var seenItemIDs = Set<String>()
        var model: String?
        var lastAPICall: Date?
        var ttl: TimeInterval = 3600

        func uniqueID(_ raw: String) -> String {
            if seenItemIDs.insert(raw).inserted { return raw }
            let alt = "\(raw)-\(items.count)"
            seenItemIDs.insert(alt)
            return alt
        }

        slice.forEachLine { line in
            guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON else { return }
            let type = o["type"] as? String
            guard type == "user" || type == "assistant",
                  o["isSidechain"] as? Bool != true,
                  let msg = o["message"] as? JSON else { return }
            let uid = o["uuid"] as? String ?? UUID().uuidString
            if type == "assistant" {
                if let m = msg["model"] as? String, m.hasPrefix("claude") { model = m }
                if let ts = o["timestamp"] as? String, let t = AgentFiles.parseISO(ts) { lastAPICall = t }
                if let cc = (msg["usage"] as? JSON)?["cache_creation"] as? JSON {
                    if (cc["ephemeral_1h_input_tokens"] as? Int ?? 0) > 0 { ttl = 3600 }
                    else if (cc["ephemeral_5m_input_tokens"] as? Int ?? 0) > 0 { ttl = 300 }
                }
                for (i, b) in ((msg["content"] as? [JSON]) ?? []).enumerated() {
                    let bid = "\(uid)-\(i)"
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, !t.isEmpty { items.append(ChatItem(id: uniqueID(bid), kind: .text(t))) }
                    case "thinking":
                        if let t = b["thinking"] as? String, !t.isEmpty { items.append(ChatItem(id: uniqueID(bid), kind: .thinking(t))) }
                    case "tool_use":
                        let tid = b["id"] as? String ?? bid
                        let t = ToolCall(id: tid, name: b["name"] as? String ?? "tool", input: b["input"] as? JSON ?? [:], parentID: nil)
                        tools[tid] = t
                        items.append(ChatItem(id: uniqueID(tid), kind: .tool(t)))
                    default: break
                    }
                }
            } else {
                if o["isMeta"] as? Bool == true { return }
                if let kind = injectedKind(o, msg["content"]) {
                    if let n = injectedNotice(kind: kind, content: msg["content"]) {
                        items.append(ChatItem(id: uniqueID(uid), kind: .notice(n, isError: false)))
                    }
                    return
                }
                if let s = msg["content"] as? String {
                    if let clean = cleanUserText(s) { items.append(ChatItem(id: uniqueID(uid), kind: .user(text: clean, images: []))) }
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
                        items.append(ChatItem(id: uniqueID(uid), kind: .user(text: text, images: images)))
                    }
                }
            }
        }
        return Loaded(items: items, model: model, lastAPICall: lastAPICall, cacheTTL: ttl, fileSize: fileSize, isPartial: isPartial)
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
