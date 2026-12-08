import SwiftUI
import AppKit
import QuartzCore

/// What the recorder draws on top of the captured window: a fake cursor, click ripples, and a
/// key-press label. Written on the main thread by the director, read on the render queue.
final class DemoOverlay {
    static let shared = DemoOverlay()
    private let lock = NSLock()

    struct Move { var from: CGPoint; var to: CGPoint; var start: CFTimeInterval; var duration: CFTimeInterval }
    struct Ripple { var at: CGPoint; var start: CFTimeInterval }
    struct Key { var text: String; var start: CFTimeInterval; var duration: CFTimeInterval }
    struct State { var cursor: CGPoint?; var pressed: Bool; var ripples: [(CGPoint, Double)]; var key: (String, Double)? }

    private var move: Move?
    private var visible = false
    private var pressedUntil: CFTimeInterval = 0
    private var ripples: [Ripple] = []
    private var key: Key?

    /// Cursor position in window points (bottom-left origin), honoring any in-flight move.
    func position(at t: CFTimeInterval) -> CGPoint? {
        lock.lock(); defer { lock.unlock() }
        return positionLocked(t)
    }

    private func positionLocked(_ t: CFTimeInterval) -> CGPoint? {
        guard visible, let m = move else { return nil }
        let p = m.duration <= 0 ? 1 : min(1, max(0, (t - m.start) / m.duration))
        // Ease in-out with a slight arc, like a hand moving a mouse.
        let e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
        let dx = m.to.x - m.from.x, dy = m.to.y - m.from.y
        let arc = sin(.pi * e) * min(40, hypot(dx, dy) * 0.08)
        let len = max(1, hypot(dx, dy))
        return CGPoint(x: m.from.x + dx * e - dy / len * arc, y: m.from.y + dy * e + dx / len * arc)
    }

    func show(at p: CGPoint) {
        lock.lock(); visible = true; move = Move(from: p, to: p, start: CACurrentMediaTime(), duration: 0); lock.unlock()
    }

    func hide() { lock.lock(); visible = false; lock.unlock() }

    func moveTo(_ p: CGPoint, duration: CFTimeInterval) {
        lock.lock()
        let now = CACurrentMediaTime()
        let from = positionLocked(now) ?? p
        visible = true
        move = Move(from: from, to: p, start: now, duration: duration)
        lock.unlock()
    }

    func click(at p: CGPoint) {
        lock.lock()
        let now = CACurrentMediaTime()
        pressedUntil = now + 0.14
        ripples.append(Ripple(at: p, start: now))
        ripples.removeAll { now - $0.start > 1 }
        lock.unlock()
    }

    func showKey(_ text: String, duration: CFTimeInterval = 1.1) {
        lock.lock(); key = Key(text: text, start: CACurrentMediaTime(), duration: duration); lock.unlock()
    }

    func state(at t: CFTimeInterval) -> State {
        lock.lock(); defer { lock.unlock() }
        let rs = ripples.compactMap { r -> (CGPoint, Double)? in
            let p = (t - r.start) / 0.45
            return p >= 0 && p <= 1 ? (r.at, p) : nil
        }
        var k: (String, Double)?
        if let key {
            let e = t - key.start
            if e >= 0 && e <= key.duration {
                // Fade in/out over 0.15s.
                let a = min(1, e / 0.15, (key.duration - e) / 0.15)
                k = (key.text, max(0, a))
            }
        }
        return State(cursor: positionLocked(t), pressed: t < pressedUntil, ripples: rs, key: k)
    }
}

/// Runs the scripted demo: drives the real UI with synthetic mouse/keyboard events
/// (so the app behaves exactly as it does for a person) and tells the recorder when to start/stop.
@MainActor
final class DemoDirector {
    static var shared: DemoDirector?

    let app: AppModel
    private let overlay = DemoOverlay.shared
    private var recorder: DemoRecorder?
    private var eventNumber = 1000

    init(app: AppModel) { self.app = app }

    private var window: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
    }

    func start() {
        Task { @MainActor in
            do {
                try await run()
            } catch {
                log("autopilot failed: \(error.localizedDescription)")
                await recorder?.stop()
                exit(2)
            }
        }
    }

    private func log(_ s: String) {
        FileHandle.standardError.write("DEMO: \(s)\n".data(using: .utf8)!)
    }

    // MARK: storyboard

    private func run() async throws {
        log("autopilot started")
        // Let the session index, auth check and settings probe settle.
        try await waitUntil("sessions indexed", timeout: 20) {
            self.app.index.sessions.count >= 8 && AuthManager.shared.state == .ready && self.window != nil
        }
        guard let win = app.activeWindow, let w = window else { throw DemoError("no window") }
        placeWindow(w)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        parkRealMouse(w)

        // Opening shot: a finished chat in ledger-api with tool cards and a summary.
        guard let opening = app.index.sessions.first(where: { app.title(for: $0).hasPrefix("Add idempotency keys") }) else {
            throw DemoError("seeded session not found; run scripts/demo/seed.py")
        }
        win.select(opening)
        try await waitUntil("transcript loaded", timeout: 10) { win.selected?.items.isEmpty == false }
        await pause(1.6)

        if let path = Demo.recordPath {
            let r = DemoRecorder(output: URL(fileURLWithPath: path))
            // Window self-capture shows a placeholder where the traffic lights are; hide the real
            // buttons and let the recorder draw them.
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            r.trafficLights = kinds.compactMap { w.standardWindowButton($0) }.map { $0.convert($0.bounds, to: nil) }
            kinds.forEach { w.standardWindowButton($0)?.isHidden = true }
            log("starting recorder")
            try await r.start(window: w)
            log("recording")
            recorder = r
            await pause(0.6)
        }
        let size = w.frame.size
        overlay.show(at: CGPoint(x: size.width * 0.72, y: size.height * 0.42))
        await pause(0.9)
        recorder?.still("01-chat")

        // Open the Edit card to show its diff.
        if let header = toolHeader("Edit") {
            await click(header, duration: 0.9)
            await pause(1.8)
            recorder?.still("02-diff")
        }

        // Project switcher: click, type "aur", Return.
        guard let picker = DemoTargets.shared.frame("projectPicker") else { throw DemoError("project picker not found") }
        await click(CGPoint(x: picker.minX + 70, y: picker.midY), duration: 1.0)
        await pause(1.0)
        recorder?.still("03-project-switcher")
        await type("aur", perChar: 0.16)
        await pause(0.7)
        await key(.return, hud: "↩")
        if !(await settle(0.8) { win.project?.hasSuffix("/aurora-weather") == true }) {
            log("Return in picker didn't switch; switching directly")
            win.switchProject(Demo.home + "/Developer/aurora-weather")
        }
        await pause(1.3)
        recorder?.still("04-project")

        // New session with ⌘N, then type a prompt.
        await key("n", modifiers: .command, hud: "⌘ N")
        if !(await settle(1.5) { win.selected?.title == "New session" }) {
            log("⌘N didn't open a session; opening directly")
            win.newSession()
        }
        await pause(1.0)
        overlay.moveTo(CGPoint(x: size.width * 0.62, y: 170), duration: 0.8)
        await type("Cache the hourly forecast so the app works offline, and add a test for it", perChar: 0.035)
        await pause(0.5)
        guard let session = win.selected else { throw DemoError("no session") }
        await key(.return, hud: "↩")
        if !(await settle(1.5) { session.isRunning }) {
            log("Return didn't send; sending directly")
            let c = win.composer(for: session.id)
            let text = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            c.text = ""
            session.send(text: text.isEmpty ? "Cache the hourly forecast so the app works offline, and add a test for it" : text, attachments: [])
        }
        overlay.moveTo(CGPoint(x: size.width * 0.86, y: size.height * 0.55), duration: 1.2)

        // Streaming: thinking, tools, edits. Wait for the permission card, then allow it.
        try await waitUntil("permission card", timeout: 40) { session.pendingPermission != nil }
        await pause(1.0)
        try await waitUntil("allow button", timeout: 3) { DemoTargets.shared.frame("permissionAllow") != nil }
        recorder?.still("05-permission")
        if let allow = DemoTargets.shared.frame("permissionAllow") {
            await click(CGPoint(x: allow.midX, y: allow.midY), duration: 0.9)
        }
        if session.pendingPermission != nil { session.answerPermission(allow: true) }
        overlay.moveTo(CGPoint(x: size.width * 0.86, y: size.height * 0.5), duration: 1.0)

        // Subagent runs, then the summary streams in.
        try await waitUntil("subagent running", timeout: 30) { session.agents.contains { $0.status == .running } }
        await pause(1.2)
        recorder?.still("06-subagent")
        try await waitUntil("turn finished", timeout: 60) { !session.isRunning }
        // The sidebar swaps the "new" row for the titled, indexed one on the next index poll.
        _ = await settle(6) { self.app.index.sessions.contains { $0.id == session.id } && self.app.aiTitles[session.id] != nil }
        await pause(1.2)
        recorder?.still("07-done")
        log("after turn: indexed=\(app.index.sessions.contains { $0.id == session.id }) running=\(session.isRunning) title=\(session.title) ai=\(app.aiTitles[session.id] ?? "nil")")

        // Agent map popover.
        if let chip = DemoTargets.shared.frame("agentsChip") {
            await click(CGPoint(x: chip.midX, y: chip.midY), duration: 1.0)
            await pause(2.6)
            recorder?.still("08-agents")
            await key(.escape, hud: "esc")
            await pause(0.8)
            // Close the popover if Esc didn't reach it.
            for w in NSApp.windows where w.className.contains("Popover") && w.isVisible { w.orderOut(nil) }
        }

        // Cycle permission mode with ⇧Tab.
        let before = session.permissionMode
        await key(.tab, modifiers: .shift, hud: "⇧ Tab")
        if !(await settle(0.6) { session.permissionMode != before }) {
            let all = PermissionMode.allCases.filter { $0 != .bypassPermissions }
            let i = all.firstIndex(of: session.permissionMode) ?? 0
            session.setPermissionMode(all[(i + 1) % all.count])
        }
        await pause(1.4)
        overlay.hide()
        await pause(1.2)

        await recorder?.stop()
        log("done")
        exit(0)
    }

    // MARK: window

    private func placeWindow(_ w: NSWindow) {
        guard let screen = w.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let width = min(1280, vf.width - 80), height = min(800, vf.height - 60)
        let frame = NSRect(x: vf.midX - width / 2, y: vf.midY - height / 2, width: width, height: height)
        w.setFrame(frame, display: true, animate: false)
    }

    /// Moves the real mouse off the window so it can't trigger hover effects mid-take.
    private func parkRealMouse(_ w: NSWindow) {
        guard let screen = w.screen else { return }
        let f = screen.frame
        CGWarpMouseCursorPosition(CGPoint(x: f.minX + 4, y: 4))
    }

    // MARK: input

    private func pause(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
    }

    private func waitUntil(_ what: String, timeout: Double, _ cond: @escaping () -> Bool) async throws {
        if !what.isEmpty { log("waiting: \(what)") }
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > deadline { throw DemoError("timed out waiting for \(what)") }
            await pause(0.05)
        }
    }

    /// Waits up to `timeout` for `cond`; returns whether it became true.
    private func settle(_ timeout: Double, _ cond: @escaping () -> Bool) async -> Bool {
        (try? await waitUntil("", timeout: timeout, cond)) != nil
    }

    private func toolHeader(_ name: String) -> CGPoint? {
        guard let root = window?.contentView else { return nil }
        var found: NSView?
        func walk(_ v: NSView) {
            if found != nil { return }
            if let id = v.identifier?.rawValue, id.hasPrefix("tool-header:\(name):") {
                let r = v.convert(v.bounds, to: nil)
                if let content = window?.contentView, content.bounds.intersects(content.convert(r, from: nil)), r.minY > 120 { found = v; return }
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        guard let v = found else { return nil }
        let r = v.convert(v.bounds, to: nil)
        return CGPoint(x: r.minX + min(160, r.width * 0.3), y: r.midY)
    }

    private func click(_ p: CGPoint, duration: Double) async {
        overlay.moveTo(p, duration: duration)
        await pause(duration + 0.12)
        overlay.click(at: p)
        post(mouse: .leftMouseDown, at: p)
        await pause(0.08)
        post(mouse: .leftMouseUp, at: p)
        await pause(0.15)
    }

    private func post(mouse type: NSEvent.EventType, at p: CGPoint) {
        guard let w = window else { return }
        eventNumber += 1
        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: w.windowNumber, context: nil, eventNumber: eventNumber,
                                      clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    /// Types into whatever text view has focus, one character at a time.
    private func type(_ text: String, perChar: Double) async {
        for ch in text {
            if let tv = window?.firstResponder as? NSTextView {
                tv.insertText(String(ch), replacementRange: tv.selectedRange())
            }
            // Slightly uneven rhythm reads as human typing.
            let jitter = Double((ch.unicodeScalars.first?.value ?? 0) % 5) * 0.012
            await pause(perChar + (ch == " " ? 0.03 : 0) + jitter)
        }
    }

    enum SpecialKey { case `return`, tab, escape
        var code: UInt16 { switch self { case .return: 36; case .tab: 48; case .escape: 53 } }
        var chars: String { switch self { case .return: "\r"; case .tab: "\t"; case .escape: "\u{1b}" } }
    }

    private func key(_ k: SpecialKey, modifiers: NSEvent.ModifierFlags = [], hud: String) async {
        overlay.showKey(hud)
        await pause(0.18)
        postKey(chars: k.chars, code: k.code, modifiers: modifiers)
        await pause(0.1)
    }

    private func key(_ ch: String, modifiers: NSEvent.ModifierFlags, hud: String) async {
        let codes: [String: UInt16] = ["n": 45, "k": 40]
        overlay.showKey(hud)
        await pause(0.18)
        postKey(chars: ch, code: codes[ch] ?? 0, modifiers: modifiers)
        await pause(0.1)
    }

    private func postKey(chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let w = window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }
}

struct DemoError: LocalizedError {
    let msg: String
    init(_ m: String) { msg = m }
    var errorDescription: String? { msg }
}
