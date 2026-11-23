import Foundation

/// Finds the `claude` binary and captures the login-shell environment.
/// GUI apps don't inherit the shell PATH, and MCP servers / node need it.
enum CLILocator {
    struct Resolved {
        let binary: String
        let environment: [String: String]
    }

    private static var cached: Resolved?
    private static let lock = NSLock()

    /// The login-shell probe takes ~1s (it loads .zshrc). Run it in the background at launch so the
    /// first message doesn't freeze the UI waiting for it.
    static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async { _ = resolve() }
    }

    static func resolve() -> Resolved? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let env = loginShellEnvironment()
        var candidates: [String] = []
        if let saved = UserDefaults.standard.string(forKey: "claudeBinary") { candidates.append(saved) }
        if let path = env["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/claude" }
        }
        candidates += [
            NSHomeDirectory() + "/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return nil
        }
        UserDefaults.standard.set(bin, forKey: "claudeBinary")
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in env { merged[k] = v }
        let r = Resolved(binary: bin, environment: merged)
        cached = r
        return r
    }

    private static func loginShellEnvironment() -> [String: String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-l", "-i", "-c", "env -0"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return [:] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var env: [String: String] = [:]
        for chunk in data.split(separator: 0) {
            guard let s = String(data: Data(chunk), encoding: .utf8),
                  let eq = s.firstIndex(of: "=") else { continue }
            env[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        return env
    }
}
