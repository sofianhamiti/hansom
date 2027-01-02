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
        /// The visible question that owns the panel's keyboard.
        @Published var reviewedQuestion: Int?
        @Published var hasKeyboard = false
        /// The talk key is down.
        @Published var held = false
        /// What is being said is for the task under way, and changes it by itself.
        @Published var redirect: Redirect?
        /// The talk key was held during a task, and no word came.
        @Published var unheard = false
        /// The task goes on with what the user just added.
        @Published var changing = false
        /// When the worker last said what it does.
        var doingAt = Date()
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
        @Published var deletionProblem: String?
        /// The one the arrow keys are at.
        @Published var chosen: UUID?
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
    private let picker = PointPicker()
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
        worker.composing = { [weak self] in self?.composes ?? false }
        worker.input.panelKey = { [weak self] event in
            guard let self, focusedQuestion != nil || ownsPausedKeyboard, let key = NSEvent(cgEvent: event),
                  Self.isPlainDecisionKey(key.keyCode, key.modifierFlags) else { return false }
            let target = event.getIntegerValueField(.eventTargetUnixProcessID)
            return target == 0 || target == getpid()
        }
        // While it works, the pill lets Hansom's own clicks through and takes the user's.
        worker.pointed = { [weak self] byUser in
            guard let self, self.worker.phase == .working else { return }
            let mine = byUser && self.worker.overBar()
            if self.ignoresMouseEvents == mine { self.ignoresMouseEvents = !mine }
        }
        worker.overStop = { [weak self] in
            guard let self, isVisible else { return false }
            let at = pointer()
            return model.side ? dockStop.contains(at) : frame.contains(at) && at.x > frame.maxX - 60
        }
        worker.pointing.panelNumber = windowNumber
        worker.pointing.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.model.objectWillChange.send() }.store(in: &watching)
        worker.setup.settings.guides.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.model.objectWillChange.send() }.store(in: &watching)
        worker.ended = { [weak self] in self?.giveBack() }
        voice.$listening.sink { [weak self] in
            guard let self, $0 else { return }
            keepEdits()  // a new recording can begin before the previous field gets focus
            voiceTurn += 1
            (starts, typed) = (false, [])  // a Return is for one recording only
            DispatchQueue.main.async { if self.voice.listening { self.worker.prepare() } }  // the microphone first
        }.store(in: &watching)
        worker.$doing.sink { [model] _ in model.doingAt = Date() }.store(in: &watching)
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
        if !isVisible { (model.calls, model.recent) = (model.calls + 1, hasRecent) }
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
        if worker.pendingQuestion != nil { return orderFrontRegardless() }
        worker.pause(moved: false)
        open()
    }

    private var pausedPress: (key: UInt16, source: Int64, time: Double)?
    private var reviewedAt = 0.0
    private var answerPress: (key: UInt16, source: Int64, time: Double)?
    private var mousePress: (request: Int?, time: Double)?
    private var handlingMouse = false

    private var canReview: Bool {
        worker.pendingQuestion != nil && !worker.pointing.active &&
            !voice.listening && !model.held && model.redirect == nil && editor?.hasMarkedText() != true
    }

    var focusedQuestion: Int? {
        guard let request = model.reviewedQuestion, request == worker.pendingQuestion, canReview,
              isVisible, isKeyWindow, firstResponder === self else { return nil }
        return request
    }

    // The global input observer leaves these keys to this panel, including IME composition.
    private var ownsPausedKeyboard: Bool {
        worker.pauseBeganAt != nil && isVisible && isKeyWindow &&
            (firstResponder === self || editor != nil) && !worker.pointing.active && !voice.listening && !model.held
    }

    fileprivate var pauseKeyHints: Bool {
        model.hasKeyboard && ownsPausedKeyboard && (!model.opened || model.text.isEmpty && editor?.string.isEmpty != false) &&
            worker.correctionProblem == nil && model.redirect == nil && !model.unheard && editor?.hasMarkedText() != true
    }

    private func pausedKey(_ e: NSEvent) -> Bool {
        guard let began = worker.pauseBeganAt, Self.isPlainDecisionKey(e.keyCode, e.modifierFlags) else {
            pausedPress = nil
            return false
        }
        let released = e.type == .keyUp, press = pausedPress
        if released || !e.isARepeat { pausedPress = nil }
        guard e.windowNumber == windowNumber, isKeyWindow else { return true }
        guard ownsPausedKeyboard, model.redirect == nil, !model.unheard else { return false }
        guard e.timestamp > began, released || !e.isARepeat else { return true }
        if !released, let editor, editor.hasMarkedText() {
            if e.keyCode == 53 { editor.inputContext?.discardMarkedText() }
            else { editor.keyDown(with: e) }
        } else if model.opened && (!model.text.isEmpty || editor?.string.isEmpty == false) {
            return false // The field sends its correction. Escape folds it and keeps the draft.
        } else if pauseKeyHints, let source = e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) {
            if !released {
                pausedPress = (e.keyCode, source, e.timestamp)
            } else if let press, press.key == e.keyCode, press.source == source, press.time > began, e.timestamp >= press.time {
                // Keep keyboard focus throughout the press so repeats cannot land in the other app.
                if e.keyCode == 53 { worker.stop() } else { continueTask() }
            }
        }
        return true
    }

    func continueTask() { worker.goOn() }

    private static func isPlainDecisionKey(_ key: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        [36, 76, 53].contains(key) && flags.isDisjoint(with: [.command, .option, .control, .shift, .function])
    }

    func review(_ request: Int) {
        guard canReview, request == worker.pendingQuestion, case .asking(let words) = worker.phase else { return }
        if !isVisible {
            place(on: .withPointer)
            orderFrontRegardless()
        }
        makeKey()
        guard isKeyWindow, makeFirstResponder(nil), firstResponder === self else { return }
        model.opened = false  // keep any draft while the question has the keyboard
        markReviewed(request, words)
    }

    /// A click on the question's background can give this panel the keyboard.
    /// A selected text view, an editor, or a host permission prompt keeps its own handling.
    private func reviewIfFocused() {
        guard worker.host == nil, let request = worker.pendingQuestion, model.reviewedQuestion == nil, canReview,
              isVisible, isKeyWindow, firstResponder === self, !model.opened, model.text.isEmpty,
              !waitingForEditor, case .asking(let words) = worker.phase else { return }
        markReviewed(request, words)
    }

    private func markReviewed(_ request: Int, _ words: String) {
        reviewedAt = ProcessInfo.processInfo.systemUptime
        answerPress = nil
        model.reviewedQuestion = request
        let choices = worker.host == nil ? "Return for Yes. Escape for No." : "Return to allow access. Escape to end the session."
        say(words + " " + choices)
    }

    /// Give the keyboard back without discarding the draft or the task's guides.
    func leaveReview(_ request: Int) {
        guard model.reviewedQuestion == request else { return }
        (model.reviewedQuestion, answerPress) = (nil, nil)
        if isKeyWindow {
            hideWindow(nil)
            if worker.busy { orderFrontRegardless() }
        }
    }

    /// Called only for keys delivered to this panel. A queued key from before
    /// Open or a repeat from an earlier question cannot answer the new one.
    func reviewKey(_ key: UInt16, flags: NSEvent.ModifierFlags, repeat repeating: Bool,
                   time: Double, physical: Bool, source: Int64 = 0, released: Bool = false, edit: NSEvent? = nil) -> Bool {
        guard let request = model.reviewedQuestion else { return false }
        guard request == worker.pendingQuestion else { return true }
        guard focusedQuestion == request else { return false }
        guard Self.isPlainDecisionKey(key, flags) else {
            answerPress = nil
            if [36, 76, 53].contains(key) { return true } // still holding Open's modifier
            if !released {
                // Only an existing task draft resumes here. A dead key can have no characters yet.
                if worker.host == nil, !model.words.isEmpty, let edit,
                   flags.isDisjoint(with: [.command, .control, .function]), let text = edit.characters,
                   text.rangeOfCharacter(from: .controlCharacters) == nil {
                    (model.reviewedQuestion, model.opened) = (nil, true)
                    waitingForEditor = true
                    typed.append(edit)
                    typeHere()
                    return true
                }
                leaveReview(request)
            }
            return false
        }
        guard time > reviewedAt else { return true }
        if !released {
            if physical, !repeating {
                answerPress = answerPress == nil ? (key, source, time) : nil
            }
            return true
        }
        // Keep focus through the key-up so a held Return cannot type in the
        // editor or immediately stop a newly approved host session there.
        guard let press = answerPress, press.key == key, press.source == source else { return true }
        answerPress = nil
        worker.answer(key != 53, for: request, beganAt: press.time)
        if request != worker.pendingQuestion { leaveReview(request) }
        return true
    }

    /// An accessibility activation can arrive directly, without a mouse gesture.
    func answerButton(_ yes: Bool, for request: Int) {
        if handlingMouse {
            guard let press = mousePress, press.request == request else { return }
            worker.answer(yes, for: request, beganAt: press.time)
        } else { worker.answer(yes, for: request) }
    }

    /// What the user types into now.
    private var editor: Field.Words? { firstResponder as? Field.Words }

    func typeHere() {
        defer { replayEdits() }
        host.layoutSubtreeIfNeeded()
        guard editor == nil else { return }
        func field(_ v: NSView) -> Field.Words? { v as? Field.Words ?? v.subviews.lazy.compactMap(field).first }
        makeFirstResponder(field(host))
        editor?.moveToEndOfDocument(nil)
    }

    func new() {
        worker.setup.settings.guides.clear()
        worker.pointing.clear()
        voice.cancel()
        finish()
        (model.text, sent) = ("", "")
        open()
    }

    /// Only under an empty field.
    var lists: Bool { !worker.pointing.active && worker.phase == .idle && !voice.listening && model.words.isEmpty && (!model.earlier.isEmpty || model.deletionProblem != nil) }

    private var hiddenAt = Date()
    private var finished: Bool { !worker.busy && worker.phase != .idle }

    /// The user goes on with something else: an answer becomes a pill, so that they see what is under it.
    private func fold() {
        guard !worker.pointing.active, finished, isVisible, !model.folded else { return }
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
        model.recent = hasRecent
    }

    /// An earlier one: it goes on from there. What never got an answer is in the field again.
    func open(_ session: Session) {
        worker.setup.settings.guides.clear()
        worker.pointing.clear()
        guard !worker.busy else { return }
        if !worker.show(session) { finish() }
        if let latest = session.tasks.last, [.problem, .stopped].contains(latest.end), model.words.isEmpty {
            model.text = latest.title
        }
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
        guard model.sure == session.id else {
            (model.sure, askedAt) = (session.id, now())
            // Scrolled in any way, it is no longer asked: what is out of sight is not deleted.
            if let clip = rows?.contentView {
                let at = clip.bounds.origin
                clip.postsBoundsChangedNotifications = true
                scrolled = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: clip).sink { [weak self] _ in
                    if clip.bounds.origin != at { self?.model.sure = nil }
                }
            }
            return say("Delete “\(session.title)”? Press Return to delete, or Escape to keep it.")
        }
        guard now() > askedAt + 0.25 else { return }
        remove([session.removal])
    }

    func retryDeletion() {
        let retry = worker.setup.settings.pendingDeletions.compactMap { key, logs in
            UUID(uuidString: key).map { Session.Removal(id: $0, logs: Set(logs)) }
        }
        if !retry.isEmpty { remove(retry) }
    }

    private func remove(_ removals: [Session.Removal]) {
        let chosen = model.chosen, at = model.earlier.firstIndex { $0.id == chosen }
        let settings = worker.setup.settings
        var pending = settings.pendingDeletions
        // Record exactly the confirmed files first. A later turn of the same conversation is a different file.
        for removal in removals where !removal.logs.isEmpty {
            let key = removal.id.uuidString
            pending[key] = Array(removal.logs.union(pending[key] ?? []))
        }
        settings.pendingDeletions = pending
        var failed = false
        for removal in removals {
            let key = removal.id.uuidString
            let target = Session.Removal(id: removal.id, logs: Set(pending[key] ?? []))
            do {
                if try worker.delete(target) { sent = "" }
                pending.removeValue(forKey: key)
            } catch {
                failed = true
                if worker.task == nil { sent = "" }
            }
        }
        settings.pendingDeletions = pending
        list(true)
        model.recent = !pending.isEmpty || !model.earlier.isEmpty
        if model.earlier.contains(where: { $0.id == chosen }) { model.chosen = chosen }
        else if let at, !model.earlier.isEmpty { model.chosen = model.earlier[min(at, model.earlier.count - 1)].id }
        if failed, let message = model.deletionProblem { say(message) }
        else { say("Deleted.") }
    }
    private var askedAt = 0.0
    private var hasRecent: Bool { !worker.setup.settings.pendingDeletions.isEmpty || !worker.recent(1).isEmpty }
    private var scrolled: AnyCancellable?

    /// What the list scrolls in.
    private var rows: NSScrollView? {
        func find(_ v: NSView) -> NSScrollView? { (v as? NSScrollView).flatMap { $0.documentView is NSTextView ? nil : $0 } ?? v.subviews.lazy.compactMap(find).first }
        return find(host)
    }

    /// Whether all of that row can be seen. If not it is brought there, and the key did only that.
    private func sees(_ i: Int) -> Bool {
        host.layoutSubtreeIfNeeded()
        guard let rows, let all = rows.documentView else { return false }
        let top = Double(i) * BarView.row + Double((0...i).filter(startsDay).count) * BarView.day
        let row = NSRect(x: 0, y: all.isFlipped ? top : all.bounds.height - top - BarView.row, width: 1, height: BarView.row)
        if rows.documentVisibleRect.insetBy(dx: 0, dy: -1).contains(row) { return true }
        (model.sure, model.chosen) = (nil, model.earlier[i].id)
        all.scrollToVisible(row)
        say(model.earlier[i].line)
        return false
    }

    /// The first of its day has that above it.
    func startsDay(_ i: Int) -> Bool { i == 0 || model.earlier[i - 1].day != model.earlier[i].day }

    /// The list under the empty field: all that is kept.
    func list(_ on: Bool) {
        scrolled = nil
        model.deletionProblem = nil
        (model.earlier, model.over, model.sure, model.chosen) = (on ? worker.recent(.max) : [], nil, nil, nil)
        guard on else { return }
        let pending = worker.setup.settings.pendingDeletions
        if pending.count == 1 {
            let name = model.earlier.first { pending[$0.id.uuidString] != nil }?.title
            model.deletionProblem = name.map { "Couldn’t finish deleting “\($0)”." } ?? "Couldn’t finish deleting the task."
        } else if !pending.isEmpty {
            model.deletionProblem = "Couldn’t finish deleting \(pending.count) tasks."
        }
    }

    /// In an empty field the arrows are for the list: Return opens, Delete asks, and then Return is the yes and Esc the no.
    private func listKey(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.isEmpty || flags == .command && [125, 126].contains(e.keyCode), editor?.hasMarkedText() != true else { return false }
        if !lists {
            guard e.keyCode == 125, flags.isEmpty, worker.phase == .idle, model.recent, model.text.isEmpty, !voice.listening, !worker.pointing.active else { return false }
            list(true)
            guard lists else { return false }
        }
        guard !model.earlier.isEmpty else { return false }
        let all = model.earlier, at = all.firstIndex { $0.id == model.chosen }
        switch e.keyCode {
        case 125, 126:
            let down = e.keyCode == 125
            let next = flags == .command ? (down ? all.count - 1 : 0) : down ? min((at ?? -1) + 1, all.count - 1) : (at ?? 0) - 1
            (model.sure, model.chosen) = (nil, next < 0 ? nil : all[next].id)
            if next >= 0 { say(all[next].line) }
        case 36, 76:
            guard let i = all.firstIndex(where: { $0.id == model.sure }) ?? at else { return false }
            if e.isARepeat || !sees(i) { return true }
            if model.sure != nil { delete(all[i]) } else { open(all[i]) }
        case 51, 117:
            guard let at else { return false }
            if !e.isARepeat, model.sure != all[at].id, sees(at) { delete(all[at]) }  // a second one is no yes
        case 53 where model.sure != nil: model.sure = nil
        default: return false
        }
        return true
    }

    private func say(_ words: String) {
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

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

    var cells: String? {
        switch worker.phase {
        case .answer(let text, let cells): cells ?? Answer.cells(text)
        case .submitted(_, let cells), .problem(_, _, let cells): cells
        default: nil
        }
    }

    /// Copy the cell data only while its result is displayed.
    func copyCells(to board: NSPasteboard = .general) {
        if let cells { copyText(cells, to: board) }
    }

    func copy(_ answer: String, to board: NSPasteboard = .general) {
        copyText(Answer.plain(answer), to: board)
    }

    private func copyText(_ text: String, to board: NSPasteboard) {
        board.clearContents()
        board.setString(text, forType: .string)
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

    /// The selected picture is temporarily unavailable while its rectangle is being moved.
    private var hasPointInput: Bool {
        worker.pointing.item != nil || (worker.pointing.choosing && worker.pointing.rectangle != nil)
    }

    var input: String {
        get {
            guard hasPointInput else { return model.text }
            return worker.pointing.mode == .search ? worker.pointing.searchTerms : worker.pointing.draft
        }
        set {
            if !hasPointInput { model.text = newValue }
            else if worker.pointing.mode == .search { worker.pointing.searchTerms = newValue }
            else { worker.pointing.draft = newValue }
        }
    }

    var inputWords: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    func armPoint() {
        worker.setup.settings.guides.clear()
        calm()
        worker.pause(moved: false)
        worker.pointing.arm()
        makeKey()
        showPicker()
    }

    fileprivate func showPicker() {
        picker.show(below: self, changed: { [weak self] in
            self?.changingPointRectangle()
        }, region: { [weak self] rect, number in
            self?.pickItem(rect, ignoringPanel: number)
        })
    }

    func changingPointRectangle() {
        starts = false  // A spoken question needs a fresh Ask after the picture changes.
        worker.pointing.changingRectangle()
    }

    func adjustPoint() {
        guard let rect = worker.pointing.rectangle, worker.pointing.pending == nil else { return }
        worker.pointing.adjust()
        makeKey()
        showPicker()
        picker.restore(rect)
    }

    private func finishChoosing() {
        worker.pointing.finishChoosing()
        picker.hide()
    }

    func searchPoint(_ destination: ImageDestination) {
        guard worker.pointing.visual != nil else { return }
        finishChoosing()
        worker.pointing.searchImage(with: destination)
    }

    private func pickItem(_ region: CGRect, ignoringPanel number: Int) {
        guard worker.pointing.choosing, worker.pointing.pending == nil else { return }
        let point = CGPoint(x: region.midX, y: region.midY)
        finishChoosing()  // Mouse-up hands back the cursor before any slow accessibility query.
        worker.pointing.pick(at: point, region: region) { try PointedItem.capture(at: $0, ignoringPanel: number, visual: true) }
        if let item = worker.pointing.item {
            focusPoint()
            worker.pointing.prepareVisual(region: region) { [weak self] in
                guard let self else { return }
                guard worker.pointing.visual != nil else {
                    if model.text.isEmpty { model.text = worker.pointing.draft }
                    return
                }
                say("Image selected in " + item.appName)
            }
        } else {
            say(worker.pointing.message)
        }
    }

    func dismissPoint() {
        picker.hide()
        if worker.pointing.cancelAdjustment() { return typeHere() }
        if voice.listening { drop() }
        worker.pointing.clear()
        DispatchQueue.main.async { [weak self] in self?.typeHere() }
    }

    func focusPoint() {
        if !model.text.isEmpty { (worker.pointing.draft, model.text) = (model.text, "") }
        worker.pointing.mode = .ask
        DispatchQueue.main.async { [weak self] in
            guard let self, isKeyWindow else { return }
            typeHere()
        }
    }

    func send() {
        calm()
        if worker.pointing.armed || worker.pointing.choosing { return }
        if voice.listening { return heard(start: true) }
        if worker.pointing.item != nil {
            guard worker.pointing.pending == nil, !worker.pointing.preparing else { return }
            finishChoosing()
            if worker.pointing.mode == .task {
                let correction = inputWords
                if worker.pointing.useInTask(correction, worker: worker) {
                    (model.text, model.changing) = ("", worker.phase == .working)
                    sent = [sent, correction].filter { !$0.isEmpty }.joined(separator: "\n")
                }
                return
            }
            if worker.pointing.mode == .ask, worker.pointing.destination != .hansom {
                let question = input
                if isKeyWindow {
                    // Give the browser keyboard focus and keep the selection in the bar.
                    hideWindow(nil)
                    orderFrontRegardless()
                }
                worker.pointing.searchImage(with: worker.pointing.destination, question: question)
                return
            }
            worker.pointing.submit(inputWords, worker: worker)
            return
        }
        let text = model.words
        if text.isEmpty { return continueTask() }
        guard let app = front() else { return }
        (model.text, sent) = ("", worker.busy && !sent.isEmpty ? sent + "\n" + text : text)
        let changes = worker.busy && worker.known
        worker.ask(text, in: app, useGuides: true)
        model.changing = changes && worker.phase == .working
    }

    /// The app that was missing is on now, and the request goes on.
    func allow(_ missing: URL, from front: NSRunningApplication) {
        if model.text == sent { model.text = "" }
        worker.allow(missing, from: front)
    }

    /// A request that never got going is in the field again, unless something else is there.
    private func giveBack() {
        switch worker.phase {
        case .answer, .submitted: sent = ""
        default: if worker.began { sent = "" }
        }
        if worker.agent == nil, model.words.isEmpty { model.text = sent }
    }

    // MARK: speaking

    /// Return came while the last words were still being read.
    private var starts = false
    /// Queued keys belong to this recording even if another one starts before the editor appears.
    private var voiceTurn = 0
    /// What was typed meanwhile, for the field.
    private var typed: [NSEvent] = []
    private var waitingForEditor = false
    /// What was heard last: until it is edited, the bar keeps the height it had.
    private var said = ""

    private var counting: Timer?, escape: Any?

    /// The user is saying or typing a change to the task: nothing goes on by itself.
    var composes: Bool { model.opened && (worker.pointing.active || model.held || voice.listening || model.redirect != nil || model.unheard || !model.words.isEmpty) }

    /// The talk key went down. The keyboard stays with the app until it is let go.
    func hold() {
        if worker.host != nil, worker.pendingQuestion != nil { return }
        guard !voice.listening, !worker.pointing.armed, worker.pointing.mode != .search else { return }
        let more = model.redirect?.left != nil  // one more sentence, before the first was sent
        calm()
        worker.pause(moved: false)
        // A draft that is there is not for this.
        if !worker.pointing.active, case .paused = worker.phase, worker.known, model.words.isEmpty || more { model.redirect = Redirect(task: worker.endedAt) }
        model.held = true
        voice.listen()
        show()
        escape = escape ?? NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hands.tag { self?.drop() }
        }
    }

    /// And up.
    func release() {
        guard model.held else { return }
        letUp()
        if isVisible, worker.phase != .working, !worker.pointing.armed { open() }  // now the keyboard is the bar's: Return may come before the last word
        if voice.listening { heard(start: false) } else { calm() }
    }

    /// Esc, or the key was meant for something else: what was said is gone, and the task waits.
    func drop() {
        letUp()
        calm()
        voice.cancel()
    }

    private func letUp() {
        model.held = false
        escape.map(NSEvent.removeMonitor)
        escape = nil
    }

    /// Nothing is sent by itself any more.
    func calm() {
        counting?.invalidate()
        counting = nil
        if model.redirect != nil { model.redirect = nil }
        if model.unheard { model.unheard = false }
    }

    /// `end`: when it is sent; nil: the moment to read it begins now.
    private func count(until end: Double? = nil) {
        guard !worker.pointing.active, let redirect = model.redirect, redirect.fits(worker, model.text), isKeyWindow, !voice.listening, !model.held else { return calm() }
        // With the pointer on the bar it waits, and says so; after that there is the whole moment again.
        let rests = worker.overBar(), end = rests ? nil : end ?? now() + Double(Redirect.moment)
        let left = end.map { Int(($0 - now()).rounded(.up)) } ?? Redirect.moment
        guard left > 0 else { return send() }
        var next = redirect
        (next.left, next.rests) = (left, rests)
        if next != redirect { model.redirect = next }
        counting = .scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in self?.count(until: end) }
    }

    /// What was heard goes after what was typed; `start`: and it starts at once.
    func heard(start: Bool) {
        starts = start || starts
        let turn = voiceTurn
        voice.finish { [self] words in
            guard turn == voiceTurn else { return }
            let start = starts
            starts = false
            if voice.problem != nil { typed.removeAll(where: submits) }
            input = with(words)
            said = input
            if start, !words.isEmpty, typed.isEmpty { return send() }  // with something typed since, the user sees it first
            if model.redirect != nil {
                if Redirect.counts(words), typed.isEmpty { model.redirect?.words = model.text } else {
                    calm()
                    model.unheard = words.isEmpty && typed.isEmpty
                }
            }
            waitingForEditor = true
            guard isKeyWindow else { keepEdits(); return calm() }
            open()
            // The field can get the words a moment later: a letter before that would replace them.
            for _ in 0..<50 where turn == voiceTurn && waitingForEditor && editor?.string != input {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard turn == voiceTurn else { return }
            if waitingForEditor {
                typeHere()
                keepEdits()  // If the field is still unavailable, keep the edits in the visible draft.
            }
            if model.redirect?.words != nil { count() }
        }
    }

    private func replayEdits() {
        guard waitingForEditor, isKeyWindow, let editor, editor.string == input else { return }
        let keys = typed
        (typed, waitingForEditor) = ([], false)
        editor.moveToEndOfDocument(nil)
        for key in keys { sendEvent(key) }
    }

    private func submits(_ key: NSEvent) -> Bool {
        [36, 76].contains(key.keyCode) && key.modifierFlags.isDisjoint(with: [.shift, .option])
    }

    /// Apply edits in the draft after decoding if its field has lost the keyboard.
    private func keepEdits() {
        guard waitingForEditor else { return }
        waitingForEditor = false
        guard !typed.isEmpty else { return }
        let draft = NSTextView(frame: .zero)
        draft.isRichText = false
        draft.string = input
        draft.moveToEndOfDocument(nil)
        draft.interpretKeyEvents(typed.filter { !submits($0) })
        (input, typed) = (draft.string, [])
    }

    /// What was typed, then what was said.
    func with(_ words: String) -> String { [input, words].filter { !$0.isEmpty }.joined(separator: " ") }

    /// With the keyboard: Return and Esc are for the bar then.
    func listen() {
        makeKey()
        voice.listen()
    }

    /// The user went elsewhere: what was said stays, and nothing starts.
    private func keepSpoken() {
        calm()
        starts = false
        typed.removeAll(where: submits)
        keepEdits()
        if voice.listening { heard(start: false) }
    }

    override func orderOut(_ sender: Any?) {
        worker.setup.settings.guides.clear()
        picker.hide()
        worker.pointing.clear()
        keepSpoken()
        if voice.problem != nil { voice.problem = nil }
        point(at: nil)
        if !model.earlier.isEmpty || model.deletionProblem != nil { list(false) }
        hideWindow(sender)
    }

    func hideWindow(_ sender: Any?) { super.orderOut(sender) }

    private func changed() {
        if worker.pauseBeganAt == nil { pausedPress = nil }
        if let request = model.reviewedQuestion, request != worker.pendingQuestion || !canReview {
            if !voice.listening, !worker.pointing.active { leaveReview(request) }
            else { model.reviewedQuestion = nil }
        }
        if picker.active, !worker.pointing.choosing { picker.hide() }
        if worker.pointing.active || voice.listening || !model.words.isEmpty, model.sure != nil { model.sure = nil }  // the list is away
        // A modifier let go before the first step would start it again in the middle of a sentence.
        if composes, case .paused(_?) = worker.phase { worker.pause(moved: false) }
        if case .paused = worker.phase {} else if model.redirect != nil || model.unheard { calm() }
        if worker.phase != .working, model.changing { model.changing = false }
        let before = was, shownOn = isVisible ? screen : nil
        was = worker.phase
        if was != before {
            said = ""
            (model.asksWhy, model.folded) = (false, false)
            point(at: nil)
        }
        if before == .working, worker.correctionProblem != nil {
            model.opened = true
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
        if was != before { reviewIfFocused() }
        if isKeyWindow, firstResponder === self, model.reviewedQuestion == nil { typeHere() }  // a pill has no field
        editor.map { $0.scrollRangeToVisible($0.selectedRange()) }  // pasted while the field was lower
    }

    // MARK: its place

    /// Its middle (at a side: `edge`), and its top or bottom, whichever is nearer (below zero: the top), from those of the free part of the screen.
    private var offset: NSPoint {
        get { NSPointFromString(UserDefaults.standard.string(forKey: "barPlace") ?? "{0, -8}") }
        set { UserDefaults.standard.set(NSStringFromPoint(newValue), forKey: "barPlace") }
    }

    fileprivate var dockAtTop: Bool { offset.y <= 0 }
    fileprivate var stopInDock = CGRect.zero
    /// The rendered Stop label, in screen coordinates for the worker’s mouse listener.
    var dockStop: CGRect {
        CGRect(x: frame.minX + stopInDock.minX, y: frame.maxY - stopInDock.maxY,
               width: stopInDock.width, height: stopInDock.height)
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
        // Keep the final draft at its height until it is edited.
        if isVisible, frame.width == size.width, !voice.listening, !said.isEmpty, model.text == said { size.height = max(size.height, frame.height) }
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
            mousePress = (worker.pendingQuestion, e.timestamp)
        }
        handlingMouse = true
        defer {
            handlingMouse = false
            if e.type == .leftMouseUp {
                if !held, let request = mousePress?.request, request == worker.pendingQuestion {
                    if model.reviewedQuestion != nil, firstResponder !== self { model.reviewedQuestion = nil }
                    reviewIfFocused()
                }
                mousePress = nil
            }
        }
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

    func windowDidBecomeKey(_ n: Notification) {
        model.hasKeyboard = true
        if picker.givingBack, worker.pointing.item != nil { typeHere() }
    }

    /// An empty bar goes away when the user goes elsewhere, or is a pill again; what they typed or said is kept.
    func windowDidResignKey(_ n: Notification) {
        pausedPress = nil
        model.hasKeyboard = false
        if model.reviewedQuestion != nil { model.reviewedQuestion = nil }
        guard !picker.givingBack else { return }
        leftAt = Date()
        keepSpoken()
        if worker.pointing.choosing, worker.pointing.cancelAdjustment() { picker.hide(); return }
        if worker.pointing.item != nil {
            if worker.pointing.choosing { finishChoosing() }
            return
        }
        if worker.pointing.armed { dismissPoint() }
        if case .paused = worker.phase, model.text.isEmpty, !voice.listening { model.opened = false }
        if worker.phase == .idle, isVisible { orderOut(nil) }
        fold()
    }

    override func sendEvent(_ e: NSEvent) {
        // What Hansom posts itself never answers its own question.
        if [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp].contains(e.type), e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Hands.tag { return }
        if [.flagsChanged, .leftMouseDown, .rightMouseDown].contains(e.type) { (answerPress, pausedPress) = (nil, nil) }
        if [.keyDown, .keyUp].contains(e.type), model.reviewedQuestion != nil {
            guard e.windowNumber == windowNumber, let cg = e.cgEvent else { return }
            let released = e.type == .keyUp
            let source = cg.getIntegerValueField(.eventSourceUnixProcessID)
            let physical = source == 0 || (!released && CGEventSource.keyState(.hidSystemState, key: e.keyCode))
            if reviewKey(e.keyCode, flags: e.modifierFlags, repeat: !released && e.isARepeat,
                         time: e.timestamp, physical: physical, source: source, released: released, edit: e) { return }
        }
        if [.keyDown, .keyUp].contains(e.type), pausedKey(e) { return }
        // Whatever the user does now, they decide: Return and Send still send.
        if [.keyDown, .leftMouseDown, .rightMouseDown].contains(e.type) { calm() }
        // The second click on Stop is not for the New Task that has come there.
        if e.type == .leftMouseDown, e.clickCount > 1, now() < worker.endedAt + 0.5 { return }
        // Nor is the second click on a cross a yes, however slow a double-click this Mac allows.
        if e.type == .leftMouseDown, e.clickCount > 1, lists { return }
        if [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(e.type) { return mouse(e) }
        guard e.type == .keyDown else { return super.sendEvent(e) }
        if waitingForEditor, e.keyCode != 53 {
            typed.append(e)
            return replayEdits()
        }
        if listKey(e) { return }
        let enter = [36, 76].contains(e.keyCode), more = enter && !e.modifierFlags.isDisjoint(with: [.shift, .option])
        if worker.pointing.armed, enter && !more { return send() }
        if worker.pointing.active, e.keyCode == 53 { return dismissPoint() }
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
        case .answer where model.folded, .submitted where model.folded, .problem where model.folded, .stopped where model.folded: folded
        default: full
        }
    }

    @ViewBuilder private var pill: some View {
        // The worker takes the click on Stop.
        if model.side {
            docked(paused: false) {
                TimelineView(.periodic(from: worker.started, by: 1)) { t in
                    let text = says(t.date)
                    step(text, lines: 2).help(text)
                }
            }
        } else {
            small {
                Face(mood: .working, size: 22)
                TimelineView(.periodic(from: worker.started, by: 1)) { t in
                    let says = Text(says(t.date)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    ViewThatFits(in: .horizontal) {
                        if let howTo, Status.isWait(worker.doing) { HStack(spacing: 8) { says; Text(howTo).font(.system(size: 12)).foregroundStyle(Color.hint).lineLimit(1) } }
                        says
                    }
                }
                Spacer(minLength: 0)
                time.frame(minWidth: 26, alignment: .trailing)
                Text("Stop").modifier(Filled.Look(quiet: true)).accessibilityAddTraits(.isButton).accessibilityAction(.default, worker.stop)
            }
        }
    }

    private func says(_ now: Date) -> String { Status.working(worker.doing, waited: now.timeIntervalSince(model.doingAt), changing: model.changing) }

    /// How to change the task by voice, when that is set up.
    private var howTo: String? { voice.model == .ready ? worker.setup.settings.talk.map { "Hold \($0.text) to change" } : nil }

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
        case .answer(let text, _), .submitted(let text, _), .problem(let text, _, _): text
        default: worker.earlier ?? ""
        }
        return Answer.plain(all).split(separator: "\n").first.map(String.init) ?? ""
    }

    @ViewBuilder private func paused(_ goesOn: Int?) -> some View {
        let says = goesOn.map { "Continues in \($0) s" } ?? "Paused", at = stoppedAt
        if model.side {
            docked(paused: true) {
                if goesOn != nil { step(says, lines: 1, pale: true) } else if let at { step(at, lines: 2, pale: true).help(at) }
                Button(action: bar.change) { Text("Change…").frame(maxWidth: .infinity) }.buttonStyle(Filled(quiet: true, wide: true))
                Button(action: bar.continueTask) { Text(bar.pauseKeyHints ? "Continue  ↩" : "Continue").frame(maxWidth: .infinity) }.buttonStyle(Filled(wide: true))
            }
        } else {
            small {
                Face(mood: .paused, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(says).font(.system(size: at == nil ? 13 : 12, weight: .medium).monospacedDigit()).lineLimit(1)
                    if let at { step(at, lines: 1, pale: true).help(at) }
                }
                Spacer(minLength: 0)
                Button("Change…", action: bar.change).buttonStyle(Filled(quiet: true))
                Button(bar.pauseKeyHints ? "Continue  ↩" : "Continue", action: bar.continueTask).buttonStyle(Filled())
                Button(bar.pauseKeyHints ? "Stop  Esc" : "Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
            }
        }
    }

    /// The step it was at, if there is one to name.
    private var stoppedAt: String? {
        let all = Status.paused(worker.doing), sign = "Paused at: "
        return all.hasPrefix(sign) ? String(all.dropFirst(sign.count)) : nil
    }

    private func step(_ text: String, lines: Int, pale: Bool = false) -> some View {
        Text(text).font(.system(size: 11, weight: pale ? .regular : .medium).monospacedDigit()).foregroundStyle(pale ? Color.hint : .primary).lineLimit(lines)
    }

    /// The row with Stop stays at the anchored edge when the step wraps or pause controls appear.
    private func docked(paused: Bool, @ViewBuilder _ parts: () -> some View) -> some View {
        let row = HStack(spacing: 0) {
            if paused { step("Paused", lines: 1).fixedSize() } else { time.minimumScaleFactor(0.8) }
            Spacer(minLength: 0)
            Button(bar.pauseKeyHints ? "Stop  Esc" : "Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("taskDock")) }) { bar.stopInDock = $0 }
        }.lineLimit(1)
        return VStack(alignment: .leading, spacing: 4) {
            if bar.dockAtTop { row }
            parts()
            if !bar.dockAtTop { row }
        }.padding(.horizontal, 10).padding(.vertical, 9).frame(width: 116)
            .fixedSize(horizontal: false, vertical: true).coordinateSpace(name: "taskDock")
    }

    /// The pill of an answer at the side.
    private func upright(_ height: Double, @ViewBuilder _ parts: () -> some View) -> some View {
        VStack(spacing: 0, content: parts).padding(.top, 11).padding(.bottom, 8).frame(width: 44, height: height)
    }

    /// Always as wide, so that Stop stays under the pointer when a touched mouse pauses it.
    private func small(@ViewBuilder _ parts: () -> some View) -> some View {
        HStack(spacing: 8, content: parts).padding(.leading, 12).padding(.trailing, 4).frame(width: 430, height: 32)
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            if replies && !worker.pointing.active {  // read first, then the field to answer in
                // Between the face and the x, or under them; one view, so an answer that was scrolled stays where it is.
                VStack(alignment: .leading, spacing: 10) { block; turnedOff }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(model.side ? EdgeInsets(top: 34, leading: 0, bottom: 0, trailing: 0) : EdgeInsets(top: 0, leading: indent, bottom: 0, trailing: 28))
                    .overlay(alignment: .topLeading) { face }.overlay(alignment: .topTrailing) { icon("xmark", "Close", bar.leaveForGood).padding(.trailing, -6) }
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1).padding(.leading, -18).padding(.trailing, -14).padding(.vertical, 2)
            }
            if worker.pointing.active || !worker.pointing.message.isEmpty {
                PointedItemRow(pointing: worker.pointing, canChangeTask: worker.canUsePointInTask, clear: bar.dismissPoint,
                               repick: bar.adjustPoint, searchImage: bar.searchPoint,
                               recover: {
                                   worker.pointing.recover(settings: worker.setup.settings) { bar.settings(.model) }
                                   if worker.pointing.choosing { bar.showPicker() }
                               })
            }
            if !worker.pointing.choosing, (!decides || worker.pointing.item != nil), !worker.pointing.armed || worker.pointing.preparing {
                Beside(low: true) {
                    HStack(alignment: .top, spacing: 10) {
                        if !replies { face }
                        if voice.listening { words } else {
                            Field(text: Binding(get: { bar.input }, set: { bar.input = $0 }), hint: hint, most: Self.lines, send: bar.send)
                                .background(alignment: .leading) { if bar.input.isEmpty { Text(hint).font(.system(size: 18)).foregroundStyle(Color.hint).fixedSize().accessibilityHidden(true) } }.padding(.vertical, 1)
                        }
                    }
                    HStack(spacing: 2) {
                        if !voice.listening, !worker.pointing.active {
                            if worker.canChooseGuides, !worker.setup.settings.guides.allowed.isEmpty {
                                GuidePicker(guides: worker.setup.settings.guides, settings: worker.setup.settings)
                            }
                            icon("scope", "Pick on Screen", bar.armPoint)
                                .accessibilityHint("Draw a rectangle around what you want to ask about or find.")
                        }
                        if voice.listening { icon("mic.circle.fill", "Stop Listening", color: Color(nsColor: Face.amberColor)) { bar.heard(start: false) }.disabled(voice.transcribing) } else if !search, voice.model == .ready { icon("mic", "Speak", bar.listen) } else if !worker.pointing.active, worker.phase == .idle, !sends {
                            icon("mic", "Set Up Voice…") { bar.settings(.voice) }
                        }
                        if worker.pointing.item != nil {
                            Button(pointAction, action: bar.send).buttonStyle(Filled()).padding(.leading, 4)
                                .help(worker.pointing.mode == .ask && worker.pointing.destination == .hansom && worker.setup.settings.filledIn ? "Ask using " + worker.setup.settings.guideProvider : pointAction)
                                .disabled(worker.pointing.pending != nil || (worker.pointing.mode == .ask && worker.pointing.visual == nil) ||
                                          ((worker.pointing.mode != .ask || worker.pointing.destination != .hansom) && bar.inputWords.isEmpty && !voice.listening))
                        } else if sends { Button("Send") { voice.listening ? bar.heard(start: true) : bar.send() }.buttonStyle(Filled()).disabled(worker.pointing.pending != nil).padding(.leading, 4) } else if finished { Button("New Task", action: bar.new).buttonStyle(Filled(quiet: true)).padding(.horizontal, 4) }
                        if !worker.pointing.active, worker.phase == .idle, !sends {
                            if model.update { Button("Update") { NSApp.sendAction(#selector(App.showUpdates), to: NSApp.delegate, from: nil) }.buttonStyle(Filled(small: true)).padding(.horizontal, 4) }
                            if model.recent { icon("clock.arrow.circlepath", "Recent", { bar.list(!bar.lists) }) }
                            icon("gearshape", "Settings") { bar.settings(nil) }
                        }
                        if finished, !replies { icon("xmark", "Close", bar.leaveForGood) }
                    }.padding(.trailing, finished || !sends ? -6 : 0)
                }.padding(.leading, replies ? indent : 0)
            }
            if worker.canChooseGuides, !worker.pointing.active, !worker.setup.settings.guides.selected.isEmpty {
                GuideSelectionRow(guides: worker.setup.settings.guides, settings: worker.setup.settings)
            }
            if let problem = voice.problem {
                row(sign: "mic.slash.fill", problem) {
                    solve(voice.fix)
                }
            }
            if !replies && !worker.pointing.active { block; turnedOff }
            if bar.lists { earlier }
        }
        .padding(.vertical, 14).padding(.leading, 18).padding(.trailing, 14).frame(width: model.side ? 340 : 600)
    }

    private var earlier: some View {
        VStack(spacing: 4) {
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
            if let message = model.deletionProblem {
                HStack {
                    Text(message).font(.callout)
                    Button("Retry", action: bar.retryDeletion)
                }.padding(.vertical, 4)
            }
            ScrollViewReader { to in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(days, id: \.lowerBound) { day in
                            Text(model.earlier[day.lowerBound].day).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.hint).padding(.leading, 8).frame(height: Self.day, alignment: .bottomLeading)
                            // Only rows of one height in it: with others it guesses, and shows other rows than those that are there.
                            LazyVStack(spacing: 0) { ForEach(model.earlier[day], id: \.id, content: row) }.frame(height: Double(day.count) * Self.row, alignment: .top)
                        }
                    }.padding(.trailing, 10)
                }.frame(height: listHeight(max(min(320, bar.tallest - 70), 2 * Self.row))).onChange(of: model.chosen) { _, id in if let id { to.scrollTo(id) } }.padding(.trailing, -10)  // the scroll bar is at the edge, and not on the crosses
            }
        }.padding(.leading, -8).padding(.trailing, -4)
    }

    private func row(_ session: Session) -> some View {
        HStack(spacing: 4) {
            Button { bar.open(session) } label: {
                Text(session.line).font(.system(size: 13)).lineLimit(1).frame(maxWidth: .infinity, minHeight: Self.row, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(model.chosen == session.id ? .isSelected : [])
            if model.sure == session.id { Button("Delete") { bar.delete(session) }.buttonStyle(Filled(small: true, red: true)).accessibilityLabel("Delete “\(session.title)”") } else { icon("xmark", "Delete “\(session.title)”") { bar.delete(session) } }
        }
        .frame(height: Self.row).padding(.leading, 8).padding(.trailing, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(model.chosen == session.id ? 0.12 : model.over == session.id ? 0.07 : 0)))
        .onHover { on in
            if on { model.over = session.id } else if model.over == session.id {
                model.over = nil
                if model.sure == session.id { model.sure = nil }
            }
        }
    }

    static let row = 28.0, day = 22.0

    private var days: [Range<Int>] {
        let starts = model.earlier.indices.filter(bar.startsDay)
        return zip(starts, starts.dropFirst() + [model.earlier.count]).map { $0..<$1 }
    }

    /// As high as what is in it. What does not fit scrolls, and half a row at the end tells of it.
    private func listHeight(_ most: Double) -> Double {
        var high = 0.0
        for i in model.earlier.indices {
            let next = high + (bar.startsDay(i) ? Self.day : 0) + Self.row
            if next > most { return high + (bar.startsDay(i) ? 0 : -Self.row / 2) }
            high = next
        }
        return high
    }

    /// What is under an answer begins where that does: beside the face, or under it.
    private var indent: Double { model.side ? 0 : 34 }

    private var face: some View { Face(mood: mood, calls: model.calls, hears: voice.hears, level: voice.level) }

    /// There is something to read before the next words.
    private var replies: Bool {
        switch worker.phase {
        case .answer, .submitted, .problem: true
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
        let status = voice.transcribing ? "Transcribing…" : voice.hears ? "Listening…" : "Starting microphone…"
        return Fits(most: Self.lines, end: true) {
            Text(bar.input.isEmpty ? status : bar.input).font(.system(size: 18)).foregroundStyle(bar.input.isEmpty ? Color.hint : Color(nsColor: .textColor))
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
    private var pointAction: String {
        switch worker.pointing.mode {
        case .ask: return worker.pointing.destination == .hansom ? "Ask" : "Open chat"
        case .search: return "Search Google"
        case .edit: return "Preview edit"
        case .task: return "Resume"
        }
    }
    private var search: Bool { worker.pointing.item != nil && worker.pointing.mode == .search }
    private var sends: Bool { !isPaused && (voice.listening || !bar.inputWords.isEmpty) }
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
        if worker.pointing.item != nil { return worker.pointing.hint }
        switch worker.phase {
        case .idle: return "What should I do on your Mac?"
        case .answer:
            if worker.startsFreshFromHistory { return "New task. This answer stays on your Mac." }
            return worker.goesOn ? "Ask a follow-up" : "What should I do on your Mac?"
        case .problem: return "Ask again, or something else"
        case .submitted, .stopped: return "What next?"
        default: return "Add or change something"
        }
    }

    @ViewBuilder private var block: some View {
        switch worker.phase {
        case .idle, .working: EmptyView()
        case .stopped: if let earlier = worker.earlier { answer(earlier) } else { row("Stopped.") {} }  // also when the request is back in the field
        case .paused:
            row(waits) {
                Button(bar.inputWords.isEmpty && !voice.listening ? (bar.pauseKeyHints ? "Continue  ↩" : "Continue") : "Send") { voice.listening ? bar.heard(start: true) : bar.send() }.buttonStyle(Filled()).disabled(worker.pointing.pending != nil || worker.correctionProblem != nil && bar.inputWords.isEmpty)
                Button(bar.pauseKeyHints ? "Stop  Esc" : "Stop", action: worker.stop).buttonStyle(Filled(quiet: true))
            }
        case .asking(let words):
            if let request = worker.pendingQuestion {
                let hasKeyboard = model.reviewedQuestion == request
                let no = worker.host == nil ? "No" : "End Session"
                let yes = worker.host == nil ? "Yes" : "Allow Access"
                asks(words) {
                    HStack(spacing: 8) {
                        Button(hasKeyboard ? no + "  Esc" : no) { bar.answerButton(false, for: request) }.buttonStyle(Filled(quiet: true))
                        Button(hasKeyboard ? yes + "  ↩" : yes) { bar.answerButton(true, for: request) }.buttonStyle(Filled(quiet: !hasKeyboard))
                    }
                }
            }
        case .answer(let text, _):
            answer(text)
        case .submitted(let text, let cells):
            row(text) { if cells != nil { copyCells } }
        case .problem(let text, let fix, let cells):
            row(text) {
                if cells != nil { copyCells }
                if worker.earlier != nil { Button("Last Answer", action: worker.showLast).buttonStyle(Filled(quiet: true)) }
                solve(fix)
            }
        }
    }

    private var waits: String {
        if let problem = worker.correctionProblem { return problem }
        if let redirect = model.redirect, let left = redirect.left { return Status.sends(left, rests: redirect.rests) }
        if model.redirect != nil { return model.held ? "Paused. Let go to change the task." : "Paused. Reading the last words." }
        return model.unheard ? "Paused. Nothing was heard." : Status.paused(worker.doing)
    }

    private var copyCells: some View {
        Button(model.copied ? "Copied" : "Copy cells") { bar.copyCells() }
            .buttonStyle(Filled(quiet: true, small: true))
            .help("Copy the cells for you to paste into your spreadsheet.")
    }

    private func answer(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Answer(text: text, most: bar.tallest)
            Group {
                if case .answer = worker.phase, bar.cells != nil {
                    HStack {
                        Text("Paste into your spreadsheet.")
                        Spacer(minLength: 4)
                        copyCells
                    }
                } else if case .answer = worker.phase, model.asksWhy {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) { Text("What went wrong?").fixedSize().padding(.trailing, 8); whys; Spacer(minLength: 0); signs(text) }
                        whys
                    }
                } else {
                    HStack(spacing: 0) {
                        if case .answer = worker.phase, let task = worker.task { took(task) }
                        if case .stopped = worker.phase { Text("Stopped. This is the last answer.") }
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

    private func icon(_ sign: String, _ name: String, color: Color = .hint, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sign).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).frame(width: 24, height: 24).contentShape(Rectangle())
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

    /// The harness wraps an entire literal answer in a TSV fence. Slice only its two delimiters.
    static func cells(_ text: String) -> String? {
        let bytes = text.utf8, start = "```tsv\n".utf8, end = "\n```".utf8
        guard bytes.starts(with: start), bytes.suffix(end.count).elementsEqual(end), bytes.count >= start.count + end.count else { return nil }
        return String(decoding: bytes.dropFirst(start.count).dropLast(end.count), as: UTF8.self)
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
        if let last, last.text.utf8.elementsEqual(text.utf8) { return last.styled }
        let styled = style(text)
        last = (text, styled)
        return styled
    }
    nonisolated(unsafe) private static var last: (text: String, styled: NSAttributedString)?

    private static func style(_ text: String) -> NSAttributedString {
        if let cells = cells(text) {
            return NSAttributedString(string: cells, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: NSColor.labelColor])
        }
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
    var quiet = false, small = false, red = false, wide = false
    func makeBody(configuration c: Configuration) -> some View { c.label.modifier(Look(quiet: quiet, small: small, red: red, wide: wide)).opacity(c.isPressed ? 0.7 : 1) }

    struct Look: ViewModifier {
        var quiet: Bool, small = false, red = false, wide = false

        func body(content: Content) -> some View {
            content.font(.system(size: small ? 11 : 13, weight: .medium)).foregroundStyle(red ? Color.white : quiet ? .primary : .grey(1, dark: 0.11))
                .padding(.horizontal, small ? 9 : 12).frame(height: small ? 20 : 24).fixedSize(horizontal: !wide, vertical: true)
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
