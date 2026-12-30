import Combine
import SwiftUI

/// The bar at the top of the screen: a field to type in and one block under
/// it. During a task it is a small pill, also when that is paused, and the
/// field only comes when the user wants to say something. Closed, the next task
/// is a new one; what was typed stays, and the last answer is in the menu.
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
        (isReleasedWhenClosed, hidesOnDeactivate, becomesKeyOnlyIfNeeded, isMovableByWindowBackground) = (false, false, true, true)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        delegate = self
        Hands.clickThrough.insert(windowNumber)
        worker.overBar = { [weak self] in self.map { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) } ?? false }
        // While it works, the pill lets Hansom's own clicks through and takes the user's.
        worker.pointed = { [weak self] byUser in
            guard let self, self.worker.phase == .working else { return }
            let mine = byUser && self.worker.overBar()
            if self.ignoresMouseEvents == mine { self.ignoresMouseEvents = !mine }
        }
        worker.overStop = { [weak self] in self.map { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) && NSEvent.mouseLocation.x > $0.frame.maxX - 60 } ?? false }
        worker.ended = { [weak self] in self?.giveBack() }
        voice.$listening.sink { [weak self] in if let self, $0 { (starts, typed) = (false, []) } }.store(in: &watching)  // a Return is for one recording only
        voice.full = { [weak self] in self?.heard(start: false) }
        worker.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.changed() }.store(in: &watching)
        voice.objectWillChange.merge(with: model.objectWillChange).receive(on: DispatchQueue.main)
            .sink { [weak self] in if let self, isVisible { changed() } }.store(in: &watching)
    }

    /// While it works, posted keys and clicks are for the app under it.
    override var canBecomeKey: Bool { worker.phase != .working }

    func show() {
        model.opened = true
        if !isVisible { model.calls += 1 }
        place(on: .withPointer)
        orderFrontRegardless()
    }

    /// With the keyboard in the field.
    func open() {
        show()
        makeKey()
        typeHere()
        // With the keyboard, macOS selects all that is there, some of it only now: the next letter would replace a whole draft.
        DispatchQueue.main.async { [weak self] in self?.editor?.moveToEndOfDocument(nil) }
    }

    /// The user wants to say something about the task under way.
    func change() {
        worker.pause(moved: false)
        open()
    }

    /// What the user types into now.
    private var editor: NSTextView? { (firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil } }

    func typeHere() {
        host.layoutSubtreeIfNeeded()
        guard editor == nil else { return }
        func field(_ v: NSView) -> NSView? { (v as? NSTextField)?.isEditable == true ? v : v.subviews.lazy.compactMap(field).first }
        makeFirstResponder(field(host))
        editor?.moveToEndOfDocument(nil)
    }

    func new() {
        voice.cancel()
        worker.forget()
        (model.text, sent) = ("", "")
        open()
    }

    /// The next task is new.
    override func close() {
        orderOut(nil)
        worker.forget()
    }

    /// Esc, the shortcut, the bow tie, Command-W and the x all do this.
    func leave() {
        switch worker.phase {
        case .asking, .working: break
        case .paused:  // a pill again, and the keyboard is the app's; a second Esc stops the task
            orderOut(nil)
            orderFrontRegardless()
            model.opened = false
        default: close()
        }
    }

    override func performClose(_ sender: Any?) { leave() }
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

    /// A request that was not answered is in the field again, unless something else is there.
    private func giveBack() {
        if case .answer = worker.phase { sent = "" }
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
        super.orderOut(sender)
    }

    private func changed() {
        let before = was, shownOn = isVisible ? screen : nil
        was = worker.phase
        if was != before {
            said = ""
            model.asksWhy = false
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
        guard was != .idle || isVisible else { return }
        if worker.agent != nil, !worker.busy, before != was { return orderOut(nil) }  // the answer is for the agent
        place(on: shownOn ?? .withPointer)
        if !isVisible { orderFrontRegardless() }
        if isKeyWindow, firstResponder === self { typeHere() }  // a pill has no field
        editor.map { $0.scrollRangeToVisible($0.selectedRange()) }  // pasted while the field was lower
    }

    // MARK: its place

    /// Its middle, and its top or bottom, whichever is nearer (below zero: the top), from those of the free part of the screen.
    private var offset: NSPoint {
        get { NSPointFromString(UserDefaults.standard.string(forKey: "barPlace") ?? "{0, -8}") }
        set { UserDefaults.standard.set(NSStringFromPoint(newValue), forKey: "barPlace") }
    }

    /// An answer longer than this scrolls.
    private(set) var tallest: CGFloat = 600

    private func place(on screen: NSScreen) {
        let free = screen.visibleFrame, most = free.insetBy(dx: 8, dy: 8)
        tallest = free.height * 0.6
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        // The words so far can lose a line again, and so can the last ones.
        if isVisible, frame.width == size.width, voice.listening ? !voice.heard.isEmpty : !said.isEmpty && model.text == said { size.height = max(size.height, frame.height) }
        let x = min(max(free.midX + offset.x - size.width / 2, most.minX), most.maxX - size.width)
        let y = min(max(offset.y > 0 ? free.minY + offset.y : free.maxY + offset.y - size.height, most.minY), most.maxY - size.height)
        let to = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
        guard to != frame else { return }  // drawing the glass again would flicker
        let r = min(Self.corner, size.height / 2)
        contentView?.layer?.cornerRadius = r  // what is in it
        (contentView as? NSVisualEffectView)?.maskImage = Self.shape(r)  // the glass: without this its square corners show, bright in the shadow
        setFrame(to, display: true)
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

    func windowDidMove(_ n: Notification) {
        guard NSEvent.pressedMouseButtons != 0, isVisible, let free = screen?.visibleFrame else { return }  // dragged by the user
        offset = NSPoint(x: frame.midX - free.midX, y: free.maxY - frame.maxY < frame.minY - free.minY ? min(frame.maxY - free.maxY, 0) : max(frame.minY - free.minY, 1))
    }

    /// An empty bar goes away when the user goes elsewhere, or is a pill again; what they typed or said is kept.
    func windowDidResignKey(_ n: Notification) {
        leftAt = Date()
        keepSpoken()
        if case .paused = worker.phase, model.text.isEmpty, !voice.listening { model.opened = false }
        if worker.phase == .idle, isVisible { orderOut(nil) }
    }

    override func sendEvent(_ e: NSEvent) {
        // What Hansom posts itself never answers its own question.
        if [.keyDown, .leftMouseDown, .leftMouseUp].contains(e.type), e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.tag { return }
        // The second click on Stop is not for the New Task that has come there.
        if e.type == .leftMouseDown, e.clickCount > 1, now() < worker.endedAt + 0.5 { return }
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
            leave()  // of a question or a task, the worker sees every Esc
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
        default: full
        }
    }

    private var pill: some View {
        small {
            Face(mood: .working, size: 22)
            Text(worker.doing).font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: worker.started, by: 1)) { t in
                Text(Duration.seconds(max(0, Int(t.date.timeIntervalSince(worker.started) + 0.1))).formatted(.time(pattern: .minuteSecond))).font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.hint)
                    .frame(minWidth: 26, alignment: .trailing)
            }
            Text("Stop").modifier(Filled.Look(quiet: true)).accessibilityAddTraits(.isButton).accessibilityAction(.default, worker.stop)  // the worker takes the click
        }
    }

    private func paused(_ goesOn: Int?) -> some View {
        small {
            Face(mood: .paused, size: 22)
            Text(goesOn.map { "Continues in \($0) s" } ?? "Paused. Press Continue").font(.system(size: 13, weight: .medium).monospacedDigit()).lineLimit(1)
            Spacer(minLength: 0)
            Button("Change…", action: bar.change).buttonStyle(Filled(quiet: true))
            Button("Continue", action: worker.goOn).buttonStyle(Filled())
            Button("Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
        }
    }

    /// Always as wide, so that Stop stays under the pointer when a touched mouse pauses it.
    private func small(@ViewBuilder _ parts: () -> some View) -> some View {
        HStack(spacing: 8, content: parts).padding(.leading, 12).padding(.trailing, 4).frame(width: 430, height: 32)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            if replies {  // read first, then the field to answer in
                VStack(alignment: .leading, spacing: 10) { block; turnedOff }.overlay(alignment: .topLeading) { face }
                    .overlay(alignment: .topTrailing) { icon("xmark", "Close", bar.leave).padding(.trailing, -6) }
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.leading, -18).padding(.trailing, -14).padding(.vertical, 2)
            }
            if !decides { HStack(alignment: .top, spacing: 10) {  // the face with the first line, the buttons with the last
                if !replies { face }
                if voice.listening { words } else {
                    TextField(hint, text: $model.text, prompt: Text(""), axis: .vertical).lineLimit(1...8).textFieldStyle(.plain).font(.system(size: 18)).onSubmit(bar.send)
                        .background(alignment: .leading) { if model.text.isEmpty { Text(hint).font(.system(size: 18)).foregroundStyle(Color.hint).offset(y: -0.5).accessibilityHidden(true) } }.padding(.vertical, 1)  // a prompt keeps the system's colour
                }
                HStack(spacing: 2) {
                    // The same while it listens: only the words and the ripples tell.
                    if voice.listening { icon("mic", "Stop Listening") { bar.heard(start: false) } } else if voice.model == .ready { icon("mic", "Speak", bar.listen) } else if worker.phase == .idle, !sends {
                        icon("mic", "Set Up Voice…") { bar.settings(.voice) }
                    }
                    if sends { Button("Send") { voice.listening ? bar.heard(start: true) : bar.send() }.buttonStyle(Filled()).padding(.leading, 4) } else if finished { Button("New Task", action: bar.new).buttonStyle(Filled(quiet: true)).padding(.horizontal, 4) }
                    if worker.phase == .idle, !sends { icon("gearshape", "Settings") { bar.settings(nil) } }
                    if finished, !replies { icon("xmark", "Close", bar.leave) }
                }.padding(.trailing, finished || !sends ? -6 : 0)
                    .frame(width: 136, alignment: .trailing).frame(maxHeight: .infinity, alignment: .bottom)  // always as wide: words being typed keep the width the field had before them, and would go on under a button
            }.fixedSize(horizontal: false, vertical: true).padding(.leading, replies ? 34 : 0) }
            if let problem = voice.problem {
                row(sign: "mic.slash.fill", problem) {
                    solve(voice.fix)
                }
            }
            if !replies { block; turnedOff }
        }
        .padding(.vertical, 14).padding(.leading, 18).padding(.trailing, 14).frame(width: 600)
    }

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
        }.offset(y: -0.5).padding(.vertical, 1).contentShape(Rectangle()).onTapGesture {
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
        case .answer: return worker.known ? "Ask a follow-up" : "Where to?"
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
            }.padding(.trailing, 26)  // the x
        }
    }

    private func answer(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Answer(text: text, most: bar.tallest).padding(.trailing, 24)
            HStack(spacing: 0) {
                if case .answer = worker.phase, let task = worker.task {
                    if model.asksWhy {
                        Text("What went wrong?").padding(.trailing, 8)
                        ForEach(["Wrong answer", "Not finished", "Too slow"], id: \.self) { why in
                            Button(why) {
                                worker.vote(false, why: why)
                                model.asksWhy = false
                            }.buttonStyle(Filled(quiet: true, small: true)).padding(.trailing, 5)
                        }
                    } else { took(task) }
                }
                Spacer(minLength: 0)
                Button { bar.copy(text) } label: {
                    Image(systemName: model.copied ? "checkmark" : "doc.on.doc").font(.system(size: 12)).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Copy Answer").accessibilityLabel(model.copied ? "Copied" : "Copy Answer")
                if case .answer = worker.phase, let task = worker.task, task.log != nil {
                    Votes(good: task.good) { good in
                        worker.vote(good)
                        model.asksWhy = good == false
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(Color.hint).frame(height: 24).padding(.trailing, -6)
        }.padding(.leading, 34).padding(.top, 4)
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
        let long = words.count > 120 || parts.count > 1 && parts[1].contains("\n"), side = long ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
        return side {
            HStack(alignment: long ? .top : .center, spacing: 16) {
            Face(mood: .asking, size: 34)
            Fits(most: bar.tallest) { said.font(.system(size: 16)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                .padding(.horizontal, 14).padding(.vertical, 9).background {
                    ZStack(alignment: .leading) {
                        Rectangle().frame(width: 11, height: 11).rotationEffect(.degrees(45)).offset(x: -4).frame(maxHeight: long ? 34 : .infinity).frame(maxHeight: .infinity, alignment: .top)
                        RoundedRectangle(cornerRadius: 14)
                    }.foregroundStyle(Self.bubble)
                }
            Spacer(minLength: 0)
            }
            HStack(spacing: 8, content: buttons).fixedSize()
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
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let sign { Image(systemName: sign).foregroundStyle(Color.hint).frame(width: 24) }
            Fits(most: bar.tallest) { Text(text).font(.system(size: 16)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 12)
            HStack(spacing: 8, content: buttons).fixedSize()
        }.padding(.leading, sign == nil ? 34 : 0).frame(minHeight: 24)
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
    var quiet = false, small = false
    func makeBody(configuration c: Configuration) -> some View { c.label.modifier(Look(quiet: quiet, small: small)).opacity(c.isPressed ? 0.7 : 1) }

    struct Look: ViewModifier {
        var quiet: Bool, small = false

        func body(content: Content) -> some View {
            content.font(.system(size: small ? 11 : 13, weight: .medium)).foregroundStyle(quiet ? Color.primary : .grey(1, dark: 0.11))
                .padding(.horizontal, small ? 9 : 12).frame(height: small ? 20 : 24).fixedSize()
                .background(Capsule().fill(quiet ? Color.primary.opacity(0.1) : .grey(0.11, dark: 1))).contentShape(Rectangle())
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
