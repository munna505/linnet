import Foundation

/// Where the CLI keeps its data, and how paths are shown to the user.
enum Paths {
    /// The CLI's config folder: `$CLAUDE_CONFIG_DIR` when set (same rule as the `claude` CLI), else `~/.claude`.
    /// In demo builds it is the sandbox inside the demo root, so nothing personal is read.
    static let claudeDir: URL = {
        if Demo.isActive { return URL(fileURLWithPath: Demo.home + "/.claude") }
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory() + "/.claude")
    }()

    static var projectsDir: URL { claudeDir.appendingPathComponent("projects") }

    /// Linnet's own cache folder name under ~/Library/Caches (kept separate for the demo build).
    static var cacheFolderName: String { Demo.isActive ? "Linnet Demo" : "Linnet" }

    /// Abbreviates the home folder to `~`. The demo build treats its sandbox home as `~`.
    static func display(_ path: String) -> String {
        let home = Demo.isActive ? Demo.home : NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
