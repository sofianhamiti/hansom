import Foundation

/// `hansom-harness`, one pipe to it and one from it, a JSON line per message.
/// It keeps running between tasks and ends with the app. Main thread only.
final class Harness {
    var got: ([String: Any]) -> Void = { _ in }
    var gone: () -> Void = {}
    /// For HANSOM_ASK: every line, ">" to the harness and "<" from it.
    var trace: ((String) -> Void)?

    private var process: Process?
    private var input: FileHandle?
    private var half = Data()
    /// A full pipe must not hold up the app.
    private let pipe = DispatchQueue(label: "hansom.pipe")

    var running: Bool { process?.isRunning == true }

    /// The records of tasks are in "runs" in it.
    static let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Hansom")
    let logs: URL
    init(logs: URL = Harness.logs) { self.logs = logs }

    func start() throws {
        let p = Process()
        var env = ProcessInfo.processInfo.environment
        p.executableURL = env["HANSOM_HARNESS"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL!.appendingPathComponent("hansom-harness")
        p.arguments = [logs.appendingPathComponent("runs").path]
        // The AWS profile may run a login helper from one of these folders.
        env["PATH"] = [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin", NSHomeDirectory() + "/.toolbox/bin", "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        p.environment = env
        let to = Pipe(), from = Pipe()
        (p.standardInput, p.standardOutput, p.standardError) = (to, from, try log())
        from.fileHandleForReading.readabilityHandler = { [weak self, weak p] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async { if let self, self.process === p { self.read(data) } }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self, self.process === p else { return }
                (self.process, self.input) = (nil, nil)
                self.gone()
            }
        }
        try p.run()
        (process, input, half) = (p, to.fileHandleForWriting, Data())
    }

    /// How long the records of tasks are kept, in days: 0 keeps none, -1 keeps them until the user deletes them.
    static func keep(_ store: UserDefaults = .standard) -> Int { store.object(forKey: "keep logs") as? Int ?? 30 }

    /// The records that are too old for `days`.
    static func old(_ days: Int, in logs: URL = Harness.logs) -> [URL] {
        guard days >= 0 else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: logs.appendingPathComponent("runs"), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.filter { f in
            guard f.pathExtension == "jsonl" else { return false }
            guard days > 0 else { return true }
            return (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { $0 < Date() - Double(days) * 86400 } ?? false
        }
    }
    static func clean() {
        for f in old(keep()) { try? FileManager.default.removeItem(at: f) }
        if keep() == 0 { try? FileManager.default.removeItem(at: Usage().file) } else { Usage().clean() }  // also a line that is damaged
    }

    /// The log of the harness before this one is kept.
    private func log() throws -> FileHandle {
        let fm = FileManager.default, file = logs.appendingPathComponent("harness.log"), old = logs.appendingPathComponent("harness.1.log")
        for folder in [logs, logs.appendingPathComponent("runs")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if (try? Data(contentsOf: file))?.isEmpty == false {
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: file, to: old)
        }
        fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        return try FileHandle(forWritingTo: file)
    }

    private func read(_ data: Data) {
        half += data
        while let end = half.firstIndex(of: 10) {
            let line = half[..<end]
            half = Data(half[(end + 1)...])
            if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                trace?(m["type"] as? String == "point_answer" ? "< point_answer" : "< " + String(decoding: line, as: UTF8.self))
                got(m)
            } else {
                trace?("< " + String(decoding: line, as: UTF8.self))
            }
        }
    }

    /// `bytes`: the picture that follows a `frame`.
    func send(_ message: [String: Any], bytes: Data = Data()) {
        guard let input else { return }
        func line(_ m: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: m, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data() }
        if let trace {
            var short = message
            short.removeValue(forKey: "guides")
            if short.removeValue(forKey: "point_correction") != nil { short["point_correction"] = "(pointed item)" }
            if message["key"] != nil { short["key"] = "(not shown)" }
            if let list = message["elements"] as? [Any] { short["elements"] = list.count }
            trace(message["type"] as? String == "point" ? "> point" : "> " + String(decoding: line(short), as: UTF8.self))
        }
        let all = line(message) + [10] + bytes
        pipe.async { try? input.write(contentsOf: all) }  // a harness that is gone tells so by itself
    }

    func stop() {
        let p = process
        (process, input) = (nil, nil)
        p?.terminate()
    }
}
