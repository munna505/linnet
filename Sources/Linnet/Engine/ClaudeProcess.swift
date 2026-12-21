import Foundation
import Darwin

typealias JSON = [String: Any]

extension Pipe {
    /// A pipe for a child's stdin. Writing after the child has exited then throws instead of raising
    /// SIGPIPE, which would kill the app.
    static func childStdin() -> Pipe {
        let p = Pipe()
        _ = fcntl(p.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return p
    }
}

/// Tracks all child `Process` instances so quitting terminates them and any descendants cleanly.
final class ProcessRegistry {
    static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var active: [ObjectIdentifier: Process] = [:]

    func register(_ p: Process) {
        lock.lock(); active[ObjectIdentifier(p)] = p; lock.unlock()
    }

    func unregister(_ p: Process) {
        lock.lock(); active.removeValue(forKey: ObjectIdentifier(p)); lock.unlock()
    }

    func terminateAll() {
        lock.lock()
        let list = Array(active.values)
        active.removeAll()
        lock.unlock()
        for p in list where p.isRunning {
            Self.terminateTree(p, waitForKill: false)
        }
    }

    static func terminateTree(_ p: Process, waitForKill: Bool = true) {
        let pid = p.processIdentifier
        guard pid > 0 else { return }
        let descendants = descendantPIDs(of: pid)
        for c in descendants.reversed() { kill(c, SIGTERM) }
        if p.isRunning { p.terminate() }
        if waitForKill {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                for c in descendants.reversed() { kill(c, SIGKILL) }
                if p.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    private static func descendantPIDs(of root: pid_t) -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, UInt32(mib.count), &procs, &size, nil, 0) == 0 else { return [] }
        let actual = size / MemoryLayout<kinfo_proc>.stride
        var children: [pid_t: [pid_t]] = [:]
        for i in 0..<actual {
            let pid = procs[i].kp_proc.p_pid
            let ppid = procs[i].kp_eproc.e_ppid
            if pid > 0 { children[ppid, default: []].append(pid) }
        }
        var out: [pid_t] = []
        var stack = children[root] ?? []
        while !stack.isEmpty {
            let cur = stack.removeFirst()
            out.append(cur)
            if let next = children[cur] { stack.append(contentsOf: next) }
        }
        return out
    }
}

/// One long-lived `claude -p` process speaking stream-json over stdin/stdout.
final class ClaudeProcess {
    struct Options {
        var cwd: String
        var sessionID: String
        var resume: Bool
        var model: String?
        var effort: String?
        var permissionMode: String?
    }

    private let process = Process()
    private let stdin = Pipe.childStdin()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private var buffer = Data()
    private var stderrData = Data()
    private var stdinClosed = false
    private let ioQueue = DispatchQueue(label: "claude.process.io")
    private let writeQueue = DispatchQueue(label: "claude.process.write")

    /// Called on the main thread for each decoded stdout line.
    var onEvent: ((JSON) -> Void)?
    /// Called on the main thread when the process exits.
    var onExit: ((Int32, String) -> Void)?

    var isRunning: Bool { process.isRunning }

    init(options o: Options) throws {
        guard let cli = CLILocator.resolve() else {
            throw NSError(domain: "Linnet", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't find the `claude` CLI. Install Claude Code first."])
        }
        var args = ["-p",
                    "--input-format", "stream-json",
                    "--output-format", "stream-json",
                    "--verbose",
                    "--include-partial-messages",
                    "--permission-prompt-tool", "stdio"]
        let chromeEnabled = UserDefaults.standard.object(forKey: "enableChrome") as? Bool ?? true
        if chromeEnabled { args.append("--chrome") }
        if o.resume { args += ["--resume", o.sessionID] } else { args += ["--session-id", o.sessionID] }
        if let m = o.model { args += ["--model", m] }
        if let e = o.effort { args += ["--effort", e] }
        if let pm = o.permissionMode { args += ["--permission-mode", pm] }

        process.executableURL = URL(fileURLWithPath: cli.binary)
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: o.cwd)
        process.environment = cli.environment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.ioQueue.async { self?.consume(d) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.ioQueue.async {
                guard let self else { return }
                self.stderrData.append(d)
                if self.stderrData.count > 8192 {
                    self.stderrData = Data(self.stderrData.suffix(4096))
                }
            }
        }
        process.terminationHandler = { [weak self] p in
            ProcessRegistry.shared.unregister(p)
            guard let self else { return }
            self.ioQueue.async {
                let err = String(decoding: self.stderrData, as: UTF8.self)
                DispatchQueue.main.async { self.onExit?(p.terminationStatus, err) }
            }
        }
        try process.run()
        ProcessRegistry.shared.register(process)
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        var start = buffer.startIndex
        var batch: [JSON] = []
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            let line = buffer[start..<nl]
            start = buffer.index(after: nl)
            if !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? JSON {
                batch.append(obj)
            }
        }
        if start > buffer.startIndex {
            buffer = start < buffer.endIndex ? Data(buffer[start...]) : Data()
        }
        guard !batch.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for obj in batch { self.onEvent?(obj) }
        }
    }

    func send(_ obj: JSON) {
        guard process.isRunning,
              var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        writeQueue.async { [weak self] in
            guard let self, !self.stdinClosed, self.process.isRunning else { return }
            try? self.stdin.fileHandleForWriting.write(contentsOf: data)
        }
    }

    func sendUser(content: Any) {
        send(["type": "user", "message": ["role": "user", "content": content]])
    }

    @discardableResult
    func control(_ request: JSON) -> String {
        let id = UUID().uuidString
        send(["type": "control_request", "request_id": id, "request": request])
        return id
    }

    func respond(requestID: String, response: JSON) {
        send(["type": "control_response",
              "response": ["subtype": "success", "request_id": requestID, "response": response]])
    }

    func terminate() {
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        writeQueue.async { [weak self] in
            guard let self else { return }
            if !self.stdinClosed {
                self.stdinClosed = true
                try? self.stdin.fileHandleForWriting.close()
            }
        }
        ProcessRegistry.shared.unregister(process)
        if process.isRunning {
            ProcessRegistry.terminateTree(process)
        }
    }

    deinit { terminate() }
}
