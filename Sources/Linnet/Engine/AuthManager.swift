import Foundation
import AppKit
import Observation

/// Checks whether the `claude` CLI is installed and logged in, and drives `claude auth login` /
/// `claude auth logout` underneath when the user isn't signed in yet.
@Observable
final class AuthManager {
    static let shared = AuthManager()

    enum State: Equatable {
        case checking
        case ready
        case needsLogin
        case cliMissing
    }

    enum LoginMethod: String, CaseIterable, Identifiable {
        case claudeai
        case console
        case sso

        var id: String { rawValue }
        var flag: String {
            switch self {
            case .claudeai: return "--claudeai"
            case .console: return "--console"
            case .sso: return "--sso"
            }
        }
    }

    struct Status: Equatable {
        var loggedIn: Bool
        var authMethod: String?
        var email: String?
        var orgName: String?
        var subscriptionType: String?
        var planTier: String?

        var planLabel: String? {
            let raw = (planTier ?? subscriptionType)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw, !raw.isEmpty else { return nil }
            return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    var state: State = .checking
    var status: Status?
    var cliPath: String?
    var cliVersion: String?
    var isChecking = false
    var isLoggingIn = false
    var loginURL: URL?
    var loginOutput: String = ""
    var loginError: String?
    var needsCodeInput = false

    @ObservationIgnored private var loginProcess: Process?
    @ObservationIgnored private var loginStdin: Pipe?
    @ObservationIgnored private var checkGeneration = 0

    private init() {
        if let snap = ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_AUTHGATE"] {
            switch snap {
            case "login": state = .needsLogin
            case "missing": state = .cliMissing
            default: break
            }
        }
    }

    func check(reprobeSettings: Bool = false) {
        if ProcessInfo.processInfo.environment["LINNET_SNAPSHOT_AUTHGATE"] != nil { return }
        checkGeneration += 1
        let gen = checkGeneration
        isChecking = true

        DispatchQueue.global(qos: .userInitiated).async {
            // Fast path avoids blocking auth check on interactive .zshrc startup.
            let fastBin = CLILocator.fastBinaryPath()
            let binary: String?
            let env: [String: String]
            if let fastBin {
                binary = fastBin
                env = ProcessInfo.processInfo.environment
                CLILocator.warmUp()
            } else if let resolved = CLILocator.resolve() {
                binary = resolved.binary
                env = resolved.environment
            } else {
                binary = nil
                env = [:]
            }

            guard let binary else {
                DispatchQueue.main.async {
                    guard self.checkGeneration == gen else { return }
                    self.cliPath = nil
                    self.cliVersion = nil
                    self.status = nil
                    self.isChecking = false
                    self.state = .cliMissing
                }
                return
            }

            var auth = Self.readAuthStatus(binary: binary, environment: env)
            // An API key exported in .zshrc is only visible in the login-shell environment, which chats use.
            if auth?.loggedIn == false, fastBin != nil, let full = CLILocator.resolve() {
                auth = Self.readAuthStatus(binary: full.binary, environment: full.environment) ?? auth
            }

            DispatchQueue.main.async { [auth] in
                guard self.checkGeneration == gen else { return }
                self.cliPath = binary
                self.isChecking = false

                if let auth {
                    self.status = auth
                    if auth.loggedIn {
                        self.state = .ready
                        self.loginError = nil
                        if reprobeSettings || ResolvedSettings.shared.model == nil {
                            ResolvedSettings.shared.probe()
                        }
                    } else {
                        self.state = .needsLogin
                    }
                } else {
                    // Older CLI or transient failure: don't lock the user out if binary exists.
                    self.state = .ready
                }
            }
        }
    }

    func refreshVersionIfNeeded() {
        guard cliVersion == nil else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let bin = CLILocator.fastBinaryPath() ?? CLILocator.resolve()?.binary else { return }
            let v = Self.readVersion(binary: bin, environment: ProcessInfo.processInfo.environment)
            DispatchQueue.main.async { self.cliVersion = v }
        }
    }

    func startLogin(method: LoginMethod = .claudeai) {
        cancelLogin()
        guard let cli = CLILocator.resolve() else {
            state = .cliMissing
            return
        }

        isLoggingIn = true
        loginURL = nil
        loginOutput = ""
        loginError = nil
        needsCodeInput = false

        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli.binary)
        p.arguments = ["auth", "login", method.flag]
        p.environment = cli.environment
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())

        let inp = Pipe.childStdin()
        let out = Pipe()
        let err = Pipe()
        p.standardInput = inp
        p.standardOutput = out
        p.standardError = err

        let handleChunk: (Data) -> Void = { [weak self, weak p] data in
            guard !data.isEmpty else { return }
            let raw = String(decoding: data, as: UTF8.self)
            let clean = Self.stripANSI(raw)
            DispatchQueue.main.async {
                guard let self, self.loginProcess === p else { return }
                self.consumeLoginText(clean)
            }
        }

        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            handleChunk(d)
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            handleChunk(d)
        }
        p.terminationHandler = { [weak self, weak p] proc in
            ProcessRegistry.shared.unregister(proc)
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self, self.loginProcess === p else { return }
                self.loginProcess = nil
                self.loginStdin = nil
                self.isLoggingIn = false
                if proc.terminationStatus == 0 {
                    self.loginURL = nil
                    self.needsCodeInput = false
                    self.check(reprobeSettings: true)
                } else if proc.terminationReason == .exit && self.loginError == nil {
                    let tail = self.loginOutput
                        .split(separator: "\n")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .last
                    self.loginError = tail ?? "Sign-in did not complete (exit \(proc.terminationStatus))."
                }
            }
        }

        do {
            try p.run()
            ProcessRegistry.shared.register(p)
            loginProcess = p
            loginStdin = inp
        } catch {
            isLoggingIn = false
            loginError = error.localizedDescription
        }
    }

    func submitAuthCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let inp = loginStdin, loginProcess?.isRunning == true else { return }
        try? inp.fileHandleForWriting.write(contentsOf: Data((trimmed + "\n").utf8))
    }

    func cancelLogin() {
        let p = loginProcess
        loginProcess = nil
        loginStdin = nil
        if let p {
            ProcessRegistry.shared.unregister(p)
            if p.isRunning { ProcessRegistry.terminateTree(p) }
        }
        isLoggingIn = false
        loginURL = nil
        needsCodeInput = false
    }

    func logout(completion: (() -> Void)? = nil) {
        cancelLogin()
        DispatchQueue.global(qos: .userInitiated).async {
            if let cli = CLILocator.resolve() {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cli.binary)
                p.arguments = ["auth", "logout"]
                p.environment = cli.environment
                p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                if (try? p.run()) != nil {
                    ProcessRegistry.shared.register(p)
                    p.waitUntilExit()
                    ProcessRegistry.shared.unregister(p)
                }
            }
            DispatchQueue.main.async {
                ResolvedSettings.shared.clear()
                UsageStore.shared.clear()
                self.check()
                completion?()
            }
        }
    }

    func skipForNow() {
        cancelLogin()
        state = .ready
    }

    // MARK: - Helpers

    private func consumeLoginText(_ text: String) {
        loginOutput += text
        if let found = Self.extractURL(from: loginOutput) {
            loginURL = found
        }
        let lower = loginOutput.lowercased()
        if lower.contains("paste code") || lower.contains("enter code") || lower.contains("authorization code") {
            needsCodeInput = true
        }
    }

    private static func readAuthStatus(binary: String, environment: [String: String]) -> Status? {
        guard let out = runQuick(binary: binary, environment: environment, args: ["auth", "status", "--json"], timeout: 8) else { return nil }
        guard let start = out.firstIndex(of: UInt8(ascii: "{")),
              let end = out.lastIndex(of: UInt8(ascii: "}")) else { return nil }
        let jsonData = out[start...end]
        guard let obj = try? JSONSerialization.jsonObject(with: Data(jsonData)) as? JSON,
              let loggedIn = obj["loggedIn"] as? Bool else { return nil }
        return Status(
            loggedIn: loggedIn,
            authMethod: obj["authMethod"] as? String,
            email: obj["email"] as? String,
            orgName: obj["orgName"] as? String,
            subscriptionType: obj["subscriptionType"] as? String,
            planTier: obj["planTier"] as? String
        )
    }

    private static func readVersion(binary: String, environment: [String: String]) -> String? {
        guard let out = runQuick(binary: binary, environment: environment, args: ["--version"], timeout: 4) else { return nil }
        let line = String(decoding: out, as: UTF8.self)
            .split(separator: "\n")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line?.isEmpty == false ? line : nil
    }

    private static func runQuick(binary: String, environment: [String: String], args: [String], timeout: TimeInterval) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = args
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        ProcessRegistry.shared.register(p)
        let killer = DispatchWorkItem { if p.isRunning { ProcessRegistry.terminateTree(p) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        ProcessRegistry.shared.unregister(p)
        return data
    }

    private static func extractURL(from text: String) -> URL? {
        guard let range = text.range(of: "https://") else { return nil }
        let rest = text[range.lowerBound...]
        let end = rest.firstIndex(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == ">" || $0 == ")" }) ?? rest.endIndex
        return URL(string: String(rest[..<end]))
    }

    private static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: "\\x1B\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
