import Foundation
import AppKit
import Observation
import UniformTypeIdentifiers

struct Attachment: Identifiable, Hashable {
    let id = UUID()
    let data: Data          // PNG/JPEG bytes
    let mediaType: String
    let thumbnail: NSImage

    static func from(image: NSImage) -> Attachment? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        // Downscale huge images; the API resizes anyway and big base64 is slow.
        let maxSide: CGFloat = 2000
        var target = rep
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        if max(w, h) > maxSide {
            let s = maxSide / max(w, h)
            let nw = Int(w * s), nh = Int(h * s)
            if let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: nw, pixelsHigh: nh, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
                image.draw(in: NSRect(x: 0, y: 0, width: nw, height: nh))
                NSGraphicsContext.restoreGraphicsState()
                target = r
            }
        }
        guard let png = target.representation(using: .png, properties: [:]) else { return nil }
        var data = png, mediaType = "image/png"
        // The API rejects images over 5 MB of base64; photos blow past that as PNG.
        if png.count > 3_500_000, let jpeg = target.representation(using: .jpeg, properties: [.compressionFactor: 0.85]), jpeg.count < png.count {
            data = jpeg; mediaType = "image/jpeg"
        }
        let thumb: NSImage
        if target !== rep, let cg = target.cgImage {
            thumb = NSImage(cgImage: cg, size: NSSize(width: target.pixelsWide, height: target.pixelsHigh))
        } else {
            thumb = image
        }
        return Attachment(data: data, mediaType: mediaType, thumbnail: thumb)
    }

    static func from(fileURL url: URL) -> Attachment? {
        // NSImage also opens PDFs (first page only); those should go in as a path, not a picture.
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
              let img = NSImage(contentsOf: url) else { return nil }
        return from(image: img)
    }
}

struct QueuedMessage: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [Attachment]
}

@Observable
final class ToolCall: Identifiable {
    let id: String
    let name: String
    let input: JSON
    var result: String?
    var isError = false
    let parentID: String?
    let displayName: String
    let summary: String
    let icon: String
    let diffStat: String?

    init(id: String, name: String, input: JSON, parentID: String?) {
        self.id = id
        self.name = name
        self.input = input
        self.parentID = parentID
        self.displayName = Self.formatDisplayName(name)
        self.summary = Self.computeSummary(name: name, input: input)
        self.icon = Self.computeIcon(name: name)
        if name == "Edit", let o = input["old_string"] as? String, let n = input["new_string"] as? String {
            self.diffStat = "+\(Self.lineCount(n)) −\(Self.lineCount(o))"
        } else {
            self.diffStat = nil
        }
    }

    static func formatDisplayName(_ name: String) -> String {
        if name.hasPrefix("mcp__") {
            // mcp__<server>__<tool>; tool names contain single underscores (read_page).
            let parts = name.components(separatedBy: "__")
            if parts.count >= 3 { return parts[2...].joined(separator: "__") }
        }
        return name
    }

    private static func lineCount(_ s: String) -> Int {
        guard !s.isEmpty else { return 0 }
        var n = 1
        for u in s.utf8 where u == 0x0A { n += 1 }
        return n
    }

    private static func computeSummary(name: String, input: JSON) -> String {
        func s(_ k: String) -> String? { input[k] as? String }
        switch name {
        case "Bash": return s("description") ?? s("command") ?? ""
        case "Read", "Write", "Edit", "NotebookEdit":
            return (s("file_path") ?? s("notebook_path")).map { ($0 as NSString).lastPathComponent } ?? ""
        case "Grep", "Glob": return s("pattern") ?? ""
        case "Agent", "Task": return s("description") ?? ""
        case "WebFetch": return s("url") ?? ""
        case "WebSearch": return s("query") ?? ""
        case "Skill": return s("skill") ?? ""
        case "TodoWrite": return "update todos"
        default:
            if name.hasPrefix("mcp__") { return s("action") ?? s("url") ?? s("query") ?? "" }
            return input.keys.sorted().lazy.compactMap { input[$0] as? String }.first.map { String($0.prefix(80)) } ?? ""
        }
    }

    private static func computeIcon(name: String) -> String {
        switch name {
        case "Bash": return "terminal"
        case "Read": return "doc.text"
        case "Write": return "square.and.pencil"
        case "Edit", "NotebookEdit": return "pencil.line"
        case "Grep", "Glob": return "magnifyingglass"
        case "Agent", "Task": return "person.2"
        case "WebFetch", "WebSearch": return "globe"
        case "TodoWrite": return "checklist"
        case "Skill": return "sparkles"
        default: return name.contains("chrome") ? "safari" : "wrench.and.screwdriver"
        }
    }
}

enum ItemKind {
    case user(text: String, images: [NSImage])
    case text(String)
    case thinking(String)
    case tool(ToolCall)
    case notice(String, isError: Bool)
}

struct ChatItem: Identifiable {
    let id: String
    var kind: ItemKind
    var parentToolID: String? = nil
}

struct PermissionRequest: Identifiable {
    let id: String          // request_id
    let toolName: String
    let input: JSON
    let description: String
    let suggestions: [Any]
    /// The subagent asking, nil for the main thread.
    let agentID: String?
    /// Set when the tool is AskUserQuestion: the CLI waits for the picked answers, not a plain allow.
    let questions: [AskQuestion]
    let draft = QuestionDraft()

    init(id: String, toolName: String, input: JSON, description: String, suggestions: [Any], agentID: String? = nil) {
        self.id = id
        self.toolName = toolName
        self.input = input
        self.description = description
        self.suggestions = suggestions
        self.agentID = agentID
        self.questions = toolName == "AskUserQuestion" ? AskQuestion.parse(input) : []
    }

    var isQuestion: Bool { !questions.isEmpty }
}

struct AskQuestion: Identifiable {
    struct Option: Identifiable { let label: String; let description: String; var id: String { label } }
    let question: String
    let header: String
    let options: [Option]
    let multiSelect: Bool
    var id: String { question }

    static func parse(_ input: JSON) -> [AskQuestion] {
        (input["questions"] as? [JSON] ?? []).compactMap { q in
            guard let text = q["question"] as? String else { return nil }
            let opts = (q["options"] as? [JSON] ?? []).compactMap { o -> Option? in
                guard let l = o["label"] as? String else { return nil }
                return Option(label: l, description: o["description"] as? String ?? "")
            }
            return AskQuestion(question: text, header: q["header"] as? String ?? "",
                               options: opts, multiSelect: q["multiSelect"] as? Bool ?? false)
        }
    }
}

/// In-progress state of a permission/question card. Lives on the request, so it survives the
/// transcript re-rendering the card and the off-screen height measurement sees it too.
@Observable final class QuestionDraft {
    var picked: [String: [String]] = [:]   // question -> labels, in pick order
    var other: [String: String] = [:]      // question -> free text
    var showFullDiff = false

    func toggle(_ label: String, in q: AskQuestion) {
        var cur = picked[q.question] ?? []
        if let i = cur.firstIndex(of: label) { cur.remove(at: i) }
        else if q.multiSelect { cur.append(label) }
        else { cur = [label]; other[q.question] = "" }
        picked[q.question] = cur
    }

    func answer(for q: AskQuestion) -> String? {
        let typed = (other[q.question] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = picked[q.question] ?? []
        if !typed.isEmpty { parts = q.multiSelect ? parts + [typed] : [typed] }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    func answers(for qs: [AskQuestion]) -> [String: String]? {
        var out: [String: String] = [:]
        for q in qs { guard let a = answer(for: q) else { return nil }; out[q.question] = a }
        return out
    }
}

struct RateWindow: Codable, Equatable {
    var utilization: Double
    var resetsAt: Double
}

struct NamedRateWindow: Codable, Equatable {
    var label: String
    var utilization: Double
    var resetsAt: Double
}

struct ModelOption: Identifiable, Hashable, Codable {
    let id: String              // CLI value passed to --model / set_model (e.g. "opus", "claude-fable-5-1", "opusplan")
    let resolvedModel: String   // e.g. "claude-opus-5-5"
    let label: String
    let description: String?
    let effortLevels: [String]?

    func matches(_ modelID: String?) -> Bool {
        guard let modelID, !modelID.isEmpty else { return false }
        if modelID == id { return true }
        // opusplan resolves to sonnet in-session; don't highlight opusplan when sonnet is active.
        if id == "opusplan" { return false }
        if modelID == resolvedModel || modelID.hasPrefix(resolvedModel + "-") { return true }
        return false
    }

    static var all: [ModelOption] { ResolvedSettings.shared.models }

    static let fallback: [ModelOption] = [
        .init(id: "opus", resolvedModel: "claude-opus-5-5", label: "Opus 5.5", description: nil, effortLevels: nil),
        .init(id: "sonnet", resolvedModel: "claude-sonnet-5-5", label: "Sonnet 5.5", description: nil, effortLevels: nil),
        .init(id: "haiku", resolvedModel: "claude-haiku-5-5", label: "Haiku 5.5", description: nil, effortLevels: nil),
        .init(id: "fable", resolvedModel: "claude-fable-5-2", label: "Fable 5.2", description: nil, effortLevels: nil),
    ]

    static func label(for id: String?) -> String {
        guard let id, !id.isEmpty else { return "Default" }
        if let found = all.first(where: { $0.matches(id) }) { return found.label }
        return id.replacingOccurrences(of: "claude-", with: "")
    }

    static func effortLevels(for id: String?) -> [String] {
        if let id, let found = all.first(where: { $0.matches(id) }),
           let levels = found.effortLevels, !levels.isEmpty {
            return levels
        }
        return ["low", "medium", "high", "xhigh", "max"]
    }
}

enum PermissionMode: String, CaseIterable, Identifiable {
    case manual, acceptEdits, auto, plan, bypassPermissions
    var id: String { rawValue }
    /// The CLI reports `manual` as "default".
    init?(cli s: String) { self.init(rawValue: s == "default" ? "manual" : s) }
    var label: String {
        switch self {
        case .manual: return "Ask first"
        case .acceptEdits: return "Accept edits"
        case .auto: return "Auto"
        case .plan: return "Plan"
        case .bypassPermissions: return "Bypass"
        }
    }
    var icon: String {
        switch self {
        case .manual: return "hand.raised"
        case .acceptEdits: return "pencil.and.outline"
        case .auto: return "bolt"
        case .plan: return "list.bullet.clipboard"
        case .bypassPermissions: return "exclamationmark.shield"
        }
    }
}
