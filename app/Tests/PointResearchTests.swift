import AppKit
import Testing
@testable import Hansom

@MainActor @Suite struct PointResearchTests {
    private func worker() -> Worker {
        let id = "hansom.test.\(UUID())"
        return Worker(setup: Setup(settings: Settings(store: UserDefaults(suiteName: id)!)),
                      harness: Harness(logs: FileManager.default.temporaryDirectory.appendingPathComponent(id)))
    }
    private let item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()),
                                   place: .init(pid: getpid(), window: 1, windowFrame: .zero, objectFrame: .zero),
                                   content: .init(role: "AXRegion", label: "", text: "", selection: false, complete: true),
                                   appName: "Fixture", editable: false)

    @Test func theDescriptionIsOneBoundedLineAndNothingElseGoesWithIt() throws {
        let visual = try #require(Worker.VisualResearch("  green\n\u{7}dress\t" + String(repeating: "x", count: 900), current: true))
        #expect(visual.description.hasPrefix("green dress x") && visual.description.count == 600)
        #expect(Set(visual.payload.keys) == ["description", "current"])
        #expect(Worker.VisualResearch(" \n\u{0}", current: true) == nil)
    }

    @Test func aTaskUnderWayIsLeftAlone() {
        let worker = worker()
        #expect(worker.canResearchPoint)
        for phase in [Worker.Phase.working, .paused(goesOn: nil), .asking("Send it?")] {
            worker.phase = phase
            worker.research("Where can I find this for less?", about: "green dress", from: item)
            #expect(!worker.canResearchPoint && worker.phase == phase && !worker.pointing.message.isEmpty)
        }
        worker.phase = .answer("Done.")
        #expect(worker.canResearchPoint)
    }

    @Test func aSearchThatCannotStartKeepsTheSelectionAndTheQuestion() {
        let worker = worker()
        worker.pointing.item = item
        worker.pointing.draft = "Where is this?"
        worker.research("Where is this?", about: "a tower", from: item, left: true)
        #expect(worker.phase == .idle && worker.pointing.item != nil && worker.pointing.draft == "Where is this?" && !worker.pointing.message.isEmpty)
    }
}
