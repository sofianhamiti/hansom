import AppKit
import Darwin
import Testing
@testable import Hansom

/// HANSOM_HARNESS=its program: the real harness, the real worker and a real client of the assistants' socket, in a folder
/// of the test. No AI is set up in it, so no task gets as far as an app. What the harness itself does with a correction
/// is tested over its pipe.
extension BarTests {
    /// Speaks MCP over the socket, away from the main thread.
    private final class Client: Sendable {
        private let s: Int32
        init?(_ path: String) {
            var to = sockaddr_un()
            to.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &to.sun_path) { $0.copyBytes(from: Array(path.utf8).prefix($0.count - 1)) }
            s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard withUnsafePointer(to: &to, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 else { return nil }
            var limit = timeval(tv_sec: 5, tv_usec: 0)  // it says so at once, or something is wrong
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        deinit { close(s) }

        func call(_ tool: String, _ given: [String: String] = [:]) async -> String {
            await blocks(tool, given).first ?? "no answer"
        }

        func blocks(_ tool: String, _ given: [String: String] = [:]) async -> [String] {
            await result(tool, given).blocks
        }

        func result(_ tool: String, _ given: [String: String] = [:]) async -> (blocks: [String], bad: Bool, outcome: String?) {
            let ask = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": UUID().uuidString, "method": "tools/call", "params": ["name": tool, "arguments": given]] as [String: Any]) + [10]
            return await withCheckedContinuation { done in
                DispatchQueue.global().async { [s] in
                    _ = ask.withUnsafeBytes { send(s, $0.baseAddress, $0.count, 0) }
                    var all = Data(), byte: UInt8 = 0
                    while recv(s, &byte, 1, 0) == 1, byte != 10 { all.append(byte) }
                    let said = (try? JSONSerialization.jsonObject(with: all) as? [String: Any])?["result"] as? [String: Any]
                    let content = said?["content"] as? [[String: String]] ?? []
                    let outcome = (said?["structuredContent"] as? [String: String])?["outcome"]
                    done.resume(returning: (content.filter { $0["type"] == "text" }.compactMap { $0["text"] }, said?["isError"] as? Bool == true, outcome))
                }
            }
        }
    }

    @MainActor private final class Desk {
        let folder = URL(fileURLWithPath: "/tmp/hansom-test-\(UUID().uuidString.prefix(8))"), suite = "hansom.test.\(UUID())"  // a socket's path is short
        let worker: Worker, voice: FakeVoice, bar: HiddenBar, agents: Agents
        /// What went to the harness, by type.
        var sent: [String] = [], got: [String] = []

        init() throws {
            _ = NSApplication.shared
            worker = Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: suite)!)), harness: Harness(logs: folder.appendingPathComponent("logs")))
            voice = FakeVoice(home: folder)
            bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
            agents = Agents(worker: worker, socketPath: folder.appendingPathComponent("mcp").path)
            voice.model = .ready
            bar.front = { .current }
            worker.overBar = { false }
            try #require(!worker.setup.settings.filledIn)
            worker.harness.trace = { [weak self] line in
                let m = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(2).utf8)) as? [String: Any]
                let what = (m?["type"] as? String ?? line) + (m?["yes"].map { " \($0)" } ?? "")
                if line.hasPrefix(">") { self?.sent.append(what) } else { self?.got.append(what) }
            }
            try worker.harness.start()
            agents.on = true
        }

        func quit() {
            agents.on = false
            worker.quit()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        func until(_ what: String, _ met: () -> Bool) async throws {
            for _ in 0..<400 where !met() { try await Task.sleep(for: .milliseconds(10)) }
            try #require(met(), "\(what)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func anAssistantReceivesManualPasteStatusAndExactCellData() async throws {
        let desk = try Desk()
        defer { desk.quit() }
        try await Task.sleep(for: .milliseconds(200))
        let client = try #require(Client(desk.folder.appendingPathComponent("mcp").path))
        // Establish ownership on the real do_task connection without using a provider or opening a document.
        #expect(await client.call("do_task", ["task": "prepare cells"]).contains("not set up"))
        let cells = "\t[1]\t=B2*C2*D2\n\n_title_  \n"
        desk.worker.phase = .working
        desk.worker.harness.got(["type": "end", "ok": true, "text": "```tsv\n\(cells)\n```"])
        let blocks = await client.blocks("wait")
        #expect(blocks.count == 2 && blocks.first == "Manual paste required. Copy the following cells and paste them into the selected range.")
        #expect(blocks.last?.utf8.elementsEqual(cells.utf8) == true)
        let receipt = "South save unverified."
        for status in [nil, "submitted"] {
            desk.worker.phase = .working
            var event: [String: Any] = ["type": "end", "ok": false, "text": receipt, "cells": cells]
            if let status { event["outcome"] = status }
            desk.worker.harness.got(event)
            let mixed = await client.result("wait")
            #expect(mixed.outcome == status && mixed.bad == (status == nil))
            #expect(mixed.blocks.count == 2 && mixed.blocks.first?.hasPrefix(receipt) == true)
            #expect(mixed.blocks.last?.utf8.elementsEqual(cells.utf8) == true)
        }
        desk.worker.phase = .working
        desk.worker.harness.got(["type": "end", "ok": true, "text": "Report ready.", "cells": cells])
        let completed = await client.result("wait")
        #expect(!completed.bad && completed.outcome == nil && completed.blocks.first?.hasPrefix("Report ready.") == true)
        #expect(completed.blocks.count == 2 && completed.blocks.last?.utf8.elementsEqual(cells.utf8) == true)
        desk.worker.phase = .working
        desk.worker.harness.got(["type": "end", "ok": true, "text": "**Finished.**"])
        #expect(await client.blocks("wait") == ["**Finished.**"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func theHarnessReceivesTheTimeOfApproval() async throws {
        let desk = try Desk(), worker = desk.worker
        defer { desk.quit() }
        var at: Double?
        worker.harness.trace = { line in
            guard line.hasPrefix("> "), let message = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(2).utf8)) as? [String: Any],
                  message["type"] as? String == "answer", message["yes"] as? Bool == true else { return }
            at = message["at"] as? Double
        }
        worker.phase = .asking("Submit again?")
        let request = try #require(worker.pendingQuestion), down = now() - 1, approved = now()
        worker.answer(true, for: request, beganAt: down)
        let returned = now()
        try await desk.until("the approval reached the harness") { at != nil }
        #expect(try (approved...returned).contains(#require(at)))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func anAssistantWaitsWhileTheUserCorrectsItsTask() async throws {
        let desk = try Desk(), worker = desk.worker, waits = "The user is composing a correction. Use wait."
        defer { desk.quit() }
        try await Task.sleep(for: .milliseconds(200))
        let client = try #require(Client(desk.folder.appendingPathComponent("mcp").path))
        #expect(await client.call("do_task", ["task": "choose Red"]).contains("not set up"))
        let owner = try #require(worker.agent)
        // Its task, as if an AI were set up and it had begun.
        (worker.known, worker.phase, worker.doing) = (true, .working, "Pressing Red")
        try await Task.sleep(for: .milliseconds(80))
        desk.voice.says = "no, the blue one"
        desk.bar.hold()
        // What the old plan still sends before the harness has seen the stop counts for nothing.
        for late in ["say", "thinking", "end"] { worker.harness.got(["type": late, "ok": true, "text": "OLD"]) }
        #expect(worker.phase == .paused(goesOn: nil) && worker.doing == "Pressing Red")
        #expect(await client.call("do_task", ["task": "choose Large"]) == waits)
        try await desk.until("the harness has stopped") { desk.got.contains("stopped") }
        #expect(await client.call("do_task", ["task": "choose Large"]) == waits)
        desk.bar.release()
        try await desk.until("the correction is ready") { !desk.voice.listening && desk.bar.input == desk.voice.says }
        #expect(await client.call("do_task", ["task": "choose Large"]) == waits)
        #expect(worker.phase == .paused(goesOn: nil) && worker.agent == owner && desk.sent.filter { $0 == "stop" }.count == 1 && !desk.sent.contains("task"))
        desk.bar.leave()
        #expect(desk.bar.model.opened && desk.bar.input == desk.voice.says)
        #expect(await client.call("do_task", ["task": "choose Large"]) == waits)
        #expect(worker.phase == .paused(goesOn: nil) && worker.agent == owner)
        // The user explicitly sends the correction and takes over the task.
        desk.bar.open()
        desk.bar.send()
        try await desk.until("the correction was sent") { if case .problem = worker.phase { true } else { false } }
        #expect(worker.agent == nil && desk.bar.model.text == "no, the blue one")
        #expect(await client.call("wait") == "There is no task of yours.")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func anUnrelatedAssistantWaitsForAFollowUpDraft() async throws {
        let desk = try Desk()
        defer { desk.quit() }
        try await Task.sleep(for: .milliseconds(200))
        let client = try #require(Client(desk.folder.appendingPathComponent("mcp").path))
        desk.worker.phase = .answer("The first page")
        desk.worker.known = true
        desk.bar.open()
        desk.bar.model.text = "Now do the same on the second"
        desk.bar.leaveForGood()
        let refused = await client.result("do_task", ["task": "another task"])
        #expect(refused.bad && refused.blocks.first?.contains("send or delete them") == true)
        #expect(desk.worker.phase == .answer("The first page") && desk.worker.known && desk.bar.model.text == "Now do the same on the second")
        desk.bar.new()
        #expect(desk.bar.model.text.isEmpty && desk.bar.isVisible)
        #expect(await client.call("do_task", ["task": "another task"]).contains("not set up"))
    }

    /// The step is none that Hansom knows, so nothing happens in Finder either way.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func aYesIsForTheAppItWasAskedFor() async throws {
        let desk = try Desk(), worker = desk.worker, finder = try #require(NSRunningApplication.finder)
        defer { desk.quit() }
        var said: [String] = []
        worker.harness.trace = { said.append($0) }
        (worker.app, worker.phase) = (finder, .working)
        for (asked, answer) in [(finder.processIdentifier, "no such step"), (1, "the screen has changed")] {
            worker.askedIn = asked
            worker.harness.got(["type": "run", "id": 7, "do": "nothing", "confirmed": true])
            try await desk.until(answer) { said.contains { $0.contains(answer) } }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_HARNESS"] != nil))
    func aSpokenYesAnswersNoQuestion() async throws {
        let desk = try Desk(), worker = desk.worker
        defer { desk.quit() }
        (worker.known, worker.phase) = (true, .asking("Press “Delete order”?"))
        try await Task.sleep(for: .milliseconds(80))
        desk.voice.says = "Yes."
        desk.bar.hold()
        desk.bar.release()
        try await desk.until("it was heard") { desk.bar.model.text == "Yes." }
        try await Task.sleep(for: .milliseconds(100))
        #expect(worker.phase == .asking("Press “Delete order”?") && desk.sent.allSatisfy { !$0.hasPrefix("answer") })
        // With Return they are words for the task: the question is called off, and nobody said yes to it.
        desk.bar.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: desk.bar.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try await desk.until("the harness has stopped") { desk.got.contains("stopped") }
        try await Task.sleep(for: .milliseconds(200))
        #expect(desk.sent.contains("stop") && desk.sent.allSatisfy { !$0.hasPrefix("answer") })
    }

    /// A step that waits its turn when the user speaks is never done, also when it gets its turn before the harness knows.
    @Test func aStepThatWaitsIsNotDoneAfterTheStop() async throws {
        let hands = Hands(), turn = DispatchSemaphore(value: 0)
        hands.queue.async { turn.wait() }
        let old = Job(ticket: hands.ticket, action: "none", pid: getpid())  // no step at all, should it ever run
        let out = Task { await withCheckedContinuation { done in hands.queue.async { done.resume(returning: hands.run(old)) } } }
        try await Task.sleep(for: .milliseconds(50))
        hands.stop()
        turn.signal()
        #expect(await out.value.error == "stopped: the user took over")
        let next = Job(ticket: hands.ticket, action: "none", pid: getpid())
        let other = await withCheckedContinuation { done in hands.queue.async { done.resume(returning: hands.run(next)) } }
        #expect(other.error?.hasPrefix("stopped") != true)
    }
}
