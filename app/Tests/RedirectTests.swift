import AppKit
import Testing
@testable import Hansom

extension BarTests {
    @MainActor private final class Steering {
        let worker: Worker, voice: FakeVoice, bar: HiddenBar

        init(_ phase: Worker.Phase = .working) {
            _ = NSApplication.shared
            let name = "hansom.test." + UUID().uuidString
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            worker = Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: name)!)), harness: Harness(logs: folder))
            voice = FakeVoice(home: folder)
            bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
            voice.model = .ready
            voice.says = "Use the second page"
            bar.front = { .current }
            worker.overBar = { false }
            (worker.known, worker.phase) = (true, phase)
        }

        func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }
        func decoded() async throws {
            for _ in 0..<200 where voice.listening || bar.firstResponder as? Field.Words == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try await settle()
        }
        func key(_ code: UInt16, _ text: String, repeat repeating: Bool = false, at time: Double = ProcessInfo.processInfo.systemUptime) {
            bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: time, windowNumber: bar.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: code)!)
        }
    }

    @Test func theUserOwnsAnEmptyCorrectionBeforeTheFirstKeystroke() async throws {
        let run = Steering()
        try await run.settle()
        run.bar.change()
        #expect(run.worker.composing() && run.worker.phase == .paused(goesOn: nil))
        let event = try #require(CGEvent(source: nil))
        run.worker.input.told(.acted, event)
        #expect(run.worker.phase == .paused(goesOn: nil))
        run.bar.clickElsewhere()
        run.worker.input.told(.acted, event)
        #expect(run.worker.phase == .paused(goesOn: nil))
    }

    @Test func compactDictationAndAFoldedCorrectionStillOwnTheTask() {
        let run = Steering(.paused(goesOn: nil))
        run.bar.model.opened = false
        run.bar.model.held = true
        #expect(run.worker.composing())
        run.bar.model.held = false
        run.voice.listen()
        #expect(run.worker.composing())
        run.voice.cancel()
        run.bar.model.text = "Use the second page"
        for phase in [run.worker.phase, .asking("Continue?"), .working] {
            run.worker.phase = phase
            #expect(run.worker.composing())
        }
        run.bar.model.text = ""
        #expect(!run.worker.composing())
    }

    /// A click in another app is no answer, and no reason to take the question away.
    @Test func aQuestionWaitsWhileTheUserIsInAnotherApp() throws {
        let run = Steering(.asking("Send this email?")), finder = try #require(NSRunningApplication.finder)
        run.worker.app = finder
        run.worker.overBar = { false }
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        click.setIntegerValueField(.eventTargetUnixProcessID, value: 1)
        run.worker.input.told(.clicked, click)
        #expect(run.worker.phase == .asking("Send this email?"))
        click.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(finder.processIdentifier))
        run.worker.input.told(.clicked, click)
        #expect(run.worker.phase == .paused(goesOn: nil))  // what it is about may be another thing now
    }

    @Test(arguments: [UserInput.Act.clicked, .typed])
    func directInputTakesOverEvenBeforeTheFirstStep(_ act: UserInput.Act) throws {
        let run = Steering()
        let event = try #require(CGEvent(source: nil))
        run.worker.input.told(.moved, event)
        #expect(run.worker.phase == .paused(goesOn: 3))
        run.worker.input.told(act, event)
        #expect(run.worker.phase == .paused(goesOn: nil))
        run.worker.input.told(.moved, event)
        #expect(run.worker.phase == .paused(goesOn: nil))
    }

    @Test(arguments: ["button", "Return", "release"])
    func spokenCorrectionsWaitForANewSend(_ finish: String) async throws {
        let run = Steering()
        run.voice.slow = 0.06
        try await run.settle()
        if finish == "release" { run.bar.hold() } else { run.bar.listen() }
        #expect(run.worker.phase == .paused(goesOn: nil) && run.worker.composing() && run.voice.listening)
        let before = ProcessInfo.processInfo.systemUptime
        switch finish {
        case "release": run.bar.release()
        case "Return": run.key(36, "\r")
        default: run.bar.send()  // The same target can finish recording before its label updates.
        }
        run.key(36, "\r") // A second press while decoding cannot queue a send.
        try await run.decoded()
        run.key(36, "\r", at: before)
        run.key(36, "\r", repeat: true)
        if finish == "release" { try await Task.sleep(for: .seconds(2.2)) }
        #expect(run.bar.model.text == run.voice.says && run.voice.decodes == 1)
        #expect(run.worker.phase == .paused(goesOn: nil) && run.worker.composing())
        run.key(36, "\r")
        // This fixture has no model configured. Only an explicit send can reach that error.
        guard case .problem = run.worker.phase else { Issue.record("The fresh Return did not send"); return }
    }

    @Test func aLateLetterAndAnExistingDraftSurviveRelease() async throws {
        let run = Steering()
        run.voice.slow = 0.06
        run.bar.model.text = "First page."
        try await run.settle()
        run.bar.hold()
        run.bar.release()
        run.key(7, "x")
        try await run.decoded()
        #expect(run.bar.model.text == "First page. Use the second pagex")
        #expect(run.worker.phase == .paused(goesOn: nil))
    }

    @Test func silentAndCancelledSteeringLeaveTheTaskPaused() async throws {
        let run = Steering()
        run.voice.says = ""
        try await run.settle()
        run.bar.listen()
        run.bar.finishRecording()
        try await run.decoded()
        #expect(run.bar.model.unheard && run.bar.input.isEmpty)
        run.bar.send()
        #expect(run.bar.continues == 0 && run.worker.phase == .paused(goesOn: nil))
        run.bar.hold()
        run.bar.drop()
        run.bar.release()
        #expect(!run.voice.listening && run.bar.input.isEmpty && run.worker.phase == .paused(goesOn: nil))
    }

    @Test func stoppingDuringHeldDictationKeepsTheDraftAndReturnsTheKeyboard() async throws {
        let run = Steering()
        try await run.settle()
        run.bar.hold()
        #expect(run.voice.listening && !run.bar.isKeyWindow)
        run.worker.stop()
        run.bar.release()
        for _ in 0..<100 where run.voice.listening { try await Task.sleep(for: .milliseconds(10)) }
        try await run.settle()
        #expect(!run.bar.isKeyWindow && !run.voice.listening && !run.bar.model.held)
        #expect(run.bar.input == run.voice.says && run.worker.phase == .stopped)
    }

    @Test(arguments: [true, false]) func cancellingDuringCaptureOrDecodeKeepsTheEarlierDraft(_ decoding: Bool) async throws {
        let run = Steering()
        run.voice.slow = 0.08
        run.bar.model.text = "Earlier draft"
        try await run.settle()
        run.bar.listen()
        if decoding { run.bar.finishRecording() }
        run.bar.drop()
        try await Task.sleep(for: .milliseconds(160))
        #expect(run.bar.input == "Earlier draft" && !run.voice.listening && !run.bar.model.held)
        #expect(run.worker.phase == .paused(goesOn: nil) && run.worker.composing())
    }

    @Test func hostSessionsKeepTheirOwnStopAndApprovalControls() async throws {
        let run = Steering(.idle)
        let host = FixtureWindow().session()
        run.worker.askForDocumentAccess(host)
        for phase in [run.worker.phase, Worker.Phase.working] {
            run.worker.phase = phase
            run.bar.change()
            run.bar.listen()
            run.bar.hold()
            #expect(!run.voice.listening && !run.bar.model.held && run.worker.host === host && run.worker.phase == phase)
        }
    }
}
