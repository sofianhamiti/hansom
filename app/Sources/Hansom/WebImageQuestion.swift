import AppKit

/// Puts the picture and the question in the message box of an AI site, in a new tab of the user's own browser.
/// Nothing here knows one site from another. The user presses Return there: only they can see that it is complete.
enum WebImageQuestion {
    /// Returns what to tell the user once both are in the box. Throws when they are not.
    @MainActor static func prepare(jpeg: Data, question: String, site: ImageDestination, from pid: pid_t) async throws -> String {
        guard let url = site.chatURL else { throw Refused("Choose a site for your question.") }
        Keys.readLayout()  // macOS answers this on the main thread only
        return try await prepare(jpeg: jpeg, question: question, name: site.rawValue, url: url, from: pid)
    }

    static func prepare(jpeg: Data, question: String, name: String, url: URL, from pid: pid_t, clipboard: NSPasteboard = .general) async throws -> String {
        guard !words(question).isEmpty else { throw Refused("Write a question first.") }
        guard let png = NSBitmapImageRep(data: jpeg)?.representation(using: .png, properties: [:]) else { throw Refused("Couldn’t read the picture. Select it again.") }
        try Task.checkCancellation()
        let browser = try Opener.allowedBrowser(for: url, from: pid)

        // The tabs on screen now are not the new one, even if one shows the same site with an older chat.
        var old: [AXNode] = [], woken: pid_t?
        defer { if let woken { _ = AXNode(pid: woken).set(enhanced, kCFBooleanFalse) } }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Access.id(browser)).first?.processIdentifier {
            if wake(running, browser) { woken = running }
            _ = try await wait(2) {
                old = AXNode(pid: running).allWindows.flatMap(pages)
                return !old.isEmpty
            }
        }
        guard let app = try Opener.open([url], in: browser, inFront: true) else { throw Refused("Your browser did not open \(name). Try again.") }
        if woken == nil, wake(app, browser) { woken = app }

        var found: Box?
        _ = try await wait(25) {
            found = Box(app: app, url: url, not: old)
            return found != nil
        }
        guard let box = found else {
            throw Refused("\(name) did not show a message box. Sign in there if it asks you to, then try again. Your picture and question are still here.")
        }
        func paste(_ type: NSPasteboard.PasteboardType, _ data: Data, if still: () -> Bool) throws {
            try Task.checkCancellation()
            let moved = Refused("The page changed or you went elsewhere, so nothing more was added to \(name). Try again.")
            let source = NSRunningApplication(processIdentifier: pid)?.bundleURL  // nil: it was closed since, which is fine
            guard box.hasKeyboard, source.map(Access().allows) != false, try Opener.allowedBrowser(for: url, from: pid) == browser else { throw moved }
            let item = NSPasteboardItem()
            item.setData(data, forType: type)
            for mark in Insert.passing { item.setString("", forType: mark) }
            let ours = clipboard.prepareForNewContents(with: .currentHostOnly)
            guard clipboard.writeObjects([item]) else { throw Refused("The clipboard did not take it. Try again.") }
            guard box.hasKeyboard, still(), clipboard.changeCount == ours else { throw moved }
            try pressPaste(in: app)
        }

        // A site can bring back the same question from a try before this one.
        if !box.holds(question) {
            guard isBlank(box.field) else { throw Refused("The message box of \(name) already has text in it, which was left alone. Clear it there, then try again.") }
            try paste(.string, Data(question.utf8)) { isBlank(box.field) }
            guard try await wait(4, { box.holds(question) }) else {
                throw Refused("\(name) does not show exactly your question, so the picture was not added and nothing was sent. Check its message box, then try again.")
            }
        }
        let before = pictures(near: box.field, in: box.page)
        try paste(.png, png) { box.holds(question) }
        guard try await wait(15, { pictures(near: box.field, in: box.page) > before }), box.holds(question) else {
            throw Refused("Check your question and picture in \(name) before sending. If the picture is missing, paste it with ⌘V.")
        }
        return "Check the picture and question in \(name), then press Return to send."
    }

    /// The message box of the new tab.
    private struct Box {
        let app: pid_t, url: URL, page: AXNode, field: AXNode

        /// nil until the page is there. A page to sign in has one-line fields only, and those never count.
        init?(app: pid_t, url: URL, not old: [AXNode]) {
            guard let page = Self.page(app, url), !old.contains(where: page.same) else { return nil }
            let boxes = WebImageQuestion.boxes(in: page)
            let focused = AXNode(pid: app).focused
            guard let field = boxes.first(where: { focused?.same($0) == true }) ?? (boxes.count == 1 ? boxes[0] : nil), field.enabled, field.mayReadContent else { return nil }
            (self.app, self.url, self.page, self.field) = (app, url, page, field)
            if !hasKeyboard {
                _ = field.set(kAXFocusedAttribute, kCFBooleanTrue)
                return nil  // the next look sees whether it took it
            }
        }

        private static func page(_ app: pid_t, _ url: URL) -> AXNode? {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app, let window = AXNode(pid: app).node(kAXFocusedWindowAttribute) else { return nil }
            return WebImageQuestion.pages(in: window).first { ($0.attr(kAXURLAttribute) as? URL).map { sameSite($0, url) } == true }
        }

        /// The same tab is in front, still on that site, and keys go to this box.
        var hasKeyboard: Bool { Self.page(app, url)?.same(page) == true && AXNode(pid: app).focused?.same(field) == true }

        func holds(_ question: String) -> Bool { field.value.map(words) == words(question) }
    }

    /// Browsers say "text area" of every editor that takes several lines, whatever the site made it of.
    static func boxes(in page: AXNode) -> [AXNode] {
        inside(page).filter { $0.role == "AXTextArea" && ($0.frame?.height ?? 0) > 8 && ($0.frame?.width ?? 0) > 80 }
    }

    /// Empty, or with only the grey hint. Chromium tells a hint drawn by CSS as if it were typed: the common editors mark that line.
    static func isBlank(_ field: AXNode) -> Bool {
        guard let value = field.value else { return false }
        let lines = field.children, hints: Set = ["placeholder", "is-empty", "is-editor-empty"]
        return words(value).isEmpty || words(value) == words(field.placeholder)
            || lines.count == 1 && !hints.isDisjoint(with: lines[0].attr("AXDOMClassList") as? [String] ?? [])
    }

    /// Pictures, and buttons about one, close to the box. Some sites draw the picture as a background, which only its button tells.
    static func pictures(near field: AXNode, in page: AXNode) -> Int {
        guard let near = field.frame?.insetBy(dx: -80, dy: -260) else { return 0 }
        return inside(page).count { node in
            guard let frame = node.frame, near.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
            if node.role == "AXImage" { return min(frame.width, frame.height) >= 32 }
            return node.role == "AXButton" && (node.title + " " + node.label).range(of: "remove|image\\.png", options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// Sites lay out spaces and empty lines in their own way: the words and their order count.
    static func words(_ text: String) -> [Substring] { text.split(whereSeparator: \.isWhitespace) }

    static func sameSite(_ a: URL, _ b: URL) -> Bool {
        a.scheme == b.scheme && a.host == b.host && a.port == b.port && a.user == nil && (!b.isFileURL || a.path == b.path)
    }

    /// The web pages in a window, without the frames in them.
    static func pages(in window: AXNode) -> [AXNode] {
        var look = [window], out: [AXNode] = [], seen = 0
        while let node = look.popLast(), seen < 2000 {
            seen += 1
            if node.role == "AXWebArea" { out.append(node) } else { look += node.children }
        }
        return out
    }

    /// What is on a page, without what is inside its fields and frames.
    private static func inside(_ page: AXNode) -> [AXNode] {
        var out: [AXNode] = [], look = page.children, next = 0
        while next < look.count, next < 4000 {
            let node = look[next].reading([kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            next += 1
            out.append(node)
            if !node.isText, node.role != "AXWebArea" { look += node.children }
        }
        return out
    }

    private static let enhanced = "AXEnhancedUserInterface"
    /// Chromium lists its pages only when asked. True when it was asked here, and is to be told that it is over.
    private static func wake(_ pid: pid_t, _ browser: URL) -> Bool {
        let app = AXNode(pid: pid)
        AXUIElementSetMessagingTimeout(app.element, 1)
        guard !Access.id(browser).hasPrefix("com.apple."), app.attr(enhanced) as? Bool == false else { return false }
        _ = app.set(enhanced, kCFBooleanTrue)
        return true
    }

    /// Command+V, to the browser alone.
    private static func pressPaste(in app: pid_t) throws {
        let source = CGEventSource(stateID: .privateState)
        guard let v = Keys.stroke("v"), let command = Keys.stroke("cmd") else { throw Refused("Couldn’t read your keyboard layout. Try again.") }
        for (code, down) in [(command.code, true), (v.code, true), (v.code, false), (command.code, false)] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.setIntegerValueField(.eventSourceUserData, value: Hands.tag)
            event?.flags = code == command.code && !down ? [] : .maskCommand
            event?.postToPid(app)
        }
    }

    private static func wait(_ seconds: Double, _ met: () -> Bool) async throws -> Bool {
        let end = now() + seconds
        while true {
            try Task.checkCancellation()
            if met() { return true }
            if now() >= end { return false }
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
