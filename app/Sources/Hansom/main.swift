import AppKit
import Carbon
import Combine
import SwiftUI

// Hansom: type a task, it works in the app in front of you.
//   HANSOM_ASK="task" Hansom    do one task at once, print every message, quit
//     HANSOM_CONTINUE=1         do not quit when it is paused
//   Hansom --mcp                see Agents.swift

final class App: NSObject, NSApplicationDelegate {
    let settings: Settings
    init(settings: Settings = Settings()) { self.settings = settings }
    lazy var setup = Setup(settings: settings)
    lazy var worker = Worker(setup: setup)
    let voice = Voice()
    lazy var bar = Bar(worker: worker, voice: voice, settings: { [weak self] in self?.show($0) })
    lazy var agents = Agents(worker: worker)
    var item: NSStatusItem!
    var window: NSWindow?, first: NSWindow?
    let tabs = NSTabViewController()
    var shortcutRefs: [EventHotKeyRef] = [], shortcutMonitors: [Any] = []
    /// The last ones that worked.
    var shortcuts: [Int: Shortcut] = [:]
    /// Runs out when a shortcut is held long enough to be meant for speaking.
    var holding: Timer?, closes = false
    /// Captured on Open key-down, including a lone modifier whose tap is
    /// recognized on release. A later question needs a new press.
    private var openQuestion: Int?
    private var openDown = false
    /// The one that is held while it listens.
    var talking: Shortcut?
    /// The last app in front that is not Hansom.
    var front: NSRunningApplication?
    var watching: Set<AnyCancellable> = []
    var signals: [DispatchSourceSignal] = []
    let testTask = ProcessInfo.processInfo.environment["HANSOM_ASK"]
    var exitCode: Int32 = 1

    func applicationDidFinishLaunching(_ n: Notification) {
        // One that is quitting still counts for a moment: macOS reopens an app before the old one is gone.
        var twins: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0 != .current } }
        for _ in 0..<30 where testTask == nil && !twins.isEmpty { usleep(100_000) }
        if testTask == nil, !twins.isEmpty { exit(0) }
        // Opened inside the download: macOS would forget what is allowed here.
        if testTask == nil, ["/Volumes/Hansom", "/AppTranslocation/"].contains(where: Bundle.main.bundlePath.contains) { return moveFirst() }
        signal(SIGPIPE) { _ in }  // a harness that is gone
        // Also when it is ended from outside, no key or mouse button may stay down.
        signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number) { _ in }  // not SIG_IGN: the harness would inherit that
            let s = DispatchSource.makeSignalSource(signal: number, queue: .main)
            s.setEventHandler { NSApp.terminate(nil) }
            s.resume()
            return s
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let button = item.button!
        (button.target, button.action, button.image) = (self, #selector(iconClicked), mark)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("Hansom")
        NSApp.mainMenu = mainMenu()
        if testTask == nil { _ = updates }
        registerShortcuts()
        noteFront(NSWorkspace.shared.menuBarOwningApplication)  // the one in front may be Hansom itself by now
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] in self?.noteFront($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication) }.store(in: &watching)
        bar.front = { [weak self] in self?.target }
        bar.usage = { [weak self] in self?.show(usage: $0) }
        if let testTask { return runTest(testTask) }
        Harness.clean()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in Harness.clean() }
        try? worker.tellSettings()  // so that the first task does not wait for it
        if voice.model == .ready { _ = voice.load() }  // macOS prepares the model anew for each build
        settings.changed = { [weak self] in
            // Once for a change of several at a time.
            guard let self else { return }
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settingsChanged), object: nil)
            perform(#selector(settingsChanged), with: nil, afterDelay: 0.2)
        }
        settings.$look.receive(on: DispatchQueue.main).sink { [weak self] _ in NSApp.appearance = self?.settings.appearance }.store(in: &watching)
        setup.refresh()
        if !setup.allowed || !settings.wasSetUp || settings.settingUp {
            settings.settingUp = true
            show(nil)
        } else {
            meetAgents()
            if !settings.works { worker.checkModel() }
            if !withTheMac {
                // An agent that opened it for a task is here by then.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if let self, agents.connections.isEmpty, worker.phase == .idle { ask() } }
            }
        }
        settings.$agents.sink { [weak self] in if let self { agents.on = $0 && !settings.settingUp } }.store(in: &watching)
    }

    /// It starts at login: nobody asked to see it.
    private var withTheMac: Bool {
        let e = NSAppleEventManager.shared().currentAppleEvent
        return e?.eventID == kAEOpenApplication && e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Not before the user has read about it, at the end of the first start.
    private func meetAgents() {
        agents.on = settings.agents
        if settings.agents, Bundle.main.bundlePath.contains("/Applications/") { settings.tellAgents() }  // not from a copy that will move
    }

    private func moveFirst() {
        let a = NSAlert()
        (a.messageText, a.informativeText) = ("Move Hansom to Applications first", "Click Quit. In Finder, drag Hansom into the Applications folder, then open it from there.")
        a.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        exit(0)
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if settings.settingUp { show(nil) } else { ask() }
        return false
    }

    /// "Quit & Reopen" of macOS does not always reopen it.
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        let e = NSAppleEventManager.shared().currentAppleEvent
        if settings.settingUp, setup.control, !setup.allowed, e?.eventID == kAEQuitApplication, e?.attributeDescriptor(forKeyword: kAEQuitReason) == nil { setup.comeBack() }
        return .terminateNow
    }

    func applicationWillTerminate(_ n: Notification) {
        agents.on = false
        worker.quit()
        if testTask != nil { exit(exitCode) }  // AppKit itself always exits with 0
    }

    func noteFront(_ app: NSRunningApplication?) {
        if let app, app != .current, app.activationPolicy == .regular { front = app }
    }

    var target: NSRunningApplication? {
        front.flatMap { $0.isTerminated ? nil : $0 } ?? .finder
    }

    // MARK: the bar and the menu-bar icon

    private let guide = Guide()

    @objc func ask() {
        if !setUpFirst() { bar.change() }
    }

    /// Before the first start is over, its window comes instead of the bar. It is over once the user has come to "ready".
    private func setUpFirst() -> Bool {
        setup.refresh()
        let atEnd = setup.done
        if !worker.busy, !setup.allowed || settings.settingUp && !atEnd {
            show(nil)
            return true
        }
        if atEnd { first?.close() }
        return false
    }

    /// The two shortcuts of the settings, from any app. The one for speaking only when there is a speech model.
    func registerShortcuts() {
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let keys = id.id == 1 ? app.settings.shortcut : app.settings.talk else { return noErr }
            GetEventKind(e) == UInt32(kEventHotKeyPressed) ? app.pressed(keys) : app.released(keys)
            return noErr
        }, 2, types, nil, nil)
        let ready = voice.$model.map { $0 == .ready }.removeDuplicates(), allowed = setup.$control.removeDuplicates()
        settings.$shortcut.combineLatest(settings.$talk, settings.$recording, ready.combineLatest(allowed)).sink { [weak self] open, talk, recording, state in
            guard let self else { return }
            shortcutMonitors.forEach(NSEvent.removeMonitor)
            shortcutRefs.forEach { UnregisterEventHotKey($0) }
            (shortcutMonitors, shortcutRefs) = ([], [])
            bar.model.reviewShortcut = nil
            (openDown, openQuestion) = (false, nil)
            item.button?.toolTip = "Hansom" + (open.map { ": \($0.text)" } ?? "")
            guard !recording else { return }
            for (id, keys) in [(1, open), (2, talk == open || !state.0 ? nil : talk)] {
                guard let keys else { continue }
                if keys.isSingle {
                    shortcuts[id] = keys
                    if state.1 { watch(keys) }  // before that macOS would ask
                    if id == 1, state.1 { bar.model.reviewShortcut = keys }
                    continue
                }
                var ref: EventHotKeyRef?
                let error = RegisterEventHotKey(UInt32(keys.key), UInt32(keys.modifiers), EventHotKeyID(signature: 0x544E_444D, id: UInt32(id)), GetApplicationEventTarget(), 0, &ref)
                if let ref { shortcutRefs.append(ref) }
                if error == noErr {
                    shortcuts[id] = keys
                    if id == 1 { bar.model.reviewShortcut = keys }
                } else {
                    // Do not show one that does nothing: back to the one before.
                    let before = shortcuts[id] == keys ? nil : shortcuts[id], name = id == 1 ? SettingsView.opens : SettingsView.talks
                    DispatchQueue.main.async {
                        self.settings.refused[name] = "Another app uses \(keys.text). Choose another shortcut."
                        if id == 1 { self.settings.shortcut = before } else { self.settings.talk = before }
                    }
                }
            }
        }.store(in: &watching)
    }

    /// A shortcut of one modifier key. With another key or a click it was meant for that: ⌥2, ⌥-click.
    /// macOS tells of it only with Accessibility.
    func watch(_ keys: Shortcut) {
        var down = false, alone = false
        let see = { [weak self] (e: NSEvent) in
            guard let self, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hands.tag else { return }
            let own = e.type == .flagsChanged && Int(e.keyCode) == keys.key
            if own, !down, Shortcut.isDown(e) {
                (down, alone) = (true, true)
                pressed(keys)
            } else if own {  // up, also when the left one is still down
                if alone { released(keys) }
                else if keys == settings.shortcut { (openDown, openQuestion) = (false, nil) }
                (down, alone) = (false, false)
            } else if alone, talking != keys {
                alone = false
                holding?.invalidate()
            } else if alone, !bar.isKeyWindow, e.window !== bar, ![.flagsChanged, .scrollWheel].contains(e.type) {  // a slow ⌥2
                (alone, talking) = (false, nil)
                bar.drop()
                if worker.phase == .idle { bar.orderOut(nil) }
            }
        }
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        shortcutMonitors += [NSEvent.addGlobalMonitorForEvents(matching: events, handler: see), NSEvent.addLocalMonitorForEvents(matching: events) { see($0); return $0 }].compactMap { $0 }
    }

    /// A tap opens the bar, or closes it when it was open. Holding listens until the keys are let go.
    func pressed(_ keys: Shortcut) {
        let opens = keys == settings.shortcut
        if opens {
            guard !openDown else { return }
            openDown = true
        }
        if opens, let request = worker.pendingQuestion {
            openQuestion = request
            holding?.invalidate()
            closes = bar.focusedQuestion == request
            if !keys.isSingle, !closes { bar.review(request) }
            return
        }
        closes = opens && bar.isKeyWindow
        if opens, !closes, !keys.isSingle { ask() }
        guard keys == settings.talk, voice.model == .ready, !settings.settingUp else { return }
        holding = .scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            guard let self, keys != settings.shortcut || worker.pendingQuestion == nil else { return }
            talking = keys
            bar.hold()
        }
    }

    func released(_ keys: Shortcut) {
        if keys == settings.shortcut { openDown = false }
        if keys == settings.shortcut, let request = openQuestion {
            openQuestion = nil
            if closes { bar.leaveReview(request) } else if keys.isSingle { bar.review(request) }
            return
        }
        if talking == keys {
            talking = nil
            return bar.release()
        }
        if talking == nil { holding?.invalidate() }
        if keys == settings.shortcut {
            if closes { bar.leave() } else if keys.isSingle { ask() }
        }
    }

    @objc func iconClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            item.menu = iconMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else if bar.isKeyWindow || Date().timeIntervalSince(bar.leftAt) < 0.3 { bar.leave() } else { ask() }  // this click may have taken the keyboard from it
    }

    func iconMenu() -> NSMenu {
        let m = NSMenu()
        for (title, action, key) in [("New Task", #selector(newTask), ""), ("Stop", #selector(stop), ""), ("Usage", #selector(showUsage), ""), ("Settings…", #selector(showSettings), ",")] where ["Usage", "Settings…"].contains(title) || (title == "Stop") == worker.busy {
            m.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
            guard title == "New Task", !settings.settingUp else { continue }
            let recent = bar.recentMenu()
            if recent.numberOfItems > 0 { m.addItem(withTitle: "Recent", action: nil, keyEquivalent: "").submenu = recent }
        }
        m.addItem(.separator())
        m.addItem(withTitle: "About Hansom", action: #selector(showAbout), keyEquivalent: "").target = self
        m.addItem(withTitle: "Check for Updates…", action: #selector(showUpdates), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Hansom", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return m
    }

    @objc func stop() { worker.stop() }
    @objc func newTask() { if !setUpFirst() { bar.new() } }

    static let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    /// The window macOS makes itself: icon, name and version.
    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.version: ""])  // without the build number
    }

    lazy var updates = Updates { [weak self] in self?.bar.model.update = $0 }
    @objc func showUpdates() { updates.show() }

    /// Never shown, but its keys work: copy and paste, and Command+comma.
    func mainMenu() -> NSMenu {
        let main = NSMenu(), own = NSMenu(), edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        own.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        own.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        own.addItem(withTitle: "Quit Hansom", action: #selector(NSApplication.terminate), keyEquivalent: "q").target = NSApp
        main.addItem(withTitle: "Hansom", action: nil, keyEquivalent: "").submenu = own
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    // MARK: settings

    @objc func settingsChanged() {
        if settings.works, setup.model == .ok { try? worker.tellSettings() } else { worker.checkModel() }
    }

    @objc func showSettings() { show(nil, forSetup: false) }

    private lazy var usage = UsageView.Model()
    private lazy var usageWindow: NSWindow = {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        (w.title, w.isReleasedWhenClosed, w.contentMinSize) = ("Usage", false, NSSize(width: 680, height: 420))
        w.contentView = NSHostingView(rootView: UsageView(model: usage, settings: settings) { [weak self] in self?.show(.general) })
        w.center()
        return w
    }()
    @objc func showUsage() { show(usage: nil) }
    func show(usage task: Usage.Task?) {
        usage.load(task)
        if bar.isVisible, !worker.busy { bar.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        usageWindow.makeKeyAndOrderFront(nil)
    }

    /// Task entry can open Welcome. The Settings command and a named preference page remain available during setup.
    func show(_ page: SettingsView.Page?, forSetup: Bool = true) {
        setup.refresh()
        let starts = forSetup && page == nil && (!setup.allowed || settings.settingUp), w = (starts ? first : window) ?? make(starts)
        if starts {
            window?.orderOut(nil)
            first = w
        } else {
            first?.orderOut(nil)
            window = w
        }
        if let page, let i = SettingsView.Page.allCases.firstIndex(of: page), !starts { tabs.selectedTabViewItemIndex = i }
        if bar.isVisible, !worker.busy { bar.orderOut(nil) }
        if setup.model == .unknown { worker.checkModel() }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(nil)  // not in the first field
    }

    private func make(_ starts: Bool) -> NSWindow {
        let check: () -> Void = { [weak self] in
            NSApp.keyWindow?.makeFirstResponder(nil)  // what is typed in a field counts
            self?.worker.checkModel()
            if let self, setup.model == .unknown, let missing = settings.missing { setup.model = .problem(missing) }
        }
        let list: () -> Void = { [weak self] in self?.worker.listModels() }
        func host(_ view: some View, _ title: String) -> NSViewController {
            let c = NSHostingController(rootView: view)
            (c.sizingOptions, c.title) = (.preferredContentSize, title)  // as high as what is on it
            return c
        }
        func welcome() -> NSViewController {
            host(Welcome(setup: setup, settings: settings, voice: voice, check: check, list: list, start: { [weak self] in
                self?.first?.close()
                self?.window?.close()
                self?.ask()
            }), "Welcome to Hansom")
        }
        if !starts {
            tabs.tabStyle = .toolbar
            for page in SettingsView.Page.allCases {
                let item = NSTabViewItem(viewController: host(SettingsView(page: page, setup: setup, settings: settings, voice: voice, check: check, list: list), page.rawValue))
                (item.label, item.image) = (page.rawValue, NSImage(systemSymbolName: page.sign, accessibilityDescription: nil))
                tabs.addTabViewItem(item)
            }
        }
        let w = NSWindow(contentViewController: starts ? welcome() : tabs)
        (w.styleMask, w.title, w.isReleasedWhenClosed) = ([.titled, .closable], starts ? "Welcome to Hansom" : SettingsView.Page.general.rawValue, false)
        w.toolbarStyle = .preference
        if starts { (w.titlebarAppearsTransparent, w.titleVisibility) = (true, .hidden) }
        // Next to an app in full screen, System Settings opens on another desktop: what to do goes there too.
        if starts { w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary] }
        if starts, let page = w.contentViewController?.view { w.setContentSize(page.fittingSize) }  // it has no size yet, and would stand to the right
        w.center()
        var given = setup.screenGiven
        Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self else { return }
            guard w.isVisible else { return starts ? guide.show(nil, setup) : () }
            let before = [setup.screen || given, setup.control, setup.input].filter { $0 }.count, control = setup.control
            setup.refresh()
            guide.show(starts && !setup.allowed && !setup.screenGiven ? setup.asks : nil, setup)
            let news = [setup.screen || setup.screenGiven, setup.control, setup.input].filter { $0 }.count > before
            given = setup.screenGiven
            // From the first list on to the second, in the same window of System Settings. After the last one, back here.
            if starts, !control, setup.control, !setup.screen, setup.opened.contains("Accessibility") { setup.allow("ScreenCapture") } else if starts, news {
                NSApp.activate(ignoringOtherApps: true)
                w.orderFrontRegardless()
            }
        }.store(in: &watching)
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: w).sink { [weak self] _ in
            w.makeFirstResponder(nil)
            guard starts, let self, setup.done, settings.settingUp else { return }
            settings.settingUp = false
            meetAgents()
        }.store(in: &watching)
        return w
    }

    // MARK: HANSOM_ASK

    static func terminalOutput(_ phase: Worker.Phase) -> (lines: [String], code: Int32)? {
        let line: String, cells: String?, code: Int32
        switch phase {
        case .answer(let text, let payload): (line, cells, code) = ("answer: " + text, payload, 0)
        case .stopped: return (["stopped"], 1)
        case .submitted(let text, let payload): (line, cells, code) = ("submitted: " + text, payload, 2)
        case .problem(let text, _, let payload): (line, cells, code) = ("problem: " + text, payload, 1)
        default: return nil
        }
        let payload = cells.map { "cells-base64: " + Data($0.utf8).base64EncodedString() }
        return ([payload, line].compactMap { $0 }, code)
    }

    func runTest(_ task: String) {
        func say(_ line: String) {
            print(line)
            fflush(stdout)
        }
        worker.harness.trace = say
        worker.$doing.removeDuplicates().filter { !$0.isEmpty }.sink { say("doing: \($0)") }.store(in: &watching)
        worker.$phase.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] phase in
            switch phase {
            case .idle, .working: return
            case .asking(let words):
                say("asking: " + words.replacingOccurrences(of: "\n", with: " "))
                return
            case .paused(let goesOn):
                if goesOn == nil || goesOn == 3 { say("paused: " + (goesOn == nil ? "waits for Continue" : "goes on by itself")) }
                if ProcessInfo.processInfo.environment["HANSOM_CONTINUE"] != nil { return }
            case .answer, .submitted, .problem, .stopped:
                guard let output = Self.terminalOutput(phase) else { return }
                output.lines.forEach(say)
                self?.exitCode = output.code
            }
            NSApp.terminate(nil)
        }.store(in: &watching)
        guard let target else { exit(1) }
        say("asked in \(target.localizedName ?? "?"): \(task)")
        worker.ask(task, in: target)
    }
}

extension NSRunningApplication {
    static var finder: NSRunningApplication? { runningApplications(withBundleIdentifier: "com.apple.finder").first }
}

if CommandLine.arguments.contains("--mcp") { Agents.connect() }
let app = App()
NSApplication.shared.delegate = app
NSApp.setActivationPolicy(.accessory)
NSApp.run()
