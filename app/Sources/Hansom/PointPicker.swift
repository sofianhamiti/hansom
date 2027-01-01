import AppKit

/// While choosing, these nonactivating panels own the click from down through up.
/// The bar sits above them, so its Cancel and access controls work normally.
final class PointPicker {
    // A new pick can arrive before WindowServer removes panels from the previous gesture.
    // Keep their identities reserved until the server confirms they are offscreen.
    private static let lock = NSLock()
    private static var retiring: [Int: NSPanel] = [:]
    static var retiredNumbers: Set<Int> { lock.withLock { Set(retiring.keys) } }

    static func dismiss(_ panel: NSPanel) {
        let number = panel.windowNumber
        panel.orderOut(nil)
        let first = lock.withLock {
            let first = retiring.isEmpty
            retiring[number] = panel
            return first
        }
        if first { releaseHiddenPanels() }
    }

    private static func releaseHiddenPanels() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let visible = Set(Eyes.list().compactMap { window -> Int? in
                guard window[kCGWindowOwnerPID as String] as? pid_t == getpid() else { return nil }
                return window[kCGWindowNumber as String] as? Int
            })
            let remaining = lock.withLock {
                retiring = retiring.filter { visible.contains($0.key) }
                return !retiring.isEmpty
            }
            if remaining { releaseHiddenPanels() }
        }
    }

    /// Which part of the box a drag holds: -1 is its left or bottom edge, 1 its right or top edge. Both 0 moves the box.
    struct Grip: Equatable { var x = 0, y = 0 }

    /// One display's panel. It draws, moves and resizes one box, in its own coordinates.
    final class Surface: NSPanel {
        static let smallest: CGFloat = 8
        var changed: () -> Void = {}
        var region: (CGRect) -> Void = { _ in }
        var box: CGRect? { didSet { (contentView as? Crosshair)?.target = box } }
        private var gesture: (start: CGPoint, grip: Grip?, box: CGRect?, drawing: Bool)?
        var adjusting: Bool { gesture != nil }
        private var area: CGRect { CGRect(origin: .zero, size: frame.size) }
        weak var bar: NSWindow?
        var entered: () -> Void = {}
        var left: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func resignKey() {
            super.resignKey()
            left()
        }

        /// Nil outside the box, where a drag draws a new one.
        func grip(at p: CGPoint) -> Grip? {
            guard let box, box.insetBy(dx: -8, dy: -8).contains(p) else { return nil }
            // A small box keeps a middle to move it by.
            func side(_ at: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Int {
                let inner = min(8, (high - low) / 4)
                return at <= low + inner ? -1 : at >= high - inner ? 1 : 0
            }
            return Grip(x: side(p.x, box.minX, box.maxX), y: side(p.y, box.minY, box.maxY))
        }

        private func inside(_ r: CGRect) -> CGRect {
            CGRect(x: min(max(r.minX, 0), area.width - r.width), y: min(max(r.minY, 0), area.height - r.height), width: r.width, height: r.height)
        }

        /// From the edge that stays to the one that moves, in either direction, within the display and never too thin.
        private func span(_ fixed: CGFloat, _ moving: CGFloat, _ limit: CGFloat) -> (CGFloat, CGFloat) {
            var end = min(max(moving, 0), limit)
            if abs(end - fixed) < Self.smallest {
                let step = end < fixed ? -Self.smallest : Self.smallest
                end = (0...limit).contains(fixed + step) ? fixed + step : fixed - step
            }
            return (min(fixed, end), max(fixed, end))
        }

        private func drag(to p: CGPoint) {
            guard let g = gesture else { return }
            let dx = p.x - g.start.x, dy = p.y - g.start.y
            if let grip = g.grip, let old = g.box {
                if grip == Grip() { box = inside(old.offsetBy(dx: dx, dy: dy)); return }
                var x = (old.minX, old.maxX), y = (old.minY, old.maxY)
                if grip.x != 0 { x = grip.x < 0 ? span(old.maxX, old.minX + dx, area.width) : span(old.minX, old.maxX + dx, area.width) }
                if grip.y != 0 { y = grip.y < 0 ? span(old.maxY, old.minY + dy, area.height) : span(old.minY, old.maxY + dy, area.height) }
                box = CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
            } else if g.drawing || hypot(dx, dy) > 6 {
                gesture?.drawing = true
                let x = span(g.start.x, p.x, area.width), y = span(g.start.y, p.y, area.height)
                box = CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
            }
        }

        private func report() {
            guard let box, let top = NSScreen.screens.first?.frame.maxY else { return }
            let screen = convertToScreen(box)
            region(CGRect(x: screen.minX, y: top - screen.maxY, width: screen.width, height: screen.height))
        }

        override func sendEvent(_ event: NSEvent) {
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hands.tag else { return }
            let p = event.locationInWindow
            switch event.type {
            case .keyDown, .keyUp, .flagsChanged:
                bar?.sendEvent(event)
            case .mouseMoved:
                entered()
                PointPicker.cursor(for: grip(at: p)).set()
            case .leftMouseDown:
                let start = CGPoint(x: min(max(p.x, 0), area.width), y: min(max(p.y, 0), area.height))
                let grip = grip(at: p)
                if grip == nil { box = nil }
                gesture = (start, grip, box, false)
                PointPicker.cursor(for: gesture?.grip, held: true).set()
                changed()
            case .leftMouseDragged:
                drag(to: p)
            case .leftMouseUp:
                guard gesture != nil else { return }
                drag(to: p)
                gesture = nil
                // First the cursor: reporting may hide the picker, which gives the pointer back.
                PointPicker.cursor(for: grip(at: p)).set()
                report()
            case .rightMouseDown, .rightMouseDragged, .rightMouseUp,
                 .otherMouseDown, .otherMouseDragged, .otherMouseUp, .scrollWheel:
                break
            default:
                super.sendEvent(event)
            }
        }
    }

    static func cursor(for grip: Grip?, held: Bool = false) -> NSCursor {
        guard let grip else { return .crosshair }
        if grip == Grip() { return held ? .closedHand : .openHand }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch (grip.x, grip.y) {
            case (-1, 1): .topLeft
            case (0, 1): .top
            case (1, 1): .topRight
            case (-1, 0): .left
            case (1, 0): .right
            case (-1, -1): .bottomLeft
            case (0, -1): .bottom
            default: .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        // macOS 14 has no diagonal one.
        return grip.y == 0 ? .resizeLeftRight : grip.x == 0 ? .resizeUpDown : .crosshair
    }

    private final class Crosshair: NSView {
        var target: CGRect? { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            guard let target else { return }
            let border = NSBezierPath(rect: target.insetBy(dx: 1, dy: 1))
            border.lineWidth = 4
            NSColor.black.withAlphaComponent(0.6).setStroke()
            border.stroke()
            border.lineWidth = 2
            Face.amberColor.setStroke()
            border.stroke()
            for x in [-1, 0, 1] {
                for y in [-1, 0, 1] where (x, y) != (0, 0) {
                    // No room for the middle ones on a short side. The edge still works.
                    if (x == 0 && target.width < 40) || (y == 0 && target.height < 40) { continue }
                    let at = CGPoint(x: target.midX + CGFloat(x) * target.width / 2, y: target.midY + CGFloat(y) * target.height / 2)
                    // At the edge of the display the whole handle stays visible.
                    let center = CGPoint(x: min(max(at.x, 5), bounds.width - 5), y: min(max(at.y, 5), bounds.height - 5))
                    let handle = NSBezierPath(ovalIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8))
                    NSColor.white.setFill()
                    handle.fill()
                    handle.lineWidth = 1.5
                    handle.stroke()
                }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .cursorUpdate, .mouseMoved], owner: self, userInfo: nil))
        }
        override func cursorUpdate(with event: NSEvent) {
            guard let surface = window as? Surface, !surface.adjusting else { return }
            PointPicker.cursor(for: surface.grip(at: event.locationInWindow)).set()
        }
    }

    private var panels: [Surface] = []
    private var displays: NSObjectProtocol?
    private weak var bar: NSWindow?
    /// The keyboard goes from the bar to a panel or back. The user has not left.
    private(set) var givingBack = false
    var active: Bool { !panels.isEmpty }
    /// From mouse down to mouse up.
    var adjusting: Bool { panels.contains { $0.adjusting } }

    /// Shows an earlier box again, in screen points from the top left. It calls nothing back.
    func restore(_ rect: CGRect) {
        guard !adjusting, let top = NSScreen.screens.first?.frame.maxY else { return }
        let screen = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        func shared(_ panel: Surface) -> CGFloat {
            let part = panel.frame.intersection(screen)
            return part.isNull ? 0 : part.width * part.height
        }
        guard let surface = panels.max(by: { shared($0) < shared($1) }), shared(surface) > 0 else { return }
        for panel in panels { panel.box = nil }
        surface.box = surface.convertFromScreen(screen.intersection(surface.frame))
    }

    /// Invalidate the previous crop on mouse down. Report a rectangle only after one has been drawn.
    func show(below bar: NSWindow, frames: [CGRect] = NSScreen.screens.map(\.frame), changed: @escaping () -> Void = {},
              region: @escaping (CGRect, Int) -> Void) {
        guard !active else { return }
        for frame in frames {
            let panel = Surface(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.setFrame(frame, display: false)
            (panel.isOpaque, panel.hasShadow, panel.hidesOnDeactivate) = (false, false, false)
            panel.isReleasedWhenClosed = false
            // The opening animation scales the panel, and a drag begun during it would land beside the pointer.
            panel.animationBehavior = .none
            panel.backgroundColor = NSColor.black.withAlphaComponent(0.075)
            panel.level = NSWindow.Level(rawValue: bar.level.rawValue - 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            panel.contentView = Crosshair(frame: NSRect(origin: .zero, size: frame.size))
            panel.setAccessibilityElement(false)
            let number = panel.windowNumber
            panel.changed = { [weak self, weak panel] in
                // One box at a time, on whichever display was last used.
                self?.panels.forEach { if $0 !== panel { $0.box = nil } }
                changed()
            }
            panel.region = { region($0, number) }
            panel.bar = bar
            panel.entered = { [weak self, weak panel] in self?.take(panel) }
            panel.left = { [weak self] in self?.left() }
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        // Opening Point from the bar produces no mouse move. Set the drawing cursor immediately.
        self.bar = bar
        if let panel = panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
            take(panel)
            NSCursor.crosshair.set()
        }
        displays = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self, weak bar] _ in
            guard let self, let bar, self.active else { return }
            // What was under the box may have moved, so it goes.
            let stale = self.adjusting || self.panels.contains { $0.box != nil }
            self.hide()
            self.show(below: bar, changed: changed, region: region)
            if stale { changed() }
        }
    }

    /// macOS shows a cursor of an app that is not active only over its key window. So the panel under the pointer
    /// is that one, and passes what is typed on to the bar. The app in front stays active.
    private func take(_ panel: NSWindow?) {
        guard let panel, !panel.isKeyWindow else { return }
        givingBack = true
        panel.makeKey()
        givingBack = false
    }

    /// A panel lost the keyboard, not to another window of Hansom: the user went to another app.
    private func left() {
        DispatchQueue.main.async { [weak self] in
            guard let self, active, NSApp.keyWindow == nil, let bar else { return }
            bar.delegate?.windowDidResignKey?(Notification(name: NSWindow.didResignKeyNotification, object: bar))
        }
    }

    func hide() {
        if let displays { NotificationCenter.default.removeObserver(displays) }
        displays = nil
        if panels.contains(where: \.isKeyWindow) { take(bar) }
        for panel in panels {
            // The mouse may still be down: its release must not select.
            (panel.changed, panel.region, panel.entered, panel.left) = ({}, { _ in }, {}, {})
            Self.dismiss(panel)
        }
        if panels.contains(where: { $0.frame.contains(NSEvent.mouseLocation) }) { NSCursor.arrow.set() }
        panels.removeAll()
    }
}
