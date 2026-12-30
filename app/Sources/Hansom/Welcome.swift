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
            Face(mood: step == .page(.ready) ? .done : .waiting, size: 58).padding(.top, 31)
            Text(number.map { "Step \($0) of 5" } ?? "").font(.system(size: 12)).foregroundStyle(Color.hint).frame(height: 15).padding(.top, 12)
            page
        }.frame(width: 560, height: step == .page(.providers) && back != nil ? 601 : 540, alignment: .top)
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
            drag("Accessibility", Setup.override ? "System & App Protection Override" : "Accessibility", "Let Hansom click and type", "Hansom reads what is in an app, then clicks and types for you.")
        case .screen:
            drag("ScreenCapture", Self.recording, "Let Hansom see the app it works in", "Hansom takes pictures of the app during a task, to find what to click. It saves no pictures, records no sound, and sends a picture to your AI provider only when needed.")
        case .input:
            drag("ListenEvent", "Input Monitoring", "Let Hansom pause when you take over", "Hansom pauses when you touch the mouse or keyboard.")
        case .restart:
            sheet("Restart Hansom once", Text("macOS lets Hansom see the app only after a restart.\nHansom comes back here by itself.")) {
                tile("\(Self.recording) is on") { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green) }
            } buttons: { main("Restart Hansom", setup.relaunch) }
        case .page(.providers):
            sheet("Choose your AI provider", Text("The provider you choose gets your conversation, some app names, and text, sometimes pictures, from apps you allow: the one you are in and those the task needs.")) {
                card(Form { ForEach(Settings.Provider.allCases, id: \.self, content: provider) })
            } buttons: {}
        case .page(.connect):
            sheet("Connect to \(settings.provider == .other ? "your provider" : settings.provider == .local ? settings.runner.name : settings.provider.rawValue)", problem.map { Text("\(sign("exclamationmark.triangle.fill", .orange)) \($0)") } ?? Text("Hansom checks that it works before you continue.\(settings.provider == .local ? "" : "\nYour provider may charge for use.")")) {
                card(SettingsView(page: .model, setup: setup, settings: settings, voice: voice, short: true, check: check, list: list))
            } buttons: { connect }
        case .page(.apps):
            sheet("Choose the apps Hansom can use", Text("Hansom uses only the apps you allow.\nYou can change this later in Hansom’s settings.")) {
                card(Form { AppList(settings: settings, list: apps, height: 192) }).onAppear {
                    let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
                    if apps.apps.isEmpty { apps.load(first: [Settings.ownBrowser, NSRunningApplication.finder?.bundleURL].compactMap { $0 } + open) }
                }
            } buttons: { main("Continue", key: apps.search.isEmpty) { (setup.page, apps.search) = (.voice, "") } }
        case .page(.voice):
            sheet("Speak instead of typing", Text((settings.talk.map { "Hold \($0.text) and say" } ?? "Say") + " what you need, in 25 languages.\nYour voice never leaves your Mac.")) {
                speech.font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.hint).multilineTextAlignment(.center)
            } buttons: {
                switch voice.model {
                case .none, .problem:
                    second("Not Now") { setup.page = .ready }
                    main(voice.model == .none ? "Download Voice Input" : "Try Again", voice.install)
                case .loading, .ready:
                    if voice.refused { second("Open System Settings") { Setup.open("Microphone") } }
                    main("Continue") { setup.page = .ready }
                }
            }
        case .page(.ready):
            sheet("Hansom is ready", Text("Click \(Text(Image(nsImage: Self.tie)).accessibilityLabel("the bow tie")) in the menu bar\(settings.shortcut.map { ", or press \($0.text)" } ?? "").\nThen say what you need.")) {
                card(Form { Section {
                    LabeledContent("Pause") { Text("Move the mouse or press a key").foregroundStyle(Color.hint) }
                    LabeledContent("Stop") { Text("Press Esc twice").foregroundStyle(Color.hint) }
                    HStack {
                        Text("AI provider")
                        Spacer(minLength: 24)
                        Text(settings.provider == .other ? URL(string: settings.address)?.host ?? "Your own" : settings.provider.rawValue).foregroundStyle(Color.hint).lineLimit(1).truncationMode(.middle)
                        Button("Change…") { (setup.changes, setup.before, setup.page) = (true, settings.provider, .providers) }
                    }
                    Toggle(isOn: $settings.agents) {
                        Text("Let other assistants give Hansom tasks")
                        Text("Hansom adds itself to Claude Code and Codex, if they are on this Mac.").foregroundStyle(Color.hint)
                    }
                } })
            } buttons: { main("Start a Task", start) }
        }
    }

    /// Since macOS 15 its page has two lists, the second for sound alone.
    private static var sound: Bool { if #available(macOS 15, *) { true } else { false } }
    /// As macOS names it.
    private static var recording: String { sound ? "Screen & System Audio Recording" : "Screen Recording" }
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
        Text(title).font(.system(size: 24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).frame(width: 500, height: 29).padding(.top, 4).accessibilityAddTraits(.isHeader).accessibilityFocused($atTitle)
        more.font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color.hint).multilineTextAlignment(.center).minimumScaleFactor(0.8).help(problem ?? "").frame(width: 440, height: 60, alignment: .top).padding(.top, 8)
        VStack(spacing: 0, content: content).frame(width: 440, height: step == .page(.providers) ? 291 : 230, alignment: .top).padding(.top, 16)  // all of them without scrolling
        HStack(spacing: 12) {
            if let back { second("Back", back).keyboardShortcut("[", modifiers: .command) }
            Spacer(minLength: 0)
            buttons()
        }.frame(width: 440, height: 29).padding(.top, 24)
    }

    private func main(_ words: String, key: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(words).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7).frame(width: 170) }
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize().keyboardShortcut(key ? .defaultAction : nil)
    }

    private func second(_ words: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(words).font(.system(size: 14)) }.buttonStyle(.bordered).controlSize(.large).fixedSize()
    }

    private func small(_ words: String) -> some View { Text(words).font(.system(size: 12)).foregroundStyle(Color.hint).lineLimit(1).minimumScaleFactor(0.8) }

    /// As macOS draws its own settings.
    private func card(_ form: some View) -> some View {
        form.formStyle(.grouped).scrollContentBackground(.hidden).contentMargins(.vertical, 0, for: .scrollContent).scrollBounceBehavior(.basedOnSize).padding(.vertical, -20).frame(width: 480)  // without the space macOS leaves around it
    }

    // MARK: the permissions

    @ViewBuilder private func tile(_ words: String, drags: Bool = false, @ViewBuilder _ sign: () -> some View) -> some View {
        Text(words).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8).frame(height: 17)
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
            Text("Hansom").font(.system(size: 14))
            Spacer()
            sign()
        }.padding(.horizontal, 12).frame(width: 440, height: 56).background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.03)))
            .overlay { if drags { DragSource() } }.accessibilityElement(children: .ignore).accessibilityLabel(drags ? "Hansom, drag it into the list" : "Hansom").padding(.top, 12)
    }

    /// Hansom goes into the list that the button opens.
    private func drag(_ page: String, _ name: String, _ title: String, _ more: String) -> some View {
        let restarts = page != "Accessibility" && setup.opened.contains(page)
        return sheet(title, Text(more)) {
            tile("Drag Hansom into the \(page == "ScreenCapture" && Self.sound ? "first list" : "list") in System Settings", drags: true) { Image(systemName: "hand.draw").font(.system(size: 16)).foregroundStyle(Color.hint) }
            VStack(spacing: 4) {
                small("macOS calls this \(name).")
                small("Already there? Turn it on. You can also add it with the + under the list.")
                if restarts { small("Already on, but nothing happens here? Restart Hansom.") }
            }.padding(.top, 12)
        } buttons: {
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
        case .bedrock: "Your AWS account, with the AWS CLI or a key"
        case .openrouter: "Sign in with your browser"
        case .openai: "ChatGPT plan or API key"
        case .anthropic, .gemini: "API key"
        case .azure: "Your Azure address and key"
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
        if setup.model == .ok { main("Continue") { (setup.page, setup.changes) = (setup.changes ? .ready : .apps, false) } } else if setup.loggingIn != nil { main("Cancel Sign-In", setup.cancelLogin) } else if setup.signingIn != nil {
            main("Cancel Sign-In") { setup.signingIn = nil }
        } else if setup.model == .checking { main("Checking…") {}.disabled(true) } else if settings.provider == .openrouter, settings.key.isEmpty { main("Sign In to OpenRouter", setup.signIn) } else if settings.provider == .local, case .problem = setup.model {
            if settings.runner.app == nil { main("Get \(settings.runner.name)") { NSWorkspace.shared.open(URL(string: settings.runner.page)!) } } else { main("Open \(settings.runner.name)") { setup.openRunner(then: list) } }
        } else if settings.plan, Settings.codex == nil {
            main("Get Codex") { NSWorkspace.shared.open(Setup.getCodex) }
        } else if settings.plan, setup.signedOut, setup.model != .unknown { main("Sign In to ChatGPT", setup.signInToChatGPT) } else if login, Setup.awsTool == nil || oldCLI {
            main(Setup.awsTool == nil ? "Get the AWS CLI" : "Update the AWS CLI") { NSWorkspace.shared.open(URL(string: "https://aws.amazon.com/cli/")!) }
        } else if login, setup.model != .unknown || !settings.signedIn { main("Sign In to AWS", setup.signInToAWS) } else { main("Check Connection", check) }
    }

    // MARK: speaking

    @ViewBuilder private var speech: some View {
        let microphone = "Hansom is not allowed to use the microphone. Turn it on in\nSystem Settings > Privacy & Security > Microphone."
        switch voice.model {
        case .none: Text("Hansom uses NVIDIA’s Parakeet v3, a 480 MB download, once.\nmacOS will ask about the microphone.\nYou can also do this later in Hansom’s settings.")
        case .loading(let done):
            ProgressView(value: done).frame(width: 240, height: 17)
            Text((done < 0.99 ? "Downloading… You can continue. It finishes by itself." : "Preparing it for this Mac. You can continue.") + (voice.refused ? "\n\(microphone)" : "")).padding(.top, 8)
        case .ready where voice.refused: Text("\(sign("exclamationmark.triangle.fill", .orange)) \(microphone)")
        case .ready: Text("\(sign("checkmark.circle.fill", .green)) Voice input is installed")
        case .problem(let why): Text("\(sign("exclamationmark.triangle.fill", .orange)) \(why)\nYou can also do this later in Hansom’s settings.")
        }
    }

    private func sign(_ name: String, _ color: Color) -> Text { Text(Image(systemName: name)).foregroundStyle(color) }
}

/// Hansom itself, as a file to drag.
private struct DragSource: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Source() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Source: NSView, NSDraggingSource {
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
    }
}
