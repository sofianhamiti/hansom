import AppKit
import Network
import Vision
import Testing
@testable import Hansom

private struct PilotError: Error, CustomStringConvertible { let description: String; init(_ description: String) { self.description = description } }

/// A real MCP client of the test worker. The socket lives in a private temporary directory.
private final class PilotClient {
    let connection: NWConnection
    private var sequence = 0
    init(_ path: String) {
        connection = NWConnection(to: .unix(path: path), using: .tcp)
        connection.start(queue: .global())
    }

    func call(_ name: String, _ args: [String: Any], expectError: Bool = false) async throws -> String {
        sequence += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": sequence, "method": "tools/call", "params": ["name": name, "arguments": args]]
        let wire = try JSONSerialization.data(withJSONObject: message) + [10]
        return try await withCheckedThrowingContinuation { reply in
            let lock = NSLock()
            var settled = false
            func finish(_ result: Result<String, Error>) {
                lock.withLock {
                    guard !settled else { return }
                    settled = true
                    reply.resume(with: result)
                }
            }
            func receive(_ partial: Data) {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { next, _, done, error in
                    let data = partial + (next ?? Data())
                    if let end = data.firstIndex(of: 10) {
                        do {
                            let object = try JSONSerialization.jsonObject(with: data[..<end]) as? [String: Any]
                            guard let result = object?["result"] as? [String: Any], let payload = result["content"] as? [[String: Any]], let text = payload.first?["text"] as? String
                            else { throw PilotError("Malformed response to " + name) }
                            guard result["isError"] as? Bool == expectError else { throw PilotError(name + " returned unexpected status: " + text) }
                            finish(.success(text))
                        } catch { finish(.failure(error)) }
                    } else if done || error != nil { finish(.failure(PilotError("Socket closed during " + name))) }
                    else { receive(data) }
                }
            }
            connection.send(content: wire, completion: .contentProcessed { error in
                if let error { finish(.failure(error)) } else { receive(Data()) }
            })
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { finish(.failure(PilotError("Timed out waiting for " + name))) }
        }
    }
}

/// Run alone on a Mac with Accessibility and Screen Recording. The caller creates a uniquely
/// marked disposable .txt file in a private temporary directory. Only that file and the new
/// untitled window created while it has focus may be changed or closed.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_NATIVE_HOST_FILE"] != nil))
@MainActor func nativeHostEditsSavedAndUnsavedTextEditDocuments() async throws {
    try await runDocumentPilot(handoff: false)
}

/// Exercises the visible local approval and a host text field without activating TextEdit.
/// A test relay can route the owning connection through a real CLI's local tool-call API.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HOST_HANDOFF_FILE"] != nil))
@MainActor func nativeHostHandsOffAnApprovedDocument() async throws {
    try await runDocumentPilot(handoff: true)
}

@MainActor private func runDocumentPilot(handoff: Bool) async throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env[handoff ? "HANSOM_HOST_HANDOFF_FILE" : "HANSOM_NATIVE_HOST_FILE"] else { return }
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let stem = url.deletingPathExtension().lastPathComponent
    guard stem.range(of: #"^Hansom-pilot-[0-9a-f]{12}$"#, options: .regularExpression) != nil,
          url.pathExtension == "txt", url.deletingLastPathComponent().lastPathComponent.hasPrefix("hansom-host-native-"),
          url.path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/")
    else { throw PilotError("Expected a uniquely named disposable file under the temporary directory.") }
    let marker = String(stem.suffix(12)), original = "Hansom fixture " + marker + " | cat | saved"
    guard try String(contentsOf: url, encoding: .utf8) == original else { throw PilotError("Disposable file contents did not match.") }

    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    let defaults = UserDefaults.standard, old = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    let options: [String: Any] = ["agents": true, "hostControl": true, "hostOnly": true, "everyApp": false, "appsOn": ["com.apple.TextEdit"], "provider": Settings.Provider.local.rawValue]
    defaults.setVolatileDomain(old.merging(options) { _, new in new }, forName: UserDefaults.argumentDomain)
    defer { defaults.setVolatileDomain(old, forName: UserDefaults.argumentDomain) }
    let suite = "hansom-pilot-" + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.setVolatileDomain(options, forName: UserDefaults.argumentDomain)
    let setup = Setup(settings: Settings(store: prefs))
    setup.refresh()
    guard setup.allowed else { throw PilotError("Missing Mac permission on the test runner.") }
    let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
    let socket: String
    if let home = env["HANSOM_HOST_CLIENT_HOME"] {
        let temporary = URL(fileURLWithPath: home).standardizedFileURL
        guard temporary.deletingLastPathComponent().path == "/tmp", temporary.lastPathComponent.hasPrefix("hansom-cli-") else {
            throw PilotError("A CLI pilot requires a dedicated temporary home.")
        }
        socket = temporary.appendingPathComponent("Library/Application Support/Hansom/mcp").path
    } else {
        socket = folder.appendingPathComponent("mcp").path
    }
    let worker = Worker(setup: setup, harness: Harness(logs: folder.appendingPathComponent("logs")))
    let previousApp = NSWorkspace.shared.frontmostApplication
    let bar = Bar(worker: worker, voice: Voice(home: folder.appendingPathComponent("voice")), settings: { _ in })
    let hostPanel = NSPanel(contentRect: NSRect(x: 40, y: 60, width: 210, height: 55), styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
    hostPanel.title = "Hansom pilot host"
    let field = NSTextField(frame: NSRect(x: 12, y: 12, width: 180, height: 28))
    hostPanel.contentView?.addSubview(field)
    defer {
        bar.orderOut(nil)
        hostPanel.orderOut(nil)
        if [.current, NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first].contains(NSWorkspace.shared.frontmostApplication) {
            previousApp?.activate()
        }
    }
    let agents = Agents(worker: worker, socketPath: socket)
    agents.on = true
    defer { agents.on = false; worker.quit(); try? FileManager.default.removeItem(at: folder) }
    try await Task.sleep(for: .milliseconds(200))
    let client = PilotClient(env["HANSOM_HOST_CLIENT_SOCKET"] ?? socket), outsider = PilotClient(socket)
    defer { client.connection.cancel(); outsider.connection.cancel() }

    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = !handoff
    let app = try await NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: configuration)
    let root = AXNode(pid: app.processIdentifier)
    AXUIElementSetMessagingTimeout(root.element, 0.3)

    func until<T>(_ description: String, _ check: () -> T?) async throws -> T {
        let end = Date() + 4
        repeat {
            if let result = check() { return result }
            try await Task.sleep(for: .milliseconds(50))
        } while Date() < end
        throw PilotError(description)
    }
    func bound(_ window: AXNode) -> AXNode? {
        guard root.node(kAXFocusedWindowAttribute).map(window.same) == true, let node = root.focused,
              node.role == "AXTextArea", node.node(kAXWindowAttribute).map(window.same) == true else { return nil }
        return node
    }
    func documentURL(_ window: AXNode) -> URL? {
        let d = window.attr(kAXDocumentAttribute)
        return (d as? URL ?? (d as? String).flatMap(URL.init(string:)))?.resolvingSymlinksInPath()
    }
    func fileCommand(_ key: String, in window: AXNode) throws {
        guard root.node(kAXFocusedWindowAttribute).map(window.same) == true, documentURL(window) == url,
              let menu = root.node(kAXMenuBarAttribute)?.children.first(where: { $0.title == "File" })?.children.first,
              let command = menu.children.first(where: { $0.string(kAXMenuItemCmdCharAttribute).uppercased() == key && $0.attr(kAXMenuItemCmdModifiersAttribute) as? Int == 0 }),
              command.enabled, command.press() else { throw PilotError("TextEdit did not accept its File menu command " + key) }
    }

    /// SwiftPM has a CFRunLoop, without the NSApplication.run() that dispatches a GUI app's events.
    /// Exercise the rendered window directly and keep fixture events inside this process.
    func localClick(_ point: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }
    func approveInBar() async throws {
        guard bar.isVisible, let host = bar.contentView, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw PilotError("The fixture bar is not visible.") }
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage else { throw PilotError("Cannot inspect the fixture bar.") }
        let recognize = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: image).perform([recognize])
        guard let at = recognize.results?.first(where: { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces) == "Allow Access" })?.boundingBox else {
            throw PilotError("Could not locate the rendered Allow Access text inside the fixture bar.")
        }
        let point = CGPoint(x: at.midX * host.bounds.width, y: (host.isFlipped ? 1 - at.midY : at.midY) * host.bounds.height)
        try localClick(host.convert(point, to: nil), in: bar)
        _ = try await until("Rendered Allow Access did not approve the session.") { worker.phase == .working ? true : nil }
    }
    func useHostPanel() async throws {
        hostPanel.makeKeyAndOrderFront(nil)
        hostPanel.makeFirstResponder(field)
        field.stringValue = ""
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hostPanel.windowNumber, context: nil, characters: "y", charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16))
            hostPanel.sendEvent(event)
        }
        _ = try await until("The disposable host input did not receive its key.") { field.stringValue.lowercased().contains("y") ? true : nil }
        guard worker.phase == .working else { throw PilotError("Input to the host interrupted its document session.") }
        hostPanel.orderOut(nil)
    }

    func exercise(_ window: AXNode, initial: String, variant: String) async throws -> String {
        let node = try #require(bound(window))
        guard node.value == initial else { throw PilotError("Only the fixture document may be edited.") }
        var range = CFRange(location: (initial as NSString).range(of: "cat").location, length: 3)
        let selection = try #require(AXValueCreate(.cfRange, &range))
        guard node.set(kAXSelectedTextRangeAttribute, selection), node.string(kAXSelectedTextAttribute) == "cat" else { throw PilotError("Cannot select fixture text.") }
        let started = try await client.call("host_start", ["app": "com.apple.TextEdit"])
        let session = try #require(worker.host)
        guard case .asking(let question) = worker.phase, question.contains(session.code), question.contains(window.title), started.contains(session.id.uuidString) else {
            throw PilotError("Window and matching code were missing from the approval.")
        }
        let request = try #require(worker.pendingQuestion)
        let id = session.id.uuidString
        _ = try await outsider.call("host_observe", ["session": id], expectError: true)
        _ = try await client.call("host_act", ["session": id, "target": UUID().uuidString, "action": "replace_selection", "text": "unexpected"], expectError: true)
        try await Task.sleep(for: .milliseconds(600))
        if handoff { try await approveInBar() } else { worker.answer(true, for: request) }
        func observe() async throws -> [String: Any] {
            let response = try await client.call("host_observe", ["session": id])
            let object = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: [[String: Any]]]
            return try #require(object?["items"]?.first(where: { $0["role"] as? String == "document" }))
        }
        let item = try await observe()
        guard item["text"] as? String == initial, item["selectionUTF16"] as? [Int] == [range.location, 3], let target = item["target"] as? String else { throw PilotError("Observation disagreed with the independent fixture.") }
        if handoff { try await useHostPanel() }
        let action: [String: Any] = ["session": id, "target": target, "action": "replace_selection", "text": "🐈"]
        _ = try await client.call("host_act", action)
        _ = try await client.call("host_act", action, expectError: true)
        let expected = initial.replacingOccurrences(of: "cat", with: "🐈")
        let updated = try await observe()
        guard bound(window)?.value == expected, updated["text"] as? String == expected else { throw PilotError("Independent text and host observation did not match the expected edit.") }
        if !handoff {
            _ = try await client.call("host_stop", ["session": id])
        } else {
            // Move the selection in this exact editor, without a global desktop event.
            var caret = CFRange(location: 0, length: 0)
            let value = try #require(AXValueCreate(.cfRange, &caret))
            guard node.set(kAXSelectedTextRangeAttribute, value), node.selectedRange == NSRange(location: 0, length: 0) else {
                throw PilotError("The fixture editor did not accept a selection change.")
            }
            let rejection = try await client.call("host_observe", ["session": id], expectError: true)
            guard rejection.contains("selection changed") else { throw PilotError("The selection change did not produce the expected refusal.") }
            _ = try await until("An outside change to the editor selection did not release the session.") { worker.host == nil ? true : nil }
        }
        _ = try await client.call("host_observe", ["session": id], expectError: true)
        guard !worker.harness.running, !worker.busy else { throw PilotError("Unexpected planner or active session.") }
        let approval = handoff ? "rendered approval and host-panel typing" : "local approval"
        print("Native MCP pilot: " + variant + " passed " + approval + ", observed selection, edit/readback, replay rejection and release.")
        return expected
    }

    let saved: AXNode = try await until("Disposable saved window did not gain focus.") {
        guard let window = root.node(kAXFocusedWindowAttribute), documentURL(window) == url, bound(window) != nil else { return nil }; return window
    }
    let edited = try await exercise(saved, initial: original, variant: "saved")
    if handoff {
        guard documentURL(saved) == url, bound(saved)?.value == edited, saved.node(kAXCloseButtonAttribute)?.press() == true else {
            throw PilotError("Could not close the disposable handoff document.")
        }
        return
    }
    try fileCommand("S", in: saved)
    _ = try await until("Saved file did not contain verified text.") { (try? String(contentsOf: url, encoding: .utf8)) == edited ? true : nil }
    let before = root.allWindows
    try fileCommand("N", in: saved)
    let untitled: AXNode = try await until("A distinct, empty untitled window did not open.") {
        guard let w = root.node(kAXFocusedWindowAttribute), !before.contains(where: w.same), documentURL(w) == nil, bound(w)?.value == "" else { return nil }
        return w
    }
    let fresh = "Hansom fixture " + marker + " | cat | unsaved"
    let editor = try #require(bound(untitled))
    guard editor.set(kAXSelectedTextAttribute, fresh as CFString), editor.value == fresh else { throw PilotError("Could not seed the new untitled fixture.") }
    let endText = try await exercise(untitled, initial: fresh, variant: "unsaved")
    guard bound(untitled)?.value == endText, untitled.node(kAXCloseButtonAttribute)?.press() == true else { throw PilotError("Could not close the test’s untitled document.") }
    let discard: AXNode = try await until("Expected discard sheet on the test’s untitled window.") {
        guard let sheet = untitled.children.first(where: { $0.role == "AXSheet" }) else { return nil }
        var nodes = [sheet]
        for _ in 0..<5 {
            if let button = nodes.first(where: { $0.role == "AXButton" && ["Delete", "Don’t Save", "Don't Save"].contains($0.title) }) { return button }
            nodes = nodes.flatMap(\.children)
        }
        return nil
    }
    guard discard.press() else { throw PilotError("Could not discard the test’s untitled document.") }
    _ = try await until("The untitled fixture remained open.") { !root.allWindows.contains(where: untitled.same) ? true : nil }
    guard documentURL(saved) == url, saved.node(kAXCloseButtonAttribute)?.press() == true else { throw PilotError("Could not close the test’s saved document.") }
}
