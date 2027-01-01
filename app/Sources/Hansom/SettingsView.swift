import AVFoundation
import SwiftUI

/// The settings, a page at a time. What is changed counts at once; there is nothing to save.
struct SettingsView: View {
    enum Page: String, CaseIterable {
        case general = "General", apps = "Apps", model = "AI", voice = "Voice", assistants = "Assistants", experimental = "Experimental"
        var sign: String {
            switch self {
            case .general: return "gearshape"
            case .apps: return "square.grid.2x2"
            case .model: return "sparkles"
            case .voice: return "mic"
            case .assistants: return "point.3.connected.trianglepath.dotted"
            case .experimental: return "flask"
            }
        }
    }

    var page: Page
    @ObservedObject var setup: Setup
    @ObservedObject var settings: Settings
    @ObservedObject var voice: Voice
    /// In the first start: without what can wait.
    var short = false
    var check: () -> Void = {}, list: () -> Void = {}
    @StateObject private var now = Now()
    /// The two shortcuts.
    static let opens = "Open Hansom", talks = "Hold to talk"

    var body: some View {
        Form {
            switch page {
            case .general: general
            case .apps: AccessPage(settings: settings)
            case .model: model
            case .voice: speech
            case .assistants: assistants
            case .experimental: experimental
            }
        }
        .formStyle(.grouped).scrollBounceBehavior(.basedOnSize).frame(width: short ? 480 : 540).frame(maxHeight: (NSScreen.main?.visibleFrame.height ?? 800) - 110)
    }

    // MARK: the model

    /// In the first start it is one short list.
    @ViewBuilder private var model: some View {
        let provider = Picker("Provider", selection: Binding {
            settings.picked && !settings.hostOnly ? settings.provider : nil
        } set: { if let value = $0 { settings.pick(value) } }) {
            if !settings.picked || settings.hostOnly { Text("Choose a provider…").tag(nil as Settings.Provider?) }
            ForEach(Settings.Provider.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
        let choice = LabeledContent("Model") { ModelPicker(setup: setup, settings: settings, list: list) }
        if short {
            Section {  // the provider was chosen on the page before, and a problem stands at the top of this one
                signIn
                choice
                if case .problem = setup.model {} else { connection }
            }
        } else {
            Section("Account") {
                if settings.hostOnly {
                    Text("Claude Code or Codex uses its own account to edit selected text. Choose a provider here to ask for other tasks in Hansom.")
                }
                provider
                if settings.picked, !settings.hostOnly, [.other, .azure].contains(settings.provider), !settings.address.isEmpty {
                    LabeledContent("Destination", value: settings.guideProvider)
                }
                if settings.picked, !settings.hostOnly {
                    signIn
                    connection
                }
            }
            if settings.picked, !settings.hostOnly {
                Section("Model") {
                    choice
                    if settings.thinks { Picker(selection: $settings.thinking) { ForEach(Settings.levels.indices, id: \.self) { Text(Settings.levels[$0].1) } } label: {
                        Text("Thinking")
                        Text(settings.plan ? "Higher is slower and uses more of your plan." : "Higher is slower and usually costs more.")
                    } }
                }
            }
            if !settings.hostOnly {
                Section("AI websites") {
                    LabeledContent {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Settings.lookups, id: \.0) { id, name in
                                Toggle(name, isOn: Binding { settings.sites.contains(id) } set: { settings.sites = settings.sites.filter { $0 != id } + ($0 ? [id] : []) }).toggleStyle(.checkbox)
                            }
                        }.fixedSize()
                    } label: {
                        Text("For research, Hansom may open these sites in your browser and ask them about your task.")
                    }
                }
            }
        }
    }

    /// Is it connected, and what to do for that.
    private var connection: some View {
        LabeledContent {
            HStack {
                if !short { account }
                if setup.model == .checking { ProgressView().controlSize(.small) } else if !short, setup.model != .ok, settings.filledIn { Button(setup.model == .unknown ? "Check Connection" : "Check Again", action: check) }
            }
        } label: {
            switch setup.model {
            case .unknown: Text(setup.fetched.map { "Getting OpenAI’s sign-in, \(Int($0 * 100))%" } ?? (setup.signingIn != nil || setup.loggingIn != nil ? "Finish in your browser" : settings.filledIn ? "Not checked yet" : settings.signedIn ? "Choose a model" : [.other, .azure].contains(settings.provider) && settings.address.isEmpty ? "No address yet" : settings.plan ? "Not signed in" : settings.provider == .openrouter || settings.provider == .bedrock && settings.aws == .browser ? "Not signed in" : "No key yet")).foregroundStyle(.secondary)
            case .checking: Text("Checking…").foregroundStyle(.secondary)
            case .ok: Label { Text("Connected") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            case .problem(let why): Label { Text(why).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            if !short, signsInToAWS { Text("Signing in needs the [AWS CLI](https://aws.amazon.com/cli/).") }
        }
    }

    private var signsInToAWS: Bool { settings.provider == .bedrock && (settings.aws == .browser || settings.aws == .profile && Settings.profiles()[settings.profile]?.isEmpty == false) }

    /// The button for the sign-in, where there is one.
    @ViewBuilder private var account: some View {
        if signsInToAWS {
            if setup.loggingIn != nil { Button("Cancel Sign-In", action: setup.cancelLogin) } else if case .problem = setup.model { Button("Sign In…", action: setup.signInToAWS) } else {
                Button(setup.model == .ok || settings.signedIn ? "Sign In Again…" : "Sign In…", action: setup.signInToAWS)
            }
        } else if settings.plan {
            if setup.busy { Button("Cancel Sign-In", action: setup.cancelLogin) } else if !setup.signedOut {
                Button("Sign Out…") { now.leaves = true }.alert("Sign out of ChatGPT?", isPresented: $now.leaves) {
                    Button("Sign Out", role: .destructive, action: setup.signOutOfChatGPT)
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Codex on this Mac is signed out too. The ChatGPT app and website stay signed in.") }
            } else { Button("Sign In…", action: setup.signInToChatGPT) }
        } else if settings.provider == .local {
            if settings.runner.app == nil, setup.model != .ok { Link("Get \(settings.runner.name)", destination: URL(string: settings.runner.page)!) } else if case .problem = setup.model { Button("Open \(settings.runner.name)") { setup.openRunner(then: list) } }
        } else if settings.provider == .openrouter {
            if setup.signingIn != nil { Button("Cancel Sign-In") { setup.signingIn = nil } } else if settings.key.isEmpty { Button("Sign In…") { setup.signIn() } } else {
                Button("Sign Out") {
                    settings.setKey("", for: settings.address)
                    edited()
                }
            }
        }
    }

    /// An address, and the sign-in or key for it.
    @ViewBuilder private var signIn: some View {
        switch settings.provider {
        case .bedrock:
            Picker(selection: $settings.aws) {
                Text("AWS profile").tag(Settings.AWS.profile)
                Text("Browser").tag(Settings.AWS.browser)
                Text("API key").tag(Settings.AWS.key)
            } label: {
                Text("Sign in with")
                if settings.aws == .key { Text("Short-term keys only. [Get one](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys-generate.html)").foregroundStyle(Color.hint) }
            }
            switch settings.aws {
            case .profile:
                let profiles = Settings.profiles()
                Picker("Profile", selection: $settings.profile) {
                    Text("Default").tag("")
                    ForEach(profiles.keys.filter { !$0.isEmpty }.sorted(), id: \.self) { Text($0) }
                    if !settings.profile.isEmpty, profiles[settings.profile] == nil { Text(settings.profile).tag(settings.profile) }
                }
            case .browser: EmptyView()
            case .key:
                Typed("API key", "bedrock-api-key-…", settings.key, secret: true, edited: edited) { [place = settings.keyPlace] in
                    if $0.isEmpty || $0.hasPrefix("bedrock-api-key-") { settings.setKey($0, for: place) } else { setup.model = .problem("Hansom takes only short-term Bedrock keys. They start with bedrock-api-key-.") }
                }
            }
            Picker("Region", selection: $settings.region) {
                ForEach(Settings.regions, id: \.0) { Text("\($0) (\($1))") }
                if !Settings.regions.contains(where: { $0.0 == settings.region }) { Text(settings.region).tag(settings.region) }
            }
        case .openrouter:
            if short, !settings.key.isEmpty { LabeledContent("Account") { account } }
            Toggle("Use only providers that don’t keep your data", isOn: $settings.keepsNothing)
        case .local:
            Picker(selection: $settings.runner) { ForEach(Settings.runners, id: \.self) { Text($0.name) } } label: {
                Text("App")
                Text("The AI runs on your Mac. Small models make more mistakes.").foregroundStyle(Color.hint)
            }.onAppear(perform: list).onChange(of: settings.runner, list)
        case .openai, .anthropic, .gemini, .azure, .other:
            if settings.provider == .azure { Typed("Address", "https://your-name.openai.azure.com", settings.azureAddress, edited: edited) { settings.azureAddress = $0 } }
            if settings.provider == .other { Typed("Address", "https://your-gateway/v1 (OpenAI’s format)", settings.otherAddress, edited: edited) { settings.otherAddress = $0 } }
            if settings.provider == .openai {
                Picker(selection: $settings.chatGPT) {
                    Text("ChatGPT plan").tag(true)
                    Text("API key").tag(false)
                } label: {
                    Text("Sign in with")
                    if settings.chatGPT, short { Text("Opens your browser." + (Settings.codex == nil ? " Downloads OpenAI’s Codex first, 120 MB." : "")).foregroundStyle(Color.hint) } else if settings.chatGPT { Text("You sign in at OpenAI, in your browser. Hansom never sees your password." + (Settings.codex == nil ? " The first time, Hansom downloads OpenAI’s own program for this, called Codex (120 MB)." : " It goes through Codex, OpenAI’s own program on this Mac.") + " The data settings of your ChatGPT account apply.").foregroundStyle(Color.hint) }
                }
            }
            if !settings.address.isEmpty {
                Typed("API key", settings.provider == .other ? "Optional" : "Required", settings.key, secret: true, edited: edited) { [address = settings.address] in settings.setKey($0, for: address) }.id(settings.address)
                if settings.key.isEmpty, let page = settings.keyPage { Link("Get an API key from \(settings.provider.rawValue)", destination: page) }
            }
        }
    }


    /// What was checked is not what is in the field any more.
    private func edited() { setup.model = .unknown }

    // MARK: how it behaves

    @ViewBuilder private var general: some View {

        Section {
            LabeledContent(Self.opens) { Recorder(settings: settings, name: Self.opens, keys: $settings.shortcut) }
            Toggle("Open at login", isOn: $settings.atLogin)
            Picker("Appearance", selection: $settings.look) {
                Text("Same as this Mac").tag("")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            Picker(selection: $settings.browser) {
                let own = Settings.ownBrowser?.deletingPathExtension().lastPathComponent
                Text("Same as this Mac" + (own.map { " (\($0))" } ?? "")).tag("")
                Divider()
                ForEach(Settings.browsers(), id: \.id) { Text($0.name) }
            } label: {
                Text("Browser for web tasks")
                Text("Used when the task isn’t already in a browser.")
            }
        }
        Section {
            Picker(selection: Binding { settings.keepLogs } set: { days in
                if Harness.old(days).isEmpty { settings.keepLogs = days } else { settings.keepFewer = days }
            }) {
                Text("Never").tag(0)
                Text("30 days").tag(30)
                Text("Forever").tag(-1)
            } label: {
                Text("Keep task logs")
                Text("They stay on this Mac: your request, the text Hansom read, what it did and its answer. No pictures, no sound. Usage counts the tasks that are kept.")
            }
            .alert("Delete task logs?", isPresented: Binding { settings.keepFewer != nil } set: { if !$0 { settings.keepFewer = nil } }, presenting: settings.keepFewer) { days in
                Button("Delete", role: .destructive) { settings.keepLogs = days }
                Button("Cancel", role: .cancel) {}
            } message: { days in
                let count = Harness.old(days).count, logs = count == 1 ? "1 task log" : "\(count) task logs"
                Text(days == 0 ? "This deletes all \(logs) and their usage on this Mac now, and Hansom saves no new ones. You can’t undo this." : "This deletes \(logs) older than \(days) days and their usage now. You can’t undo this.")
            }
            LabeledContent("Task logs folder") { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Harness.logs.appendingPathComponent("runs")]) } }
        }
        Section {
            let delegate = NSApp.delegate as? App
            if let on = delegate?.updates.on { Toggle("Look for a new version once a day", isOn: Binding { delegate?.updates.on ?? on } set: { delegate?.updates.on = $0 }) }
            LabeledContent {
                Button("Check for Updates…") { delegate?.showUpdates() }
            } label: {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Version \(App.number)")
                        Text(delegate?.updates.on == nil ? "Opens the page with the newest version." : "A new one installs with one click.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var experimental: some View {
        Section {
            GuideLibrary(guides: settings.guides)
        } header: { Text("Task guides") } footer: { Text("Enabled guides appear in the task bar’s book menu.") }
        if Behind.works {
            Section {
                Toggle(isOn: $settings.behind) {
                    Text("Work in the background")
                    Text("Keep using your Mac while Hansom works. It pauses when you switch to its app. Press Esc twice to stop. Some websites need Hansom in front.")
                }
            }
        }
    }

    // MARK: other assistants

    private var assistants: some View {
        Section {
            Toggle(isOn: $settings.agents) {
                Text("Connect local assistants")
                Text(!settings.agents || settings.told.isEmpty ? "Available in Claude Code and Codex when installed." : "Connected to \(settings.told.formatted()).")
            }
            if settings.agents {
                Toggle(isOn: $settings.hostControl) {
                    Text("Let my assistant work in a document")
                    Text(settings.hostControl ? "Your assistant uses its own account. Open a new session to use it." : "Use your assistant’s account to edit selected text.")
                }
                if settings.hostControl {
                    Text("Approve a document to share its text. Click or type in the editor to take over.")
                }
                LabeledContent("Other assistants") {
                    Button(now.copied ? "Copied" : "Copy MCP Settings") {
                        NSPasteboard.general.clearContents()
                        now.copied = NSPasteboard.general.setString(Agents.forOthers, forType: .string)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { now.copied = false }
                    }
                }
            }
        }
    }

    private final class Now: ObservableObject {
        @Published var copied = false
        @Published var removes = false
        @Published var leaves = false
    }

    // MARK: speaking

    @ViewBuilder private var speech: some View {
        if voice.model == .ready {
            Section("Speaking") {
                LabeledContent(Self.talks) { Recorder(settings: settings, name: Self.talks, keys: $settings.talk) }
                let all = Voice.microphones, chosen = settings.microphone, own = AVCaptureDevice.default(for: .audio)?.localizedName
                let gone = !chosen.isEmpty && !all.contains { $0.uniqueID == chosen[0] }
                Picker(selection: Binding { chosen.first ?? "" } set: { id in settings.microphone = all.first { $0.uniqueID == id }.map { [id, $0.localizedName] } ?? [] }) {
                    Text("Same as this Mac" + (own.map { " (\($0))" } ?? "")).tag("")
                    Divider()
                    ForEach(all, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    if gone { Text(chosen.last ?? "").tag(chosen[0]) }
                } label: {
                    Text("Microphone")
                    if gone { warning("Not connected. Hansom uses this Mac’s microphone.") }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification).merge(with: NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification))
                    .receive(on: DispatchQueue.main)) { _ in voice.objectWillChange.send() }
            }
        }
        Section("Voice input") {
            LabeledContent {
                switch voice.model {
                case .none, .problem: Button("Download 480 MB", action: voice.install)
                case .loading(let done):
                    HStack {
                        ProgressView(value: done).frame(width: 90)
                        Button("Cancel", action: voice.remove)
                    }
                case .ready: Button("Remove…") { now.removes = true }
                }
            } label: {
                Text(voice.model == .ready ? "Installed, 480 MB" : "Speak instead of typing")
                switch voice.model {
                case .none: Text("NVIDIA’s Parakeet v3, in 25 languages.\nYour voice never leaves your Mac.")
                case .loading(let done): Text(done < 0.99 ? "Downloading…" : "Preparing it for this Mac. This takes a minute, once.")
                case .ready: Text("NVIDIA’s Parakeet v3. Your voice never leaves your Mac.")
                case .problem(let why): warning(why)
                }
            }
            .alert("Remove voice input?", isPresented: $now.removes) {
                Button("Remove", role: .destructive, action: voice.remove)
                Button("Cancel", role: .cancel) {}
            } message: { Text("This deletes its 480 MB from this Mac. To use your voice again, download it again.") }
        }
    }
}

/// The chosen model. A click opens the list of all, with a search.
private struct ModelPicker: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: Settings
    let list: () -> Void
    @StateObject private var now = Now()

    var body: some View {
        Button {
            now.open = true
            list()
        } label: {
            HStack(spacing: 6) {
                Text(settings.model.isEmpty ? "Choose…" : settings.choices.first { $0.id == settings.model }?.name ?? settings.model).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }.frame(maxWidth: 260)
        }
        .fixedSize().accessibilityLabel("Model: \(settings.choices.first { $0.id == settings.model }?.name ?? settings.model)").popover(isPresented: $now.open, arrowEdge: .bottom) { ModelList(setup: setup, settings: settings, list: list) { now.open = false } }
    }

    private final class Now: ObservableObject { @Published var open = false }
}

struct ModelList: View {
    @ObservedObject var setup: Setup
    @ObservedObject var settings: Settings
    let list: () -> Void, done: () -> Void
    @StateObject private var now = Now()
    @FocusState private var typing: Bool

    /// Those with every word of the search; and what was typed itself, for one that is not in the list.
    private var found: [Settings.Choice] {
        let text = now.text.trimmingCharacters(in: .whitespaces), words = text.lowercased().split(separator: " "), all = settings.choices
        let found = all.filter { m in words.allSatisfy { "\(m.name) \(m.id)".lowercased().contains($0) } }
        return found + (text.isEmpty || text.contains(" ") || all.contains { $0.id == text } ? [] : [.init(id: text, name: "Use “\(text)”")])
    }

    var body: some View {
        let found = found
        return VStack(spacing: 0) {
            TextField("Search", text: $now.text, prompt: Text("Search, or type a model ID")).textFieldStyle(.roundedBorder).autocorrectionDisabled().focused($typing).padding(10)
                .onAppear { typing = true }.onChange(of: now.text) { now.at = 0 }
                .onSubmit { if self.found.indices.contains(now.at) { choose(self.found[now.at]) } }
                .onKeyPress(.downArrow) { move(1) }.onKeyPress(.upArrow) { move(-1) }
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) { ForEach(Array(found.enumerated()), id: \.element.id) { row($1, $0 == now.at) } }.padding(5)
                }.onChange(of: now.at) { if found.indices.contains(now.at) { scroll.scrollTo(found[now.at].id) } }
            }
            Divider()
            HStack(spacing: 6) {
                if setup.listing { ProgressView().controlSize(.small) }
                Text(setup.listing ? "Getting the list…" : setup.noList.map { "Hansom could not get the full list. \($0)" } ?? ([.bedrock, .openrouter].contains(settings.provider) ? "\(settings.choices.count) models" : "Hansom needs a model that can see pictures."))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !setup.listing, setup.noList != nil { Button("Try Again", action: list) }
            }.font(.callout).foregroundStyle(.secondary).padding(10)
        }.frame(width: 400, height: 400)
    }

    private func row(_ m: Settings.Choice, _ lit: Bool) -> some View {
        Button { choose(m) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.name).lineLimit(1)
                    Text(m.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "checkmark").opacity(m.id == settings.model ? 1 : 0).accessibilityHidden(m.id != settings.model)
            }.padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 6).fill(lit ? Color.accentColor.opacity(0.2) : .clear))
        }.buttonStyle(.plain)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        now.at = min(max(0, now.at + by), max(0, found.count - 1))
        return .handled
    }

    private func choose(_ m: Settings.Choice) {
        settings.model = m.id
        done()
    }

    private final class Now: ObservableObject {
        @Published var text = ""
        @Published var at = 0
    }
}

/// Orange words are hard to read; an orange sign is not.
private func warning(_ text: String) -> Text { Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(.orange)) \(text)") }

/// A line to type in. It counts when the user presses Return or goes elsewhere, not at every letter.
private struct Typed: View {
    let name: String, hint: String, value: String, secret: Bool, edited: () -> Void, done: (String) -> Void
    @StateObject private var now = Now()
    @FocusState private var typing: Bool

    init(_ name: String, _ hint: String, _ value: String, secret: Bool = false, edited: @escaping () -> Void, _ done: @escaping (String) -> Void) {
        (self.name, self.hint, self.value, self.secret, self.edited, self.done) = (name, hint, value, secret, edited, done)
    }

    var body: some View {
        Group {
            if secret { SecureField(name, text: $now.text, prompt: Text("")) } else { TextField(name, text: $now.text, prompt: Text("")) }
        }
        .textFieldStyle(.roundedBorder).focused($typing).autocorrectionDisabled().accessibilityHint(hint)
        .overlay(alignment: .trailingFirstTextBaseline) { if now.text.isEmpty { Welcome.hint(hint).padding(.trailing, 6) } }
        .onAppear { now.text = value }.onSubmit(finish).onChange(of: typing) { if !typing { finish() } }.onDisappear(perform: finish)
        .onChange(of: value) { now.text = value }.onChange(of: now.text) { if now.text != value { edited() } }
    }

    private func finish() { if now.text != value { done(now.text) } }

    // Not @State: that needs all of Xcode to build.
    private final class Now: ObservableObject { @Published var text = "" }
}

/// Click, then press the new keys. Esc keeps the old ones, Delete takes them away.
private struct Recorder: View {
    @ObservedObject var settings: Settings
    let name: String
    @Binding var keys: Shortcut?
    @StateObject private var now = Now()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button(now.monitor != nil ? "Press the keys…" : keys?.text ?? "Set…") { now.monitor != nil ? stop() : record() }
                    .accessibilityLabel("\(name): \(keys?.text ?? "none"). Click to change it.")
                if keys != nil, now.monitor == nil {
                    Button { keys = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Clear").accessibilityLabel("Clear \(name)")
                }
            }
            if let problem = now.problem ?? settings.refused[name] { warning(problem).font(.callout).foregroundStyle(.secondary) }
        }.onDisappear(perform: stop)
    }

    private func record() {
        (settings.recording, settings.refused[name], now.problem, now.single) = (true, nil, nil, nil)
        now.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { e in
            if e.type == .flagsChanged {
                if Shortcut.isDown(e) { now.single = Shortcut(key: Int(e.keyCode), modifiers: 0) } else if let single = now.single, single.key == Int(e.keyCode) {
                    keys = single  // let go again, with nothing else pressed
                    stop()
                } else { now.single = nil }
                return e
            }
            now.single = nil
            guard e.type == .keyDown else {
                DispatchQueue.main.async(execute: stop)  // after the button itself has had the click
                return e
            }
            let new = Shortcut(e)
            if new.modifiers == 0, e.keyCode == 53 { stop() } else if new.modifiers == 0, e.keyCode == 51 {
                keys = nil
                stop()
            } else {
                now.problem = new.problem
                if now.problem == nil {
                    keys = new
                    stop()
                }
            }
            return nil
        }
    }

    private func stop() {
        guard let monitor = now.monitor else { return }
        NSEvent.removeMonitor(monitor)
        (now.monitor, settings.recording) = (nil, false)
    }

    private final class Now: ObservableObject {
        @Published var problem: String?
        var single: Shortcut?
        @Published var monitor: Any?
    }
}
