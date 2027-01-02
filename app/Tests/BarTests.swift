import AppKit
import AVFoundation
import Testing
@testable import Hansom

/// A bar that believes it is on the screen, and never is.
final class HiddenBar: Bar {
    private var shown = false
    /// Each fixture has its own desktop. A different test cannot take its keyboard.
    private var key = false
    override var isVisible: Bool { shown }
    override var isKeyWindow: Bool { key }
    override func orderFrontRegardless() { shown = true }
    /// On the screen after all, but not to be seen: buttons take no click otherwise.
    func ghost() {
        alphaValue = 0
        super.orderFrontRegardless()
    }
    override func makeKey() {
        guard !key, shown, canBecomeKey else { return }
        key = true
        windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    }
    private(set) var continues = 0
    override func continueTask() { continues += 1; super.continueTask() }
    var delaysEditor = false
    override func typeHere() { if !delaysEditor { super.typeHere() } }
    override func hideWindow(_ sender: Any?) {
        super.hideWindow(sender)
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
    private(set) var decodes = 0
    var fails = false
    override func listen() {
        guard !listening else { return }
        let sound = Sound()
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000)!
        buffer.frameLength = 8000
        buffer.floatChannelData![0].initialize(repeating: 0, count: 8000)
        _ = sound.add(buffer)
        record(sound) { [self] _ in
            let (words, failure, delay) = await MainActor.run {
                decodes += 1
                return (says, fails, slow)
            }
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            if failure { throw CocoaError(.fileReadUnknown) }
            return words
        }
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
        bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bar.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
    }
    func click(at point: NSPoint, count: Int = 1) async throws {
        bar.pointer = { point }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            bar.sendEvent(NSEvent.mouseEvent(with: type, location: bar.convertPoint(fromScreen: point), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bar.windowNumber, context: nil,
                eventNumber: 0, clickCount: count, pressure: 1)!)
        }
        try await settle()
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

    @Test func copyAnswerKeepsLiteralCellsAndSingleColumns() {
        let desk = Desk(), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for cells in ["=B2*C2*D2\t_x_\t[1]\t\n\n\t\t\t\n# literal\t**hi**\n  ",
                      "\n__init__\n\n- item\n[1]\nvalue  \n", "\t", "", "a\r\nb\r", "_e\u{301}_", "_é_",
                      "```tsv\nx\n```\n```\nhttps://example.com\tR&amp;D"] {
            let answer = "```tsv\n\(cells)\n```"
            desk.bar.copy(answer, to: board)
            #expect(Answer.styled(answer).string.utf8.elementsEqual(cells.utf8))
            #expect(board.string(forType: .string)?.utf8.elementsEqual(cells.utf8) == true)
        }
        let rich = "**Report**\n[Source](https://example.org)"
        #expect(Answer.cells(rich) == nil && Answer.cells("```tsv\n```") == nil)
        #expect(Answer.plain(rich) == "Report\nSource (https://example.org)")
    }

    @Test func completedReceiptWithExplicitCellsKeepsBoth() throws {
        let desk = Desk(), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let text = "Report ready.", cells = "A\t_e\u{301}_\r\n\r\n  "
        desk.worker.phase = .working
        desk.worker.harness.got(["type": "end", "ok": true, "text": text, "cells": cells])
        #expect(desk.worker.phase == .answer(text, cells: cells))
        let output = try #require(App.terminalOutput(desk.worker.phase))
        #expect(output.code == 0 && output.lines == ["cells-base64: " + Data(cells.utf8).base64EncodedString(), "answer: " + text])
        desk.end("Later problem", ok: false)
        desk.worker.showLast()
        desk.bar.copyCells(to: board)
        #expect(desk.worker.phase == .answer(text, cells: cells))
        #expect(board.string(forType: .string)?.utf8.elementsEqual(cells.utf8) == true)
        desk.end("Another answer")
        #expect(desk.bar.cells == nil)
    }

    @Test(arguments: [false, true]) func partialResultKeepsItsReceiptAndExactCells(submitted: Bool) throws {
        let desk = Desk(), board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        desk.end("Previous answer")
        desk.worker.phase = .working
        let receipt = "South save unverified.", cells = "\t_e\u{301}_\r\n\r\n  "
        var event: [String: Any] = ["type": "end", "ok": false, "text": receipt, "cells": cells]
        if submitted { event["outcome"] = "submitted" }
        desk.worker.harness.got(event)
        let phase = desk.worker.phase
        switch phase {
        case .submitted(let text, _): #expect(submitted && text == receipt)
        case .problem(let text, _, _): #expect(!submitted && text == receipt)
        default: Issue.record("Expected the terminal receipt")
        }
        #expect(Usage.Task.End(phase) == (submitted ? .submitted : .problem))
        desk.bar.copyCells(to: board)
        #expect(board.string(forType: .string)?.utf8.elementsEqual(cells.utf8) == true)
        let output = try #require(App.terminalOutput(phase)), lines = output.lines
        #expect(output.code == (submitted ? 2 : 1))
        #expect(lines.count == 2 && lines.last == (submitted ? "submitted: " : "problem: ") + receipt)
        let prefix = "cells-base64: ", encoded = try #require(lines.first)
        #expect(encoded.hasPrefix(prefix) && Data(base64Encoded: String(encoded.dropFirst(prefix.count))) == Data(cells.utf8))
        #expect(App.terminalOutput(.problem(receipt))?.lines == ["problem: South save unverified."])
        desk.worker.showLast()
        #expect(desk.bar.cells == nil && desk.worker.phase == .answer("Previous answer"))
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
            #expect(desk.worker.phase == .answer("42") && desk.worker.known && desk.editor?.string == "and then", "\(way)")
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
        let compactHeight = desk.bar.frame.height
        #expect(desk.editor == nil && !desk.bar.canBecomeKey && compactHeight <= 48)  // a pill
        desk.worker.phase = .paused(goesOn: nil)
        try await desk.settle()
        #expect(desk.bar.frame.height > compactHeight)  // the words are there to send, and no Resume goes past them
        let open = desk.bar.frame.height
        desk.bar.change()
        #expect(desk.editor?.string == "later")
        desk.press(53)
        desk.bar.sendEvent(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: desk.bar.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
        try await desk.settle()
        #expect(desk.worker.phase == .paused(goesOn: nil) && desk.bar.isVisible && !desk.bar.isKeyWindow && desk.bar.frame.height == open && desk.bar.model.text == "later")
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
            if provider == nil { t.destination = desk.worker.setup.settings.historyDestination }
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
        #expect(desk.worker.phase == .answer("28 degrees.") && desk.worker.goesOn && desk.bar.model.text == "And on Sunday?")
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
        desk.bar.list(true)  // Recent in the More menu.
        try await desk.settle()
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
        desk.bar.finishRecording()
        try await desk.settle(until: { desk.bar.model.text == "a flat in Lisbon in Lisbon" })
        #expect(desk.worker.phase == .idle && desk.bar.model.text == "a flat in Lisbon in Lisbon")
        // Elsewhere before the last words are read, a Return that was typed starts nothing.
        desk.bar.listen()
        desk.press(29, [], "0")
        desk.press(36, [], "\r")
        desk.bar.clickElsewhere()
        desk.bar.open()
        try await desk.settle(until: { desk.bar.model.text == "a flat in Lisbon in Lisbon in Lisbon0" })
        #expect(desk.bar.model.text == "a flat in Lisbon in Lisbon in Lisbon0" && desk.worker.phase == .idle)
        // A letter, then Send: the letter is there, and nothing has started without it.
        desk.voice.says = "near transit"
        desk.bar.listen()
        desk.press(7, [], "x")
        desk.bar.finishRecording()
        let edited = "a flat in Lisbon in Lisbon in Lisbon0 near transitx"
        try await desk.settle(until: { !desk.voice.listening && desk.bar.input == edited })
        #expect(desk.bar.input == edited && desk.worker.phase == .idle)
        // A Return pressed before the transcript is ready must not send the edits.
        desk.voice.says = "in Lisbon"
        desk.bar.listen()
        desk.press(29, [], "1")
        desk.press(36, [], "\r")
        try await desk.settle(until: { desk.bar.model.text.hasSuffix("in Lisbon1") })
        #expect(desk.worker.phase == .idle)
        desk.press(36, [], "\r")
        #expect(desk.worker.phase != .idle)
        desk.voice.problem = "No microphone was found."
        desk.bar.leave()
        #expect(desk.voice.problem == nil)
    }

    @Test func releaseDecodesOnceAndLeavesAnEditableDraft() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.type("Find")
        desk.voice.says = "a quiet street"
        desk.voice.slow = 0.05
        desk.bar.hold()
        try await desk.settle(0.35)
        #expect(desk.voice.decodes == 0 && desk.bar.input == "Find")
        desk.bar.release()
        desk.bar.finishRecording()
        #expect(desk.voice.transcribing)
        try await desk.settle(until: { !desk.voice.listening })
        #expect(desk.voice.decodes == 1 && desk.bar.input == "Find a quiet street")
        #expect(desk.worker.phase == .idle && desk.editor != nil)
    }

    @Test(arguments: [true, false]) func leavingDuringDictationKeepsEditsAndCancelsSend(afterDecode: Bool) async throws {
        let desk = Desk()
        desk.bar.open()
        desk.type("Find")
        desk.voice.says = "red"
        desk.voice.slow = 0.05
        desk.bar.listen()
        desk.bar.delaysEditor = true
        desk.bar.makeFirstResponder(nil)
        desk.press(7, [], "x")
        desk.press(51, [], "\u{7f}")
        desk.press(36, .shift, "\r")
        desk.press(14, [], "é")
        desk.press(36, [], "\r")
        desk.bar.finishRecording()
        if afterDecode {
            try await desk.settle(until: { desk.bar.input == "Find red" })
            #expect(desk.bar.input == "Find red")
            desk.press(11, [], "b")
            desk.bar.orderOut(nil)
        } else { desk.bar.clickElsewhere() }
        let expected = afterDecode ? "Find red\néb" : "Find red\né"
        try await desk.settle(until: { desk.bar.input == expected })
        #expect(desk.bar.input == expected && desk.worker.phase == .idle)
        #expect(!desk.bar.isKeyWindow && !desk.bar.isVisible && desk.voice.decodes == 1)
        desk.bar.delaysEditor = false
        desk.bar.open()
        try await desk.settle()
        #expect(desk.editor?.string == expected)
    }

    @Test func theFirstEditAfterDecodeWaitsForTheField() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.voice.says = "Find red"
        desk.bar.delaysEditor = true
        desk.bar.makeFirstResponder(nil)
        desk.bar.hold()
        desk.bar.release()
        try await desk.settle(until: { !desk.voice.listening && desk.bar.input == "Find red" })
        #expect(desk.editor == nil)
        desk.press(7, [], "x")
        // No further key or focus call is needed for the pending edit to become visible.
        try await desk.settle(until: { desk.bar.input == "Find redx" })
        #expect(desk.bar.input == "Find redx")
        #expect(desk.voice.decodes == 1 && desk.worker.phase == .idle)
    }

    @Test func failedDecodePreservesTheDraftAndDoesNotSend() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.type("Existing draft")
        desk.voice.fails = true
        desk.bar.listen()
        desk.bar.send()
        desk.bar.finishRecording()
        try await desk.settle(until: { !desk.voice.listening })
        #expect(desk.voice.decodes == 1 && desk.voice.problem != nil)
        #expect(desk.bar.input == "Existing draft" && desk.worker.phase == .idle)

        desk.voice.slow = 0.04
        desk.bar.listen()
        desk.press(29, [], "0")
        desk.press(36, [], "\r")
        try await desk.settle(until: { desk.bar.input.hasSuffix("0") })
        #expect(desk.bar.input == "Existing draft0" && desk.worker.phase == .idle)
    }

    @Test func cancelledDecodeCannotOverwriteTheNextRecording() async throws {
        let desk = Desk()
        desk.bar.open()
        desk.voice.says = "old task"
        desk.voice.slow = 0.3
        desk.bar.listen()
        desk.bar.send()
        try await desk.settle(until: { desk.voice.decodes == 1 })
        desk.bar.drop()
        desk.voice.says = "new task"
        desk.voice.slow = 0
        desk.bar.hold()
        desk.bar.release()
        try await desk.settle(until: { !desk.voice.listening })
        #expect(desk.voice.decodes == 2 && desk.bar.input == "new task" && desk.worker.phase == .idle)
    }

    @Test func aRepeatedClickOnANewStopIsIgnored() throws {
        let desk = Desk()
        desk.worker.phase = .working
        desk.worker.overBar = { true }
        desk.worker.overStop = { true }
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        click.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(getpid()))
        click.setIntegerValueField(.mouseEventClickState, value: 2)
        #expect(click.getIntegerValueField(.mouseEventClickState) == 2)
        desk.worker.input.told(.clicked, click)
        #expect(desk.worker.phase == .working)
        click.setIntegerValueField(.mouseEventClickState, value: 1)
        desk.worker.input.told(.clicked, click)
        #expect(desk.worker.phase == .stopped)
    }

    @Test func aDoubleClickStillReachesSelectableText() async throws {
        final class Words: NSTextView {
            var clicks: [Int] = []
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { clicks.append(event.clickCount) }
            override func mouseUp(with event: NSEvent) {}
        }
        let desk = Desk(), words = Words(frame: NSRect(x: 0, y: 0, width: 100, height: 36))
        defer { desk.bar.orderOut(nil) }
        desk.bar.ghost()
        desk.bar.show()
        try await desk.settle()
        words.string = "Select a word"
        words.isSelectable = true
        words.isEditable = false
        try #require(desk.bar.contentView).addSubview(words)
        let spot = desk.bar.convertPoint(toScreen: words.convert(NSPoint(x: 10, y: 10), to: nil))
        try await desk.click(at: spot, count: 2)
        #expect(words.clicks == [2])
    }

    @Test(arguments: [true, false]) func aQuestionNeedsAFreshClickAfterItAppears(_ yes: Bool) async throws {
        // Route a press through the panel and invoke the same action as the rendered decision button.
        final class Decision: NSView {
            var choose: () -> Void = {}
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) {}
            override func mouseUp(with event: NSEvent) { choose() }
        }
        let desk = Desk(), window = FixtureWindow(), decision = Decision(frame: NSRect(x: 0, y: 0, width: 40, height: 28))
        defer { desk.bar.orderOut(nil) }
        desk.bar.ghost()
        desk.bar.show()
        try await desk.settle()
        func event(_ type: NSEvent.EventType, at time: Double, count: Int = 1) throws {
            let point = decision.convert(CGPoint(x: 10, y: 10), to: nil)
            desk.bar.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: time, windowNumber: desk.bar.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)))
        }
        try #require(desk.bar.contentView).addSubview(decision)
        var activations = 0
        decision.choose = {
            activations += 1
            if let request = desk.worker.pendingQuestion { desk.bar.answerButton(yes, for: request) }
        }
        try event(.leftMouseDown, at: now())
        desk.worker.askForDocumentAccess(window.session())
        let request = try #require(desk.worker.pendingQuestion)
        let early = now()
        try await desk.settle(0.56)
        try event(.leftMouseUp, at: now())
        #expect(activations == 1 && desk.worker.pendingQuestion == request)
        try event(.leftMouseDown, at: early)
        try event(.leftMouseUp, at: now())
        #expect(activations == 2 && desk.worker.pendingQuestion == request)
        try event(.leftMouseDown, at: now(), count: 2)
        try event(.leftMouseUp, at: now(), count: 2)
        #expect(activations == 2 && desk.worker.pendingQuestion == request)
        try event(.leftMouseDown, at: now())
        try event(.leftMouseUp, at: now())
        #expect(activations == 3 && desk.worker.phase == (yes ? .working : .stopped))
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
        desk.voice.hears = true
        desk.voice.level.now = 0.8
        try await measure("loud")
        #expect(desk.voice.decodes == 0 && desk.bar.model.text.isEmpty)
        desk.bar.model.held = false
        desk.bar.open()
        desk.bar.finishRecording()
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

    /// Forty conversations, the newest first; the one of `turns` has three. In both forms of the bar.
    @Test(arguments: [false, true]) func everyEarlierTaskIsInReachAndGoesAlone(side: Bool) async throws {
        let d = Desk(), logs = d.worker.harness.logs, runs = logs.appendingPathComponent("runs"), usage = Usage(logs)
        try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let ids = (0..<40).map { _ in UUID() }, turns = 20
        func add(_ i: Int, _ turn: Int = 0) throws {
            var t = Usage.Task(at: Date() - Double(i) * 7000 + Double(turn), end: .finished, provider: "p", model: "m", text: turn == 0 ? "Task \(i)" : "More \(turn)", log: "\(i)-\(turn).jsonl")
            t.session = ids[i]
            let said = String(decoding: try JSONSerialization.data(withJSONObject: [["parts": [["content": "Answer \(i)-\(turn)"]]]]), as: UTF8.self)
            let span: [String: Any] = ["name": "invoke_agent Hansom", "attributes": [["key": "gen_ai.output.messages", "value": ["stringValue": said]]]]
            try JSONSerialization.data(withJSONObject: ["resourceSpans": [["scopeSpans": [["spans": [span]]]]]]).write(to: runs.appendingPathComponent(t.log!))
            usage.add(t)
        }
        for i in ids.indices { try add(i) }
        for turn in 1...2 { try add(turns, turn) }
        func files() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: runs.path)) }
        func scroll(_ v: NSView) -> NSScrollView? { (v as? NSScrollView).flatMap { $0.documentView is NSTextView ? nil : $0 } ?? v.subviews.lazy.compactMap(scroll).first }
        func top() throws -> Double { try #require(scroll(d.bar.contentView!)).contentView.bounds.minY }
        d.bar.model.side = side
        d.bar.ghost()
        d.bar.open()
        d.press(125)  // down, in the empty field
        try await d.settle(0.3)
        #expect(d.bar.lists && d.bar.model.earlier.map(\.id) == ids && d.bar.model.chosen == ids[0])
        #expect(d.bar.frame.height < 420 && d.bar.frame.width == (side ? 340 : 600))
        #expect(try top() == 0)

        for _ in 0..<turns { d.press(125) }
        try await d.settle(0.3)
        let before = try top()
        #expect(d.bar.model.chosen == ids[turns] && before > 100)
        let all = try files()
        d.press(51)
        #expect(d.bar.model.sure == ids[turns])
        d.press(36)  // too soon
        d.press(53)  // no
        #expect(d.bar.lists && d.bar.model.sure == nil && d.bar.model.earlier.count == 40)
        d.press(51)
        try await d.settle(0.3)
        d.press(51)  // once more is no yes
        #expect(d.bar.model.earlier.count == 40)
        #expect(try files() == all)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: runs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs.path) }
        d.press(36)
        #expect(d.bar.model.deletionProblem != nil && d.bar.model.sure == nil)
        #expect(try files() == all)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runs.path)
        d.bar.retryDeletion()
        try await d.settle(0.3)
        #expect(d.bar.model.deletionProblem == nil)
        var left = ids
        left.remove(at: turns)
        #expect(d.bar.model.earlier.map(\.id) == left && d.bar.model.chosen == ids[turns + 1] && d.bar.model.sure == nil)
        #expect(try all.subtracting(files()) == ["20-0.jsonl", "20-1.jsonl", "20-2.jsonl"])
        #expect(Usage(logs).sessions(.max).map(\.id) == left)
        #expect(try abs(top() - before) < 30)  // the list stays where it was

        // The last one, by the pointer: its cross, and "Delete" in that place.
        d.press(125, .command)
        try await d.settle(0.3)
        let view = try #require(scroll(d.bar.contentView!))
        #expect(d.bar.model.chosen == ids[39] && view.documentVisibleRect.maxY >= view.documentView!.frame.height - 1, "\(view.documentVisibleRect) \(view.documentView!.frame) \(ids.firstIndex(of: d.bar.model.chosen!)!)")
        func click(_ x: Double) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                d.bar.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 28), modifierFlags: [], timestamp: 0, windowNumber: d.bar.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        let edge = view.contentView.convert(NSPoint(x: view.contentView.bounds.maxX, y: 0), to: nil).x  // a scroll bar that is always there takes room
        click(edge - 26)
        try await d.settle(0.3)
        #expect(d.bar.model.sure == ids[39])
        click(edge - 40)
        try await d.settle(0.3)
        left.removeLast()
        #expect(d.bar.model.earlier.map(\.id) == left && d.bar.model.chosen == ids[38])
        #expect(view.documentVisibleRect.maxY <= view.documentView!.frame.height + 1)
        d.press(36)  // the oldest opens
        try await d.settle()
        #expect(d.worker.phase == .answer("Answer 38-0") && !d.bar.lists)
        // Letters are for the field, and then so are the keys.
        d.bar.new()
        d.press(125)
        d.type("x")
        #expect(!d.bar.lists)
        d.press(51)
        #expect(d.worker.recent(.max).count == 38)
        // Down to the last one there is.
        for s in d.worker.recent(.max).dropFirst() { _ = try d.worker.delete(s.removal) }
        d.bar.new()
        d.bar.list(false)
        d.press(125)
        d.press(51)
        try await d.settle(0.3)
        d.press(36)
        #expect(d.worker.recent(.max).isEmpty && !d.bar.lists && !d.bar.model.recent && d.bar.isVisible)
        #expect(try files().isEmpty)
    }

    @Test func theWorkingSpeakButtonOpensAndFinishesADraftAtTheSamePoint() async throws {
        let desk = Desk()
        defer { desk.bar.orderOut(nil) }
        desk.worker.setup.settings.talk = nil
        desk.worker.known = true
        desk.voice.says = "Use the second document"
        desk.bar.ghost()
        desk.bar.show()
        desk.worker.phase = .working
        try await desk.settle(0.16)
        let stop = desk.bar.dockStop
        try #require(desk.bar.frame.contains(stop) && stop.width > 0)
        let speak = CGPoint(x: stop.minX - 28, y: stop.midY)
        desk.bar.pointer = { speak }
        desk.worker.overBar = { true }
        #expect(!desk.worker.overStop())
        desk.worker.input.told(.clicked, try #require(CGEvent(source: nil)))
        #expect(desk.worker.phase == .working)  // The panel still owns this press.
        try await desk.click(at: speak)
        #expect(desk.voice.listening && desk.worker.phase == .paused(goesOn: nil))
        try await desk.click(at: speak, count: 2)
        #expect(desk.voice.listening && desk.voice.decodes == 0)
        try await desk.click(at: speak)
        try await desk.settle(until: { !desk.voice.listening })
        #expect(desk.bar.input == desk.voice.says && desk.worker.phase == .paused(goesOn: nil))
        #expect(desk.editor?.string == desk.voice.says)
        try await desk.click(at: speak, count: 2)  // The transcript appeared between clicks.
        #expect(desk.bar.input == desk.voice.says && desk.worker.phase == .paused(goesOn: nil))
        #expect(!desk.voice.listening && desk.voice.decodes == 1)
        try await desk.click(at: speak)
        // The fixture has no configured model; only a fresh Send reaches this error.
        guard case .problem = desk.worker.phase else { Issue.record("The primary button did not send the transcript"); return }
        // A running task once again offers Speak under the same pointer.
        desk.bar.model.text = ""
        desk.worker.phase = .working
        try await desk.settle()
        try await desk.click(at: speak, count: 2)
        #expect(desk.worker.phase == .working && !desk.voice.listening)
    }

    @Test func aRepeatedClickOnTheRecordingCornerCannotStopTheTask() async throws {
        let desk = Desk()
        defer { desk.bar.orderOut(nil) }
        desk.bar.ghost()
        desk.bar.show()
        desk.worker.phase = .working
        try await desk.settle(0.16)
        let stop = desk.bar.dockStop
        try #require(desk.bar.frame.contains(stop) && stop.width > 0)
        let corner = CGPoint(x: stop.midX, y: stop.midY)
        desk.bar.model.text = "Earlier draft"
        desk.bar.listen()
        try await desk.settle()
        try await desk.click(at: corner)
        #expect(!desk.voice.listening && desk.bar.input == "Earlier draft" && desk.worker.phase == .paused(goesOn: nil))
        try await desk.click(at: corner, count: 2)
        #expect(desk.worker.phase == .paused(goesOn: nil))
        try await desk.click(at: corner)
        #expect(desk.worker.phase == .stopped && desk.bar.input == "Earlier draft")
    }

    /// A real click at the same screen point stops a paused task, whichever corner holds the bar.
    @Test func atASideATaskCanBeChangedAndStopped() async throws {
        let d = Desk(), free = NSScreen.withPointer.visibleFrame
        // Other test processes can also be moving a bar. Keep these placements local to this process.
        let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        defer { d.bar.orderOut(nil); defaults.setVolatileDomain(saved, forName: domain) }
        for right in [false, true] {
            for top in [false, true] {
                let offset = NSPoint(x: right ? 100_000 : -100_000, y: top ? -8 : 8)
                defaults.setVolatileDomain(saved.merging(["barPlace": NSStringFromPoint(offset)]) { _, new in new }, forName: domain)
                d.bar.model.side = true
                d.bar.ghost()
                d.bar.show()
                d.worker.started = Date() - 12
                d.worker.doing = "Pressing Filters"
                d.worker.phase = .working
                try await d.settle(0.16)
                let frame = d.bar.frame, stop = d.bar.dockStop, point = NSPoint(x: stop.midX, y: stop.midY)
                #expect(frame.width <= 136 && frame.height <= 120 && frame.contains(stop))
                #expect(stop.width >= 44 && stop.height >= 24)
                #expect(right ? frame.maxX == free.maxX - 8 : frame.minX == free.minX + 8)
                #expect(top ? frame.maxY == free.maxY - 8 : frame.minY == free.minY + 8)
                d.bar.pointer = { NSPoint(x: stop.minX - 2, y: point.y) }
                #expect(!d.worker.overStop())
                d.bar.pointer = { point }
                #expect(d.worker.overStop())
                d.worker.doing = "Thinking"
                d.bar.model.doingAt = Date() - 15
                try await d.settle()
                let waiting = d.bar.frame.size
                #expect(waiting == frame.size && d.bar.dockStop == stop && d.worker.overStop())
                d.worker.doing = "Pressing a button with a name much longer than what fits at the side of the screen"
                try await d.settle()
                let long = d.bar.frame.size
                #expect(long.height > frame.height && d.bar.dockStop == stop && d.worker.overStop())
                var paused = NSRect.zero
                for goesOn in [nil, 3] {
                    d.worker.phase = .paused(goesOn: goesOn)
                    try await d.settle()
                    paused = d.bar.frame
                    #expect(d.bar.dockStop == stop && d.worker.overStop())
                    if goesOn == nil { #expect(paused.height > frame.height) }
                }
                // The direct entry occupies the row next to the anchored controls.
                let changeY = top ? stop.minY - 12 : stop.maxY + 12
                try await d.click(at: NSPoint(x: paused.midX, y: changeY))
                #expect(d.worker.phase == .paused(goesOn: nil) && d.bar.model.opened && d.editor != nil)
                d.bar.leave() // Fold the editor to test the docked Stop button at the same point.
                d.bar.ghost()
                try await d.settle()
                #expect(d.bar.dockStop == stop && d.worker.phase == .paused(goesOn: nil))
                try await d.click(at: point)
                #expect(d.worker.phase == .stopped)
                if ProcessInfo.processInfo.environment["HANSOM_DOCK_MEASURE"] != nil {
                    print("dock right=\(right) top=\(top) working=\(frame) wait=\(waiting) long=\(long) paused=\(paused) Stop=\(stop) click=\(point)")
                }
            }
        }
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

extension BarTests {
    @MainActor fileprivate final class History {
        let desk = Desk(), ids = (0..<40).map { _ in UUID() }
        var runs: URL { desk.worker.harness.logs.appendingPathComponent("runs") }
        init(side: Bool) async throws {
            try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
            for i in ids.indices {
                var t = Usage.Task(at: Date() - Double(i) * 7000, end: .finished, provider: "p", model: "m", text: "Task \(i)", log: "\(i).jsonl")
                t.session = ids[i]
                try Data().write(to: runs.appendingPathComponent(t.log!))
                Usage(desk.worker.harness.logs).add(t)
            }
            desk.bar.model.side = side
            desk.bar.ghost()
            desk.bar.open()
            desk.press(125)
            try await desk.settle(0.3)
        }
        func gone() { try? FileManager.default.removeItem(at: runs.deletingLastPathComponent()) }
        var left: [UUID] { Usage(desk.worker.harness.logs).sessions(.max).map(\.id) }
        var scroll: NSScrollView {
            func find(_ v: NSView) -> NSScrollView? { (v as? NSScrollView).flatMap { $0.documentView is NSTextView ? nil : $0 } ?? v.subviews.lazy.compactMap(find).first }
            return find(desk.bar.contentView!)!
        }
        var top: Double { scroll.contentView.bounds.minY }
        /// Where the rows end, in the window: a scroll bar that is always there takes room.
        var edge: Double { scroll.contentView.convert(NSPoint(x: scroll.contentView.bounds.maxX, y: 0), to: nil).x }
        /// As a wheel does, by the real scroll view.
        func wheel(_ by: Int32) async throws {
            for _ in 0..<10 {
                let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by / 10, wheel2: 0, wheel3: 0)!
                scroll.scrollWheel(with: NSEvent(cgEvent: e)!)
            }
            try await desk.settle(0.4)
        }
        /// The knob of the scroll bar, dragged: what AppKit does with each move of it.
        func drag(to part: Double) async throws {
            let real = scroll.verticalScroller!, knob = Knob(frame: real.frame)
            scroll.verticalScroller = knob
            knob.doubleValue = part
            knob.sendAction(real.action, to: real.target)
            scroll.verticalScroller = real
            try await desk.settle(0.4)
        }
        final class Knob: NSScroller { override var hitPart: NSScroller.Part { .knob } }
        func click(x: Double, y: Double, count: Int = 1) {
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                desk.bar.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: desk.bar.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!)
            }
        }
    }

    /// The wheel or the scroll bar moves the list, not what the keys are at: then the first key brings that back, and does no more.
    @Test(arguments: [false, true], [false, true]) func whatIsOutOfSightIsNotDeleted(side: Bool, bar: Bool) async throws {
        let h = try await History(side: side), d = h.desk
        defer { h.gone() }
        func away() async throws {
            if bar { try await h.drag(to: 0.9) } else { try await h.wheel(-600) }
            #expect(h.top > 100)
        }
        #expect(d.bar.model.chosen == h.ids[0] && h.top == 0)
        for key in [UInt16(51), 36] {
            try await away()
            d.press(key)
            #expect(d.bar.model.sure == nil && d.bar.lists)
            try await d.settle(0.3)
            #expect(h.top == 22 && d.bar.model.chosen == h.ids[0])
        }
        // Asked, and then scrolled away, or away and back: no longer asked.
        for back in [false, true] {
            d.press(51)
            #expect(d.bar.model.sure == h.ids[0])
            try await away()
            #expect(d.bar.model.sure == nil)
            if back { if bar { try await h.drag(to: 0) } else { try await h.wheel(3000) } }
            #expect(h.left == h.ids)
            if !back { d.press(36) }
            try await d.settle(0.3)
        }
        #expect(h.left == h.ids && d.bar.lists && d.bar.model.sure == nil)
        // In sight, asked and answered: that one, and no other.
        d.press(125)
        try await d.settle(0.3)
        d.press(51)
        try await d.settle(0.3)
        d.press(36)
        #expect(h.left == [h.ids[0]] + h.ids[2...])
    }

    /// The Mac says what a double-click is: up to seconds. And the row that is clicked is the one that is there.
    @Test(arguments: [false, true]) func aSlowDoubleClickIsNoYes(side: Bool) async throws {
        let h = try await History(side: side), d = h.desk
        defer { h.gone() }
        d.press(125, .command)
        try await d.settle(0.3)
        let x = h.edge - 26
        h.click(x: x, y: 28)
        try await d.settle(0.6)
        #expect(d.bar.model.sure == h.ids[39])
        for n in 2...3 {
            h.click(x: x, y: 28, count: n)
            try await d.settle(0.3)
        }
        #expect(h.left == h.ids && d.bar.model.sure == h.ids[39])
        h.click(x: x - 14, y: 28)
        try await d.settle(0.3)
        #expect(h.left == h.ids.dropLast() && d.bar.model.sure == nil)
        h.click(x: x, y: 28, count: 2)  // the row that came there
        #expect(d.bar.model.sure == nil && h.left.count == 39)
    }

    /// Wherever the list is, the cross that is clicked is of the row that is there.
    @Test(arguments: [false, true]) func theRowThatIsClickedIsTheOneThatIsThere(side: Bool) async throws {
        let h = try await History(side: side), d = h.desk
        defer { h.gone() }
        let days = d.bar.model.earlier.indices.filter(d.bar.startsDay)
        for part in [1, 0.2, 0.45, 0.8, 0, 0.6] {
            try await h.drag(to: part)
            /// The row at that height in the window, if it is not the edge of one or a day.
            func under(_ up: Double) -> Int? {
                let y = h.top + h.scroll.documentVisibleRect.height + 14 - up  // the list ends 14 above the edge of the bar
                var at = 0.0
                for i in h.ids.indices {
                    if days.contains(i) { at += BarView.day }
                    if at + 3 < y, y < at + BarView.row - 3 { return i }
                    at += BarView.row
                }
                return nil
            }
            // Where the days begin depends on the time of the test: higher up there is a row.
            let up = try #require([28.0, 44, 60].first { under($0) != nil }), row = under(up)!
            h.click(x: h.edge - 26, y: up)
            #expect(d.bar.model.sure == h.ids[row], "\(part): \(row), not \(h.ids.firstIndex { $0 == d.bar.model.sure } ?? -1)")
        }
    }

    /// Point and speaking take the place of the list: its question is gone, and Return is for them.
    @Test func underPointOrSpeechTheListTakesNoKeys() async throws {
        for speaks in [false, true] {
            let h = try await History(side: false), d = h.desk
            defer { h.gone() }
            d.press(51)
            #expect(d.bar.model.sure == h.ids[0])
            try await d.settle(0.3)
            d.voice.says = "hello"
            if speaks { d.bar.listen() } else { d.worker.pointing.arm() }
            #expect(!d.bar.lists)
            for key in speaks ? [UInt16(36)] : [125, 51] { d.press(key) }
            try await d.settle(0.3)
            #expect(d.bar.model.sure == nil && h.left == h.ids)
            if speaks { #expect(d.bar.model.text == "hello" || d.worker.phase != .idle) } else {
                d.bar.dismissPoint()
                try await d.settle(0.3)
                #expect(d.bar.lists && d.bar.model.sure == nil)
                d.press(36)  // not asked any more: it opens
                #expect(!d.bar.lists && h.left == h.ids)
            }
        }
    }
}

@MainActor @Test(arguments: [Usage.Task.End.finished, .problem, .submitted])
func mixedReceiptHistoryKeepsCellsOnlyInMemory(end: Usage.Task.End) throws {
    func phase(_ text: String, cells: String? = nil) -> Worker.Phase {
        switch end {
        case .finished: .answer(text, cells: cells)
        case .submitted: .submitted(text, cells: cells)
        default: .problem(text, cells: cells)
        }
    }
    let desk = Desk(), worker = desk.worker, logs = worker.harness.logs, usage = Usage(logs)
    defer { try? FileManager.default.removeItem(at: logs) }
    try FileManager.default.createDirectory(at: usage.runs, withIntermediateDirectories: true)
    let receipt = "Pressed Save for SecretValue. Storage is unverified."
    let saved = "Pressed Save for [typed 11 chars]. Storage is unverified."
    let cells = "\tSecretValue\r\n\r\ne\u{301}  ", log = "receipt.jsonl"
    let message = String(decoding: try JSONSerialization.data(withJSONObject: [["role": "assistant", "parts": [["type": "text", "content": saved]]]]), as: UTF8.self)
    let span: [String: Any] = ["name": "invoke_agent Hansom", "attributes": [["key": "gen_ai.output.messages", "value": ["stringValue": message]]]]
    try JSONSerialization.data(withJSONObject: ["resourceSpans": [["scopeSpans": [["spans": [span]]]]]]).write(to: usage.runs.appendingPathComponent(log))

    worker.phase = .working
    worker.record = Usage.Task(at: Date(), settings: worker.setup.settings)
    var event: [String: Any] = ["type": "end", "ok": end == .finished, "text": receipt, "cells": cells,
                                "used": ["text": "Save and return cells", "tokens": [1, 1, 0, 0], "log": log] as [String: Any]]
    if end == .submitted { event["outcome"] = "submitted" }
    worker.harness.got(event)
    desk.bar.leaveForGood()
    desk.end("Different task")
    let session = try #require(worker.recent(1).first)
    #expect(session.tasks.last?.hadCells == true && session.tasks.last?.end == end)
    desk.bar.open(session)
    #expect(worker.phase == phase(saved, cells: cells))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    desk.bar.copyCells(to: board)
    #expect(board.string(forType: .string)?.utf8.elementsEqual(cells.utf8) == true)

    let reopened = Worker(setup: worker.setup, harness: Harness(logs: logs))
    #expect(reopened.show(try #require(reopened.recent(1).first)))
    let afterRestart = saved + "\n\nThe cells were not saved in history."
    #expect(reopened.phase == phase(afterRestart))
    #expect(reopened.goesOn == (end == .finished))
    #expect(reopened.before == (end == .finished ? [["Save and return cells", saved]] : []))
    for file in [usage.file, usage.runs.appendingPathComponent(log)] {
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("SecretValue"))
    }
    #expect(try worker.delete(session.removal))
    #expect(worker.recent(1).isEmpty && !worker.show(session))
}
