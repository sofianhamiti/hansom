import AppKit
import ApplicationServices

/// An element of an app's accessibility tree. A read that fails gives nil or
/// "", an action that fails gives false.
struct AXNode {
    let element: AXUIElement
    /// What `reading` fetched: attribute -> value, nil when the element has none.
    private var fetched: [String: CFTypeRef?] = [:]

    init(_ element: AXUIElement) { self.element = element }
    init(pid: pid_t) { element = AXUIElementCreateApplication(pid) }

    /// With these attributes read in one call, four times faster than one by one. For looking only, not for acting on.
    func reading(_ names: [String]) -> AXNode {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &values) == .success,
              let list = values as [AnyObject]?, list.count == names.count else { return self }
        var out = self
        for (name, v) in zip(names, list) {
            // A missing attribute comes back as null or as a value that holds the error.
            let missing = v is NSNull || (CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError)
            out.fetched[name] = .some(missing ? nil : v)
        }
        return out
    }

    func attr(_ name: String) -> CFTypeRef? {
        if let known = fetched[name] { return known }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    func string(_ name: String) -> String {
        let v = attr(name)
        return v as? String ?? (v as? NSNumber)?.stringValue ?? ""
    }

    func node(_ name: String) -> AXNode? {
        attr(name).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? AXNode($0 as! AXUIElement) : nil }
    }
    func nodes(_ name: String) -> [AXNode] { (attr(name) as? [AXUIElement])?.map { AXNode($0) } ?? [] }

    var role: String { string(kAXRoleAttribute) }
    var subrole: String { string(kAXSubroleAttribute) }
    var title: String { string(kAXTitleAttribute) }
    var label: String { string(kAXDescriptionAttribute) }
    var placeholder: String { string("AXPlaceholderValue") }
    /// Of a time field "PM", and not the 2 that stands for it.
    var value: String? {
        guard attr(kAXValueAttribute) != nil else { return nil }
        let own = string(kAXValueAttribute), shown = own.isEmpty || role != "AXIncrementor" ? "" : string(kAXValueDescriptionAttribute)
        return shown.isEmpty ? own : shown
    }
    var enabled: Bool { attr(kAXEnabledAttribute) as? Bool ?? true }
    var children: [AXNode] { nodes(kAXChildrenAttribute) }
    var parent: AXNode? { node(kAXParentAttribute) }
    var focused: AXNode? { node(kAXFocusedUIElementAttribute) }
    var isText: Bool { Self.textRoles.contains(role) }
    /// Read the protection attributes before querying content from this node.
    var mayReadContent: Bool {
        let item = reading([kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent"])
        return Self.mayReadContent(role: item.role, subrole: item.subrole, protected: item.attr("AXProtectedContent") as? Bool == true)
    }
    static func mayReadContent(role: String, subrole: String, protected: Bool) -> Bool {
        !role.isEmpty && !protected && !isSecure(role, subrole)
    }

    var isSecure: Bool { Self.isSecure(role, subrole) }

    /// An incrementor is a number field of a web page, or the month, day or year of a date field.
    static let textRoles: Set = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXIncrementor"]
    static let pressRoles: Set = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
                                  "AXLink", "AXDisclosureTriangle", "AXMenuBarItem", "AXTab"]
    static func isSecure(_ role: String, _ subrole: String) -> Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }

    /// In global points, top left first.
    var frame: CGRect? {
        guard let p = attr(kAXPositionAttribute), let s = attr(kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &r.origin)
        AXValueGetValue(s as! AXValue, .cgSize, &r.size)
        return r
    }

    var pid: pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(element, &p)
        return p
    }

    /// `AXWindows` can be empty, for example while they are on another Space:
    /// then the main, the focused and any child window.
    var allWindows: [AXNode] {
        let more = [node(kAXMainWindowAttribute), node(kAXFocusedWindowAttribute), focused?.node(kAXWindowAttribute)].compactMap { $0 }
            + children.filter { $0.role == "AXWindow" }
        return more.reduce(into: nodes(kAXWindowsAttribute)) { out, w in if !out.contains(where: w.same) { out.append(w) } }
    }

    /// The elements around it, nearest first.
    func around(_ count: Int) -> some Sequence<AXNode> { sequence(first: self) { $0.parent }.dropFirst().prefix(count) }

    /// The browser's own, not one of the web.
    var isDownloadsPage: Bool {
        guard role == "AXWebArea", let url = attr(kAXURLAttribute) as? URL else { return false }
        return !["http", "https", "file", "data"].contains(url.scheme ?? "") && url.absoluteString.contains("://downloads") || url.absoluteString == "about:downloads"
    }

    /// An item of a list, table or outline, or its name.
    var isInList: Bool { around(4).contains { ["AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid"].contains($0.role) } }

    /// The names of what is selected in the focused list. Those after the first 200 only count.
    var selectedNames: [String] {
        (focused?.selection ?? []).enumerated().map { $0 < 200 ? $1.firstName(depth: 4) ?? "something without a name" : "" }
    }

    var menuIsOpen: Bool {
        children.contains { $0.role == "AXMenu" && ($0.frame?.height ?? 0) > 1 } || node(kAXMenuBarAttribute)?.children.contains { $0.attr(kAXSelectedAttribute) as? Bool == true } == true
    }

    /// In Finder: what is selected where the keyboard is, each with its place if it tells it.
    var selectedItems: [URL?] { focused.map { $0.selection.map { $0.firstURL(depth: 4) } } ?? [] }

    /// The same in all of its windows: in a menu, in Quick Look or while searching, the keyboard is elsewhere.
    var selectedAnywhere: [(url: URL?, name: String)] {
        var stack = nodes(kAXWindowsAttribute) + children.filter { $0.role == "AXScrollArea" }, seen = 0, out: [(URL?, String)] = []  // the desktop is no window
        while let n = stack.popLast(), seen < 600 {
            seen += 1
            let items = n.selection
            if !items.isEmpty { out += items.map { ($0.firstURL(depth: 4), $0.firstName(depth: 4) ?? "") } } else if n.role != "AXRow" { stack += n.children.prefix(60) }
        }
        return out
    }

    var selection: [AXNode] { ["AXSelectedRows", "AXSelectedChildren"].lazy.map(nodes).first { !$0.isEmpty } ?? [] }

    private func firstURL(depth: Int) -> URL? {
        if let url = attr(kAXURLAttribute) as? URL { return url.isFileURL ? url.standardizedFileURL : nil }
        return depth == 0 ? nil : children.lazy.compactMap { $0.firstURL(depth: depth - 1) }.first
    }

    private func firstName(depth: Int) -> String? {
        for s in [title, isText || role == "AXStaticText" ? value ?? "" : "", label] where !s.isEmpty { return s }
        guard depth > 0 else { return nil }
        for c in children.prefix(8) { if let s = c.firstName(depth: depth - 1) { return s } }
        return nil
    }

    var pressable: Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success && (names as? [String])?.contains(kAXPressAction) == true
    }

    /// An app that got the press but did not answer in time (it shows a
    /// dialog and waits) counts as pressed: pressing again would do it twice.
    func press() -> Bool { [.success, .cannotComplete].contains(AXUIElementPerformAction(element, kAXPressAction as CFString)) }
    func same(_ other: AXNode) -> Bool { CFEqual(element, other.element) }
    func set(_ name: String, _ value: CFTypeRef) -> Bool { AXUIElementSetAttributeValue(element, name as CFString, value) == .success }

    /// What the app says is at a point, even when other windows cover it.
    func element(at p: CGPoint) -> AXNode? {
        var out: AXUIElement?
        guard AXUIElementCopyElementAtPosition(element, Float(p.x), Float(p.y), &out) == .success else { return nil }
        return out.map { AXNode($0) }
    }
}

/// Chromium browsers and Electron apps list the controls of their pages only
/// when asked, browsers by another name than Electron. Other apps do not know the
/// question. It costs memory, so it is taken back when the task is put away. Only
/// on the queue that reads the lists.
enum WakeUp {
    private static var woken: [(app: NSRunningApplication, by: String)] = []

    static func app(_ app: NSRunningApplication) {
        if woken.contains(where: { $0.app == app }) { return }
        let node = AXNode(pid: app.processIdentifier)
        AXUIElementSetMessagingTimeout(node.element, 0.2)
        // Already on: another helper app wants it, so it is not ours to turn off.
        if node.attr("AXManualAccessibility") as? Bool == true { return }
        if node.set("AXManualAccessibility", kCFBooleanTrue) { return woken.append((app, "AXManualAccessibility")) }
        // Chrome says that this failed, and does it. Safari lists its pages anyway.
        let attribute = "AXEnhancedUserInterface"
        guard node.attr(attribute) as? Bool == false else { return }
        // Some native editors expose their document only while enhanced accessibility is enabled.
        // Chromium also implements the setter on versions that report it as read-only.
        let chromium = app.bundleURL.map(Opener.isBrowser) == true && app.bundleIdentifier?.hasPrefix("com.apple.") == false
        guard chromium || node.settable(attribute) else { return }
        _ = node.set(attribute, kCFBooleanTrue)
        if node.attr(attribute) as? Bool == true { woken.append((app, attribute)) }
    }

    static func undo() {
        for (app, by) in woken where !app.isTerminated { _ = AXNode(pid: app.processIdentifier).set(by, kCFBooleanFalse) }
        woken = []
    }
}
