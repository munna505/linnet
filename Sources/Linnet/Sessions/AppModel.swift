import Foundation
import AppKit
import Observation
import UserNotifications

/// Shared across all windows: session index, running sessions, composers, recent projects.
@Observable
final class AppModel {
    let index = SessionIndex()
    var open: [String: LiveSession] = [:]
    var fontTick = 0
    /// The window that last had key focus; menu commands and ⌘V target it.
    @ObservationIgnored weak var activeWindow: WindowModel?
    /// Opens a window for a project folder (nil = all projects). Set by the first window that appears.
    @ObservationIgnored var openWindow: ((String?) -> Void)?
    @ObservationIgnored private var composers: [String: ComposerState] = [:]

    func composer(for id: String) -> ComposerState {
        if let c = composers[id] { return c }
        let c = ComposerState()
        composers[id] = c
        return c
    }

    var lastFolder: String {
        get { UserDefaults.standard.string(forKey: "lastFolder") ?? NSHomeDirectory() + "/claude" }
        set { UserDefaults.standard.set(newValue, forKey: "lastFolder") }
    }

    // MARK: Projects / windows

    /// Most recent first: folders opened in this app, then any other project that has sessions.
    var recentProjects: [String] {
        var seen = Set<String>(), out: [String] = []
        let opened = UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []
        let fromSessions = index.sessions.map(\.cwd)
        // Interleave by recency: a project's last session time vs. when it was opened is unknown,
        // so explicitly opened folders lead, then session folders in modified order.
        for p in opened + fromSessions where !seen.contains(p) && FileManager.default.fileExists(atPath: p) {
            seen.insert(p); out.append(p)
        }
        return out
    }

    func noteOpened(_ folder: String) {
        var list = UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []
        list.removeAll { $0 == folder }
        list.insert(folder, at: 0)
        UserDefaults.standard.set(Array(list.prefix(20)), forKey: "recentProjects")
        lastFolder = folder
    }

    func clearRecent() { UserDefaults.standard.removeObject(forKey: "recentProjects") }

    func openProject(_ folder: String) {
        noteOpened(folder)
        openWindow?(folder)
    }

    func newWindow() { openWindow?(nil) }

    func pickFolderAndOpen() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: lastFolder)
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url { openProject(url.path) }
    }

    // MARK: Sessions

    func liveSession(for meta: SessionMeta) -> LiveSession {
        if let s = open[meta.id] { return s }
        let s = LiveSession(id: meta.id, cwd: meta.cwd, title: meta.title, existsOnDisk: true)
        wire(s)
        s.loadHistory(from: meta.url)
        open[meta.id] = s
        return s
    }

    func createSession(cwd: String) -> LiveSession {
        let s = LiveSession(id: UUID().uuidString.lowercased(), cwd: cwd, title: "New session", existsOnDisk: false)
        s.historyLoaded = true
        wire(s)
        open[s.id] = s
        return s
    }

    func close(_ id: String) {
        open[id]?.shutdown()
        open[id] = nil
    }

    func shutdownAll() { open.values.forEach { $0.shutdown() } }

    private func wire(_ s: LiveSession) {
        s.onTurnFinished = { [weak self] session in
            guard let self else { return }
            if !NSApp.isActive || self.activeWindow?.selectedID != session.id {
                NSApp.requestUserAttention(.informationalRequest)
                Notifier.post(title: "Claude finished", body: session.title)
            }
        }
    }
}

/// Per-window state. `project` nil means the window shows every project.
@Observable
final class WindowModel {
    let app: AppModel
    let project: String?
    var selectedID: String?
    var sidebarVisible = true

    init(app: AppModel, project: String?) {
        self.app = app
        self.project = project
    }

    var title: String { project.map { ($0 as NSString).lastPathComponent } ?? "Claude" }
    var selected: LiveSession? { selectedID.flatMap { app.open[$0] } }
    var composer: ComposerState? { selectedID.map { app.composer(for: $0) } }
    func composer(for id: String) -> ComposerState { app.composer(for: id) }

    func belongs(_ cwd: String) -> Bool { project == nil || cwd == project }

    func select(_ meta: SessionMeta) {
        _ = app.liveSession(for: meta)
        selectedID = meta.id
    }

    func newSession(in folder: String? = nil) {
        let cwd = folder ?? project ?? selected?.cwd ?? app.lastFolder
        if let project, cwd != project { app.openProject(cwd); return }
        app.lastFolder = cwd
        selectedID = app.createSession(cwd: cwd).id
    }

    func close(_ id: String) {
        app.close(id)
        if selectedID == id { selectedID = nil }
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
