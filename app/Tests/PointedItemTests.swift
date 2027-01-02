import AppKit
import Testing
@testable import Hansom

struct PointedItemTests {
    private let location = PointedItem.Location(pid: 193, window: 502,
                                               windowFrame: CGRect(x: 10, y: 20, width: 512, height: 400),
                                               objectFrame: CGRect(x: 50, y: 80, width: 84, height: 28))
    private let content = PointedItem.Content(role: "AXTextField", label: "Address", text: "Unit 4", selection: false, complete: true)

    @Test func testTargetBoundToWindowGeometryNodeValueAndPermission() {
        func same(_ new: PointedItem.Location, _ value: PointedItem.Content, allowed: Bool = true, node: Bool = true) -> Bool {
            PointedItem.stillMatches(location, new, was: content, is: value, sameNode: node, allowed: allowed)
        }
        #expect(same(location, content))
        let moved = PointedItem.Location(pid: location.pid, window: location.window,
                                         windowFrame: location.windowFrame.offsetBy(dx: 15, dy: 0), objectFrame: location.objectFrame)
        #expect(!same(moved, content))
        var anotherDocument = location
        anotherDocument.document = "Another document"
        #expect(!same(anotherDocument, content))
        #expect(!same(location, content, allowed: false))
        #expect(!same(location, content, node: false))
        let changed = PointedItem.Content(role: content.role, label: content.label, text: "Other", selection: false, complete: true)
        #expect(!same(location, changed))
    }

    @Test func revalidationLooksThroughOnlyTheSelectionsOwnPanels() {
        let at = CGPoint(x: 10, y: 10)
        func window(_ owner: pid_t, _ number: Int) -> [String: Any] {
            [kCGWindowOwnerPID as String: owner, kCGWindowNumber as String: number,
             kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 20, height: 20).dictionaryRepresentation]
        }
        let ourPID = getpid(), otherPID = ourPID + 1
        let bar = window(ourPID, 1), picker = window(ourPID, 2), outline = window(ourPID, 3)
        let target = window(otherPID, 4)
        func first(_ windows: [[String: Any]]) -> Int? {
            PointedItem.window(at: at, in: windows, ignoringPanels: [1, 2, 3])?[kCGWindowNumber as String] as? Int
        }
        #expect(first([picker, outline, bar, target]) == 4)
        #expect(first([picker, window(ourPID, 5), target]) == 5)
        #expect(first([bar, outline, window(otherPID, 2), target]) == 2)
    }

    @Test func dockLayerYieldsOnlyToTheWindowThatWouldReceiveTheClick() throws {
        let dock = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first)
        func window(_ owner: pid_t, _ number: Int, _ level: Int = 0) -> [String: Any] {
            [kCGWindowOwnerPID as String: owner, kCGWindowNumber as String: number,
             kCGWindowLayer as String: level, kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 40, height: 40).dictionaryRepresentation]
        }
        let layer = Int(CGWindowLevelForKey(.dockWindow))
        let picker = window(getpid(), 1), overlay = window(dock.processIdentifier, 2, layer), target = window(123, 3)
        func selected(_ windows: [[String: Any]], _ receiver: Int) -> Int? {
            PointedItem.window(at: CGPoint(x: 10, y: 10), in: windows, ignoringPanels: [1]) { _, below in
                below == 0 ? 1 : receiver
            }?[kCGWindowNumber as String] as? Int
        }
        #expect(selected([picker, overlay, target], 3) == 3)
        #expect(selected([picker, overlay, target], 2) == 2)
        #expect(selected([picker, overlay, target], 0) == 2)
        #expect(selected([picker, overlay, window(321, 4), target], 3) == 2)
        #expect(selected([picker, window(.max, 4, layer), target], 3) == 4)  // no real process, or it could be the Dock
        #expect(selected([window(321, 1), overlay, target], 3) == 1)
    }

    @Test func testSecureAndProtectedAncestorsRejectAllRoles() {
        #expect(AXNode.mayReadContent(role: "AXTextField", subrole: "", protected: false))
        #expect(!AXNode.mayReadContent(role: "AXTextField", subrole: "AXSecureTextField", protected: false))
        #expect(!AXNode.mayReadContent(role: "AXSecureTextField", subrole: "", protected: false))
        #expect(!AXNode.mayReadContent(role: "AXGroup", subrole: "", protected: true))
        #expect(!AXNode.mayReadContent(role: "", subrole: "", protected: false))
    }

    /// Accessibility queries only windows created in this test process.
    @MainActor @Test func nativeSelectionExcludesAdjacentAndProtectedContent() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let id = "point-fixture-\(UUID())"
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 320, height: 180),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.title = id
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        text.string = "Before selected after."
        text.setSelectedRange(NSRange(location: 7, length: 8))
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 125, width: 300, height: 25))
        password.stringValue = "synthetic secret"
        window.contentView!.addSubview(text)
        window.contentView!.addSubview(password)
        window.orderBack(nil)
        defer { window.close() }
        let observations = try await Task.detached {
            let own = AXNode(pid: getpid())
            let root = try #require(own.allWindows.first { $0.title == id })
            var pending = root.children
            var found: PointedItem.Content?, secureFound = false, secureRead = false, wrongWindowRead = false
            while let node = pending.popLast() {
                if node.isSecure {
                    secureFound = true
                    secureRead = PointedItem.read(node, window: root) != nil
                } else if node.role == "AXTextArea" {
                    found = PointedItem.read(node, window: root)
                    wrongWindowRead = PointedItem.read(node, window: AXNode(AXUIElementCreateSystemWide())) != nil
                } else {
                    pending.append(contentsOf: node.children)
                }
            }
            return (found, secureFound, secureRead, wrongWindowRead)
        }.value
        let selected = try #require(observations.0)
        #expect(selected.text == "selected" && selected.selectedRange == NSRange(location: 7, length: 8))
        #expect(observations.1 && !observations.2 && !observations.3)
    }

    @MainActor @Test func blockedAppOffersAccessOnlyAfterExplicitChoice() throws {
        let suite = "point-permission-" + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let settings = Settings(store: prefs), point = Pointing()
        let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let capture: (CGPoint) throws -> PointedItem = { _ in
            try PointedItem.checkAccess(to: editor, using: settings.access)
            throw Refused("Test fixture expected a disabled app.")
        }

        point.arm()
        point.mode = .search
        point.pick(at: .zero, capture: capture)
        #expect(point.mode == .ask)
        #expect(point.recovery == .app(editor))
        #expect(point.message.contains("TextEdit"))
        #expect(!point.armed)
        #expect(!settings.access.allows(editor))
        point.clear()
        #expect(point.recovery == nil && !settings.access.allows(editor))

        point.arm()
        point.pick(at: .zero, capture: capture)
        point.recover(settings: settings) { Issue.record("App access opened the model settings.") }
        #expect(settings.access.allows(editor))
        #expect(point.armed && point.item == nil && point.recovery == nil)
        #expect(point.message.isEmpty)

        let dock = URL(fileURLWithPath: "/System/Library/CoreServices/Dock.app")
        point.pick(at: .zero) { _ in throw Refused("App is off", app: dock) }
        #expect(point.recovery == nil && !settings.access.allows(dock))

        let locked = URL(fileURLWithPath: "/Applications/1Password.app")
        do {
            try PointedItem.checkAccess(to: locked, using: settings.access)
            Issue.record("A protected app was allowed.")
        } catch let refusal as Refused {
            #expect(refusal.app == nil)
        }
    }

    @Test func testQueryContainsOnlyReviewedTerms() throws {
        let selection = PointedItem.Content(role: "AXTextArea", label: "Unrelated page title", text: "  C++ & privacy  ", selection: true, complete: true)
        #expect(selection.suggestedTerms == "C++ & privacy")
        let passage = PointedItem.Content(role: "AXStaticText", label: "", text: String(repeating: "word ", count: 90), selection: false, complete: true)
        #expect(passage.suggestedTerms.isEmpty)
        #expect(passage.referent["selection"] == "")
        let unselected = PointedItem.Content(role: "AXTextField", label: "", text: "private unselected field", selection: false, complete: true)
        #expect(unselected.suggestedTerms.isEmpty && unselected.referent["selection"] == "")
        #expect(selection.referent["selection"] == selection.text)
        let search = try #require(Pointing.searchURL(terms: "  C++ & privacy  "))
        let url = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false))
        #expect(url.host == "www.google.com")
        #expect(url.queryItems == [URLQueryItem(name: "q", value: "C++ & privacy")])
        #expect(search.absoluteString.contains("C%2B%2B"))
        #expect(Pointing.searchURL(terms: " ") == nil)
        #expect(Pointing.searchURL(terms: String(repeating: "x", count: 161)) == nil)
    }

    @Test func correctionFirstActionRequiresTheLiveNumberedNode() {
        #expect(Worker.canStartCorrection(action: "press", sameNode: true, sameApp: true, current: true))
        for action in ["click", "open", "keys", "scroll", "drag"] {
            #expect(!Worker.canStartCorrection(action: action, sameNode: true, sameApp: true, current: true))
        }
        #expect(!Worker.canStartCorrection(action: "press", sameNode: false, sameApp: true, current: true))
        #expect(!Worker.canStartCorrection(action: "type", sameNode: true, sameApp: false, current: true))
        #expect(!Worker.canStartCorrection(action: "focus", sameNode: true, sameApp: true, current: false))
    }

    @MainActor @Test func pointDraftAndReplyBelongToTheOriginallySelectedItem() {
        let p = Pointing()
        let item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()), place: location, content: content, appName: "Fixture", editable: true)
        for mode in [Pointing.Mode.ask, .edit] {
            p.item = item
            p.mode = mode
            p.draft = "Shorten this"
            let id = p.beginRequest()
            #expect(p.draft.isEmpty)
            p.received(["id": id.uuidString, "text": "Unit four"], mayShow: { _ in true })
            #expect(mode == .edit ? p.proposal == "Unit four" : p.message == "Unit four")
            #expect(p.draft.isEmpty)
            p.clear()
        }
        p.item = item
        p.draft = "Keep my failed edit"
        let failed = p.beginRequest()
        p.received(["id": failed.uuidString, "problem": "Model unavailable"], mayShow: { _ in true })
        #expect(p.draft == "Keep my failed edit")
        let revoked = p.beginRequest()
        p.received(["id": revoked.uuidString, "text": "private"], mayShow: { _ in false })
        #expect(p.item == nil && p.proposal == nil && !p.message.contains("private"))
    }

    @MainActor @Test func removingAPointNeverTurnsItsInstructionIntoADesktopTask() {
        let suite = "point-draft-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set("profile", forKey: "aws")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: folder))
        let bar = HiddenBar(worker: worker, voice: FakeVoice(home: folder), settings: { _ in })
        let p = worker.pointing
        bar.model.text = "original draft"
        p.arm()
        bar.dismissPoint()
        #expect(bar.input == "original draft")
        p.item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()), place: location, content: content, appName: "Fixture", editable: true)
        bar.focusPoint()
        #expect(bar.input == "original draft" && bar.model.text.isEmpty)
        bar.input = "make it shorter"
        _ = p.beginRequest()
        #expect(bar.inputWords.isEmpty)
        p.failed("Try again")
        #expect(bar.input == "make it shorter" && bar.model.text.isEmpty)
        bar.dismissPoint()
        bar.send()
        #expect(bar.input.isEmpty && worker.phase == .idle)
    }

    @MainActor @Test func aNewSelectionUsesTheChosenRecipientWithoutSendingAnything() throws {
        let suite = "point-site-" + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let point = Pointing(store: store)
        #expect(point.destination == .hansom)
        point.destination = .claude
        point.arm()
        point.clear()
        point.arm()
        #expect(point.pending == nil && point.destination == .claude)
        #expect(Pointing(store: store).destination == .claude)
        store.set("invalid", forKey: "point destination")
        #expect(Pointing(store: store).destination == .hansom)
    }

    @MainActor @Test func askingWhileSpeakingFinishesTheSpokenQuestion() async throws {
        let fixture = "point-voice-" + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: fixture))
        defer { store.removePersistentDomain(forName: fixture) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(fixture)
        let voice = FakeVoice(home: folder), worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: folder))
        let bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
        worker.pointing.item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()), place: location,
                                           content: content, appName: "Fixture", editable: false)
        worker.pointing.draft = "Explain"
        voice.says = "the red wheel"
        voice.listen()
        bar.send()
        for _ in 0..<50 where voice.listening { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!voice.listening)
        #expect(worker.pointing.draft == "Explain the red wheel")
        #expect(worker.phase == .idle)
    }

    @MainActor @Test func adjustingWhileSpeakingPreservesTheQuestion() async throws {
        let suite = "point-adjust-voice-" + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let voice = FakeVoice(home: folder), worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: folder))
        let bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
        let point = worker.pointing
        let item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()), place: location, content: content, appName: "Fixture", editable: false)
        point.arm()
        point.pick(at: .zero, region: location.objectFrame) { _ in item }
        bar.input = "Explain"
        bar.hold()
        voice.says = "the red wheel"
        bar.changingPointRectangle()
        #expect(voice.listening && point.item == nil)
        bar.release()
        for _ in 0..<50 where voice.listening { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!bar.model.held && !voice.listening && bar.model.text.isEmpty)
        #expect(point.pending == nil && point.draft == "Explain the red wheel")
        point.pick(at: .zero, region: location.objectFrame) { _ in item }
        bar.focusPoint()
        #expect(bar.input == "Explain the red wheel")
    }

    @MainActor @Test func aMismatchedPointKeepsTheTaskPausedForClarification() {
        let suite = "point-clarification-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set("profile", forKey: "aws")
        let worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: FileManager.default.temporaryDirectory.appendingPathComponent(suite)))
        (worker.phase, worker.known) = (.working, true)
        worker.pauseForPointClarification()
        worker.goOn()
        #expect(worker.phase == .paused(goesOn: nil) && worker.known && worker.busy)
        #expect(worker.correctionProblem?.contains("Point again") == true)
        worker.stop()
        #expect(worker.correctionProblem == nil)
    }

    @Test func testOnlyCompleteEditableFieldsCanBeReplaced() {
        #expect(content.editAttribute == kAXValueAttribute)
        for role in ["AXButton", "AXSecureTextField", "AXWindow"] {
            let target = PointedItem.Content(role: role, label: "", text: "", selection: false, complete: true)
            #expect(target.editAttribute == nil)
        }
        #expect(PointedItem.Content(role: "AXTextArea", label: "", text: "partial", selection: false, complete: false).editAttribute == nil)
        var selected = PointedItem.Content(role: "AXTextArea", label: "", text: "May", selection: true, complete: true)
        #expect(selected.editAttribute == nil)
        selected.selectedRange = NSRange(location: 5, length: 3)
        #expect(selected.editAttribute == kAXSelectedTextAttribute)
        #expect(Set(selected.payload.keys) == ["role", "text", "label"])
    }
}
