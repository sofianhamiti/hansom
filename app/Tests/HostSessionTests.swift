import AppKit
import Foundation
import Testing
@testable import Hansom

/// No desktop, AX calls, listener, assistant process or provider.
private final class FixtureWindow: HostSurface {
    let localName = "Test window"
    var document = HostDocument("one 🐈 two", selection: NSRange(location: 4, length: 2))!
    var available = true, permitted = true, writes = 0, reads = 0
    var respondsWithoutChanging = false
    var time = 5.0
    func current() -> Bool { available }
    func read() -> HostDocument? {
        reads += 1
        return document
    }
    func replaceSelection(_ replacement: String) -> Bool {
        writes += 1
        if !respondsWithoutChanging {
            let text = try! document.replacing(with: replacement)
            document = HostDocument(text, selection: NSRange(location: 0, length: 0))!
        }
        return true
    }
    func session() -> HostSession {
        HostSession(owner: UUID(), surface: self, permitted: { self.permitted }, clock: { self.time })
    }
}

private func target(_ session: HostSession) throws -> UUID {
    let output = try session.run(.observe(session.id), from: session.owner)
    let object = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: [[String: Any]]])
    let string = try #require(object["items"]?.first?["target"] as? String)
    return try #require(UUID(uuidString: string))
}

@Test func hostToolsAreAnAdditionalOptInAndTakeOnlyGroundedCommands() throws {
    let name = UUID().uuidString, store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    func names() -> [String] { Agents.catalog(store).compactMap { $0["name"] as? String } }
    #expect(names() == ["do_task", "wait", "stop"])
    store.set(true, forKey: "hostControl")
    #expect(Set(names()) == Set(["do_task", "wait", "stop"] + HostCommand.names))
    store.set(true, forKey: "hostOnly")
    #expect(names() == HostCommand.names)
    let edit = try #require(Agents.catalog(store).first { $0["name"] as? String == "host_act" })
    let schema = try #require(edit["inputSchema"] as? [String: Any])
    #expect(schema["required"] as? [String] == ["session", "target", "action", "text"])
    store.set(false, forKey: "agents")
    #expect(names().isEmpty)
    #expect(!Agents.hostAllowed(store))
    #expect(!names().contains("host_act"))

    let ids = ["session": UUID().uuidString, "target": UUID().uuidString]
    let act = ids.merging(["action": "replace_selection", "text": "two\nlines"]) { $1 }
    #expect(throws: Never.self) { try HostCommand("host_act", act) }
    for removed in ["scroll_forward", "scroll_back"] {
        #expect(throws: Refused.self) { try HostCommand("host_act", ids.merging(["action": removed]) { $1 }) }
    }
    for extra in ["x", "y", "pid", "window", "keys", "confirmed", "script"] {
        #expect(throws: Refused.self) { try HostCommand("host_act", act.merging([extra: "x"]) { $1 }) }
    }
    #expect(throws: Refused.self) { try HostCommand("host_start", ["app": "/bin/sh"]) }
    #expect(throws: Refused.self) { try HostCommand("host_observe", ["session": 0]) }
    #expect(throws: Refused.self) { try HostCommand("host_act", ids.merging(["action": "keys"]) { $1 }) }
    #expect(throws: Refused.self) { try HostCommand("host_act", act.merging(["text": "\u{0}"]) { $1 }) }
    #expect(throws: Refused.self) { try HostCommand("host_act", act.merging(["text": String(repeating: "a", count: HostDocument.limit + 1)]) { $1 }) }
}

@Test func hostCannotReadBeforeApprovalOrAcrossConnections() throws {
    let window = FixtureWindow(), other = UUID(), session = window.session()
    #expect(throws: Refused.self) { try session.run(.observe(session.id), from: session.owner) }
    session.approve()
    #expect(throws: Refused.self) { try session.run(.observe(session.id), from: other) }
    #expect(throws: Refused.self) { try session.run(.observe(UUID()), from: session.owner) }
    #expect(window.reads == 0)
    let token = try target(session)
    #expect(throws: Refused.self) { try session.run(.act(session.id, token, "x"), from: other) }
    #expect(window.writes == 0)
    let action = HostCommand.act(session.id, token, "cat")
    _ = try session.run(action, from: session.owner)
    #expect(window.document.text == "one cat two")
    #expect(throws: Refused.self) { try session.run(action, from: session.owner) }
    #expect(window.writes == 1)
}

@Test func hostAcceptsAnUnchangedObservationAfterAThinkingDelay() throws {
    let window = FixtureWindow(), session = window.session()
    session.approve()
    let token = try target(session)
    window.time += 180
    _ = try session.run(.act(session.id, token, "cat"), from: session.owner)
    #expect(window.document.text == "one cat two")
}

@Test func hostRevokesChangedDocumentOrSelection() throws {
    for changeText in [false, true] {
        let window = FixtureWindow(), session = window.session()
        session.approve()
        let token = try target(session)
        window.document = changeText ? HostDocument("different", selection: window.document.selection)! : HostDocument(window.document.text, selection: NSRange(location: 0, length: 0))!
        #expect(throws: Refused.self) { try session.run(.act(session.id, token, "x"), from: session.owner) }
        #expect(throws: Refused.self) { try target(session) }
        #expect(window.writes == 0)
    }
}

@Test func hostTargetsCannotBeReplayedOrMovedIntoAnotherWindow() throws {
    let window = FixtureWindow(), session = window.session()
    session.approve()
    func edit(_ id: UUID) throws { _ = try session.run(.act(session.id, id, "x"), from: session.owner) }
    let old = try target(session)
    _ = try target(session)
    #expect(throws: Refused.self) { try edit(old) }
    let denied = try target(session)
    window.permitted = false
    #expect(throws: Refused.self) { try edit(denied) }
    window.permitted = true
    let replacedWindow = try target(session)
    window.available = false
    #expect(throws: Refused.self) { try edit(replacedWindow) }
    window.available = true
    session.approve()
    #expect(throws: Refused.self) { try target(session) }
    #expect(window.writes == 0)
}

@Test func hostEditRequiresReadbackAndDoesNotRetry() throws {
    let window = FixtureWindow(), session = window.session()
    session.approve()
    let token = try target(session)
    window.respondsWithoutChanging = true
    let action = HostCommand.act(session.id, token, "new text")
    #expect(throws: Refused.self) { try session.run(action, from: session.owner) }
    #expect(throws: Refused.self) { try session.run(action, from: session.owner) }
    #expect(window.writes == 1)
    #expect(throws: Refused.self) { try target(session) }
    let next = window.session()
    next.approve()
    let cancelled = try target(next)
    next.revoke()
    next.approve()
    #expect(throws: Refused.self) { try next.run(.act(next.id, cancelled, "x"), from: next.owner) }
    #expect(window.writes == 1)
}

@Test func hostDocumentPolicyRequiresASupportedFile() {
    let editor = [["CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.plain-text"]]] as [[String: Any]]
    #expect(HostWindow.documentAllowed("file:///tmp/notes.txt", systemTextEdit: false, types: editor))
    #expect(!HostWindow.documentAllowed("file:///tmp/notes.txt", systemTextEdit: false, types: []))
    #expect(!HostWindow.documentAllowed("https://example.com/notes.txt", systemTextEdit: true, types: editor))
    #expect(!HostWindow.documentAllowed("file:///tmp/script.swift", systemTextEdit: false, types: editor))
    #expect(!HostWindow.documentAllowed("", systemTextEdit: false, types: editor))
    #expect(HostWindow.documentAllowed("", systemTextEdit: true, types: []))
    #expect(HostDocument("🐈", selection: NSRange(location: 1, length: 0)) == nil)
    #expect(HostDocument("a", selection: NSRange(location: Int.max, length: 1)) == nil)
}

@Test func hostSessionTimesOutEvenWithAValidTarget() throws {
    let window = FixtureWindow(), session = window.session()
    session.approve()
    window.time += 590
    let id = try target(session)
    window.time += 11
    #expect(throws: Refused.self) { try session.run(.act(session.id, id, "x"), from: session.owner) }
    #expect(window.writes == 0)
}


@Test func hostInputStaysInTheHostAndEditorInputTakesOver() throws {
    let editor: pid_t = 40001, host: pid_t = 40002
    let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
    let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 16, keyDown: true))
    func ends(_ act: UserInput.Act, _ event: CGEvent, _ pid: pid_t, bar: Bool = false, stop: Bool = false) -> Bool {
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        return UserInput.endsHost(act, event: event, editor: editor, overBar: bar, overStop: stop, hasKeyWindow: false, frontmost: editor)
    }
    #expect(!ends(.clicked, click, host))
    #expect(!ends(.typed, key, host))
    #expect(!ends(.moved, click, editor))
    let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
    #expect(!ends(.acted, scroll, editor))
    #expect(ends(.clicked, click, editor))
    #expect(ends(.typed, key, editor))
    #expect(ends(.escapedTwice, key, host))
    #expect(!ends(.clicked, click, getpid(), bar: true))
    #expect(ends(.clicked, click, getpid(), bar: true, stop: true))
}

@Test func hostApprovalKeysFollowTheKeyWindowBeforeTheFrontmostApp() throws {
    let editor: pid_t = 40001
    var rule = UserInput.Rule()
    for code: CGKeyCode in [48, 36] {  // Tab and Return navigate and activate the rendered approval.
        let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
        let classified = rule.act(.keyDown, key: Int64(code), flags: [], to: .zero, at: 1)
        let act = try #require(classified)
        func ends(_ act: UserInput.Act, barIsKey: Bool) -> Bool {
            UserInput.endsHost(act, event: key, editor: editor, overBar: false, overStop: false, hasKeyWindow: barIsKey, frontmost: editor)
        }
        key.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        #expect(!ends(act, barIsKey: true))
        #expect(ends(act, barIsKey: false))
        #expect(ends(.escapedTwice, barIsKey: true))
        key.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(editor))
        #expect(ends(act, barIsKey: true))
    }
}
