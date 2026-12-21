import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct LinnetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var app = AppModel()
    // Demo setup must run before ThemeSettings/AppModel read UserDefaults. This property is
    // initialized eagerly (unlike @State, whose initial value SwiftUI creates lazily).
    @Bindable private var theme: ThemeSettings = { Demo.prepare(); return ThemeSettings.shared }()

    init() {
        Demo.prepare()
        SelfTest.runIfRequested()
        ThemeSettings.shared.applyAppearance()
        AuthManager.shared.check(reprobeSettings: true)
    }

    var body: some Scene {
        // One window per project folder (nil = all projects). Opening a folder that already
        // has a window brings that window to the front instead of making a second one.
        WindowGroup("Claude", id: "main", for: String.self) { $project in
            ProjectWindow(app: app, project: $project)
                .onAppear {
                    delegate.app = app
                    ThemeSettings.shared.applyAppearance()
                }
                .preferredColorScheme(theme.appearance.colorScheme)
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { AppCommands(app: app, bump: bump, resetSize: resetSize) }

        Settings {
            SettingsView()
        }
    }

    private func bump(_ d: Double) {
        ThemeSettings.shared.baseSize += d
    }

    private func resetSize() {
        ThemeSettings.shared.baseSize = ThemeSettings.defaultSize
    }
}

struct AppCommands: Commands {
    let app: AppModel
    let bump: (Double) -> Void
    let resetSize: () -> Void
    private var win: WindowModel? { app.activeWindow }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { win?.newSession() }.keyboardShortcut("n")
            Button("New Window") { app.newWindow() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Open Folder…") { app.pickFolderAndOpen() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(app.recentProjects.prefix(15), id: \.self) { p in
                    Button(Paths.display(p)) { app.openProject(p) }
                }
                Divider()
                Button("Clear Recent") { app.clearRecent() }
            }
            Divider()
        }
        CommandMenu("Session") {
            Button("Interrupt") { win?.selected?.interrupt() }.keyboardShortcut(".", modifiers: .command)
            Divider()
            ForEach(ModelOption.all) { m in
                Button("Use \(m.label)") { win?.selected?.setModel(m.id) }
            }
            Divider()
            Button("Cycle Permission Mode") {
                guard let s = win?.selected else { return }
                let all = PermissionMode.allCases.filter { $0 != .bypassPermissions }
                let i = all.firstIndex(of: s.permissionMode) ?? 0
                s.setPermissionMode(all[(i + 1) % all.count])
            }.keyboardShortcut(.tab, modifiers: .shift)
            Divider()
            Button("Close Session") { if let w = win, let id = w.selectedID { w.close(id) } }.keyboardShortcut("w", modifiers: [.command, .shift])
        }
        CommandGroup(after: .toolbar) {
            Button("Toggle Sidebar") { win?.sidebarVisible.toggle() }.keyboardShortcut("s", modifiers: [.command, .option])
            Divider()
            Menu("Appearance") {
                ForEach(AppAppearance.allCases) { mode in
                    Button {
                        ThemeSettings.shared.appearance = mode
                    } label: {
                        if ThemeSettings.shared.appearance == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }
            }
            Button("Bigger Text") { bump(1) }.keyboardShortcut("+")
            Button("Smaller Text") { bump(-1) }.keyboardShortcut("-")
            Button("Actual Size") { resetSize() }.keyboardShortcut("0")
        }
    }
}

/// Owns the per-window model and wires the window into the shared app.
struct ProjectWindow: View {
    let app: AppModel
    /// The value SwiftUI identifies this window by when deciding whether a folder is already open.
    @Binding var project: String?
    @State private var model: WindowModel?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.controlActiveState) private var active

    var body: some View {
        Group {
            if let model { RootView(app: app, win: model).navigationTitle(model.title) }
            else { Theme.bg }
        }
        .onAppear {
            if model == nil {
                // Every window is scoped to one folder: a window opened without one (first launch,
                // New Window) uses the last folder, falling back to default/home if gone.
                let fm = FileManager.default
                let folder = project ?? (fm.fileExists(atPath: app.lastFolder) ? app.lastFolder : AppModel.fallbackFolder())
                let m = WindowModel(app: app, project: folder)
                model = m
                app.registerWindow(m)
                if project != nil || fm.fileExists(atPath: folder) { app.noteOpened(folder) }
            }
            if let project { app.noteOpened(project) }
            app.openWindow = { [openWindow] folder in
                if let folder { openWindow(value: folder) } else { openWindow(id: "main") }
            }
            app.activeWindow = model
            Demo.windowAppeared(app: app)
        }
        .onDisappear { if let model { app.unregisterWindow(model) } }
        // Keep that value on the folder actually shown. Otherwise, after switching folders in place, opening
        // the original folder again just brought this window forward, showing the other one.
        .onChange(of: model?.project) { _, now in
            guard let model, project != now else { return }
            project = app.isShown(now, besides: model) ? nil : now
        }
        .onChange(of: active, initial: true) { _, a in if a == .key, let model { app.activeWindow = model } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var app: AppModel? {
        didSet {
            FileLink.currentFolder = { [weak app] in app?.activeWindow?.selected?.cwd }
            flushPending()
        }
    }
    private var pasteMonitor: Any?
    private var pendingFolders: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // ⌘V with an image on the clipboard attaches it instead of pasting into the text box.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if self?.redirectToComposer(e) == true { return nil }
            guard e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  e.charactersIgnoringModifiers == "v",
                  let composer = self?.app?.activeWindow?.composer else { return e }
            let pb = NSPasteboard.general
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL], !urls.isEmpty {
                composer.add(urls: urls); return nil
            }
            if pb.string(forType: .string) == nil, let imgs = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], !imgs.isEmpty {
                composer.add(images: imgs); return nil
            }
            return e
        }
    }

    /// Clicking a message to select text takes focus from the composer. Esc still has to interrupt then, and
    /// typing or pasting should land in the composer. Returns true when the event was fully handled.
    private func redirectToComposer(_ e: NSEvent) -> Bool {
        guard let w = e.window, w === NSApp.mainWindow, Lightbox.shared.image == nil,
              let session = app?.activeWindow?.selected, let focus = w.firstResponder,
              focus === w || focus is NSTableView || (focus as? NSTextView)?.isEditable == false else { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if e.keyCode == 53, mods.isEmpty {
            guard session.isRunning else { return false }
            session.interrupt()
            return true
        }
        let typed = mods.isEmpty && e.charactersIgnoringModifiers?.unicodeScalars.first.map {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
                && !(0xF700...0xF8FF).contains($0.value)   // arrows, function keys
        } == true
        let paste = mods == .command && e.charactersIgnoringModifiers == "v"
        if typed || paste, let input = Self.editor(in: w.contentView) { w.makeFirstResponder(input) }
        return false   // the event continues to whatever now has focus
    }

    /// The composer's text view: the only editable multi-line one (text fields use a field editor).
    private static func editor(in v: NSView?) -> NSTextView? {
        guard let v else { return nil }
        if let t = v as? NSTextView, t.isEditable, !t.isFieldEditor { return t }
        for c in v.subviews { if let t = editor(in: c) { return t } }
        return nil
    }

    /// Right-click on the Dock icon: new window, open folder, recent projects.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "New Window", action: #selector(dockNewWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Folder…", action: #selector(dockOpenFolder), keyEquivalent: "").target = self
        if let recent = app?.recentProjects.prefix(12), !recent.isEmpty {
            menu.addItem(.separator())
            for p in recent {
                let item = NSMenuItem(title: (p as NSString).lastPathComponent, action: #selector(dockOpenProject(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p
                item.toolTip = p
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func dockNewWindow() { NSApp.activate(ignoringOtherApps: true); app?.newWindow() }
    @objc private func dockOpenFolder() { NSApp.activate(ignoringOtherApps: true); app?.pickFolderAndOpen() }
    @objc private func dockOpenProject(_ item: NSMenuItem) {
        guard let p = item.representedObject as? String else { return }
        NSApp.activate(ignoringOtherApps: true)
        app?.openProject(p)
    }

    /// Folders dropped on the Dock icon or passed via `open -a "Linnet" <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        let dirs = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.map(\.path)
        pendingFolders += dirs
        flushPending()
    }

    private func flushPending() {
        guard let app, app.openWindow != nil, !pendingFolders.isEmpty else {
            if !pendingFolders.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.flushPending() } }
            return
        }
        let dirs = pendingFolders; pendingFolders = []
        NSApp.activate(ignoringOtherApps: true)
        dirs.forEach { app.openProject($0) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { app?.shutdownAll() }
}

struct RootView: View {
    let app: AppModel
    @Bindable var win: WindowModel
    @Bindable private var auth = AuthManager.shared
    @State private var dropping = false
    @State private var titlebarHeight: CGFloat = 38
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = 300

    var body: some View {
        // VS Code-style: one full-width title bar, then sidebar | divider | chat below it.
        // Content lays out below the titlebar safe area; the bar is drawn *over* the full width on top,
        // so nothing underneath (backgrounds that extend into safe areas, the divider) can show through.
        ZStack {
            if auth.state == .needsLogin || auth.state == .cliMissing {
                AuthGateView(auth: auth)
                    .transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    if win.sidebarVisible {
                        Sidebar(win: win)
                            .frame(width: sidebarWidth)
                            .transition(.move(edge: .leading))
                        SidebarDivider(width: $sidebarWidth)
                    }
                    detail
                }
            }
        }
        .overlay(alignment: .top) {
            TitleBar(win: win, height: titlebarHeight)
                .ignoresSafeArea(.container, edges: .top)
        }
        .animation(.easeOut(duration: 0.2), value: win.sidebarVisible)
        .animation(.easeOut(duration: 0.18), value: auth.state)
        .background(WindowChrome(titlebarHeight: $titlebarHeight))
        .onAppear {
            if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_LIGHTBOX"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Lightbox.shared.show(NSApp.applicationIconImage) }
            }
            if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_SESSION"] == "new" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { win.newSession() }
            } else if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_SESSION"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let want = ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_SESSION"] ?? ""
                    if let m = app.index.sessions.first(where: { $0.id == want }) ?? app.index.sessions.first(where: { win.belongs($0.cwd) }) { win.select(m) }
                }
            }
        }
        .background(Theme.bg)
        .tint(Theme.accent)
    }

    private var detail: some View {
            ZStack {
                Theme.bg
                if let s = win.selected {
                    // No .id(s.id) here: the header, background and composer are chrome that should
                    // stay put when switching sessions. Only the transcript is rebuilt (see SessionView).
                    SessionView(session: s, composer: win.composer(for: s.id))
                } else {
                    Welcome(win: win)
                }
                if dropping {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .foregroundStyle(Theme.accent)
                        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.accent.opacity(0.06)))
                        .overlay {
                            VStack(spacing: 10) {
                                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34))
                                Text("Drop images to attach").font(Theme.font(Theme.baseSize))
                            }
                            .foregroundStyle(Theme.accent)
                        }
                        .padding(14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: dropping)
            .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
                handleDrop(providers); return true
            }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        if win.selected == nil { win.newSession() }
        guard let id = win.selectedID else { return }
        let composer = win.composer(for: id)
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.global(qos: .userInitiated).async {
                        let attachment = Attachment.from(fileURL: url)
                        DispatchQueue.main.async {
                            if let a = attachment {
                                composer.attachments.append(a)
                            } else {
                                // Non-image file: insert its path, like the terminal does.
                                composer.text += (composer.text.isEmpty ? "" : " ") + url.path
                            }
                        }
                    }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { img, _ in
                    guard let img = img as? NSImage else { return }
                    DispatchQueue.global(qos: .userInitiated).async {
                        let a = Attachment.from(image: img)
                        DispatchQueue.main.async {
                            if let a { composer.attachments.append(a) }
                        }
                    }
                }
            }
        }
    }
}

struct SessionView: View {
    @Bindable var session: LiveSession
    let composer: ComposerState

    var body: some View {
        VStack(spacing: 0) {
            Header(session: session)
            // A fresh scroll view per session: reusing one across sessions carried the old
            // offset over and animated it into place, which looked like shaking.
            TranscriptView(session: session).id(session.id)
            Composer(session: session, state: composer)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .padding(.top, 6)
                .frame(maxWidth: 920)
        }
        .background(Theme.bg, ignoresSafeAreaEdges: [])
        .overlay { LightboxView() }
        .overlay(alignment: .bottom) {
            // Debug: popovers don't show up in LINNET_SNAPSHOT renders, so draw the agent map inline.
            if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_AGENTMAP"] != nil, !session.agents.isEmpty {
                AgentMap(session: session).frame(width: 460)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border))
                    .padding(.bottom, 130)
            }
        }
    }
}

struct Header: View {
    let session: LiveSession
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(Theme.bold(Theme.baseSize - 1))
                    .foregroundStyle(Theme.textStrong)
                    .lineLimit(1)
                Text(Paths.display(session.cwd))
                    .font(Theme.font(Theme.baseSize - 4))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd)) } label: {
                Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Theme.dim).padding(6).hoverHighlight(radius: 6)
            }
            .buttonStyle(.plain).help("Open folder")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border.opacity(0.6)).frame(height: 1) }
    }
}

struct Welcome: View {
    let win: WindowModel
    var body: some View {
        VStack(spacing: 18) {
            LinnetSpinner(size: 56)
            Text(win.title).font(Theme.bold(28)).foregroundStyle(Theme.textStrong)
            Text("Pick a session on the left, or start a new one.")
                .font(Theme.font(Theme.baseSize)).foregroundStyle(Theme.dim)
            HStack(spacing: 12) {
                Button { win.newSession() } label: {
                    Text("New session  ⌘N").font(Theme.bold(Theme.baseSize - 1))
                        .foregroundStyle(Theme.onAccent)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2], startPoint: .leading, endPoint: .trailing)))
                }
                .buttonStyle(.plain)
                Button { win.app.pickFolderAndOpen() } label: {
                    Text("Open folder…  ⌘O").font(Theme.font(Theme.baseSize - 1))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(Capsule().fill(Theme.surface2))
                        .overlay(Capsule().stroke(Theme.border))
                }
                .buttonStyle(.plain)
            }
            Text(Paths.display(win.project ?? win.app.lastFolder))
                .font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
        }
    }
}


// MARK: - Title bar

/// Configures the window (compact titlebar so the traffic lights sit in a ~38pt strip) and reports
/// the titlebar height so the SwiftUI bar matches it exactly.
struct WindowChrome: NSViewRepresentable {
    @Binding var titlebarHeight: CGFloat
    func makeNSView(context: Context) -> ChromeHookView {
        let v = ChromeHookView()
        v.onHeight = { h in DispatchQueue.main.async { if abs(titlebarHeight - h) > 0.5 { titlebarHeight = h } } }
        return v
    }
    func updateNSView(_ v: ChromeHookView, context: Context) {}
}

final class ChromeHookView: NSView {
    var onHeight: ((CGFloat) -> Void)?
    private var observer: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { return }
        if w.toolbar == nil {
            let tb = NSToolbar(identifier: "main")
            w.toolbar = tb
        }
        w.toolbarStyle = .unifiedCompact
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        report()
        if let out = ProcessInfo.processInfo.environment["LINNET_SNAPSHOT"] {
            // Debug: dump the titlebar state and a rendering of the whole window after launch settles.
            for t in [1.0, 4.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak w] in
                    guard let w, let frame = w.contentView?.superview else { return }
                    let h = w.frame.height - w.contentLayoutRect.height
                    FileHandle.standardError.write("SNAP t=\(t) style=\(w.toolbarStyle.rawValue) toolbar=\(w.toolbar != nil) titlebarH=\(h)\n".data(using: .utf8)!)
                    if t == 4.0, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                        frame.cacheDisplay(in: frame.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                        exit(0)
                    }
                }
            }
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { [weak self] _ in self?.report() }
    }

    private func report() {
        guard let w = window else { return }
        let h = w.frame.height - w.contentLayoutRect.height
        if h > 0 { onHeight?(h) }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
}

struct TitleBar: View {
    @Bindable var win: WindowModel
    let height: CGFloat
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ZStack {
            // Folder name, centered on the full window width.
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 12)).foregroundStyle(Theme.accent)
                Text(win.title).font(Theme.bold(Theme.baseSize - 2)).foregroundStyle(Theme.text)
            }
            .help(win.project ?? "")
            HStack {
                // Room for the traffic-light buttons, then the sidebar toggle (where VS Code puts it).
                Color.clear.frame(width: 76)
                Button { win.sidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13))
                        .foregroundStyle(win.sidebarVisible ? Theme.text : Theme.dim)
                        .padding(5)
                        .hoverHighlight(radius: 5)
                }
                .buttonStyle(.plain)
                .help("Toggle sidebar (⌥⌘S)")
                Spacer()
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                        .padding(5)
                        .hoverHighlight(radius: 5)
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
                .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Theme.titlebar)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.titlebarBorder).frame(height: 1) }
    }
}

/// 1pt line with a wider invisible grab area for resizing the sidebar.
struct SidebarDivider: View {
    @Binding var width: Double
    @State private var start: Double?

    var body: some View {
        Rectangle().fill(Theme.titlebarBorder).frame(width: 1)
            .overlay {
                CursorArea(cursor: .resizeLeftRight)
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    // Global space: the divider moves with the drag, so local translations feed back and jitter.
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            if start == nil { start = width }
                            width = min(420, max(240, (start ?? width) + g.translation.width))
                        }
                        .onEnded { _ in start = nil })
            }
            .zIndex(1)
    }
}

/// Safe AppKit cursor rect wrapper (avoids unbalanced `NSCursor.push/pop` on SwiftUI `.onHover`).
struct CursorArea: NSViewRepresentable {
    let cursor: NSCursor
    func makeNSView(context: Context) -> CursorNSView { CursorNSView(cursor: cursor) }
    func updateNSView(_ v: CursorNSView, context: Context) { v.cursor = cursor; v.window?.invalidateCursorRects(for: v) }
    final class CursorNSView: NSView {
        var cursor: NSCursor
        init(cursor: NSCursor) { self.cursor = cursor; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    }
}
