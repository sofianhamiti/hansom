import AppKit
import ScreenCaptureKit

/// The same masked JPEG is shown in the bar and attached to the visual request.
struct VisualCrop {
    let jpeg: Data

    private static var changed: Refused { Refused("The window changed. Point to it again.") }
    private static var unreadable: Refused { Refused("Hansom couldn’t check this area for protected content. Point to another area.") }

    static func capture(item: PointedItem, rect: CGRect) async throws -> VisualCrop {
        guard !item.app.isTerminated, item.mayShow else { throw changed }
        let node = item.node
        guard let window = node.role == "AXWindow" ? node : node.node(kAXWindowAttribute) ?? node.around(64).first(where: { $0.role == "AXWindow" }) else {
            throw changed
        }
        let crop = try await capture(window: window, place: item.place, at: item.at, rect: rect,
                                     ignoringPanels: item.selectionPanels.union(PointPicker.retiredNumbers))
        guard !item.app.isTerminated, item.mayShow else { throw changed }
        return crop
    }

    static func capture(window: AXNode, place: PointedItem.Location, at anchor: CGPoint, rect: CGRect,
                        ignoringPanels: Set<Int>) async throws -> VisualCrop {
        try await retryVanishedElement {
            try await captureOnce(window: window, place: place, at: anchor, rect: rect, ignoringPanels: ignoringPanels)
        }
    }

    enum Vanished: Error { case element }

    /// A node can leave the tree while its window redraws. Restart from before the screenshot
    /// so both protection scans and the resulting pixels belong to the new attempt.
    static func retryVanishedElement<T>(_ attempt: () async throws -> T) async throws -> T {
        do { return try await attempt() }
        catch Vanished.element {
            try Task.checkCancellation()
            do { return try await attempt() }
            catch Vanished.element { throw unreadable }
        }
    }

    private static func captureOnce(window: AXNode, place: PointedItem.Location, at anchor: CGPoint, rect: CGRect,
                                    ignoringPanels: Set<Int>) async throws -> VisualCrop {
        guard CGPreflightScreenCaptureAccess() else {
            throw Refused("Allow Screen Recording for Hansom in System Settings, then point again.")
        }
        guard window.pid == place.pid, let own = Behind.window(window), own.id == place.window, own.frame == place.windowFrame else { throw changed }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == own.id && $0.owningApplication?.processID == place.pid }),
              target.frame == own.frame,
              let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(anchor) }) else { throw changed }
        let bounds = CGDisplayBounds(display.displayID)
        let filter = SCContentFilter(display: display, including: [target])
        let (map, source) = try region(rect, window: target.frame, display: bounds, scale: Double(filter.pointPixelScale))
        let area = map.area
        let config = SCStreamConfiguration()
        config.sourceRect = source
        (config.width, config.height) = (map.width, map.height)
        config.showsCursor = false
        config.ignoreShadowsDisplay = true
        if #available(macOS 14.2, *) { config.includeChildWindows = false; filter.includeMenuBar = false }

        let secrets = try protectedFrames(in: window, area: area)
        var front = try covers(over: place, area: area, display: bounds, ignoring: ignoringPanels)
        if front.contains(where: { $0.contains(area) }) {
            // WindowServer's z-order and AppKit's hit test can briefly disagree as the picker closes.
            try await Task.sleep(nanoseconds: 250_000_000)
            front = try covers(over: place, area: area, display: bounds, ignoring: ignoringPanels)
            guard !front.contains(where: { $0.contains(area) }) else { throw Refused("This area is covered. Choose a visible area.") }
        }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let after = try covers(over: place, area: area, display: bounds, ignoring: ignoringPanels)
        guard let live = Behind.window(window), live.id == own.id, live.frame == own.frame, CGDisplayBounds(display.displayID) == bounds else { throw changed }
        let masks = try secrets + front + after + protectedFrames(in: window, area: area)
        guard !masks.contains(where: { $0.contains(area) }) else { throw Refused("This area is covered or protected. Choose a visible area.") }
        let jpeg = Picture(image: image, map: map).jpeg(hiding: masks)
        guard !jpeg.isEmpty, jpeg.count <= 2 * 1024 * 1024 else { throw Refused("Couldn’t prepare the picture. Try a smaller area.") }
        return VisualCrop(jpeg: jpeg)
    }

    static func region(_ selection: CGRect, window: CGRect, display: CGRect, scale: Double) throws -> (Mapping, CGRect) {
        let area = selection.standardized.intersection(window).intersection(display)
        guard area.width >= 1, area.height >= 1 else { throw Refused("Select an area inside the app window.") }
        return (Mapping(area: area, scale: scale), area.offsetBy(dx: -display.minX, dy: -display.minY))
    }

    /// A window-only filter can see behind an overlapping window. Mask those parts using
    /// WindowServer's front-to-back list, including other windows of the selected app.
    private static func covers(over place: PointedItem.Location, area: CGRect, display: CGRect, ignoring panels: Set<Int>) throws -> [CGRect] {
        let windows = Eyes.list()
        var masks: [CGRect] = []
        for window in windows {
            guard let id = window[kCGWindowNumber as String] as? Int,
                  let owner = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = Eyes.bounds(window) else { throw changed }
            if id == Int(place.window) {
                guard owner == place.pid, bounds == place.windowFrame, (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                      window[kCGWindowSharingState as String] as? UInt32 != CGWindowSharingType.none.rawValue else { throw changed }
                return masks
            }
            if owner == getpid() && panels.contains(id) || window[kCGWindowAlpha as String] as? Double == 0 { continue }
            let overlap = bounds.intersection(area)
            guard !overlap.isEmpty else { continue }
            if bounds == display, window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.dockWindow)),
               NSRunningApplication(processIdentifier: owner)?.bundleURL?.path == "/System/Library/CoreServices/Dock.app",
               dockPassesThrough(pid: owner, area: area, display: display, target: place.window, windows: windows, panels: panels) {
                continue
            }
            masks.append(overlap)
        }
        throw changed
    }

    /// The Dock sometimes publishes a transparent, display-sized backdrop. Its actual
    /// accessible controls and reserved screen edges must stay out of this exception.
    private static func dockPassesThrough(pid: pid_t, area: CGRect, display: CGRect, target: CGWindowID,
                                          windows: [[String: Any]], panels: Set<Int>) -> Bool {
        let top = CGDisplayBounds(CGMainDisplayID()).maxY
        let cocoaArea = CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height)
        let cocoaDisplay = CGRect(x: display.minX, y: top - display.maxY, width: display.width, height: display.height)
        guard let screen = NSScreen.screens.first(where: { $0.frame == cocoaDisplay }), screen.visibleFrame.contains(cocoaArea) else { return false }
        let controls = AXNode(pid: pid).children
        guard controls.contains(where: { $0.role == "AXList" }), controls.allSatisfy({ node in
            guard let frame = node.frame else { return false }
            return !frame.insetBy(dx: -4, dy: -4).intersects(area)
        }) else { return false }
        for x in [area.minX + 0.5, area.midX, area.maxX - 0.5] {
            for y in [area.minY + 0.5, area.midY, area.maxY - 0.5] {
                let window = PointedItem.window(at: CGPoint(x: x, y: y), in: windows, ignoringPanels: panels)
                guard window?[kCGWindowNumber as String] as? CGWindowID == target else { return false }
            }
        }
        return true
    }

    private static func protectedFrames(in window: AXNode, area: CGRect) throws -> [CGRect] {
        var scan = ProtectionScan(area: area)
        return try scan.walk(window.element)
    }

    private struct ProtectionScan {
        let area: CGRect
        let deadline = now() + 4
        var remaining = 8_000
        var masks: [CGRect] = []

        mutating func walk(_ root: AXUIElement) throws -> [CGRect] {
            var pending = [root], visited = Set<AXUIElement>()
            while let element = pending.popLast() {
                guard visited.insert(element).inserted else { continue }
                let info = try metadata(element)
                guard info.readable else { try mask(element); continue }
                if info.role == "AXScrollArea", let viewport = AXNode(element).frame, !viewport.isEmpty, !viewport.intersects(area) { continue }
                if info.role == "AXWebArea", try scanVisibleWebElements(in: element) { continue }
                var children: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
                if status == .attributeUnsupported || status == .noValue { continue }
                try Self.check(status)
                guard let children = children as? [AXUIElement] else { throw unreadable }
                pending.append(contentsOf: children)
            }
            return masks
        }

        /// Ask the browser to enumerate its on-screen accessibility objects, across the
        /// whole document. A fixed-position password can be the last node in a long page.
        mutating func scanVisibleWebElements(in web: AXUIElement) throws -> Bool {
            let query = ["AXSearchKey": "AXAnyTypeSearchKey", "AXVisibleOnly": true, "AXResultsLimit": remaining + 1] as CFDictionary
            var result: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(web, "AXUIElementsForSearchPredicate" as CFString, query, &result)
            if status == .parameterizedAttributeUnsupported || status == .attributeUnsupported || status == .noValue || status == .illegalArgument { return false }
            try Self.check(status)
            guard let visible = result as? [AXUIElement] else { throw unreadable }
            guard visible.count <= remaining else { throw unreadable }
            // A provider that doesn't return the searched root uses the full tree walk.
            guard visible.contains(web) else { return false }

            // An off-screen or unlisted ancestor can still protect a visible descendant.
            // Each shared ancestor is checked once. Every chain must reach this web area.
            var allowed = [web: true]
            for element in visible where element != web {
                var current = element, path: [(AXUIElement, Bool)] = []
                while allowed[current] == nil {
                    let info = try metadata(current, parent: true)
                    guard path.count < 256, let parent = info.parent else { throw unreadable }
                    path.append((current, info.readable))
                    current = parent
                }
                var readable = allowed[current] == true
                for (part, own) in path.reversed() {
                    readable = readable && own
                    allowed[part] = readable
                }
                if allowed[element] != true { try mask(element) }
            }
            return true
        }

        mutating func metadata(_ element: AXUIElement, parent: Bool = false) throws -> (role: String, readable: Bool, parent: AXUIElement?) {
            try Task.checkCancellation()
            remaining -= 1
            guard remaining >= 0, now() < deadline else { throw unreadable }
            let fields = [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent"] + (parent ? [kAXParentAttribute] : [])
            var result: CFArray?
            try Self.check(AXUIElementCopyMultipleAttributeValues(element, fields as CFArray, [], &result))
            guard let values = result as? [AnyObject], values.count == fields.count else { throw unreadable }
            for value in values where CFGetTypeID(value) == AXValueGetTypeID() {
                var error = AXError.failure
                guard AXValueGetValue(value as! AXValue, .axError, &error) else { throw unreadable }
                if error != .attributeUnsupported && error != .noValue { try Self.check(error) }
            }
            let role = values[0] as? String ?? ""
            let readable = AXNode.mayReadContent(role: role, subrole: values[1] as? String ?? "", protected: values[2] as? Bool == true)
            let ancestor = parent && CFGetTypeID(values[3]) == AXUIElementGetTypeID() ? (values[3] as! AXUIElement) : nil
            return (role, readable, ancestor)
        }

        mutating func mask(_ element: AXUIElement) throws {
            guard let frame = AXNode(element).frame, !frame.isEmpty else {
                // Distinguish a vanished element from a live protected field with unknown bounds.
                var role: CFTypeRef?
                try Self.check(AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role))
                throw unreadable
            }
            let overlap = frame.intersection(area)
            if !overlap.isEmpty { masks.append(overlap) }
        }

        static func check(_ status: AXError) throws {
            if status == .invalidUIElement { throw Vanished.element }
            guard status == .success else { throw unreadable }
        }
    }
}
