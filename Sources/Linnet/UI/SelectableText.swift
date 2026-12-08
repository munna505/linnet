import SwiftUI
import AppKit

/// Builds one NSAttributedString for a run of prose blocks (headings, paragraphs, bullets, quotes)
/// so a single NSTextView can host them and drag-selection flows across lines and blocks.
enum MDAttributed {
    private static let cache: NSCache<NSString, NSAttributedString> = {
        let c = NSCache<NSString, NSAttributedString>()
        c.countLimit = 4000
        return c
    }()

    static func build(_ blocks: [MDBlock], size: CGFloat) -> NSAttributedString {
        let key = "\(Int((size * 2).rounded())):\(String(describing: blocks))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let out = NSMutableAttributedString()
        let leading = (size * 0.38).rounded()
        for (i, b) in blocks.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n")) }
            let before: CGFloat = i == 0 ? 0 : gap(before: b, size: size)
            switch b {
            case .heading(let l, let s):
                let hs = headingSize(l, size)
                let ps = para(leading * 0.6, before: before)
                out.append(inline(s, size: hs, weight: .semibold, color: Theme.nsText, para: ps))
            case .paragraph(let s):
                out.append(inline(s, size: size, color: Theme.nsText, para: para(leading, before: before)))
            case .quote(let s):
                let ps = para(leading, before: before)
                ps.firstLineHeadIndent = 14; ps.headIndent = 14
                out.append(inline(s, size: size, color: Theme.nsDim, para: ps))
            case .bullet(let items, let ordered):
                for (j, it) in items.enumerated() {
                    if j > 0 { out.append(NSAttributedString(string: "\n")) }
                    let indent = CGFloat(it.prefix(while: { $0 == " " }).count / 2)
                    let trimmed = it.trimmingCharacters(in: .whitespaces)
                    let marker: String
                    var body = trimmed
                    if ordered {
                        let digits = trimmed.prefix(while: \.isNumber)
                        marker = digits + "."
                        body = String(trimmed.dropFirst(min(trimmed.count, digits.count + 2)))
                    } else {
                        marker = indent == 0 ? "•" : "◦"
                    }
                    let markerW = ordered ? size * 1.6 : size * 1.1
                    let start = indent * size * 1.4
                    let textX = start + markerW + size * 0.45
                    let ps = para(leading, before: j == 0 ? before : size * 0.5)
                    ps.firstLineHeadIndent = start
                    ps.headIndent = textX
                    ps.tabStops = [NSTextTab(textAlignment: .left, location: textX)]
                    let m = NSMutableAttributedString(string: marker + "\t", attributes: [
                        .font: Theme.nsFont(size),
                        .foregroundColor: ordered ? Theme.nsDim : Theme.nsFaint,
                        .paragraphStyle: ps,
                    ])
                    m.append(inline(body, size: size, color: Theme.nsText, para: ps))
                    out.append(m)
                }
            case .code, .table, .rule:
                break
            }
        }
        cache.setObject(out, forKey: key)
        return out
    }

    static func isProse(_ b: MDBlock) -> Bool {
        switch b {
        case .heading, .paragraph, .bullet: return true
        case .quote, .code, .table, .rule: return false // quotes keep their SwiftUI left bar
        }
    }

    static func gap(before b: MDBlock, size: CGFloat) -> CGFloat {
        if case .heading(let l, _) = b { return l <= 2 ? size * 1.6 : size * 1.3 }
        return size * 0.9
    }

    static func headingSize(_ l: Int, _ size: CGFloat) -> CGFloat {
        switch l {
        case 1: return size + 8
        case 2: return size + 5
        case 3: return size + 2
        default: return size
        }
    }

    private static func para(_ lineSpacing: CGFloat, before: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        p.paragraphSpacingBefore = before
        return p
    }

    static func inline(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor, para: NSParagraphStyle) -> NSAttributedString {
        let parsed = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font = Theme.nsFont(size, weight: intent.contains(.stronglyEmphasized) ? .semibold : weight)
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: para]
            if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            if intent.contains(.code) {
                font = Theme.nsMono(max(10, size - 1))
                attrs[.foregroundColor] = Theme.nsTextStrong
                attrs[.backgroundColor] = Theme.nsSurface2
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = run.link { attrs[.link] = url }
            attrs[.font] = font
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }
}

/// Read-only, selectable rich text backed by NSTextView (TextKit 1) so selection spans lines and
/// paragraphs the way it does in any native Mac app.
struct SelectableText: NSViewRepresentable {
    let text: NSAttributedString

    final class TextView: NSTextView {
        // Drop the selection when focus moves elsewhere so stale highlights don't pile up across messages.
        override func resignFirstResponder() -> Bool {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            return super.resignFirstResponder()
        }

        // Always wrap at the width actually on screen, whatever width was last asked about.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            syncContainerWidth()
        }

        override func layout() {
            super.layout()
            syncContainerWidth()
        }

        private func syncContainerWidth() {
            guard let c = textContainer, bounds.width > 0, abs(c.containerSize.width - bounds.width) > 0.5 else { return }
            c.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        }
    }

    /// Scratch TextKit stack for measuring, so size queries never disturb the on-screen view's wrap width.
    @MainActor private enum Measurer {
        static let storage = NSTextStorage()
        static let layout: NSLayoutManager = {
            let l = NSLayoutManager()
            storage.addLayoutManager(l)
            l.addTextContainer(container)
            return l
        }()
        static let container: NSTextContainer = {
            let c = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
            c.lineFragmentPadding = 0
            return c
        }()

        static func size(_ text: NSAttributedString, width: CGFloat) -> CGSize {
            _ = layout
            if !storage.isEqual(to: text) { storage.setAttributedString(text) }
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            return layout.usedRect(for: container).size
        }
    }

    func makeNSView(context: Context) -> TextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let tv = TextView(frame: .zero, textContainer: container)
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.isRichText = true
        tv.usesFontPanel = false
        tv.linkTextAttributes = [
            .foregroundColor: Theme.nsUser,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        tv.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        storage.setAttributedString(text)
        return tv
    }

    func updateNSView(_ tv: TextView, context: Context) {
        guard let storage = tv.textStorage, !storage.isEqual(to: text) else { return }
        storage.setAttributedString(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: TextView, context: Context) -> CGSize? {
        let proposed = proposal.width ?? .infinity
        let w = proposed.isFinite ? max(1, proposed) : 100_000
        let used = Measurer.size(text, width: w)
        return CGSize(width: proposed.isFinite ? w : ceil(used.width), height: ceil(used.height))
    }
}

/// Lays out table cells (row-major) to fit the available width: columns get their natural width when
/// there is room, otherwise space is water-filled so narrow columns stay intact and long ones wrap.
struct TableGridLayout: Layout {
    let columns: Int

    private struct Metrics { var widths: [CGFloat]; var heights: [CGFloat] }

    private func metrics(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Metrics {
        let cols = max(1, columns)
        let rows = (subviews.count + cols - 1) / cols
        var ideal = [CGFloat](repeating: 0, count: cols)
        for (i, v) in subviews.enumerated() {
            ideal[i % cols] = max(ideal[i % cols], ceil(v.sizeThatFits(.unspecified).width))
        }
        var widths = ideal
        if let avail = proposal.width, avail.isFinite, ideal.reduce(0, +) > avail {
            var remaining = avail
            var left = cols
            widths = [CGFloat](repeating: 0, count: cols)
            for c in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }) {
                let share = floor(remaining / CGFloat(left))
                widths[c] = min(ideal[c], share)
                remaining -= widths[c]; left -= 1
            }
        }
        var heights = [CGFloat](repeating: 0, count: rows)
        for (i, v) in subviews.enumerated() {
            let h = v.sizeThatFits(ProposedViewSize(width: widths[i % cols], height: nil)).height
            heights[i / cols] = max(heights[i / cols], ceil(h))
        }
        return Metrics(widths: widths, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let m = metrics(proposal, subviews)
        return CGSize(width: m.widths.reduce(0, +), height: m.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let m = metrics(ProposedViewSize(width: bounds.width, height: nil), subviews)
        let cols = max(1, columns)
        var y = bounds.minY
        for r in m.heights.indices {
            var x = bounds.minX
            for c in 0..<cols {
                let i = r * cols + c
                guard i < subviews.count else { break }
                subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: m.widths[c], height: m.heights[r]))
                x += m.widths[c]
            }
            y += m.heights[r]
        }
    }
}
