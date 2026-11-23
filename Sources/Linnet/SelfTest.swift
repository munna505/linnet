import SwiftUI
import Foundation
import AppKit

/// `Linnet --selftest <dir>`: drives a real session headlessly and prints what the UI would show.
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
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
        print("USAGE 5h", u.fiveHour?.utilization ?? -1, "7d", u.sevenDay?.utilization ?? -1, "ctx", s.contextTokens, "model", s.model ?? "?", "slash", s.slashCommands.count)
        print("FILE", (try? String(contentsOfFile: dir + "/selftest.txt", encoding: .utf8)) ?? "missing")
        s.shutdown()
        exit(0)
    }
}
