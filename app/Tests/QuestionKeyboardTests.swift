import AppKit
import Carbon
import Testing
@testable import Hansom

@MainActor @Suite(.serialized) struct QuestionKeyboardTests {
    private func panel() -> (HiddenBar, Worker) {
        _ = NSApplication.shared
        let name = "HansomQuestionTests-" + UUID().uuidString
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let worker = Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: name)!)), harness: Harness(logs: scratch))
        let bar = HiddenBar(worker: worker, voice: FakeVoice(home: scratch), settings: { _ in })
        bar.orderFrontRegardless()
        return (bar, worker)
    }

    private func shortcuts(_ keys: Shortcut, bar: HiddenBar, worker: Worker) -> App {
        let settings = worker.setup.settings
        (settings.shortcut, settings.talk) = (keys, keys)
        let app = App(settings: settings)
        (app.worker, app.bar) = (worker, bar)
        return app
    }

    @Test func openingHansomFocusesTheWaitingQuestionWithoutAnsweringIt() throws {
        let (bar, worker) = panel()
        let app = App(settings: worker.setup.settings)
        (app.worker, app.bar) = (worker, bar)
        worker.phase = .asking("Continue to the next page?")
        let question = try #require(worker.pendingQuestion)
        #expect(!bar.isKeyWindow)
        app.ask()
        #expect(bar.isKeyWindow && bar.focusedQuestion == question)
        #expect(worker.pendingQuestion == question)
    }

    /// In-process fixtures only. Nothing is posted to the desktop event stream.
    private func deliver(_ code: UInt16, _ type: NSEvent.EventType, to bar: Bar, input: UserInput,
                         window: Int? = nil, tag: Int64 = 0, repeat repeating: Bool = false) {
        let text = code == 53 ? "\u{1b}" : "\r"
        let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window ?? bar.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                 isARepeat: repeating, keyCode: code)!
        let cg = e.cgEvent!
        cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        cg.setIntegerValueField(.eventSourceUserData, value: tag)
        if type == .keyDown { input.receive(.keyDown, cg) }
        bar.sendEvent(NSEvent(cgEvent: cg)!)
    }

    @Test func pausedKeysRequireAFreshPressOnTheFocusedPanel() throws {
        let (bar, worker) = panel()
        worker.phase = .paused(goesOn: nil)
        let began = try #require(worker.pauseBeganAt)
        func key(_ code: UInt16, _ type: NSEvent.EventType = .keyDown, time: Double = ProcessInfo.processInfo.systemUptime,
                 window: Int? = nil, repeating: Bool = false) {
            bar.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: type == .flagsChanged ? .shift : [],
                timestamp: time, windowNumber: window ?? bar.windowNumber, context: nil,
                characters: code == 53 ? "\u{1B}" : "\r", charactersIgnoringModifiers: "",
                isARepeat: repeating, keyCode: code)!)
        }
        key(36)
        bar.makeKey()
        key(36, .keyUp)
        key(36, window: 0)
        key(36, .keyUp)
        key(36, time: began - 1)
        key(36, repeating: true)
        key(36, .keyUp)
        key(53, repeating: true)
        key(53, .keyUp)
        key(36)
        bar.clickElsewhere()
        bar.makeKey()
        key(36, .keyUp)
        key(36)
        worker.phase = .working
        worker.phase = .paused(goesOn: nil)
        key(36, .keyUp)
        key(36)
        key(56, .flagsChanged)
        key(36, .keyUp)
        key(36)
        key(53, .keyUp)
        key(36, .keyUp)
        key(36)
        key(36, repeating: true)
        #expect(bar.continues == 0 && bar.isKeyWindow && worker.phase == .paused(goesOn: nil))
        key(36, .keyUp)
        #expect(bar.continues == 1)
        key(53)
        key(53, repeating: true)
        #expect(worker.phase == .paused(goesOn: nil))
        key(53, .keyUp)
        #expect(worker.phase == .stopped)
    }

    @Test func aPressedEscapeKeepsItsOriginalAction() {
        let (bar, worker) = panel()
        worker.phase = .paused(goesOn: nil)
        bar.makeKey()
        for opened in [true, false] {
            bar.model.opened = opened
            deliver(53, .keyDown, to: bar, input: worker.input)
            bar.model.opened = !opened
            deliver(53, .keyUp, to: bar, input: worker.input)
            #expect(worker.phase == .paused(goesOn: nil) && bar.model.opened == !opened && bar.isKeyWindow)
        }
    }

    @Test func theNarrowPauseKeepsTheGlobalDoubleEscape() throws {
        let (bar, worker) = panel()
        bar.model.side = true
        worker.phase = .paused(goesOn: nil)
        bar.makeKey()
        deliver(53, .keyDown, to: bar, input: worker.input)
        deliver(53, .keyUp, to: bar, input: worker.input)
        #expect(worker.phase == .paused(goesOn: nil) && bar.isKeyWindow)
        deliver(53, .keyDown, to: bar, input: worker.input)
        #expect(worker.phase == .stopped)
    }

    @Test func anotherApplicationsReturnAndQuickEscapesStayOnTheGlobalPath() throws {
        let (bar, worker) = panel()
        worker.phase = .paused(goesOn: nil)
        bar.makeKey()
        var acts = [UserInput.Act]()
        worker.input.told = { act, _ in acts.append(act) }
        func elsewhere(_ code: CGKeyCode) throws {
            let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
            key.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()) + 1)
            worker.input.receive(.keyDown, key)
        }
        try elsewhere(36) // A foreign target PID wins even before the panel resigns key.
        bar.clickElsewhere()
        worker.phase = .working
        try elsewhere(53)
        worker.phase = .paused(goesOn: nil)
        try elsewhere(53)
        #expect(acts == [.typed, .escaped, .escapedTwice])
        #expect(bar.continues == 0 && worker.phase == .paused(goesOn: nil))
    }

    @Test func pausedEditorKeepsDraftAndCompositionKeys() async throws {
        let (bar, worker) = panel()
        worker.phase = .paused(goesOn: nil)
        bar.open()
        for _ in 0..<40 where !(bar.firstResponder is Field.Words) { try await Task.sleep(for: .milliseconds(10)) }
        let editor = try #require(bar.firstResponder as? Field.Words)
        let press = { (key: UInt16) in
            self.deliver(key, .keyDown, to: bar, input: worker.input)
            self.deliver(key, .keyUp, to: bar, input: worker.input)
        }
        press(36)
        #expect(bar.continues == 1 && worker.phase == .paused(goesOn: nil))
        for key: UInt16 in [36, 53] {
            editor.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(editor.hasMarkedText() && bar.firstResponder === editor && bar.model.opened, "Before marked key \(key)")
            press(key)
            #expect(bar.continues == 1 && worker.phase == .paused(goesOn: nil) && bar.model.opened, "After marked key \(key)")
            editor.unmarkText()
        }
        bar.model.text = "Keep this draft"
        press(53)
        #expect(worker.phase == .paused(goesOn: nil) && bar.model.opened && !bar.isKeyWindow && bar.model.text == "Keep this draft")
        // Words that were not sent stay in view, and nothing goes on without them.
        bar.makeKey()
        bar.makeFirstResponder(nil)
        bar.model.opened = false
        press(36)
        #expect(bar.continues == 1 && worker.phase == .paused(goesOn: nil) && bar.model.text == "Keep this draft")
        press(53)
        #expect(worker.phase == .paused(goesOn: nil) && !bar.isKeyWindow && bar.model.text == "Keep this draft")
        bar.open()
        for _ in 0..<40 where !(bar.firstResponder is Field.Words) { try await Task.sleep(for: .milliseconds(10)) }
        bar.front = { .current }
        press(36)
        // This fixture has no configured model. Only sending the draft reaches this error.
        guard case .problem = worker.phase else { Issue.record("Return did not send the correction"); return }
        #expect(bar.continues == 1)
        worker.phase = .paused(goesOn: nil)
        bar.model.text = ""
        bar.open()
        for _ in 0..<40 where (bar.firstResponder as? Field.Words)?.string != "" { try await Task.sleep(for: .milliseconds(10)) }
        press(53)
        #expect(worker.phase == .paused(goesOn: nil) && !bar.model.opened && !bar.isKeyWindow)
        bar.makeKey()
        press(53)
        #expect(worker.phase == .stopped)
    }

    @Test func aRequiredCorrectionCanBeFoldedButCannotResumeEmpty() async throws {
        let (bar, worker) = panel()
        worker.phase = .paused(goesOn: nil)
        worker.pauseForPointClarification()
        bar.open()
        for _ in 0..<40 where !(bar.firstResponder is Field.Words) { try await Task.sleep(for: .milliseconds(10)) }
        let editor = try #require(bar.firstResponder as? Field.Words)
        #expect(worker.correctionProblem != nil && editor.string.isEmpty)
        for key: UInt16 in [36, 53] {
            deliver(key, .keyDown, to: bar, input: worker.input)
            deliver(key, .keyUp, to: bar, input: worker.input)
        }
        #expect(bar.continues == 0 && worker.phase == .paused(goesOn: nil) && !bar.model.opened && worker.correctionProblem != nil)
    }

    @Test func openArmsOnlyTheQuestionItSelected() throws {
        let (bar, worker) = panel()
        worker.phase = .asking("Proceed?")
        let first = try #require(worker.pendingQuestion)
        func key(_ code: UInt16 = 36, _ flags: NSEvent.ModifierFlags = [], repeat repeating: Bool = false,
                 time: Double = .greatestFiniteMagnitude, physical: Bool = true, up: Bool = false) -> Bool {
            bar.reviewKey(code, flags: flags, repeat: repeating, time: time, physical: physical, released: up)
        }
        bar.makeKey()
        #expect(!key()) // Merely having a key panel does not target an answer.
        bar.model.text = "Unsent draft"
        bar.review(first)
        #expect(bar.model.reviewedQuestion == first && !bar.model.opened)
        #expect(key(36, repeat: true) && key(time: 0) && key(physical: false))
        #expect(key(36, .option) && key(36, .option, up: true))
        #expect(key(53, .shift) && key(53, .shift, up: true))
        #expect(bar.focusedQuestion == first && worker.pendingQuestion == first)

        worker.phase = .asking("Proceed?")
        let next = try #require(worker.pendingQuestion)
        #expect(first != next)
        _ = key()
        worker.answer(true, for: first)
        #expect(worker.pendingQuestion == next)
        bar.review(next)
        #expect(key(53))
        #expect(key(53, repeat: true) && worker.pendingQuestion == next)
        #expect(key(53, up: true))
        #expect(worker.phase == .working && worker.doing == "Thinking")
        #expect(!key(53, repeat: true))
        #expect(bar.model.reviewedQuestion == nil && !bar.isKeyWindow && bar.model.text == "Unsent draft")
    }

    private func type(_ key: UInt16, _ text: String, in bar: Bar, flags: NSEvent.ModifierFlags = [], plain: String? = nil) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: now(), windowNumber: bar.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: plain ?? text, isARepeat: false, keyCode: key))
        bar.sendEvent(event)
    }

    @Test(arguments: [false, true]) func oneKeyResumesTheDraftWhenItsFieldAttaches(_ accent: Bool) async throws {
        let (bar, worker) = panel()
        worker.phase = .asking("Proceed?")
        let request = try #require(worker.pendingQuestion)
        bar.model.text = "Draft "
        bar.review(request)
        func containsEditor(_ view: NSView) -> Bool {
            view is Field.Words || view.subviews.contains(where: containsEditor)
        }
        try await Task.sleep(for: .milliseconds(100)) // Settle the reviewed question, whose field is absent.
        #expect(!containsEditor(try #require(bar.contentView)) && bar.firstResponder === bar)
        bar.delaysEditor = true  // The synchronous handoff misses the attachment.
        if accent {
            // The macOS U.S. layout translates Option-E, E to an empty dead key and then é.
            try type(14, "", in: bar, flags: .option, plain: "e")
            try type(14, "é", in: bar, plain: "e")
        } else { try type(0, "a", in: bar) }
        #expect(bar.firstResponder === bar && bar.isKeyWindow && bar.model.text == "Draft ")
        bar.delaysEditor = false
        // Only SwiftUI's field attachment and Bar's model observer run from here.
        let expected = accent ? "Draft é" : "Draft a"
        for _ in 0..<50 where (bar.firstResponder as? NSTextView)?.string != expected {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect((bar.firstResponder as? NSTextView)?.string == expected && bar.model.text == expected)
        #expect(worker.pendingQuestion == request && bar.focusedQuestion == nil && bar.isKeyWindow)
    }

    @Test(arguments: [false, true]) func lettersOnAFreshOrHostQuestionReleaseFocus(_ host: Bool) throws {
        let (bar, worker) = panel()
        let surface = FixtureWindow(), session = surface.session()
        if host { worker.askForDocumentAccess(session) } else { worker.phase = .asking("Proceed?") }
        let draft = host ? "A draft from before the session" : ""
        bar.model.text = draft
        let request = try #require(worker.pendingQuestion)
        bar.review(request)
        try type(45, "n", in: bar)
        #expect(!bar.isKeyWindow && bar.isVisible && bar.focusedQuestion == nil && !bar.model.opened)
        try type(31, "o", in: bar)
        try type(36, "\r", in: bar)
        #expect(!worker.composing() && worker.pendingQuestion == request && bar.model.text == draft)
        if host { #expect(worker.host === session && !session.ended && surface.reads == 0) }
    }

    @Test func focusLossAndDictationLeaveTheRequestPending() throws {
        let (bar, worker) = panel()
        worker.phase = .asking("Allow this action?")
        let request = try #require(worker.pendingQuestion)
        bar.review(request)
        bar.clickElsewhere()
        #expect(bar.model.reviewedQuestion == nil)
        bar.voice.listen()
        bar.review(request)
        #expect(bar.model.reviewedQuestion == nil && worker.pendingQuestion == request)
        bar.voice.cancel()
        bar.review(request)
        #expect(bar.reviewKey(36, flags: [], repeat: false, time: .greatestFiniteMagnitude, physical: true))
        #expect(bar.reviewKey(36, flags: [], repeat: false, time: .greatestFiniteMagnitude, physical: false, released: true))
        #expect(worker.phase == .working && worker.doing == "Continuing")
    }

    @Test func panelDispatchesOnlyKeysFromTheReviewedWindow() throws {
        let (bar, worker) = panel()
        worker.phase = .asking("Continue?")
        bar.review(try #require(worker.pendingQuestion))
        deliver(36, .keyDown, to: bar, input: worker.input, window: 0)
        deliver(36, .keyUp, to: bar, input: worker.input, window: 0)
        deliver(36, .keyDown, to: bar, input: worker.input, tag: Hands.tag)
        deliver(36, .keyDown, to: bar, input: worker.input, repeat: true)
        deliver(36, .keyUp, to: bar, input: worker.input)
        #expect(worker.pendingQuestion != nil)
        deliver(36, .keyDown, to: bar, input: worker.input)
        deliver(36, .keyUp, to: bar, input: worker.input)
        #expect(worker.phase == .working)
    }

    @Test(arguments: [UInt16(36), 53])
    func anAlreadyFocusedNeutralPanelNeedsOnlyOneNewPhysicalPress(_ key: UInt16) async throws {
        let (bar, worker) = panel()
        bar.makeKey()
        let before = now()
        worker.phase = .asking("Confirm the change?")
        let request = try #require(worker.pendingQuestion)
        for _ in 0..<40 where bar.focusedQuestion != request { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bar.focusedQuestion == request && bar.isKeyWindow)
        // An onset before the question and an auto-repeat without a new press both stay pending.
        #expect(bar.reviewKey(key, flags: [], repeat: false, time: before, physical: true))
        deliver(key, .keyUp, to: bar, input: worker.input)
        #expect(worker.pendingQuestion == request)
        deliver(key, .keyDown, to: bar, input: worker.input, repeat: true)
        deliver(key, .keyUp, to: bar, input: worker.input)
        #expect(worker.pendingQuestion == request)
        deliver(key, .keyDown, to: bar, input: worker.input)
        deliver(key, .keyUp, to: bar, input: worker.input)
        #expect(worker.phase == .working && worker.doing == (key == 36 ? "Continuing" : "Thinking"))
    }

    @Test func questionsLeaveTheComposerAndItsNativeEditorAlone() async throws {
        let (bar, worker) = panel()
        bar.open()
        bar.model.text = "Unsent draft"
        worker.phase = .asking("Confirm the change?")
        let request = try #require(worker.pendingQuestion)
        for _ in 0..<40 where !(bar.firstResponder is Field.Words) { try await Task.sleep(for: .milliseconds(10)) }
        let editor = try #require(bar.firstResponder as? Field.Words)
        editor.setMarkedText("é", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(bar.focusedQuestion == nil && bar.firstResponder === editor && editor.hasMarkedText())
        #expect(!bar.reviewKey(36, flags: [], repeat: false, time: now(), physical: true) && worker.pendingQuestion == request)
        editor.unmarkText()
        bar.model.text = " "
        #expect(bar.focusedQuestion == nil && worker.pendingQuestion == request)
    }

    @Test(arguments: [Shortcut(key: kVK_Space, modifiers: optionKey), Shortcut(key: kVK_RightOption, modifiers: 0)])
    func openTogglesAHiddenQuestionWithoutTakingTheDraft(_ keys: Shortcut) async throws {
        let (bar, worker) = panel()
        let app = shortcuts(keys, bar: bar, worker: worker)
        bar.orderOut(nil)
        worker.phase = .asking("Proceed?")
        let request = try #require(worker.pendingQuestion)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        try Data("Keep the original document.".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let guide = try TaskGuide(file: file, kind: .workflow)
        let guides = worker.setup.settings.guides
        guides.add(guide)
        guides.toggle(guide.id, for: "fixture")
        bar.model.text = "Unsent draft"
        func open() {
            app.pressed(keys)
            app.pressed(keys) // A repeat during the hold is part of the same Open.
            app.released(keys)
        }
        open()
        #expect(bar.isVisible && bar.focusedQuestion == request && !bar.voice.listening)
        open()
        #expect(bar.isVisible && !bar.isKeyWindow && bar.focusedQuestion == nil)
        #expect(worker.pendingQuestion == request && bar.model.text == "Unsent draft" && guides.selected.contains(guide.id))
        open()
        #expect(bar.focusedQuestion == request)
        worker.answer(false, for: request) // The rendered No button follows this path.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!bar.isKeyWindow && bar.focusedQuestion == nil && guides.selected.contains(guide.id))
    }

    @Test func onlyTheFocusedReviewOwnsEscape() throws {
        let (bar, worker) = panel()
        worker.phase = .asking("Continue?")
        let request = try #require(worker.pendingQuestion)
        let escape = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        var acts: [UserInput.Act] = []
        worker.input.told = { act, _ in acts.append(act) }
        func press() { worker.input.receive(.keyDown, escape) }
        bar.makeKey()
        press()
        press()
        #expect(acts == [.escaped, .escapedTwice])
        bar.review(request)
        press()
        #expect(acts.count == 2)
        escape.flags = .maskCommand
        press()
        #expect(acts.last == .escaped && acts.count == 3)
        escape.flags = []
        #expect(!bar.reviewKey(0, flags: [], repeat: false, time: .greatestFiniteMagnitude, physical: true))
        press()
        #expect(acts.last == .escapedTwice && worker.pendingQuestion == request)
        #expect(!bar.reviewKey(36, flags: [], repeat: false, time: .greatestFiniteMagnitude, physical: true))
        bar.review(request)
        bar.voice.listen()
        #expect(!worker.input.panelKey(escape))
        bar.voice.cancel()
    }

    @Test func disablingHostAccessWhileTheRequestIsPendingRefusesApproval() async throws {
        let name = "HansomPendingPermission-" + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        store.set(true, forKey: "hostControl")
        let window = FixtureWindow()
        let session = HostSession(owner: UUID(), surface: window, permitted: { Agents.hostAllowed(store) })
        let (bar, worker) = panel()
        worker.askForDocumentAccess(session)
        let request = try #require(worker.pendingQuestion)
        store.set(false, forKey: "hostControl")
        try await Task.sleep(for: .milliseconds(550))
        bar.answerButton(true, for: request) // Direct activation, without a mouse event.
        #expect(worker.phase == .stopped && session.ended && window.reads == 0)
    }

    @Test(arguments: [UInt16(36), 53])
    func openAndAnswerDocumentAccess(_ key: UInt16) async throws {
        let (bar, worker) = panel()
        let keys = key == 36 ? Shortcut(key: kVK_Space, modifiers: optionKey) : Shortcut(key: kVK_RightOption, modifiers: 0)
        let app = shortcuts(keys, bar: bar, worker: worker)
        let window = FixtureWindow(), session = window.session()
        worker.askForDocumentAccess(session)
        let request = try #require(worker.pendingQuestion)
        worker.answer(true, for: request) // An immediate stray click still has its guard.
        bar.change()
        bar.hold()
        #expect(worker.host === session && worker.pendingQuestion == request && !bar.voice.listening)
        app.pressed(keys)
        app.released(keys)
        #expect(bar.focusedQuestion == request)
        let early = now()
        try await Task.sleep(for: .milliseconds(550))
        // A queued key-down or mouse gesture keeps the age of its start.
        #expect(bar.reviewKey(36, flags: [], repeat: false, time: early, physical: true))
        #expect(bar.reviewKey(36, flags: [], repeat: false, time: now(), physical: true, released: true))
        worker.answer(true, for: request, beganAt: early)

        #expect(worker.pendingQuestion == request && window.reads == 0)
        #expect(throws: Refused.self) { try session.run(.observe(session.id), from: session.owner) }
        deliver(key, .keyDown, to: bar, input: worker.input)
        #expect(worker.pendingQuestion == request && bar.isKeyWindow)
        deliver(key, .keyUp, to: bar, input: worker.input)
        #expect(!bar.isKeyWindow && bar.focusedQuestion == nil)
        if key == 36 {
            #expect(worker.host === session && worker.phase == .working)
            #expect(try session.run(.observe(session.id), from: session.owner).contains(window.document.text))
        } else {
            #expect(worker.host == nil && session.ended && worker.phase == .stopped)
            #expect(throws: Refused.self) { try session.run(.observe(session.id), from: session.owner) }
        }
    }
}
