import SwiftUI
import AppKit

enum MDBlock: Hashable {
    case heading(Int, String)
    case paragraph(String)
    case code(lang: String, body: String)
    case bullet([String], ordered: Bool)
    case quote(String)
    case table([[String]])
    case rule
}

final class MDCache {
    static let shared = MDCache()
    private let blocksCache = NSCache<NSString, Box<[MDBlock]>>()
    private let inlineCache = NSCache<NSString, Box<AttributedString>>()

    final class Box<T> { let v: T; init(_ v: T) { self.v = v } }

    init() {
        blocksCache.countLimit = 2000
        inlineCache.countLimit = 10000
    }

    func blocks(_ s: String) -> [MDBlock] {
        if let b = blocksCache.object(forKey: s as NSString) { return b.v }
        let v = MDParser.parse(s)
        blocksCache.setObject(Box(v), forKey: s as NSString)
        return v
    }

    func inline(_ s: String, size: CGFloat) -> AttributedString {
        let appearanceKey = ThemeSettings.shared.appearance.rawValue
        let key = "\(appearanceKey):\(Int((size * 2).rounded())):\(s)" as NSString
        if let b = inlineCache.object(forKey: key) { return b.v }
        let v = MDParser.buildInline(s, size: size)
        inlineCache.setObject(Box(v), forKey: key)
        return v
    }
}

enum MDParser {
    static func parse(_ src: String) -> [MDBlock] {
        var out: [MDBlock] = []
        let lines = src.components(separatedBy: "\n")
        var i = 0
        var para: [String] = []
        func flushPara() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if let fence = Fence(opening: t) {
                flushPara()
                let lang = String(t.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                // A fence inside a list item is indented; take the same indent off its body.
                let indent = line.prefix(while: { $0 == " " }).count
                var body: [String] = []
                i += 1
                while i < lines.count, !fence.isClosed(by: lines[i].trimmingCharacters(in: .whitespaces)) {
                    let pad = min(indent, lines[i].prefix(while: { $0 == " " }).count)
                    body.append(String(lines[i].dropFirst(pad))); i += 1
                }
                out.append(.code(lang: lang, body: body.joined(separator: "\n")))
                i += 1; continue
            }
            if t.isEmpty { flushPara(); i += 1; continue }
            if t.hasPrefix("#") {
                let level = t.prefix(while: { $0 == "#" }).count
                if level <= 6, t.dropFirst(level).first == " " {
                    flushPara()
                    out.append(.heading(level, String(t.dropFirst(level + 1))))
                    i += 1; continue
                }
            }
            if t == "---" || t == "***" || t == "___" { flushPara(); out.append(.rule); i += 1; continue }
            if t.hasPrefix("|") {
                flushPara()
                var rows: [[String]] = []
                let first = i
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let cells = tableCells(lines[i].trimmingCharacters(in: .whitespaces))
                    // Only the line under the header is a separator; later rows may hold just "-" or "--".
                    let separator = i - first <= 1 && cells.allSatisfy { $0.contains("-") && $0.allSatisfy { "-: ".contains($0) } }
                    if !separator, !cells.allSatisfy(\.isEmpty) { rows.append(cells) }
                    i += 1
                }
                out.append(.table(rows)); continue
            }
            if t.hasPrefix(">") {
                flushPara()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(q.joined(separator: "\n"))); continue
            }
            if let ordered = isBullet(t) {
                flushPara()
                var items: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    let lt = l.trimmingCharacters(in: .whitespaces)
                    if let itemOrdered = isBullet(lt), itemOrdered == ordered {
                        let indent = l.prefix(while: { $0 == " " }).count / 2
                        items.append(String(repeating: "  ", count: indent) + stripBullet(lt))
                    } else if !lt.isEmpty, l.hasPrefix("  "), !items.isEmpty, isBullet(lt) == nil, Fence(opening: lt) == nil {
                        items[items.count - 1] += " " + lt
                    } else { break }
                    i += 1
                }
                out.append(.bullet(items, ordered: ordered)); continue
            }
            para.append(line); i += 1
        }
        flushPara()
        return out
    }

    /// A ``` or ~~~ code fence. It closes only on a bare run of the same character at least as long, so a
    /// ```` block can show ``` lines.
    struct Fence {
        let char: Character
        let count: Int

        init?(opening t: some StringProtocol) {
            guard let c = t.first, c == "`" || c == "~" else { return nil }
            let n = t.prefix(while: { $0 == c }).count
            // ```code``` on one line is inline code, not a fence.
            guard n >= 3, c == "~" || !t.dropFirst(n).contains("`") else { return nil }
            char = c; count = n
        }

        func isClosed(by t: some StringProtocol) -> Bool {
            t.count >= count && t.allSatisfy { $0 == char }
        }
    }

    /// Cells of one `| a | b |` line; `\|` is a literal pipe.
    static func tableCells(_ line: String) -> [String] {
        var cells: [String] = [], cur = "", escaped = false
        for ch in line.dropFirst() {
            if escaped {
                if ch != "|" { cur.append("\\") }
                cur.append(ch); escaped = false
            } else if ch == "\\" { escaped = true }
            else if ch == "|" { cells.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        if escaped { cur.append("\\") }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { cells.append(cur) }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// nil = not a bullet; false = unordered; true = ordered
    static func isBullet(_ t: String) -> Bool? {
        if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") { return false }
        let digits = t.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count < 4 {
            let rest = t.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") { return true }
        }
        return nil
    }

    static func stripBullet(_ t: String) -> String {
        if isBullet(t) == false { return String(t.dropFirst(2)) }
        let digits = t.prefix(while: \.isNumber)
        return digits + ". " + t.dropFirst(digits.count + 2)
    }

    static func inline(_ s: String, size: CGFloat = Theme.baseSize) -> AttributedString {
        MDCache.shared.inline(s, size: size)
    }

    static func buildInline(_ s: String, size: CGFloat) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs {
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    a[run.range].foregroundColor = Theme.textStrong
                    a[run.range].font = Theme.mono(max(10, size - 1))
                    a[run.range].backgroundColor = Theme.surface2
                }
                if intent.contains(.stronglyEmphasized) {
                    a[run.range].foregroundColor = Theme.text
                }
            }
            if run.link != nil {
                a[run.range].foregroundColor = Theme.user
                a[run.range].underlineStyle = .single
            }
        }
        return a
    }

    /// Splits a streaming markdown string at the last blank line outside of a fenced code block
    /// so settled blocks can be cached while only the trailing block re-parses per delta.
    static func splitStreaming(_ src: String) -> (settled: String, tail: String) {
        var fence: Fence?
        var lastBoundary: String.Index?
        var idx = src.startIndex
        while idx < src.endIndex {
            let lineEnd = src[idx...].firstIndex(of: "\n") ?? src.endIndex
            let line = src[idx..<lineEnd]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if f.isClosed(by: trimmed) { fence = nil }
            } else if let f = Fence(opening: trimmed) {
                fence = f
            } else if trimmed.isEmpty, lineEnd < src.endIndex {
                let after = src.index(after: lineEnd)
                if after < src.endIndex { lastBoundary = after }
            }
            if lineEnd == src.endIndex { break }
            idx = src.index(after: lineEnd)
        }
        guard let b = lastBoundary else { return ("", src) }
        return (String(src[..<b]), String(src[b...]))
    }
}

struct StreamingMarkdownView: View {
    let text: String
    var size: CGFloat = Theme.baseSize

    var body: some View {
        let parts = MDParser.splitStreaming(text)
        VStack(alignment: .leading, spacing: parts.settled.isEmpty || parts.tail.isEmpty ? 0 : size * 0.9) {
            if !parts.settled.isEmpty {
                MarkdownView(text: parts.settled, size: size, useCache: true).equatable()
            }
            if !parts.tail.isEmpty {
                MarkdownView(text: parts.tail, size: size, useCache: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownView: View, Equatable {
    let text: String
    var size: CGFloat = Theme.baseSize
    var useCache: Bool = true

    static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool {
        lhs.text == rhs.text && lhs.size == rhs.size && lhs.useCache == rhs.useCache
    }

    /// ~1.5× line height, like Cursor's chat (SF's natural line height is ~1.2× the point size).
    private var leading: CGFloat { (size * 0.38).rounded() }

    /// Consecutive prose blocks render as one native text view so selection can cross lines and blocks;
    /// code, tables and rules stay as their own views.
    private enum Segment { case prose([MDBlock]), other(MDBlock) }

    private func segments(_ blocks: [MDBlock]) -> [Segment] {
        var out: [Segment] = []
        var run: [MDBlock] = []
        for b in blocks {
            if MDAttributed.isProse(b) { run.append(b); continue }
            if !run.isEmpty { out.append(.prose(run)); run = [] }
            out.append(.other(b))
        }
        if !run.isEmpty { out.append(.prose(run)) }
        return out
    }

    var body: some View {
        let blocks = useCache ? MDCache.shared.blocks(text) : MDParser.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(segments(blocks).enumerated()), id: \.offset) { i, seg in
                switch seg {
                case .prose(let run):
                    SelectableText(text: MDAttributed.build(run, size: size))
                        .padding(.top, i == 0 ? 0 : gap(before: run[0]))
                case .other(let b):
                    block(b)
                        .padding(.top, i == 0 ? 0 : gap(before: b))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Space above a block: generous before headings, a paragraph's worth between everything else.
    private func gap(before b: MDBlock) -> CGFloat {
        if case .heading(let l, _) = b { return l <= 2 ? size * 1.6 : size * 1.3 }
        return size * 0.9
    }

    private func headingSize(_ l: Int) -> CGFloat {
        switch l {
        case 1: return size + 8
        case 2: return size + 5
        case 3: return size + 2
        default: return size
        }
    }

    @ViewBuilder func block(_ b: MDBlock) -> some View {
        switch b {
        case .heading(let l, let s):
            let hSize = headingSize(l)
            Text(MDParser.inline(s, size: hSize))
                .font(Theme.bold(hSize))
                .foregroundStyle(Theme.text)
                .lineSpacing(leading * 0.6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let s):
            Text(MDParser.inline(s, size: size))
                .font(Theme.font(size))
                .foregroundStyle(Theme.text)
                .lineSpacing(leading)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let lang, let body):
            CodeBlock(lang: lang, code: body, size: size - 1)
        case .bullet(let items, let ordered):
            VStack(alignment: .leading, spacing: size * 0.5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    let indent = it.prefix(while: { $0 == " " }).count / 2
                    let trimmed = it.trimmingCharacters(in: .whitespaces)
                    let parsed: (marker: String, body: String) = {
                        guard ordered else { return (indent == 0 ? "•" : "◦", trimmed) }
                        let digits = trimmed.prefix(while: \.isNumber)
                        let drop = min(trimmed.count, digits.count + 2)
                        return (digits + ".", String(trimmed.dropFirst(drop)))
                    }()
                    // Hanging indent: wrapped lines align with the text, not the marker.
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(parsed.marker)
                            .foregroundStyle(ordered ? Theme.dim : Theme.faint)
                            .frame(width: ordered ? size * 1.6 : size * 1.1, alignment: ordered ? .trailing : .center)
                            .padding(.trailing, size * 0.45)
                        Text(MDParser.inline(parsed.body, size: size)).foregroundStyle(Theme.text)
                            .lineSpacing(leading)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.font(size))
                    .padding(.leading, CGFloat(indent) * size * 1.4)
                }
            }
        case .quote(let s):
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 1).fill(Theme.border).frame(width: 3)
                Text(MDParser.inline(s, size: size)).font(Theme.font(size)).foregroundStyle(Theme.dim)
                    .lineSpacing(leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .table(let rows):
            TableBlock(rows: rows, size: size - 1)
        case .rule:
            Rectangle().fill(Theme.border).frame(height: 1).padding(.vertical, size * 0.4)
        }
    }
}

struct TableBlock: View {
    let rows: [[String]]
    let size: CGFloat
    var body: some View {
        let cols = rows.map(\.count).max() ?? 0
        TableGridLayout(columns: cols) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                ForEach(0..<cols, id: \.self) { c in
                    let cell = c < row.count ? row[c] : ""
                    Text(MDParser.inline(cell, size: size))
                        .font(r == 0 ? Theme.bold(size) : Theme.font(size))
                        .foregroundStyle(r == 0 ? Theme.textStrong : Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(r == 0 ? Theme.surface2 : (r % 2 == 0 ? Theme.surface : .clear))
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct CodeBlock: View {
    let lang: String
    let code: String
    let size: CGFloat
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(Theme.font(size - 2)).foregroundStyle(Theme.dim)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    withAnimation { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { withAnimation { copied = false } }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(Theme.font(size - 2))
                        .foregroundStyle(copied ? Theme.green : Theme.dim)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Theme.surface2)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(Theme.mono(size))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(12)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .background(Theme.well)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
    }
}
