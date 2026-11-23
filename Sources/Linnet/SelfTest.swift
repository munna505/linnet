import Foundation
import AppKit

/// `Linnet --selftest <dir>`: drives a real session headlessly and prints what the UI would show.
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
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
