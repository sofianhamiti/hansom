import AppKit
import ApplicationServices

/// Pixels of a picture <-> global points (top left first). `area` is what the picture shows.
struct Mapping: Equatable {
    var width, height: Int
    var area: CGRect

    /// The long edge is at most 1280 pixels.
    init(area: CGRect, scale: Double) {
        let w = area.width * scale, h = area.height * scale, k = min(1, 1280 / max(w, h, 1))
        (self.area, width, height) = (area, max(1, Int((w * k).rounded())), max(1, Int((h * k).rounded())))
    }

    func toGlobal(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: area.minX + (min(max(x, 0), Double(width - 1)) + 0.5) * area.width / Double(width),
                y: area.minY + (min(max(y, 0), Double(height - 1)) + 0.5) * area.height / Double(height))
    }

    /// nil when the point is not in the picture.
    func toPixel(_ p: CGPoint) -> (x: Int, y: Int)? {
        guard area.contains(p) else { return nil }
        return (Int((p.x - area.minX) * Double(width) / area.width), Int((p.y - area.minY) * Double(height) / area.height))
    }

    /// Cut off at the edges; nil when its top left is not in the picture.
    func toPixels(_ f: CGRect) -> (x: Int, y: Int, w: Int, h: Int)? {
        guard let a = toPixel(f.origin),
              let b = toPixel(CGPoint(x: min(f.maxX, area.maxX - 0.5), y: min(f.maxY, area.maxY - 0.5))) else { return nil }
        return (a.x, a.y, max(1, b.x - a.x), max(1, b.y - a.y))
    }
}

/// One control or text, as the harness gets it: x, y, w, h in pixels of the picture, "" for what it does not have.
struct Element: Equatable {
    var n = 0
    var role: String
    var x, y, w, h: Int
    var title = "", label = "", placeholder = "", id = "", value = "", help = "", ancestor = "", dialog = "", subrole = "", layer = ""
    var enabled = true
    var page = false  // on a web page

    var json: [String: Any] {
        var o: [String: Any] = ["n": n, "role": role, "x": x, "y": y, "w": w, "h": h]
        for (k, v) in [("title", title), ("label", label), ("placeholder", placeholder), ("id", id), ("value", value), ("help", help),
                       ("ancestor", ancestor), ("dialog", dialog), ("subrole", subrole), ("layer", layer)] where !v.isEmpty { o[k] = v }
        if !enabled { o["enabled"] = false }
        if page { o["page"] = true }
        return o
    }
}

/// What an element was when it was listed, compared right before it is used.
/// Not its value: typing into a field does not make it another field.
struct Snapshot: Equatable {
    var role: String, names: [String], frame: CGRect, enabled: Bool

    /// `alone`: nothing else on the list has its role and name, so it may have moved, as when a page still loads.
    /// Not for a step the user said yes to. Else it stays where it was: a list that scrolls uses the "Delete" of one row again for another.
    func still(_ now: Snapshot, alone: Bool = false) -> Bool {
        let (a, b) = (frame, now.frame)
        // The parts of a date move along the line as they are filled in.
        let along = role == "AXIncrementor" ? 150.0 : 1, far = role == "AXIncrementor" ? 12.0 : 1
        return role == now.role && names == now.names
            && (alone || [a.minX - b.minX, a.width - b.width].allSatisfy { abs($0) <= along } && [a.minY - b.minY, a.height - b.height].allSatisfy { abs($0) <= far })
    }
}

extension Snapshot {
    /// nil when it is gone.
    init?(_ n: AXNode) {
        guard let f = n.frame, !n.role.isEmpty else { return nil }
        self.init(role: n.role, names: [n.title, n.label, n.placeholder, n.string(kAXIdentifierAttribute)], frame: f, enabled: n.enabled)
    }
}

extension CGRect {
    /// Not by an area that says it has no size.
    func clipped(to area: CGRect?) -> CGRect { area.map { $0.width > 1 && $0.height > 1 ? intersection($0) : self } ?? self }
}

struct Entry {
    var element: Element, node: AXNode, seen: Snapshot, alone = false
    /// The scroll areas around it: the last row of a list can lie under a bar, which would get the click.
    var clips: [AXNode] = []

    func shown(_ frame: CGRect) -> CGRect { clips.reduce(frame) { $0.clipped(to: $1.frame) } }
}

/// Text of the page that is not in the picture, in the page's own order: a
/// browser gives no height for it. What goes on to the right is one line.
struct Offscreen: Equatable {
    var above: [String] = [], below: [String] = []

    typealias Piece = (x: Double, w: Double, text: String)
    init(above: [Piece] = [], below: [Piece] = []) {
        // The lines nearest to the picture stay when there is too much.
        self.above = Self.capped(Self.lines(above).reversed()).reversed()
        self.below = Self.capped(Self.lines(below))
    }

    static func lines(_ pieces: [Piece]) -> [String] {
        var out: [String] = [], end = Double.infinity
        for p in pieces {
            let gap = p.x - end
            if gap >= -2, !out.isEmpty { out[out.count - 1] += (gap > 12 ? " | " : gap > 2 ? " " : "") + p.text } else { out.append(p.text) }
            end = p.x + p.w
        }
        return out
    }

    private static func capped(_ lines: [String]) -> [String] {
        var left = 6000
        return Array(lines.prefix { left -= $0.count + 1; return left >= 0 })
    }
}

/// The list of one app: read off the main thread, a slow app takes its time.
struct Reading {
    var entries: [Entry] = [], truncated = false, offscreen = Offscreen()
    /// Bound only when the entire list belongs to one physical window.
    var window: AXNode?
    /// Password fields, in global points.
    var secrets: [CGRect] = []

    static let actionable = AXNode.textRoles.union(AXNode.pressRoles).union(["AXCell", "AXRow", "AXSecureTextField"])
    static let listed = actionable.union(["AXStaticText", "AXImage"])
    static let limit = 150

    /// What sits in an open menu, popover, sheet or dialog comes first: it is
    /// on top, and the limit must not cut it for what is behind it. Then what
    /// can be pressed, what is greyed out, text; each in reading order.
    static func ordered(_ all: [Entry]) -> [Entry] {
        func group(_ e: Entry) -> Int {
            (e.element.layer.isEmpty ? 3 : 0) + (actionable.contains(e.element.role) ? (e.element.enabled ? 0 : 1) : 2)
        }
        let sorted = all.enumerated().sorted {
            (group($0.element), $0.element.element.y / 8, $0.element.element.x, $0.offset)
                < (group($1.element), $1.element.element.y / 8, $1.element.element.x, $1.offset)
        }
        var out = sorted.prefix(limit).map(\.element)
        let names = Dictionary(grouping: all, by: { [$0.seen.role] + $0.seen.names })
        for i in out.indices {
            out[i].element.n = i + 1
            out[i].alone = out[i].element.page && out[i].seen.names.contains { !$0.isEmpty } && names[[out[i].seen.role] + out[i].seen.names]?.count == 1 && all.count < limit * 3
        }
        return out
    }

    /// A node to look at, with what it has from the ones around it.
    private struct Step {
        var node: AXNode
        var ancestor = ""  // the nearest name around it: what an icon without a name belongs to
        var dialog = ""  // the words of the dialog: "OK" under "Delete “Report”?" is a delete
        var window = ""  // the title of its window
        var within = ""  // the name of the link or button it sits in
        var layer = "", isRoot = false, inFront = false, inPage = false
        var clips: [AXNode] = [], clip = CGRect.infinite  // the scroll areas around it, not on a page, and what shows in them
    }

    init() {}

    static func windows(of app: AXNode, pid: pid_t) -> [AXNode] {
        let front = app.node(kAXFocusedWindowAttribute) ?? app.node(kAXMainWindowAttribute)
        // On another desktop only the one in the picture.
        return Behind.isBehind(pid) && Eyes.windows(pid).isEmpty && front != nil ? [front!] : uncovered(app.allWindows, front: front)
    }

    init(pid: pid_t, map: Mapping) {
        let app = AXNode(pid: pid), windows = Self.windows(of: app, pid: pid)
        window = windows.count == 1 ? windows[0] : nil
        // Open menus and dialogs are read first, so that no limit cuts them for what is behind them.
        let onTop = Self.onTop(app, windows)
        var stack = windows.enumerated().map { Step(node: $1, inFront: $0 == 0) }
        stack += onTop.reversed().map { Step(node: $0.node, dialog: Self.dialogAround($0.node), layer: $0.layer, isRoot: true) }
        var found: [Entry] = [], above: [Offscreen.Piece] = [], below: [Offscreen.Piece] = [], seen = 0
        let deadline = Date().addingTimeInterval(2)  // what a slow app has told so far is better than nothing
        while let s = stack.popLast(), seen < 4000, found.count < Self.limit * 3, Date() < deadline {
            seen += 1
            var n = s.node.reading([kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute])
            if !s.isRoot, onTop.contains(where: { $0.node.same(n) }) { continue }  // read from its own entry
            let role = n.role, subrole = n.subrole, frame = n.frame, area = map.area
            let inPage = s.inPage || role == "AXWebArea"
            var (clips, clip) = (s.clips, s.clip)
            if inPage || Self.layer(role, subrole) != nil { (clips, clip) = ([], .infinite) } else if role == "AXScrollArea" { (clips, clip) = (clips + [s.node], clip.clipped(to: frame)) }
            let shown = frame?.intersection(clip)
            let visible = shown.map { $0.width > 1 && $0.height > 1 } == true
            if role == "AXColumn" { continue }  // its cells are in the rows too
            if AXNode.isSecure(role, subrole) {
                // Its place only, never a name or value, and nothing under it is read.
                if visible, let shown, let r = map.toPixels(shown), let snap = Snapshot(n) {
                    found.append(Entry(element: Element(role: "AXSecureTextField", x: r.x, y: r.y, w: r.w, h: r.h), node: s.node, seen: snap, clips: clips))
                }
                if let frame { secrets.append(frame) }
                continue
            }
            // Only now, when it is known not to be a password field.
            n = n.reading([kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute, "AXPlaceholderValue",
                           kAXHelpAttribute, kAXEnabledAttribute, kAXChildrenAttribute])
            let layer = Self.layer(role, subrole) ?? s.layer, label = n.label
            var title = n.title
            // A file in Finder is a text field without a name: its text is the name.
            if role == "AXTextField", title.isEmpty, label.isEmpty, let text = n.value, !text.isEmpty, text.count <= 120, s.node.isInList { title = text }
            let own = title.isEmpty ? label : title
            // Two open documents: which is which?
            if role == "AXTextArea", own.isEmpty, !inPage, windows.count > 1 { title = s.window }
            if role == "AXStaticText", layer.isEmpty {
                let text = n.value ?? title
                if !Self.readable(text) { continue }  // an icon drawn as text
                // A browser squashes what is scrolled away flat against the edge.
                if s.inFront, let frame, frame.width > 1, frame.height <= 1 || frame.minY >= area.maxY || frame.maxY <= area.minY {
                    let piece: Offscreen.Piece = (frame.minX, frame.width, String(text.prefix(400)))
                    if frame.minY < area.midY { above.append(piece) } else { below.append(piece) }
                    continue
                }
                if s.within.contains(text) { continue }  // the words of a link that is listed itself
            }
            // A long menu can run past the window: such an item is listed at the edge and pressed without a click.
            if Self.listed.contains(role), visible, let frame = shown, let snap = Snapshot(n),
               let r = map.toPixels(frame) ?? (layer == "menu" && role == "AXMenuItem" ? map.toPixels(CGRect(
                   x: min(max(frame.minX, area.minX), area.maxX - 3), y: min(max(frame.minY, area.minY), area.maxY - 3), width: 1, height: 1)) : nil) {
                let isText = role == "AXStaticText"
                let whole = role == "AXTextArea" || Self.isAddress("\(title) \(label)")  // half a document or web address is no use
                var e = Element(role: Self.told(role, subrole), x: r.x, y: r.y, w: r.w, h: r.h, title: title, label: label, placeholder: n.placeholder,
                                id: n.string(kAXIdentifierAttribute), value: String((n.value ?? "").prefix(whole ? 2000 : isText ? 400 : 120)),
                                help: String(n.string(kAXHelpAttribute).prefix(120)), dialog: s.dialog, subrole: subrole, layer: layer, enabled: snap.enabled, page: inPage)
                // A sentence comes in pieces ("14,411", " ft (", "4,392", " m)"): one line.
                if isText, own.isEmpty, let last = found.last?.element, last.role == role, last.layer == layer, last.title.isEmpty, last.label.isEmpty,
                   abs(last.y - e.y) <= 4, abs(e.x - last.x - last.w) <= 8, last.value.count + e.value.count <= 400 {
                    let space = e.x - last.x - last.w > 2 && !last.value.hasSuffix(" ") ? " " : ""
                    found[found.count - 1].element.value += space + e.value
                    found[found.count - 1].element.w = e.x + e.w - last.x
                    continue
                }
                if [title, label, e.placeholder, e.help, e.id].allSatisfy(\.isEmpty) { e.ancestor = s.ancestor }
                let named = ![title, label, e.id, e.placeholder, e.value].allSatisfy(\.isEmpty)
                if named || AXNode.pressRoles.contains(role) && !(e.help.isEmpty && s.ancestor.isEmpty) {
                    found.append(Entry(element: e, node: s.node, seen: snap, clips: clips))
                }
            }
            if AXNode.textRoles.contains(role), role != "AXIncrementor" { continue }  // a Mac app has its two arrows in it
            // A window's title says nothing about the buttons in it.
            let ancestor = role == "AXWindow" ? "" : own.isEmpty ? s.ancestor : String(own.prefix(120))
            let dialog = Self.isDialog(role, subrole) ? Self.dialogText(n, own) : s.dialog
            let within = AXNode.pressRoles.contains(role) ? own : s.within
            stack += Self.visibleChildren(n, role).reversed().map {
                Step(node: $0, ancestor: ancestor, dialog: dialog, window: role == "AXWindow" ? own : s.window, within: within, layer: layer, inFront: s.inFront, inPage: inPage, clips: clips, clip: clip)
            }
        }
        // In another language the address field has another name: it is the field outside the page that holds an address.
        if NSRunningApplication(processIdentifier: pid)?.bundleURL.map(Opener.isBrowser) == true, !found.contains(where: { Self.isAddress("\($0.element.title) \($0.element.label)") }),
           let i = found.firstIndex(where: { !$0.element.page && $0.element.layer.isEmpty && ["AXTextField", "AXComboBox"].contains($0.element.role) && $0.element.value.range(of: #"^\S+[.:]\S+$"#, options: .regularExpression) != nil }) {
            (found[i].element.title, found[i].element.value) = ("Address and search bar", String((found[i].node.value ?? "").prefix(2000)))
        }
        entries = Self.ordered(found)
        truncated = found.count > entries.count || !stack.isEmpty
        offscreen = Offscreen(above: above, below: below)
    }

    // MARK: rules

    /// The address field of Chromium, Safari and Firefox.
    static func isAddress(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["address and search", "smart search field", "or enter address"].contains(where: name.contains)
    }

    /// A search field is told apart: Return there searches, and does not send a form.
    static func told(_ role: String, _ subrole: String) -> String {
        AXNode.isSecure(role, subrole) ? "AXSecureTextField" : role == "AXTextField" && subrole == "AXSearchField" ? "AXSearchField" : role
    }

    static func isDialog(_ role: String, _ subrole: String) -> Bool { ["sheet", "dialog"].contains(layer(role, subrole)) }

    static func layer(_ role: String, _ subrole: String) -> String? {
        switch role {
        case "AXMenu": return "menu"
        case "AXPopover": return "popover"
        case "AXSheet": return "sheet"
        default: return role == "AXDialog" || ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(subrole) ? "dialog" : nil
        }
    }

    /// Not spaces, a lone dot, or an icon in a font of its own.
    static func readable(_ s: String) -> Bool {
        s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) || CharacterSet.symbols.contains($0) }
    }

    /// The title of a dialog and the text in it.
    private static func dialogText(_ dialog: AXNode, _ title: String) -> String {
        var texts = [title], stack = Array(dialog.children.reversed()), seen = 0
        while let next = stack.popLast(), seen < 80 {
            seen += 1
            let n = next.reading([kAXRoleAttribute, kAXSubroleAttribute, kAXValueAttribute, kAXChildrenAttribute])
            if n.isSecure { continue }
            if n.role == "AXStaticText", let v = n.value { texts.append(v) }
            stack += n.children.reversed()
        }
        let words = texts.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return String(words.enumerated().filter { !$1.isEmpty && words.firstIndex(of: $1) == $0 }.map(\.element).joined(separator: " ").prefix(200))
    }

    /// The dialog around an open menu or popover.
    private static func dialogAround(_ n: AXNode) -> String {
        for a in n.around(32) {
            if isDialog(a.role, a.subrole) { return dialogText(a, a.title.isEmpty ? a.label : a.title) }
            if ["AXWindow", "AXApplication"].contains(a.role) { break }
        }
        return ""
    }

    /// Of a long list (a Finder folder with thousands of files) only what is
    /// scrolled into view: reading all of it took 9 s.
    private static func visibleChildren(_ n: AXNode, _ role: String) -> [AXNode] {
        let all = n.children
        guard all.count > 100, ["AXList", "AXTable", "AXOutline", "AXBrowser"].contains(role) else { return all }
        return ["AXVisibleRows", "AXVisibleChildren"].map(n.nodes).first { !$0.isEmpty } ?? all
    }

    /// Without the windows that lie wholly behind another one: a second
    /// "Address" field or "Back" button only misleads the model.
    private static func uncovered(_ windows: [AXNode], front: AXNode?) -> [AXNode] {
        let ordered = windows.filter { w in front.map(w.same) == true } + windows.filter { w in front.map(w.same) != true }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        let seen = seen(ordered.map { $0.subrole == "AXStandardWindow" ? $0.frame : nil }, on: ids.prefix(Int(count)).map(CGDisplayBounds))
        return zip(ordered, seen).filter(\.1).map(\.0)
    }

    /// From front to back. What hangs off the screens does not count; no frame: it is kept.
    static func seen(_ frames: [CGRect?], on screens: [CGRect]) -> [Bool] {
        var covers: [CGRect] = []
        return frames.map { f in
            guard let f else { return true }
            let parts = screens.map(f.intersection).filter { !$0.isEmpty }
            if !covers.isEmpty, !screens.isEmpty, parts.allSatisfy({ p in covers.contains { $0.insetBy(dx: -2, dy: -2).contains(p) } }) { return false }
            covers.append(f)
            return true
        }
    }

    /// The open menus, popovers, sheets and dialogs of the app, found with a few reads.
    private static func onTop(_ app: AXNode, _ windows: [AXNode]) -> [(node: AXNode, layer: String)] {
        var out: [(node: AXNode, layer: String)] = []
        func add(_ n: AXNode) {
            // A closed menu has no size.
            guard let layer = layer(n.role, n.subrole), let f = n.frame, f.width > 1, f.height > 1, !out.contains(where: { $0.node.same(n) }) else { return }
            out.append((n, layer))
        }
        app.children.forEach(add)  // menus of a right click or a pop-up button
        for w in windows {
            add(w)
            w.children.forEach(add)
        }
        for item in app.node(kAXMenuBarAttribute)?.children ?? [] where item.attr(kAXSelectedAttribute) as? Bool == true { item.children.forEach(add) }
        // The focus sits in what just opened.
        if let f = app.focused, let top = ([f] + f.around(15)).first(where: { layer($0.role, $0.subrole) != nil || ["AXApplication", "AXWindow"].contains($0.role) }) { add(top) }
        return out
    }

    /// What has the keyboard: its role, its name and the dialog around it, never its value.
    static func focus(pid: pid_t) -> [String: String]? {
        let app = AXNode(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 0.1)
        guard let f = app.focused else { return nil }
        var title = [f.title, f.label, f.placeholder, f.string(kAXHelpAttribute)].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        var dialog = ""
        for n in f.around(12) where title.isEmpty || dialog.isEmpty {
            let own = n.title.isEmpty ? n.label : n.title, role = n.role
            if role == "AXApplication" { break }
            if title.isEmpty, role != "AXWindow" { title = own }
            if dialog.isEmpty, isDialog(role, n.subrole) { dialog = dialogText(n, own) }
        }
        return ["role": told(f.role, f.subrole), "title": String(title.prefix(120)), "dialog": dialog].filter { !$0.value.isEmpty }
    }
}
