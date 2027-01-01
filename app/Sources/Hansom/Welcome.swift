import SwiftUI

/// The first start: one thing at a time, with one button that goes on.
struct Welcome: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: Settings
    @ObservedObject var voice: Voice
    @StateObject var apps = Installed()
    @StateObject var hostEditors = Installed()
    @StateObject private var diagnostic = Diagnostic()
    var check: () -> Void = {}, list: () -> Void = {}, start: () -> Void = {}
    @AccessibilityFocusState private var atTitle: Bool

    private enum Step: Equatable { case control, screen, input, restart, page(Setup.Page) }
    private var step: Step {
        if !setup.control { return .control }
        if !setup.screen { return setup.screenGiven ? .restart : .screen }
        if !setup.allowed { return .input }
        return .page(setup.plannerReady ? setup.page : min(setup.page, .connect))
    }
    private var number: Int? {
        switch step {
        case .control: 1
        case .screen, .input, .restart: 2
        case .page(let page): [.providers: 3, .connect: 3, .apps: 4][page]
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
        case .page(.apps) where settings.hostOnly: return { setup.page = .providers }
        case .page(let page): return { setup.page = Setup.Page(rawValue: page.rawValue - 1)! }
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Face(mood: step == .page(.ready) ? .done : .waiting, size: 55).padding(.top, 34)
            HStack(spacing: 8) {
                if let number { ForEach(1..<5) { Circle().fill(Color.primary.opacity($0 == number ? 0.75 : 0.15)).frame(width: 5, height: 5) } }
            }.frame(height: 5).padding(.top, 21).accessibilityElement(children: .ignore).accessibilityLabel(number.map { "Step \($0) of 4" } ?? "")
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
            sheet("How will you use Hansom?", Text("Choose where to give your requests.")) {
                card(Form {
                    route("My ChatGPT plan", detail: "Ask in Hansom") {
                        setup.pick(.openai)
                        settings.chatGPT = true
                    }
                    route("Claude Code or Codex", detail: "Edit selected text with your account") {
                        settings.useHost()
                        (setup.page, setup.changes) = (.apps, false)
                    }
                    DisclosureGroup("API or local model", isExpanded: $setup.moreProviders) {
                        ForEach(Settings.Provider.allCases, id: \.self, content: provider)
                    }
                })
            } buttons: {}
        case .page(.connect):
            sheet("Connect to \(connectionName)", connectionDetail) {
                card(SettingsView(page: .model, setup: setup, settings: settings, voice: voice, short: true, check: check, list: list))
            } buttons: { connect }
        case .page(.apps):
            let choices = settings.hostOnly ? hostEditors : apps
            sheet(settings.hostOnly ? "Choose your text editor" : "Choose the apps Hansom can use", Text(settings.hostOnly ? "Turn on your editor. You approve each document before your assistant can read it and edit selected text." : "Your model receives your request, text and sometimes pictures from the apps you allow.")) {
                card(Form { AppList(settings: settings, list: choices, height: 192, hostSetup: settings.hostOnly) }).onAppear {
                    let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
                    if choices.apps.isEmpty { choices.load(first: [Settings.ownBrowser, NSRunningApplication.finder?.bundleURL].compactMap { $0 } + open, forHost: settings.hostOnly) }
                }
            } buttons: {
                main(settings.hostOnly && !hostEditors.apps.contains(where: settings.access.allows) ? "Choose Editor Later" : "Continue", key: choices.search.isEmpty) {
                    (setup.page, choices.search) = (.ready, "")
                }
            }
        case .page(.ready):
            let hostNext = hostEditors.apps.contains(where: settings.access.allows)
                ? "Select text in your editor, start a new Claude Code or Codex session and ask it to edit your selection."
                : "Allow your editor in Settings → Apps. Then start a new Claude Code or Codex session and ask it to edit selected text."
            sheet(settings.hostOnly ? "Use Hansom in your assistant" : "Hansom is ready", settings.hostOnly ? Text(hostNext) : Text("Click \(Text(Image(nsImage: Self.tie)).accessibilityLabel("the bow tie")) in the menu bar\(settings.shortcut.map { ", or press \($0.text)" } ?? "").")) {
                card(Form { Section {
                    LabeledContent(settings.hostOnly ? "Take over" : "Pause") { Text(settings.hostOnly ? "Click or type in your editor" : "Move the mouse or press a key").foregroundStyle(Color.hint) }
                    LabeledContent("Stop") { Text("Press Esc twice").foregroundStyle(Color.hint) }
                    if !settings.hostOnly {
                        HStack {
                            Text("AI provider")
                            Spacer(minLength: 24)
                            Text(settings.provider == .other ? URL(string: settings.address)?.host ?? "Your own" : settings.provider.rawValue).foregroundStyle(Color.hint).lineLimit(1).truncationMode(.middle)
                            Button("Change…") { (setup.changes, setup.before, setup.page) = (true, settings.provider, .providers) }
                        }
                    }
                } })
            } buttons: {
                if settings.hostOnly { main("Finish Setup") { NSApp.keyWindow?.performClose(nil) } } else { main("Start a Task", start) }
            }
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
                if let problem {
                    Button("Error Details") { diagnostic.open = true }
                        .popover(isPresented: $diagnostic.open) {
                            Self.errorDetails(problem)
                        }
                }
                buttons()
            }.frame(width: 440, height: 29).padding(.top, 21)
        }
    }

    static func errorDetails(_ problem: String) -> some View {
        ScrollView {
            Text(problem).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }.frame(width: 360, height: 170)
    }

    private final class Diagnostic: ObservableObject { @Published var open = false }

    /// What the page needs between its words and its buttons, without scrolling.
    private var room: CGFloat {
        switch step {
        case .page(.providers): return setup.moreProviders ? 405 : 142
        case .page(.connect): return settings.plan || settings.provider == .openrouter ? 130 : 230
        case .page(.apps):
            if settings.hostOnly, hostEditors.search.isEmpty {
                let count = hostEditors.shown(hostSetup: true, access: settings.access).count
                return min(230, 40 + 42 * CGFloat(max(1, count)))
            }
            return 230
        case .page(.ready): return settings.hostOnly ? 80 : 120
        default: return 0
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

    private var connectionName: String {
        if settings.provider == .other { return "your provider" }
        return settings.provider == .local ? settings.runner.name : settings.provider.rawValue
    }

    private var connectionDetail: Text {
        if let progress = setup.fetched { return Text("Downloading, \(Int(progress * 100))%. Then your browser opens.") }
        if setup.loggingIn != nil { return Text("Sign in in your browser.") }
        if let problem { return Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(problem)") }
        if settings.provider == .local { return Text("The model runs on your Mac.") }
        return Text(settings.plan ? "Hansom uses your ChatGPT plan through Codex. Your plan limits apply." : "Your API provider bills this use to your provider account.")
    }

    private func provider(_ one: Settings.Provider) -> some View {
        let connected = one == settings.provider && setup.model == .ok
        return route(one.rawValue, detail: connected ? "Connected" : note(one), connected: connected) {
            setup.pick(one)
            if one == .openai { settings.chatGPT = false }
        }
    }

    private func route(_ title: String, detail: String, connected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                Spacer()
                if connected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true) }
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.hint)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.hint).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func note(_ one: Settings.Provider) -> String {
        switch one {
        case .bedrock: "Your AWS account"
        case .openrouter: "Browser sign-in"
        case .openai: "API key"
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
