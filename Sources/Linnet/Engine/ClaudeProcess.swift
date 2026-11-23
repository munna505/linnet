import Foundation

typealias JSON = [String: Any]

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
    private let stdin = Pipe()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private var buffer = Data()
    private var stderrText = ""
    private let queue = DispatchQueue(label: "claude.process.io")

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
                    "--permission-prompt-tool", "stdio",
                    "--chrome"]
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
            guard let self else { return }
            self.queue.async { self.consume(d) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, let s = String(data: d, encoding: .utf8) else { return }
            self.queue.async { self.stderrText = String((self.stderrText + s).suffix(4000)) }
        }
        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.queue.async {
                let err = self.stderrText
                DispatchQueue.main.async { self.onExit?(p.terminationStatus, err) }
            }
        }
        try process.run()
    }

    private func consume(_ d: Data) {
        if d.isEmpty { return }
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? JSON else { continue }
            DispatchQueue.main.async { [weak self] in self?.onEvent?(obj) }
        }
    }

    func send(_ obj: JSON) {
        guard process.isRunning,
              var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        try? stdin.fileHandleForWriting.write(contentsOf: data)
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
        if process.isRunning {
            try? stdin.fileHandleForWriting.close()
            process.terminate()
        }
    }

    deinit { terminate() }
}
