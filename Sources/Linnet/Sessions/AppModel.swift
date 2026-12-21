import Foundation
import AppKit
import Observation
import UserNotifications

/// Shared across all windows: session index, running sessions, composers, recent projects.
@Observable
final class AppModel {
    let index = SessionIndex()
    var open: [String: LiveSession] = [:]
    private var openedProjects: [String] = UserDefaults.standard.stringArray(forKey: "recentProjects") ?? []
    /// The window that last had key focus; menu commands and ⌘V target it.
    @ObservationIgnored weak var activeWindow: WindowModel?
    /// Opens a window for a project folder (nil = all projects). Set by the first window that appears.
    @ObservationIgnored var openWindow: ((String?) -> Void)?
    @ObservationIgnored private var composers: [String: ComposerState] = [:]
    @ObservationIgnored private var windows: [ObjectIdentifier: () -> WindowModel?] = [:]
    @ObservationIgnored private var pathExistsCache: [String: (checked: Date, exists: Bool)] = [:]

    func registerWindow(_ win: WindowModel) {
        let key = ObjectIdentifier(win)
        windows[key] = { [weak win] in win }
    }

    func unregisterWindow(_ win: WindowModel) {
        windows.removeValue(forKey: ObjectIdentifier(win))
        if activeWindow === win {
            activeWindow = windows.values.compactMap { $0() }.first
        }
    }

    /// Whether some other window already shows this folder.
    func isShown(_ folder: String?, besides win: WindowModel) -> Bool {
        windows.values.contains { w in w().map { $0 !== win && $0.project == folder } ?? false }
    }

    private func pathExists(_ path: String) -> Bool {
        let now = Date()
        if let c = pathExistsCache[path], now.timeIntervalSince(c.checked) < 60 {
            return c.exists
        }
        let ok = FileManager.default.fileExists(atPath: path)
        pathExistsCache[path] = (now, ok)
        return ok
    }

    func composer(for id: String) -> ComposerState {
        if let c = composers[id] { return c }
        let c = ComposerState()
        composers[id] = c
        return c
    }

    static func fallbackFolder() -> String {
        let fm = FileManager.default
        if let configured = UserDefaults.standard.string(forKey: "defaultFolder"),
           !configured.isEmpty, fm.fileExists(atPath: configured) {
            return configured
        }
        let personal = NSHomeDirectory() + "/claude"
        if fm.fileExists(atPath: personal) { return personal }
        return NSHomeDirectory()
    }

    var lastFolder: String {
        get { UserDefaults.standard.string(forKey: "lastFolder") ?? Self.fallbackFolder() }
        set { UserDefaults.standard.set(newValue, forKey: "lastFolder") }
    }

    // MARK: Projects / windows

    /// Most recent first: folders opened in this app, then any other project that has sessions.
    var recentProjects: [String] {
        var seen = Set<String>(), out: [String] = []
        let fromSessions = index.sessions.map(\.cwd).filter { !Self.isThrowawayFolder($0) }
        // Interleave by recency: a project's last session time vs. when it was opened is unknown,
        // so explicitly opened folders lead, then session folders in modified order.
        for p in openedProjects + fromSessions where !seen.contains(p) && !hiddenProjects.contains(p) && pathExists(p) {
            seen.insert(p); out.append(p)
        }
        return out
    }

    /// Folders other apps create for one-off sessions (the Claude desktop app's per-chat scratch
    /// workspaces, Claude Code temp scratchpads). Their sessions still exist; they just aren't
    /// projects worth listing. Opening one explicitly still works.
    private static let throwawayPrefixes = [
        NSHomeDirectory() + "/Library/Application Support/Claude/scratch-workspaces/",
        "/private/tmp/claude-",
        "/tmp/claude-",
    ]

    static func isThrowawayFolder(_ path: String) -> Bool {
        throwawayPrefixes.contains { path.hasPrefix($0) }
    }

    func noteOpened(_ folder: String) {
        var list = openedProjects
        list.removeAll { $0 == folder }
        list.insert(folder, at: 0)
        list = Array(list.prefix(50))
        openedProjects = list
        UserDefaults.standard.set(list, forKey: "recentProjects")
        lastFolder = folder
    }

    /// Projects removed from the switcher. Nothing on disk is touched; explicitly opening the
    /// folder again (folder picker, Open Recent, Dock, drag-and-drop) brings it back.
    var hiddenProjects: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenProjects") ?? [])

    func hideProject(_ folder: String) {
        hiddenProjects.insert(folder)
        UserDefaults.standard.set(Array(hiddenProjects), forKey: "hiddenProjects")
    }

    func unhideProject(_ folder: String) {
        guard hiddenProjects.remove(folder) != nil else { return }
        UserDefaults.standard.set(Array(hiddenProjects), forKey: "hiddenProjects")
    }

    func clearRecent() {
        openedProjects = []
        UserDefaults.standard.removeObject(forKey: "recentProjects")
    }

    func openProject(_ folder: String) {
        unhideProject(folder)
        noteOpened(folder)
        openWindow?(folder)
    }

    func newWindow() { openWindow?(nil) }

    func pickFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: lastFolder)
        panel.prompt = "Open"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func pickFolderAndOpen() {
        if let path = pickFolder() { openProject(path) }
    }

    // MARK: Sessions

    func liveSession(for meta: SessionMeta) -> LiveSession {
        if let s = open[meta.id] {
            s.lastAccessed = Date()
            return s
        }
        let s = LiveSession(id: meta.id, cwd: meta.cwd, title: title(for: meta), existsOnDisk: true)
        wire(s)
        s.loadHistory(from: meta.url)
        open[meta.id] = s
        trimIdleSessions(keeping: meta.id)
        return s
    }

    func createSession(cwd: String) -> LiveSession {
        let s = LiveSession(id: UUID().uuidString.lowercased(), cwd: cwd, title: "New session", existsOnDisk: false)
        s.historyLoaded = true
        wire(s)
        open[s.id] = s
        trimIdleSessions(keeping: s.id)
        return s
    }

    private func trimIdleSessions(keeping keepID: String, maxIdle: Int = 6) {
        let visibleIDs = Set(windows.values.compactMap { $0()?.selectedID })
        let idle = open.values
            .filter { $0.id != keepID && !visibleIDs.contains($0.id) && !$0.hasLiveProcess }
            .sorted { $0.lastAccessed < $1.lastAccessed }
        let excess = idle.count - maxIdle
        guard excess > 0 else { return }
        for s in idle.prefix(excess) {
            open[s.id] = nil
            if let c = composers[s.id], c.text.isEmpty && c.attachments.isEmpty {
                composers[s.id] = nil
            }
        }
    }

    func close(_ id: String) {
        open[id]?.shutdown()
        open[id] = nil
        if let c = composers[id], c.text.isEmpty && c.attachments.isEmpty {
            composers[id] = nil
        }
    }

    // MARK: Titles

    /// Short AI titles, generated once per chat after its first reply. Kept in app settings, not the CLI's files.
    var aiTitles: [String: String] = UserDefaults.standard.dictionary(forKey: "aiTitles") as? [String: String] ?? [:]
    @ObservationIgnored private var titling: Set<String> = []

    func title(for meta: SessionMeta) -> String {
        if meta.hasCustomTitle { return meta.title }
        return aiTitles[meta.id] ?? open[meta.id]?.title ?? meta.title
    }

    private func ensureTitle(_ s: LiveSession) {
        let autoTitle = UserDefaults.standard.object(forKey: "autoTitleSessions") as? Bool ?? true
        guard autoTitle else { return }
        let sid = s.id
        guard aiTitles[sid] == nil, !titling.contains(sid),
              index.sessions.first(where: { $0.id == sid })?.hasCustomTitle != true else { return }
        var user: String?, reply: String?
        for item in s.items {
            switch item.kind {
            case .user(let t, _) where user == nil && !t.isEmpty: user = t
            case .text(let t) where user != nil && reply == nil: reply = t
            default: break
            }
            if reply != nil { break }
        }
        guard let user else { return }
        titling.insert(sid)
        Titler.generate(user: user, reply: reply ?? "") { [weak self, weak s] t in
            DispatchQueue.main.async {
                guard let self else { return }
                self.titling.remove(sid)
                guard let t, let s else { return }
                self.aiTitles[sid] = t
                UserDefaults.standard.set(self.aiTitles, forKey: "aiTitles")
                s.title = t
            }
        }
    }

    /// Archived sessions are hidden from the sidebar; their files stay on disk.
    var archived: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "archivedSessions") ?? [])

    func archive(_ id: String) {
        close(id)
        composers[id] = nil
        archived.insert(id)
        saveArchived()
    }

    func unarchive(_ id: String) {
        archived.remove(id)
        saveArchived()
    }

    /// Permanently removes the session's transcript plus the CLI's per-session folders
    /// (subagents/tool results beside the transcript, file-history, session-env).
    func deletePermanently(_ meta: SessionMeta) {
        close(meta.id)
        composers[meta.id] = nil
        let id = meta.id
        let fm = FileManager.default
        try? fm.removeItem(at: meta.url)
        // Guard so a malformed id can never resolve to a parent folder.
        if !id.isEmpty, !id.contains("/"), !id.contains("..") {
            let claude = Paths.claudeDir
            for dir in [meta.url.deletingLastPathComponent().appendingPathComponent(id),
                        claude.appendingPathComponent("file-history/\(id)"),
                        claude.appendingPathComponent("session-env/\(id)")] {
                try? fm.removeItem(at: dir)
            }
        }
        index.sessions.removeAll { $0.id == meta.id }
        aiTitles[meta.id] = nil
        UserDefaults.standard.set(aiTitles, forKey: "aiTitles")
        archived.remove(meta.id)
        saveArchived()
    }

    private func saveArchived() {
        UserDefaults.standard.set(Array(archived), forKey: "archivedSessions")
    }

    func shutdownAll() {
        open.values.forEach { $0.shutdown() }
        ProcessRegistry.shared.terminateAll()
    }

    private func wire(_ s: LiveSession) {
        s.onTurnFinished = { [weak self] session in
            guard let self else { return }
            self.ensureTitle(session)
            let notify = UserDefaults.standard.object(forKey: "notifyOnFinish") as? Bool ?? true
            if notify, session.queued.isEmpty, (!NSApp.isActive || self.activeWindow?.selectedID != session.id) {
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
    var project: String?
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

    func switchProject(_ folder: String) {
        guard project != folder else { return }
        project = folder
        selectedID = nil
        app.noteOpened(folder)
    }

    func pickFolderAndSwitch() {
        guard let path = app.pickFolder() else { return }
        app.unhideProject(path)
        switchProject(path)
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

    func archive(_ id: String) {
        app.archive(id)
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
