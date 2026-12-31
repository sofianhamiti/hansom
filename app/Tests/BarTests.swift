import AppKit
import Testing
@testable import Hansom

/// A bar that believes it is on the screen, and never is.
final class HiddenBar: Bar {
    private var shown = false
    /// As on the screen, one window at a time has the keyboard.
    private static weak var keyed: HiddenBar?
    private var key: Bool {
        get { Self.keyed === self }
        set { Self.keyed = newValue ? self : nil }
    }
    override var isVisible: Bool { shown }
    override var isKeyWindow: Bool { key }
    override func orderFrontRegardless() { shown = true }
    /// On the screen after all, but not to be seen: buttons take no click otherwise.
    func ghost() {
        alphaValue = 0
        super.orderFrontRegardless()
    }
    override func makeKey() { key = shown && canBecomeKey }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        shown = false
        clickElsewhere()
    }
    func clickElsewhere() {
        guard key else { return }
        key = false
        windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    }
}

/// Hears what the test says.
final class FakeVoice: Voice {
    var says = "", slow = 0.0
    private var turn = 0
    override func listen() { (turn, heard, listening) = (turn + 1, "", true) }
    override func cancel() { (turn, heard, listening) = (turn + 1, "", false) }
    @MainActor override func finish() async -> String? {
        guard listening else { return nil }
        let mine = turn
        try? await Task.sleep(for: .seconds(slow))
        guard mine == turn else { return nil }
        cancel()
        return says
    }
}

@MainActor private struct Desk {
    let worker: Worker, voice: FakeVoice, bar: HiddenBar, store = "hansom.test.\(UUID())"

    init() {
        _ = NSApplication.shared
        UserDefaults.standard.removeObject(forKey: "barPlace")  // of the test, not of the app
        let none = FileManager.default.temporaryDirectory.appendingPathComponent(store)
        worker = Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: store)!)), harness: Harness(logs: none))
        voice = FakeVoice(home: none)
        voice.model = .ready
        bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
        bar.front = { .current }
    }

    var editor: NSTextView? { bar.firstResponder as? NSTextView }
    func type(_ text: String) { editor?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ text: String = "") {
        bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: bar.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    /// The harness says that the task is over.
    func end(_ text: String, ok: Bool = true) {
        worker.phase = .working
        worker.harness.got(["type": "end", "ok": ok, "text": text])
    }
    func settle(_ seconds: Double = 0.08) async throws { try await Task.sleep(for: .seconds(seconds)) }
    /// As long as a slow Mac needs, then a moment more for what must not happen.
    func settle(until met: () -> Bool) async throws {
        for _ in 0..<300 where !met() { try await settle(0.01) }
        try await settle()
    }
    /// The end of the text can be seen, in the field and in the bar, and the caret is there.
    func seesTheEnd() throws -> Bool {
        let editor = try #require(editor), field = try #require(editor.superview), all = try #require(bar.contentView)
        let letters = editor.layoutManager!.boundingRect(forGlyphRange: NSRange(location: editor.string.utf16.count - 1, length: 1), in: editor.textContainer!)
        let last = editor.convert(letters, to: field), there = editor.convert(letters, to: all)
        return field.bounds.insetBy(dx: -1, dy: -2).contains(last) && all.bounds.contains(there) && editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0)
    }
}

/// Every way to close it.
private enum Way: CaseIterable { case esc, shortcut, commandW, elsewhere }
@MainActor private func close(_ desk: Desk, _ way: Way) {
    switch way {
    case .esc: desk.press(53)
    case .shortcut: desk.bar.leave()  // the bow tie too
    case .commandW: desk.bar.performClose(nil)
    case .elsewhere: desk.bar.clickElsewhere()
    }
}

/// One after the other: they measure what changes with time.
@MainActor @Suite(.serialized) struct BarTests {
    @Test func aDraftStaysHoweverTheBarCloses() async throws {
        for way in Way.allCases {
            let desk = Desk()
            desk.bar.open()
            desk.type("hello")
            #expect(desk.bar.model.text == "hello")
            close(desk, way)
            try await desk.settle()
            #expect(!desk.bar.isVisible && desk.bar.model.text == "hello", "\(way)")
            desk.bar.open()
            #expect(desk.editor?.selectedRange() == NSRange(location: 5, length: 0), "\(way)")  // the next letter goes on, it replaces nothing
            desk.bar.new()
            #expect(desk.bar.model.text.isEmpty)
        }
    }

    @Test func anAnswerCanBeSeenAgain() async throws {
        for way in Way.allCases where way != .elsewhere {
            let desk = Desk()
            desk.worker.known = true
            desk.end("42")
            try await desk.settle()
            desk.bar.open()
            desk.type("and then")
            close(desk, way)
            try await desk.settle()
            #expect(!desk.bar.isVisible && desk.bar.model.text == "and then", "\(way)")
            desk.bar.open()
            // After the shortcut it goes on from there; Esc, Command-W and the x end it.
            #expect(desk.worker.phase == (way == .shortcut ? .answer("42") : .idle) && desk.worker.known == (way == .shortcut) && desk.editor?.string == "and then", "\(way)")
            desk.bar.new()
            #expect(desk.worker.phase == .idle && !desk.worker.known)
            desk.worker.showLast()
            #expect(desk.worker.phase == .answer("42"))
        }
        let desk = Desk()
        desk.worker.known = true
        desk.end("42")
        try await desk.settle()
        desk.bar.open()
        desk.bar.clickElsewhere()
        try await desk.settle()
        #expect(desk.bar.isVisible && desk.bar.frame.height == 32 && desk.worker.phase == .answer("42"))  // a pill: what it did can be seen
        desk.bar.open()
        try await desk.settle()
        #expect(desk.bar.frame.height > 60 && desk.editor != nil)
        desk.end("No internet.", ok: false)
        #expect(desk.worker.earlier == "42")
        desk.worker.showLast()
        #expect(desk.worker.phase == .answer("42"))
        desk.end("43")
        #expect(desk.worker.last?.text == "43")
    }

    @Test func aRequestThatFailedOrWasStoppedComesBack() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.type("find a flat")
        desk.bar.send()  // no model is set up
        #expect(desk.worker.phase == .problem("The AI model is not set up yet. Do that in Settings, then ask again.", fix: .page(.model)))
        #expect(desk.bar.model.text == "find a flat")
        (desk.worker.phase, desk.bar.model.text) = (.working, "")
        desk.worker.stop()
        #expect(desk.bar.model.text == "find a flat")
        (desk.worker.phase, desk.bar.model.text) = (.working, "something else")
        desk.worker.stop()
        #expect(desk.bar.model.text == "something else")
        desk.bar.model.text = ""
        desk.end("Done.")
        desk.worker.phase = .working
        desk.worker.stop()
        #expect(desk.bar.model.text.isEmpty)  // that one was answered
    }

    @Test func aDraftOutlivesATask() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.type("later")
        desk.worker.phase = .working  // for another assistant
        try await desk.settle()
        #expect(desk.editor == nil && !desk.bar.canBecomeKey && desk.bar.frame.height == 32)  // a pill
        desk.worker.phase = .paused(goesOn: nil)
        try await desk.settle()
        #expect(desk.editor == nil && desk.bar.frame.height == 32)
        desk.bar.change()
        #expect(desk.editor?.string == "later")
        desk.press(53)
        try await desk.settle()
        #expect(desk.worker.phase == .paused(goesOn: nil) && desk.bar.isVisible && desk.bar.frame.height == 32 && desk.bar.model.text == "later")
        desk.worker.phase = .asking("Press Delete?")
        desk.press(53)
        #expect(desk.worker.phase == .asking("Press Delete?"))  // that Esc is for the worker, which sees it in every app
    }

    @Test func longTextStaysInViewAndClearOfTheButtons() async throws {
        for phase in [Worker.Phase.idle, .answer("Done."), .stopped] {
            let desk = Desk()
            desk.worker.phase = phase
            desk.bar.open()
            for n in 1...12 {
                desk.type("somewhere somewhere somewhere somewhere somewhere ")
                try await desk.settle()
                #expect(try desk.seesTheEnd(), "\(phase), line \(n)")
            }
            #expect(desk.editor!.textContainer!.size.width <= desk.editor!.frame.width)
            close(desk, .commandW)
            desk.bar.open()
            try await desk.settle()
            #expect(try desk.seesTheEnd())
            desk.bar.new()
            try await desk.settle()
            desk.type((1...40).map { "line \($0)" }.joined(separator: "\n"))  // pasted
            try await desk.settle(0.3)
            #expect(try desk.seesTheEnd())
            desk.voice.says = "and the end"
            desk.bar.listen()
            desk.press(18, [], "1")  // the words are there to edit, and what was typed goes on from them
            try await desk.settle(0.3)
            #expect(desk.bar.model.text.hasSuffix("line 40 and the end1"))
            #expect(try desk.seesTheEnd())
        }
    }

    /// Typed before, while or after it changes its form: no letter is cut off, and none is under a button.
    @Test func textFollowsTheWidthOfTheBar() async throws {
        for phase in [Worker.Phase.idle, .answer("Done."), .stopped, .paused(goesOn: nil)] {
            let desk = Desk()
            desk.worker.phase = phase
            desk.bar.open()
            for turn in 0..<4 {
                if turn > 0 { desk.type("I want a nice flat with a balcony in Lisbon for two people ") }
                try await desk.settle()
                desk.bar.model.side.toggle()
                try await desk.settle()
                desk.type("and more ")
                try await desk.settle()
                let editor = try #require(desk.editor), field = try #require(editor.superview), all = desk.bar.contentView!
                #expect(editor.textContainer!.size.width == field.bounds.width && all.bounds.contains(field.convert(field.bounds, to: all)), "\(phase) \(turn)")
                #expect(try desk.seesTheEnd() && all.hitTest(all.convert(NSPoint(x: field.bounds.maxX - 2, y: field.bounds.midY), from: field)) is Field.Words, "\(phase) \(turn)")
            }
        }
    }

    @Test func earlierTasksOpenAgain() async throws {
        let desk = Desk(), logs = desk.worker.harness.logs, runs = logs.appendingPathComponent("runs")
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let one = UUID(), here = Usage.Task(at: Date(), settings: desk.worker.setup.settings).provider
        func add(_ ago: Double, _ text: String, _ answer: String, _ session: UUID?, _ end: Usage.Task.End = .finished, agent: Bool? = nil, by provider: String? = nil) throws {
            var t = Usage.Task(at: Date() - ago, end: end, provider: provider ?? here, model: "m", text: text, log: "\(ago).jsonl")
            (t.session, t.agent) = (session, agent)
            let said = String(decoding: try JSONSerialization.data(withJSONObject: [["role": "assistant", "parts": [["type": "text", "content": answer]]]]), as: UTF8.self)
            let span: [String: Any] = ["name": "invoke_agent Hansom", "attributes": [["key": "gen_ai.output.messages", "value": ["stringValue": said]]]]
            try JSONSerialization.data(withJSONObject: ["resourceSpans": [["scopeSpans": [["spans": [span]]]]]]).write(to: runs.appendingPathComponent(t.log!))
            Usage(logs).add(t)
        }
        #expect(desk.worker.recent(5).isEmpty && desk.bar.recentMenu().numberOfItems == 0)
        try add(400_000, "Old one", "Old.", nil, by: "Another")
        try add(90, "Weather in Tulum?", "27 degrees.", one)
        try add(80, "And on Friday?", "28 degrees.", one)
        try add(70, "By an assistant", "No.", UUID(), agent: true)
        try add(60, "Stopped", "", UUID(), .stopped)
        desk.bar.open()
        #expect(desk.bar.model.recent)
        #expect(desk.bar.recentMenu().items.filter { !$0.isSectionHeader }.map(\.title) == ["Stopped", "Weather in Tulum?", "Old one"])
        let all = Array(desk.worker.recent(5).dropFirst())
        #expect(all[0].turns(Usage(logs)).map { [$0.task.text, $0.answer] } == [["Weather in Tulum?", "27 degrees."], ["And on Friday?", "28 degrees."]])
        desk.bar.open(all[0])
        try await desk.settle()
        #expect(desk.worker.phase == .answer("28 degrees.") && desk.worker.goesOn && desk.editor != nil && desk.bar.isVisible)
        desk.bar.leaveForGood()
        desk.bar.open(all[0])
        #expect(desk.worker.goesOn && !desk.worker.known)  // twice: the harness still does not have it
        desk.bar.leaveForGood()
        desk.bar.open(desk.worker.recent(5)[0])
        #expect(desk.worker.phase == .idle && desk.bar.model.text == "Stopped")  // no answer: what was asked
        desk.bar.new()
        desk.bar.open(all[1])
        #expect(desk.worker.phase == .answer("Old.") && !desk.worker.goesOn)  // said to another provider: that stays there
        #expect(desk.worker.recent(5).count == 3)
        desk.bar.new()
        try add(50, "And on Sunday?", "", one, .stopped)
        desk.bar.open(desk.worker.recent(5)[0])
        #expect(desk.worker.phase == .answer("28 degrees.") && desk.bar.model.text == "And on Sunday?")
        desk.bar.leaveForGood()
        #expect(desk.worker.phase == .idle && !desk.worker.goesOn)
        // The cross asks once more, in its place; the logs go too. Clicked as a mouse does, where they are.
        desk.bar.open(desk.worker.recent(5)[0])
        desk.bar.leave()
        desk.bar.new()
        desk.bar.ghost()
        func click(_ x: Double, up: Double) async throws {
            try await desk.settle(0.3)
            let at = NSPoint(x: x, y: up < 0 ? desk.bar.frame.height + up : up)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                desk.bar.sendEvent(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: desk.bar.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        try await click(554, up: -26)
        #expect(desk.bar.lists && desk.bar.model.earlier.map(\.title) == ["Weather in Tulum?", "Stopped", "Old one"])
        try await click(574, up: 106)
        #expect(desk.bar.model.sure == one && desk.worker.recent(5).count == 3)
        try await click(560, up: 106)
        #expect(desk.bar.lists && desk.worker.recent(5).map(\.title) == ["Stopped", "Old one"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: runs.path).count == 3)
        try await click(100, up: 28)
        #expect(desk.worker.phase == .answer("Old.") && !desk.bar.lists)
        desk.bar.list(true)
        desk.bar.delete(desk.worker.recent(5)[1])
        desk.bar.delete(desk.worker.recent(5)[1])  // a double-click
        #expect(desk.worker.recent(5).count == 2)
        try await desk.settle(0.3)
        desk.bar.delete(desk.worker.recent(5)[1])
        #expect(desk.worker.recent(5).count == 1 && desk.worker.phase == .idle)  // it was the one shown
        #expect(desk.bar.lists)
        desk.press(53)
        #expect(!desk.bar.lists && desk.bar.isVisible)
    }

    @Test func theEndOfALongAnswerIsInReach() async throws {
        func answer(_ v: NSView) -> NSScrollView? { (v as? NSScrollView).flatMap { ($0.documentView as? NSTextView)?.isEditable == false ? $0 : nil } ?? v.subviews.lazy.compactMap(answer).first }
        let desk = Desk()
        desk.bar.open()
        desk.worker.phase = .answer((1...80).map { "\($0). **Item \($0)** with some more words about it, so that the line is long enough to wrap in the bar." }.joined(separator: "\n"))
        try await desk.settle(0.3)
        let scroll = try #require(answer(desk.bar.contentView!)), text = scroll.documentView as! NSTextView, height = text.frame.height
        #expect(height > scroll.frame.height * 2)
        text.layoutManager!.ensureLayout(for: text.textContainer!)
        #expect(height >= text.layoutManager!.usedRect(for: text.textContainer!).height)
    }

    @Test func shiftReturnMakesANewLine() {
        let desk = Desk()
        desk.bar.open()
        desk.type("one")
        desk.press(36, .shift)
        desk.type("two")
        desk.press(36, .option)
        #expect(desk.bar.model.text == "one\ntwo\n" && desk.worker.phase == .idle)
    }

    /// An accent, or Japanese, before it is a letter: the hint is not under it.
    @Test func aHalfTypedLetterCounts() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.editor?.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await desk.settle()
        #expect(!desk.bar.model.text.isEmpty)
    }

    @Test func whatWasSaidIsNotLost() async throws {
        let desk = Desk()
        desk.voice.says = "in Lisbon"
        desk.bar.open()
        desk.type("a flat")
        desk.bar.listen()
        #expect(desk.bar.with("in Lis") == "a flat in Lis")
        desk.bar.clickElsewhere()
        try await desk.settle(until: { desk.bar.model.text == "a flat in Lisbon" })
        #expect(desk.bar.model.text == "a flat in Lisbon" && !desk.bar.isVisible && desk.worker.phase == .idle)
        // Return, then Cancel: the next recording does not start by itself.
        desk.bar.open()
        desk.voice.slow = 0.05
        desk.bar.listen()
        desk.press(36)
        desk.press(53)
        try await desk.settle(0.1)
        #expect(desk.bar.model.text == "a flat in Lisbon" && desk.bar.isVisible)
        desk.bar.listen()
        desk.bar.heard(start: false)
        try await desk.settle(until: { desk.bar.model.text == "a flat in Lisbon in Lisbon" })
        #expect(desk.worker.phase == .idle && desk.bar.model.text == "a flat in Lisbon in Lisbon")
        // Elsewhere before the last words are read, a Return that was typed starts nothing.
        desk.bar.listen()
        desk.press(29, [], "0")
        desk.press(36, [], "\r")
        desk.bar.clickElsewhere()
        desk.bar.open()
        try await desk.settle(until: { desk.bar.model.text == "a flat in Lisbon in Lisbon in Lisbon" })
        #expect(desk.bar.model.text == "a flat in Lisbon in Lisbon in Lisbon" && desk.worker.phase == .idle)
        // A letter, then Send: the letter is there, and nothing has started without it.
        desk.bar.listen()
        desk.press(29, [], "0")
        desk.bar.heard(start: true)
        try await desk.settle(until: { desk.bar.model.text.hasSuffix("in Lisbon0") })
        #expect(desk.bar.model.text.hasSuffix("in Lisbon0") && desk.worker.phase == .idle)
        // A letter, then Return: both, in this order.
        desk.bar.listen()
        desk.press(29, [], "1")
        desk.press(36, [], "\r")
        try await desk.settle(until: { desk.worker.phase != .idle })
        #expect(desk.bar.model.text.hasSuffix("in Lisbon1"))  // sent, and given back as no AI is set up
        #expect(desk.worker.phase != .idle)
        desk.voice.problem = "No microphone was found."
        desk.bar.leave()
        #expect(desk.voice.problem == nil)
    }

    @Test func aClickMeantForStopStartsNothing() {
        let desk = Desk()
        desk.end("42")
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        desk.bar.sendEvent(click)
        #expect(now() < desk.worker.endedAt + 0.5 && desk.worker.phase == .answer("42"))
    }

    /// One line of text, typed or spoken: the bar keeps its height all the way.
    @Test func theBarKeepsItsHeightWhileOneSpeaks() async throws {
        let desk = Desk(), words = "Find a quiet flat in Lisbon"
        var heights: [String: Set<CGFloat>] = [:]
        func measure(_ state: String, _ seconds: Double = 0.1) async throws {
            for _ in 0..<Int(seconds / 0.01) {
                try await desk.settle(0.01)
                heights[state, default: []].formUnion([desk.bar.frame.height, desk.bar.frame.width / 600 * 52])
            }
        }
        (desk.voice.says, desk.voice.slow) = (words, 0.15)
        desk.bar.model.held = true
        desk.bar.show()
        try await measure("empty")
        desk.voice.listen()
        try await measure("held")
        desk.voice.heard = "Find a quiet"
        try await measure("words")
        desk.voice.heard = "Find a quiet flat in this one"
        try await measure("more words")
        desk.bar.model.held = false
        desk.bar.open()
        desk.bar.heard(start: false)
        try await measure("let go, then the final words", 0.3)
        #expect(desk.bar.model.text == words && desk.editor != nil)
        try await measure("typed")
        desk.bar.model.text = ""
        try await measure("sent")
        #expect(heights.values.allSatisfy { $0 == [52] }, "\(heights)")
    }

    @Test func theLineUnderTheAnswerFeelsThePointerAlsoWithoutTheKeyboard() async throws {
        let d = Desk(), runs = d.worker.harness.logs.appendingPathComponent("runs")
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        try Data().write(to: runs.appendingPathComponent("log"))
        d.bar.open()
        d.worker.phase = .working
        d.worker.record = Usage.Task(at: Date() - 5, settings: d.worker.setup.settings)
        d.worker.harness.got(["type": "end", "ok": true, "text": "Done.", "used": ["text": "Go", "tokens": [1, 1, 0, 0], "log": "log"] as [String: Any]])
        try await d.settle(0.3)
        d.bar.contentView!.layoutSubtreeIfNeeded()
        func find(_ v: NSView) -> Pointed.Area? { v as? Pointed.Area ?? v.subviews.lazy.compactMap(find).first }
        let area = try #require(find(d.bar.contentView!))
        area.updateTrackingAreas()
        #expect(area.bounds.width > 60 && area.bounds.height == 24 && area.trackingAreas.first?.options.contains(.activeAlways) == true)
        let e = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: d.bar.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        area.mouseEntered(with: e)
        #expect(d.bar.model.points)
        area.mouseExited(with: e)
        #expect(!d.bar.model.points)
    }

    @Test func atASideThePillStandsUprightAndAClickOpensIt() async throws {
        let d = Desk(), free = NSScreen.withPointer.visibleFrame
        d.bar.open()
        d.end("Done.")
        try await d.settle(until: { d.worker.phase == .answer("Done.") })
        func mouse(_ type: NSEvent.EventType, _ at: NSPoint) -> NSEvent { NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: d.bar.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        /// By `grip` in the window, until its corner is at x, y.
        func drop(_ x: Double, _ y: Double, by grip: NSPoint = NSPoint(x: 22, y: 16)) async throws {
            let start = d.bar.frame.origin
            var places = [NSPoint.zero, NSPoint(x: (x - start.x) / 2, y: (y - start.y) / 2), NSPoint(x: x - start.x, y: y - start.y)]
            d.bar.pointer = { places.count > 1 ? places.removeFirst() : places[0] }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseDragged] { d.bar.sendEvent(mouse(type, grip)) }
            try await d.settle(0.2)
            let held = (d.bar.model.side, d.bar.frame.width)
            d.bar.sendEvent(mouse(.leftMouseUp, grip))
            try await d.settle(0.5)
            #expect(held == (d.bar.model.side, d.bar.frame.width))  // its form is there before it is let go
        }
        for right in [true, false] {
            d.bar.open()
            try await d.settle()
            try await drop(right ? free.maxX - d.bar.frame.width + 40 : free.minX - 40, free.midY, by: NSPoint(x: 200, y: 24))  // the empty field
            #expect(d.bar.model.side && d.editor != nil && d.bar.frame.width == 340 && (right ? d.bar.frame.maxX == free.maxX - 8 : d.bar.frame.minX == free.minX + 8))
            d.bar.clickElsewhere()
            try await d.settle(0.3)
            #expect(d.bar.frame.size == NSSize(width: 44, height: 71) && (right ? d.bar.frame.maxX == free.maxX - 8 : d.bar.frame.minX == free.minX + 8), "\(d.bar.frame)")
            d.bar.open()
            try await d.settle(0.3)
            #expect(d.bar.frame.width == 340 && !d.bar.model.folded)
        }
        d.bar.clickElsewhere()
        try await d.settle(0.3)
        try await drop(free.midX, free.midY)
        #expect(!d.bar.model.side && d.bar.frame.size == NSSize(width: 430, height: 32), "\(d.bar.frame)")
        for corner in [NSPoint(x: free.maxX, y: free.minY - 20), NSPoint(x: free.minX - 20, y: free.maxY)] {  // never out of the screen, open or not
            try await drop(corner.x, corner.y)
            #expect(free.contains(d.bar.frame))
            d.bar.open()
            try await d.settle(0.3)
            #expect(free.contains(d.bar.frame))
            d.bar.clickElsewhere()
            try await d.settle(0.3)
        }
    }
}
