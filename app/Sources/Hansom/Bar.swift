import Combine
import SwiftUI

/// The bar at the top of the screen: a field to type in and one block under
/// it. During a task it is a small pill, also when that is paused, and the
/// field only comes when the user wants to say something. Closed, the next task
/// is a new one; what was typed stays, and earlier ones are under Recent.
/// It never brings Hansom to the front.
class Bar: NSPanel, NSWindowDelegate {
    final class Model: ObservableObject {
        @Published var text = ""
        var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        /// The user opened the field during a task.
        @Published var opened = false
        /// The talk key is down.
        @Published var held = false
        /// How often the bar has come up: each time the face jumps in.
        @Published var calls = 0
        /// The answer was copied just now.
        @Published var copied = false
        /// The answer was marked bad just now: what was wrong with it?
        @Published var asksWhy = false
        /// The user looks at what is under the answer: it is a pill now.
        @Published var folded = false
        /// At the left or right edge of the screen: a narrow column there, and its pill stands upright.
        @Published var side = false
        /// There are tasks to open again.
        @Published var recent = false
        /// Those, while the list is open.
        @Published var earlier: [Session] = []
        /// The one the pointer is on, and the one whose cross was clicked: "Delete" is there now, and that counts.
        @Published var over: UUID?
        @Published var sure: UUID?
        /// There is a new version.
        @Published var update = false
        /// The pointer is on the line that says how long it took.
        @Published var points = false
    }

    /// Around a round button of 24 that is 14 from the edge; so one line is a capsule.
    static let corner = 26.0

    let model = Model(), voice: Voice, settings: (SettingsView.Page?) -> Void
    private let worker: Worker
    private var host: NSView!
    private var was = Worker.Phase.idle
    private var watching: Set<AnyCancellable> = []
    /// When it lost the keyboard: a click on the bow tie does that before it counts.
    private(set) var leftAt = Date.distantPast
    /// What was asked last, until it is answered.
    private var sent = ""
    private var clicks: Any?
    /// Opens the window with what every task took, at that one.
    var usage: (Usage.Task?) -> Void = { _ in }
    /// What a task took, while the pointer is on its line. It takes no clicks and no keyboard.
    private lazy var card: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        (p.level, p.isOpaque, p.backgroundColor, p.hasShadow, p.ignoresMouseEvents, p.isReleasedWhenClosed) = (.popUpMenu, false, .clear, true, true, false)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }()
    /// The app a task starts in.
    var front: () -> NSRunningApplication? = { nil }

    init(worker: Worker, voice: Voice, settings: @escaping (SettingsView.Page?) -> Void) {
        (self.worker, self.voice, self.settings) = (worker, voice, settings)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        host = Host(rootView: BarView(worker: worker, voice: voice, model: model, bar: self).frame(maxHeight: .infinity, alignment: .top).background(Color(nsColor: .windowBackgroundColor).opacity(0.65)))
        let back = NSVisualEffectView()  // under a layer of its own colour: over a dark window a light bar would be gray
        (back.material, back.blendingMode, back.state, back.wantsLayer) = (.popover, .behindWindow, .active, true)
        back.layer?.masksToBounds = true
        host.autoresizingMask = [.width, .height]
        back.addSubview(host)
        contentView = back
        level = .statusBar
        (isOpaque, backgroundColor, hasShadow) = (false, .clear, true)
        (isReleasedWhenClosed, hidesOnDeactivate, becomesKeyOnlyIfNeeded) = (false, false, true)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        delegate = self
        model.side = abs(offset.x) == Self.edge
        Hands.clickThrough.insert(windowNumber)
        worker.overBar = { [weak self] in self.map { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) } ?? false }
        // While it works, the pill lets Hansom's own clicks through and takes the user's.
        worker.pointed = { [weak self] byUser in
            guard let self, self.worker.phase == .working else { return }
            let mine = byUser && self.worker.overBar()
            if self.ignoresMouseEvents == mine { self.ignoresMouseEvents = !mine }
        }
        worker.overStop = { [weak self] in self.map { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) && ($0.model.side ? NSEvent.mouseLocation.y < $0.frame.minY + 38 : NSEvent.mouseLocation.x > $0.frame.maxX - 60) } ?? false }
        worker.ended = { [weak self] in self?.giveBack() }
        voice.$listening.sink { [weak self] in if let self, $0 { (starts, typed) = (false, []) } }.store(in: &watching)  // a Return is for one recording only
        // A click in another app; the keyboard may be there already.
        clicks = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.fold() }
        voice.full = { [weak self] in self?.heard(start: false) }
        worker.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.changed() }.store(in: &watching)
        voice.objectWillChange.merge(with: model.objectWillChange).receive(on: DispatchQueue.main)
            .sink { [weak self] in if let self, isVisible { changed() } }.store(in: &watching)
    }

    /// While it works, posted keys and clicks are for the app under it.
    override var canBecomeKey: Bool { worker.phase != .working }

    func show() {
        // Hidden for long, it starts afresh; the answer is still under Recent.
        if !isVisible, finished, Date().timeIntervalSince(hiddenAt) > 600 { (sent, _) = ("", finish()) }
        (model.opened, model.folded) = (true, false)
        if !isVisible { (model.calls, model.recent) = (model.calls + 1, !worker.recent(1).isEmpty) }
        place(on: .withPointer)
        orderFrontRegardless()
    }

    /// With the keyboard in the field.
    func open() {
        show()
        makeKey()
        typeHere()
    }

    /// The user wants to say something about the task under way.
    func change() {
        worker.pause(moved: false)
        open()
    }

    /// What the user types into now.
    private var editor: Field.Words? { firstResponder as? Field.Words }

    func typeHere() {
        host.layoutSubtreeIfNeeded()
        guard editor == nil else { return }
        func field(_ v: NSView) -> Field.Words? { v as? Field.Words ?? v.subviews.lazy.compactMap(field).first }
        makeFirstResponder(field(host))
        editor?.moveToEndOfDocument(nil)
    }

    func new() {
        voice.cancel()
        finish()
        (model.text, sent) = ("", "")
        open()
    }

    /// Only under an empty field.
    var lists: Bool { worker.phase == .idle && !voice.listening && model.words.isEmpty && !model.earlier.isEmpty }

    private var hiddenAt = Date()
    private var finished: Bool { !worker.busy && worker.phase != .idle }

    /// The user goes on with something else: an answer becomes a pill, so that they see what is under it.
    private func fold() {
        guard finished, isVisible, !model.folded else { return }
        if case .stopped = worker.phase, worker.earlier == nil { return leave() }
        model.folded = true
        point(at: nil)
    }

    /// Esc, Command-W and the x: the next task is new.
    func leaveForGood() {
        leave()
        if finished { finish() }
    }

    private func finish() {
        worker.forget()
        model.recent = !worker.recent(1).isEmpty
    }

    /// An earlier one: it goes on from there. What never got an answer is in the field again.
    func open(_ session: Session) {
        guard !worker.busy else { return }
        if !worker.show(session) { finish() }
        if session.tasks.last!.end != .finished, model.words.isEmpty { model.text = session.tasks.last!.title }
        (hiddenAt, model.asksWhy) = (Date(), false)
        list(false)
        open()
    }

    /// What was asked before, for the menu of the bow tie.
    func recentMenu() -> NSMenu {
        let menu = NSMenu(title: "Recent")
        var day = ""
        for session in worker.recent(12) {
            if session.day != day { menu.addItem(.sectionHeader(title: session.day)) }
            day = session.day
            let item = Item(title: session.title, action: #selector(Item.run), keyEquivalent: "")
            (item.target, item.act) = (item, { [weak self] in self?.open(session) })
            menu.addItem(item)
        }
        return menu
    }

    private final class Item: NSMenuItem {
        var act: () -> Void = {}
        @objc func run() { act() }
    }

    /// Its logs too, once the user is sure. The second half of a double-click is no yes.
    func delete(_ session: Session) {
        guard model.sure == session.id else { return (model.sure, askedAt) = (session.id, now()) }
        guard now() > askedAt + 0.25 else { return }
        if worker.delete(session) { sent = "" }
        list(true)
        model.recent = !model.earlier.isEmpty
    }
    private var askedAt = 0.0

    /// The list under the empty field.
    func list(_ on: Bool) { (model.earlier, model.over, model.sure) = (on ? worker.recent(12) : [], nil, nil) }

    /// The shortcut and the bow tie: what was asked and answered is there again next time.
    func leave() {
        switch worker.phase {
        case .asking, .working: break
        case .paused:  // a pill again, and the keyboard is the app's; a second Esc stops the task
            orderOut(nil)
            orderFrontRegardless()
            model.opened = false
        default:
            hiddenAt = Date()
            orderOut(nil)
        }
    }

    override func performClose(_ sender: Any?) { leaveForGood() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(performClose) || super.validateMenuItem(item) }

    /// The whole answer, as plain text.
    func copy(_ answer: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Answer.plain(answer), forType: .string)
        model.copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [model] in model.copied = false }
    }

    /// `line`: where it is on the screen.
    func point(at line: CGRect?) {
        model.points = line != nil
        guard let line else { return card.orderOut(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, model.points, isVisible, let task = worker.task, let screen else { return }
            let view = NSHostingView(rootView: Facts(task: task).padding(13).frame(width: 260).background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor))))
            let size = view.fittingSize, under = line.minY - 6 - size.height
            card.contentView = view
            card.setFrame(NSRect(x: line.minX - 13, y: under > screen.visibleFrame.minY ? under : line.maxY + 6, width: size.width, height: size.height), display: true)
            card.invalidateShadow()
            card.orderFrontRegardless()
        }
    }

    func send() {
        let text = model.words
        if text.isEmpty { return worker.goOn() }
        guard let app = front() else { return }
        (model.text, sent) = ("", worker.busy && !sent.isEmpty ? sent + "\n" + text : text)
        worker.ask(text, in: app)
    }

    /// The app that was missing is on now, and the request goes on.
    func allow(_ missing: URL, from front: NSRunningApplication) {
        if model.text == sent { model.text = "" }
        worker.allow(missing, from: front)
    }

    /// A request that never got going is in the field again, unless something else is there.
    private func giveBack() {
        if case .answer = worker.phase { sent = "" }
        if worker.began { sent = "" }
        if worker.agent == nil, model.words.isEmpty { model.text = sent }
    }

    // MARK: speaking

    /// Return came while the last words were still being read.
    private var starts = false
    /// What was typed meanwhile, for the field.
    private var typed: [NSEvent] = []
    /// What was heard last: until it is edited, the bar keeps the height it had.
    private var said = ""

    /// What was heard goes after what was typed; `start`: and it starts at once.
    func heard(start: Bool) {
        starts = start || starts
        Task { @MainActor in
            guard let words = await voice.finish() else { return }  // called off meanwhile, or by the other call
            let start = starts
            starts = false
            let keys = typed
            (model.text, typed) = (with(words), [])
            said = model.text
            if start, !words.isEmpty, keys.isEmpty { return send() }  // with something typed since, the user sees it first
            guard isKeyWindow else { return }
            open()
            // The field can get the words a moment later: a letter before that would replace them.
            for _ in 0..<50 where editor?.string != model.text { try? await Task.sleep(for: .milliseconds(10)) }
            guard isKeyWindow else { return }
            editor?.moveToEndOfDocument(nil)
            for key in keys { sendEvent(key) }
        }
    }

    /// What was typed, then what was said.
    func with(_ words: String) -> String { [model.text, words].filter { !$0.isEmpty }.joined(separator: " ") }

    /// With the keyboard: Return and Esc are for the bar then.
    func listen() {
        makeKey()
        voice.listen()
    }

    /// The user went elsewhere: what was said stays, and nothing starts.
    private func keepSpoken() {
        if voice.listening { heard(start: false) }
        (starts, typed) = (false, [])
    }

    override func orderOut(_ sender: Any?) {
        keepSpoken()
        if voice.problem != nil { voice.problem = nil }
        point(at: nil)
        if !model.earlier.isEmpty { list(false) }
        super.orderOut(sender)
    }

    private func changed() {
        let before = was, shownOn = isVisible ? screen : nil
        was = worker.phase
        if was != before {
            said = ""
            (model.asksWhy, model.folded) = (false, false)
            point(at: nil)
        }
        if was == .working, before != .working {
            let mine = worker.overBar()  // the second half of a double-click is for the bar, not for what is under it
            // Off the screen for a moment: that gives the keyboard back to the app.
            if isKeyWindow { orderOut(nil) }
            (ignoresMouseEvents, model.opened) = (!mine, false)
            if worker.agent != nil { sent = "" }
        } else if was != .working, before == .working {
            ignoresMouseEvents = false
        }
        guard isVisible || was != .idle && was != before else { return }
        if worker.agent != nil, !worker.busy, before != was { return orderOut(nil) }  // the answer is for the agent
        place(on: shownOn ?? .withPointer)
        if !isVisible { orderFrontRegardless() }
        if isKeyWindow, firstResponder === self { typeHere() }  // a pill has no field
        editor.map { $0.scrollRangeToVisible($0.selectedRange()) }  // pasted while the field was lower
    }

    // MARK: its place

    /// Its middle (at a side: `edge`), and its top or bottom, whichever is nearer (below zero: the top), from those of the free part of the screen.
    private var offset: NSPoint {
        get { NSPointFromString(UserDefaults.standard.string(forKey: "barPlace") ?? "{0, -8}") }
        set { UserDefaults.standard.set(NSStringFromPoint(newValue), forKey: "barPlace") }
    }

    /// Farther than any screen is wide, so it always ends at that side.
    private static let edge = 100_000.0
    /// The user has it in hand; let go, it glides to its place.
    private var held = false, glides = false

    /// An answer longer than this scrolls.
    private(set) var tallest: CGFloat = 600

    private func place(on screen: NSScreen) {
        if held { return follow() }
        let free = screen.visibleFrame, most = free.insetBy(dx: 8, dy: 8)
        tallest = free.height * 0.6
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        // The words so far can lose a line again, and so can the last ones.
        if isVisible, frame.width == size.width, voice.listening ? !voice.heard.isEmpty : !said.isEmpty && model.text == said { size.height = max(size.height, frame.height) }
        let x = min(max(free.midX + offset.x - size.width / 2, most.minX), most.maxX - size.width)
        let y = min(max(offset.y > 0 ? free.minY + offset.y : free.maxY + offset.y - size.height, most.minY), most.maxY - size.height)
        let to = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        let glide = glides && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        glides = false
        put(to, glide)
    }

    private func put(_ to: NSRect, _ glide: Bool = false) {
        guard to != frame else { return }  // drawing the glass again would flicker
        if to.size != frame.size {
            let r = min(Self.corner, to.height / 2, to.width / 2)
            contentView?.layer?.cornerRadius = r  // what is in it
            (contentView as? NSVisualEffectView)?.maskImage = Self.shape(r)  // the glass: without this its square corners show, bright in the shadow
        }
        setFrame(to, display: true, animate: glide)
        invalidateShadow()
    }

    private static func shape(_ r: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) {
            NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill()
            return true
        }
        (image.capInsets, image.resizingMode) = (NSEdgeInsets(top: r, left: r, bottom: r, right: r), .stretch)
        return image
    }

    override func animationResizeTime(_ to: NSRect) -> TimeInterval { 0.16 }

    /// Where the pointer is.
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }

    private struct Grip {
        /// Where the pointer is, how far across it was pressed, and how far under its top.
        var at: NSPoint, across: Double, under: Double
        /// In the empty field: the click there waits, as a field would follow the pointer itself.
        let field: Bool
        let start: NSPoint, screen: NSScreen
        /// With the pointer beyond these it is at that side.
        let left: Double, right: Double
    }
    private var grip: Grip?

    /// It can be dragged by all of it but a text, which is there to be selected.
    private func mouse(_ e: NSEvent) {
        if e.type == .leftMouseDown {
            let hit = contentView?.hitTest(e.locationInWindow), text = (hit as? NSText)?.string
            (held, grip) = (false, hit is NSScroller || text?.isEmpty == false ? nil : gripped(at: pointer(), field: text != nil))
            if grip?.field != true { super.sendEvent(e) }
            return
        }
        guard let grip else { return super.sendEvent(e) }
        if e.type == .leftMouseDragged {
            let at = pointer()
            self.grip?.at = at
            if !held, hypot(at.x - grip.start.x, at.y - grip.start.y) > 3 {
                held = true
                point(at: nil)
                // Let go far away: what was pressed does nothing.
                if !grip.field, let off = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -9999, y: -9999), modifierFlags: [], timestamp: e.timestamp, windowNumber: windowNumber, context: nil, eventNumber: e.eventNumber, clickCount: 1, pressure: 0) { super.sendEvent(off) }
            }
            if held { follow() }
            return
        }
        if held { return letGo() }
        self.grip = nil
        guard grip.field else { return super.sendEvent(e) }
        makeKey()
        typeHere()
    }

    private func gripped(at p: NSPoint, field: Bool) -> Grip {
        let screen = screen ?? .withPointer, free = screen.visibleFrame, side = model.side ? offset.x : 0
        // It gets there when its edge does; from there, it is pulled off by a little.
        let left = side < 0 ? p.x + 40 : side > 0 ? free.minX + 60 : p.x - (frame.minX - free.minX - 24)
        let right = side > 0 ? p.x - 40 : side < 0 ? free.maxX - 60 : p.x + (free.maxX - 24 - frame.maxX)
        return Grip(at: p, across: (p.x - frame.minX) / frame.width, under: frame.maxY - p.y, field: field, start: p, screen: screen, left: left, right: right)
    }

    /// The side it is held at, below zero the left one.
    private func side(_ g: Grip) -> (Double, free: NSRect) {
        let screen = NSScreen.screens.first { NSMouseInRect(g.at, $0.frame, false) } ?? g.screen, free = screen.visibleFrame
        let (left, right) = screen == g.screen ? (g.left, g.right) : (free.minX + 60, free.maxX - 60)
        return (g.at.x >= right ? Self.edge : g.at.x <= left ? -Self.edge : 0, free)
    }

    /// In the hand of the user: at a side it clings to that, and has its form for there at once.
    private func follow() {
        guard let grip else { return }
        let (side, free) = side(grip)
        if model.side != (side != 0) { model.side = side != 0 }  // its new size comes with the next layout, and that comes here
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize, x = side > 0 ? free.maxX - 8 - size.width : side < 0 ? free.minX + 8 : grip.at.x - grip.across * size.width
        put(NSRect(x: x.rounded(), y: (grip.at.y + min(grip.under, size.height - 8) - size.height).rounded(), width: size.width, height: size.height))
    }

    /// Where it is let go, it stays.
    private func letGo() {
        guard let grip else { return }
        let (side, free) = side(grip)
        (held, self.grip) = (false, nil)
        guard isVisible else { return }
        offset = NSPoint(x: side != 0 ? side : frame.midX - free.midX, y: free.maxY - frame.maxY < frame.minY - free.minY ? min(frame.maxY - free.maxY, 0) : max(frame.minY - free.minY, 1))
        glides = true
        model.side = side != 0  // and that places it
    }

    /// An empty bar goes away when the user goes elsewhere, or is a pill again; what they typed or said is kept.
    func windowDidResignKey(_ n: Notification) {
        leftAt = Date()
        keepSpoken()
        if case .paused = worker.phase, model.text.isEmpty, !voice.listening { model.opened = false }
        if worker.phase == .idle, isVisible { orderOut(nil) }
        fold()
    }

    override func sendEvent(_ e: NSEvent) {
        // What Hansom posts itself never answers its own question.
        if [.keyDown, .leftMouseDown, .leftMouseUp].contains(e.type), e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.tag { return }
        // The second click on Stop is not for the New Task that has come there.
        if e.type == .leftMouseDown, e.clickCount > 1, now() < worker.endedAt + 0.5 { return }
        if [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(e.type) { return mouse(e) }
        guard e.type == .keyDown else { return super.sendEvent(e) }
        let enter = [36, 76].contains(e.keyCode), more = enter && !e.modifierFlags.isDisjoint(with: [.shift, .option])
        if voice.listening {
            if e.keyCode == 53 { voice.cancel() } else if enter, !more, typed.isEmpty { heard(start: true) } else if model.held {
                voice.cancel()  // a slow ⌥2 in the text of the bar
                model.text += e.characters ?? ""
            } else {  // to edit the words
                typed.append(e)
                heard(start: false)
            }
        } else if more, let editor, !editor.hasMarkedText() { editor.insertNewlineIgnoringFieldEditor(nil) } else if e.keyCode == 53 {
            if lists { return list(false) }
            leaveForGood()  // of a question or a task, the worker sees every Esc
        } else { super.sendEvent(e) }
    }

    private final class Host<V: View>: NSHostingView<V> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

extension NSScreen {
    static var withPointer: NSScreen { screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main ?? screens[0] }
}

struct BarView: View {
    @ObservedObject var worker: Worker
    @ObservedObject var voice: Voice
    @ObservedObject var model: Bar.Model
    unowned let bar: Bar

    var body: some View {
        switch worker.phase {
        case .working: pill
        case .paused(let goesOn) where !model.opened: paused(goesOn)
        case .answer where model.folded, .problem where model.folded, .stopped where model.folded: folded
        default: full
        }
    }

    @ViewBuilder private var pill: some View {
        // The worker takes the click on Stop.
        if model.side {
            upright(112) {
                Face(mood: .working, size: 22)
                Spacer(minLength: 0)
                time
                Spacer(minLength: 0)
                disc("stop.fill").accessibilityLabel("Stop").accessibilityAddTraits(.isButton).accessibilityAction(.default, worker.stop)
            }.help(worker.doing)
        } else {
            small {
                Face(mood: .working, size: 22)
                Text(worker.doing).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                time.frame(minWidth: 26, alignment: .trailing)
                Text("Stop").modifier(Filled.Look(quiet: true)).accessibilityAddTraits(.isButton).accessibilityAction(.default, worker.stop)
            }
        }
    }

    private var time: some View {
        TimelineView(.periodic(from: worker.started, by: 1)) { t in
            Text(Duration.seconds(max(0, Int(t.date.timeIntervalSince(worker.started) + 0.1))).formatted(.time(pattern: .minuteSecond))).font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.hint)
        }
    }

    /// A click anywhere but on the x brings the answer back.
    @ViewBuilder private var folded: some View {
        let face = Face(mood: .waiting, size: 22)  // a glad one jumps, out of the pill
        if model.side {
            upright(71) {
                Button(action: bar.open) { face.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).contentShape(Rectangle()) }.buttonStyle(.plain).help(line).accessibilityLabel(line)
                icon("xmark", "Close", bar.leaveForGood)
            }
        } else {
            small {
                Button(action: bar.open) {
                    HStack(spacing: 8) {
                        face
                        Text(line).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                icon("xmark", "Close", bar.leaveForGood)
            }
        }
    }

    /// The first line of the answer.
    private var line: String {
        let all: String = switch worker.phase {
        case .answer(let text), .problem(let text, _): text
        default: worker.earlier ?? ""
        }
        return Answer.plain(all).split(separator: "\n").first.map(String.init) ?? ""
    }

    @ViewBuilder private func paused(_ goesOn: Int?) -> some View {
        let says = goesOn.map { "Continues in \($0) s" } ?? "Paused"
        if model.side {
            upright(112) {
                Button(action: bar.change) { Face(mood: .paused, size: 22) }.buttonStyle(.plain).help("Change…").accessibilityLabel("Change…")
                Spacer(minLength: 0)
                Button(action: worker.goOn) { disc("play.fill", quiet: false) }.buttonStyle(.plain).help(says).accessibilityLabel("Continue")
                Spacer(minLength: 0)
                Button(action: worker.stop) { disc("stop.fill") }.buttonStyle(.plain).help("Stop").accessibilityLabel("Stop")
            }
        } else {
            small {
                Face(mood: .paused, size: 22)
                Text(says).font(.system(size: 13, weight: .medium).monospacedDigit()).lineLimit(1)
                Spacer(minLength: 0)
                Button("Change…", action: bar.change).buttonStyle(Filled(quiet: true))
                Button("Continue", action: worker.goOn).buttonStyle(Filled())
                Button("Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
            }
        }
    }

    /// The pill at the side of the screen, of one height while a task runs, so that Stop stays where it is.
    private func upright(_ height: Double, @ViewBuilder _ parts: () -> some View) -> some View {
        VStack(spacing: 0, content: parts).padding(.top, 11).padding(.bottom, 8).frame(width: 44, height: height)
    }

    private func disc(_ sign: String, quiet: Bool = true) -> some View {
        Image(systemName: sign).font(.system(size: 11)).foregroundStyle(quiet ? Color.primary : .grey(1, dark: 0.11)).frame(width: 28, height: 28)
            .background(Circle().fill(quiet ? Color.primary.opacity(0.1) : .grey(0.11, dark: 1))).contentShape(Circle())
    }

    /// Always as wide, so that Stop stays under the pointer when a touched mouse pauses it.
    private func small(@ViewBuilder _ parts: () -> some View) -> some View {
        HStack(spacing: 8, content: parts).padding(.leading, 12).padding(.trailing, 4).frame(width: 430, height: 32)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            if replies {  // read first, then the field to answer in
                // Between the face and the x, or under them; one view, so an answer that was scrolled stays where it is.
                VStack(alignment: .leading, spacing: 10) { block; turnedOff }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(model.side ? EdgeInsets(top: 34, leading: 0, bottom: 0, trailing: 0) : EdgeInsets(top: 0, leading: indent, bottom: 0, trailing: 28))
                    .overlay(alignment: .topLeading) { face }.overlay(alignment: .topTrailing) { icon("xmark", "Close", bar.leaveForGood).padding(.trailing, -6) }
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.leading, -18).padding(.trailing, -14).padding(.vertical, 2)
            }
            if !decides {
                Beside(low: true) {
                    HStack(alignment: .top, spacing: 10) {
                        if !replies { face }
                        if voice.listening { words } else {
                            Field(text: $model.text, hint: hint, most: Self.lines, send: bar.send)
                                .background(alignment: .leading) { if model.text.isEmpty { Text(hint).font(.system(size: 18)).foregroundStyle(Color.hint).fixedSize().accessibilityHidden(true) } }.padding(.vertical, 1)
                        }
                    }
                    HStack(spacing: 2) {
                        // The same while it listens: only the words and the ripples tell.
                        if voice.listening { icon("mic", "Stop Listening") { bar.heard(start: false) } } else if voice.model == .ready { icon("mic", "Speak", bar.listen) } else if worker.phase == .idle, !sends {
                            icon("mic", "Set Up Voice…") { bar.settings(.voice) }
                        }
                        if sends { Button("Send") { voice.listening ? bar.heard(start: true) : bar.send() }.buttonStyle(Filled()).padding(.leading, 4) } else if finished { Button("New Task", action: bar.new).buttonStyle(Filled(quiet: true)).padding(.horizontal, 4) }
                        if worker.phase == .idle, !sends {
                            if model.update { Button("Update") { NSApp.sendAction(#selector(App.showUpdates), to: NSApp.delegate, from: nil) }.buttonStyle(Filled(small: true)).padding(.horizontal, 4) }
                            if model.recent { icon("clock.arrow.circlepath", "Recent", { bar.list(model.earlier.isEmpty) }) }
                            icon("gearshape", "Settings") { bar.settings(nil) }
                        }
                        if finished, !replies { icon("xmark", "Close", bar.leaveForGood) }
                    }.padding(.trailing, finished || !sends ? -6 : 0)
                }.padding(.leading, replies ? indent : 0)
            }
            if let problem = voice.problem {
                row(sign: "mic.slash.fill", problem) {
                    solve(voice.fix)
                }
            }
            if !replies { block; turnedOff }
            if bar.lists { earlier }
        }
        .padding(.vertical, 14).padding(.leading, 18).padding(.trailing, 14).frame(width: model.side ? 340 : 600)
    }

    private var earlier: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.leading, -8).padding(.trailing, -4).padding(.bottom, 4)
            ForEach(Array(model.earlier.enumerated()), id: \.element.id) { i, session in
                if i == 0 || model.earlier[i - 1].day != session.day { Text(session.day).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.hint).padding(.top, 6).padding(.bottom, 2) }
                HStack(spacing: 4) {
                    Button { bar.open(session) } label: {
                        Text(session.line).font(.system(size: 13)).lineLimit(1).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if model.sure == session.id { Button("Delete") { bar.delete(session) }.buttonStyle(Filled(small: true, red: true)) } else { icon("xmark", "Delete “\(session.title)”") { bar.delete(session) } }
                }
                .padding(.leading, 8).padding(.trailing, 4).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(model.over == session.id ? 0.07 : 0))).padding(.leading, -8).padding(.trailing, -4)
                .onHover { on in
                    if on { model.over = session.id } else if model.over == session.id { model.over = nil }
                    if !on, model.sure == session.id { model.sure = nil }
                }
            }
        }
    }

    /// What is under an answer begins where that does: beside the face, or under it.
    private var indent: Double { model.side ? 0 : 34 }

    private var face: some View { Face(mood: mood, calls: model.calls, hears: voice.hears, level: voice.level) }

    /// There is something to read before the next words.
    private var replies: Bool {
        switch worker.phase {
        case .answer, .problem: true
        case .stopped: worker.earlier != nil
        default: false
        }
    }

    @ViewBuilder private var turnedOff: some View {
        if finished, let app = worker.wants, let front = bar.front() {
            off(app) { bar.allow(app, from: front) }
        }
    }

    /// While the user speaks, where they would type.
    private var words: some View {
        let all = bar.with(voice.heard)
        return Fits(most: Self.lines, end: true) {
            Text(all.isEmpty ? "Listening…" : all).font(.system(size: 18)).foregroundStyle(all.isEmpty ? Color.hint : Color(nsColor: .textColor))
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(idealWidth: Field.ideal).offset(y: -0.5).padding(.vertical, 1).contentShape(Rectangle()).onTapGesture {
            bar.makeKey()
            bar.heard(start: false)
        }.accessibilityHint("Press Return to send, or click to edit.")
    }

    /// Eight, as high as in the field.
    private static let lines = 8 * NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 18))

    /// Only the question, or a typed "no" would be a new task.
    private var decides: Bool { if case .asking = worker.phase { !voice.listening && (model.text.isEmpty || !model.opened) } else { false } }

    /// Something is typed, and there is no row with a Send of its own.
    private var sends: Bool { !isPaused && !(model.words + voice.heard).isEmpty }
    private var isPaused: Bool { if case .paused = worker.phase { true } else { false } }

    private var finished: Bool { !worker.busy && worker.phase != .idle }

    private var mood: Face.Mood {
        switch worker.phase {
        case .answer: .done
        case .paused: voice.listening ? .waiting : .paused
        case .problem: .sorry
        default: .waiting
        }
    }

    private var hint: String {
        switch worker.phase {
        case .idle: return "Where to?"
        case .answer: return worker.goesOn ? "Ask a follow-up" : "Where to?"
        case .problem: return "Ask again, or something else"
        case .stopped: return "Stopped. What next?"
        default: return "Add or change something"
        }
    }

    @ViewBuilder private var block: some View {
        switch worker.phase {
        case .idle, .working: EmptyView()
        case .stopped: if let earlier = worker.earlier { answer(earlier) }
        case .paused:
            row("Paused") {
                Button(model.words.isEmpty && !voice.listening ? "Continue" : "Send") { voice.listening ? bar.heard(start: true) : bar.send() }.buttonStyle(Filled())
                Button("Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
            }
        case .asking(let words):
            asks(words) {
                Button("No") { worker.answer(false) }.buttonStyle(Filled(quiet: true))
                Button("Yes") { worker.answer(true) }.buttonStyle(Filled(quiet: true))  // never the one to press without reading
            }
        case .answer(let text):
            answer(text)
        case .problem(let text, let fix):
            row(text) {
                if worker.earlier != nil { Button("Last Answer", action: worker.showLast).buttonStyle(Filled(quiet: true)) }
                solve(fix)
            }
        }
    }

    private func answer(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Answer(text: text, most: bar.tallest)
            Group {
                if case .answer = worker.phase, model.asksWhy {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) { Text("What went wrong?").fixedSize().padding(.trailing, 8); whys; Spacer(minLength: 0); signs(text) }
                        whys
                    }
                } else {
                    HStack(spacing: 0) {
                        if case .answer = worker.phase, let task = worker.task { took(task) }
                        Spacer(minLength: 0)
                        signs(text)
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(Color.hint).frame(height: 24).padding(.trailing, -6)
        }.padding(.top, model.side ? 0 : 4)
    }

    private var whys: some View {
        HStack(spacing: 5) {
            ForEach(["Wrong answer", "Not finished", "Too slow"], id: \.self) { why in
                Button(why) {
                    worker.vote(false, why: why)
                    model.asksWhy = false
                }.buttonStyle(Filled(quiet: true, small: true))
            }
        }
    }

    @ViewBuilder private func signs(_ text: String) -> some View {
        Button { bar.copy(text) } label: {
            Image(systemName: model.copied ? "checkmark" : "doc.on.doc").font(.system(size: 12)).frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Copy Answer").accessibilityLabel(model.copied ? "Copied" : "Copy Answer")
        if case .answer = worker.phase, let task = worker.task, task.log != nil {
            Votes(good: task.good) { good in
                worker.vote(good)
                model.asksWhy = good == false
            }
        }
    }

    /// Point at it for the details, click it for all tasks.
    private func took(_ task: Usage.Task) -> some View {
        Button { bar.usage(task) } label: {
            HStack(spacing: 4) {
                Text("Done in \(Usage.time(task.took))").monospacedDigit()
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            }.foregroundStyle(model.points ? Color.primary : .hint).frame(height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Opens Usage.")
            .background(Pointed { bar.point(at: $0) })
    }

    @ViewBuilder private func solve(_ fix: Worker.Fix?) -> some View {
        switch fix {
        case .page(let page): Button("Settings…") { bar.settings(page) }.buttonStyle(Filled())
        case .allow(let what): Button("Allow…") { worker.setup.allowed ? Setup.open(what) : bar.settings(nil) }.buttonStyle(Filled())  // while one is missing, Hansom's own window leads there
        case nil: EmptyView()
        }
    }

    /// The face says it in a bubble; the first line is the question, the others what it is about.
    private func asks(_ words: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        let parts = words.split(separator: "\n", maxSplits: 1).map(String.init)
        let said = Text(parts.first ?? "").fontWeight(.semibold) + Text(parts.dropFirst().map { "\n" + $0 }.joined())
        return Beside(gap: 16) {
            HStack(alignment: .top, spacing: 16) {
                Face(mood: .asking, size: 34)
                Fits(most: bar.tallest) { said.font(.system(size: 16)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    .padding(.horizontal, 14).padding(.vertical, 9).background {
                        ZStack(alignment: .leading) {
                            Rectangle().frame(width: 11, height: 11).rotationEffect(.degrees(45)).offset(x: -4).frame(maxHeight: 34).frame(maxHeight: .infinity, alignment: .top)
                            RoundedRectangle(cornerRadius: 14)
                        }.foregroundStyle(Self.bubble)
                    }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8, content: buttons)
        }
    }

    /// One solid grey, or the tail would show through.
    private static let bubble = Color.grey(0.92, dark: 0.23)

    private func off(_ app: URL, _ turnOn: @escaping () -> Void) -> some View {
        let name = app.deletingPathExtension().lastPathComponent, never = Access.never(app)
        return row(sign: "lock.fill", never ? "Hansom never uses \(name)." : "\(name) is off for Hansom." + (Access.note(Access.id(app), app).map { "\n\($0)." } ?? "")) {
            if !never { Button("Turn On", action: turnOn).buttonStyle(Filled(quiet: true)) }
        }
    }

    /// Only what the face does not say has a sign.
    private func row(sign: String? = nil, _ text: String, @ViewBuilder _ buttons: () -> some View) -> some View {
        Beside {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let sign { Image(systemName: sign).foregroundStyle(Color.hint).frame(width: 24) }
                Fits(most: bar.tallest) { Text(text).font(.system(size: 16)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }.frame(minHeight: 24)
            HStack(spacing: 8, content: buttons)
        }.padding(.leading, sign == nil && !replies ? indent : 0)
    }

    private func icon(_ sign: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sign).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hint).frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }
}

extension Color {
    static func grey(_ light: Double, dark: Double) -> Color { Color(nsColor: NSColor(name: nil) { NSColor(white: $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1) }) }
    /// Paler than what is typed, and still easy to read: the grey of macOS is too pale on white.
    static let hint = grey(0.42, dark: 0.64)
}

/// As high as what is in it; what is higher than `most` scrolls.
struct Fits<Content: View>: View {
    var most: CGFloat, end = false
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.defaultScrollAnchor(end ? .bottom : .top)
        }.frame(maxHeight: most)
    }
}

/// Words, and the buttons for them: beside each other where both fit in one line, else the buttons under them. So words are never under a button, however wide it is.
struct Beside: Layout {
    var gap = 10.0
    /// The buttons are with the last line, and not in the middle.
    var low = false

    private func parts(_ width: CGFloat?, _ all: Subviews) -> (words: CGSize, buttons: CGSize, beside: Bool, width: CGFloat) {
        let one = all[0].sizeThatFits(.unspecified), buttons = all[1].sizeThatFits(.unspecified)
        let ideal = one.width + (buttons.width > 0 ? gap + buttons.width : 0), width = width.map { $0.isFinite ? $0 : ideal } ?? ideal
        let beside = buttons.width == 0 || ideal <= width + 0.5
        return (all[0].sizeThatFits(ProposedViewSize(width: beside ? width - (ideal - one.width) : width, height: nil)), buttons, beside, width)
    }

    func sizeThatFits(proposal size: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let p = parts(size.width, subviews)
        return CGSize(width: p.width, height: p.beside ? max(p.words.height, p.buttons.height) : p.words.height + 10 + p.buttons.height)
    }

    func placeSubviews(in at: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let p = parts(at.width, subviews)
        subviews[0].place(at: CGPoint(x: at.minX, y: p.beside && !low ? at.midY - p.words.height / 2 : at.minY), proposal: ProposedViewSize(width: p.beside && p.buttons.width > 0 ? at.width - gap - p.buttons.width : at.width, height: p.words.height))
        subviews[1].place(at: CGPoint(x: at.maxX, y: p.beside && !low ? at.midY : at.maxY), anchor: p.beside && !low ? .trailing : .bottomTrailing, proposal: .unspecified)
    }
}

/// Where it is on the screen while the pointer is on it, else nil. SwiftUI's onHover says nothing while another app has the keyboard.
struct Pointed: NSViewRepresentable {
    var at: (CGRect?) -> Void

    final class Area: NSView {
        var at: (CGRect?) -> Void = { _ in }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }  // clicks are for what is on it
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with e: NSEvent) { at(window?.convertToScreen(convert(bounds, to: nil))) }
        override func mouseExited(with e: NSEvent) { at(nil) }
    }

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ v: Area, context: Context) { v.at = at }
}

/// Bold, code and links; headings turn bold and list signs into dots. An
/// AppKit text, because it can be selected and its links still be clicked.
struct Answer: NSViewRepresentable {
    var text: String
    /// Longer than this, it scrolls.
    var most: CGFloat

    final class Links: NSObject, NSTextViewDelegate {
        /// The address comes from a model that read a page: only plain web and mail addresses.
        func textView(_ v: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool { !["http", "https", "mailto"].contains((link as? URL)?.scheme?.lowercased()) }
    }

    /// The first click opens a link, also while another app has the keyboard.
    final class Words: NSTextView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    func makeCoordinator() -> Links { Links() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Fading(), v = Words(frame: .zero)
        (v.isVerticallyResizable, v.autoresizingMask, v.textContainer!.widthTracksTextView) = (true, .width, true)
        (v.maxSize, scroll.documentView, scroll.hasVerticalScroller) = (NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), v, true)
        (scroll.drawsBackground, scroll.autohidesScrollers, scroll.scrollerStyle) = (false, true, .overlay)
        (v.isEditable, v.drawsBackground, v.textContainerInset, v.textContainer!.lineFragmentPadding, v.delegate) = (false, false, .zero, 0, context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let words = Self.styled(text)
        guard let v = scroll.documentView as? NSTextView, let all = v.textStorage, !all.isEqual(to: words) else { return }
        all.setAttributedString(words)
        DispatchQueue.main.async {
            v.layoutManager!.ensureLayout(for: v.textContainer!)  // macOS guesses the height of a long text, and its end would be out of reach
            scroll.flashScrollers()  // when there is more than fits
        }
    }

    func sizeThatFits(_ size: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = size.width ?? 504
        func height(_ text: String) -> CGFloat { Self.styled(text).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height }
        return CGSize(width: width, height: min(height(text).rounded(.up), most))
    }

    /// As it is shown, with the address after the name of each link.
    static func plain(_ text: String) -> String {
        let all = NSMutableAttributedString(attributedString: styled(text)), whole = NSRange(location: 0, length: all.length)
        all.enumerateAttribute(.link, in: whole, options: .reverse) { link, at, _ in
            if let link = link as? URL, link.absoluteString != (all.string as NSString).substring(with: at) { all.insert(NSAttributedString(string: " (\(link.absoluteString))"), at: at.upperBound) }
        }
        return all.string
    }

    /// Pale where there is more above or below.
    final class Fading: NSScrollView {
        private let fade = CAGradientLayer()
        override func reflectScrolledClipView(_ v: NSClipView) {
            super.reflectScrolledClipView(v)
            let above = v.bounds.minY > 2, below = v.documentRect.maxY - v.bounds.maxY > 2, high = max(bounds.height, 60)
            wantsLayer = true
            guard above || below else { layer?.mask = nil; return }
            let clear = NSColor.clear.cgColor, full = NSColor.black.cgColor
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            (fade.frame, fade.colors) = (bounds, [above ? clear : full, full, full, below ? clear : full])
            (fade.startPoint, fade.endPoint) = isFlipped ? (CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 1)) : (CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0))
            fade.locations = [0, NSNumber(value: 16 / high), NSNumber(value: 1 - 28 / high), 1]
            layer?.mask = fade
            CATransaction.commit()
        }
    }

    /// The last one is kept: every layout of the bar asks for it, so every letter of a follow-up does.
    static func styled(_ text: String) -> NSAttributedString {
        if let last, last.text == text { return last.styled }
        let styled = style(text)
        last = (text, styled)
        return styled
    }
    nonisolated(unsafe) private static var last: (text: String, styled: NSAttributedString)?

    private static func style(_ text: String) -> NSAttributedString {
        let lines = text.components(separatedBy: "\n").filter { !$0.allSatisfy(\.isWhitespace) }.map {
            $0.replacingOccurrences(of: #"^#{1,6} +(.+)$"#, with: "**$1**", options: .regularExpression)
                .replacingOccurrences(of: #"^(\s*)[-*] +"#, with: "$1•  ", options: .regularExpression)
        }.joined(separator: "\n")
        let parsed = (try? AttributedString(markdown: lines, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        let out = NSMutableAttributedString(), space = NSMutableParagraphStyle()
        (space.lineSpacing, space.tailIndent) = (4, -10)  // room for the scroll bar
        for run in parsed.runs {
            let how = run.inlinePresentationIntent ?? []
            var look: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.labelColor, .paragraphStyle: space]
            look[.font] = how.contains(.code) ? NSFont.monospacedSystemFont(ofSize: 14, weight: .regular) : .systemFont(ofSize: 16, weight: how.contains(.stronglyEmphasized) ? .semibold : .regular)
            if how.contains(.emphasized), let font = look[.font] as? NSFont { look[.font] = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            look[.link] = run.link
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: look))
        }
        // The second line of a list item starts under the first.
        let whole = out.string as NSString
        let signs = try! NSRegularExpression(pattern: #"^ *(•|\d+[.)]) +"#, options: .anchorsMatchLines).matches(in: out.string, range: NSRange(location: 0, length: out.length)).map(\.range)
        func kind(_ sign: NSRange) -> String { whole.substring(with: sign).replacingOccurrences(of: #"\d+"#, with: "1", options: .regularExpression) }
        func width(_ sign: NSRange) -> Double { out.attributedSubstring(from: sign).size().width }
        let widest = Dictionary(signs.map { (kind($0), width($0)) }, uniquingKeysWith: max)
        for sign in signs {
            let item = space.mutableCopy() as! NSMutableParagraphStyle, wide = widest[kind(sign)]!
            item.headIndent = wide
            out.addAttribute(.kern, value: wide - width(sign), range: NSRange(location: sign.upperBound - 1, length: 1))  // after 9. as after 10.
            out.addAttribute(.paragraphStyle, value: item, range: whole.paragraphRange(for: sign))
        }
        // Space between paragraphs, less between the items of a list, and a line that is all bold stays with what it names.
        let items = Set(signs.map(\.location))
        var at = 0
        while at < whole.length {
            let line = whole.paragraphRange(for: NSRange(location: at, length: 0)), next = line.upperBound
            let style = (out.attribute(.paragraphStyle, at: at, effectiveRange: nil) as! NSParagraphStyle).mutableCopy() as! NSMutableParagraphStyle
            var bold = NSRange()
            let font = out.attribute(.font, at: at, longestEffectiveRange: &bold, in: line) as? NSFont, title = font?.fontDescriptor.symbolicTraits.contains(.bold) == true && bold.length >= line.length - 1 && !items.contains(at)
            style.paragraphSpacing = title ? 4 : items.contains(at) && items.contains(next) ? 6 : next < whole.length ? 12 : 0
            style.paragraphSpacingBefore = title && at > 0 ? 6 : 0
            out.addAttribute(.paragraphStyle, value: style, range: line)
            at = next
        }
        // Addresses written out as they are.
        try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue).enumerateMatches(in: out.string, range: NSRange(location: 0, length: out.length)) { m, _, _ in
            if let m, let url = m.url, out.attribute(.link, at: m.range.location, effectiveRange: nil) == nil { out.addAttribute(.link, value: url, range: m.range) }
        }
        return out
    }
}

/// The system's own buttons turn gray in a window without the keyboard, and the bar mostly has none.
struct Filled: ButtonStyle {
    var quiet = false, small = false, red = false
    func makeBody(configuration c: Configuration) -> some View { c.label.modifier(Look(quiet: quiet, small: small, red: red)).opacity(c.isPressed ? 0.7 : 1) }

    struct Look: ViewModifier {
        var quiet: Bool, small = false, red = false

        func body(content: Content) -> some View {
            content.font(.system(size: small ? 11 : 13, weight: .medium)).foregroundStyle(red ? Color.white : quiet ? .primary : .grey(1, dark: 0.11))
                .padding(.horizontal, small ? 9 : 12).frame(height: small ? 20 : 24).fixedSize()
                .background(Capsule().fill(red ? Color(red: 0.8, green: 0.13, blue: 0.11) : quiet ? .primary.opacity(0.1) : .grey(0.11, dark: 1))).contentShape(Rectangle())
        }
    }
}

/// Two pointers that meet at a knot: a bow tie, 20 by 18. `apart` moves them away from it.
func bowTie(_ apart: Double = 0) -> CGPath {
    var tie = CGPath(roundedRect: CGRect(x: 8.2, y: 6.6, width: 3.6, height: 4.8), cornerWidth: 1.2, cornerHeight: 1.2, transform: nil)
    for side in [-1.0, 1.0] {
        let wing = CGMutablePath()
        wing.addLines(between: [(8, -4.4), (8, 4.4), (3.8, 1.5), (3.8, -1.5)].map { CGPoint(x: 10 + side * ($0.0 + apart), y: 9 + $0.1) })
        wing.closeSubpath()
        tie = tie.union(wing).union(wing.copy(strokingWithWidth: 2, lineCap: .round, lineJoin: .round, miterLimit: 1))
    }
    return tie
}

/// The menu-bar icon.
let mark: NSImage = {
    let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
        NSBezierPath(cgPath: bowTie()).fill()
        return true
    }
    image.isTemplate = true
    return image
}()
