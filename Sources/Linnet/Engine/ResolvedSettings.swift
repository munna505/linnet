import Foundation
import Observation

/// The model + effort the CLI actually applies when we don't pass overrides (settings.json, account
/// defaults, per-model effort defaults…). Asked from the CLI itself via the `get_settings` control
/// request, so the composer never has to say "Default".
@Observable
final class ResolvedSettings {
    static let shared = ResolvedSettings()
    var model: String? = UserDefaults.standard.string(forKey: "resolved.model")
    var effort: String? = UserDefaults.standard.string(forKey: "resolved.effort")

    func apply(_ applied: JSON) {
        if let m = applied["model"] as? String, !m.isEmpty {
            model = m; UserDefaults.standard.set(m, forKey: "resolved.model")
        }
        if let e = applied["effort"] as? String, !e.isEmpty {
            effort = e; UserDefaults.standard.set(e, forKey: "resolved.effort")
        }
    }

    /// One-shot `claude -p` that answers get_settings and exits. Starts no conversation, writes no session.
    func probe(cwd: String = NSHomeDirectory()) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let cli = CLILocator.resolve() else { return }
            let p = Process(), inp = Pipe(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: cli.binary)
            p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                           "--verbose", "--strict-mcp-config", "--disable-slash-commands"]
            p.currentDirectoryURL = URL(fileURLWithPath: cwd)
            p.environment = cli.environment
            p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            ProcessRegistry.shared.register(p)
            defer {
                ProcessRegistry.shared.unregister(p)
                if p.isRunning { ProcessRegistry.terminateTree(p) }
            }
            let req = #"{"type":"control_request","request_id":"cn-settings","request":{"subtype":"get_settings"}}"# + "\n"
            try? inp.fileHandleForWriting.write(contentsOf: Data(req.utf8))
            let killer = DispatchWorkItem { if p.isRunning { ProcessRegistry.terminateTree(p) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
            defer { killer.cancel() }
            var buf = Data()
            while true {
                let d = out.fileHandleForReading.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]; buf.removeSubrange(buf.startIndex...nl)
                    if let o = try? JSONSerialization.jsonObject(with: line) as? JSON,
                       let applied = Self.applied(from: o) {
                        DispatchQueue.main.async { self.apply(applied) }
                        try? inp.fileHandleForWriting.close()
                        return
                    }
                }
            }
        }
    }

    /// Pulls `applied` out of a get_settings control_response.
    static func applied(from o: JSON) -> JSON? {
        guard o["type"] as? String == "control_response", let r = o["response"] as? JSON else { return nil }
        return (r["response"] as? JSON)?["applied"] as? JSON
    }
}
