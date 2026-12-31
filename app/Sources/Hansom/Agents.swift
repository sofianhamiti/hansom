import AppKit
import Network

/// Claude Code, Codex and other agents of this Mac can give Hansom a task, over
/// MCP. On until the user turns it off. An agent starts `Hansom --mcp`, which
/// passes its tasks on to the app (see Pipe), through a socket that is a file
/// of this user: there is no network port.
final class Agents {
    static let socket = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hansom/mcp").path
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let tools: [[String: Any]] = [
        ["name": "do_task", "description": """
            Give Hansom a task in plain words. It does it on the user's Mac, in their real apps and browser, with their mouse and keyboard, while they watch. \
            Say the goal and what you want to know, not the clicks. Called again it goes on from there: it changes the task under way, or asks more after an answer. \
            It gives the answer, or after 45 seconds how far it is: then call wait. Only the user can answer its questions, on their screen.
            """,
         "inputSchema": ["type": "object", "properties": ["task": ["type": "string"], "new": ["type": "boolean", "description": "Forget what came before."]], "required": ["task"]],
         "annotations": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true]],
        ["name": "wait", "description": "Wait up to 45 seconds more for the task to end.", "inputSchema": ["type": "object", "properties": [:]], "annotations": ["readOnlyHint": true]],
        ["name": "stop", "description": "Stop the task.", "inputSchema": ["type": "object", "properties": [:]], "annotations": ["destructiveHint": false, "openWorldHint": false]],
    ]

    static func allowed(_ store: UserDefaults = .standard) -> Bool { store.object(forKey: "agents") == nil || store.bool(forKey: "agents") }

    private let worker: Worker
    private var listener: NWListener?
    private(set) var connections: [NWConnection] = []

    init(worker: Worker) { self.worker = worker }

    var on = false {
        didSet {
            guard on != oldValue else { return }
            listener?.cancel()
            connections.forEach { $0.cancel() }  // which also stops their task
            (listener, connections) = (nil, [])
            unlink(Self.socket)
            guard on else { return }
            let folder = (Self.socket as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            chmod(folder, 0o700)  // only this user gets to the socket
            let how = NWParameters.tcp
            how.requiredLocalEndpoint = .unix(path: Self.socket)
            listener = try? NWListener(using: how)
            listener?.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                let agent = Agent(c, self)
                connections.append(c)
                c.stateUpdateHandler = { state in
                    switch state {
                    case .failed, .cancelled: agent.gone()
                    default: break
                    }
                }
                c.start(queue: .main)
                agent.read()
            }
            listener?.start(queue: .main)
        }
    }

    /// One agent. When it goes away or calls off its request, its task stops.
    private final class Agent {
        let c: NWConnection, all: Agents, id = UUID()
        var half = Data(), requests: Set<String> = []

        init(_ c: NWConnection, _ all: Agents) { (self.c, self.all) = (c, all) }

        var worker: Worker { all.worker }
        var mine: Bool { worker.agent == id }

        func gone() {
            if mine { worker.stop() }
            all.connections.removeAll { $0 === c }
            c.stateUpdateHandler = nil
        }

        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, ended, error in
                half += data ?? Data()
                while let end = half.firstIndex(of: 10) {
                    let line = half[..<end]
                    half = Data(half[(end + 1)...])
                    if let m = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { got(m) }
                }
                if ended || error != nil || half.count > 1 << 20 { c.cancel() } else { read() }
            }
        }

        func got(_ m: [String: Any]) {
            let given = m["params"] as? [String: Any] ?? [:]
            guard let id = m["id"] else {
                if m["method"] as? String == "notifications/cancelled", let gone = given["requestId"], requests.remove("\(gone)") != nil, mine { worker.stop() }
                return
            }
            guard m["method"] as? String == "tools/call" else { return }
            requests.insert("\(id)")
            Task { @MainActor in
                guard requests.contains("\(id)") else { return }  // called off before it began
                let (text, bad) = await call(given["name"] as? String ?? "", given["arguments"] as? [String: Any] ?? [:])
                requests.remove("\(id)")
                send(["id": id, "result": Agents.said(text, bad)])
            }
        }

        func send(_ m: [String: Any]) {
            c.send(content: Agents.line(m), completion: .idempotent)
        }

        @MainActor func call(_ tool: String, _ given: [String: Any]) async -> (String, Bool) {
            guard all.on else { return ("The user turned this off.", true) }
            if !mine, worker.busy { return ("The user or another agent is using Hansom now. Try again later.", true) }
            switch tool {
            case "do_task":
                let task = (given["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // Where it was, else in Finder: the app in front is the agent's own.
                let before = mine ? worker.app.flatMap { $0.isTerminated ? nil : $0 } : nil
                guard !task.isEmpty, let app = before ?? .finder else { return ("Say what to do.", true) }
                if !mine || given["new"] as? Bool == true { worker.forget() }
                worker.ask(task, in: app, for: id)
            case "wait" where mine: break
            case "stop" where mine: worker.stop()
            default: return ("There is no task of yours.", true)
            }
            let until = Date() + 45  // agents give up after a minute
            while mine, worker.busy, Date() < until { try? await Task.sleep(for: .milliseconds(100)) }
            guard mine else { return ("The user took over.", false) }
            switch worker.phase {
            case .idle: return ("Stopped.", false)
            case .working: return ("Still working: \(worker.doing). Call wait.", false)
            case .paused: return ("Paused: the user is using the Mac. Call wait.", false)
            case .asking(let words): return ("It asks the user: \(words). Call wait.", false)
            case .answer(let text): return (text, false)
            case .problem(let text, _): return (text, true)
            case .stopped: return ("Stopped, by the user or by you.", false)
            }
        }
    }

    private static func said(_ text: String, _ bad: Bool) -> [String: Any] { ["content": [["type": "text", "text": text]], "isError": bad] }

    private static func line(_ m: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: m.merging(["jsonrpc": "2.0"]) { a, _ in a })) ?? Data()) + [10]
    }

    // MARK: Hansom --mcp

    /// What an agent talks to. It says itself what Hansom can do, and opens the app only for
    /// a task: so a session keeps its tools when the app is closed, updated or turned off.
    /// No AppKit here: macOS would take this process for the app.
    private final class Pipe {
        private let queue = DispatchQueue(label: "pipe")
        private var app: Int32?, waiting: [String: Any] = [:]

        func run() -> Never {
            signal(SIGPIPE, SIG_IGN)
            while let text = readLine() {
                autoreleasepool {
                    guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
                    queue.async { self.got(m) }
                }
            }
            exit(0)  // the agent is gone; the app stops its task
        }

        private func got(_ m: [String: Any]) {
            guard let id = m["id"] else {
                if m["method"] as? String == "notifications/cancelled", let gone = (m["params"] as? [String: Any])?["requestId"] { waiting["\(gone)"] = nil }  // wants no answer any more
                return pass(m)
            }
            func answer(_ result: [String: Any]) { tell(["id": id, "result": result]) }
            switch m["method"] as? String {
            case "initialize":
                let asked = (m["params"] as? [String: Any])?["protocolVersion"] as? String ?? ""
                answer(["protocolVersion": Agents.versions.contains(asked) ? asked : Agents.versions[0], "capabilities": ["tools": [:]], "serverInfo": ["name": "hansom", "version": App.number],
                        "instructions": "Hansom uses the apps and websites on the user's Mac like a person. Use it for what has no better way: an app or a site without an API or a tool of its own."])
            case "ping": answer([:])
            case "tools/list": answer(["tools": Agents.tools])
            case "tools/call":
                guard Agents.allowed() else { return answer(Agents.said(Self.off, true)) }
                // Only a task opens it: a stop must not bring back what the user closed.
                let task = (m["params"] as? [String: Any])?["name"] as? String == "do_task"
                if app == nil, task { open() }
                guard app != nil else { return answer(Agents.said(task ? "Hansom did not open. Ask the user to open it." : "There is no task of yours now. If one was under way, some of it may be done.", true)) }
                waiting["\(id)"] = id
                pass(m)
            default: tell(["id": id, "error": ["code": -32601, "message": "Method not found"]])
            }
        }

        private static let off = "Hansom does not take tasks from agents. The user can turn that on in its settings, under Assistants."

        private func tell(_ m: [String: Any]) { try? FileHandle.standardOutput.write(contentsOf: Agents.line(m)) }

        private func pass(_ m: [String: Any]) {
            guard let app else { return }
            Agents.line(m).withUnsafeBytes { all in
                var sent = 0
                while sent < all.count {
                    let n = write(app, all.baseAddress! + sent, all.count - sent)
                    if n <= 0 { return }  // closed: the reader sees that too
                    sent += n
                }
            }
        }

        /// To the app that runs, else to one it opens.
        private func open() {
            app = Self.dial()
            guard app == nil else { return listen() }
            _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-g", Bundle.main.bundlePath])
            for _ in 0..<100 where app == nil {
                usleep(100_000)
                app = Self.dial()
            }
            listen()
        }

        private static func dial() -> Int32? {
            var to = sockaddr_un()
            to.sun_family = sa_family_t(AF_UNIX)
            let path = Array(Agents.socket.utf8)
            guard path.count < MemoryLayout.size(ofValue: to.sun_path) else { return nil }
            let s = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            withUnsafeMutableBytes(of: &to.sun_path) { $0.copyBytes(from: path) }
            let ok = withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } == 0
            if !ok { close(s) }
            return ok ? s : nil
        }

        /// Its answers, until it goes away: then those still waiting are told.
        private func listen() {
            guard let app else { return }
            Thread.detachNewThread { [self] in
                var half = Data(), some = [UInt8](repeating: 0, count: 1 << 16)
                while case let n = read(app, &some, some.count), n > 0 {
                    half += some[..<n]
                    while let end = half.firstIndex(of: 10) {
                        let m = autoreleasepool { try? JSONSerialization.jsonObject(with: half[..<end]) as? [String: Any] }
                        half = Data(half[(end + 1)...])
                        guard let m, let id = m["id"] else { continue }
                        queue.async { if self.waiting.removeValue(forKey: "\(id)") != nil { self.tell(m) } }
                    }
                }
                queue.async {
                    close(app)
                    self.app = nil
                    let why = "Hansom was closed in the middle of the task. Some of it may be done. Do not give it again unless the user asks."
                    self.waiting.values.forEach { self.tell(["id": $0, "result": Agents.said(why, true)]) }
                    self.waiting = [:]
                }
            }
        }
    }

    static func connect() -> Never { Pipe().run() }

    // MARK: telling the agents

    private static var program: String { Bundle.main.executablePath ?? "" }

    /// For an agent that has to be told by hand.
    static var forOthers: String { "{\"mcpServers\": {\"hansom\": {\"command\": \"\(program)\", \"args\": [\"--mcp\"]}}}" }

    private static let telling = DispatchQueue(label: "telling")  // one after another: the last word of the switch counts

    /// Adds Hansom to Claude Code and Codex with their own commands, or takes it out. Gives the names of those that have it now.
    /// Done at each start too, so that an agent installed later gets it; one that has it is left alone.
    static func tell(_ on: Bool, _ done: @escaping ([String]) -> Void) {
        let home = NSHomeDirectory(), folders = ["/.local/bin", "/.claude/local", "/.toolbox/bin"].map { home + $0 } + ["/opt/homebrew/bin", "/usr/local/bin"]
        // Claude Code can have more than one folder of settings, each with its own list.
        let more = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).filter { $0.hasPrefix(".claude") }
            .map { "\(home)/\($0)" }.filter { FileManager.default.fileExists(atPath: $0 + "/.claude.json") }
        telling.async {
            let told = [("Claude Code", "claude", ["--scope", "user"], [home] + more, "/.claude.json"), ("Codex", "codex", [], [home], "/.codex/config.toml")].filter { _, name, scope, places, list in
                guard let tool = folders.map({ "\($0)/\(name)" }).first(where: FileManager.default.isExecutableFile) else { return false }
                // Amazon's build of Claude Code writes its own settings into any folder it is pointed at.
                let places = [tool, URL(fileURLWithPath: tool).resolvingSymlinksInPath().path].contains { $0.contains("/.toolbox/") } ? [home] : places
                func run(_ words: [String], _ place: String) -> Bool {
                    let p = Process()
                    (p.executableURL, p.arguments) = (URL(fileURLWithPath: tool), ["mcp"] + words)
                    (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
                    var with = ProcessInfo.processInfo.environment
                    (with["PATH"], with["CLAUDE_CONFIG_DIR"]) = ((folders + ["/usr/bin", "/bin"]).joined(separator: ":"), place == home ? nil : place)
                    p.environment = with
                    guard (try? p.run()) != nil else { return false }
                    p.waitUntilExit()
                    return p.terminationStatus == 0
                }
                return places.map { place in
                    if on, (try? String(contentsOfFile: place + list, encoding: .utf8))?.contains("\"\(program)\"") == true { return true }
                    _ = run(["remove"] + scope + ["hansom"], place)  // one from before, perhaps of another folder
                    return on && run(["add"] + scope + ["hansom", "--", program, "--mcp"], place)
                }.contains(true)
            }
            DispatchQueue.main.async { done(told.map(\.0)) }
        }
    }
}
