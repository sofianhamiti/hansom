import AppKit

/// Tells when the user touches the real mouse or keyboard. It only listens:
/// it never changes or holds up an event. What Hansom posts itself is left out.
final class UserInput {
    /// `acted`: a scroll, a modifier, or a shortcut that goes to another app or to Hansom.
    enum Act { case moved, clicked, typed, acted, escaped, escapedTwice }

    var told: (Act, CGEvent) -> Void = { _, _ in }
    /// Hansom's own shortcuts.
    var ours: () -> [Shortcut?] = { [] }
    /// The focused question or paused panel handles its own Return and Escape in AppKit.
    var panelKey: (CGEvent) -> Bool = { _ in false }
    /// The pointer moved, by the user's hand or by Hansom.
    var pointed: (_ byUser: Bool) -> Void = { _ in }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var rule = Rule()
    /// A local assistant needs its own keyboard and mouse while a document is approved.
    static func endsHost(_ act: Act, event: CGEvent, editor: pid_t?, overBar: Bool, overStop: Bool,
                         hasKeyWindow: Bool, frontmost: @autoclosure () -> pid_t?) -> Bool {
        if act == .escapedTwice { return true }
        let target = pid_t(exactly: event.getIntegerValueField(.eventTargetUnixProcessID)).flatMap { $0 > 0 ? $0 : nil }
        if act == .clicked, overBar, target == nil || target == getpid() { return overStop }
        guard act == .clicked || act == .typed || act == .escaped else { return false }
        // A nonactivating panel can own the keyboard while the editor is still frontmost.
        if act != .clicked, target == nil, hasKeyWindow { return false }
        let recipient = target ?? (act == .clicked ? Behind.app(at: event.location) : frontmost())
        return recipient == nil || recipient == editor
    }

    /// The last click on another app, Command+Tab or Spotlight: how a user goes to another app.
    private(set) var switchedAt = 0.0
    /// The last click, Return or shortcut: it may open another app.
    private(set) var openedAt = 0.0
    /// The app that got the last click.
    private(set) var clicked: pid_t?
    private var switching: Int64?

    /// What counts as the user taking over.
    struct Rule {
        private var move = (from: CGPoint.zero, last: -Double.infinity, count: 0)
        private var escape = -Double.infinity
        private var modifiers: CGEventFlags = []
        private static let real: CGEventFlags = [.maskAlphaShift, .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]

        /// Hansom moved the pointer: where the user's hand began says nothing any more.
        mutating func jumped() { move.last = -.infinity }

        mutating func clearEscape() { escape = -.infinity }

        mutating func act(_ type: CGEventType, key: Int64, flags: CGEventFlags, to: CGPoint, at time: Double) -> Act? {
            switch type {
            case .mouseMoved:
                // One movement, however slow, that leads somewhere: a bumped desk or a pointer that trembles does not count.
                move = time - move.last > 0.25 ? (to, time, 1) : (move.from, time, move.count + 1)
                return move.count >= 3 && hypot(to.x - move.from.x, to.y - move.from.y) >= 6 ? .moved : nil
            case .flagsChanged:
                // Keyboard tools such as Karabiner send these without any change.
                let before = modifiers
                modifiers = flags.intersection(Self.real)
                return modifiers == before ? nil : .acted
            case .keyDown where key == 53:
                defer { escape = time }
                return time - escape <= 1 ? .escapedTwice : .escaped
            case .keyDown: return [48, 49].contains(key) && flags.contains(.maskCommand) ? .acted : .typed  // Tab, Space
            case .leftMouseDown, .rightMouseDown, .otherMouseDown: return .clicked
            default: return .acted
            }
        }
    }

    /// False when macOS does not allow it (Accessibility or Input Monitoring).
    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .scrollWheel]
        let made = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                     eventsOfInterest: types.reduce(Behind.on ? 1 << CGEventMask(UserInput.swipe) : 0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: { _, type, event, me in
            let me = Unmanaged<UserInput>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                me.tap.map { CGEvent.tapEnable(tap: $0, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            me.receive(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let made else { return false }
        (tap, source) = (made, CFMachPortCreateRunLoopSource(nil, made, 0))
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func receive(_ type: CGEventType, _ event: CGEvent) {
        let byUser = event.getIntegerValueField(.eventSourceUserData) != Hands.tag
        if type == .mouseMoved { pointed(byUser) }
        if type == .mouseMoved || type == .leftMouseDown, !byUser { rule.jumped() }
        if byUser { noteSwitch(type, event) }
        if byUser, type == .keyDown, panelKey(event) {
            rule.clearEscape()
            return
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53,
           event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
        if byUser, type.rawValue != UserInput.swipe, let act = rule.act(type, key: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags, to: event.location, at: now()) {
            told(act == .typed && NSEvent(cgEvent: event).map { self.ours().contains(Shortcut($0)) } == true ? .acted : act, event)
        }
    }

    /// Fingers that swipe to another desktop. It has no name in the headers.
    private static let swipe: UInt32 = 30

    private func noteSwitch(_ type: CGEventType, _ event: CGEvent) {
        guard Behind.on else { return }
        let key = event.getIntegerValueField(.keyboardEventKeycode), command = event.flags.contains(.maskCommand)
        switch type {
        case _ where type.rawValue == UserInput.swipe: switchedAt = now()
        case .keyDown where event.flags.contains(.maskControl) && (123...126 ~= key || 18...29 ~= key): switchedAt = now()  // to another desktop, with an arrow or a number
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            openedAt = now()
            (clicked, switching) = (Behind.app(at: event.location), nil)
            if let clicked, clicked != getpid(), !Behind.hasUser(clicked) { switchedAt = now() }
        case .keyDown where command && (key == 48 || key == 49): (switchedAt, switching) = (now(), key)  // Tab, Space
        case .flagsChanged where switching == 48 && !command, .keyDown where switching == 49 && (key == 36 || key == 53): (switchedAt, openedAt, switching) = (now(), now(), nil)
        case .keyDown where key == 36 || command: openedAt = now()
        default: break
        }
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        (tap, source, rule) = (nil, nil, Rule())
    }
}
