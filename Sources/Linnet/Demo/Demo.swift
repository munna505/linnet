import SwiftUI
import AppKit

/// Demo build ("Linnet Demo.app", bundle id `local.linnet.demo`): reads a sandboxed set of made-up
/// projects and chats, talks to a bundled replay CLI instead of `claude`, and can drive itself
/// (`LINNET_DEMO_AUTOPILOT=1`) and record its own window (`LINNET_DEMO_RECORD=<file.mp4>`) for README videos.
/// None of this is reachable from the normal app: everything is gated on the bundle id.
enum Demo {
    static let bundleID = "local.linnet.demo"
    static let isActive = Bundle.main.bundleIdentifier == bundleID

    /// Sandbox root made by `scripts/demo/seed.py` (default `~/LinnetDemo`).
    static let root: String = {
        let env = ProcessInfo.processInfo.environment["LINNET_DEMO_ROOT"]
        return ((env?.isEmpty == false ? env! : "~/LinnetDemo") as NSString).expandingTildeInPath
    }()
    /// Plays the part of the home folder: projects live under `home/Developer`, CLI data under `home/.claude`.
    static var home: String { root + "/home" }

    /// The bundled replay CLI (`scripts/demo/fake-claude`), used instead of the real `claude`.
    static let fakeCLI: String? = {
        guard isActive else { return nil }
        if let p = ProcessInfo.processInfo.environment["LINNET_DEMO_CLI"], FileManager.default.isExecutableFile(atPath: p) { return p }
        guard let p = Bundle.main.path(forResource: "fake-claude", ofType: nil),
              FileManager.default.isExecutableFile(atPath: p) else { return nil }
        return p
    }()

    // Passed as environment variables, not arguments: AppKit treats a path argument as a file to
    // open at launch, and SwiftUI then skips the initial window.
    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var autopilot: Bool { isActive && env["LINNET_DEMO_AUTOPILOT"] == "1" }
    static var recordPath: String? {
        guard isActive, let p = env["LINNET_DEMO_RECORD"], !p.isEmpty else { return nil }
        return p
    }
    static var appearance: String { ProcessInfo.processInfo.environment["LINNET_DEMO_APPEARANCE"] ?? "dark" }

    /// Starts every demo launch from the same clean settings. Runs before anything reads UserDefaults.
    private static var prepared = false

    static func prepare() {
        guard isActive, !prepared else { return }
        prepared = true
        let d = UserDefaults.standard
        d.removePersistentDomain(forName: bundleID)
        let start = home + "/Developer/ledger-api"
        d.set(start, forKey: "lastFolder")
        d.set([start], forKey: "recentProjects")
        d.set(false, forKey: "notifyOnFinish")
        d.set(false, forKey: "enableChrome")
        d.set(true, forKey: "autoTitleSessions")
        d.set("acceptEdits", forKey: "defaultPermissionMode")
        d.set(appearance, forKey: "appearance")
        d.set(16.0, forKey: "fontSize")
        d.set(286.0, forKey: "sidebarWidth")
        d.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // Child processes (the replay CLI) see the sandbox, never the real ~/.claude.
        setenv("CLAUDE_CONFIG_DIR", Paths.claudeDir.path, 1)
        setenv("LINNET_DEMO_ROOT", root, 1)
        if fakeCLI == nil {
            FileHandle.standardError.write("DEMO: fake-claude not found in the app bundle\n".data(using: .utf8)!)
        }
    }

    /// Called when a window appears; starts the autopilot once.
    @MainActor static func windowAppeared(app: AppModel) {
        guard autopilot, DemoDirector.shared == nil else { return }
        DemoDirector.shared = DemoDirector(app: app)
        DemoDirector.shared?.start()
    }
}

// MARK: - Targets the autopilot can point at

/// Weak registry of named views, so the autopilot can find where a control is on screen.
@MainActor
final class DemoTargets {
    static let shared = DemoTargets()
    private var views: [String: WeakView] = [:]
    private struct WeakView { weak var view: NSView? }

    func register(_ id: String, _ v: NSView) { views[id] = WeakView(view: v) }

    /// Frame in window coordinates (bottom-left origin), if the view is on screen.
    func frame(_ id: String) -> NSRect? {
        guard let v = views[id]?.view, v.window != nil, !v.isHiddenOrHasHiddenAncestor else { return nil }
        let r = v.convert(v.bounds, to: nil)
        return r.isEmpty ? nil : r
    }
}

private struct DemoAnchorView: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView {
        let v = PassThroughView()
        MainActor.assumeIsolated { DemoTargets.shared.register(id, v) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        MainActor.assumeIsolated { DemoTargets.shared.register(id, v) }
    }
    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// Names this view for the demo autopilot. No-op outside the demo build.
    @ViewBuilder func demoTarget(_ id: String) -> some View {
        if Demo.isActive { background(DemoAnchorView(id: id)) } else { self }
    }
}
