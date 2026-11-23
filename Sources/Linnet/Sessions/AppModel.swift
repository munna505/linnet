import Foundation
import AppKit
import Observation
import UserNotifications

@Observable
final class AppModel {
    let index = SessionIndex()
    var open: [String: LiveSession] = [:]
    var selectedID: String?

    var selected: LiveSession? { selectedID.flatMap { open[$0] } }
    var fontTick = 0
    @ObservationIgnored private var composers: [String: ComposerState] = [:]

    func composer(for id: String) -> ComposerState {
        if let c = composers[id] { return c }
        let c = ComposerState()
        composers[id] = c
        return c
    }
    /// Composer of the visible session (for ⌘V image paste).
    var composer: ComposerState? { selectedID.map { composer(for: $0) } }

    var lastFolder: String {
        get { UserDefaults.standard.string(forKey: "lastFolder") ?? NSHomeDirectory() + "/claude" }
        set { UserDefaults.standard.set(newValue, forKey: "lastFolder") }
    }

    func select(_ meta: SessionMeta) {
        if open[meta.id] == nil {
            let s = LiveSession(id: meta.id, cwd: meta.cwd, title: meta.title, existsOnDisk: true)
            wire(s)
            s.loadHistory(from: meta.url)
            open[meta.id] = s
        }
        selectedID = meta.id
    }

    func newSession(in folder: String? = nil) {
        let cwd = folder ?? selected?.cwd ?? lastFolder
        lastFolder = cwd
        let s = LiveSession(id: UUID().uuidString.lowercased(), cwd: cwd, title: "New session", existsOnDisk: false)
        s.historyLoaded = true
        wire(s)
        open[s.id] = s
        selectedID = s.id
    }

    func newSessionPickingFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: lastFolder)
        panel.prompt = "Start session here"
        if panel.runModal() == .OK, let url = panel.url { newSession(in: url.path) }
    }

    func close(_ id: String) {
        open[id]?.shutdown()
        open[id] = nil
        if selectedID == id { selectedID = nil }
    }

    func shutdownAll() { open.values.forEach { $0.shutdown() } }

    private func wire(_ s: LiveSession) {
        s.onTurnFinished = { [weak self] session in
            guard let self else { return }
            if !NSApp.isActive || self.selectedID != session.id {
                NSApp.requestUserAttention(.informationalRequest)
                Notifier.post(title: "Claude finished", body: session.title)
            }
        }
    }
}

enum Notifier {
    static func post(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
