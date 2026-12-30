import AppKit

/// Working in an app behind the user's windows: clicks and keys go to that app
/// alone, and the real pointer stays where it is. macOS documents no way to tell
/// a window that it has the keyboard while another app is in front, so these
/// functions are looked up, and without them Hansom works in front as always.
enum Behind {
    static var on: Bool { UserDefaults.standard.bool(forKey: "behind") && works }
    static var works: Bool { setFront != nil && tellWindow != nil && serialNumber != nil && setPlace != nil }

    static func isBehind(_ pid: pid_t) -> Bool { on && lock.withLock { user ?? pid } != pid }

    private static let lock = NSLock()
    /// The app the user is in: not the one that a step of Hansom brought forward.
    private static var user: pid_t?, sentBack = -Double.infinity

    /// The user went to this app, or was in it when the task began.
    static func userIs(in app: NSRunningApplication?) {
        lock.withLock { user = app?.processIdentifier }
    }

    /// They are in some app that a step could leave in front.
    static var someone: Bool { on && lock.withLock { user != nil } }

    static func hasUser(_ pid: pid_t) -> Bool { on && lock.withLock { user == pid } }

    /// The app whose window is on top there, or the Dock when one of its items is. The pointer's own image and the Dock's invisible backdrop do not count.
    static func app(at p: CGPoint) -> pid_t? {
        if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier {
            let node = AXNode(pid: dock)
            AXUIElementSetMessagingTimeout(node.element, 0.1)
            if let hit = node.element(at: p), hit.role == "AXDockItem" || hit.role == "AXButton" { return dock }  // a button: a window in Mission Control
        }
        // It lifts its window over the user's for a moment: a click meant for theirs.
        let (theirs, flash) = lock.withLock { (user, now() < sentBack + 1) }
        if flash, let theirs, window(theirs, at: p) != nil { return theirs }
        return Eyes.list().first {
            !["Window Server", "Dock"].contains($0[kCGWindowOwnerName as String] as? String) && !Hands.clickThrough.contains($0[kCGWindowNumber as String] as? Int ?? 0) && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 && Eyes.bounds($0)?.contains(p) == true
        }?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// A link that opens a new tab brings its browser forward, whatever is asked:
    /// the user gets their window and the keyboard back, within some milliseconds.
    /// False when their window is gone.
    static func giveBack(from pid: pid_t, unless wanted: @escaping () -> Bool) -> Bool {
        guard raise() else { return false }
        lock.withLock { sentBack = now() }
        // It can lift its window once more within a second, without the keyboard: the user's next click would go there.
        let mine = lock.withLock { user }
        for n in 1...80 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.012 * Double(n)) {
                let top = Eyes.list().first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerPID as String] as? pid_t
                if top == pid, lock.withLock({ user }) == mine, !wanted() { _ = raise() }
            }
        }
        return true
    }

    private static func raise() -> Bool {
        guard let setFront, let serialNumber, let tellWindow, let user = lock.withLock({ user }), let window = window(user) ?? away(user) else { return false }
        var process: [UInt32] = [0, 0]
        guard serialNumber(user, &process) == 0 else { return false }
        guard setFront(&process, window.id, 0x200) == 0 else { return false }
        for kind: UInt8 in [1, 2] {
            var record = [UInt8](repeating: 0, count: 0x100)
            (record[0x04], record[0x08], record[0x3a]) = (0xf8, kind, 0x10)
            record.replaceSubrange(0x20..<0x30, with: repeatElement(0xff, count: 16))
            withUnsafeBytes(of: window.id) { record.replaceSubrange(0x3c..<0x40, with: $0) }
            _ = tellWindow(&process, &record)
        }
        return true
    }

    struct Window: Equatable { var id: UInt32, frame: CGRect }

    /// The app's own window on top at a point, or its first one.
    static func window(_ pid: pid_t, at p: CGPoint? = nil) -> Window? {
        for w in Eyes.list() where w[kCGWindowOwnerPID as String] as? pid_t == pid && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 {
            guard let id = w[kCGWindowNumber as String] as? UInt32, let frame = Eyes.bounds(w) else { continue }
            if p.map(frame.contains) ?? (w[kCGWindowLayer as String] as? Int == 0 && frame.height > 100) { return Window(id: id, frame: frame) }
        }
        return isBehind(pid) && Eyes.windows(pid).isEmpty ? away(pid).flatMap { p.map($0.frame.contains) ?? true ? $0 : nil } : nil
    }

    /// Its main window, on a desktop that the user is not on: they are in a full-screen app, say.
    private static func away(_ pid: pid_t) -> Window? {
        let app = AXNode(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.2)
        guard let main = app.node(kAXFocusedWindowAttribute) ?? app.node(kAXMainWindowAttribute), main.attr(kAXMinimizedAttribute) as? Bool != true,
              NSRunningApplication(processIdentifier: pid)?.isHidden == false else { return nil }
        return window(main).flatMap { $0.frame.height > 100 ? $0 : nil }
    }

    static func window(_ node: AXNode) -> Window? {
        var id: UInt32 = 0
        guard let frame = node.frame, let number, number(node.element, &id) == .success else { return nil }
        return Window(id: id, frame: frame)
    }

    /// Only this window is told that it has the keyboard, or no longer has it.
    static func tell(_ window: UInt32, of pid: pid_t, active: Bool) {
        guard let tellWindow, let serialNumber else { return }
        var process: [UInt32] = [0, 0], record = [UInt8](repeating: 0, count: 0x100)
        guard serialNumber(pid, &process) == 0 else { return }
        (record[0x04], record[0x08], record[0x8a]) = (0xf8, 0x0d, active ? 1 : 2)
        withUnsafeBytes(of: window) { record.replaceSubrange(0x3c..<0x40, with: $0) }
        _ = tellWindow(&process, &record)
    }

    /// What a real click says about itself, and the window it is for.
    static func address(_ e: CGEvent, to window: Window, of pid: pid_t) {
        for field in [51, 91, 92] { CGEventField(rawValue: UInt32(field)).map { e.setIntegerValueField($0, value: Int64(window.id)) } }
        CGEventField(rawValue: 40).map { e.setIntegerValueField($0, value: Int64(pid)) }
        if e.type != .scrollWheel, e.type != .mouseMoved {
            e.setIntegerValueField(.mouseEventSubtype, value: 3)
            e.setDoubleValueField(.mouseEventPressure, value: [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(e.type) ? 0 : 1)
        }
        setPlace?(e, CGPoint(x: e.location.x - window.frame.minX, y: e.location.y - window.frame.minY))
        e.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    private typealias TellWindow = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias SerialNumber = @convention(c) (pid_t, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias Number = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
    private typealias SetPlace = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Int32
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let tellWindow = find("SLPSPostEventRecordTo", in: skyLight, as: TellWindow.self)
    private static let setFront = find("_SLPSSetFrontProcessWithOptions", in: skyLight, as: SetFront.self)
    private static let serialNumber = find("GetProcessForPID", in: anywhere, as: SerialNumber.self)
    private static let setPlace = find("CGEventSetWindowLocation", in: anywhere, as: SetPlace.self)
    private static let number = find("_AXUIElementGetWindow", in: anywhere, as: Number.self)
    private static let anywhere = UnsafeMutableRawPointer(bitPattern: -2)
    private static func find<T>(_ name: String, in library: UnsafeMutableRawPointer?, as: T.Type) -> T? {
        dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
    }
}
