import Foundation

/// Generates a short chat title with a one-off, tool-less Haiku call through the CLI
/// (uses the same login as chat; costs well under a cent).
enum Titler {
    private static let system = """
        You write titles for chat sessions. Reply with only a 3-5 word title in sentence case \
        that says what the chat is about. No quotes, no trailing punctuation.
        """

    static func generate(user: String, reply: String, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            completion(run(user: user, reply: reply))
        }
    }

    private static func run(user: String, reply: String) -> String? {
        guard let cli = CLILocator.resolve() else { return nil }
        let input = "User: \(user.prefix(1500))\n\nAssistant: \(reply.prefix(1500))"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli.binary)
        p.arguments = ["-p", "--model", "haiku", "--system-prompt", system,
                       "--tools", "", "--no-session-persistence", "--strict-mcp-config",
                       "--disable-slash-commands", "--output-format", "json"]
        p.environment = cli.environment
        // Neutral folder so no project CLAUDE.md gets pulled in.
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        let stdin = Pipe.childStdin(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        ProcessRegistry.shared.register(p)
        let killer = DispatchWorkItem { if p.isRunning { ProcessRegistry.terminateTree(p) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        defer {
            killer.cancel()
            ProcessRegistry.shared.unregister(p)
            if p.isRunning { ProcessRegistry.terminateTree(p) }
        }
        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let o = try? JSONSerialization.jsonObject(with: data) as? JSON,
              o["is_error"] as? Bool != true,
              let raw = o["result"] as? String else { return nil }
        return clean(raw)
    }

    private static func clean(_ raw: String) -> String? {
        var t = raw.split(separator: "\n").first.map(String.init) ?? ""
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*#"))
        while let last = t.last, ".!?:;".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.split(separator: " ").count <= 10 else { return nil }
        return String(t.prefix(60))
    }
}
