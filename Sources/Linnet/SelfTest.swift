import SwiftUI
import Foundation
import AppKit

/// `Linnet --selftest <dir>`: drives a real session headlessly and prints what the UI would show.
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if args.contains("--probetest") {
            let t0 = CFAbsoluteTimeGetCurrent()
            var done = false
            AuthManager.shared.check(reprobeSettings: true)
            ResolvedSettings.shared.probe { done = true }
            let deadline = Date().addingTimeInterval(12)
            while !done && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            let u = UsageStore.shared
            print("PROBETEST \(ms)ms auth=\(AuthManager.shared.state) models=\(ResolvedSettings.shared.models.count) defaultModel=\(ResolvedSettings.shared.model ?? "nil") 5h=\(u.fiveHour?.utilization ?? -1) 7d=\(u.sevenDay?.utilization ?? -1) fable=\(u.fable?.label ?? "none")")
            for m in ResolvedSettings.shared.models {
                print("  MODEL \(m.id) -> \(m.label) (resolved: \(m.resolvedModel))")
            }
            exit(done ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--sendlatency"), i + 1 < args.count {
            // Time from appending a user message to the transcript finishing layout + draw.
            let url = URL(fileURLWithPath: args[i + 1])
            let s = LiveSession(id: url.deletingPathExtension().lastPathComponent, cwd: NSHomeDirectory(), title: "t", existsOnDisk: true)
            s.items = TranscriptLoader.load(url: url).items
            s.historyLoaded = true
            let host = NSHostingView(rootView: TranscriptView(session: s))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = host
            host.layoutSubtreeIfNeeded(); host.display()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            for n in 1...3 {
                let t0 = Date()
                s.items.append(ChatItem(id: UUID().uuidString, kind: .user(text: "test message \(n)", images: [])))
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                host.layoutSubtreeIfNeeded(); host.display()
                print("SEND", n, "items", s.items.count, "->", Int(Date().timeIntervalSince(t0) * 1000), "ms")
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--scrollperf"), i + 1 < args.count {
            // Measures scroll step frame time (scroll + layout + display) across an entire large session.
            let url = URL(fileURLWithPath: args[i + 1])
            let s = LiveSession(id: "scrollperf", cwd: NSHomeDirectory(), title: "t", existsOnDisk: true)
            s.items = TranscriptLoader.load(url: url).items
            s.historyLoaded = true
            let toolCount = s.items.reduce(0) { if case .tool = $1.kind { return $0 + 1 }; return $0 }
            let host = NSHostingView(rootView: TranscriptView(session: s))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            host.layoutSubtreeIfNeeded(); host.display()
            func findSV(_ v: NSView) -> NSScrollView? {
                if let sv = v as? NSScrollView { return sv }
                for c in v.subviews { if let r = findSV(c) { return r } }
                return nil
            }
            guard let sv = findSV(host), let doc = sv.documentView else { print("NO SCROLLVIEW"); exit(1) }
            var timesMs: [Double] = []
            var y = max(0, doc.frame.height - sv.contentView.bounds.height)
            var steps = 0
            while y > 0 && steps < 120 {
                y = max(0, y - 350)
                let t0 = CFAbsoluteTimeGetCurrent()
                sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                sv.reflectScrolledClipView(sv.contentView)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                timesMs.append(dt)
                steps += 1
            }
            let sorted = timesMs.sorted()
            let avg = timesMs.reduce(0, +) / Double(max(1, timesMs.count))
            let p95 = sorted[Int(Double(sorted.count) * 0.95)]
            let maxMs = sorted.last ?? 0
            print(String(format: "SCROLLPERF items=%d tools=%d steps=%d avg=%.2fms p95=%.2fms max=%.2fms",
                         s.items.count, toolCount, steps, avg, p95, maxMs))
            exit(0)
        }
        if let i = args.firstIndex(of: "--switchtest"), i + 1 < args.count {
            // Opens saved sessions the way the sidebar does (fresh view per session, async tail load,
            // then full load), switching between them and back, and checks the viewport ends up at the
            // bottom with real, laid-out cells in it.
            let urls = args[(i + 1)...].filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
            let sessions = urls.map { LiveSession(id: $0.deletingPathExtension().lastPathComponent, cwd: NSHomeDirectory(), title: "t", existsOnDisk: true) }
            let holder = SwitchHolder(session: sessions[0])
            let host = NSHostingView(rootView: SwitchHost(holder: holder))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            win.contentView = host
            win.orderFront(nil)
            func findSV(_ v: NSView) -> NSScrollView? {
                if let sv = v as? NSScrollView { return sv }
                for c in v.subviews { if let r = findSV(c) { return r } }
                return nil
            }
            var failures = 0
            let order = Array(sessions.indices) + Array(sessions.indices) // visit each twice (fresh, then cached)
            for (n, idx) in order.enumerated() {
                let s = sessions[idx]
                holder.session = s
                s.loadHistory(from: urls[idx])
                for step in 0..<12 {
                    RunLoop.main.run(until: Date().addingTimeInterval(step < 4 ? 0.02 : 0.15)); host.layoutSubtreeIfNeeded(); host.display()
                    guard let sv = findSV(host), let tv = sv.documentView as? NSTableView else { continue }
                    let vis = sv.contentView.bounds
                    let h = tv.frame.height
                    let range = tv.rows(in: tv.visibleRect)
                    var drawn = 0
                    for r in range.location..<(range.location + range.length) {
                        guard let v = tv.view(atColumn: 0, row: r, makeIfNecessary: false), !v.isHidden, v.frame.height > 1 else { continue }
                        // A cell only counts if its content is laid out to (roughly) the row height.
                        let content = v.subviews.map(\.frame.height).max() ?? 0
                        if v.subviews.isEmpty || content >= v.frame.height - 4 { drawn += 1 }
                    }
                    let gap = h - vis.maxY
                    let ok = s.items.isEmpty || (drawn == range.length && drawn > 0 && abs(gap) < 30)
                    if step >= 6 && !ok { failures += 1 }
                    if step >= 6 || !ok {
                        print(ok ? "OK  " : "BAD ", "visit", n, "step", step, "items", s.items.count, "rows", tv.numberOfRows, "doc", Int(h), "vis", Int(vis.minY), "-", Int(vis.maxY), "visibleRows", range.length, "drawn", drawn)
                    }
                }
            }
            print(failures == 0 ? "PASS" : "FAILURES \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--scrolltest"), i + 1 < args.count {
            // Simulates a turn (send, thinking, streaming text, final message, result) and checks
            // after each step that the transcript sits at the bottom with content in view.
            let url = URL(fileURLWithPath: args[i + 1])
            let s = LiveSession(id: "scrolltest", cwd: NSHomeDirectory(), title: "t", existsOnDisk: true)
            s.historyLoaded = true; s.loadingHistory = true
            let host = NSHostingView(rootView: TranscriptView(session: s))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = host
            func pump(_ t: Double = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(t)); host.layoutSubtreeIfNeeded(); host.display() }
            func scrollView(_ v: NSView) -> NSScrollView? {
                if let sv = v as? NSScrollView { return sv }
                for c in v.subviews { if let r = scrollView(c) { return r } }
                return nil
            }
            var failures = 0
            func check(_ step: String) {
                pump()
                guard let sv = scrollView(host), let doc = sv.documentView else { print("NO SCROLLVIEW"); exit(1) }
                let vis = sv.contentView.bounds, h = doc.frame.height
                let flipped = doc.isFlipped
                let bottomGap = flipped ? h - vis.maxY : vis.minY
                let ok = abs(bottomGap) < 30
                if !ok { failures += 1 }
                print(ok ? "OK  " : "FAIL", step, "doc", Int(h), "visible", Int(vis.minY), "-", Int(vis.maxY), "gapToBottom", Int(bottomGap))
            }
            pump(0.3)
            s.items = TranscriptLoader.load(url: url).items
            s.loadingHistory = false
            check("history loaded (\(s.items.count) items)")
            pump(0.5); check("settled")
            for turn in 1...3 {
                s.items.append(ChatItem(id: UUID().uuidString, kind: .user(text: "message \(turn)\nsecond line", images: [])))
                s.isRunning = true
                check("t\(turn) sent")
                for k in 0..<15 { s.liveThinking += String(repeating: "thinking about it \(k) ", count: 6) + "\n"; pump(0.03) }
                check("t\(turn) thinking streamed")
                let thought = s.liveThinking
                s.liveThinking = ""; s.items.append(ChatItem(id: UUID().uuidString, kind: .thinking(thought)))
                check("t\(turn) thinking committed")
                for k in 0..<40 { s.liveText += "Word \(k) of a streaming reply with **markdown** and more text. "; if k % 8 == 7 { s.liveText += "\n\n" }; pump(0.02) }
                check("t\(turn) text streamed")
                let text = s.liveText
                s.liveText = ""; s.items.append(ChatItem(id: UUID().uuidString, kind: .text(text)))
                check("t\(turn) text committed")
                s.isRunning = false
                check("t\(turn) result")
            }
            print(failures == 0 ? "PASS" : "FAILURES \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--streamjitter"), i + 1 < args.count {
            // Streams a reply while the viewport is (a) pinned, (b) scrolled up a little, (c) scrolled up a
            // lot, and records the scroll offset and the live row's on-screen position each tick. Any
            // direction reversal in the offset (or in the live row's screen y while not pinned) is jitter.
            let url = URL(fileURLWithPath: args[i + 1])
            let s = LiveSession(id: "streamjitter", cwd: NSHomeDirectory(), title: "t", existsOnDisk: true)
            s.historyLoaded = true
            s.items = TranscriptLoader.load(url: url).items
            let host = NSHostingView(rootView: TranscriptView(session: s))
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            win.contentView = host
            win.orderFront(nil)
            func pump(_ t: Double = 0.03) { RunLoop.main.run(until: Date().addingTimeInterval(t)); host.layoutSubtreeIfNeeded(); host.display() }
            func findSV(_ v: NSView) -> NSScrollView? {
                if let sv = v as? NSScrollView { return sv }
                for c in v.subviews { if let r = findSV(c) { return r } }
                return nil
            }
            pump(0.5)
            guard let sv = findSV(host), let tv = sv.documentView as? NSTableView else { print("NO SCROLLVIEW"); exit(1) }
            var failures = 0
            for (label, scrollUp) in [("pinned", 0.0), ("up-30", 30.0), ("up-150", 150.0), ("up-400", 400.0)] {
                s.items.append(ChatItem(id: UUID().uuidString, kind: .user(text: "go \(label)", images: [])))
                s.isRunning = true; s.turnStarted = Date()
                pump(0.2)
                for k in 0..<6 { s.liveText += "Warmup \(k) of a streaming reply with some words. "; pump() }
                if scrollUp > 0 {
                    let y = sv.contentView.bounds.origin.y - scrollUp
                    sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                    sv.reflectScrolledClipView(sv.contentView)
                    pump(0.1)
                }
                var ys: [Int] = [], liveYs: [Int] = [], textYs: [Int] = [], hostInfo: [String] = []
                for k in 0..<60 {
                    s.liveText += "Word \(k) of a streaming reply with **markdown** and more text. "
                    if k % 9 == 8 { s.liveText += "\n\n" }
                    for _ in 0..<3 {
                        if ProcessInfo.processInfo.environment["NATURAL"] != nil {
                            for _ in 0..<4 { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.003)) }
                        } else { pump(0.01) }
                        if let lc = tv.view(atColumn: 0, row: tv.numberOfRows - 1, makeIfNecessary: false) {
                            func firstText(_ v: NSView) -> NSView? {
                                if v is NSTextView { return v }
                                for c in v.subviews { if let r = firstText(c) { return r } }
                                return nil
                            }
                            if let t = firstText(lc) {
                                let p = t.convert(NSPoint.zero, to: sv.contentView)
                                textYs.append(Int((p.y - sv.contentView.bounds.origin.y).rounded()))
                                if textYs.count < 40 { hostInfo.append("\(Int(lc.frame.height))/\(Int(lc.subviews.first?.frame.height ?? -1))/\(Int(lc.subviews.first?.frame.minY ?? -1))") }
                            }
                        }
                        ys.append(Int(sv.contentView.bounds.origin.y.rounded()))
                        let liveRow = tv.numberOfRows - 1
                        let r = tv.rect(ofRow: liveRow)
                        liveYs.append(Int((r.minY - sv.contentView.bounds.origin.y).rounded()))
                    }
                }
                func reversals(_ a: [Int]) -> Int {
                    var n = 0, lastDir = 0
                    for j in 1..<a.count {
                        let d = a[j] - a[j - 1]
                        guard d != 0 else { continue }
                        let dir = d > 0 ? 1 : -1
                        if lastDir != 0 && dir != lastDir { n += 1 }
                        lastDir = dir
                    }
                    return n
                }
                let rv = reversals(ys), lrv = scrollUp > 0 ? reversals(liveYs) : 0
                let moved = scrollUp > 0 ? Set(liveYs).count - 1 : 0
                let trv = scrollUp > 0 ? reversals(textYs) : 0
                print("  textScreenY reversals", trv, "distinct", Set(textYs).count, Array(textYs.prefix(30)))
                print("  cellH/hostH/hostMinY", hostInfo.prefix(30).joined(separator: " "))
                let ok = rv == 0 && lrv == 0 && trv == 0 && moved == 0
                if !ok { failures += 1 }
                print(ok ? "OK  " : "FAIL", label, "offsetReversals", rv, "liveRowScreenYReversals", lrv, "liveRowMoves", moved,
                      "offsets", Array(ys.prefix(12)), "…", Array(ys.suffix(6)))
                if scrollUp > 0 {
                    // Scrolling back down to the bottom must resume following the stream.
                    let bottomY = tv.bounds.height + sv.contentInsets.bottom - sv.contentView.bounds.height
                    sv.contentView.scroll(to: NSPoint(x: 0, y: bottomY))
                    sv.reflectScrolledClipView(sv.contentView)
                    pump(0.1)
                    for k in 0..<12 { s.liveText += "Tail \(k) more streaming words to grow the row. "; pump() }
                    let gap = tv.bounds.height - sv.contentView.bounds.maxY
                    let follows = abs(gap) < 30
                    if !follows { failures += 1 }
                    print(follows ? "OK  " : "FAIL", label, "resumes following after scrolling back down, gap", Int(gap))
                }
                s.items.append(ChatItem(id: UUID().uuidString, kind: .text(s.liveText)))
                s.liveText = ""; s.isRunning = false
                pump(0.3)
            }
            print(failures == 0 ? "PASS" : "FAILURES \(failures)")
            exit(failures == 0 ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--layout"), i + 1 < args.count {
            // Reports transcript rows that don't fit a 600pt-wide column (cause of text running off-screen).
            let items = TranscriptLoader.load(url: URL(fileURLWithPath: args[i + 1])).items
            var bad = 0
            for it in items {
                let host = NSHostingController(rootView: ItemRow(item: it))
                let sz = host.sizeThatFits(in: CGSize(width: 600, height: 100_000))
                if sz.width > 601 {
                    bad += 1
                    let kind: String
                    switch it.kind {
                    case .user(let t, _): kind = "user: " + t.prefix(60)
                    case .text(let t): kind = "text: " + t.prefix(60)
                    case .tool(let t): kind = "tool: " + t.name
                    case .thinking: kind = "thinking"
                    case .notice(let m, _): kind = "notice: " + m.prefix(40)
                    }
                    print("WIDE", Int(sz.width), kind.replacingOccurrences(of: "\n", with: " "))
                }
            }
            print("checked", items.count, "rows,", bad, "too wide")
            // Minimum widths of the column pieces: anything wider than the visible area clips the transcript.
            let ls = LiveSession(id: "x", cwd: NSHomeDirectory(), title: "A fairly long session title that should truncate nicely", existsOnDisk: false)
            func minW<V: View>(_ v: V) -> Int { Int(NSHostingController(rootView: v).sizeThatFits(in: CGSize(width: 10, height: 100_000)).width) }
            print("MIN composer", minW(Composer(session: ls, state: ComposerState())))
            print("MIN header", minW(Header(session: ls)))
            print("MIN session view", minW(SessionView(session: ls, composer: ComposerState())))
            exit(0)
        }
        if let i = args.firstIndex(of: "--transcript"), i + 1 < args.count {
            // Prints what the transcript view would show for user turns and notices.
            for it in TranscriptLoader.load(url: URL(fileURLWithPath: args[i + 1])).items {
                switch it.kind {
                case .user(let t, _): print("USER  ", t.prefix(90).replacingOccurrences(of: "\n", with: " "))
                case .notice(let m, _): print("NOTICE", m.prefix(90))
                default: break
                }
            }
            exit(0)
        }
        if args.contains("--indextest") {
            let idx = SessionIndex()
            let end = Date().addingTimeInterval(20)
            while idx.sessions.isEmpty && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            print("SESSIONS", idx.sessions.count)
            for m in idx.sessions.prefix(5) { print(" ", m.projectName, "|", m.title.prefix(60)) }
            if let m = idx.sessions.first {
                let t0 = Date(); let l = TranscriptLoader.load(url: m.url)
                print("LOADED", l.items.count, "items in", Int(Date().timeIntervalSince(t0) * 1000), "ms, model", l.model ?? "?")
            }
            let t1 = Date()
            while !idx.searchReady && Date() < t1.addingTimeInterval(120) { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            let chars = idx.searchText.values.reduce(0) { $0 + $1.count }
            print("SEARCH INDEX", idx.searchText.count, "sessions,", chars / 1_000_000, "MB text, built in", Int(Date().timeIntervalSince(t1) * 1000), "ms")
            for q in ["cargo", "moveon esp32 price", "remotion bangla reel", "zzqxnotaword"] {
                let w = q.split(separator: " ").map(String.init)
                let t2 = Date(); let hits = idx.sessions.filter { idx.matches($0, words: w) }
                print("QUERY", q, "->", hits.count, "hits in", Int(Date().timeIntervalSince(t2) * 1000), "ms")
            }
            exit(0)
        }
        guard let i = args.firstIndex(of: "--selftest"), i + 1 < args.count else { return }
        let dir = args[i + 1]
        let s = LiveSession(id: UUID().uuidString.lowercased(), cwd: dir, title: "New session", existsOnDisk: false)
        s.model = "claude-haiku-5-5"
        s.permissionMode = .manual
        var turns = 0
        s.onTurnFinished = { _ in turns += 1 }
        func waitTurn(_ n: Int) {
            let deadline = Date().addingTimeInterval(120)
            while turns < n && Date() < deadline {
                if let p = s.pendingPermission { print("PERMISSION", p.toolName, p.description); s.answerPermission(allow: true) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
        let red = NSImage(size: NSSize(width: 32, height: 32)); red.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 32, height: 32).fill(); red.unlockFocus()
        s.send(text: "What color is this image? Then create selftest.txt containing 'ok' with the Write tool. Reply briefly.", attachments: [Attachment.from(image: red)!])
        waitTurn(1)
        s.setModel("claude-sonnet-5-5")
        s.send(text: "Which model are you? One line.", attachments: [])
        waitTurn(2)
        for it in s.items {
            switch it.kind {
            case .user(let t, let imgs): print("USER", t.prefix(60), "images:", imgs.count)
            case .text(let t): print("TEXT", t.prefix(120))
            case .thinking(let t): print("THINK", t.prefix(60))
            case .tool(let t): print("TOOL", t.name, t.summary, "result:", (t.result ?? "nil").prefix(60), t.isError ? "ERR" : "")
            case .notice(let m, _): print("NOTICE", m.prefix(200))
            }
        }
        let u = UsageStore.shared
        print("USAGE 5h", u.fiveHour?.utilization ?? -1, "7d", u.sevenDay?.utilization ?? -1, "model", s.model ?? "?", "slash", s.slashCommands.count)
        print("FILE", (try? String(contentsOfFile: dir + "/selftest.txt", encoding: .utf8)) ?? "missing")
        s.shutdown()
        exit(0)
    }
}

@Observable
private final class SwitchHolder {
    var session: LiveSession
    init(session: LiveSession) { self.session = session }
}

private struct SwitchHost: View {
    let holder: SwitchHolder
    var body: some View {
        TranscriptView(session: holder.session).id(holder.session.id)
    }
}
