import SwiftUI
import Testing
@testable import Hansom

private struct GuideFixture {
    let folder: URL, suite: String, store: UserDefaults
    init() throws {
        suite = "hansom.tests.guides." + UUID().uuidString
        store = try #require(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    func guide(_ name: String, _ text: String, _ kind: TaskGuide.Kind) throws -> TaskGuide {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return try TaskGuide(file: file, kind: kind)
    }
    func clean() {
        try? FileManager.default.removeItem(at: folder)
        store.removePersistentDomain(forName: suite)
    }
}

@Test func repoGuidesAreSearchableAndOptIn() throws {
    let f = try GuideFixture()
    defer { f.clean() }
    let file = f.folder.appendingPathComponent("apps/TextEdit/SKILL.md")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("Preserve the selected passage.".utf8).write(to: file)
    let guides = TaskGuides(store: f.store, folder: f.folder)
    let app = try #require(guides.matching("textedit SELECTED", kind: .app).first)
    #expect(guides.allowed.isEmpty && guides.matching("absent", kind: .app).isEmpty)
    #expect(guides.matching("", kind: .workflow).isEmpty)
    guides.enable(app, true)
    #expect(guides.isBundled(app) && guides.allowed == [app] && guides.take(for: "local").isEmpty)
    guides.toggle(app.id, for: "local")
    guides.enable(app, false)
    #expect(guides.take(for: "local").isEmpty)
    let reopened = TaskGuides(store: f.store, folder: f.folder)
    let listed = try #require(reopened.matching("passage", kind: .app).first)
    #expect(reopened.allowed.isEmpty && listed.id == app.id)
    reopened.enable(listed, true)
    let flow = try f.guide("Review.md", "Check the selected paragraph.", .workflow)
    reopened.add(flow)
    reopened.enable(flow, false)
    #expect(reopened.matching("review", kind: .workflow).map(\.id) == [flow.id])
    #expect(reopened.allowed.map(\.id) == [app.id])
    try Data("Changed instructions.".utf8).write(to: file)
    let updated = TaskGuides(store: f.store, folder: f.folder)
    #expect(updated.matching("", kind: .app).count == 1)
    updated.toggle(app.id, for: "local")
    #expect(updated.take(for: "local") == ["Preserve the selected passage."])
}

@Test func taskGuidesRequireLocalShortPlainTextAndAnExplicitSelection() throws {
    let f = try GuideFixture()
    defer { f.clean() }
    let a = try f.guide("TextEdit.md", "A1", .app), b = try f.guide("Pages.md", "A2", .app)
    let w = try f.guide("Proofread.md", "W1", .workflow)
    let guides = TaskGuides(store: f.store)
    for g in [a, b, w, a] { guides.add(g) }
    let replacement = try f.guide("Pages.md", "Updated pages text", .app)
    guides.toggle(b.id, for: "first task")
    #expect(guides.add(replacement) == nil)
    #expect(guides.take(for: "first task") == ["A2"])
    guides.toggle(b.id, for: "second task")
    #expect(guides.add(replacement, replacing: b.id) == replacement.id)
    #expect(guides.take(for: "second task").isEmpty)
    #expect(guides.add(b, replacing: replacement.id) == b.id)
    #expect(guides.allowed.count == 3)
    #expect(guides.take(for: "provider").isEmpty)
    guides.toggle(a.id, for: "provider")
    guides.toggle(w.id, for: "provider")
    guides.toggle(b.id, for: "provider")
    #expect(guides.choices(for: "provider").map(\.text) == ["A2", "W1"])
    guides.toggle(b.id, for: "provider")
    #expect(guides.choices(for: "provider").map(\.id) == [w.id])
    try Data("Changed on disk".utf8).write(to: f.folder.appendingPathComponent("Proofread.md"))
    #expect(guides.take(for: "provider") == ["W1"])
    #expect(guides.take(for: "provider").isEmpty)
    guides.toggle(a.id, for: "provider")
    guides.providerChanged(to: "different provider")
    guides.providerChanged(to: "provider")
    #expect(guides.take(for: "provider").isEmpty)
    guides.toggle(w.id, for: "provider")
    guides.remove(w.id)
    #expect(guides.take(for: "provider").isEmpty)
    guides.toggle(a.id, for: "provider")
    let reopened = TaskGuides(store: f.store)
    #expect(reopened.allowed == [a, b] && reopened.selected.isEmpty)
    f.store.set(try JSONEncoder().encode([b, replacement]), forKey: "approved task guides")
    let migrated = TaskGuides(store: f.store)
    #expect(migrated.allowed == [replacement] && migrated.selected.isEmpty)

    #expect(throws: GuideError.self) { _ = try f.guide("bad.md", "  \n", .app) }
    #expect(throws: GuideError.self) { _ = try f.guide("nul.md", "x\0y", .app) }
    #expect(throws: GuideError.self) { _ = try f.guide("big.md", String(repeating: "é", count: 4097), .app) }
    #expect(throws: GuideError.self) { _ = try f.guide("script.sh", "echo data", .app) }
    #expect(throws: GuideError.self) { _ = try TaskGuide(file: URL(string: "https://example.org/sample.md")!, kind: .app) }
    let binary = f.folder.appendingPathComponent("binary.md")
    try Data([0xff, 0xfe]).write(to: binary)
    #expect(throws: GuideError.self) { _ = try TaskGuide(file: binary, kind: .workflow) }
}

@Test func taskGuideRechecksTheAccountRouteAndNamesCustomConnectionsWithoutSecrets() throws {
    let f = try GuideFixture()
    defer { f.clean() }
    let settings = Settings(store: f.store)
    let guide = try f.guide("Review.md", "Only approved for the selected destination.", .workflow)
    settings.guides.add(guide)
    settings.pick(.other)
    let first = "https://example.invalid/team-secret-A/v1?token=private-value"
    let second = "https://example.invalid/team-secret-B/v1?token=private-value"
    settings.otherAddress = first
    let labelA = settings.guideProvider
    settings.guides.toggle(guide.id, for: settings.guideConnection)
    settings.otherAddress = second
    let labelB = settings.guideProvider
    #expect(labelA != labelB && labelA.contains("example.invalid") && labelB.contains("example.invalid"))
    #expect(!labelA.contains("team-secret") && !labelB.contains("private-value"))
    settings.otherAddress = first
    #expect(settings.guideProvider == labelA && settings.guides.take(for: settings.guideConnection).isEmpty)
    #expect(Settings(store: f.store).guideProvider == labelA)

    settings.pick(.openai)
    settings.chatGPT = true
    let accountA = settings.guideConnection
    settings.guides.toggle(guide.id, for: accountA)
    settings.signIns += 1
    #expect(settings.guideConnection != accountA && settings.guideProvider == "ChatGPT")
    #expect(settings.guides.take(for: settings.guideConnection).isEmpty)
    // Sending rechecks the destination even if there was no active UI observer.
    settings.guides.toggle(guide.id, for: accountA)
    #expect(settings.guides.take(for: settings.guideConnection).isEmpty)
    settings.guides.toggle(guide.id, for: settings.guideConnection)
    #expect(settings.guides.take(for: settings.guideConnection) == [guide.text])
}

@MainActor @Test func taskGuidesStartInTheOrdinaryComposerAndClearOnCancel() throws {
    let f = try GuideFixture()
    defer { f.clean() }
    let settings = Settings(store: f.store), voice = Voice()
    let worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: f.folder))
    let bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
    bar.front = { NSRunningApplication.current }
    let guide = try f.guide("Review.md", "Only this task.", .workflow)
    settings.guides.add(guide)
    settings.guides.toggle(guide.id, for: settings.guideConnection)
    bar.model.text = "Review the sample."
    // The normal Send path consumes the selection, including when this fixture's provider is not set up.
    bar.send()
    #expect(settings.guides.selected.isEmpty)
    #expect(worker.phase == .problem("The AI model is not set up yet. Do that in Settings, then ask again.", fix: .page(.model)))
    #expect(worker.canChooseGuides)
    settings.guides.toggle(guide.id, for: settings.guideConnection)
    bar.model.text = "Please retry."
    bar.send()
    #expect(settings.guides.selected.isEmpty)
    worker.forget()
    settings.guides.toggle(guide.id, for: settings.guideConnection)
    bar.leaveForGood()
    #expect(settings.guides.selected.isEmpty)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_GUIDE_SHOTS"] != nil))
func taskGuideScreens() throws {
    let f = try GuideFixture()
    defer { f.clean() }
    let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HANSOM_GUIDE_SHOTS"]!)
    let settings = Settings(store: f.store), voice = Voice()
    settings.pick(.bedrock)
    let worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: f.folder))
    let bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
    let view = BarView(worker: worker, voice: voice, model: bar.model, bar: bar)
    func shot(_ name: String, _ view: some View) throws -> NSSize {
        var size = NSSize.zero
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            let host = NSHostingView(rootView: view.padding(12).background(Color(nsColor: .windowBackgroundColor)))
            size = host.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            (window.isReleasedWhenClosed, window.appearance, window.contentView) = (false, NSAppearance(named: appearance), host)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date() + 0.1)
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + "-" + suffix + ".png"))
        }
        return size
    }
    bar.model.side = false
    let blank = try shot("empty", view)
    bar.model.text = "Review my cover letter."
    let empty = try shot("ordinary", view)
    let app = try f.guide("TextEdit.md", "Use Find to check repeated words.", .app)
    let flow = try f.guide("Proofread.md", "Check each date against the supplied brief.", .workflow)
    settings.guides.add(app)
    settings.guides.add(flow)
    bar.model.text = ""
    #expect(try shot("empty-available", view) == blank)
    bar.model.text = "Review my cover letter."
    let withoutSelection = try shot("available", view)
    #expect(empty.height == withoutSelection.height)
    settings.guides.toggle(app.id, for: settings.guideConnection)
    settings.guides.toggle(flow.id, for: settings.guideConnection)
    let withSelection = try shot("selected", view)
    #expect(withSelection.height > withoutSelection.height)
    bar.model.side = true
    _ = try shot("selected-side", view)
    bar.model.side = false
    settings.guides.clear()
    #expect(try shot("cleared", view) == withoutSelection)
    _ = try shot("library", GuideLibrary(guides: settings.guides).frame(width: 430))
    _ = try shot("settings", SettingsView(page: .experimental, setup: worker.setup, settings: settings, voice: voice).fixedSize())
    settings.pick(.other)
    settings.otherAddress = "https://example.invalid/team-a/v1?token=fixture"
    settings.guides.toggle(app.id, for: settings.guideConnection)
    _ = try shot("custom-destination", view)
    settings.guides.clear()
    bar.model.text = ""
    var legacy = Usage.Task(at: Date(), settings: settings)
    legacy.destination = nil
    legacy.end = .finished
    legacy.text = "Review the letter."
    #expect(worker.show(Session(tasks: [legacy], said: "The letter is ready.")))
    _ = try shot("history-local-answer", view)
    let metrics = "Empty composer: \(blank)\nOrdinary composer: \(empty)\nWith library, nothing selected: \(withoutSelection)\nWith two selected: \(withSelection)\n"
    try metrics.write(to: output.appendingPathComponent("geometry.txt"), atomically: true, encoding: .utf8)
}
