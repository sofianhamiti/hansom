import AppKit
import Testing
@testable import Hansom

@MainActor struct PointPickerTests {
    private final class ClickSpy: NSView {
        var events: [NSEvent.EventType] = []
        override func mouseDown(with event: NSEvent) { events.append(.leftMouseDown) }
        override func mouseDragged(with event: NSEvent) { events.append(.leftMouseDragged) }
        override func mouseUp(with event: NSEvent) { events.append(.leftMouseUp) }
    }

    private func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, to panel: NSPanel) throws {
        panel.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                                                       windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
    }

    private func drag(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), on panel: NSPanel) throws {
        try send(.leftMouseDown, from.0, from.1, to: panel)
        try send(.leftMouseDragged, to.0, to.1, to: panel)
        try send(.leftMouseUp, to.0, to.1, to: panel)
    }

    private func surface(_ size: CGSize = CGSize(width: 800, height: 600)) -> PointPicker.Surface {
        _ = NSApplication.shared
        return PointPicker.Surface(contentRect: CGRect(origin: CGPoint(x: -8500, y: -8500), size: size),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }

    @Test func pickingOwnsTheWholeClick() throws {
        let panel = surface(), innocent = ClickSpy()
        panel.contentView = innocent
        var edits = 0, regions = 0
        panel.changed = { edits += 1 }
        panel.region = { _ in regions += 1 }
        func sendTagged(_ type: CGEventType) throws {
            let cg = try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: -8490, y: -8480), mouseButton: .left))
            cg.setIntegerValueField(.eventSourceUserData, value: Hands.tag)
            panel.sendEvent(try #require(NSEvent(cgEvent: cg)))
        }
        // Hansom's own clicks, and a release without a press, do nothing.
        try sendTagged(.leftMouseDown)
        try sendTagged(.leftMouseUp)
        try send(.leftMouseUp, 10, 20, to: panel)
        #expect(edits == 0 && regions == 0 && panel.box == nil)
        try send(.leftMouseDown, 10, 20, to: panel)
        #expect(edits == 1 && regions == 0 && panel.adjusting)
        try sendTagged(.leftMouseUp)
        #expect(regions == 0 && panel.adjusting)
        try send(.leftMouseUp, 10, 20, to: panel)
        try send(.rightMouseDown, 10, 20, to: panel)
        try send(.rightMouseUp, 10, 20, to: panel)
        #expect(edits == 1 && regions == 0 && panel.box == nil && !panel.adjusting)
        #expect(innocent.events.isEmpty && !panel.canBecomeMain && !panel.isKeyWindow)
    }

    @Test func drawsInEveryDirectionWithinItsDisplay() throws {
        let top = try #require(NSScreen.screens.first?.frame.maxY)
        for (from, to) in [((100, 100), (300, 250)), ((300, 250), (100, 100)), ((300, 100), (100, 250)), ((100, 250), (300, 100))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            let panel = surface()
            var regions: [CGRect] = []
            panel.region = { regions.append($0) }
            try drag(from, to, on: panel)
            #expect(panel.box == CGRect(x: 100, y: 100, width: 200, height: 150))
            #expect(regions == [CGRect(x: -8400, y: top - (-8500 + 250), width: 200, height: 150)])
        }
        let panel = surface()
        try drag((700, 500), (2000, 2000), on: panel)
        #expect(panel.box == CGRect(x: 700, y: 500, width: 100, height: 100))
        try drag((100, 100), (200, 100), on: panel)
        #expect(panel.box == CGRect(x: 100, y: 100, width: 100, height: PointPicker.Surface.smallest))
    }

    @Test func movesFromInsideAndStopsAtTheDisplay() throws {
        let panel = surface()
        var regions = 0
        panel.region = { _ in regions += 1 }
        try drag((100, 100), (300, 250), on: panel)
        try send(.leftMouseDown, 200, 175, to: panel)
        try send(.leftMouseDragged, 230, 165, to: panel)
        #expect(panel.box == CGRect(x: 130, y: 90, width: 200, height: 150) && regions == 1)
        try send(.leftMouseUp, 230, 165, to: panel)
        #expect(regions == 2)
        try drag((230, 165), (-900, 5000), on: panel)
        #expect(panel.box == CGRect(x: 0, y: 450, width: 200, height: 150))
        // A click inside keeps it, and still reports it.
        try drag((100, 500), (100, 500), on: panel)
        #expect(panel.box == CGRect(x: 0, y: 450, width: 200, height: 150) && regions == 4)
    }

    @Test func resizesFromEveryEdgeAndCorner() throws {
        let box = CGRect(x: 100, y: 100, width: 200, height: 150)
        for x in [-1, 0, 1] {
            for y in [-1, 0, 1] where (x, y) != (0, 0) {
                let panel = surface()
                panel.box = box
                let from = (box.midX + CGFloat(x) * 100, box.midY + CGFloat(y) * 75)
                let grip = panel.grip(at: CGPoint(x: from.0, y: from.1))
                #expect(grip == PointPicker.Grip(x: x, y: y))
                #expect(![NSCursor.crosshair, .openHand].contains(PointPicker.cursor(for: grip)) || ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15)
                // Outward by 20 and 10. An edge ignores the other direction.
                try drag(from, (from.0 + (x < 0 ? -20 : 20), from.1 + (y < 0 ? -10 : 10)), on: panel)
                #expect(panel.box == CGRect(x: x < 0 ? 80 : 100, y: y < 0 ? 90 : 100,
                                            width: x == 0 ? 200 : 220, height: y == 0 ? 150 : 160))
            }
        }
        let panel = surface()
        panel.box = box
        try drag((300, 250), (40, 60), on: panel)  // The corner crosses the opposite one.
        #expect(panel.box == CGRect(x: 40, y: 60, width: 60, height: 40))
        try drag((40, 80), (-500, 80), on: panel)
        #expect(panel.box == CGRect(x: 0, y: 60, width: 100, height: 40))
    }

    @Test func onlyDrawingPlacesABoxAndThePickerStays() throws {
        _ = NSApplication.shared
        let picker = PointPicker(), frames = [-9200, -8300].map { CGRect(x: $0, y: -8300, width: 800, height: 600) }
        let bar = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        var calls: [String] = [], regions: [(rect: CGRect, panel: Int)] = []
        picker.show(below: bar, frames: frames, changed: { calls.append("changed") }, region: { rect, number in
            #expect(!picker.adjusting)
            calls.append("region")
            regions.append((rect, number))
        })
        defer { picker.hide() }
        let surfaces = try frames.map { frame in try #require(NSApp.windows.compactMap { $0 as? PointPicker.Surface }.first { $0.frame == frame }) }
        #expect(surfaces.allSatisfy { $0.box == nil && $0.animationBehavior == .none })
        try drag((400, 300), (402, 301), on: surfaces[0])
        #expect(surfaces[0].box == nil && calls == ["changed"] && regions.isEmpty)
        let expected = CGRect(x: 240, y: 200, width: 320, height: 200)
        try drag((240, 200), (560, 400), on: surfaces[0])
        #expect(surfaces[0].box == expected)
        try drag((240, 200), (560, 400), on: surfaces[1])
        #expect(surfaces[1].box == expected && surfaces[0].box == nil)
        #expect(regions.map(\.panel) == surfaces.map(\.windowNumber))
        try drag((1, 1), (1, 1), on: surfaces[1])
        #expect(surfaces[1].box == nil && regions.count == 2)
        #expect(picker.active && surfaces.allSatisfy(\.isVisible))

        let count = calls.count
        picker.restore(regions[0].rect)
        #expect(surfaces[0].box == expected && surfaces[1].box == nil && calls.count == count)
        // Hidden in the middle of a drag, the release selects nothing.
        try send(.leftMouseDown, 400, 300, to: surfaces[0])
        #expect(picker.adjusting)
        picker.hide()
        try send(.leftMouseUp, 500, 300, to: surfaces[0])
        #expect(calls.count == count + 1 && !picker.active && !picker.adjusting)
        #expect(Set(surfaces.map(\.windowNumber)).isSubset(of: PointPicker.retiredNumbers))
        #expect(!PointPicker.retiredNumbers.contains(bar.windowNumber))
    }

    @Test func aReleaseThatHidesThePickerLeavesTheCursorAlone() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -7100, y: -7100, width: 800, height: 600), box = CGRect(x: 240, y: 200, width: 320, height: 200)
        let picker = PointPicker(), before = NSCursor.current
        let bar = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { picker.hide(); before.set() }
        var regions = 0
        // Drawing it, and then only a click inside when it is shown again to adjust.
        for (from, to) in [((240, 200), (560, 400)), ((400, 300), (400, 300))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            picker.show(below: bar, frames: [frame]) { _, _ in
                regions += 1
                picker.hide()
                NSCursor.arrow.set()
            }
            let panel = try #require(NSApp.windows.compactMap { $0 as? PointPicker.Surface }.first { $0.frame == frame && $0.isVisible })
            if regions == 1 { panel.box = box }
            try drag(from, to, on: panel)
            #expect(!picker.active && !panel.isVisible && panel.box == box && NSCursor.current == .arrow)
        }
        #expect(regions == 2)
    }

    private final class KeySpy: NSPanel {
        var typed: [String] = []
        override func sendEvent(_ event: NSEvent) { if event.type == .keyDown { typed.append(event.characters ?? "") } }
    }

    @Test func whatIsTypedWhilePickingGoesToTheBar() throws {
        let panel = surface(), bar = KeySpy(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.bar = bar
        for key in ["a", "\u{1b}"] {
            panel.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                                                          context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)))
        }
        #expect(bar.typed == ["a", "\u{1b}"])
    }

    @Test func escapeInAnArmedBarPreservesTheDraft() throws {
        _ = NSApplication.shared
        let suite = "hansom.point.gesture." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: home))
        let bar = HiddenBar(worker: worker, voice: FakeVoice(home: home), settings: { _ in })
        // The test never orders a picker onto a real display.
        bar.model.text = "keep my request"
        worker.pointing.arm()
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: bar.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        bar.sendEvent(escape)
        #expect(!worker.pointing.armed && bar.input == "keep my request" && worker.phase == .idle)
    }
}
