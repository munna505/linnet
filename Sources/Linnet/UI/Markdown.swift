import SwiftUI
import AppKit

enum MDBlock: Hashable {
    case heading(Int, String)
    case paragraph(String)
    case code(lang: String, body: String)
    case bullet([(String)], ordered: Bool)
    case quote(String)
    case table([[String]])
    case rule

    static func == (a: MDBlock, b: MDBlock) -> Bool { a.hashValue == b.hashValue }
    func hash(into h: inout Hasher) {
        switch self {
        case .heading(let l, let s): h.combine(0); h.combine(l); h.combine(s)
        case .paragraph(let s): h.combine(1); h.combine(s)
        case .code(let l, let b): h.combine(2); h.combine(l); h.combine(b)
        case .bullet(let items, let o): h.combine(3); h.combine(items); h.combine(o)
        case .quote(let s): h.combine(4); h.combine(s)
        case .table(let r): h.combine(5); h.combine(r)
        case .rule: h.combine(6)
        }
    }
}

final class MDCache {
    static let shared = MDCache()
    private let cache = NSCache<NSString, Box>()
    final class Box { let v: [MDBlock]; init(_ v: [MDBlock]) { self.v = v } }
    func blocks(_ s: String) -> [MDBlock] {
        if let b = cache.object(forKey: s as NSString) { return b.v }
        let v = MDParser.parse(s)
        cache.setObject(Box(v), forKey: s as NSString)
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
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flushPara()
                let fence = String(t.prefix(3))
                let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    body.append(lines[i]); i += 1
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
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let r = lines[i].trimmingCharacters(in: .whitespaces)
                    let cells = r.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                        .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { rows.append(cells) }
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
            if isBullet(t) != nil {
                flushPara()
                let ordered = isBullet(t)!
                var items: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    let lt = l.trimmingCharacters(in: .whitespaces)
                    if let _ = isBullet(lt) {
                        let indent = l.prefix(while: { $0 == " " }).count / 2
                        items.append(String(repeating: "  ", count: indent) + stripBullet(lt))
                    } else if !lt.isEmpty, l.hasPrefix("  "), !items.isEmpty {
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

    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs {
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    a[run.range].foregroundColor = Theme.accent2
                    a[run.range].font = Theme.mono(Theme.baseSize - 1)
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
}

struct MarkdownView: View {
    let text: String
    var size: CGFloat = Theme.baseSize

    /// ~1.5× line height, like Cursor's chat (SF's natural line height is ~1.2× the point size).
    private var leading: CGFloat { (size * 0.38).rounded() }

    var body: some View {
        let blocks = MDCache.shared.blocks(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                block(b)
                    .padding(.top, i == 0 ? 0 : gap(before: b))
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
            Text(MDParser.inline(s))
                .font(Theme.bold(headingSize(l)))
                .foregroundStyle(Theme.text)
                .lineSpacing(leading * 0.6)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let s):
            Text(MDParser.inline(s))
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
                    var body = it.trimmingCharacters(in: .whitespaces)
                    let marker: String = {
                        guard ordered else { return indent == 0 ? "•" : "◦" }
                        let digits = body.prefix(while: \.isNumber)
                        body = String(body.dropFirst(digits.count + 2))   // "12. " → marker, rest is the text
                        return digits + "."
                    }()
                    // Hanging indent: wrapped lines align with the text, not the marker.
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(marker)
                            .foregroundStyle(ordered ? Theme.dim : Theme.faint)
                            .frame(width: ordered ? size * 1.6 : size * 1.1, alignment: ordered ? .trailing : .center)
                            .padding(.trailing, size * 0.45)
                        Text(MDParser.inline(body)).foregroundStyle(Theme.text)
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
                Text(MDParser.inline(s)).font(Theme.font(size)).foregroundStyle(Theme.dim)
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
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MDParser.inline(cell))
                                .font(r == 0 ? Theme.bold(size) : Theme.font(size))
                                .foregroundStyle(r == 0 ? Color.white : Theme.text)
                                .textSelection(.enabled)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .frame(maxWidth: 380, alignment: .leading)
                        }
                    }
                    .background(r == 0 ? Theme.surface2 : (r % 2 == 0 ? Theme.surface : .clear))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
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
