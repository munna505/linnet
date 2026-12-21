import Foundation
import Observation

/// Resolved CLI defaults (`model`, `effort`), available `models` for the signed-in account,
/// and initial rate-limit windows fetched in one lightweight probe without delaying startup.
@Observable
final class ResolvedSettings {
    static let shared = ResolvedSettings()
    var model: String? = UserDefaults.standard.string(forKey: "resolved.model")
    var effort: String? = UserDefaults.standard.string(forKey: "resolved.effort")
    var models: [ModelOption] = {
        if let data = UserDefaults.standard.data(forKey: "availableModels"),
           let decoded = try? JSONDecoder().decode([ModelOption].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        return ModelOption.fallback
    }()

    func apply(_ applied: JSON) {
        if let m = applied["model"] as? String, !m.isEmpty {
            model = m; UserDefaults.standard.set(m, forKey: "resolved.model")
        }
        if let e = applied["effort"] as? String, !e.isEmpty {
            effort = e; UserDefaults.standard.set(e, forKey: "resolved.effort")
        }
    }

    func applyModels(_ rawModels: [JSON]) {
        let parsed: [ModelOption] = rawModels.compactMap { m in
            guard let val = m["value"] as? String, !val.isEmpty, val != "default" else { return nil }
            let resolved = (m["resolvedModel"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? val
            let display = (m["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? val
            let desc = m["description"] as? String
            let efforts = m["supportedEffortLevels"] as? [String]
            return ModelOption(id: val, resolvedModel: resolved, label: display, description: desc, effortLevels: efforts)
        }
        guard !parsed.isEmpty else { return }
        models = parsed
        if let encoded = try? JSONEncoder().encode(parsed) {
            UserDefaults.standard.set(encoded, forKey: "availableModels")
        }
    }

    func clear() {
        model = nil
        effort = nil
        models = ModelOption.fallback
        UserDefaults.standard.removeObject(forKey: "resolved.model")
        UserDefaults.standard.removeObject(forKey: "resolved.effort")
        UserDefaults.standard.removeObject(forKey: "availableModels")
    }

    /// One-shot `claude -p` probe answering initialize + get_settings + get_usage in ~250ms.
    /// Starts no conversation, writes no session.
    func probe(cwd: String = NSHomeDirectory(), completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let bin: String?
            let env: [String: String]
            if let fast = CLILocator.fastBinaryPath() {
                bin = fast
                env = ProcessInfo.processInfo.environment
            } else if let resolved = CLILocator.resolve() {
                bin = resolved.binary
                env = resolved.environment
            } else {
                bin = nil
                env = [:]
            }
            guard let bin else {
                if let completion { DispatchQueue.main.async { completion() } }
                return
            }
            let p = Process(), inp = Pipe.childStdin(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                           "--verbose", "--strict-mcp-config", "--disable-slash-commands"]
            p.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory())
            p.environment = env
            p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else {
                if let completion { DispatchQueue.main.async { completion() } }
                return
            }
            ProcessRegistry.shared.register(p)
            defer {
                ProcessRegistry.shared.unregister(p)
                if p.isRunning { ProcessRegistry.terminateTree(p) }
            }
            let payload =
                #"{"type":"control_request","request_id":"linnet-init","request":{"subtype":"initialize"}}"# + "\n" +
                #"{"type":"control_request","request_id":"linnet-settings","request":{"subtype":"get_settings"}}"# + "\n" +
                #"{"type":"control_request","request_id":"linnet-usage","request":{"subtype":"get_usage","skip_behaviors":true,"detached":true}}"# + "\n"
            try? inp.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
            let killer = DispatchWorkItem { if p.isRunning { ProcessRegistry.terminateTree(p) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: killer)
            defer { killer.cancel() }

            var buf = Data()
            var remaining: Set<String> = ["linnet-init", "linnet-settings", "linnet-usage"]
            while !remaining.isEmpty {
                let d = out.fileHandleForReading.availableData
                if d.isEmpty { break }
                buf.append(d)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]; buf.removeSubrange(buf.startIndex...nl)
                    guard let o = try? JSONSerialization.jsonObject(with: line) as? JSON,
                          o["type"] as? String == "control_response",
                          let outer = o["response"] as? JSON,
                          let rid = outer["request_id"] as? String else { continue }
                    remaining.remove(rid)
                    let inner = outer["response"] as? JSON
                    switch rid {
                    case "linnet-init":
                        if let rawModels = inner?["models"] as? [JSON] {
                            DispatchQueue.main.async { self.applyModels(rawModels) }
                        }
                    case "linnet-settings":
                        if let applied = inner?["applied"] as? JSON {
                            DispatchQueue.main.async { self.apply(applied) }
                        }
                    case "linnet-usage":
                        if let inner {
                            DispatchQueue.main.async { UsageStore.shared.updateFromUsageResponse(inner) }
                        }
                    default: break
                    }
                    if remaining.isEmpty {
                        try? inp.fileHandleForWriting.close()
                        if let completion { DispatchQueue.main.async { completion() } }
                        return
                    }
                }
            }
            if let completion { DispatchQueue.main.async { completion() } }
        }
    }

    /// Pulls `applied` out of a get_settings control_response.
    static func applied(from o: JSON) -> JSON? {
        guard o["type"] as? String == "control_response", let r = o["response"] as? JSON else { return nil }
        return (r["response"] as? JSON)?["applied"] as? JSON
    }

    /// Pulls `models` out of an initialize control_response.
    static func models(from o: JSON) -> [JSON]? {
        guard o["type"] as? String == "control_response", let r = o["response"] as? JSON else { return nil }
        return (r["response"] as? JSON)?["models"] as? [JSON]
    }
}
