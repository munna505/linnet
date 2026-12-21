import Foundation

/// Finds the `claude` binary and captures the login-shell environment.
/// GUI apps don't inherit the shell PATH, and MCP servers / node need it.
enum CLILocator {
    struct Resolved {
        let binary: String
        let environment: [String: String]
    }

    private static var cached: Resolved?
    private static var cachedEnv: [String: String]?
    private static let lock = NSLock()

    /// Fast binary check without waiting on a login shell (for startup auth & settings probes).
    static func fastBinaryPath() -> String? {
        if let demo = Demo.fakeCLI { return demo }
        lock.lock()
        let cachedBin = cached?.binary
        lock.unlock()
        if let cachedBin, FileManager.default.isExecutableFile(atPath: cachedBin) {
            return cachedBin
        }
        var candidates: [String] = []
        if let saved = UserDefaults.standard.string(forKey: "claudeBinary") { candidates.append(saved) }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/claude" }
        }
        candidates += [
            NSHomeDirectory() + "/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    static func invalidate() {
        lock.lock()
        cached = nil
        lock.unlock()
    }

    static func setCustomBinary(_ path: String?) {
        if let path, !path.isEmpty {
            UserDefaults.standard.set(path, forKey: "claudeBinary")
        } else {
            UserDefaults.standard.removeObject(forKey: "claudeBinary")
        }
        invalidate()
    }

    /// The login-shell probe takes ~1s (it loads .zshrc). Run it in the background at launch so the
    /// first message doesn't freeze the UI waiting for it.
    static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async { _ = resolve() }
    }

    static func resolve() -> Resolved? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        if let demo = Demo.fakeCLI {
            // Demo build: the bundled replay CLI, with no login-shell probe (nothing from the user's shell).
            let r = Resolved(binary: demo, environment: ProcessInfo.processInfo.environment)
            cached = r
            return r
        }
        let env: [String: String]
        if let existing = cachedEnv {
            env = existing
        } else {
            env = loginShellEnvironment()
            cachedEnv = env
        }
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

    private static let envSentinel = Data("\0__LINNET_ENV__\0".utf8)

    private static func loginShellEnvironment() -> [String: String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Sentinel isolates `env -0` from any stdout emitted by interactive shell startup (.zshrc).
        p.arguments = ["-l", "-i", "-c", "printf '\\0__LINNET_ENV__\\0'; env -0"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return [:] }
        let killer = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } } // interactive zsh ignores SIGTERM
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: killer)
        let raw = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        let payload: Data
        if let range = raw.range(of: envSentinel) {
            payload = raw[range.upperBound...]
        } else {
            payload = raw
        }
        var env: [String: String] = [:]
        for chunk in payload.split(separator: 0) {
            guard let s = String(data: Data(chunk), encoding: .utf8),
                  let eq = s.firstIndex(of: "=") else { continue }
            env[String(s[..<eq])] = String(s[s.index(after: eq)...])
        }
        return env
    }
}
