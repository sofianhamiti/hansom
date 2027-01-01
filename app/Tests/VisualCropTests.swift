import AppKit
import Testing
@testable import Hansom

struct VisualCropTests {
    private final class Quadrants: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let w = bounds.width / 2, h = bounds.height / 2
            for (x, y, color) in [(0.0, h, NSColor.red), (w, h, .green), (0, 0, .yellow), (w, 0, .blue)] {
                color.setFill()
                CGRect(x: x, y: y, width: w, height: h).fill()
            }
            NSColor.white.setFill()
            CGRect(x: 42, y: 135, width: 16, height: 16).fill()
        }
    }

    @Test func clipsToTheTargetOnAnOffsetDisplayInEitherDragDirection() throws {
        let display = CGRect(x: -1440, y: -160, width: 1440, height: 900)
        let window = CGRect(x: -1550, y: -120, width: 1310, height: 600)
        let forward = CGRect(x: -1600, y: -180, width: 1400, height: 500)
        let reverse = CGRect(x: -200, y: 320, width: -1400, height: -500)
        for drag in [forward, reverse] {
            let (map, source) = try VisualCrop.region(drag, window: window, display: display, scale: 2)
            #expect(map.area == CGRect(x: -1440, y: -120, width: 1200, height: 440))
            #expect(source == CGRect(x: 0, y: 40, width: 1200, height: 440))
            #expect(map.width == 1280 && map.height == 469)
        }
        #expect(throws: Refused.self) { try VisualCrop.region(.zero, window: window, display: display, scale: 2) }
    }

    /// A live capture requires a logged-in Mac and Screen Recording permission. Both panels
    /// belong to this process. The one-window filter never samples the desktop or user apps.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_TEST_POINT_CAPTURE"] == "1"))
    func capturesOnlyTheDrawnAreaAndMasksCoveredPixels() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
        let screen = try #require(NSScreen.screens.first)
        let frame = CGRect(x: screen.visibleFrame.minX + 16, y: screen.visibleFrame.minY + 16, width: 320, height: 220)
        func panel(_ rect: CGRect) -> NSPanel {
            let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.hasShadow = false
            panel.level = .floating
            return panel
        }
        let target = panel(frame), cover = panel(CGRect(x: frame.minX + 210, y: frame.minY + 135, width: 36, height: 35))
        target.title = "Hansom crop fixture \(UUID())"
        let view = Quadrants(frame: CGRect(origin: .zero, size: frame.size))
        target.contentView = view
        let password = NSSecureTextField(frame: CGRect(x: 80, y: 42, width: 70, height: 20))
        password.stringValue = "fixture"
        view.addSubview(password)
        cover.backgroundColor = .magenta
        target.orderFrontRegardless()
        cover.orderFrontRegardless()
        defer { cover.close(); target.close() }
        target.display()
        cover.display()
        try await Task.sleep(nanoseconds: 120_000_000)
        let id = UInt32(target.windowNumber)
        let windowFrame = CGRect(x: frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        let selected = CGRect(x: windowFrame.minX + 32, y: windowFrame.minY + 20, width: 240, height: 176)
        let scale = screen.backingScaleFactor
        let jpeg = try await Task.detached {
            let root = try #require(AXNode(pid: getpid()).allWindows.first(where: { Behind.window($0)?.id == id }))
            let place = PointedItem.Location(pid: getpid(), window: id, windowFrame: windowFrame, objectFrame: selected)
            return try await VisualCrop.capture(window: root, place: place, at: CGPoint(x: selected.midX, y: selected.midY),
                                                rect: selected, ignoringPanels: []).jpeg
        }.value
        let bitmap = try #require(NSBitmapImageRep(data: jpeg))
        #expect(bitmap.pixelsWide == Int(selected.width * scale))
        #expect(bitmap.pixelsHigh == Int(selected.height * scale))
        #expect(jpeg.count <= 2 * 1024 * 1024)
        // Positions are in top-left window coordinates, before applying the selected offsets.
        func expectColor(_ x: CGFloat, _ y: CGFloat, _ expected: (CGFloat, CGFloat, CGFloat)) throws {
            let px = Int((windowFrame.minX + x - selected.minX) * scale)
            let py = Int((windowFrame.minY + y - selected.minY) * scale)
            let color = try #require(bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB))
            let actual = [color.redComponent, color.greenComponent, color.blueComponent]
            #expect(zip(actual, [expected.0, expected.1, expected.2]).allSatisfy { abs($0 - $1) < 0.25 },
                    "window (\(x), \(y)) expected \(expected), got \(actual)")
        }
        try expectColor(50, 76, (1, 1, 1))
        try expectColor(65, 60, (1, 0, 0))
        try expectColor(180, 30, (0, 1, 0))
        try expectColor(65, 136, (1, 1, 0))
        try expectColor(210, 150, (0, 0, 1))
        try expectColor(100, 167, (0, 0, 0))  // password field
        try expectColor(228, 62, (0, 0, 0))   // second panel in front of the green quadrant
    }
}
