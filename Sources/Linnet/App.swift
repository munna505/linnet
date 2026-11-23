import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct LinnetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var app = AppModel()

    init() { SelfTest.runIfRequested() }

    var body: some Scene {
        // One window per project folder (nil = all projects). Opening a folder that already
        // has a window brings that window to the front instead of making a second one.
        WindowGroup("Claude", id: "main", for: String.self) { $project in
            ProjectWindow(app: app, project: project)
                .onAppear { delegate.app = app }
                .preferredColorScheme(.dark)
                .frame(minWidth: 820, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { AppCommands(app: app, bump: bump) }
    }

    private func bump(_ d: Double) {
        let v = min(24, max(11, Theme.baseSize + d))
        UserDefaults.standard.set(v, forKey: "fontSize")
        app.fontTick += 1
    }
}

struct AppCommands: Commands {
    let app: AppModel
    let bump: (Double) -> Void
    private var win: WindowModel? { app.activeWindow }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { win?.newSession() }.keyboardShortcut("n")
            Button("New Window") { app.newWindow() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button("Open Folder…") { app.pickFolderAndOpen() }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(app.recentProjects.prefix(15), id: \.self) { p in
                    Button(p.replacingOccurrences(of: NSHomeDirectory(), with: "~")) { app.openProject(p) }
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
            Button("Bigger Text") { bump(1) }.keyboardShortcut("+")
            Button("Smaller Text") { bump(-1) }.keyboardShortcut("-")
        }
    }
}

/// Owns the per-window model and wires the window into the shared app.
struct ProjectWindow: View {
    let app: AppModel
    let project: String?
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
                // New Window) uses the last folder, falling back to ~/claude if it's gone (e.g. SSD unmounted).
                let fm = FileManager.default
                let folder = project ?? (fm.fileExists(atPath: app.lastFolder) ? app.lastFolder : NSHomeDirectory() + "/claude")
                model = WindowModel(app: app, project: folder)
            }
            if let project { app.noteOpened(project) }
            app.openWindow = { [openWindow] folder in
                if let folder { openWindow(value: folder) } else { openWindow(id: "main") }
            }
            app.activeWindow = model
        }
        .onChange(of: active, initial: true) { _, a in if a == .key, let model { app.activeWindow = model } }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var app: AppModel? { didSet { flushPending() } }
    private var pasteMonitor: Any?
    private var pendingFolders: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // ⌘V with an image on the clipboard attaches it instead of pasting into the text box.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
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
    @State private var dropping = false

    var body: some View {
        NavigationSplitView {
            Sidebar(win: win)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
        } detail: {
            ZStack {
                Theme.bg.ignoresSafeArea()
                if let s = win.selected {
                    SessionView(session: s, composer: win.composer(for: s.id))
                        .id(s.id)
                        .transition(.opacity)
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
            .animation(.easeOut(duration: 0.18), value: win.selectedID)
            .onDrop(of: [.fileURL, .image], isTargeted: $dropping) { providers in
                handleDrop(providers); return true
            }
        }
        .background(Theme.bg)
        .tint(Theme.accent)
        .id(app.fontTick)
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        if win.selected == nil { win.newSession() }
        guard let id = win.selectedID else { return }
        let composer = win.composer(for: id)
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async {
                        if let a = Attachment.from(fileURL: url) {
                            composer.attachments.append(a)
                        } else {
                            // Non-image file: insert its path, like the terminal does.
                            composer.text += (composer.text.isEmpty ? "" : " ") + url.path
                        }
                    }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { img, _ in
                    guard let img = img as? NSImage else { return }
                    DispatchQueue.main.async { composer.add(images: [img]) }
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
            TranscriptView(session: session)
            Composer(session: session, state: composer)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .padding(.top, 6)
                .frame(maxWidth: 920)
        }
        .background(Theme.bg)
    }
}

struct Header: View {
    let session: LiveSession
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(Theme.bold(Theme.baseSize - 1))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(session.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(Theme.font(Theme.baseSize - 4))
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer()
            if session.costUSD > 0 {
                Text(String(format: "$%.2f", session.costUSD))
                    .font(Theme.font(Theme.baseSize - 4))
                    .foregroundStyle(Theme.faint)
                    .help("API-equivalent cost of this session (you're on a subscription)")
            }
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
            BloomSpinner(size: 56)
            Text(win.title).font(Theme.bold(28)).foregroundStyle(Color.white)
            Text("Pick a session on the left, or start a new one.")
                .font(Theme.font(Theme.baseSize)).foregroundStyle(Theme.dim)
            HStack(spacing: 12) {
                Button { win.newSession() } label: {
                    Text("New session  ⌘N").font(Theme.bold(Theme.baseSize - 1))
                        .foregroundStyle(Color.black)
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
            Text((win.project ?? win.app.lastFolder).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(Theme.font(Theme.baseSize - 3)).foregroundStyle(Theme.faint)
        }
    }
}
