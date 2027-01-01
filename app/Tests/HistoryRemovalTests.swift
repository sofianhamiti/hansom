import AppKit
import Testing
@testable import Hansom

/// Both failures leave a Retry action, including when the last row has already disappeared.
@MainActor @Test(arguments: [false, true]) func partialSessionRemovalCanBeRetried(indexLocked: Bool) async throws {
    _ = NSApplication.shared
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let usage = Usage(root), id = UUID(), neighbor = UUID()
    let store = UserDefaults(suiteName: root.lastPathComponent)!
    try fm.createDirectory(at: usage.runs, withIntermediateDirectories: true)
    let locked = indexLocked ? usage.file : usage.runs.appendingPathComponent("middle.jsonl")
    defer {
        try? fm.setAttributes([.immutable: false], ofItemAtPath: locked.path)
        try? fm.removeItem(at: root)
        store.removePersistentDomain(forName: root.lastPathComponent)
    }
    let names = ["first", "middle", "last", "neighbor"]
    for (i, name) in names.enumerated() {
        let log = name + ".jsonl"
        try Data().write(to: usage.runs.appendingPathComponent(log))
        usage.add(Usage.Task(at: Date() + Double(i), provider: "Fixture", model: "Local", text: name,
                             log: log, session: name == "neighbor" ? neighbor : id))
    }
    func launchBar() -> HiddenBar {
        let settings = Settings(store: UserDefaults(suiteName: root.lastPathComponent)!)
        let worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: root))
        return HiddenBar(worker: worker, voice: FakeVoice(home: root), settings: { _ in })
    }
    var bar = launchBar()
    bar.list(true)
    func confirm(_ session: Session) async throws {
        bar.delete(session)
        try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.05))
        bar.delete(session)
    }
    let target = try #require(bar.model.earlier.first { $0.id == id })
    try fm.setAttributes([.immutable: true], ofItemAtPath: locked.path)
    try await confirm(target)
    #expect(bar.model.deletionProblem != nil && bar.model.sure == nil && bar.lists)
    if indexLocked {
        let other = try #require(bar.model.earlier.first { $0.id == neighbor })
        try await confirm(other)
        #expect(bar.model.earlier.isEmpty && fm.fileExists(atPath: usage.file.path))
        #expect(bar.model.deletionProblem?.contains("2 tasks") == true)
    } else {
        #expect(bar.model.earlier.first { $0.id == id }?.tasks.map(\.text) == ["middle"])
        #expect(bar.model.earlier.first { $0.id == neighbor }?.tasks.map(\.text) == ["neighbor"])
    }
    // Recreate the worker, settings and window over the same files, as on the next launch.
    bar.orderOut(nil)
    bar = launchBar()
    bar.list(true)
    #expect(bar.model.deletionProblem != nil && bar.lists)
    let pending = Settings(store: store).pendingDeletions
    #expect(Set(pending.keys) == (indexLocked ? [id.uuidString, neighbor.uuidString] : [id.uuidString]))
    #expect(Set(pending.values.joined()) == Set(names.filter { indexLocked || $0 != "neighbor" }.map { $0 + ".jsonl" }))
    try fm.setAttributes([.immutable: false], ofItemAtPath: locked.path)
    if !indexLocked {
        // A task added after the confirmation was never one of its deletion targets.
        try Data().write(to: usage.runs.appendingPathComponent("later.jsonl"))
        usage.add(Usage.Task(at: Date() + 10, provider: "Fixture", model: "Local", text: "new turn",
                             log: "later.jsonl", session: id))
    }
    bar.retryDeletion()
    #expect(Settings(store: store).pendingDeletions.isEmpty)
    #expect(bar.model.deletionProblem == nil && bar.model.earlier.map(\.id) == (indexLocked ? [] : [id, neighbor]))
    if !indexLocked { #expect(bar.model.earlier.first?.tasks.map(\.text) == ["new turn"]) }
    #expect(usage.sessions(.max).map(\.id) == bar.model.earlier.map(\.id))
    if indexLocked { #expect(!fm.fileExists(atPath: usage.file.path)) }
}
