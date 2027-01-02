import AppKit
import Testing
@testable import Hansom

/// In the suite of the bar, as only one of these bars at a time has the keyboard.
extension BarTests {
    /// A bar with a task under way. Sent words end in "not set up yet", as no AI is, and are in the field again.
    @MainActor private final class Run {
        let worker: Worker, voice: FakeVoice, bar: HiddenBar

        init(_ says: String = "no, the blue one", _ phase: Worker.Phase = .working) {
            _ = NSApplication.shared
            let store = "hansom.test.\(UUID())", none = FileManager.default.temporaryDirectory.appendingPathComponent(store)
            worker = Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: store)!)), harness: Harness(logs: none))
            voice = FakeVoice(home: none)
            bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
            (voice.model, voice.says) = (.ready, says)
            bar.front = { .current }
            worker.overBar = { false }  // wherever the real pointer is
            (worker.known, worker.phase) = (true, phase)
        }

        var sent: Bool { if case .problem = worker.phase { true } else { false } }
        var waits: Bool { worker.phase == .paused(goesOn: nil) && bar.model.redirect == nil }
        func settle(_ seconds: Double = 0.08) async throws { try await Task.sleep(for: .seconds(seconds)) }
        func until(_ met: () -> Bool) async throws { for _ in 0..<400 where !met() { try await settle(0.01) } }
        func press(_ code: UInt16, _ text: String = "") {
            bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bar.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        /// Held, spoken and let go, until the seconds count.
        func speak() async throws {
            try await settle()
            bar.hold()
            try await settle()
            bar.release()
            try await until { bar.model.redirect?.left != nil }
        }
    }

    @Test(arguments: [true, false]) func aCorrectionByVoiceChangesTheTask(delayedEditor: Bool) async throws {
        let run = Run()
        run.bar.delaysEditor = delayedEditor
        try await run.settle()
        #expect(!run.worker.composing())
        run.bar.hold()
        #expect(run.worker.phase == .paused(goesOn: nil) && run.voice.listening && run.bar.model.redirect != nil)
        #expect(run.worker.composing())  // an agent does not go on over it
        run.worker.phase = .paused(goesOn: 3)  // the modifier that is let go, before the first step
        try await run.settle()
        #expect(run.worker.phase == .paused(goesOn: nil))
        run.bar.release()
        try await run.until { run.bar.model.redirect?.left != nil }
        #expect(run.bar.model.text == "no, the blue one" && run.bar.model.redirect?.left == Redirect.moment && !run.sent)  // there to read first
        let began = now()
        try await run.until { run.sent }
        #expect(run.sent && run.bar.model.redirect == nil && now() - began >= Double(Redirect.moment) - 0.1)
    }

    @Test func returnSendsACorrectionAtOnce() async throws {
        let run = Run()
        try await run.speak()
        run.press(36, "\r")
        #expect(run.sent)
    }

    /// With the pointer on the bar nothing counts, and the bar says so. Once it is gone, there is the whole moment again.
    @Test func thePointerOnTheBarHoldsACorrection() async throws {
        for way in ["leaves", "Return", "Esc", "elsewhere", "Stop"] {
            let run = Run()
            try await run.speak()
            run.worker.overBar = { true }
            try await run.until { run.bar.model.redirect?.rests == true }
            #expect(run.bar.model.redirect?.rests == true)
            try await run.settle(Double(Redirect.moment) + 0.4)
            #expect(!run.sent && run.bar.model.redirect?.rests == true && run.bar.model.redirect?.left == Redirect.moment, "\(way)")
            let left = now()
            switch way {
            case "leaves":
                run.worker.overBar = { false }
                try await run.until { run.bar.model.redirect?.rests == false }
                try await run.until { run.bar.model.redirect?.left == 1 }
                #expect(!run.sent && run.bar.model.redirect?.left == 1)
                try await run.until { run.sent }
                #expect(run.sent && now() - left > Double(Redirect.moment) - 0.05 && now() - left < Double(Redirect.moment) + 0.8)
            case "Return":
                run.press(36, "\r")
                #expect(run.sent)
            default:
                if way == "Esc" { run.press(53) } else if way == "Stop" { run.worker.stop() } else { run.bar.clickElsewhere() }
                run.worker.overBar = { false }
                try await run.settle(Double(Redirect.moment) + 0.4)
                #expect(!run.sent && run.bar.model.redirect == nil && run.bar.model.text == "no, the blue one", "\(way)")
                #expect(run.worker.phase == (way == "Stop" ? .stopped : .paused(goesOn: nil)), "\(way)")
            }
        }
    }

    @Test func silenceAndStopLeaveTheTaskPaused() async throws {
        for says in ["", ".", "Stop.", "Never mind"] {
            let run = Run(says)
            try await run.settle()
            run.bar.hold()
            run.bar.release()
            try await run.until { !run.voice.listening }
            try await run.settle()
            run.worker.phase = .paused(goesOn: 3)
            try await run.settle()
            #expect(run.waits && run.bar.model.text == says && run.bar.model.unheard == says.isEmpty, "\(says)")
        }
    }

    @Test func whateverTheUserDoesCallsTheSendingOff() async throws {
        let ways: [(String, @MainActor (Run) -> Void)] = [
            ("a letter", { $0.press(0, "x") }), ("Esc", { $0.press(53) }), ("elsewhere", { $0.bar.clickElsewhere() }), ("Stop", { $0.worker.stop() }),
            // Another task has come since, and is paused too.
            ("another task", { $0.worker.stop(); $0.worker.phase = .paused(goesOn: nil) }),
        ]
        for (name, act) in ways {
            let run = Run()
            try await run.speak()
            #expect(run.bar.model.redirect?.left != nil, "\(name)")
            act(run)
            try await run.settle(Double(Redirect.moment) + 0.4)
            #expect(!run.sent && run.bar.model.redirect == nil, "\(name)")
            #expect(run.bar.model.text.hasPrefix("no, the blue one"), "\(name)")  // still there to send
            #expect(run.worker.phase == (name == "Stop" ? .stopped : .paused(goesOn: nil)), "\(name)")
        }
    }

    @Test func aLetterTypedBeforeTheLastWordKeepsIt() async throws {
        let run = Run()
        run.voice.slow = 0.05
        try await run.settle()
        run.bar.hold()
        run.bar.release()
        run.press(0, "x")
        try await run.until { run.bar.model.text.hasSuffix("x") }
        try await run.settle()
        #expect(run.bar.model.text == "no, the blue onex" && run.waits)
    }

    @Test func stoppedWhileSpeakingSendsNothing() async throws {
        let run = Run()
        try await run.settle()
        run.bar.hold()
        run.worker.stop()
        try await run.settle()
        run.bar.release()
        try await run.until { !run.voice.listening }
        try await run.settle()
        #expect(run.worker.phase == .stopped && run.bar.model.redirect == nil)
        let other = Run()
        try await other.settle()
        other.bar.hold()
        other.bar.drop()  // Esc in the app
        other.bar.release()
        try await other.settle()
        #expect(other.waits && other.bar.model.text.isEmpty && !other.voice.listening)
    }

    @Test func onlyWhatWasSaidDuringATaskGoesByItself() async throws {
        let draft = Run()
        draft.bar.model.text = "later"
        for run in [draft, Run("a flat", .idle), Run("yes", .asking("Press Delete?")), Run("and then", .answer("42"))] {
            let phase = run.worker.phase
            try await run.settle()
            run.bar.hold()
            #expect(run.bar.model.redirect == nil)
            run.bar.release()
            try await run.until { !run.voice.listening }
            try await run.settle()
            #expect(run.bar.model.redirect == nil && run.worker.phase == (phase == .working ? .paused(goesOn: nil) : phase))
        }
        #expect(draft.bar.model.text == "later no, the blue one")
    }

    @Test func theBarSaysOnlyWhatIsKnown() {
        #expect(Status.sends(2, rests: false) == "Changes the task in 2 s. Type to edit." && Status.sends(2, rests: true) == "Waits while the pointer is here. Type to edit.")
        #expect(Status.working("Thinking", waited: 3, changing: true) == "Thinking" && Status.working("Thinking", waited: 12, changing: false) == "Waiting for the AI")
        #expect(Status.working("Starting", waited: 0, changing: true) == "Changing the task" && Status.working("Pressing Reply", waited: 60, changing: true) == "Pressing Reply")
        #expect(Status.paused("Pressing Reply") == "Paused at: Pressing Reply" && Status.paused("Thinking") == "Paused" && Status.paused("") == "Paused")
    }
}
