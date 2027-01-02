import AppKit

/// One task at a time: tells the harness what is on the screen, does what it
/// asks, follows the work from app to app and stops when the user takes over.
/// Main thread only.
final class Worker: ObservableObject {
    enum Phase: Equatable {
        case idle, working
        /// It goes on by itself in so many seconds; nil: it waits for Continue.
        case paused(goesOn: Int?)
        case asking(String)
        case submitted(String, cells: String? = nil)
        case answer(String, cells: String? = nil), problem(String, fix: Fix? = nil, cells: String? = nil), stopped
    }
    /// What solves a problem: a page of the settings, or a permission of macOS.
    enum Fix: Equatable { case page(SettingsView.Page), allow(String) }

    @Published var phase = Phase.idle {
        didSet {
            if case .asking = phase { questionNumber += 1 }
            if case .paused = phase {
                if pauseBeganAt == nil { pauseBeganAt = ProcessInfo.processInfo.systemUptime }
            } else { pauseBeganAt = nil }
        }
    }
    private(set) var pauseBeganAt: Double?
    private(set) var stopEscapeAt: CGEventTimestamp?
    // Even identical wording, or a reused harness id, needs a new review.
    private var questionNumber = 0
    var pendingQuestion: Int? { if case .asking = phase { questionNumber } else { nil } }
    let pointing = Pointing()
    private var correctedItem: PointedItem?
    @Published private(set) var correctionProblem: String?
    var canUsePointInTask: Bool {
        if case .paused = phase, let picked = pointing.item {
            return known && talksTo == connection && agent == nil && host == nil && picked.app == app
                && Self.pointNumber(picked, in: lists.last?.entries ?? []) != nil
        }
        return false
    }

    func correct(_ instruction: String, with item: PointedItem) throws {
        guard !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Refused("Describe what should change in the paused task.")
        }
        try item.recheck(ignoringPanel: pointing.panelNumber)
        guard canUsePointInTask else {
            throw Refused("The paused task can’t identify this control. Point to a visible button or field in the task’s window.")
        }
        ask(instruction, in: item.app, point: item)
    }

    private static func pointNumber(_ item: PointedItem, in entries: [Entry]) -> Int? {
        let matches = entries.filter { item.node.same($0.node) && Reading.actionable.contains($0.element.role) }
        return matches.count == 1 ? matches[0].element.n : nil
    }
    @Published var doing = ""
    var started = Date()
    /// The pointer is on the bar: nothing counts down.
    var overBar: () -> Bool = { false }
    var pointed: (_ byUser: Bool) -> Void = { _ in }
    /// It is on Stop in the pill.
    var overStop: () -> Bool = { false }
    /// A task is over.
    var ended: () -> Void = {}

    let harness: Harness, setup: Setup
    private let hands = Hands()
    let input = UserInput()
    /// An app that this task needed and that the user has turned off.
    @Published private(set) var wants: URL?
    private var timer: Timer?
    /// macOS slows down apps that are not in front, and Hansom never is.
    private var awake: NSObjectProtocol?

    /// The app it works in. The harness never gets to see another one.
    var app: NSRunningApplication?
    private var eyes: Eyes?, lookingSince: Double?
    /// The last pictures without their pixels, by number, and the number the first one of this app has.
    private var seen: [Int: Picture] = [:], seq = 0, firstSeq = 0
    private var latest: Picture?, waiting: Picture?
    private var reading = false, readAgainAt = Double.infinity, tellAnyway = false
    private let readQueue = DispatchQueue(label: "hansom.reading")
    private var lists: [(id: String, entries: [Entry])] = [], listCount = 0
    private var list: (offscreen: Offscreen, size: [Int], secrets: [CGRect], window: AXNode?)?
    private var windowToken = 0
    private var firstList: (() -> Void)?

    private var readingFocus = false, focusAgain = false, stateSent: NSDictionary?
    private var held: [String] = [], lastRun: Int?  // the last step that was done
    /// Only a step that began with the app in front can be what brought another one forward.
    /// It did something in this task.
    var began: Bool { steps > stepsAtStart }
    private var mayFollow = false, steps = 0, stepsBefore = 0

    /// The agent that gave the task; nil: the user did.
    private(set) var agent: UUID?
    private(set) var host: HostSession?
    private var hostRequest: UUID?
    var composing: () -> Bool = { false }

    /// The harness knows a task that can go on.
    var known = false
    private var connection = ""
    /// Each conversation has a number. The last answer for the user, and the one it is from.
    private var talk = 0
    private(set) var last: (text: String, talk: Int, cells: String?)?
    /// Exact cells for recent local receipts. Task logs retain only the redacted receipt.
    private var receiptCells: [(session: UUID, task: UUID, cells: String)] = []
    /// What the last answer took.
    @Published private(set) var task: Usage.Task?
    /// The conversation, in Usage; and what was said in one that was opened again, which the harness does not know.
    private var session = UUID()
    private(set) var before: [[String]] = []
    private var restoredDestination: String?
    var startsFreshFromHistory: Bool {
        guard let restoredDestination else { return false }
        return before.isEmpty || restoredDestination != setup.settings.historyDestination || talksTo != connection
    }
    /// The next words are about the answer that is there.
    var goesOn: Bool { known || !before.isEmpty && !startsFreshFromHistory }
    /// What the harness said of the task under way; those that were stopped, until it has answered so many stops.
    private var spent: [String: Any] = [:]
    var record: Usage.Task?, late: [(task: Usage.Task, stops: Int)] = []
    /// What a follow-up that failed or was stopped was about.
    var earlier: String? { known && agent == nil && last?.talk == talk ? last?.text : nil }
    /// Whom it talks to: only here, never saved, because it has the key.
    private var talksTo: String { "\(setup.settings.connection)|\(setup.settings.signIns)|\(setup.settings.key)" }
    private var checks = 0, checked = "", listings = 0, listFor = ""
    /// Stops it has not answered: what comes before that answer is from before the stop.
    private var stops = 0
    private var ignoreMovesUntil = 0.0, stillSince = 0.0, pausedAt = Date()
    /// Paused by the user's own hand; because they went to the app it works in: then it goes on once they have left it.
    /// The last step that can bring an app forward, and whether an `open` is under way.
    private var steppedAt = 0.0, opening = false, stepsAtStart = 0
    /// They use the app it was asked from: a step in it would mix with that.
    private var goesOnThere = false, movedAt = 0.0
    /// The question, and what was selected when it was asked: a yes is for that only.
    private var question = 0, askedAt = 0.0, asked: [String]?
    /// The app the question was about: a yes is for no other.
    var askedIn: pid_t?

    init(setup: Setup, harness: Harness = Harness()) {
        (self.setup, self.harness) = (setup, harness)
        pointing.cancel = { [weak harness] in harness?.send(["type": "cancel_point"]) }
        input.told = { [weak self] in self?.user($0, event: $1) }
        input.ours = { [setup] in [setup.settings.shortcut, setup.settings.talk] }
        input.pointed = { [weak self] byUser in
            guard let self else { return }
            if byUser, case .paused = phase, app.map({ Behind.isBehind($0.processIdentifier) }) != true { stillSince = now() }  // a hand that rests on the mouse keeps it, however little it moves
            pointed(byUser)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            self?.cameForward(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        harness.got = { [weak self] in self?.got($0) }
        harness.gone = { [weak self] in
            guard let self else { return }
            if pointing.sentModelRequest { pointing.failed("The model connection closed. Try again.") }
            (known, stops, talk, late) = (false, 0, talk + 1, [])
            if setup.listing { (setup.listing, setup.noList) = (false, "Part of Hansom stopped working.") }
            if setup.model == .checking { setup.model = .problem("Part of Hansom stopped working. Try again.") }
            if busy, host == nil { end(.problem("Part of Hansom stopped working. Ask again to restart it.")) }
        }
    }

    /// A task is under way, also when it is paused.
    var busy: Bool {
        switch phase {
        case .working, .paused, .asking: return true
        default: return false
        }
    }

    // MARK: local host sessions

    @MainActor func hostCall(_ command: HostCommand, from client: UUID) async throws -> String {
        guard setup.settings.agents, setup.settings.hostControl, !setup.settings.settingUp else {
            throw Refused("Enable host control in Hansom Settings → Assistants first.")
        }
        if composing() {
            if host?.owner == client { stop() }
            throw Refused("The user is composing a correction.")
        }
        if case .start(let bundle) = command {
            setup.settings.guides.clear()
            guard !busy else { throw Refused("Hansom already has a task or session.") }
            setup.refresh()
            guard setup.allowed else { throw Refused("Complete Hansom’s Mac permissions in Settings.") }
            guard let binding = HostWindow(bundleID: bundle) else {
                throw Refused("Focus a supported text document in an allowed native editor. For an unsaved document, use TextEdit.")
            }
            forget()
            guard input.start() else {
                setup.needsInput = true
                throw Refused("Allow Input Monitoring in Hansom’s Mac permissions so you can take over.")
            }
            let session = HostSession(owner: client, surface: binding, permitted: { Agents.hostAllowed() })
            (agent, app, started, wants) = (client, binding.app, Date(), nil)
            askForDocumentAccess(session)
            timer = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            return "Session \(session.id.uuidString). Show the user code \(session.code) to match in Hansom. Call host_observe with the session ID."
        }
        guard let host, host.owner == client else { throw Refused("There is no host session of yours.") }
        if case .stop(let id) = command {
            guard id == host.id else { throw Refused("There is no host session of yours.") }
            stop()
            return "Host session stopped."
        }
        let id: UUID
        switch command {
        case .observe(let session), .act(let session, _, _): id = session
        default: throw Refused("Unknown host request.")
        }
        guard id == host.id, hostRequest == nil else { throw Refused("Session is unavailable or already processing a request.") }
        let request = UUID()
        hostRequest = request
        defer { if hostRequest == request { hostRequest = nil } }
        if case .observe = command {
            let until = now() + 30
            while self.host === host, case .asking = phase, now() < until { try await Task.sleep(for: .milliseconds(100)) }
        }
        guard self.host === host, phase == .working else { throw Refused("No current approval. Check the code in Hansom and the state of this session.") }
        let result: String = try await withCheckedThrowingContinuation { reply in
            readQueue.async { reply.resume(with: Result { try host.run(command, from: client) }) }
        }
        guard self.host === host, phase == .working, !composing(), Agents.hostAllowed() else { throw Refused("The session ended. An action already sent may have applied.") }
        return result
    }

    // MARK: start, stop, go on

    var canChooseGuides: Bool { !busy && agent == nil && host == nil && !setup.settings.hostOnly }

    /// The request about a selected picture during which the user went to another app.
    private var leftDuring: UUID?
    /// Brings the selection and its question back while the task made from them has done nothing yet.
    private var selection: (restore: (String) -> Void, steps: Int)?

    /// A question about a selected picture may become a task in the browser.
    var canResearchPoint: Bool { !busy && host == nil && !setup.settings.hostOnly && !setup.settings.settingUp }

    /// What the model saw in the selected picture. It never counts as the user's words.
    struct VisualResearch {
        let description: String
        /// The window still shows what the user pointed to.
        let current: Bool

        init?(_ description: String, current: Bool) {
            let plain = String(String.UnicodeScalarView(description.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
            let words = String(plain.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(600))
            guard !words.isEmpty else { return nil }
            (self.description, self.current) = (words, current)
        }
        var payload: [String: Any] { ["description": description, "current": current] }
    }

    /// The user's question about a selected picture needs the web: a new task, with their words as they are.
    func research(_ question: String, about description: String, from item: PointedItem, left: Bool = false) {
        guard !left else { return pointing.message = "You went to another app, so the search did not start. Send it again to start it." }
        guard canResearchPoint else { return pointing.message = "Hansom is busy. Ask again when it is done." }
        guard item.mayShow else { return pointing.message = "App access changed. Point again in an allowed app." }
        let current = (try? item.recheck(ignoringPanel: pointing.panelNumber)) != nil
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let visual = VisualResearch(description, current: current) else {
            return pointing.message = "Hansom could not tell what to look for. Ask again."
        }
        // From Finder, whose windows are not shown, when the source has changed: what is there now is not what they meant.
        guard let front = current ? item.app : .finder else { return pointing.message = "Point to the item again." }
        let kept = (pointing.keep(question), steps)
        forget()  // what was said before is about something else
        selection = kept
        ask(question, in: front, visual: visual)
    }

    /// A new task, a change to the one under way, or more after an answer.
    func ask(_ text: String, in front: NSRunningApplication, for agent: UUID? = nil, point: PointedItem? = nil, useGuides: Bool = false, visual: VisualResearch? = nil) {
        guard targetAvailable() else { return }
        let sameLocalTask = busy && known && self.agent == nil && host == nil && talksTo == connection
        let guides = useGuides && canChooseGuides && agent == nil && point == nil && !setup.settings.guides.selected.isEmpty
            ? setup.settings.guides.take(for: setup.settings.guideConnection) : []
        setup.settings.guides.clear()
        (correctedItem, correctionProblem) = (point, nil)
        pointing.clear()
        if visual == nil { selection = nil }
        if host != nil { stop() }
        self.agent = agent
        if talksTo != connection || startsFreshFromHistory { (known, before) = (false, []) }
        restoredDestination = nil
        let more = busy && known, current = busy ? app : nil
        if case .paused = phase {} else if busy { halt() }
        if more { if phase != .working { resumed() } } else {  // nothing of another conversation counts for this one
            note(.stopped)
            (started, spent) = (Date(), [:])
        }
        var request: [String: Any] = ["type": "task", "text": text, "new": !known, "before": known ? [] : before, "instead": phase == .stopped, "more": more]
        if !guides.isEmpty { request["guides"] = guides }
        if sameLocalTask, useGuides, agent == nil, point == nil { request["retain_guides"] = true }
        if let point { request["point_correction"] = point.content.referent }
        if let visual { request["visual_research"] = visual.payload }
        begin(request, in: current ?? front)
    }

    /// Continuing and correcting both belong to the task's existing app.
    func targetAvailable() -> Bool {
        guard busy, app?.isTerminated == true else { return true }
        if case .paused = phase {} else { halt() }
        end(.problem("The app Hansom was working in was closed. Open it, then ask again."))
        return false
    }

    func goOn() {
        guard !pointing.active, correctionProblem == nil else { return }
        guard case .paused = phase, let app else { return }
        guard targetAvailable() else { return }
        // What was said before stays with the provider and account it was said to.
        guard talksTo == connection else { return end(.problem("The AI model was changed during the task. Ask again.")) }
        resumed()
        begin(["type": "continue"], in: app)
    }

    private func begin(_ message: [String: Any], in app: NSRunningApplication) {
        setup.refresh()
        guard setup.settings.filledIn else { return end(.problem("The AI model is not set up yet. Do that in Settings, then ask again.", fix: .page(.model))) }
        guard setup.allowed else { return end(.problem("Hansom still needs a permission from macOS. Allow it, then ask again.", fix: missing)) }
        // One that is turned off is not looked at: the work starts in Finder, and the harness is told.
        let front = app, off = !Self.may(front), name = front.localizedName ?? "this app"
        guard let app = off ? NSRunningApplication.finder : front, Self.may(app) else {
            return end(front.bundleURL.map(Access.never) == true ? .problem("Hansom never uses \(name). Ask from another app.")
                       : .problem("\(name) is off for Hansom. Turn it on in Settings, or ask from another app.", fix: .page(.apps)))
        }
        (wants, stepsBefore) = (off && front.bundleURL.map(Access.never) == false ? front.bundleURL : nil, steps)
        guard input.start() else {
            setup.needsInput = true
            return end(.problem("Hansom also needs Input Monitoring, to pause when you touch the mouse or keyboard. Allow it in System Settings.", fix: missing))
        }
        do { try tellSettings() } catch { return end(.problem("Part of Hansom is missing. Install Hansom again.")) }
        Keys.readLayout()
        if message["new"] as? Bool == true {
            talk += 1
            if before.isEmpty { session = UUID() } else { last?.talk = talk }
            before = []
        }
        if record == nil {  // from here on the harness knows of it
            record = Usage.Task(at: started, settings: setup.settings)
            (record!.session, record!.agent) = (session, agent == nil ? nil : true)
        }
        harness.send(message.merging(["today": Date().formatted(date: .complete, time: .omitted), "off": off ? name : "", "browsers": Self.browsers, "apps": Access().names, "log": Harness.keep() != 0]) { a, _ in a })
        (known, connection, asked, ignoreMovesUntil) = (true, talksTo, nil, agent == nil ? now() + 1 : 0)  // the hand that pressed Return or Continue still moves
        (phase, doing, self.app, stepsAtStart, goesOnThere) = (.working, "Starting", app, steps, false)
        stayAwake()
        timer = timer ?? .scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        let ticket = hands.ticket
        if NSWorkspace.shared.frontmostApplication != .current { Behind.userIs(in: NSWorkspace.shared.frontmostApplication) }
        if Behind.isBehind(app.processIdentifier) { return work(in: app, grayAt: now() + 0.3) }
        bringForward(app, until: now() + 2) { [weak self] inFront in
            guard let self, ticket == hands.ticket else { return }
            if inFront {
                Behind.userIs(in: app)
                return work(in: app, grayAt: now() + 0.3)
            }
            halt()
            end(.problem("\(app.localizedName ?? "The app") did not come to the front. Click it, then ask again."))
        }
    }

    /// Those that are open: "my tabs" are there, and not in another one it may use.
    private static var browsers: String {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL.map(Opener.isBrowser) == true && $0.activationPolicy == .regular && may($0) }.compactMap(\.localizedName).joined(separator: ", ")
    }

    private static func may(_ app: NSRunningApplication) -> Bool { app.bundleURL.map(Access().allows) ?? Access().every }

    /// The user turns on the app that was missing, and the task goes on.
    func allow(_ app: URL, from front: NSRunningApplication) {
        setup.settings.access.set(Access.id(app), true)
        ask("I turned on \(app.deletingPathExtension().lastPathComponent) for you. Go on.", in: front)
    }

    /// The harness, running, with the settings as they are now.
    func tellSettings() throws {
        guard !setup.settings.hostOnly else { return }
        if !harness.running { try harness.start() }
        harness.send(setup.settings.forHarness)
    }

    /// Does the chosen model answer, and can it see?
    func checkModel() {
        guard setup.settings.picked, !setup.settings.hostOnly else { return }
        (checks, checked) = (checks + 1, talksTo)
        // Also without a key: the harness forgets the old one.
        do { try tellSettings() } catch { return setup.model = .problem("Part of Hansom is missing. Install Hansom again.") }
        guard setup.settings.filledIn else { return setup.model = .unknown }
        setup.model = .checking
        harness.send(["type": "check", "id": checks])
    }

    /// Which models does the provider offer?
    func listModels() {
        // Without its key, Bedrock would take the default sign-in of this Mac.
        guard setup.settings.provider != .bedrock || setup.settings.signedIn else { return setup.noList = "Sign in first." }
        guard setup.settings.provider == .bedrock || setup.settings.plan || !setup.settings.address.isEmpty else { return setup.noList = setup.settings.missing }
        guard (try? tellSettings()) != nil else { return setup.model = .problem("Part of Hansom is missing. Install Hansom again.") }
        (listings, listFor, setup.listing, setup.noList) = (listings + 1, setup.settings.asked, true, nil)
        harness.send(["type": "models", "id": listings])
    }

    private func bringForward(_ app: NSRunningApplication, until end: Double, asked: Bool = false, _ done: @escaping (Bool) -> Void) {
        if NSWorkspace.shared.frontmostApplication == app { return done(true) }
        if !asked {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        guard now() < end else { return done(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.bringForward(app, until: end, asked: true, done) }
    }

    /// By the user, or by a step of Hansom behind their windows.
    private func cameForward(_ app: NSRunningApplication?) {
        if let app, app != .current, let item = pointing.item { leftDuring = app == item.app ? nil : pointing.pending }
        guard host == nil, Behind.on, let app, app != .current else { return }
        guard busy, let working = self.app else { return Behind.userIs(in: app) }
        let id = app.processIdentifier, came = app == working && Behind.isBehind(id)
        // Else it is what the user just clicked, or launched: that can take a while.
        let slow = app.launchDate.map { $0.timeIntervalSinceNow > -10 } == true ? 10.0 : 2
        let mine = opening || now() < steppedAt + 2 && (app == working || now() > input.openedAt + slow)
        if phase == .working, opening || Behind.isBehind(working.processIdentifier), !Behind.hasUser(id), mine, now() > input.switchedAt + 1, Behind.giveBack(from: id, unless: { [input, began = now()] in input.switchedAt > began }) {
            hands.wakeAgain()
            if app != working, !opening, app.activationPolicy == .regular, Self.may(app) { work(in: app, grayAt: now() + 1) }  // a link in a mail, a file in Finder
            return
        }
        Behind.userIs(in: app)
        if came { visit() }
    }

    /// Visiting the task's app pauses it for the user. They may change what a question refers to.
    private func visit() {
        if case .asking = phase { resumed(); phase = .working }
        guard phase == .working else { return }
        pause(moved: false)
    }

    private func user(_ act: UserInput.Act, event: CGEvent) {
        if act == .escapedTwice {
            if busy { stopEscapeAt = event.timestamp }
            return stop()
        }
        if act == .clicked, event.getIntegerValueField(.mouseEventClickState) > 1, overBar() {
            let target = event.getIntegerValueField(.eventTargetUnixProcessID)
            if target == 0 || target == Int64(getpid()) { return }
        }
        if host != nil {
            if UserInput.endsHost(act, event: event, editor: app?.processIdentifier, overBar: overBar(), overStop: phase == .working && overStop(),
                                  hasKeyWindow: NSApp.keyWindow != nil, frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier) { stop() }
            return
        }
        if let app, Behind.isBehind(app.processIdentifier) {  // they work in another app
            switch (phase, act) {
            case (.working, .clicked) where overStop(): stop()
            case (.working, .clicked) where overBar(): break
            case (.paused, .clicked) where !overBar() && input.clicked == app.processIdentifier,
                 (.paused, .typed) where event.getIntegerValueField(.eventTargetUnixProcessID) == Int64(app.processIdentifier):
                pause(moved: false)
            case (.working, .clicked) where input.clicked == app.processIdentifier, (.asking, .clicked) where input.clicked == app.processIdentifier: visit()  // with Command held it stays behind
            default: break
            }
            return
        }
        if phase == .working, opening, Opener.macOSAsks { return }  // they answer macOS, and it goes on
        // They asked from the app they work in and go on there: nothing was done in it yet, or another one is being opened.
        let away = opening && self.app?.bundleURL.map(Opener.isBrowser) != true  // a new tab would get what they type
        if Behind.on, phase == .working, away || steps == stepsAtStart, !(act == .clicked && overStop()) {
            if act != .moved { goesOnThere = true } else if now() > ignoreMovesUntil { movedAt = now() }
            return
        }
        switch (phase, act) {
        case (.working, .moved): if now() > ignoreMovesUntil { pause(moved: true) }
        case (.working, .clicked) where overStop(): stop()
        case (.asking, .clicked) where !overBar() && isForAnotherApp(event): break  // the question waits
        case (.asking, .clicked) where !overBar(), (.asking, .typed) where app?.isActive == true && !NSApp.windows.contains(where: \.isKeyWindow):  // what the question is about may be another thing now
            resumed()
            phase = .working
            pause(moved: false)
        // The panel handles its own buttons and waits to distinguish a click from a drag.
        case (.working, .clicked) where overBar(): break
        case (.paused, .clicked) where overBar(): stillSince = now()
        case (.working, .acted): pause(moved: steps == stepsAtStart)
        case (.working, .typed), (.working, .clicked):
            pause(moved: false)
        case (.working, .escaped): pause(moved: false)
        case (.paused, .moved): stillSince = now()
        case (.paused, .typed), (.paused, .clicked):
            pause(moved: false)
        case (.paused, .acted):
            stillSince = now()
            if case .paused(_?) = phase, steps != stepsAtStart || composing() { phase = .paused(goesOn: nil) }
        case (.paused, .escaped): phase = .paused(goesOn: nil)
        default: break
        }
    }

    private func isForAnotherApp(_ click: CGEvent) -> Bool {
        let named = pid_t(exactly: click.getIntegerValueField(.eventTargetUnixProcessID)) ?? 0
        guard let app, let target = named > 0 ? named : Behind.app(at: click.location) else { return false }
        return target != app.processIdentifier
    }

    /// `moved`: only the mouse, so it goes on by itself once that is left alone.
    func pause(moved: Bool) {
        if host != nil { return stop() }
        if case .paused = phase, !moved { phase = .paused(goesOn: nil) }  // the user has something to say
        guard phase == .working else { return }
        halt()
        (pausedAt, stillSince, phase) = (Date(), now(), .paused(goesOn: moved ? 3 : nil))
    }

    func stop() {
        pointing.clear()
        guard busy else { return }
        if host != nil { return end(.stopped) }
        if case .paused = phase {} else { halt() }
        end(.stopped)
    }

    /// The next task is a new one.
    func forget() {
        restoredDestination = nil
        stop()
        (known, before, agent, phase) = (false, [], nil, .idle)
        readQueue.async { WakeUp.undo() }
    }

    /// The last answer again, with its conversation while the harness still has it.
    func showLast() {
        guard !busy, let last else { return }
        (known, agent, wants, phase) = (last.talk == talk && talksTo == connection, nil, nil, .answer(last.text, cells: last.cells))
    }

    /// What the user asked, the newest first; without logs, only the last one.
    func recent(_ most: Int) -> [Session] {
        var all = Usage(harness.logs).sessions(most)
        if let task, let last {
            let its = all.firstIndex { $0.id == task.session ?? task.id }
            if its.map({ all[$0].at < task.at }) != false { all.insert(Session(tasks: (its.map { all.remove(at: $0).tasks } ?? []) + [task], said: last.text), at: 0) }
        }
        return Array(all.prefix(most))
    }

    /// One of those again; false if it has no answer. More about it goes only to the provider it was said to.
    func show(_ old: Session) -> Bool {
        guard !busy else { return false }
        if let last, let task, (task.session ?? task.id) == old.id, old.tasks.last?.id == task.id, last.talk == talk, talksTo == connection {
            showLast()
            return true
        }
        let usage = Usage(harness.logs)
        func restored(_ text: String, for task: Usage.Task) -> (text: String, cells: String?) {
            let cells = receiptCells.first { $0.task == task.id }?.cells
            let missing = task.hadCells == true && cells == nil
            return (missing ? text + "\n\nThe cells were not saved in history." : text, cells)
        }
        if let latest = old.tasks.last, latest.end == .submitted || latest.end == .problem {
            guard let saved = usage.answer(latest) else { return false }
            let (receipt, cells) = restored(saved, for: latest)
            // A receipt can be read again; its original request should not be submitted again.
            (known, before, restoredDestination, agent, wants, session, last, task) = (false, [], nil, nil, nil, old.id, nil, latest)
            phase = latest.end == .submitted ? .submitted(receipt, cells: cells) : .problem(receipt, cells: cells)
            return true
        }
        let turns = old.turns(usage)
        guard let (took, saved) = turns.last else { return false }
        let (answer, cells) = restored(saved, for: took)
        (known, agent, wants, session, connection, last, task) = (false, nil, nil, old.id, talksTo, (answer, -1, cells), took)  // the harness has another one
        let current = Usage.Task(at: Date(), settings: setup.settings)
        restoredDestination = current.destination
        let tail = old.tasks.reversed().prefix { $0.canRestore(at: current) }
        let reusable = Set(tail.map(\.id))
        before = turns.filter { reusable.contains($0.task.id) }.map { [$0.task.text, $0.answer] }
        phase = .answer(answer, cells: cells)
        return true
    }

    /// Everything kept of it; true if it was the one that is shown or goes on.
    func delete(_ old: Session.Removal) throws -> Bool {
        let mine = task.map {
            ($0.session ?? $0.id) == old.id && ($0.log.map(old.logs.contains) ?? old.logs.isEmpty)
        } ?? (!busy && session == old.id)
        if mine, !busy { forget() }
        if mine { (last, task) = (nil, nil) }
        receiptCells.removeAll { $0.session == old.id }
        try Usage(harness.logs).deleteLogs(old.logs)
        return mine
    }

    /// The permission that is not there (any more), as far as macOS tells.
    private var missing: Fix? { !setup.control ? .allow("Accessibility") : !setup.screen ? .allow("ScreenCapture") : setup.allowed ? nil : .allow("ListenEvent") }

    /// For who does not see the screen.
    private func say(_ words: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func quit() {
        host?.revoke()
        hands.stop()
        hands.queue.sync {}
        readQueue.sync { WakeUp.undo() }
        harness.stop()
    }

    /// Nothing asked for before counts any more, here and in the harness.
    private func halt() {
        rest()
        if harness.running { stops += 1 }
        harness.send(["type": "stop"])
    }

    private func rest() {
        hands.stop()
        eyes?.stop()
        (eyes, lookingSince, waiting, firstList, readAgainAt, mayFollow) = (nil, nil, nil, nil, .infinity, false)
        maySleep()  // also when paused for long
    }

    /// None if the harness never saw the task.
    @discardableResult private func keep(_ task: Usage.Task, _ used: [String: Any]) -> Usage.Task? {
        guard let task = task.with(used) else { return nil }
        Usage(harness.logs).add(task)
        return task
    }

    /// `good`: none takes the vote back.
    func vote(_ good: Bool?, why: String? = nil) {
        guard task != nil else { return }
        (task!.good, task!.why) = (good, why)
        Usage(harness.logs).add(task!)
    }

    /// The task under way ends like this: into Usage, now or when the harness has answered its stop.
    @discardableResult private func note(_ p: Phase) -> Usage.Task? {
        guard var task = record else { return nil }
        record = nil
        if case .asking = phase { resumed() }
        var until = Date()
        if case .paused = phase { until = pausedAt }
        (task.took, task.end) = (max(0, until.timeIntervalSince(started)), Usage.Task.End(p))
        guard stops > 0, harness.running else { return keep(task, spent) }
        late.append((task, stops))
        return nil
    }

    private func end(_ p: Phase) {
        (correctedItem, correctionProblem) = (nil, nil)
        host?.revoke()
        (host, hostRequest) = (nil, nil)
        rest()
        // Only tasks with a log enter disk history; their cells never do.
        switch p {
        case .answer(_, let cells?), .submitted(_, let cells?), .problem(_, _, let cells?):
            if agent == nil, let kept = record, spent["log"] is String {
                record?.hadCells = true
                receiptCells.append((kept.session ?? kept.id, kept.id, cells))
                if receiptCells.count > 12 { receiptCells.removeFirst() }
            }
        default: break
        }
        let done = note(p)
        (seen, latest, lists, list) = ([:], nil, [], nil)  // nothing of the other app is held between tasks
        input.stop()
        timer?.invalidate()
        // An app that is off only matters when the answer is about it.
        var said = ""
        switch p {
        case .answer(let text, _), .submitted(let text, _), .problem(let text, _, _): said = text
        default: break
        }
        if let app = wants, steps > stepsBefore || !said.contains(app.deletingPathExtension().lastPathComponent) { wants = nil }
        if agent == nil {
            if case .answer(_, let cells) = p { (last, task) = ((said, talk, cells), done) }
            say(said.isEmpty ? "Stopped" : Answer.styled(AnswerSources(said).answer).string)
        }
        (timer, phase) = (nil, p)
        ended()
        if case .problem(let why, _, _) = p, let selection, selection.steps == steps { selection.restore(why) }
        selection = nil
    }

    /// Four times a second while a task is under way.
    private func tick() {
        if let host {
            if composing() || host.ended || !Agents.hostAllowed() || app?.isTerminated != false || app?.bundleURL.map(setup.settings.access.allows) != true { stop() }
            return
        }
        if busy, let app, !Self.may(app) {  // turned off in Settings meanwhile
            if case .paused = phase {} else { halt() }
            return end(.problem("\(app.localizedName ?? "The app") is now off for Hansom, so it stopped.", fix: .page(.apps)))
        }
        switch phase {
        case .working:
            eyes?.look()
            if opening, Opener.macOSAsks { doing = "macOS asks you: allow it?" }
            if now() >= readAgainAt { read() }
            tellState()
            if let since = lookingSince, now() > since + 10 {
                halt()
                setup.refresh()
                end(.problem("Hansom could not see the app. Check that it is allowed Screen Recording and Accessibility in System Settings.", fix: missing ?? .allow("ScreenCapture")))
            }
        case .paused where composing(): break
        case .paused(let shown?):
            if overBar() { stillSince = now() }
            let left = Int((stillSince + 3 - now()).rounded(.up))
            if left <= 0 { goOn() } else if left != shown { phase = .paused(goesOn: left) }
        default: break
        }
    }

    // MARK: from the harness

    private func got(_ m: [String: Any]) {
        let text = m["text"] as? String ?? ""
        switch m["type"] as? String {
        case "point_answer":
            let left = pointing.pending != nil && leftDuring == pointing.pending
            pointing.received(m, research: { [weak self] in self?.research($0, about: $1, from: $2, left: left) })
        case "stopped":
            stops = max(0, stops - 1)
            let used = m["used"] as? [String: Any] ?? [:]
            if late.isEmpty { return spent = used }
            for i in late.indices { late[i].stops -= 1 }
            late.filter { $0.stops <= 0 }.forEach { keep($0.task, used) }
            late.removeAll { $0.stops <= 0 }
        case "checked":
            guard m["id"] as? Int == checks, checked == talksTo else { return }  // changed since
            let problem = m["problem"] as? String
            (setup.model, setup.settings.works) = (problem.map(Setup.Model.problem) ?? .ok, problem == nil)
        case "models":
            guard m["id"] as? Int == listings else { return }
            (setup.listing, setup.noList) = (false, m["problem"] as? String)
            setup.settings.offered = (listFor, (m["models"] as? [[String: Any]] ?? []).map {
                Settings.Choice(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "")
            })
            if setup.settings.provider == .local {  // nothing to know or to type: the first one that is there, or why there is none
                if setup.noList != nil, now() < setup.opensUntil {
                    let runner = setup.settings.runner
                    return DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.setup.settings.provider == .local, self.setup.settings.runner == runner { self.listModels() } }
                }
                let there = setup.settings.offered.models
                guard let first = there.first else { return setup.model = .problem(setup.noList ?? "\(setup.settings.runner.name) has no model that can see pictures. Download one there, then try again.") }
                if !there.contains(where: { $0.id == setup.settings.model }) { setup.settings.model = first.id }
                if setup.model != .ok { checkModel() }
            }
        case _ where host != nil: break  // a planner reply cannot drive a host session
        case "end" where busy && stops == 0:  // else it ended just before the user said more
            spent = m["used"] as? [String: Any] ?? [:]
            let cells = m["cells"] as? String
            if m["ok"] as? Bool == true { return end(.answer(text.isEmpty ? "Done." : text, cells: cells)) }
            if m["ok"] as? Bool == false, m["outcome"] as? String == "submitted" {
                return end(.submitted(text.isEmpty ? "Save requested. The stored result is unverified." : text, cells: cells))
            }
            setup.refresh()
            end(.problem(text.isEmpty ? "Hansom stopped before the task was done. Ask again." : text, fix: missing ?? (text.localizedCaseInsensitiveContains("in Settings") ? .page(.model) : nil), cells: cells))
        case _ where stops > 0 || !busy: break
        case "capture" where phase == .working && m["first_seq"] as? Int == firstSeq:
            doing = "Checking the current view"
            eyes?.refresh()
        case "run": run(m)
        case "thinking": doing = "Thinking"
        case "say": doing = text
        case "ask": ask(m["id"] as? Int ?? 0, m["question"] as? String ?? "Continue?")
        default: break
        }
    }

    private func ask(_ id: Int, _ words: String) {
        guard let app else { return }
        let ticket = hands.ticket
        DispatchQueue.global().async { [weak self] in
            let deletes = words.range(of: "delete|backspace|trash|remove", options: [.regularExpression, .caseInsensitive]) != nil
            // Finder says for a moment what was selected before: ask until two answers are the same.
            let node = AXNode(pid: app.processIdentifier)
            var names = deletes ? node.selectedNames : []
            for _ in 0..<(deletes ? 4 : 0) {
                usleep(250_000)
                let before = names
                names = node.selectedNames
                if names == before { break }
            }
            DispatchQueue.main.async {
                guard let self, ticket == self.hands.ticket, self.phase == .working else { return }
                let about = !deletes ? "" : names.isEmpty ? "\nHansom can’t tell what is selected." : "\n" + names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and \(names.count - 3) more" : "")
                (self.question, self.asked, self.askedAt, self.pausedAt) = (id, deletes ? names : nil, now(), Date())
                self.askedIn = app.processIdentifier
                self.maySleep()  // it can take the user hours
                (self.doing, self.phase) = ("Waiting for your Yes or No", .asking(words + about))
                self.say(words + about)
            }
        }
    }

    /// The time it was paused or a question was open is the user's.
    private func resumed() {
        started += Date().timeIntervalSince(pausedAt)
        pausedAt = Date()
    }
    private func stayAwake() { awake = awake ?? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Working on a task") }
    private func maySleep() {
        awake.map(ProcessInfo.processInfo.endActivity)
        awake = nil
    }

    func askForDocumentAccess(_ session: HostSession) {
        (host, askedAt) = (session, now())
        let question = "Does code \(session.code) match your assistant? Let it read this document and edit at its selection for up to 10 minutes?\n\(session.surface.localName)"
        (doing, phase) = ("Waiting for your approval", .asking(question))
        say(question)
    }

    func answer(_ yes: Bool, for request: Int, beganAt: Double = now(), mouse: Bool = false) {
        // A click or key that was on its way before the question appeared is no yes.
        guard request == pendingQuestion, (!yes && !mouse) || min(beganAt, now()) > askedAt + 0.5 else { return }
        if let host {
            guard yes, host.approve() else { return stop() }
            stayAwake()
            (doing, phase) = ("Local assistant · \(host.surface.localName)", .working)
            return
        }
        if !yes { asked = nil }
        resumed()
        stayAwake()
        (phase, doing, ignoreMovesUntil) = (.working, yes ? "Continuing" : "Thinking", now() + 1)
        let ticket = hands.ticket, message: [String: Any] = ["type": "answer", "id": question, "yes": yes, "at": now()]
        // The bar must be out of the way first, or it is in front of the very button it allows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            guard ticket == hands.ticket else { return }
            // They may have answered from another app.
            guard let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier, !Behind.isBehind(app.processIdentifier) else { return harness.send(message) }
            bringForward(app, until: now() + 2) { [self] inFront in
                guard ticket == hands.ticket else { return }
                if inFront { return harness.send(message) }
                halt()
                end(.problem("\(app.localizedName ?? "The app") did not come to the front. Click it, then ask again."))
            }
        }
    }

    func pauseForPointClarification() {
        pause(moved: false)
        correctionProblem = "Paused. Point again or describe which item to use."
    }

    static func canStartCorrection(action: String, sameNode: Bool, sameApp: Bool, current: Bool) -> Bool {
        ["press", "focus", "type", "insert"].contains(action) && sameNode && sameApp && current
    }

    private func run(_ m: [String: Any]) {
        followNow()  // what the last press brought forward
        guard let app, let id = m["id"] as? Int, let action = m["do"] as? String else { return }
        let there = Behind.hasUser(app.processIdentifier)
        if there, action != "open", now() < movedAt + 0.5 { return pause(moved: true) }
        if goesOnThere, there, action != "open" || app.bundleURL.map(Opener.isBrowser) == true || (m["text"] as? String)?.hasPrefix("mailto:") == true { return pause(moved: false) }
        func number(_ key: String) -> Double? { (m[key] as? NSNumber)?.doubleValue }
        let frame = m["frame_seq"] as? Int ?? seq
        var job = Job(ticket: hands.ticket, action: action, pid: app.processIdentifier, text: m["text"] as? String)
        job.keys = m["keys"] as? [String] ?? (m["key"] as? String).map { [$0] } ?? []
        job.button = m["button"] as? String == "right" ? .right : m["button"] as? String == "middle" ? .center : .left
        job.count = m["count"] as? Int ?? 1
        job.lines = (Hands.lines(number("dx") ?? 0), Hands.lines(number("dy") ?? 0))
        job.confirmed = m["confirmed"] as? Bool ?? false
        job.passwordOnPage = list?.secrets.isEmpty == false
        if job.confirmed { (job.selection, asked) = (asked, nil) }
        // A step for the app before this one, or for a list that is gone.
        var stale = frame < firstSeq && action != "open"
        if job.confirmed, let askedIn, askedIn != app.processIdentifier { stale = true }
        if let token = m["window_token"] {
            job.window = list?.window
            stale = stale || job.window == nil || token as? Int != windowToken
        }
        if let n = m["n"] as? Int {
            job.entry = lists.first { $0.id == m["table"] as? String }?.entries.first { $0.element.n == n }
            stale = stale || job.entry == nil
        }
        stale = stale || seen[frame] == nil && (m["x"] ?? m["x1"]) != nil  // a point on a picture that is gone
        if let latest, let then = seen[frame] {
            for (x, y) in [("x", "y"), ("x1", "y1"), ("x2", "y2")] {
                guard let x = number(x), let y = number(y) else { continue }
                job.points.append(then.map.toGlobal(x, y))
                // Planned a while ago, and the screen looks different there now.
                stale = stale || now() - then.captured > 1.5
                    && (then.map != latest.map || latest.grid.differs(from: then.grid, near: (x, y), width: then.map.width, height: then.map.height))
            }
        }
        if let item = correctedItem {
            guard Self.canStartCorrection(action: action, sameNode: job.entry.map { item.node.same($0.node) } == true,
                                          sameApp: app == item.app, current: !stale && (try? item.recheck(ignoringPanel: pointing.panelNumber)) != nil) else {
                return pauseForPointClarification()
            }
        }
        let e = job.entry?.element
        let name = [m["label"] as? String ?? "", e?.ancestor ?? ""].first { !$0.isEmpty }
        doing = Self.words(action, name, job)
        mayFollow = !stale && !Behind.isBehind(app.processIdentifier) && NSWorkspace.shared.frontmostApplication == app
        steps += 1
        selection = nil
        if ["press", "click", "keys", "open"].contains(action) { steppedAt = now() }
        opening = action == "open" && !stale
        if stale { return reply(id, Outcome(error: "stale_target: the screen has changed")) }
        hands.queue.async { [hands] in
            let out = hands.run(job)
            DispatchQueue.main.async { self.finished(id, job, out) }
        }
    }

    private func finished(_ id: Int, _ job: Job, _ out: Outcome) {
        if job.ticket == hands.ticket, out.error == nil { correctedItem = nil }
        (held, opening) = (out.held, false)
        if ["press", "click", "keys", "open"].contains(job.action) { steppedAt = now() }
        if out.error?.hasPrefix("user_there") == true, let there = out.opened.flatMap({ NSRunningApplication(processIdentifier: $0) }), job.ticket == hands.ticket, Self.may(there) {
            app = there
            return visit()
        }
        if let off = out.off { (wants, stepsBefore) = (off, .max) }
        guard out.opened == nil || out.error != nil else {
            // Answered once the list of the opened app is sent, so that nothing is planned on the app before it.
            return follow(out.opened, until: now() + 4, ticket: job.ticket) { error in
                var out = out
                out.error = error
                self.reply(id, out)
            }
        }
        reply(id, out)
        mayFollow = mayFollow && out.error == nil && ["press", "click"].contains(job.action)
        // A press can bring another app forward by itself (a link in a mail), a moment later.
        let step = steps
        for delay in mayFollow ? [0, 0.3, 0.8, 1.5] : [] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if step == self.steps, job.ticket == self.hands.ticket { self.followNow() } }
        }
    }

    private func reply(_ id: Int, _ out: Outcome) {
        lastRun = id
        var m: [String: Any] = ["type": "result", "id": id, "ok": out.error == nil, "at": out.at]
        m["error"] = out.error
        if out.opened != nil, out.error == nil { m["app"] = app?.localizedName }
        harness.send(m)
        guard phase == .working else { return }
        // What it changed may show in the list and not in the picture.
        (readAgainAt, tellAnyway) = (min(readAgainAt, now() + 0.3), true)
        tellState()
    }

    /// Never the typed text: it can be private.
    static func words(_ action: String, _ name: String?, _ job: Job) -> String {
        let signs = ["cmd": "Command", "control": "Control", "option": "Option", "shift": "Shift", "delete": "Backspace"]
        switch action {
        case "press", "click", "focus": return name.map { "Pressing “\($0)”" } ?? "Clicking"
        case "type": return "Typing"
        case "insert": return "Inserting at the selection"
        case "keys": return "Pressing " + job.keys.map { signs[Keys.name($0) ?? $0] ?? $0.capitalized }.joined(separator: "+")
        case "scroll": return "Scrolling"
        case "open": return "Opening " + (job.text.map { URL(string: $0)?.host() ?? $0 } ?? "")
        default: return "Dragging"
        }
    }

    // MARK: following the work into another app

    private func work(in app: NSRunningApplication, grayAt: Double) {
        eyes?.stop()
        (self.app, firstSeq, lookingSince) = (app, seq + 1, now())
        (seen, latest, waiting, lists, list, stateSent, readAgainAt, mayFollow) = ([:], nil, nil, [], nil, nil, .infinity, false)
        eyes = Eyes(pid: app.processIdentifier, grayAt: grayAt, seen: { [weak self] picture in
            DispatchQueue.main.async {
                guard let self, self.app == app, self.eyes != nil else { return }
                self.waiting = picture
                self.read()
            }
        }, refused: { [weak self] in DispatchQueue.main.async { self?.stop() } })
        send(focus: nil, after: lastRun)  // before the first picture, so that the harness knows whose it is
        tellState()
    }

    /// The app now in front, when it is another one that Hansom may work in.
    private var other: NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication.flatMap {
            $0 != app && $0 != .current && $0.activationPolicy == .regular && Self.may($0) ? $0 : nil
        }
    }

    /// Once per press: what was planned on the app before is then refused.
    private func followNow() {
        guard mayFollow, phase == .working, let other else { return }
        mayFollow = false
        work(in: other, grayAt: now() + 1)
    }

    private func follow(_ opened: pid_t?, until end: Double, ticket: Int, then done: @escaping (_ error: String?) -> Void) {
        guard ticket == hands.ticket else { return done("stopped: the user took over") }
        if let other, other.processIdentifier == opened {
            work(in: other, grayAt: end)
            firstList = { done(nil) }
        } else if let opened, Behind.isBehind(opened), let new = NSRunningApplication(processIdentifier: opened), Self.may(new) {
            if new == app { return done(nil) }
            work(in: new, grayAt: end)
            firstList = { done(nil) }
        } else if opened == app?.processIdentifier, NSWorkspace.shared.frontmostApplication == app {
            done(nil)
        } else if now() < end {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.follow(opened, until: end, ticket: ticket, then: done) }
        } else {
            done("open_timeout: it did not come to the front")
        }
    }

    // MARK: to the harness

    /// The list goes with the picture it was read for; one at a time, and of
    /// waiting pictures only the newest. Without a new picture the list is read
    /// again: a browser fills it in after the page already shows.
    private func read() {
        guard !reading, let app, let eyes, let picture = waiting ?? latest else { return }
        let fresh = waiting != nil, must = tellAnyway, before = list?.secrets ?? []
        (reading, waiting, readAgainAt, tellAnyway) = (true, nil, .infinity, false)
        readQueue.async {
            WakeUp.app(app)
            let r = picture.gray ? Reading() : Reading(pid: app.processIdentifier, map: picture.map)
            let jpeg = fresh ? picture.jpeg(hiding: before + r.secrets) : nil
            DispatchQueue.main.async {
                self.reading = false
                if self.eyes === eyes { self.tell(picture, jpeg, r, must) }
                if self.waiting != nil { self.read() }
            }
        }
    }

    private func tell(_ picture: Picture, _ jpeg: Data?, _ r: Reading, _ must: Bool) {
        if let jpeg {
            seq += 1
            latest = picture
            latest?.image = nil
            (seen[seq], seen[seq - 32]) = (latest, nil)
            harness.send(["type": "frame", "seq": seq, "captured": picture.captured, "bytes": jpeg.count], bytes: jpeg)
        }
        let size = [picture.map.width, picture.map.height]
        let sameWindow = r.window.map { list?.window?.same($0) == true } ?? (list?.window == nil)
        if !sameWindow, r.window != nil { windowToken += 1 }
        let same = sameWindow && list?.offscreen == r.offscreen && list?.size == size && lists.last?.entries.map(\.element) == r.entries.map(\.element)
        if same {
            lists[lists.count - 1].entries = r.entries  // the window may have moved
        } else {
            listCount += 1
            lists = lists.suffix(7) + [("t\(listCount)", r.entries)]
        }
        list = (r.offscreen, size, r.secrets, r.window)
        var m: [String: Any] = ["type": "elements", "table": lists.last!.id, "frame_seq": seq, "frame": size]
        if r.window != nil { m["window_token"] = windowToken }
        if let correctedItem, correctedItem.app == app {
            m["pointed"] = Self.pointNumber(correctedItem, in: r.entries)
        }
        if same { m["unchanged"] = true } else {
            m["elements"] = r.entries.map(\.element.json)
            m["truncated"] = r.truncated
            m["offscreen"] = ["above": r.offscreen.above, "below": r.offscreen.below]
        }
        if jpeg != nil || !same || must { harness.send(m) }
        (lookingSince, readAgainAt) = (nil, min(readAgainAt, now() + (same ? 1 : 0.3)))
        firstList?()
        firstList = nil
    }

    /// Which app, what has the keyboard, what is held: when it changed, and after every step.
    private func tellState() {
        guard let app, eyes != nil else { return }
        if readingFocus { return focusAgain = true }
        (readingFocus, focusAgain) = (true, false)
        let after = lastRun
        DispatchQueue.global(qos: .userInitiated).async {
            let focus = Reading.focus(pid: app.processIdentifier)
            DispatchQueue.main.async {
                self.readingFocus = false
                if self.app == app, self.eyes != nil { self.send(focus: focus, after: after) }
                if self.focusAgain { self.tellState() }
            }
        }
    }

    private func send(focus: [String: String]?, after: Int?) {
        var m: [String: Any] = ["type": "state", "app": app?.localizedName ?? "", "first_seq": firstSeq, "held": held]
        m["after"] = after
        m["focus"] = focus
        if stateSent != m as NSDictionary { harness.send(m) }
        stateSent = m as NSDictionary
    }
}
