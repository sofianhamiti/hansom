import AppKit
import Testing
@testable import Hansom

@MainActor @Test func recentHistoryKeepsCustomDestinationsSeparate() throws {
    let suite = "hansom.tests.destination." + UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { store.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
    let settings = Settings(store: store), usage = Usage(folder)
    let worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: folder))
    let a = "https://example.invalid/team-a/api/v1?tag=fixtureSecretA"
    let b = "https://example.invalid/team-b/api/v1?tag=fixtureSecretB"
    settings.pick(.other)
    try FileManager.default.createDirectory(at: usage.runs, withIntermediateDirectories: true)
    let id = UUID()
    func turn(_ question: String, _ answer: String, end: Usage.Task.End = .finished) throws -> Usage.Task {
        var record = Usage.Task(at: Date(), settings: settings)
        record.text = question
        record.end = end
        record.session = id
        record.log = record.id.uuidString + ".jsonl"
        let message = String(decoding: try JSONSerialization.data(withJSONObject: [["role":"assistant", "parts":[["type":"text", "content":answer]]]]), as: UTF8.self)
        let span: [String: Any] = ["name":"invoke_agent Hansom", "attributes":[["key":"gen_ai.output.messages", "value":["stringValue":message]]]]
        let data = try JSONSerialization.data(withJSONObject: ["resourceSpans":[["scopeSpans":[["spans":[span]]]]]])
        try data.write(to: usage.runs.appendingPathComponent(record.log!))
        usage.add(record)
        return record
    }
    settings.otherAddress = a
    let first = try turn("A-only question", "A-only answer")
    settings.otherAddress = b
    let old = try #require(usage.sessions(1).first)
    #expect(first.provider == Usage.Task(at: Date(), settings: settings).provider)
    #expect(worker.show(old))
    #expect(worker.phase == .answer("A-only answer"))
    #expect(!worker.goesOn && worker.before.isEmpty && worker.startsFreshFromHistory)
    let second = try turn("B-only question", "B-only answer")
    let third = try turn("B follow-up", "B follow-up answer")
    let mixed = try #require(usage.sessions(1).first)
    #expect(worker.show(mixed))
    #expect(worker.phase == .answer("B follow-up answer") && worker.goesOn)
    #expect(worker.before == [[second.text, "B-only answer"], [third.text, "B follow-up answer"]])
    settings.otherAddress = a
    #expect(worker.startsFreshFromHistory && !worker.goesOn)  // a switch after restoring a matching history
    #expect(worker.show(mixed) && worker.phase == .answer("B follow-up answer"))
    #expect(!worker.goesOn && worker.before.isEmpty)  // do not skip a foreign turn to find old matches

    let reopened = Settings(store: store)
    #expect(first.canRestore(at: Usage.Task(at: Date(), settings: reopened)))
    settings.model = "a-different-model-at-the-same-endpoint"
    #expect(first.canRestore(at: Usage.Task(at: Date(), settings: settings)))
    let history = try String(contentsOf: usage.file, encoding: .utf8)
    #expect(!history.contains("example.invalid") && !history.contains("fixtureSecret") && !history.contains("team-a"))
    #expect(Set(mixed.tasks.compactMap(\.destination)).count == 2)
    // An unfinished or unreadable foreign turn still breaks the restore boundary.
    settings.otherAddress = b
    var boundary = first
    boundary.end = .stopped
    #expect(worker.show(Session(tasks: [second, boundary, third])))
    #expect(worker.before == [[third.text, "B follow-up answer"]])
    settings.otherAddress = a

    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
    legacy.removeValue(forKey: "destination")
    let oldTurn = try JSONDecoder().decode(Usage.Task.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(oldTurn.destination == nil && !oldTurn.canRestore(at: first))
    #expect(worker.show(Session(tasks: [oldTurn], said: "A-only answer")))
    #expect(worker.phase == .answer("A-only answer") && !worker.goesOn)

    let cells = "Name\tDate\r\n\te\u{301}  ", fence = "```tsv\n\(cells)\n```"
    let saved = try turn("Copy the old spreadsheet", fence)
    #expect(worker.show(Session(tasks: [saved])))
    guard case .answer(let restored, _) = worker.phase else { Issue.record("Expected the saved answer"); return }
    #expect(Answer.cells(restored)?.utf8.elementsEqual(cells.utf8) == true)

    let receipt = "The desktop received Save. The saved result is unverified."
    let submitted = try turn("Create the contact", receipt, end: .submitted)
    settings.otherAddress = b
    let session = try #require(usage.sessions(1).first)
    #expect(session.tasks.last?.end == .submitted && !session.turns(usage).contains { $0.task.id == submitted.id })
    _ = NSApplication.shared
    let bar = HiddenBar(worker: worker, voice: FakeVoice(home: folder), settings: { _ in })
    bar.open(session)
    #expect(worker.phase == .submitted(receipt) && bar.model.text.isEmpty)
    #expect(worker.before.isEmpty && !worker.goesOn && worker.last == nil)

    let refusal = "The editor showed “Not saved.”"
    let failed = try turn("Change the contact", refusal, end: .problem)
    let afterRefusal = try #require(worker.recent(1).first)
    #expect(afterRefusal.tasks.last?.id == failed.id && !afterRefusal.turns(usage).isEmpty)
    #expect(worker.show(afterRefusal) && worker.phase == .problem(refusal))
    #expect(!worker.goesOn && worker.before.isEmpty && worker.last == nil)
}

@Test func recentHistoryReusesOnlyOnDeviceLegacyRecordsAndDistinguishesSignInChanges() throws {
    let suite = "hansom.tests.destination." + UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    let settings = Settings(store: store)
    for provider in [Settings.Provider.anthropic, .local, .azure, .bedrock, .other] {
        settings.pick(provider)
        let current = Usage.Task(at: Date(), settings: settings)
        var legacy = current
        legacy.destination = nil
        #expect(legacy.canRestore(at: current) == (provider == .local))
    }
    settings.pick(.openrouter)
    settings.keepsNothing = true
    let restricted = Usage.Task(at: Date(), settings: settings)
    settings.keepsNothing = false
    #expect(!restricted.canRestore(at: Usage.Task(at: Date(), settings: settings)))
    settings.keepsNothing = true
    #expect(restricted.canRestore(at: Usage.Task(at: Date(), settings: settings)))

    settings.pick(.bedrock)
    settings.aws = .profile
    let old = Usage.Task(at: Date(), settings: settings)
    settings.signIns += 1
    let new = Usage.Task(at: Date(), settings: settings)
    #expect(!old.canRestore(at: new))
    #expect(new.canRestore(at: Usage.Task(at: Date(), settings: Settings(store: store))))
}
