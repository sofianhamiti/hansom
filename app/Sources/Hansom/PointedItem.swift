import AppKit
import SwiftUI

/// Bind the selection to one window of an allowed app.
struct PointedItem {
    struct Content: Equatable {
        let role: String, label: String, text: String
        let selection: Bool, complete: Bool
        var selectedRange: NSRange? = nil

        var payload: [String: String] { ["role": role, "label": label, "text": text] }
        var suggestedTerms: String {
            let source = selection ? text : label
            let words = source.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
            return String(words.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var referent: [String: String] {
            ["role": role, "label": String(label.prefix(80)), "selection": selection ? String(text.prefix(80)) : ""]
        }
        var editAttribute: String? {
            guard complete, (!selection || selectedRange != nil), ["AXTextArea", "AXTextField", "AXSearchField", "AXComboBox"].contains(role) else { return nil }
            return selection ? kAXSelectedTextAttribute : kAXValueAttribute
        }
    }

    struct Location: Equatable {
        let pid: pid_t, window: UInt32, windowFrame: CGRect, objectFrame: CGRect
        var document = ""
    }

    let app: NSRunningApplication, at: CGPoint, node: AXNode
    let place: Location, content: Content, appName: String, editable: Bool

    // WindowServer may still list our picker briefly after dismissal.
    private(set) var selectionPanels: Set<Int> = []

    private static func writable(_ node: AXNode, app: NSRunningApplication, content: Content) -> Bool {
        guard let attr = content.editAttribute, let id = app.bundleIdentifier, !Access.isTerminal(id) else { return false }
        return node.enabled && node.settable(attr)
    }

    static let unavailable = "Choose a visible part of the app window, away from protected fields."

    static func checkAccess(to url: URL, using access: Access) throws {
        guard !Access.never(url) else { throw Refused("Point is unavailable in \(url.deletingPathExtension().lastPathComponent). Choose an item in another app.") }
        guard access.allows(url) else {
            let name = url.deletingPathExtension().lastPathComponent
            let note = Access.note(Access.id(url), url).map { " " + $0 + "." } ?? ""
            throw Refused("\(name) is off for Hansom tasks." + note, app: url)
        }
    }

    static func capture(at p: CGPoint, ignoringPanel panel: Int? = nil, visual: Bool = false) throws -> Self {
        try capture(at: p, ignoringPanels: panel.map { [$0] } ?? [], visual: visual)
    }

    private static func capture(at p: CGPoint, ignoringPanels panels: Set<Int>, visual: Bool) throws -> Self {
        guard AXIsProcessTrusted() else { throw Refused("Allow Accessibility for Hansom in System Settings, then point again.") }
        let ignored = panels.union(PointPicker.retiredNumbers)
        guard let top = window(at: p, in: Eyes.list(), ignoringPanels: ignored), let pid = top[kCGWindowOwnerPID as String] as? pid_t, let windowID = top[kCGWindowNumber as String] as? UInt32,
           let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
           app != .current, let url = app.bundleURL else {
            throw Refused("Choose an item in another app’s window.")
        }
        try checkAccess(to: url, using: Access())
        let root = AXNode(pid: pid)
        AXUIElementSetMessagingTimeout(root.element, 0.2)
        let hit = root.element(at: p)
        // Some canvases expose only their host window.
        let hitWindow = hit.flatMap { node in node.role == "AXWindow" ? node : node.node(kAXWindowAttribute) ?? node.around(64).first { $0.role == "AXWindow" } }
        let fallback = visual && hit == nil ? root.nodes(kAXWindowsAttribute).first { Behind.window($0)?.id == windowID } : nil
        guard let window = hitWindow ?? fallback, let own = Behind.window(window), own.id == windowID else { throw Refused(Self.unavailable) }
        let node = hit ?? window
        guard node.pid == pid, let rect = node.frame, rect.contains(p),
              let content = read(node, window: window, visual: visual) else { throw Refused(Self.unavailable) }
        let document = (window.attr(kAXDocumentAttribute) as? URL)?.absoluteString ?? window.string(kAXDocumentAttribute)
        let page = node.around(64).first(where: { $0.role == "AXWebArea" }).flatMap { $0.attr(kAXURLAttribute) as? URL }
        let location = Location(pid: pid, window: own.id, windowFrame: own.frame, objectFrame: rect,
                                document: [window.title, document, page?.absoluteString ?? ""].joined(separator: "\u{0}"))
        return Self(app: app, at: p, node: node, place: location, content: content,
                    appName: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                    editable: writable(node, app: app, content: content), selectionPanels: panels)
    }

    static func window(at p: CGPoint, in windows: [[String: Any]], ignoringPanels panels: Set<Int>,
                       mouseWindow: (CGPoint, Int) -> Int = NSWindow.windowNumber(at:belowWindowWithWindowNumber:)) -> [String: Any]? {
        let candidates = windows.lazy.filter { window in
            let own = window[kCGWindowOwnerPID as String] as? pid_t == getpid()
            let id = window[kCGWindowNumber as String] as? Int ?? -1
            return !(own && panels.contains(id)) && window[kCGWindowOwnerName as String] as? String != "Window Server"
                && (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 && Eyes.bounds(window)?.contains(p) == true
        }
        guard let front = candidates.first else { return nil }
        // The Dock can publish a display-sized window even over the visible browser.
        // Look through it only when macOS would deliver the click to the very next window.
        guard front[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.dockWindow)),
              let pid = front[kCGWindowOwnerPID as String] as? pid_t,
              NSRunningApplication(processIdentifier: pid)?.bundleURL?.path == "/System/Library/CoreServices/Dock.app",
              let next = candidates.dropFirst().first,
              let nextID = next[kCGWindowNumber as String] as? Int else { return front }
        let screenPoint = CGPoint(x: p.x, y: CGDisplayBounds(CGMainDisplayID()).height - p.y)
        var below = 0
        // Only Hansom's picker or outline may be excluded from the native hit test.
        for _ in 0...panels.count {
            let hit = mouseWindow(screenPoint, below)
            if hit == nextID { return next }
            guard hit != 0, hit != below, panels.contains(hit), windows.contains(where: {
                $0[kCGWindowNumber as String] as? Int == hit && $0[kCGWindowOwnerPID as String] as? pid_t == getpid()
            }) else { break }
            below = hit
        }
        return front
    }

    static func read(_ node: AXNode, window: AXNode, visual: Bool = false) -> Content? {
        var part = node, reached = false
        for _ in 0..<64 {
            guard part.mayReadContent else { return nil }
            if part.same(window) { reached = true; break }
            guard let parent = part.parent else { break }
            part = parent
        }
        guard reached else { return nil }
        let region = visual ? Content(role: "AXRegion", label: "", text: "", selection: false, complete: true) : nil
        guard !["AXWindow", "AXApplication", "AXWebArea", "AXScrollArea", "AXSplitGroup"].contains(node.role) else { return region }
        let hasText = AXNode.textRoles.contains(node.role) || ["AXStaticText", "AXHeading"].contains(node.role)
        let selection = hasText ? node.string(kAXSelectedTextAttribute) : ""
        let own = selection.isEmpty ? (hasText ? node.value ?? "" : "") : selection
        // Chromium puts a context-menu instruction in the title and description of an unlabeled image.
        let unlabeled = node.role == "AXImage" && node.string(kAXRoleDescriptionAttribute).caseInsensitiveCompare("Unlabeled image") == .orderedSame
        let label = unlabeled ? "" : [node.title, node.label, node.placeholder].first { !$0.isEmpty } ?? ""
        guard !own.isEmpty || !label.isEmpty || AXNode.textRoles.contains(node.role) || node.role == "AXImage" else { return region }
        return Content(role: node.role, label: String(label.prefix(160)), text: String(own.prefix(4096)),
                       selection: !selection.isEmpty, complete: own.prefix(4097).count <= 4096,
                       selectedRange: selection.isEmpty ? nil : node.selectedRange)
    }

    static func stillMatches(_ old: Location, _ current: Location, was: Content, is now: Content,
                             sameNode: Bool, allowed: Bool) -> Bool {
        allowed && sameNode && old == current && was == now
    }

    var mayShow: Bool { AXIsProcessTrusted() && app.bundleURL.map(Access().allows) == true }

    func recheck(ignoringPanel panel: Int?) throws {
        var panels = selectionPanels
        if let panel { panels.insert(panel) }
        guard !app.isTerminated, let url = app.bundleURL, Access().allows(url),
              let live = try? Self.capture(at: at, ignoringPanels: panels, visual: content.role == "AXRegion"),
              Self.stillMatches(place, live.place, was: content, is: live.content, sameNode: node.same(live.node), allowed: true)
        else { throw Refused("The item, window or app access changed. Point to it again.") }
    }

    func replace(with text: String, ignoringPanel panel: Int?) throws {
        try recheck(ignoringPanel: panel)
        guard editable, Self.writable(node, app: app, content: content), let attr = content.editAttribute else { throw Refused("This app does not expose editable text for that item.") }
        let old = node.value, range = content.selectedRange
        if content.selection && range == nil { throw Refused("The app does not identify the selected text range.") }
        var expected = text
        if let range {
            guard let old, range.location >= 0, range.length >= 0,
                  let span = Range(range, in: old),
                  String(old[span]) == content.text else { throw Refused("The selected text changed. Point to it again.") }
            expected = old.replacingCharacters(in: span, with: text)
        }
        guard node.set(attr, text as CFString) else { throw Refused("The app declined the replacement.") }
        guard node.value == expected else { throw Refused("The edit was sent, but the field did not confirm the result. Check it in the app.") }
    }
}

final class Pointing: ObservableObject {
    enum Mode: String, CaseIterable { case ask = "Ask", search = "Search web", edit = "Edit", task = "Use in task" }
    @Published var armed = false
    @Published var item: PointedItem?
    @Published private(set) var visual: (jpeg: Data, preview: NSImage)?
    @Published private(set) var preparing = false
    @Published private(set) var choosing = false
    private(set) var rectangle: CGRect?
    private var beforeAdjustment: (PointedItem, (jpeg: Data, preview: NSImage), CGRect)?
    private var visualTask: Task<Void, Never>?
    private let store: UserDefaults
    @Published var destination: ImageDestination {
        didSet { store.set(destination.rawValue, forKey: "point destination") }
    }

    init(store: UserDefaults = .standard) {
        self.store = store
        let saved = store.string(forKey: "point destination")
        destination = ImageDestination.chats.first { $0.rawValue == saved } ?? .hansom
    }

    private var handoffTask: Task<Void, Never>?

    @Published var mode = Mode.ask {
        didSet {
            if mode == .search, oldValue != .search { searchTerms = item?.content.suggestedTerms ?? "" }
            if oldValue != mode { (message, proposal, recovery) = ("", nil, nil) }
        }
    }
    @Published var searchTerms = ""
    @Published var draft = ""
    private var sentDraft: String?
    private var researchQuestion: String?

    enum Recovery: Equatable {
        case app(URL), accessibility, screen, model
        var label: String {
            switch self {
            case .app(let url): return "Allow " + url.deletingPathExtension().lastPathComponent
            case .accessibility: return "Open Accessibility Settings"
            case .screen: return "Open Screen Recording Settings"
            case .model: return "Choose AI Provider…"
            }
        }
    }
    @Published private(set) var recovery: Recovery?
    @Published var message = ""
    @Published var proposal: String?
    @Published var pending: UUID?
    var cancel: () -> Void = {}
    var panelNumber: Int?


    var active: Bool { armed || item != nil }
    var hint: String {
        switch mode {
        case .ask: return "What would you like to know or find?"
        case .search: return "Search terms to send to Google"
        case .edit: return "Describe the change"
        case .task: return "Tell the paused task what to change"
        }
    }

    func clear() {
        guard active || !message.isEmpty || proposal != nil || pending != nil else { return }
        let cancelModel = sentModelRequest
        (searchTerms, draft, sentDraft, researchQuestion, recovery) = ("", "", nil, nil, nil)
        beforeAdjustment = nil
        visualTask?.cancel()
        handoffTask?.cancel()
        (visualTask, handoffTask, visual, preparing, rectangle, choosing) = (nil, nil, nil, false, nil, false)
        if cancelModel { cancel() }
        (armed, item, mode, message, proposal, pending) = (false, nil, .ask, "", nil, nil)
    }

    /// Restore the reviewed crop if a research task fails before it takes a step.
    func keep(_ question: String) -> (String) -> Void {
        let selection = (item, visual, rectangle)
        return { [weak self] why in
            guard let self, !self.active, self.draft.isEmpty, let item = selection.0,
                  item.mayShow, CGPreflightScreenCaptureAccess() else { return }
            (self.item, self.visual, self.rectangle) = (item, selection.1, selection.2)
            (self.mode, self.draft, self.message) = (.ask, question, why)
        }
    }

    func arm() {
        let question = item != nil && mode == .ask ? draft : ""
        clear()
        draft = question
        (armed, choosing) = (true, true)
    }

    func adjust() {
        guard let item, let visual, let rectangle else { return }
        beforeAdjustment = (item, visual, rectangle)
        choosing = true
    }

    func cancelAdjustment() -> Bool {
        guard let previous = beforeAdjustment else { return false }
        finishChoosing()
        guard previous.0.mayShow, CGPreflightScreenCaptureAccess() else { return false }
        (item, visual, rectangle) = previous
        (armed, message, recovery) = (false, "", nil)
        return true
    }

    func finishChoosing() {
        beforeAdjustment = nil
        choosing = false
    }

    func changingRectangle() {
        guard choosing, pending == nil else { return }
        visualTask?.cancel()
        (armed, item, visual, preparing, proposal, message, recovery) = (true, nil, nil, false, nil, "", nil)
    }

    func pick(at point: CGPoint, region: CGRect? = nil, capture: (CGPoint) throws -> PointedItem = { try PointedItem.capture(at: $0) }) {
        mode = .ask
        recovery = nil
        do {
            let picked = try capture(point)
            if let region, !picked.place.windowFrame.contains(region) {
                throw Refused("Keep the rectangle inside one app window.")
            }
            rectangle = region
            item = picked
            (armed, message) = (false, "")
        } catch let error as Refused {
            armed = false
            message = error.why
            if let url = error.app {
                // Offer a lasting grant only if the user can also revoke it in Apps.
                if Self.canOfferAccess(to: url) { recovery = .app(url) }
                else { message = "Point inside an app window, away from the Dock, menus and system panels." }
            } else if !AXIsProcessTrusted() { recovery = .accessibility }
        } catch {
            armed = false
            message = error.localizedDescription
        }
    }

    func prepareVisual(region: CGRect, finished: @escaping () -> Void) {
        guard let item else { return }
        visualTask?.cancel()
        (preparing, armed) = (true, true)
        visualTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.preparing = false
                    finished()
                }
            }
            do {
                // The cropper verifies the source window, masks protected areas and rechecks access.
                // Ask reviews frozen pixels; native edit and task actions revalidate the live AX node.
                let crop = try await VisualCrop.capture(item: item, rect: region)
                try Task.checkCancellation()
                guard let image = NSImage(data: crop.jpeg) else { throw Refused("Couldn’t preview this selection. Select it again.") }
                self.visual = (crop.jpeg, image)
                self.armed = false
            } catch {
                guard !Task.isCancelled else { return }
                (self.armed, self.item) = (false, nil)
                self.message = (error as? Refused)?.why ?? error.localizedDescription
                if !CGPreflightScreenCaptureAccess() { self.recovery = .screen }
            }
        }
    }

    var sentModelRequest: Bool { pending != nil && sentDraft != nil }

    func searchImage(with destination: ImageDestination, question: String = "") {
        guard pending == nil, let item, let visual else { return }
        guard item.mayShow && CGPreflightScreenCaptureAccess() else { clear(); message = "Access changed. Select the image again."; return }
        (message, recovery, proposal) = ("", nil, nil)
        if destination == .clipboard {
            do { try ImageDestination.copy(jpeg: visual.jpeg); message = "Image copied." }
            catch { imageSearchFailed(error) }
            return
        }
        guard destination != .hansom else { return }
        let id = UUID()
        pending = id
        handoffTask = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                guard let self, self.pending == id, item.mayShow, CGPreflightScreenCaptureAccess() else {
                    throw Refused("Access changed. Select the image again.")
                }
                let result: String
                if destination == .lens {
                    try await LensSearch.open(jpeg: visual.jpeg, from: item.place.pid)
                    result = "Opened Google Lens in your browser."
                } else {
                    result = try await WebImageQuestion.prepare(jpeg: visual.jpeg, question: question, site: destination, from: item.place.pid)
                }
                guard self.pending == id else { return }
                (self.pending, self.message) = (nil, result)
            } catch {
                guard let self, self.pending == id else { return }
                self.pending = nil
                self.imageSearchFailed(error)
            }
        }
    }

    private func imageSearchFailed(_ error: Error) {
        if let url = (error as? Refused)?.app {
            message = "Allow \(url.deletingPathExtension().lastPathComponent) in Settings → Apps to open it."
        } else { message = (error as? Refused)?.why ?? error.localizedDescription }
    }

    private static func canOfferAccess(to url: URL) -> Bool {
        let id = Access.id(url)
        return Access.apps().contains { $0.id == id && !$0.never }
    }

    func recover(settings: Settings, showAI: () -> Void) {
        guard let action = recovery else { return }
        switch action {
        case .app(let url):
            guard Self.canOfferAccess(to: url) else {
                recovery = nil
                message = "That app is no longer available."
                return
            }
            settings.access.set(Access.id(url), true)
            arm()
        case .accessibility:
            clear()
            Setup.open("Accessibility")
        case .screen:
            clear()
            Setup.open("ScreenCapture")
        case .model:
            showAI()
        }
    }

    static func searchURL(terms: String) -> URL? {
        let q = terms.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 160 else { return nil }
        var url = URLComponents()
        (url.scheme, url.host, url.path) = ("https", "www.google.com", "/search")
        url.queryItems = [URLQueryItem(name: "q", value: q)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

    func useInTask(_ text: String, worker: Worker) -> Bool {
        guard mode == .task, let item else { return false }
        do {
            try worker.correct(text, with: item)
            return true
        } catch {
            message = (error as? Refused)?.why ?? error.localizedDescription
            return false
        }
    }

    func submit(_ text: String, worker: Worker) {
        guard pending == nil, !preparing, mode != .task, let item else { return }
        (message, proposal, recovery) = ("", nil, nil)
        do {
            if mode == .ask {
                guard visual != nil else { throw Refused("Select the image again to ask about it.") }
                guard item.mayShow && CGPreflightScreenCaptureAccess() else { throw Refused("Access changed. Select the image again.") }
            } else {
                try item.recheck(ignoringPanel: panelNumber)
                guard !text.isEmpty else { throw Refused(hint + ".") }
            }
            if mode == .search {
                guard let url = Self.searchURL(terms: text) else { throw Refused("Enter up to 160 characters of search terms.") }
                // The URL contains only the query the person sees in the bar.
                let pid = item.place.pid
                let id = UUID()
                pending = id
                DispatchQueue.global(qos: .userInitiated).async {
                    let error: String?
                    do { _ = try Opener.open(url.absoluteString, from: pid); error = nil }
                    catch let problem { error = (problem as? Refused)?.why ?? "Could not open an allowed browser." }
                    DispatchQueue.main.async {
                        guard self.pending == id else { return }
                        (self.pending, self.message) = (nil, error ?? "Opened the search in your browser.")
                    }
                }
                return
            }
            guard mode != .edit || item.editable else { throw Refused("This object has no writable text field.") }
            guard worker.setup.settings.filledIn else {
                recovery = .model
                throw Refused("Connect a model to use this action.")
            }
            try worker.tellSettings()
            let canResearch = mode == .ask && !text.isEmpty && worker.canResearchPoint
            let id = beginRequest(researching: canResearch ? text : nil)
            var request: [String: Any] = ["type": "point", "id": id.uuidString, "mode": mode == .ask ? "ask" : "edit",
                                         "instruction": text.isEmpty ? "What is this?" : text, "object": item.content.payload]
            if mode == .ask, let visual {
                if canResearch { request["can_research"] = true }
                request["image"] = visual.jpeg.base64EncodedString()
                request["object"] = ["role": "image", "label": "", "text": ""]
            }
            worker.harness.send(request)
        } catch { message = (error as? Refused)?.why ?? error.localizedDescription }
    }

    func beginRequest(researching question: String? = nil) -> UUID {
        researchQuestion = question
        let id = UUID()
        (pending, sentDraft, draft) = (id, draft, "")
        return id
    }

    func failed(_ why: String) {
        if draft.isEmpty, let sentDraft { draft = sentDraft }
        (pending, sentDraft, researchQuestion, message) = (nil, nil, nil, why)
    }

    func received(_ m: [String: Any], mayShow: (PointedItem) -> Bool = { $0.mayShow },
                  research: ((String, String, PointedItem) -> Void)? = nil) {
        guard let pending, pending.uuidString == m["id"] as? String else { return }
        guard let item else { return }
        self.pending = nil
        guard mayShow(item) else {
            clear()
            message = "App access changed. Point again in an allowed app."
            return
        }
        if let error = m["problem"] as? String { return failed(error) }
        if let description = m["research"] as? String {
            guard mode == .ask, let question = researchQuestion, let research, !description.isEmpty,
                  CGPreflightScreenCaptureAccess() else { return failed("Couldn’t start the search. Select the image and try again.") }
            if draft.isEmpty { draft = sentDraft ?? question }
            (researchQuestion, sentDraft) = (nil, nil)
            research(question, description, item)
            return
        }
        researchQuestion = nil
        guard let text = m["text"] as? String else { return failed("The model returned no text. Try again.") }
        sentDraft = nil
        if mode == .edit { proposal = text } else { message = text }
    }

    func apply() {
        guard let item, let proposal else { return }
        self.proposal = nil
        do {
            try item.replace(with: proposal, ignoringPanel: panelNumber)
            self.item = nil
            message = item.content.selection ? "Replaced the selected passage." : "Replaced the field text."
        }
        catch { message = (error as? Refused)?.why ?? error.localizedDescription }
    }
}

struct PointedItemRow: View {
    @ObservedObject var pointing: Pointing
    var canChangeTask: Bool
    var clear: () -> Void
    var repick: () -> Void = {}
    var searchImage: (ImageDestination) -> Void = { _ in }
    var recover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if pointing.choosing || pointing.armed {
                HStack {
                    Image(systemName: "scope").foregroundStyle(Color(nsColor: Face.amberColor)).accessibilityHidden(true)
                    Text(pointing.preparing ? "Preparing image…" : pointing.choosing && pointing.item != nil ? "Drag to adjust the selection" : "Drag to draw a rectangle").accessibilityHint("Release to attach the image. Press Escape to cancel.")
                    Spacer(minLength: 4)
                    Button("Cancel", action: clear)
                }
            } else if let item = pointing.item {
                HStack(spacing: 10) {
                    if let visual = pointing.visual {
                        Button(action: repick) {
                            Image(nsImage: visual.preview).resizable().scaledToFit()
                                .frame(maxWidth: 112, maxHeight: 78)
                        }.buttonStyle(.plain).disabled(pointing.pending != nil)
                            .accessibilityLabel("Adjust selection from " + item.appName).help("Adjust the selected area")
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        if pointing.mode == .ask {
                            Menu {
                                Picker("Destination", selection: $pointing.destination) {
                                    ForEach([ImageDestination.hansom] + ImageDestination.chats, id: \.self) { site in
                                        Text(site.rawValue).tag(site)
                                    }
                                }.pickerStyle(.inline)
                                Divider()
                                Button("Search with Google Lens") { searchImage(.lens) }
                                Button("Copy Image") { searchImage(.clipboard) }
                            } label: {
                                Text(pointing.destination.rawValue)
                            }.fixedSize().disabled(pointing.visual == nil || pointing.pending != nil)
                                .accessibilityLabel("Destination, " + pointing.destination.rawValue)
                                .help("Choose where to send the image and question")
                            if pointing.destination.chatURL != nil {
                                Text("Replaces your clipboard with this image").font(.caption).foregroundStyle(.secondary)
                            }
                        } else { Text(pointing.mode.rawValue).fontWeight(.semibold) }
                    }
                    Spacer(minLength: 0)
                    let nativeActions = pointing.rectangle?.contains(item.place.objectFrame) == true &&
                        (item.editable || !item.content.suggestedTerms.isEmpty || canChangeTask && item.content.role != "AXRegion")
                    if nativeActions || pointing.mode != .ask {
                        Menu {
                            if pointing.mode != .ask { Button("Ask about image") { pointing.mode = .ask } }
                            if nativeActions {
                                if item.editable { Button("Edit text…") { pointing.mode = .edit } }
                                if !item.content.suggestedTerms.isEmpty { Button("Search for text…") { pointing.mode = .search } }
                                if canChangeTask && item.content.role != "AXRegion" { Button("Use in paused task…") { pointing.mode = .task } }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(pointing.pending != nil)
                            .accessibilityLabel("Selection options").help("Selection options")
                    }
                    Button(action: clear) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                        .accessibilityLabel("Remove selection").help("Remove selection")
                }
                if pointing.mode == .edit || pointing.mode == .task && item.content.selection, !item.content.text.isEmpty {
                    let scope = item.content.selection ? "Selected text" : "Item text"
                    let preview = pointing.mode == .task ? String(item.content.text.prefix(80)) : item.content.text
                    if pointing.mode == .edit || preview.count <= 120 {
                        if pointing.mode == .edit { Text("Original").font(.caption).foregroundStyle(.secondary) }
                        excerpt(preview)
                    } else {
                        DisclosureGroup(item.content.complete ? scope : "\(scope) · first 4,096 characters") { excerpt(preview) }
                    }
                }
            }
            if pointing.pending != nil {
                ProgressView("Working on the selection…").controlSize(.small)
            }
            if let proposed = pointing.proposal, pointing.mode == .edit {
                Text("Replacement").font(.caption).foregroundStyle(.secondary)
                excerpt(proposed)
                Button("Replace", action: pointing.apply).buttonStyle(.bordered)
                    .accessibilityLabel(pointing.item?.content.selection == true ? "Replace selected passage" : "Replace field text")
            }
            if !pointing.message.isEmpty {
                excerpt(pointing.message)
                if let action = pointing.recovery {
                    Button(action.label, action: recover).buttonStyle(.bordered)
                } else if !pointing.active { Button("Dismiss", action: clear) }
            }
        }.padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
        .font(.callout).buttonStyle(.borderless)
    }

    private func excerpt(_ text: String) -> some View {
        Fits(most: 110) {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
