import AppKit
import Carbon
import CryptoKit
import ServiceManagement

/// What the user chose. It is kept by macOS with the app's other preferences;
/// an API key is in the Keychain, under the address it is for.
final class Settings: ObservableObject {
    enum Provider: String, CaseIterable {
        case bedrock = "Amazon Bedrock", anthropic = "Anthropic", gemini = "Google Gemini", azure = "Microsoft Azure", local = "Ollama or LM Studio", openai = "OpenAI", openrouter = "OpenRouter", other = "Other"
    }
    enum AWS: String { case profile, browser, key }
    /// A model to choose from.
    struct Choice: Equatable { var id: String, name: String }

    /// The ones that did our own tasks well, best first. Bedrock's are for its US regions; see `known`.
    private static let models: [String: [(id: String, name: String)]] = [
        Provider.bedrock.rawValue: [("us.openai.gpt-6.1-sol", "GPT-6.1 Sol (recommended)"), ("us.openai.gpt-6.2-sol", "GPT-6.2 Sol"),
                   ("us.openai.gpt-6.1-terra", "GPT-6.1 Terra"), ("us.anthropic.claude-sonnet-5-6", "Claude Sonnet 5.6")],
        Provider.openai.rawValue: [("gpt-6.1-sol", "GPT-6.1 Sol (recommended)"), ("gpt-6.2-sol", "GPT-6.2 Sol"), ("gpt-6.1-terra", "GPT-6.1 Terra")],
        "ChatGPT": [("default", "Default (chosen by OpenAI)")],
        Provider.anthropic.rawValue: [("claude-sonnet-5-6", "Claude Sonnet 5.6")],
        Provider.openrouter.rawValue: [("openai/gpt-6.1-sol", "GPT-6.1 Sol (recommended)"), ("openai/gpt-6.2-sol", "GPT-6.2 Sol"), ("openai/gpt-6.1-terra", "GPT-6.1 Terra"),
                      ("anthropic/claude-sonnet-5.6", "Claude Sonnet 5.6")],
    ]
    static func offers(_ p: Provider) -> [String] { models[p.rawValue]?.map(\.id) ?? [] }
    /// Those with every model above.
    static let regions = [("us-east-1", "N. Virginia"), ("us-east-2", "Ohio"), ("us-west-1", "N. California"), ("us-west-2", "Oregon"), ("ca-central-1", "Canada"), ("sa-east-1", "São Paulo"),
                          ("eu-west-1", "Ireland"), ("eu-west-2", "London"), ("eu-west-3", "Paris"), ("eu-central-1", "Frankfurt"), ("eu-north-1", "Stockholm"),
                          ("ap-south-1", "Mumbai"), ("ap-southeast-1", "Singapore"), ("ap-southeast-2", "Sydney"), ("ap-northeast-1", "Tokyo"), ("ap-northeast-2", "Seoul"), ("ap-northeast-3", "Osaka")]
    static let levels = [("", "Low"), ("medium", "Medium"), ("high", "High")]
    static let lookups = [("chatgpt", "ChatGPT (chatgpt.com)"), ("claude", "Claude (claude.ai)"), ("google", "Google AI Mode (google.com)")]

    let guides: TaskGuides
    private let store: UserDefaults
    /// Something the harness should know has changed.
    var changed: () -> Void = {}

    /// The user said which one: until then nothing is asked of any.
    @Published private(set) var picked = false
    func pick(_ one: Provider) {
        hostOnly = false
        (provider, picked) = (one, true)
        save("provider", one.rawValue)
    }
    @Published var provider: Provider { didSet { if provider != oldValue { key = Self.key(for: keyPlace); model = Self.savedModel(models, store); save("provider", provider.rawValue) } } }
    @Published var model: String { didSet { save("model " + models, model) } }
    /// How much the model thinks before each reply, by `levels`.
    @Published var thinking: Int { didSet { save("thinking", thinking) } }
    /// How to sign in to OpenAI: with a ChatGPT plan, else with an API key.
    @Published var chatGPT: Bool { didSet { key = Self.key(for: keyPlace); model = Self.savedModel(models, store); save("chatgpt", chatGPT) } }
    var plan: Bool { provider == .openai && chatGPT }
    /// Whose models: a plan has its own.
    private var models: String { plan ? "ChatGPT" : provider == .local ? runner.name : provider.rawValue }
    /// An app that runs models on this Mac.
    struct Runner: Hashable { var name: String, id: String, port: Int, page: String
        var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    }
    static let runners = [Runner(name: "LM Studio", id: "ai.elementlabs.lmstudio", port: 1234, page: "https://lmstudio.ai/download"), Runner(name: "Ollama", id: "com.electron.ollama", port: 11434, page: "https://ollama.com/download")]
    /// The one that the user chose, else the one that is here.
    @Published var runner: Runner { didSet { save("runner", runner.name); model = Self.savedModel(models, store) } }
    /// How to sign in to Bedrock.
    @Published var aws: AWS { didSet { key = Self.key(for: keyPlace); save("aws", aws.rawValue) } }
    /// With OpenRouter: only companies that do not keep what they are sent.
    @Published var keepsNothing: Bool { didSet { save("keeps nothing", keepsNothing) } }
    /// Sign-ins to AWS since the start: the same profile may be another account now.
    var signIns = 0 {
        didSet { store.set(UUID().uuidString, forKey: "history sign-in " + provider.rawValue); guides.clear() }
    }
    /// What the provider offers, and the settings that was for.
    @Published var offered: (to: String, models: [Choice]) = ("", [])
    @Published var profile: String { didSet { save("profile", profile) } }
    @Published var region: String { didSet {
        save("region", region)
        if provider == .bedrock, let i = known(in: oldValue).firstIndex(where: { $0.id == model }), known[i].id != model { model = known[i].id }
    } }
    @Published var otherAddress: String { didSet { key = Self.key(for: keyPlace); save("address", otherAddress) } }
    @Published var azureAddress: String { didSet { key = Self.key(for: keyPlace); save("azure", azureAddress) } }
    @Published private(set) var key = ""
    /// The AI sites it may ask when a question takes a lot of searching; none: it searches the web itself.
    @Published var sites: [String] { didSet { save("sites", sites) } }
    /// The apps it may use.
    @Published var access: Access { didSet { access.save(store) } }
    /// Of the microphone it listens to: its number for macOS, and its name; empty: the Mac's own choice.
    @Published var microphone: [String] { didSet { store.set(microphone, forKey: "microphone") } }
    /// See Behind.swift.
    @Published var behind: Bool { didSet { store.set(behind, forKey: "behind") } }
    /// Of the bar and this window: light, dark, or empty for the same as the Mac.
    @Published var look: String { didSet { store.set(look, forKey: "look") } }
    var appearance: NSAppearance? { look.isEmpty ? nil : NSAppearance(named: look == "dark" ? .darkAqua : .aqua) }
    /// Of the browser it opens when none is in front; empty: the Mac's own.
    @Published var browser: String { didSet { save("browser", browser) } }
    /// Other agents may give it tasks.
    @Published var agents: Bool { didSet { store.set(agents, forKey: "agents"); if !settingUp { tellAgents() } } }
    /// Host access is opt-in. Each window still needs a separate local approval.
    @Published var hostControl: Bool { didSet { store.set(hostControl, forKey: "hostControl") } }
    @Published private(set) var hostOnly: Bool { didSet { store.set(hostOnly, forKey: "hostOnly") } }
    func useHost() {
        (hostOnly, hostControl, agents) = (true, true, true)
    }
    /// By `Harness.keep`. A task under way writes on in its deleted file, which is gone when it closes.
    @Published var keepLogs: Int { didSet { store.set(keepLogs, forKey: "keep logs"); Harness.clean() } }
    /// File names and session IDs only. Unfinished confirmed deletions survive a relaunch.
    var pendingDeletions: [String: [String]] {
        get { store.dictionary(forKey: "pending task deletions") as? [String: [String]] ?? [:] }
        set {
            if newValue.isEmpty { store.removeObject(forKey: "pending task deletions") }
            else { store.set(newValue, forKey: "pending task deletions") }
        }
    }
    /// The new choice, while the user is asked if older logs may go.
    @Published var keepFewer: Int?
    /// The agents that know of it.
    @Published var told: [String] = []
    func tellAgents() { Agents.tell(agents) { self.told = $0 } }
    /// Opens the bar.
    @Published var shortcut: Shortcut? { didSet { save("shortcut", shortcut.map { [$0.key, $0.modifiers] } ?? []) } }
    /// Held while speaking. It may be the same as the other one.
    @Published var talk: Shortcut? { didSet { save("talk", talk.map { [$0.key, $0.modifiers] } ?? []) } }

    /// The next keys are the new shortcut.
    @Published var recording = false
    /// The shortcut that did not work, by its name on the page, and why.
    @Published var refused: [String: String] = [:]

    init(store: UserDefaults = .standard) {
        self.store = store
        guides = TaskGuides(store: store)
        store.register(defaults: ["region": "us-east-1"])
        func text(_ name: String) -> String { store.string(forKey: name) ?? "" }
        let provider = Provider(rawValue: text("provider")) ?? .bedrock
        let chatGPT = store.object(forKey: "chatgpt") as? Bool ?? (store.object(forKey: "works") == nil)  // easier than a key, for who starts now
        (self.provider, self.chatGPT) = (provider, chatGPT)
        let local = Self.runners.first { $0.name == text("runner") } ?? Self.runners.first { $0.app != nil } ?? Self.runners[0]
        runner = local
        model = Self.savedModel(provider == .openai && chatGPT ? "ChatGPT" : provider == .local ? local.name : provider.rawValue, store)
        (profile, region, otherAddress, azureAddress, browser) = (text("profile"), text("region"), text("address"), text("azure"), text("browser"))
        aws = AWS(rawValue: text("aws")) ?? (Self.profiles().isEmpty ? .browser : .profile)
        sites = store.stringArray(forKey: "sites") ?? []
        keepsNothing = store.object(forKey: "keeps nothing") as? Bool ?? (store.object(forKey: "works") == nil && store.object(forKey: "provider") == nil)
        (access, microphone, behind) = (Access(store), store.stringArray(forKey: "microphone") ?? [], store.bool(forKey: "behind"))
        (agents, look, keepLogs) = (Agents.allowed(store), text("look"), Harness.keep(store))
        (hostControl, hostOnly) = (store.bool(forKey: "hostControl"), store.bool(forKey: "hostOnly"))
        thinking = min(max(0, store.integer(forKey: "thinking")), Self.levels.count - 1)
        func keys(_ name: String) -> Shortcut? { (store.array(forKey: name) as? [Int]).flatMap { $0.count == 2 ? Shortcut(key: $0[0], modifiers: $0[1]) : nil } }
        let usual = [optionKey, controlKey | optionKey, optionKey | shiftKey].map { Shortcut(key: kVK_Space, modifiers: $0) }
        let fresh = ["chatgpt", "provider", "works", "shortcut"].allSatisfy { store.object(forKey: $0) == nil }  // before the next line saves one of them
        shortcut = keys("shortcut") ?? (store.object(forKey: "shortcut") == nil ? usual.first { $0.problem == nil } : nil)
        if store.object(forKey: "talk") != nil {
            talk = keys("talk")  // An empty saved binding means the owner turned it off.
        } else if fresh {
            talk = shortcut
            store.set(shortcut.map { [$0.key, $0.modifiers] } ?? [], forKey: "talk")
        } else {
            talk = Shortcut(key: kVK_RightOption, modifiers: 0)  // Earlier installations used this default.
        }
        picked = store.object(forKey: "provider") != nil || store.object(forKey: "works") != nil
        store.set(chatGPT, forKey: "chatgpt")
        store.set(keepsNothing, forKey: "keeps nothing")  // on for whoever starts now, and it stays on once they are set up
        key = Self.key(for: keyPlace)
    }

    private static func savedModel(_ models: String, _ store: UserDefaults) -> String {
        store.string(forKey: "model " + models).flatMap { $0.isEmpty ? nil : $0 } ?? Self.models[models]?.first?.id ?? ""
    }

    /// The models to choose from. On Bedrock with the cross-region profile that the region has: the US one, else the global one.
    var known: [(id: String, name: String)] { known(in: region) }
    private func known(in region: String) -> [(id: String, name: String)] {
        let us = provider != .bedrock || region.hasPrefix("us-") || region.hasPrefix("ca-")
        return (Self.models[models] ?? []).map { (us ? $0.id : "global" + $0.id.dropFirst(2), $0.name) }
    }

    /// Those above, then the others that the provider offers.
    var choices: [Choice] {
        let offered = offered.to == asked ? offered.models : [], known = known.filter { k in offered.isEmpty || offered.contains { $0.id == k.id } }
        return known.map { k in Choice(id: k.id, name: k.name) } + offered.filter { o in !known.contains { $0.id == o.id } }
    }
    /// What the list of models depends on.
    var asked: String { [models, address, aws.rawValue, harnessProfile, region, "\(keepsNothing)", "\(key.isEmpty)"].joined(separator: "|") }

    private func save(_ name: String, _ value: Any) {
        store.set(value, forKey: name)
        if !guides.selected.isEmpty { guides.providerChanged(to: guideConnection) }
        changed()
    }

    static let openAI = "https://api.openai.com/v1"
    static let openRouter = "https://openrouter.ai/api/v1"
    /// Of an OpenAI-compatible service; Bedrock has none.
    var address: String {
        switch provider {
        case .bedrock: return ""
        case .openai: return chatGPT ? "" : Self.openAI
        case .openrouter: return Self.openRouter
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .local: return "http://localhost:\(runner.port)/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .azure:  // as Azure shows it, with or without what comes after the name
            let host = URL(string: { $0.contains("://") ? $0 : "https://" + $0 }(azureAddress.trimmingCharacters(in: .whitespaces)))?.host ?? ""
            // Only to Azure goes its key. Another address belongs under Other.
            return [".openai.azure.com", ".services.ai.azure.com", ".cognitiveservices.azure.com"].contains(where: host.hasSuffix) ? "https://\(host)/openai/v1" : ""
        case .other:
            let text = otherAddress.trimmingCharacters(in: .whitespaces)
            let here = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1")
            return text.isEmpty || text.contains("://") ? text : (here ? "http://" : "https://") + text
        }
    }

    /// Where a key for it is made.
    var keyPage: URL? {
        switch provider {
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        default: nil
        }
    }

    /// The address its key is kept under; none: it has no key.
    var keyPlace: String { provider == .local ? "" : provider != .bedrock ? address : aws == .key ? "https://bedrock.amazonaws.com" : "" }

    /// It does what Thinking says.
    var thinks: Bool {
        switch provider {
        case .openrouter, .gemini: return true
        case .openai where chatGPT: return true
        case .bedrock, .openai, .anthropic, .azure: return ["gpt-", "claude", "grok"].contains { model.contains($0) } && !model.contains("haiku")
        case .local, .other: return false
        }
    }

    var signedIn: Bool {
        switch provider {
        case .bedrock: return aws == .profile || (aws == .key ? !key.isEmpty : Self.profiles()[Self.ownProfile] != nil)
        case .local, .other: return !address.isEmpty
        case .openai where chatGPT: return Self.codex != nil
        default: return !key.isEmpty
        }
    }
    /// What to do first, for who presses Check Connection.
    var missing: String? {
        filledIn ? nil : signedIn ? "Choose a model first." : (provider == .other || provider == .azure) && address.isEmpty ? (provider == .azure && !azureAddress.isEmpty ? "This is not an Azure address. Copy the endpoint from your Azure resource." : "Add the address first.") : plan ? "Sign in first." : "Paste your API key first."
    }
    /// The user's own Codex, also the one that comes with the ChatGPT app: it signs in and asks, and Hansom never sees that sign-in.
    static let codexFolder = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Hansom/Codex")
    static var codex: String? {
        let home = NSHomeDirectory(), app = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin"
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin", home + "/.volta/bin", home + "/.bun/bin", app, home + app, codexFolder.path].map { $0 + "/codex" }.first(where: FileManager.default.isExecutableFile)
    }
    var filledIn: Bool { !hostOnly && picked && !model.isEmpty && signedIn }

    /// The AWS profile that a sign-in in the browser makes.
    static let ownProfile = "hansom"
    private var harnessProfile: String { provider != .bedrock || aws == .key ? "" : aws == .browser ? Self.ownProfile : profile }

    var forHarness: [String: Any] {
        let model = model.trimmingCharacters(in: .whitespaces), bedrock = provider == .bedrock
        return ["type": "settings", "address": address.isEmpty && !bedrock && !plan ? "https://" : address, "runner": provider == .local ? runner.name : "", "key": bedrock && aws != .key ? "" : key, "model": model, "thinking": thinks ? Self.levels[thinking].0 : "", "profile": harnessProfile,
                "private": keepsNothing, "codex": plan ? Self.codex ?? "none" : "", "signIns": signIns, "region": bedrock ? region.trimmingCharacters(in: .whitespaces) : "", "sites": sites]
    }

    /// A model has answered once: the first start is over.
    var wasSetUp: Bool { store.object(forKey: "works") != nil || store.bool(forKey: "completedHostSetup") }
    /// The first start is not over, also after the restart that Screen Recording needs. It ends when the window that says "ready" is closed.
    var settingUp: Bool {
        get { store.bool(forKey: "setting up") }
        set {
            store.set(newValue, forKey: "setting up")
            if !newValue, hostOnly { store.set(true, forKey: "completedHostSetup") }
        }
    }
    /// The model and sign-in that answered last, so that a normal start does not ask again.
    var works: Bool {
        get { store.string(forKey: "works") == connection }
        set { store.set(newValue ? connection : "", forKey: "works") }
    }
    var connection: String { ([provider.rawValue, address, model, profile, region] + (thinking == 0 ? [] : ["\(thinking)"]) + (aws == .profile ? [] : [aws.rawValue]) + (keepsNothing ? ["private"] : [])).joined(separator: "|") }

    /// Only an opaque destination stamp is written to a task. Its key stays in this local preferences domain.
    private lazy var historyKey: SymmetricKey = {
        let name = "history routing key"
        if let bytes = store.data(forKey: name), bytes.count == 32 { return SymmetricKey(data: bytes) }
        let key = SymmetricKey(size: .bits256)
        store.set(key.withUnsafeBytes { Data($0) }, forKey: name)
        return key
    }()

    var historyDestination: String {
        let login = (provider == .bedrock && aws != .key || plan) ? store.string(forKey: "history sign-in " + provider.rawValue) ?? "" : ""
        var route = [provider.rawValue, address, plan ? "plan" : "", provider == .bedrock ? region : "",
                     provider == .bedrock ? aws.rawValue : "", harnessProfile, key, login]
        if provider == .openrouter { route.append(keepsNothing ? "zero retention" : "standard routing") }
        let bytes = (try? JSONEncoder().encode(route)) ?? Data()
        return Data(HMAC<SHA256>.authenticationCode(for: bytes, using: historyKey)).base64EncodedString()
    }

    // MARK: lists to choose from

    /// The names in the AWS settings of this Mac ("" is the default), each with how the AWS CLI signs in to it, if it does.
    static func profiles(_ folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".aws")) -> [String: [String]] {
        var all: [String: [String]] = [:]
        for file in ["config", "credentials"] {
            var name: String?
            for line in ((try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)) ?? "").split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("[") {
                    let title = line.dropFirst().prefix { $0 != "]" }.trimmingCharacters(in: .whitespaces)
                    name = title == "default" ? "" : title.hasPrefix("profile ") ? title.dropFirst(8).trimmingCharacters(in: .whitespaces) : file == "credentials" ? title : nil
                    if let name, all[name] == nil { all[name] = [] }
                } else if let name, line.hasPrefix("sso_") { all[name] = ["sso", "login"] } else if let name, line.hasPrefix("login_session") { all[name] = ["login"] }
            }
        }
        return all
    }

    /// The one that opens links on this Mac.
    static var ownBrowser: URL? { NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) }

    static func browsers() -> [(id: String, name: String)] {
        NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).filter { $0.path.contains("/Applications/") && Opener.isBrowser($0) }.compactMap { url in
            Bundle(url: url)?.bundleIdentifier.map { ($0, url.deletingPathExtension().lastPathComponent) }
        }.sorted { $0.name < $1.name }
    }

    // MARK: the key, in the Keychain

    /// Apple's own tool saves and reads it: macOS asks the user when an app does that itself and was updated since.
    /// The words go in by its stdin, where no other program sees them.
    private static func keychain(_ words: String...) -> String {
        let p = Process(), to = Pipe(), from = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["-i"]
        (p.standardInput, p.standardOutput, p.standardError) = (to, from, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return "" }
        let line = words.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }.joined(separator: " ")
        try? to.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        try? to.fileHandleForWriting.close()
        let said = (try? from.fileHandleForReading.readToEnd()) ?? Data()
        p.waitUntilExit()
        return String(decoding: said, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    /// Tests have their own.
    private static let service = Bundle.main.bundleIdentifier == "local.hansom.app" ? "Hansom API key" : "Hansom test key"
    /// On one line: a line is a command.
    private static func plain(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { (32...126).contains($0.value) } }

    static func key(for address: String) -> String {
        address.isEmpty || !plain(address) ? "" : keychain("find-generic-password", "-s", service, "-a", address, "-w")
    }

    /// `address`: the one the field was for, also when another one was chosen since.
    func setKey(_ text: String, for address: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.plain(text), Self.plain(address), !address.isEmpty, text != Self.key(for: address) else { return }
        func remove() { _ = Self.keychain("delete-generic-password", "-s", Self.service, "-a", address) }
        if text.isEmpty { remove() } else {
            _ = Self.keychain("add-generic-password", "-U", "-s", Self.service, "-a", address, "-l", "Hansom: API key for \(address)", "-w", text)
            if Self.key(for: address) != text { remove() }  // too long for it: half a key is none
        }
        guard address == keyPlace else { return }
        key = Self.key(for: address)
        guides.clear()
        works = false
        changed()
    }

    // MARK: open at login

    var atLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        }
    }
}

/// A key with Carbon's numbers: that is the part of macOS that takes shortcuts in every app.
struct Shortcut: Equatable {
    var key: Int, modifiers: Int

    init(key: Int, modifiers: Int) { (self.key, self.modifiers) = (key, modifiers) }

    /// Keys that can be the whole shortcut: hardly anything else uses them by themselves.
    static let single: [Int: (flag: NSEvent.ModifierFlags, text: String)] = [
        kVK_RightOption: (.option, "Right ⌥"), kVK_RightCommand: (.command, "Right ⌘"),
    ]
    var isSingle: Bool { modifiers == 0 && Self.single[key] != nil }

    /// One of those keys went down, with no other modifier.
    static func isDown(_ e: NSEvent) -> Bool {
        e.type == .flagsChanged && single[Int(e.keyCode)]?.flag == e.modifierFlags.intersection([.control, .option, .shift, .command, .function])
    }

    init(_ e: NSEvent) {
        let all: [(NSEvent.ModifierFlags, Int)] = [(.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        self.init(key: Int(e.keyCode), modifiers: all.filter { e.modifierFlags.contains($0.0) }.reduce(0) { $0 | $1.1 })
    }

    /// ⌃ ⌥ Space
    var text: String {
        if isSingle { return Self.single[key]!.text }
        let signs = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { modifiers & $0.0 != 0 }.map(\.1)
        return (signs + [Keys.shown(key)]).joined(separator: " ")
    }

    /// Why it cannot be used, or nil.
    var problem: String? {
        if isSingle { return nil }
        guard modifiers & (controlKey | optionKey) != 0 else { return "Use Control or Option with another key, or the right Option or Command key alone." }
        var list: Unmanaged<CFArray>?
        CopySymbolicHotKeys(&list)
        let taken = (list?.takeRetainedValue() as? [[String: Any]] ?? []).contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? Int == key && $0[kHISymbolicHotKeyModifiers] as? Int == modifiers
        }
        return taken ? "macOS uses \(text). Choose another one." : nil
    }
}

extension Settings {
    var guideConnection: String { connection + "|" + historyDestination }

    var guideProvider: String {
        if plan { return "ChatGPT" }
        switch provider {
        case .local: return runner.name + " on this Mac"
        case .other, .azure:
            guard let url = URL(string: address), let host = url.host, !host.isEmpty else { return provider.rawValue }
            // A local number identifies the configured account/route without exposing a URL path, query or credential.
            guard url.scheme == "https" || url.scheme == "http" else { return provider.rawValue }
            let pref = "guide destination numbers"
            var routes = store.dictionary(forKey: pref) as? [String:Int] ?? [:]
            let stamp = historyDestination
            let number = routes[stamp] ?? ((routes.values.filter { (1..<Int.max).contains($0) }.max() ?? 0) + 1)
            if routes[stamp] == nil { routes[stamp] = number; store.set(routes, forKey: pref) }
            return host + (url.port.map { ":\($0)" } ?? "") + " · Connection \(number)"
        default: return provider.rawValue
        }
    }
}
