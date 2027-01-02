import SwiftUI
import Carbon.HIToolbox
import Testing
@testable import Hansom

/// HANSOM_SHOTS=folder swift test: every state of the bar as a picture, light and dark.
/// No window is shown and no permission is read.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil))
func picturesOfTheBar() throws { try Shots.run(to: ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!) }

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil))
func picturesOfPointing() throws { try Shots.pointing(ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!) }

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil))
func picturesOfTheSettings() throws { try Shots.settings(ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!) }

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil))
func picturesOfUsage() throws { try Shots.usage(ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!) }

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil))
func picturesOfTheFirstStart() throws { try Shots.firstStart(ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!) }

@MainActor enum Shots {
    static let answer = """
    There are **9 results**. The cheapest three:
    - 2 bedrooms on Maple Street, $4,150
    - 2 bedrooms on Harbor Lane, $4,480
    - 2 bedrooms on Garden Court, $4,900

    See [the full list](https://homes.example) for the others.
    """

    static let research = """
    **Take the garden flat.** It is the only one of the three with a measured Wi-Fi speed, and the bedroom is on the courtyard side.

    1. **Garden flat**, $123 a night, 4.8 from 212 reviews. The host shows a speed test of 310 Mbps from November. Two guests worked from there for a month and call it quiet; one says the stairs are steep.
    2. **River studio**, $116 a night, 4.7 from 96 reviews. It lists Wi-Fi but no speed, and nobody mentions video calls. The desk in the pictures is a small round table.
    3. **Old town flat**, $115 a night, 4.6 from 310 reviews. The Wi-Fi is fast (180 Mbps), but five reviews since August complain about a bar under the windows, open until 2 a.m.

    I could not confirm the cancellation rules of the river studio: the page shows them only after a sign-in.

    What would change this: if you need two desks, none of the three has them. The closest I found is [a loft in the next street](https://homes.example), $148 a night, with a speed test of 240 Mbps and 4.9 from 58 reviews.

    Prices are for March 13 to 17, for two people, with the cleaning fee and before taxes. I read the listings and all reviews since June, 74 in total.
    """

    static func run(to folder: String) throws {
        _ = NSApplication.shared
        let none = FileManager.default.temporaryDirectory.appendingPathComponent("hansom.shots.\(UUID())")
        let used: [String: Any] = ["text": "Compare three flats in Lisbon", "tokens": [250_000, 24_000, 115_000, 0], "log": "x", "steps": 31, "errors": 1, "repeats": 1, "sites": (1...7).map { "site\($0).example" }]
        let worker = Worker(setup: Setup(), harness: Harness(logs: none)), voice = Voice(), bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
        (voice.model, worker.known) = (.ready, true)
        bar.model.reviewShortcut = Shortcut(key: kVK_Space, modifiers: optionKey)
        (worker.doing, worker.started) = ("Pressing Filters", Date() - 12)
        let phases: [(String, Worker.Phase)] = [
            ("1-empty", .idle), ("2-working", .working), ("3-paused", .paused(goesOn: nil)), ("4-going-on", .paused(goesOn: 2)), ("4b-opened", .paused(goesOn: nil)), ("4c-typed", .paused(goesOn: nil)),
            ("5-question", .asking("Delete what is selected?\ncherry.txt")), ("6-answer", .answer(answer)),
            ("5d-question-focused", .asking("Delete what is selected?\ncherry.txt")),
            ("7-long-answer", .answer(research)), ("6d-folded", .answer(answer)), ("6e-side-folded", .answer(answer)), ("2b-side", .working), ("3b-side", .paused(goesOn: nil)), ("6c-answer-wrong", .answer(answer)),
            ("8a-submitted-contact", .submitted(#"The desktop received "Save" on "contacts.app A Demo Contacts Application". The saved result is unverified."#)),
            ("8-problem", .problem("Hansom is not allowed to do this yet. Finish the setup in Settings, then ask again.", fix: .allow("Accessibility"))), ("9-stopped", .stopped), ("1h-recent", .idle), ("1i-list", .idle), ("1j-list-delete", .idle),
            ("5b-long-question", .asking("Send this message to Ann?\n" + research)), ("5c-question-typed", .asking("Delete what is selected?\ncherry.txt")),
            ("1c-typed", .idle), ("1g-update", .idle), ("1d-long-text", .idle), ("1e-12-lines", .idle), ("1f-no-microphone", .idle), ("6b-answer-typed", .answer(answer)),
            ("v1-listening", .idle), ("v2-heard", .idle), ("v3-heard-more", .paused(goesOn: nil)), ("v4-with-draft", .idle), ("v5-12-lines", .idle), ("v6-one-line", .idle), ("v7-let-go", .idle), ("v8-one-line-typed", .idle),
            ("y1-follow-up-failed", .problem("Cannot reach Amazon Bedrock. Check your internet connection.", fix: .page(.model))), ("y2-follow-up-stopped", .stopped),
        ]
        let long = String(repeating: "Find a two-bedroom flat with a balcony and a quiet street, near a park. ", count: 5)
        let sides = ["1-empty", "1c-typed", "1f-no-microphone", "1h-recent", "1i-list", "1j-list-delete", "v2-heard", "4b-opened", "5-question", "6-answer", "6c-answer-wrong", "7-long-answer", "8-problem", "9-stopped"]
        for (name, phase) in phases.flatMap({ p in sides.contains(p.0) ? [p, ("z" + p.0, p.1)] : [p] }) {
            let side = name.hasPrefix("z"), name = side ? String(name.dropFirst()) : name
            if name.hasPrefix("y1") {  // the answer before it
                worker.phase = .working
                worker.harness.got(["type": "end", "ok": true, "text": answer, "used": used])
            }
            if case .answer(let text, _) = phase {
                worker.phase = .working
                (worker.started, worker.record) = (Date() - 190, Usage.Task(at: Date() - 190, settings: worker.setup.settings))
                worker.harness.got(["type": "end", "ok": true, "text": text, "used": used])
                if name.hasSuffix("wrong") { worker.vote(false) }
                bar.model.asksWhy = name.hasSuffix("wrong")
            }
            worker.phase = phase
            if name == "5d-question-focused", let request = worker.pendingQuestion {
                bar.orderFrontRegardless()
                bar.review(request)
            }
            bar.model.folded = name.hasSuffix("folded")
            bar.model.side = side || name.contains("side")
            bar.model.recent = name.hasSuffix("recent") || name.contains("list")
            bar.model.earlier = !name.contains("list") ? [] : [(0, "Weather in Tulum?"), (60, "Find a two-bedroom flat with a balcony and a quiet street, near a park"), (90_000, "Move the invoices of December to their folder"), (400_000, "Who won?"), (500_000, "Compare three standing desks under 500 dollars")].map {
                Session(tasks: [{ var t = Usage.Task(at: Date() - $0.0, settings: worker.setup.settings); t.text = $0.1; return t }($0)])
            }
            (bar.model.over, bar.model.sure) = (bar.model.earlier.dropFirst().first?.id, name.hasSuffix("delete") ? bar.model.earlier[1].id : nil)
            bar.model.update = name.hasSuffix("update")
            bar.model.opened = name.hasPrefix("v") || name.hasPrefix("4b") || name.hasSuffix("typed")
            bar.model.text = name.hasSuffix("typed") || name.hasSuffix("draft") || name.hasPrefix("y") ? "Only flats with a balcony" : name.hasSuffix("long-text") ? long : name.contains("12-lines") ? (1...12).map { "Line \($0)" }.joined(separator: "\n") : ""
            voice.problem = name.hasSuffix("microphone") ? "Hansom has no access to the microphone." : nil
            voice.fix = .allow("Microphone")
            voice.listening = name.hasPrefix("v") && !name.hasSuffix("typed")
            voice.hears = voice.listening && name != "v7-let-go"
            voice.transcribing = name == "v7-let-go"
            voice.level.now = name == "v7-let-go" ? 0 : 0.7
            let view = BarView(worker: worker, voice: voice, model: bar.model, bar: bar).background(Color(nsColor: .windowBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: Bar.corner))
            try draw(view, "\(folder)/\(side ? "z" : "")\(name)")
        }
    }

    /// Offscreen fixtures. The accessibility reference is never queried and no app content is read.
    static func pointing(_ folder: String) throws {
        _ = NSApplication.shared
        let suite = "hansom.shots.pointing.\(UUID())"
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set("profile", forKey: "aws")
        let worker = Worker(setup: Setup(settings: Settings(store: store)), harness: Harness(logs: FileManager.default.temporaryDirectory.appendingPathComponent(suite)))
        let voice = FakeVoice(), bar = HiddenBar(worker: worker, voice: voice, settings: { _ in })
        voice.model = .ready
        let pointing = worker.pointing
        let content = PointedItem.Content(role: "AXTextArea", label: "Workshop description", text: "Bring a notebook to the workshop.", selection: true,
                                          complete: true, selectedRange: NSRange(location: 0, length: 32))
        let item = PointedItem(app: .current, at: .zero, node: AXNode(pid: getpid()),
                               place: .init(pid: getpid(), window: 1, windowFrame: .zero, objectFrame: .zero),
                               content: content, appName: "TextEdit", editable: true)
        func shot(_ name: String) throws {
            let view = BarView(worker: worker, voice: voice, model: bar.model, bar: bar)
                .background(Color(nsColor: .windowBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: Bar.corner))
            try draw(view, "\(folder)/point-\(name)")
        }
        try shot("entry")
        pointing.arm()
        try shot("choose")
        let blocked = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        pointing.pick(at: .zero) { _ in
            try PointedItem.checkAccess(to: blocked, using: Access(store))
            throw Refused("Fixture expected a disabled app.")
        }
        try shot("app-off")
        pointing.arm()
        pointing.message = PointedItem.unavailable
        try shot("unsupported")
        pointing.clear()
        (pointing.item, pointing.message) = (item, "The attendee should bring a notebook.")
        try shot("answer")
        pointing.mode = .search
        try shot("search")
        (pointing.mode, bar.model.side) = (.edit, true)
        RunLoop.main.run(until: Date() + 0.05)
        pointing.proposal = "Please bring a notebook to the workshop."
        try shot("review-side")
        (pointing.mode, pointing.draft) = (.task, "Change this description.")
        (worker.phase, bar.model.opened) = (.paused(goesOn: nil), true)
        try shot("correction")
    }

    /// The usage window with made-up tasks, and the card of one.
    static func usage(_ folder: String) throws {
        let settings = Settings(store: UserDefaults(suiteName: "hansom.shots.usage")!), model = UsageView.Model(Usage(FileManager.default.temporaryDirectory.appendingPathComponent("none")))
        try draw(UsageView(model: model, settings: settings, openLogSettings: {}).frame(width: 720, height: 420).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/u0-none")
        let offStore = UserDefaults(suiteName: "hansom.shots.usage.off")!
        offStore.set(0, forKey: "keep logs")
        try draw(UsageView(model: model, settings: Settings(store: offStore), openLogSettings: {}).frame(width: 720, height: 420).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/u0-off")
        let names = ["How high is the Matterhorn?", "Compare three flats in Lisbon with a balcony, a fast Wi-Fi and a quiet bedroom, and tell me which one to take", "Fill in the booking form", "Find the invoice in Finder", "Which trains go to Ghent tomorrow morning?"]
        for i in 0..<140 {
            var t = Usage.Task(at: Date() - Double(i * i % 97) * 26_000, took: Double(5 + i * 23 % 140), end: i % 19 == 3 ? .stopped : i % 23 == 5 ? .problem : .finished, provider: "Amazon Bedrock", model: "us.openai.gpt-6.1-sol", text: names[i % 5])
            (t.tokens, t.steps, t.sites, t.cost) = ([8000 + i * 1500, 90 + i * 9, 4000 + i * 700, 0], 2 + i % 30, (0...(i % 7)).map { "site\($0).example" }, 0.01 + Double(i % 9) * 0.03)
            (t.repeats, t.good) = (i % 31 == 7 ? 6 : 1, i % 29 == 1 ? false : i % 4 == 0 ? true : nil)
            model.tasks.append(t)
        }
        model.tasks.sort { $0.at > $1.at }
        try draw(UsageView(model: model, settings: settings, openLogSettings: {}).frame(width: 720, height: 900).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/u1-month")
        (model.span, model.metric, model.open) = (.week, .saved, "all\(model.tasks[1].id)")
        try draw(UsageView(model: model, settings: settings, openLogSettings: {}).frame(width: 720, height: 1100).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/u2-week-open")
        try draw(Facts(task: model.tasks[1]).padding(13).frame(width: 260).background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor))), "\(folder)/u3-card")
    }

    /// The settings window as it is on this Mac, and as it first comes up.
    static func settings(_ folder: String) throws {
        _ = NSApplication.shared
        let store = UserDefaults(suiteName: "hansom.shots")!
        store.removePersistentDomain(forName: "hansom.shots")
        let settings = Settings(store: store), setup = Setup(settings: settings), voice = Voice()
        settings.pick(settings.provider)
        voice.model = .none
        (setup.screen, setup.control, setup.model) = (true, true, .ok)
        func shot(_ name: String, _ page: SettingsView.Page) throws {
            try draw(SettingsView(page: page, setup: setup, settings: settings, voice: voice).fixedSize().background(Color(nsColor: .windowBackgroundColor)), "\(folder)/\(name)")
        }
        for page in SettingsView.Page.allCases { try shot("s1-\(page)", page) }
        (settings.provider, setup.screen, setup.control, setup.model) = (.other, true, true, .unknown)
        try shot("s4-other", .model)
        settings.provider = .openrouter
        try shot("s4-openrouter", .model)
        settings.offered = (settings.asked, [.init(id: "openai/gpt-6.1-sol", name: "OpenAI: GPT-6.1 Sol"), .init(id: "google/gemini-helium", name: "Google: Gemini Helium")])
        try draw(ModelList(setup: setup, settings: settings, list: {}) {}.background(Color(nsColor: .windowBackgroundColor)), "\(folder)/s4-models")
        setup.noList = "Cannot reach OpenRouter. Check your internet connection."
        try draw(ModelList(setup: setup, settings: settings, list: {}) {}.background(Color(nsColor: .windowBackgroundColor)), "\(folder)/s4-models-failed")
        settings.refused = [SettingsView.opens: "Another app uses ⌃ Space. Choose another one."]
        try shot("s4-refused", .general)
        (settings.refused, setup.noList) = ([:], nil)
        settings.provider = .anthropic
        try shot("s4-anthropic", .model)
        (settings.provider, settings.chatGPT) = (.openai, true)
        try shot("s4-chatgpt", .model)
        settings.chatGPT = false
        settings.provider = .bedrock
        for way in [Settings.AWS.browser, .key] {
            settings.aws = way
            try shot("s4-bedrock-\(way)", .model)
        }
        settings.aws = .profile
        voice.model = .loading(0.4)
        try shot("s4-loading", .voice)
        (settings.provider, settings.thinking, voice.model, settings.sites) = (.bedrock, 2, .ready, ["google", "chatgpt"])
        settings.microphone = ["gone", "AirPods Pro"]
        settings.access.every = false
        settings.hostControl = true
        for page in SettingsView.Page.allCases { try shot("s5-\(page)", page) }
    }

    /// Every page of the first start, in the order a user sees them; then what is long or missing.
    static func firstStart(_ folder: String) throws {
        _ = NSApplication.shared
        let store = UserDefaults(suiteName: "hansom.shots.first")!
        store.removePersistentDomain(forName: "hansom.shots.first")
        let settings = Settings(store: store), setup = Setup(settings: settings), voice = Voice(), apps = Installed()
        (voice.model, voice.refused, settings.aws) = (.none, false, .browser)
        func shot(_ name: String) throws {
            try draw(Welcome(setup: setup, settings: settings, voice: voice, apps: apps).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/w\(name)")
        }
        func account(_ name: String, _ one: Hansom.Settings.Provider, _ model: Setup.Model = .unknown) throws {
            setup.pick(one)
            setup.model = model
            try shot(name)
        }
        for (name, step) in [("0-drag", GuideNow.Step.drag), ("0b-again", .again), ("0c-added", .added), ("0d-off", .off)] {
            let now = GuideNow()
            now.step = step
            try draw(GuideView(now: now).frame(width: 480, height: 77), "\(folder)/w\(name)")
        }
        try shot("1-control")
        setup.control = true
        try shot("2-screen")
        setup.opened = ["ScreenCapture"]
        try shot("2b-screen-opened")
        setup.screenGiven = true
        try shot("2c-restart")
        (setup.screen, setup.needsInput) = (true, true)
        try shot("2d-input")
        setup.input = true
        try shot("3-providers")
        setup.moreProviders = true
        try shot("3-all-providers")
        setup.moreProviders = false
        try account("3a-openrouter", .openrouter)
        try account("3b-anthropic", .anthropic)
        try account("3c-anthropic-error", .anthropic, .problem("Anthropic did not accept this API key. Check it, then try again."))
        try account("3d-bedrock-browser", .bedrock)
        settings.aws = .profile
        try account("3e-bedrock-profile", .bedrock, .problem("Your AWS sign-in is missing or has expired. Sign in to AWS, then try again."))
        settings.aws = .key
        try account("3f-bedrock-key", .bedrock, .problem("Hansom takes only short-term Bedrock keys. They start with bedrock-api-key-."))
        settings.otherAddress = "http://localhost:11434/v1"
        try account("3g-other", .other)
        settings.azureAddress = "https://contoso.openai.azure.com"
        try account("3l-azure", .azure)
        try account("3m-gemini", .gemini)
        try account("3n-local", .local, .problem("Ollama is not running. Open it, then try again."))
        settings.chatGPT = true
        try account("3j-chatgpt", .openai, .problem("Not signed in to ChatGPT. Sign in, then try again."))
        settings.chatGPT = false
        try account("3k-openai", .openai)
        try account("3h-connected", .bedrock, .ok)
        setup.page = .providers
        try shot("3i-providers-connected")
        setup.page = .apps
        apps.load(first: [Settings.ownBrowser].compactMap { $0 })
        while apps.apps.isEmpty { RunLoop.main.run(until: Date() + 0.05) }
        try shot("4-apps")
        apps.search = "cal"
        try shot("4b-search")
        apps.search = "zzz"
        try shot("4c-none")
        apps.search = ""
        setup.page = .ready
        try shot("6-ready")
        setup.changes = true
        setup.page = .providers
        try shot("6b-change")
        settings.otherAddress = "https://very-long-name-of-a-language-model-service.internal.example-company.com/v1"
        settings.shortcut = Shortcut(key: 111, modifiers: 6912)
        let diagnostic = "AccessDeniedException: User arn:aws:sts::123456789012:assumed-role/DeveloperAccess/someone@example.com is not authorized to perform bedrock:InvokeModelWithResponseStream on resource arn:aws:bedrock:us-east-1::inference-profile/us.openai.gpt-6.1-sol because no policy allows it."
        try account("7-long-error", .bedrock, .problem(diagnostic))
        try draw(Welcome.errorDetails(diagnostic).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/w7-error-details")
        try account("7b-long-host", .other, .ok)
        setup.page = .ready
        try shot("7c-long-ready")
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        apps.apps = ["Donaudampfschifffahrtsgesellschaftsverwaltungsprogramm für Fortgeschrittene", "Finder"].map { .init(id: $0, name: $0, url: finder, note: $0 == "Finder" ? nil : "Includes the websites you are signed in to", never: false) }
        setup.page = .apps
        try shot("7d-two-apps")
        apps.search = "Donaudampfschifffahrtsgesellschaftskapitänsmützenabzeichen"
        try shot("7e-long-search")
        // A completed assistant setup, without registering an assistant or configuring a provider.
        store.set(true, forKey: "hostOnly")
        store.set(true, forKey: "hostControl")
        let host = Settings(store: store), hostSetup = Setup(settings: host)
        (hostSetup.screen, hostSetup.control, hostSetup.input, hostSetup.page) = (true, true, true, .apps)
        let hostApps = Installed()
        hostApps.load(first: [finder], forHost: true)
        while hostApps.apps.isEmpty { RunLoop.main.run(until: Date() + 0.05) }
        func hostShot(_ name: String) throws {
            try draw(Welcome(setup: hostSetup, settings: host, voice: voice, hostEditors: hostApps).background(Color(nsColor: .windowBackgroundColor)), "\(folder)/w8-host-\(name)")
        }
        try hostShot("editors")
        hostApps.search = "TextEdit"
        try hostShot("search")
        hostApps.search = ""
        hostSetup.page = .ready
        try hostShot("later")
        host.access.set("com.apple.TextEdit", true)
        hostSetup.page = .apps
        try hostShot("allowed")
        hostSetup.page = .ready
        try hostShot("ready")
        try draw(SettingsView(page: .model, setup: hostSetup, settings: host, voice: voice).fixedSize().background(Color(nsColor: .windowBackgroundColor)), "\(folder)/s-host-model")
    }

    /// Light and dark.
    private static func draw(_ view: some View, _ file: String) throws {
        let hosts = [(NSAppearance.Name.aqua, 0.75), (.darkAqua, 0.3)].map { look, gray in
            let host = NSHostingView(rootView: view.padding(16).background(Color(white: gray)))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: true)
            (window.isReleasedWhenClosed, window.appearance, window.contentView) = (false, NSAppearance(named: look), host)
            host.layoutSubtreeIfNeeded()
            return (host, window)
        }
        RunLoop.main.run(until: Date() + (file.hasSuffix("-apps") ? 2 : 0.4))
        for ((host, _), end) in zip(hosts, ["light", "dark"]) {
            let size = host.bounds.size
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(file)-\(end).png"))
        }
    }
}
