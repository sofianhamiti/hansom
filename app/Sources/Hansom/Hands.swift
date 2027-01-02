import AppKit
import ApplicationServices

struct Refused: Error {
    var why: String
    /// The app that the user has turned off.
    var app: URL?
    init(_ why: String, app: URL? = nil) { (self.why, self.app) = (why, app) }
}
/// One step of the harness, with all it needs to be done off the main thread.
struct Job {
    var ticket: Int, action: String, pid: pid_t
    var entry: Entry?, text: String?, keys: [String] = []
    var window: AXNode?  // a guarded Save must still target this sole window
    /// Where, in global points: one, or two for a drag.
    var points: [CGPoint] = []
    var button = CGMouseButton.left, count = 1, lines = (x: Int32(0), y: Int32(0))
    /// The user said yes to this step, and what was selected when they were asked.
    var confirmed = false, selection: [String]?
    var passwordOnPage = false
}

struct Outcome {
    var error: String?
    var at = now()  // when it was posted
    var held: [String] = []
    var opened: pid_t?  // the app an `open` started or brought forward
    var off: URL?  // the app it needed and may not use
}

/// The mouse and the keyboard. Runs one job at a time on its own queue.
final class Hands {
    /// On every event posted here, so that it is told apart from the user's own.
    static let tag: Int64 = 0x05C7_D1FE
    /// Windows of Hansom that let clicks through while it works. Set once, at the start.
    static var clickThrough: Set<Int> = []

    let queue = DispatchQueue(label: "hansom.hands")
    private let source = CGEventSource(stateID: .privateState)
    private var held: [String] = [], heldIn: pid_t = 0
    private var button: CGMouseButton?, pressedAt = CGPoint.zero
    private var postedAt: Double?
    private var job = Job(ticket: 0, action: "", pid: 0)
    /// This job is done behind the user's windows, and the window last told that it has the keyboard.
    private var behind = false, target: Behind.Window?, openedFiles: pid_t?, clickedAt = 0.0, lastPoint = CGPoint.zero, told: (window: Behind.Window, pid: pid_t)?
    /// What the user is asked about: the clipboard as it was, and the place that the text goes to.
    private var clipboardAsked: (count: Int, place: String, node: AXNode)?

    private let lock = NSLock()
    private var current = 0
    /// Changes with every stop: a job with an older ticket posts nothing more.
    var ticket: Int { lock.withLock { current } }

    init() {
        source?.userData = Self.tag
        source?.localEventsSuppressionInterval = 0  // our events also count right after real ones
    }

    /// Nothing more of what was asked before, and everything held is let go.
    func stop() {
        lock.withLock { current += 1 }
        queue.async {
            self.letGo()
            self.sleep()
        }
    }

    func run(_ job: Job) -> Outcome {
        (self.job, postedAt) = (job, nil)
        var out = Outcome()
        do {
            try goOn()
            (behind, target) = (Behind.isBehind(job.pid), nil)
            if behind, job.action != "open" { try wake() } else if !behind { sleep() }
            openedFiles = nil
            if job.action == "open" { out.opened = try Opener.open(job.text ?? "", from: job.pid, behind: Behind.someone ? visit : nil) } else {
                try act()
                out.opened = openedFiles
            }
        } catch let there as UserThere {
            (out.error, out.opened) = ("user_there: the user is in that app now", there.pid)
        } catch {
            (out.error, out.off) = ((error as? Refused)?.why ?? "\(error)", (error as? Refused)?.app)
            if out.error?.hasPrefix("target_not_front") == true { letGo() }
        }
        out.at = postedAt ?? out.at
        out.held = held + (button == nil ? [] : ["mouse"])
        return out
    }

    private func act() throws {
        if let selection = job.selection, selection != AXNode(pid: job.pid).selectedNames {
            throw Refused("selection_changed: something else is selected now than when the user was asked")
        }
        if let entry = job.entry {
            guard let seen = Snapshot(entry.node), entry.seen.still(seen, alone: entry.alone && !job.confirmed) else { throw Refused("stale_target: it changed or is gone") }
            if job.action != "focus", !seen.enabled { throw Refused("element_disabled: it is greyed out") }
            let at = entry.shown(seen.frame)
            job.points = at.isEmpty ? [] : [CGPoint(x: at.midX, y: at.midY)]
            // A text in another window of the app gets the focus and still not the keys: they went into the document in front.
            let own = entry.node.node(kAXWindowAttribute)
            if let window = job.window, own.map(window.same) != true { throw Refused("stale_target: the control changed windows") }
            if job.action != "insert", let own, entry.node.isText, !entry.node.isInList, AXNode(pid: job.pid).node(kAXFocusedWindowAttribute).map(own.same) == false {
                AXUIElementPerformAction(own.element, kAXRaiseAction as CFString)
                _ = own.set(kAXMainAttribute, kCFBooleanTrue)
                usleep(100_000)
                if behind { try wake(own) }
            }
            // What is on a page is clicked in its own window, also when another one of the browser lies over it.
            if behind, entry.element.page, entry.element.layer.isEmpty {
                target = own.flatMap(Behind.window)
                if target == nil, Eyes.windows(job.pid).count > 1 { throw Refused("off_target_window: it is not known in which window that is") }
            }
        }
        switch (job.action, job.entry) {
        case ("press", let e?):
            try isFinder ? mayOpen(with: e.node) : mayOpenDownload(e.node)
            try press(e.node)
        case ("focus", let e?):
            if !focus(e.node) {
                try mayClickInto(e.node)
                try click()
            }
        case ("type", let e?): try type(job.text ?? "", in: e.node)
        case ("type", nil): try type(job.text ?? "")
        case ("insert", let e): try insert(job.text ?? "", at: e?.node)
        case ("click", _): try click()
        case ("move", _): try mouse(button == nil ? .move : .drag, at: point())
        case ("drag", _): try drag()
        case ("scroll", _): try scroll()
        case ("keys", _): try press(job.keys)
        case ("hold", _): try hold(job.keys.first ?? "")
        case ("release", _): try release(job.keys.first ?? "all")
        default: throw Refused("stale_target: no such step, or not on the list")
        }
    }

    // MARK: controls

    private func press(_ node: AXNode) throws {
        if behind, node.role == "AXPopUpButton", job.entry?.element.page == true, Eyes.windows(job.pid).isEmpty, NSRunningApplication(processIdentifier: job.pid)?.bundleIdentifier?.hasPrefix("com.apple.") == false {
            throw Refused("off_target_app: this browser opens no lists while the user is on another desktop. Tell them with say to leave full screen or to go to the browser's desktop, then to ask again")
        }
        if node.role == "AXComboBox", job.entry?.element.page == true {
            // Many sites draw their lists as a field to type in: the focus alone opens none of them, only a click does.
        } else if node.isText {
            // The name of a file in a list says yes to the focus and is still
            // not selected: Delete then took the file selected before. Only a click selects it.
            let took = !node.isInList && focus(node)
            if took, try wait(0.3, { self.hasFocus(node) }) { return }
            if !took { try mayClickInto(node) }
        } else if node.pressable, !(behind && job.entry?.element.page == true) {  // a page behind says yes to this and does nothing
            try goOn()
            postedAt = now()
            let result = node.pressResult()
            if result == .success { return }
            if job.window != nil, result == .invalidUIElement || result == .actionUnsupported {
                throw Refused("stale_target: the Save control is gone or no longer supports AXPress")
            }
            if result == .cannotComplete || job.window != nil {
                // The app may have acted before its reply timed out. Never follow up with a click.
                throw Refused("delivery_uncertain: AXPress was sent but the app did not acknowledge it")
            }
        }
        try click()
    }

    private func mayOpen(with node: AXNode) throws {
        if node.role == "AXMenuItem", Opener.namesTerminal(node.title) { throw Refused("off_target_app: Hansom opens nothing in an app that runs commands; the user has to do this themselves") }
        if opensSomething(node) { try mayOpenSelected(sure: node.role == "AXButton", strict: true) }
    }

    /// Not a file that can run commands from the browser's own list of downloads: Chrome's and Firefox's panels and pages.
    private func mayOpenDownload(_ node: AXNode) throws {
        guard isBrowser, !node.isText else { return }
        let up = [node] + Array(node.around(60))
        // On a web page it only downloads. Tabs, bookmarks and files to upload may be called "install.sh".
        for n in up {
            if n.role == "AXPopover" || n.isDownloadsPage { break }
            if ["AXToolbar", "AXRadioButton", "AXWebArea", "AXSheet", "AXMenu", "AXMenuBar"].contains(n.role) { return }
        }
        // The row it is in, unless it is a button or link of its own there, as "Show in Finder" is.
        let item = up.prefix(6).first { ["AXButton", "AXLink", "AXRow"].contains($0.role) } ?? node
        var texts = [item], next = 0
        while ["AXButton", "AXRow"].contains(item.role), next < texts.count, texts.count < 40 {
            texts += texts[next].children
            next += 1
        }
        // Chrome's button is called "setup.pkg 2 MB • Done", and "setup.pkg" stands next to it. Its own "Open setup.pkg" ends in the name.
        let near = item.role == "AXButton" ? item.parent?.children.filter { $0.role == "AXStaticText" }.compactMap(\.value) ?? [] : []
        let names = texts.filter { ["AXStaticText", "AXLink"].contains($0.role) }.map { $0.value ?? $0.label } + near.filter { item.title.hasPrefix($0) || item.label.hasPrefix($0) }.sorted { $0.count > $1.count }.prefix(1)
        if ([item.title, item.label] + names).contains(where: Self.opensProgram) {
            throw Refused("off_target_app: Hansom can't open this file because it can run commands. Its row has a button that shows it in Finder")
        }
    }

    /// The same for a click there. Asked for the place itself, Firefox names its menu bar.
    private func mayOpenDownload(at p: CGPoint) throws {
        guard isBrowser else { return }
        let all = AXNode(pid: job.pid).allWindows, id = (target ?? Behind.window(job.pid, at: p))?.id
        let top = all.filter { id != nil && Behind.window($0)?.id == id }  // none: a panel of Firefox, which is part of the window below it
        var stack = top.isEmpty ? all : top, there: [AXNode] = [], seen = 0
        while seen < 600, let n = stack.popLast() {
            seen += 1
            let inside = n.role == "AXWebArea" && !n.isDownloadsPage ? [] : n.children.filter { $0.frame?.contains(p) == true }
            stack += inside
            if inside.isEmpty { there.append(n) }
        }
        if !stack.isEmpty || there.isEmpty { throw Refused("off_target_app: it is not clear what would open") }
        // The smallest button or link: "Show in Finder" lies in the row that opens the file.
        let size = { (n: AXNode) in n.frame.map { $0.width * $0.height } ?? .infinity }
        let button = top.isEmpty ? nil : there.compactMap { n in ([n] + Array(n.around(4))).first { ["AXButton", "AXLink"].contains($0.role) } }.min { size($0) < size($1) }
        try (button.map { [$0] } ?? there).forEach(mayOpenDownload)
    }

    /// The same for keys: they open what is selected, or has the focus.
    private func mayOpenDownload(with keys: [String]) throws {
        guard isBrowser, keys.contains("return") || keys.contains("space") else { return }
        guard let on = AXNode(pid: job.pid).focused else { throw Refused("off_target_app: it is not known what has the focus. Click it first") }
        let selected = on.selection
        try (selected.isEmpty ? [on] : selected).forEach(mayOpenDownload)
    }

    /// Most names in a list have no ending, and macOS need not be asked about them.
    static func opensProgram(_ name: String) -> Bool { !(name as NSString).pathExtension.isEmpty && (try? Opener.mayOpen(nil, named: name)) == nil }

    /// What is let go on a program is opened by it.
    private func mayDrop(_ p: CGPoint) throws {
        guard isFinder else { return }
        try mayClick(p)
        guard let hit = AXNode(pid: job.pid).element(at: p) else { return }
        if ([hit] + hit.around(4)).contains(where: { ($0.attr(kAXURLAttribute) as? URL).map(Opener.target)?.pathExtension.lowercased() == "app" }) {
            throw Refused("off_target_app: nothing is let go on a program")
        }
    }

    /// In Finder's menus and in Quick Look; what is not known by its name counts as opening.
    private func opensSomething(_ node: AXNode) -> Bool {
        let name = "\(node.title) \(node.label)".lowercased()
        if node.role == "AXButton" { return name.contains("open") || node.node(kAXWindowAttribute)?.subrole == "Quick Look" }
        let known = ["trash", "rename", "duplicate", "copy", "get info", "compress", "tag", "alias", "undo", "redo", "quick look", "new folder", "paste", "sort", "group", "select", "as icons", "as list", "as columns", "as gallery"]
        return node.role == "AXMenuItem" && (name.contains("open") || !known.contains(where: name.contains))
    }

    private func focus(_ node: AXNode) -> Bool {
        postedAt = now()
        return node.set(kAXFocusedAttribute, kCFBooleanTrue)
    }

    /// A Mac app's stepper takes no focus, and a click on it changes it.
    private func mayClickInto(_ node: AXNode) throws {
        if node.role == "AXIncrementor" { throw Refused("text_not_shown: the field did not take the focus") }
    }

    private func hasFocus(_ node: AXNode) -> Bool { AXNode(pid: job.pid).focused.map(node.same) == true }

    /// Real keys when the field has the focus: a browser's address bar and
    /// search boxes ignore text that only Accessibility put there.
    private func type(_ text: String, in node: AXNode) throws {
        if !job.confirmed, node.isSecure || node.role.isEmpty { throw Refused("secure_field: it is a password field") }
        // A one-line field that holds something gets the new text instead of
        // it, not after it. Not a field of tokens (Mail's "To"): that would drop the people in it.
        let before = node.isSecure ? nil : node.value, held = before ?? ""
        let replaces = ["AXTextField", "AXSearchField", "AXComboBox", "AXIncrementor"].contains(node.role) && !held.isEmpty && !held.contains("\u{FFFC}")
        if !focus(node), node.role != "AXIncrementor" { try click() }
        let ready = try wait(0.5) { self.hasFocus(node) }  // the focus takes a moment in a web page
        if replaces, ready, before == text { return }
        if ready {
            if replaces { try press(["cmd", "a"]) }
            try type(text)
        } else if !insert(text, in: node, before: before, replaces: replaces) {
            throw Refused("text_not_shown: the field did not take the focus, nothing was typed")
        }
        // Keys take a moment to arrive. Without this wait the next step's keys landed in the wrong field.
        if before != nil, try !wait(0.8, { Self.shows(text, before: held, now: node.value, number: node.role == "AXIncrementor") }) {
            throw Refused("text_not_shown: the field does not show the typed text")
        }
    }

    /// Where the cursor or the selection is, which it never moves.
    private func insert(_ text: String, at listed: AXNode?) throws {
        if !held.isEmpty || button != nil { throw Refused("off_target_app: a key or the mouse is held") }
        try inFront(wait: 0.5)
        let app = AXNode(pid: job.pid)
        guard !text.isEmpty, !app.menuIsOpen, let node = app.focused else { throw Refused("insert_unsupported: a menu is open, or nothing has the keyboard") }
        if let listed, !listed.same(node) { throw Refused("insert_unsupported: that element does not have the keyboard. Press it, then place the cursor") }
        postedAt = now()
        try Insert(text: text, clipboardIsTheirs: behind, agreed: { count, place in
            defer { self.clipboardAsked = (count, place, node) }
            return self.job.confirmed && self.clipboardAsked.map { $0.count == count && $0.place == place && $0.node.same(node) } == true
        }, check: {
            try self.inFront()
            if !self.hasFocus(node) { throw Refused("insert_unsupported: the keyboard went elsewhere, so nothing was inserted") }
        }, stopped: goOn, paste: { try self.press(["cmd", "v"]) }).run(in: node)
    }

    /// Without the focus: through Accessibility, and only believed when the field shows it.
    private func insert(_ text: String, in node: AXNode, before: String?, replaces: Bool) -> Bool {
        func shown() -> Bool { before == nil || (try? wait(0.2) { Self.shows(text, before: before ?? "", now: node.value, number: node.role == "AXIncrementor") }) == true }
        if !replaces, node.set(kAXSelectedTextAttribute, text as CFString), shown() { return true }
        let old = replaces || before == "\n" ? "" : before ?? ""  // an empty web editor says "\n"
        return node.set(kAXValueAttribute, (old + text) as CFString) && shown()
    }

    /// It changed and has the text in it, whatever spaces or signs the field adds. nil: it cannot be read.
    static func shows(_ text: String, before: String, now: String?, number: Bool = false) -> Bool {
        guard let now else { return true }
        if number, let typed = Double(text) { return typed == Double(now) }  // "03" in a month shows 3, and 12 guests are not 2
        let plain = { (s: String) in String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)) }
        return now != before && plain(now).contains(plain(text))
    }

    // MARK: keys
    // They go to the app's own process, not to whatever has the keyboard:
    // Spotlight or an emoji picker over the app never gets them.

    private func type(_ text: String) throws {
        if !Set(held).isDisjoint(with: ["cmd", "control"]) { throw Refused("off_target_app: cmd or control is held, so text would be shortcuts") }
        try mayUseField()
        if text.contains(where: \.isWhitespace) { try mayOpenDownload(with: ["space"]) }
        // In the browser's own lists letters go to another row, and a space or new line after them opens it.
        if isBrowser, text.dropFirst().contains(where: \.isWhitespace), let on = AXNode(pid: job.pid).focused, !on.isText,
            ([on] + Array(on.around(60))).first(where: { $0.role == "AXWebArea" })?.isDownloadsPage != false {
            throw Refused("off_target_app: no text field has the focus")
        }
        try inFront(wait: 0.5)
        let atOnce = AXNode(pid: job.pid).focused?.role == "AXIncrementor" ? 1 : 20  // a date takes one digit at a time
        for units in Self.pieces(text, of: atOnce) {
            try inFront()
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                post(e, flags: Keys.flags(held), to: job.pid)
            }
        }
    }

    /// An event takes 20 at most. A new line goes alone when it comes first: a Mac app takes such an event for
    /// Return and drops the rest. None begins with a space, but in a wide gap: after another space macOS makes a full stop of the two,
    /// and what follows can land in front of it.
    static func pieces(_ text: String, of size: Int) -> [[UniChar]] {
        var out: [[UniChar]] = [], rest = Substring(text)
        while !rest.isEmpty {
            var piece = String(rest.removeFirst())
            while let next = rest.first, piece.first?.isNewline != true, piece.utf16.count + next.utf16.count <= size { piece.append(rest.removeFirst()) }
            if size > 1, rest.first == " ", let letter = piece.lastIndex(where: { $0 != " " }), letter > piece.startIndex {
                rest = piece[letter...] + rest
                piece.removeSubrange(letter...)
            }
            out.append(Array(piece.utf16))
        }
        return out
    }

    private func press(_ keys: [String]) throws {
        let names = try mayPress(keys)
        if behind, Set(names) == ["cmd", "t"] || Set(names) == ["cmd", "n"], isBrowser { throw Refused("off_target_app: this would come in front of the user's windows; write open with an address") }
        if isFinder, names.contains("return") || names.contains("space"), AXNode(pid: job.pid).menuIsOpen { try mayOpenSelected() }
        if isFinder, Set(held + names).contains("cmd"), names.contains("o") || names.contains("down") {
            let items = try mayOpenSelected(), files = items.compactMap { $0 }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            // Documents opened by these keys bring their app to the front, and what the user types into the document. And this way it is known where the work goes on.
            if held.isEmpty, Set(names).count == 2, !files.isEmpty, files.count == items.count, let app = Opener.app(for: files) {
                postedAt = now()
                openedFiles = try Opener.open(files, in: app, inFront: !behind)
                return
            }
        }
        let modifiers = names.filter { Keys.modifiers[$0] != nil && !held.contains($0) }
        for m in modifiers { try key(m, down: true) }
        for (n, k) in names.filter({ Keys.modifiers[$0] == nil }).enumerated() {
            // Now, not before all of them: the others may have gone to another row.
            if isBrowser, k == "return" || k == "space" {
                if n > 0 { usleep(200_000) }
                do { try mayOpenDownload(with: [k]) } catch {
                    for m in modifiers.reversed() { try key(m, down: false) }
                    throw error
                }
            }
            try key(k, down: true)
            try key(k, down: false)
        }
        for m in modifiers.reversed() { try key(m, down: false) }
    }

    /// Finder drags with the real pointer.
    private func mayDrag() throws {
        if behind, !isBrowser { throw Refused("off_target_app: nothing is dragged behind the user's windows; use the menus or copy and paste") }
    }

    private var isBrowser: Bool { NSRunningApplication(processIdentifier: job.pid)?.bundleURL.map(Opener.isBrowser) == true }

    private var isFinder: Bool { NSRunningApplication(processIdentifier: job.pid)?.bundleIdentifier == "com.apple.finder" }

    /// What is selected in Finder, when all of it may be opened. It says for a moment what was selected before: until two answers are the same.
    @discardableResult private func mayOpenSelected(sure: Bool = false, strict: Bool = false) throws -> [URL?] {
        let node = AXNode(pid: job.pid)
        var items = node.selectedItems
        for _ in 0..<4 {
            usleep(250_000)
            let before = items
            items = node.selectedItems
            if items == before { break }
        }
        let names = node.selectedNames
        for (n, url) in items.enumerated() { try Opener.mayOpen(url, named: n < names.count ? names[n] : "", strict: strict) }
        if items.isEmpty {
            let all = node.selectedAnywhere
            for (url, name) in all { try Opener.mayOpen(url, named: name, strict: strict) }
            if all.isEmpty, sure { throw Refused("off_target_app: it is not clear what would open") }
        }
        try goOn()
        return items
    }

    private func hold(_ key: String) throws {
        if key == "mouse" {
            try mayDrag()
            let p = try point()
            try mayClick(p)
            try mayOpenDownload(at: p)
            return button == nil ? mouse(.down, at: p) : ()
        }
        let name = try mayPress([key])[0]
        try mayOpenDownload(with: [name])
        if !held.contains(name) { try self.key(name, down: true) }
    }

    private func release(_ key: String) throws {
        if key == "all" { return letGo() }
        if key == "mouse" {
            if button == nil { return }
            let p = behind ? lastPoint : CGEvent(source: nil)?.location ?? pressedAt
            do { try mayDrop(p) } catch {
                letGo()
                throw error
            }
            return mouse(.up, at: p)
        }
        if let name = Keys.name(key), held.contains(name) { try self.key(name, down: false) }
    }

    private func mayPress(_ keys: [String]) throws -> [String] {
        let names = try keys.map { key in
            guard let name = Keys.name(key), Keys.stroke(name) != nil else { throw Refused("off_target_app: there is no key \"\(key)\" on this keyboard") }
            return name
        }
        if Keys.isSystem(held + names) { throw Refused("off_target_app: a shortcut of macOS itself, it is never pressed") }
        // Return sends the form a password is in; Space presses what has the focus; a letter is typed.
        let typed = Set(held + names).isDisjoint(with: ["cmd", "control"]) && names.contains { $0.count == 1 }
        if typed || names.contains("return") || names.contains("space") { try mayUseField() }
        try inFront(wait: 0.5)
        return names
    }

    /// Down keeps it in `held` until it is up, so that a stop halfway lets go of it.
    private func key(_ name: String, down: Bool) throws {
        if down { try inFront() }
        held.removeAll { $0 == name }
        if down { (held, heldIn) = (held + [name], job.pid) }
        guard let stroke = Keys.stroke(name) else { return }
        post(CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: down), flags: Keys.flags(held).union(stroke.flags), to: heldIn)
    }

    /// Never into a password field without a yes; when the app does not say what has the focus, any on the page counts.
    private func mayUseField() throws {
        if job.confirmed { return }
        let app = AXNode(pid: job.pid)
        var v: CFTypeRef?
        AXUIElementSetMessagingTimeout(app.element, 0.2)
        let error = AXUIElementCopyAttributeValue(app.element, kAXFocusedUIElementAttribute as CFString, &v)
        if error == .noValue { return }  // nothing has the focus
        guard error == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else {
            if job.passwordOnPage { throw Refused("secure_field: the app does not say what has the focus") }
            return
        }
        let node = AXNode(v as! AXUIElement)
        // A page that does not say which of its fields has the focus.
        if node.isSecure || node.role.isEmpty || node.role == "AXWebArea" && job.passwordOnPage { throw Refused("secure_field: a password field has the focus") }
    }

    private func inFront(wait seconds: Double = 0) throws {
        if behind {  // the keys go to its process
            try goOn()
            if Behind.hasUser(job.pid) { throw UserThere(pid: job.pid) }
            return
        }
        try pastTwin()
        let front = try wait(seconds) { NSWorkspace.shared.frontmostApplication?.processIdentifier == self.job.pid }
        if !front { throw Refused("target_not_front: keys would go to another app") }
    }

    /// A second copy of the same browser came to the front by itself: this one goes first again.
    private func pastTwin() throws {
        let id = NSRunningApplication(processIdentifier: job.pid)?.bundleIdentifier, workspace = NSWorkspace.shared
        guard let front = workspace.frontmostApplication, front.processIdentifier != job.pid, id != nil, front.bundleIdentifier == id else { return }
        _ = AXNode(pid: job.pid).set(kAXFrontmostAttribute, kCFBooleanTrue)
        _ = try wait(1) { workspace.frontmostApplication?.processIdentifier == self.job.pid }
    }

    // MARK: the mouse

    private enum Move { case move, down, up, drag }

    private func point() throws -> CGPoint {
        guard let p = job.points.first else { throw Refused("stale_target: no place for it") }
        return p
    }

    private func click() throws {
        let p = try point()
        try mayClick(p)
        if isFinder, let hit = AXNode(pid: job.pid).element(at: p) { try mayOpen(with: hit) }
        try mayOpenDownload(at: p)
        if isFinder, job.button == .left {
            // Two clicks open it, also when they come as two steps: only then is it known what they are on.
            let wait = 0.7 - (now() - clickedAt)
            if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
            if job.count > 1 {
                let count = job.count
                job.count = 1
                try click()
                try mayOpenSelected()
                usleep(500_000)
                job.count = count
            }
            clickedAt = now()
        }
        postedAt = nil  // a try through Accessibility before this did nothing
        mouse(.move, at: p)
        if job.window != nil { postedAt = nil } // Merely moving the pointer did not press Save.
        for n in 1...max(1, min(3, job.count)) {
            try goOn()
            mouse(.down, at: p, clicks: n)
            mouse(.up, at: p, clicks: n)
        }
    }

    private func drag() throws {
        guard let a = job.points.first, let b = job.points.last else { throw Refused("stale_target: no place for it") }
        try mayDrag()
        try mayClick(a)
        try mayClick(b)
        try mayOpenDownload(at: a)  // back to where it began it is a click
        try mayDrop(b)
        mouse(.move, at: a)
        mouse(.down, at: a)
        usleep(50_000)
        for i in 1...8 {
            try goOn()
            mouse(.drag, at: CGPoint(x: a.x + (b.x - a.x) * Double(i) / 8, y: a.y + (b.y - a.y) * Double(i) / 8))
            usleep(12_000)
        }
        mouse(.up, at: b)
    }

    private func scroll() throws {
        let p = try point()
        try mayClick(p)
        mouse(.move, at: p)
        let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: job.lines.y, wheel2: job.lines.x, wheel3: 0)
        e?.location = p
        post(e, flags: Keys.flags(held))
    }

    /// 40 pixels are one line of the wheel, which counts the other way round.
    static func lines(_ pixels: Double) -> Int32 {
        let n = Int32((-max(-40_000, min(40_000, pixels)) / 40).rounded())
        return n != 0 || pixels == 0 ? n : pixels > 0 ? -1 : 1
    }

    private func mouse(_ move: Move, at p: CGPoint, clicks: Int = 1) {
        let b = move == .move ? .left : button ?? job.button
        let types: [CGEventType] = b == .left ? [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
            : b == .right ? [.rightMouseDown, .rightMouseUp, .rightMouseDragged] : [.otherMouseDown, .otherMouseUp, .otherMouseDragged]
        let type = move == .move ? .mouseMoved : types[move == .down ? 0 : move == .up ? 1 : 2]
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: b)
        if move == .down || move == .up { e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks)) }
        if move == .down { (button, pressedAt) = (b, p) }
        if move == .up { button = nil }
        post(e, flags: Keys.flags(held))
    }

    /// A real click lands on the window on top: only the app itself may be there.
    private func mayClick(_ p: CGPoint) throws {
        if behind {
            if Behind.window(job.pid, at: p) == nil { throw Refused("off_target_window: that is not on a visible part of the app's windows") }
            // On another desktop only the main window is seen, and gets the click.
            if job.entry?.element.layer.isEmpty == false, Eyes.windows(job.pid).isEmpty { throw Refused("off_target_window: a menu or dialog on another desktop gets no clicks") }
            return
        }
        try pastTwin()
        for w in Eyes.list() where Eyes.bounds(w)?.contains(p) == true && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 {
            let owner = w[kCGWindowOwnerPID as String] as? pid_t, name = w[kCGWindowOwnerName as String] as? String
            let level = w[kCGWindowLayer as String] as? Int
            if owner == job.pid { return }
            if owner == getpid(), Self.clickThrough.contains(w[kCGWindowNumber as String] as? Int ?? 0) { continue }
            // The pointer's own image and the Dock's invisible backdrop may let it through: macOS knows.
            if name == "Window Server" && level == Int(CGWindowLevelForKey(.cursorWindow)) || name == "Dock" && level == Int(CGWindowLevelForKey(.dockWindow)) {
                let hit = AXNode(AXUIElementCreateSystemWide()).element(at: p)?.pid
                if hit == job.pid || hit == getpid() && AXNode(pid: job.pid).element(at: p) != nil { continue }  // getpid: our ring is there
            }
            throw Refused("off_target_window: another app's window is on top there")
        }
        throw Refused("off_target_window: that is not on a visible part of the app's windows")
    }

    // MARK: behind the user's windows

    /// Typed in the address bar, with Option+Return: a new tab. Command+T would bring the browser forward.
    private func visit(_ url: URL, in browser: pid_t) throws {
        (job.pid, behind) = (browser, true)
        try wake()
        var look = AXNode(pid: browser).node(kAXFocusedWindowAttribute).map { [$0] } ?? [], bar: AXNode?
        while bar == nil, let n = look.popLast() {
            if Reading.isAddress(n.title + " " + n.label) { bar = n } else if n.role != "AXWebArea" { look += n.nodes(kAXChildrenAttribute) }
        }
        guard let bar, focus(bar), try wait(1, { self.hasFocus(bar) }) else { throw Refused("open_failed: the browser's address bar did not take the focus") }
        try press(["cmd", "a"])
        guard hasFocus(bar) else { throw Refused("open_failed: the browser's address bar lost the focus") }
        try type(url.absoluteString)
        guard hasFocus(bar) else { throw Refused("open_failed: the browser's address bar lost the focus") }
        try press(["forwarddelete"])  // what the browser added by itself
        guard try wait(1, { bar.value == url.absoluteString }), hasFocus(bar) else { throw Refused("open_failed: the address bar did not take the address") }
        try press(["option", "return"])
    }

    /// Its window acts as if it had the keyboard, after one click just outside its corner.
    private func wake(_ own: AXNode? = nil) throws {
        guard let window = own.flatMap(Behind.window) ?? Behind.window(job.pid) else { throw Refused("target_not_front: the app has no window") }
        if let told, told.window == window, told.pid == job.pid { return }
        sleep()
        told = (window, job.pid)
        Behind.tell(window.id, of: job.pid, active: true)
        usleep(100_000)
        try goOn()
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: window.frame.minX - 1, y: window.frame.minY - 1), mouseButton: .left)
            e?.setIntegerValueField(.mouseEventClickState, value: 1)
            send(e, to: window)
        }
        usleep(100_000)
        postedAt = nil
        try goOn()
    }

    /// Not when the user has gone to that app meanwhile: then it does have the keyboard.
    private func sleep() {
        if let told, NSWorkspace.shared.frontmostApplication?.processIdentifier != told.pid { Behind.tell(told.window.id, of: told.pid, active: false) }
        told = nil
    }

    /// Its window came forward for a moment and lost the keyboard again.
    func wakeAgain() { queue.async { self.told = nil } }

    private func send(_ e: CGEvent?, to window: Behind.Window) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        Behind.address(e, to: window, of: job.pid)
        e.postToPid(job.pid)
        usleep(20_000)
    }

    // MARK: posting

    private func post(_ e: CGEvent?, flags: CGEventFlags, to pid: pid_t? = nil) {
        if postedAt == nil { postedAt = now() }
        e?.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        e?.flags = flags
        if let pid { e?.postToPid(pid) } else if !behind { e?.post(tap: .cghidEventTap) } else if let e, let window = target ?? Behind.window(job.pid, at: e.location) {
            lastPoint = e.location
            send(e, to: window)
        }
    }

    /// A button acts where it is let go: back where it went down, not over what it was dragged onto.
    func letGo() {
        if button != nil {
            mouse(.drag, at: pressedAt)
            mouse(.up, at: pressedAt)
        }
        for name in held.reversed() { try? key(name, down: false) }
    }

    private func goOn() throws {
        if ticket != job.ticket { throw Refused("stopped: the user took over") }
        if let window = job.window {
            let current = Reading.windows(of: AXNode(pid: job.pid), pid: job.pid)
            guard current.count == 1, window.same(current[0]) else {
                throw Refused(postedAt == nil ? "stale_target: the Save window changed" : "delivery_uncertain: the Save window changed after input was posted")
            }
        }
    }
    private func wait(_ seconds: Double, _ met: () -> Bool) throws -> Bool {
        let end = now() + seconds
        while true {
            try goOn()
            if met() { return true }
            if now() >= end { return false }
            usleep(20_000)
        }
    }
}
