import AppKit
import Combine
import CryptoKit

/// What Hansom needs before it can work: the permissions of macOS, and a model
/// that answers. Nothing here asks macOS for anything until the user presses a button.
final class Setup: ObservableObject {
    enum Model: Equatable { case unknown, checking, ok, problem(String) }

    @Published var screen = false
    @Published var control = false
    @Published var input = false
    @Published var model = Model.unknown
    /// The mouse and keyboard could not be watched without Input Monitoring.
    @Published var needsInput = false
    /// The one that the user is at now.
    @Published var asks: String?
    /// The pages of macOS's settings that were opened from here.
    @Published var opened: Set<String> = []

    @Published var moreProviders = false

    /// The pages after the permissions, in their order.
    enum Page: Int, Comparable {
        case providers, connect, apps, ready
        static func < (a: Page, b: Page) -> Bool { a.rawValue < b.rawValue }
    }
    @Published var page: Page
    /// Came to the providers by "Change…" on the last page.
    @Published var changes = false
    /// The one that was connected then, while nothing of it has changed.
    var before: Settings.Provider?

    let settings: Settings
    private var watching: Set<AnyCancellable> = []
    init(settings: Settings = Settings()) {
        self.settings = settings
        page = settings.works || settings.hostOnly ? .apps : settings.picked ? .connect : .providers
        if settings.works { model = .ok }
        // What was said about one account is not true of the next, nor is a sign-in for it that still runs.
        settings.$provider.combineLatest(settings.$aws, settings.$profile, settings.$chatGPT).map { "\($0) \($1) \($2) \($3)" }.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self else { return }
            cancelLogin()
            (signingIn, model) = (nil, .unknown)
        }.store(in: &watching)
    }

    func pick(_ one: Settings.Provider) {
        if settings.provider == before, model != .ok { before = nil }
        settings.pick(one)
        page = .connect
    }

    /// From the providers to the last page: with a new one that works, else with the one from before.
    var returns: Bool { changes && (model == .ok || before != nil && before != settings.provider) }
    func goBack() {
        if model != .ok, let before {
            settings.pick(before)
            (settings.works, model) = (true, .ok)
        }
        (changes, page) = (false, .ready)
    }

    var plannerReady: Bool { model == .ok || settings.hostOnly && settings.hostControl && settings.agents }
    var ready: Bool { allowed && plannerReady }
    /// The user has seen all of it.
    var done: Bool { ready && page == .ready }
    var allowed: Bool { screen && control && (!needsInput || input) }

    func refresh() {
        let now = (CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(), CGPreflightListenEventAccess())
        if now != (screen, control, input) { (screen, control, input) = now }
        if settings.settingUp, control, !screen, !screenGiven, !Self.restarted, Self.seesTitles { screenGiven = true }
    }

    /// macOS 27.3 has another name and another page for Accessibility.
    static let override = ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 3, patchVersion: 0))

    /// Only the page in the settings of macOS, where the user puts Hansom in the list. Asking macOS for it brings one more window, with a Deny in it.
    func allow(_ page: String) {
        opened.insert(page)
        asks = page
        if clearing { return }
        if cleared { return Self.open(page) }
        (cleared, clearing) = (true, true)
        // An entry of an older Hansom looks on there and does nothing. It is taken out, and System Settings shows that only when it opens anew.
        let missing = [("Accessibility", control), ("ScreenCapture", screen || screenGiven), ("ListenEvent", input)].filter { !$0.1 }.map(\.0), id = Bundle.main.bundleIdentifier ?? ""
        let old = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first
        old?.terminate()
        DispatchQueue.global(qos: .userInitiated).async {
            if !id.isEmpty { for one in missing { (try? Process.run(URL(fileURLWithPath: "/usr/bin/tccutil"), arguments: ["reset", one, id]))?.waitUntilExit() } }
            for _ in 0..<30 where old?.isTerminated == false { usleep(100_000) }
            DispatchQueue.main.async {
                self.clearing = false
                Self.open(page)
            }
        }
    }
    private var cleared = false, clearing = false

    /// Screen Recording is allowed, but macOS says so only to a new start: the titles of other apps' windows tell it now.
    @Published var screenGiven = false
    /// It was restarted for that. Not twice, should the titles be wrong.
    private static let restarted = CommandLine.arguments.contains("--restarted")
    private static var seesTitles: Bool {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).contains {
            $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? pid_t != getpid() && ($0[kCGWindowName as String] as? String)?.isEmpty == false
        }
    }

    static func open(_ page: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(page)")!)
    }

    /// Goes on in the browser.
    @Published var signingIn: SignIn?

    func signIn() {
        model = .unknown
        signingIn = try? SignIn { [weak self] key in
            guard let self else { return }
            signingIn = nil
            NSApp.activate(ignoringOtherApps: true)
            if let key { settings.setKey(key, for: Settings.openRouter) }  // then it is checked, as after any change
            if key == nil || Settings.key(for: Settings.openRouter) != key { model = .problem("The sign-in did not work. Try again.") }
        }
        if signingIn == nil { model = .problem("The sign-in did not work. Try again.") }
    }

    /// The AWS CLI or Codex, while the user signs in with it in the browser. It keeps the sign-in where its other tools find it.
    @Published var loggingIn: Process?

    func signInToAWS() {
        let own = settings.aws == .browser, name = own ? Settings.ownProfile : settings.profile
        let how = own ? ["login", "--region", settings.region] : Settings.profiles()[name] ?? []
        guard let tool = Self.awsTool else { return model = .problem("Hansom did not find the AWS CLI. Install it, then sign in again.") }
        // It asks before another account takes the place of the last one. Only in Hansom's own profile is that fine.
        login("the AWS CLI", tool, how + (name.isEmpty ? [] : ["--profile", name]), yes: own)
    }

    func signInToChatGPT() {
        if let tool = Settings.codex { return login("Codex", tool, ["login"]) }
        (model, fetched) = (.unknown, 0)
        fetching = Task { @MainActor in
            let problem = await fetchCodex()
            guard !Task.isCancelled else { return }
            (fetching, fetched) = (nil, nil)
            if let problem { model = .problem(problem) } else if let tool = Settings.codex { login("Codex", tool, ["login"]) }
        }
    }

    /// How much of OpenAI's sign-in program is here, on a Mac without it.
    @Published var fetched: Double?
    private var fetching: Task<Void, Never>?
    var busy: Bool { loggingIn != nil || fetched != nil }

    /// This one was tried with Hansom, and only this one is run.
    private static let codexFile = URL(string: "https://github.com/openai/codex/releases/download/rust-v0.180.0/codex-aarch64-apple-darwin.tar.gz")!
    private static let codexSum = "831d567bcae971710c6f8ea876dc25c386d25b1f4c9149fad421e506ab5ade8a"

    /// What went wrong, or nil.
    @MainActor func fetchCodex() async -> String? {
        let fm = FileManager.default, folder = Settings.codexFolder, new = folder.appendingPathExtension(UUID().uuidString)
        do {
            let (bytes, answer) = try await URLSession.shared.download(from: Self.codexFile, delegate: Progress { [weak self] done in DispatchQueue.main.async { if self?.fetched != nil { self?.fetched = done } } })
            defer { try? fm.removeItem(at: bytes) }
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { return "The download did not finish. Check your internet connection." }
            return try await Task.detached {
                let sum = SHA256.hash(data: try Data(contentsOf: bytes, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
                guard sum == Self.codexSum else { return "The download was not what OpenAI published, so Hansom deleted it. Try again." }
                defer { try? fm.removeItem(at: new) }
                try fm.createDirectory(at: new, withIntermediateDirectories: true)
                let tar = try Process.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xzf", bytes.path, "-C", new.path])
                tar.waitUntilExit()
                guard tar.terminationStatus == 0 else { return "Hansom could not unpack the download. Is the disk full?" }
                try fm.moveItem(at: new.appendingPathComponent("codex-aarch64-apple-darwin"), to: new.appendingPathComponent("codex"))
                try? fm.removeItem(at: folder)
                try fm.moveItem(at: new, to: folder)
                return nil
            }.value
        } catch { return "The download did not finish. Check your internet connection." }
    }

    private final class Progress: NSObject, URLSessionTaskDelegate {
        let say: (Double) -> Void
        private var watch: NSKeyValueObservation?
        init(_ say: @escaping (Double) -> Void) { self.say = say }
        func urlSession(_ s: URLSession, didCreateTask t: URLSessionTask) { watch = t.progress.observe(\.fractionCompleted) { [say] p, _ in say(p.fractionCompleted) } }
    }

    /// Of ChatGPT, as far as is known. A plan at its limit is still signed in.
    var signedOut: Bool { if case .problem(let why) = model { why.contains("sign") } else { model == .unknown } }

    func signOutOfChatGPT() {
        guard let tool = Settings.codex else { return }
        let p = Process()
        (p.executableURL, p.arguments, p.environment) = (URL(fileURLWithPath: tool), ["logout"], Self.path(to: tool))
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self else { return }
                guard p.terminationStatus == 0 else { return self.model = .problem("That did not work. Try again.") }
                (self.model, self.settings.works) = (.unknown, false)
                self.settings.signIns += 1
                self.settings.changed()
            }
        }
        if (try? p.run()) == nil { model = .problem("That did not work. Try again.") }
    }

    /// A Codex from npm needs the node next to it, and an app has a short PATH.
    private static func path(to tool: String) -> [String: String] {
        ProcessInfo.processInfo.environment.merging(["PATH": URL(fileURLWithPath: tool).deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]) { $1 }
    }

    /// The provider's own program opens the browser and waits there for the user.
    private func login(_ name: String, _ tool: String, _ words: [String], yes sure: Bool = false) {
        let p = Process(), said = Pipe(), yes = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = words
        p.environment = Self.path(to: tool)
        (p.standardInput, p.standardOutput, p.standardError) = (yes, FileHandle.nullDevice, said)
        if sure { try? yes.fileHandleForWriting.write(contentsOf: Data("y\n".utf8)) }
        try? yes.fileHandleForWriting.close()
        p.terminationHandler = { [weak self] p in
            let all = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), words = all.split(separator: "\n").first?.replacingOccurrences(of: "aws: [ERROR]: ", with: "") ?? ""
            DispatchQueue.main.async {
                guard let self, self.loggingIn === p else { return }  // cancelled
                self.loggingIn = nil
                NSApp.activate(ignoringOtherApps: true)
                guard p.terminationStatus == 0 else {
                    if name == "Codex" { return self.model = .problem("The sign-in did not work. Try again.") }
                    self.oldAWS = all.contains("nvalid choice") ? Self.awsDate : nil
                    return self.model = .problem(self.oldAWS != nil ? "This AWS CLI is too old to sign in like this. Install the newest one, then sign in again." : "The sign-in did not work. \(words)")
                }
                (self.model, self.settings.works) = (.unknown, false)
                self.settings.signIns += 1
                self.settings.changed()
            }
        }
        model = .unknown
        loggingIn = (try? p.run()) == nil ? nil : p
        if loggingIn == nil { model = .problem("Hansom could not start \(name). Install it again, then sign in.") }
    }

    /// Its server may take a while to answer after its app was opened: until then it is asked again.
    var opensUntil = 0.0

    /// Its app, and for LM Studio also the server, which is off until someone starts it.
    func openRunner(then list: @escaping () -> Void) {
        let runner = settings.runner, tool = NSHomeDirectory() + "/.lmstudio/bin/lms"
        guard let app = runner.app else { return }
        (model, opensUntil) = (.checking, now() + 20)
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { [weak self] _, error in
            if error == nil, runner.name == "LM Studio", FileManager.default.isExecutableFile(atPath: tool) { _ = try? Process.run(URL(fileURLWithPath: tool), arguments: ["server", "start"]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let self, self.settings.provider == .local, self.settings.runner == runner else { return }
                if error == nil { list() } else { self.model = .problem("\(runner.name) did not open. Open it yourself, then try again.") }
            }
        }
    }

    static var awsTool: String? { ["/usr/local/bin/aws", "/opt/homebrew/bin/aws"].first(where: FileManager.default.isExecutableFile) }

    /// Of the AWS CLI that was too old; another date is another one.
    var oldAWS: Date?
    static var awsDate: Date? { awsTool.flatMap { try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: $0).resolvingSymlinksInPath().path)[.modificationDate] as? Date } }

    func cancelLogin() {
        fetching?.cancel()
        (fetching, fetched) = (nil, nil)
        let p = loggingIn
        loggingIn = nil
        p?.terminate()
    }

    /// The models are being asked for, or why they did not come.
    @Published var listing = false
    @Published var noList: String?

    func relaunch() {
        comeBack(" --args --restarted")
        NSApp.terminate(nil)
    }

    /// Opens it again once this one is gone.
    func comeBack(_ more: String = "") {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$0\"\(more)", Bundle.main.bundlePath, "\(getpid())"]
        try? p.run()
    }
}
