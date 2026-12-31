import SwiftUI

/// The first start: one thing at a time, with one button that goes on.
struct Welcome: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: Settings
    @ObservedObject var voice: Voice
    @StateObject var apps = Installed()
    var check: () -> Void = {}, list: () -> Void = {}, start: () -> Void = {}
    @AccessibilityFocusState private var atTitle: Bool

    private enum Step: Equatable { case control, screen, input, restart, page(Setup.Page) }
    private var step: Step {
        if !setup.control { return .control }
        if !setup.screen { return setup.screenGiven ? .restart : .screen }
        if !setup.allowed { return .input }
        return .page(setup.model == .ok ? setup.page : min(setup.page, .connect))
    }
    private var number: Int? {
        switch step {
        case .control: 1
        case .screen, .input, .restart: 2
        case .page(let page): [.providers: 3, .connect: 3, .apps: 4, .voice: 5][page]
        }
    }

    /// To the page the user came from; the permissions stay given.
    private var back: (() -> Void)? {
        switch step {
        case .page(.providers): return setup.returns ? setup.goBack : nil
        case .page(.connect): return {
            setup.cancelLogin()
            (setup.signingIn, setup.page) = (nil, .providers)
        }
        case .page(let page): return { setup.page = Setup.Page(rawValue: page.rawValue - 1)! }
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Face(mood: step == .page(.ready) ? .done : .waiting, size: 55).padding(.top, 34)
            HStack(spacing: 8) {
                if let number { ForEach(1..<6) { Circle().fill(Color.primary.opacity($0 == number ? 0.75 : 0.15)).frame(width: 5, height: 5) } }
            }.frame(height: 5).padding(.top, 21).accessibilityElement(children: .ignore).accessibilityLabel(number.map { "Step \($0) of 5" } ?? "")
            page
        }.padding(.bottom, 34).frame(width: 500)  // the short pages are 500 by 309, the golden ratio
            .onChange(of: step) { atTitle = true }
            // Back from the browser: the AWS CLI may be there now.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                voice.refused = Voice.isRefused
                if setup.oldAWS != nil, setup.oldAWS != Setup.awsDate { (setup.oldAWS, setup.model) = (nil, .unknown) } else { setup.objectWillChange.send() }
            }
    }

    @ViewBuilder private var page: some View {
        switch step {
        case .control:
            drag("Accessibility", "Let Hansom click and type")
        case .screen:
            drag("ScreenCapture", "Let Hansom see your apps", "It saves no pictures and records no sound.")
        case .input:
            drag("ListenEvent", "Let Hansom pause when you take over")
        case .restart:
            sheet("Restart Hansom once", Text("It comes back here by itself.")) {} buttons: { main("Restart Hansom", setup.relaunch) }
        case .page(.providers):
            sheet("Choose your AI provider", Text("It gets what you ask, and names, text and pictures\nof the apps you allow.")) {
                card(Form { ForEach(Settings.Provider.allCases, id: \.self, content: provider) })
            } buttons: {}
        case .page(.connect):
            sheet("Connect to \(settings.provider == .other ? "your provider" : settings.provider == .local ? settings.runner.name : settings.provider.rawValue)", setup.fetched.map { Text("Downloading, \(Int($0 * 100))%. Then your browser opens.") } ?? (setup.loggingIn == nil ? nil : Text("Sign in in your browser.")) ?? problem.map { Text("\(sign("exclamationmark.triangle.fill", .orange)) \($0)") } ?? Text(settings.provider == .local ? "It runs on your Mac." : "Your provider may charge for use.")) {
                card(SettingsView(page: .model, setup: setup, settings: settings, voice: voice, short: true, check: check, list: list))
            } buttons: { connect }
        case .page(.apps):
            sheet("Choose the apps Hansom can use", Text("You can change this later.")) {
                card(Form { AppList(settings: settings, list: apps, height: 192) }).onAppear {
                    let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
                    if apps.apps.isEmpty { apps.load(first: [Settings.ownBrowser, NSRunningApplication.finder?.bundleURL].compactMap { $0 } + open) }
                }
            } buttons: { main("Continue", key: apps.search.isEmpty) { (setup.page, apps.search) = (.voice, "") } }
        case .page(.voice):
            sheet("Speak instead of typing", Text((settings.talk.map { "Hold \($0.text) and say" } ?? "Say") + " what you need.\nYour voice never leaves your Mac.")) {
                speech.font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.hint).multilineTextAlignment(.center)
            } buttons: {
                switch voice.model {
                case .none, .problem:
                    second("Not Now") { setup.page = .ready }
                    main(voice.model == .none ? "Download Voice Input" : "Try Again", voice.install)
                case .loading, .ready:
                    if voice.refused { second("Allow Microphone") { Setup.open("Microphone") } }
                    main("Continue") { setup.page = .ready }
                }
            }
        case .page(.ready):
            sheet("Hansom is ready", Text("Click \(Text(Image(nsImage: Self.tie)).accessibilityLabel("the bow tie")) in the menu bar\(settings.shortcut.map { ", or press \($0.text)" } ?? "").")) {
                card(Form { Section {
                    LabeledContent("Pause") { Text("Move the mouse or press a key").foregroundStyle(Color.hint) }
                    LabeledContent("Stop") { Text("Press Esc twice").foregroundStyle(Color.hint) }
                    HStack {
                        Text("AI provider")
                        Spacer(minLength: 24)
                        Text(settings.provider == .other ? URL(string: settings.address)?.host ?? "Your own" : settings.provider.rawValue).foregroundStyle(Color.hint).lineLimit(1).truncationMode(.middle)
                        Button("Change…") { (setup.changes, setup.before, setup.page) = (true, settings.provider, .providers) }
                    }
                } })
            } buttons: { main("Start a Task", start) }
        }
    }

    /// The grey of macOS is too pale to read on white.
    /// In an empty field: macOS draws its own too pale, or as dark as what is typed.
    static func hint(_ words: String) -> some View { Text(words).foregroundStyle(Color.hint).allowsHitTesting(false).accessibilityHidden(true) }

    /// The menu-bar icon without the space around it, to stand among words.
    private static let tie = NSImage(size: NSSize(width: 20, height: 11), flipped: false) { _ in
        NSColor.labelColor.setFill()
        let tie = NSBezierPath(cgPath: bowTie())
        tie.transform(using: AffineTransform(translationByX: 0, byY: -3.5))
        tie.fill()
        return true
    }

    // MARK: what all pages share

    /// Every part has its place, so that nothing moves from page to page.
    @ViewBuilder private func sheet(_ title: String, _ more: Text, @ViewBuilder _ content: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        Text(title).font(.system(size: 24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).frame(width: 440, height: 29).padding(.top, 13).accessibilityAddTraits(.isHeader).accessibilityFocused($atTitle)
        more.font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.hint).multilineTextAlignment(.center).minimumScaleFactor(0.8).help(problem ?? "").frame(width: 440, height: step == .page(.connect) ? 60 : 40, alignment: .top).padding(.top, 8)
        VStack(spacing: 0, content: content).frame(width: 440, height: room, alignment: .top).padding(.top, room == 0 ? 20 : 13)
        if back != nil || step != .page(.providers) {
            HStack(spacing: 12) {
                if let back {
                    second("Back", back).keyboardShortcut("[", modifiers: .command)
                    Spacer(minLength: 0)
                }
                buttons()
            }.frame(width: 440, height: 29).padding(.top, 21)
        }
    }

    /// What the page needs between its words and its buttons, without scrolling.
    private var room: CGFloat {
        switch step {
        case .page(.providers): 291
        case .page(.connect): settings.plan || settings.provider == .openrouter ? 130 : 230
        case .page(.apps): 230
        case .page(.voice): 48
        case .page(.ready): 120
        default: 0
        }
    }

    private func main(_ words: String, key: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(words).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).frame(width: 170) }
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize().keyboardShortcut(key ? .defaultAction : nil)
    }

    private func second(_ words: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(words).font(.system(size: 14)) }.buttonStyle(.bordered).controlSize(.large).fixedSize()
    }

    /// As macOS draws its own settings.
    private func card(_ form: some View) -> some View {
        form.formStyle(.grouped).scrollContentBackground(.hidden).contentMargins(.vertical, 0, for: .scrollContent).scrollBounceBehavior(.basedOnSize).padding(.vertical, -20).frame(width: 480)  // without the space macOS leaves around it
    }

    // MARK: the permissions

    /// The button opens the list, and the guide lies there with the icon to drag.
    private func drag(_ page: String, _ title: String, _ more: String = "") -> some View {
        let restarts = page != "Accessibility" && setup.opened.contains(page)
        return sheet(title, Text("Drag its icon into the list that opens.\n\(restarts ? "Already on, but nothing happens? Restart Hansom." : more)")) {} buttons: {
            if restarts { second("Restart Hansom", setup.relaunch) }
            main("Open System Settings") { setup.allow(page) }
        }
    }

    // MARK: the AI provider

    private func provider(_ one: Settings.Provider) -> some View {
        let connected = one == settings.provider && setup.model == .ok
        return Button { setup.pick(one) } label: {
            HStack(spacing: 8) {
                Text(one.rawValue)
                Spacer()
                if connected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true) }
                Text(connected ? "Connected" : note(one)).font(.system(size: 12)).foregroundStyle(Color.hint)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hint).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func note(_ one: Settings.Provider) -> String {
        switch one {
        case .bedrock: "Your AWS account"
        case .openrouter: "Browser sign-in"
        case .openai: "ChatGPT plan or API key"
        case .anthropic, .gemini, .azure: "API key"
        case .local: "A model on your Mac"
        case .other: "LiteLLM or another gateway"
        }
    }

    /// Why it does not work. In place of the words under the title, where a long one has room.
    private var problem: String? { if step == .page(.connect), case .problem(let why) = setup.model { why } else { nil } }

    private var oldCLI: Bool { setup.model != .unknown && setup.oldAWS != nil && setup.oldAWS == Setup.awsDate }

    /// The next thing to do for the AI account.
    @ViewBuilder private var connect: some View {
        let login = settings.provider == .bedrock && (settings.aws == .browser || settings.aws == .profile && Settings.profiles()[settings.profile]?.isEmpty == false)
        if setup.model == .ok { main("Continue") { (setup.page, setup.changes) = (setup.changes ? .ready : .apps, false) } } else if setup.busy { main("Cancel Sign-In", setup.cancelLogin) } else if setup.signingIn != nil {
            main("Cancel Sign-In") { setup.signingIn = nil }
        } else if setup.model == .checking { main("Checking…") {}.disabled(true) } else if settings.provider == .openrouter, settings.key.isEmpty { main("Sign In to OpenRouter", setup.signIn) } else if settings.provider == .local, case .problem = setup.model {
            if settings.runner.app == nil { main("Get \(settings.runner.name)") { NSWorkspace.shared.open(URL(string: settings.runner.page)!) } } else { main("Open \(settings.runner.name)") { setup.openRunner(then: list) } }
        } else if settings.plan, Settings.codex == nil || setup.signedOut && setup.model != .unknown { main("Sign In to ChatGPT", setup.signInToChatGPT) } else if login, Setup.awsTool == nil || oldCLI {
            main(Setup.awsTool == nil ? "Get the AWS CLI" : "Update the AWS CLI") { NSWorkspace.shared.open(URL(string: "https://aws.amazon.com/cli/")!) }
        } else if login, setup.model != .unknown || !settings.signedIn { main("Sign In to AWS", setup.signInToAWS) } else { main("Check Connection", check) }
    }

    // MARK: speaking

    @ViewBuilder private var speech: some View {
        let microphone = "Turn on Hansom’s microphone in System Settings."
        switch voice.model {
        case .none: Text("NVIDIA’s Parakeet v3, 480 MB, once.")
        case .loading(let done):
            ProgressView(value: done).frame(width: 240, height: 17)
            Text(done < 0.99 ? "Downloading… You can continue." : "Preparing it for this Mac. You can continue.").padding(.top, 8)
        case .ready where voice.refused: Text("\(sign("exclamationmark.triangle.fill", .orange)) \(microphone)")
        case .ready: Text("\(sign("checkmark.circle.fill", .green)) Voice input is installed")
        case .problem(let why): Text("\(sign("exclamationmark.triangle.fill", .orange)) \(why)")
        }
    }

    private func sign(_ name: String, _ color: Color) -> Text { Text(Image(systemName: name)).foregroundStyle(color) }
}

/// Hansom itself, as a file to drag.
struct DragSource: NSViewRepresentable {
    var dropped: () -> Void = {}
    func makeNSView(context: Context) -> NSView {
        let source = Source()
        source.dropped = dropped
        return source
    }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Source: NSView, NSDraggingSource {
        var dropped: () -> Void = {}
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with e: NSEvent) {}
        override func mouseDragged(with e: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL), at = convert(e.locationInWindow, from: nil)
            item.setDraggingFrame(NSRect(x: at.x - 24, y: at.y - 24, width: 48, height: 48), contents: NSApp.applicationIconImage)
            beginDraggingSession(with: [item], event: e, source: self)
        }
        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { [.copy, .link, .generic] }
        func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { if !operation.isEmpty { dropped() } }
    }
}
