import Foundation

/// `/btw` — a quick side question that sees the session's conversation but leaves no trace in it.
/// The CLI's own `/btw` only exists in the interactive TUI, so we fork the on-disk session into a
/// one-off, tool-less, unpersisted `claude -p` run.
enum SideQuestion {
    private static let system = """
        The user is asking a quick side question about the conversation so far, while the main task \
        may still be in progress. Answer briefly and directly from what you already know. \
        You have no tools in this side thread; do not offer to run anything.
        """

    /// Runs off the main thread; returns the reply or throws with a readable message.
    static func ask(_ question: String, sessionID: String?, cwd: String, model: String?,
                    completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result { try run(question, sessionID: sessionID, cwd: cwd, model: model) }
            DispatchQueue.main.async { completion(r) }
        }
    }

    private static func fail(_ msg: String) -> NSError {
        NSError(domain: "Linnet.btw", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    private static func run(_ question: String, sessionID: String?, cwd: String, model: String?) throws -> String {
        guard let cli = CLILocator.resolve() else { throw fail("Couldn't find the `claude` CLI.") }
        var args = ["-p", "--append-system-prompt", system,
                    "--tools", "", "--no-session-persistence", "--strict-mcp-config",
                    "--disable-slash-commands", "--output-format", "json"]
        if let sessionID { args += ["--resume", sessionID, "--fork-session"] }
        if let model { args += ["--model", model] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli.binary)
        p.arguments = args
        p.environment = cli.environment
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let stdin = Pipe.childStdin(), stdout = Pipe(), stderr = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = stderr
        try p.run()
        ProcessRegistry.shared.register(p)
        let killer = DispatchWorkItem { if p.isRunning { ProcessRegistry.terminateTree(p) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: killer)
        defer {
            killer.cancel()
            ProcessRegistry.shared.unregister(p)
            if p.isRunning { ProcessRegistry.terminateTree(p) }
        }
        try? stdin.fileHandleForWriting.write(contentsOf: Data(question.utf8))
        try? stdin.fileHandleForWriting.close()
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { errData = stderr.fileHandleForReading.readDataToEndOfFile(); errDone.signal() }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        errDone.wait()
        if let o = try? JSONSerialization.jsonObject(with: data) as? JSON, let raw = o["result"] as? String {
            if o["is_error"] as? Bool == true { throw fail(raw) }
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let err = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw fail(err.isEmpty ? "Side question failed (exit \(p.terminationStatus))." : err)
    }
}
