import AppKit
import UniformTypeIdentifiers

/// The user is in the app that a step behind their windows needs.
struct UserThere: Error { var pid: pid_t }

/// `open`: an app by name, a folder in Finder, a web address or a mail draft. Nothing else.
enum Opener {
    enum Target: Equatable { case app(URL), folder(URL), link(URL) }

    /// `typed` puts an address in a browser behind the user's windows: macOS brings
    /// an app that runs to the front, whatever it is asked. Opens it and gives the process that shows it.
    static func open(_ name: String, from pid: pid_t, behind typed: ((URL, pid_t) throws -> Void)? = nil) throws -> pid_t? {
        let target = try find(name), ws = NSWorkspace.shared
        var app: URL?, items: [URL] = []
        switch target {
        case .app(let url): app = url
        case .folder(let url): (app, items) = (ws.urlForApplication(withBundleIdentifier: "com.apple.finder"), [url])
        case .link(let url):
            // In the browser it works in, else in the one of the settings, else in the Mac's own.
            app = destination(for: url, from: pid)
            items = [url]
        }
        guard let app else { throw Refused("open_failed: no app opens this") }
        try may(app)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Access.id(app)).first?.processIdentifier
        // The user is there: with a task behind their windows it waits, else it works in front of them.
        let there = running.map(Behind.hasUser) == true, typed = there ? nil : typed
        if there, let running, running != pid { throw UserThere(pid: running) }
        if let typed, let running, Behind.window(running) != nil {
            switch target {
            case .app: return running
            // Not Safari: there Option+Return downloads. One without such an address bar opens it as always.
            case .link(let url) where isBrowser(app) && !Access.id(app).hasPrefix("com.apple."):
                do {
                    try typed(url, running)
                    return running
                } catch let no as Refused where no.why.hasPrefix("open_failed") {}
            default: break
            }
        }
        return try start(app, items, inFront: typed == nil)
    }

    private static func destination(for url: URL, from pid: pid_t) -> URL? {
        let ws = NSWorkspace.shared
        if url.scheme?.lowercased() != "mailto" {
            if let current = NSRunningApplication(processIdentifier: pid)?.bundleURL, isBrowser(current) { return current }
            if let chosen = UserDefaults.standard.string(forKey: "browser"),
               let app = ws.urlForApplication(withBundleIdentifier: chosen) { return app }
        }
        return ws.urlForApplication(toOpen: url)
    }

    /// Check the browser before handing it a selection.
    static func allowedBrowser(for url: URL, from pid: pid_t) throws -> URL {
        guard let app = destination(for: url, from: pid), isBrowser(app) else {
            throw Refused("Choose a web browser in Hansom settings to open this site.")
        }
        try may(app)
        return app
    }

    private static func may(_ app: URL) throws {
        let access = Access()
        guard access.allows(app) else {
            let name = app.deletingPathExtension().lastPathComponent
            if Access.never(app) { throw Refused("off_target_app: Hansom does not work in this app") }
            throw Refused("app_off: the user has turned off \(name)", app: app)
        }
    }

    /// Not a file that can run commands, whatever the user has turned on: a Terminal command always asks, and this
    /// way none would. Not a program that is off.
    /// `strict`: the user chooses the app for it next, and that can be a terminal. Else such a mark says little: on many a USB disk every file has it.
    static func mayOpen(_ url: URL?, named name: String, strict: Bool = false) throws {
        let url = url.map(target)
        let ends = ["command", "tool", "sh", "bash", "zsh", "csh", "fish", "terminal", "scpt", "scptd", "applescript", "workflow", "action", "pkg", "mpkg", "jar", "mobileconfig", "shortcut", "fileloc", "inetloc", "ksh", "prefpane", "saver", "qlgenerator", "plugin"]
        let end = (url?.pathExtension ?? (name as NSString).pathExtension).lowercased(), ws = NSWorkspace.shared
        let app = url.map(ws.urlForApplication(toOpen:)) ?? UTType(filenameExtension: end).flatMap(ws.urlForApplication(toOpen:))
        if let url, end == "app" {
            guard isInstalled(url) else { throw Refused("off_target_app: this program is not in the Applications folder; the user has to open it themselves") }
            return try may(url)
        }
        let helpers = ["com.apple.installer", "com.apple.javalauncher", "org.python."]
        let id = app.map(Access.id)?.lowercased() ?? ""
        if ends.contains(end) || Access.isTerminal(id) || helpers.contains(where: id.hasPrefix) || (app == nil || strict) && url.map({ FileManager.default.isExecutableFile(atPath: $0.path) && !$0.hasDirectoryPath }) == true {
            throw Refused("off_target_app: a file that can run commands is selected, and Hansom never opens one: that is for the user. For anything else use the keys (return renames, cmd+delete goes to the Trash)")
        }
    }

    /// Where an alias or a link leads.
    static func target(_ url: URL) -> URL { ((try? URL(resolvingAliasFileAt: url, options: .withoutUI)) ?? url).resolvingSymlinksInPath() }

    private static func isInstalled(_ app: URL) -> Bool { installed().contains { $0.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path } }

    /// "Terminal" in Open With, for one: what is opened there may run.
    static func namesTerminal(_ text: String) -> Bool {
        installed().filter { Access.isTerminal(Access.id($0)) }.contains { text.localizedCaseInsensitiveContains($0.deletingPathExtension().lastPathComponent) }
    }

    /// The one that Finder would take; nil when there are several, or it is a helper of macOS that unpacks or installs.
    static func app(for files: [URL]) -> URL? {
        let apps = Set(files.map { NSWorkspace.shared.urlForApplication(toOpen: $0)?.standardizedFileURL })
        return apps.count == 1 ? apps.first.flatMap { app in installed().first { $0.standardizedFileURL == app } } : nil
    }

    static func open(_ files: [URL], in app: URL, inFront: Bool) throws -> pid_t? {
        try may(app)
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Access.id(app)).first?.processIdentifier, !inFront, Behind.hasUser(running) { throw UserThere(pid: running) }
        return try start(app, files, inFront: inFront)
    }

    /// A question of macOS itself is on screen, such as whether Hansom may use a folder. Only the user answers it.
    static var macOSAsks: Bool {
        Eyes.list().contains { $0[kCGWindowOwnerName as String] as? String == "UserNotificationCenter" && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }
    }

    private static func start(_ app: URL, _ items: [URL], inFront: Bool) throws -> pid_t? {
        let ws = NSWorkspace.shared, how = NSWorkspace.OpenConfiguration(), done = DispatchSemaphore(value: 0)
        how.activates = inFront
        var opened: NSRunningApplication?
        let finish = { (running: NSRunningApplication?, _: Error?) in
            opened = running
            _ = done.signal()
        }
        if items.isEmpty { ws.openApplication(at: app, configuration: how, completionHandler: finish) } else {
            ws.open(items, withApplicationAt: app, configuration: how, completionHandler: finish)
        }
        // The first time in Downloads, Desktop or Documents macOS asks the user, who may take a while.
        var end = now() + 5
        let latest = end + 60
        while done.wait(timeout: .now() + 0.2) == .timedOut {
            if macOSAsks { end = min(now() + 5, latest) }
            if now() > end { throw Refused("open_timeout: it did not open in time") }
        }
        guard let opened else { throw Refused("open_failed: macOS could not open it") }
        return opened.processIdentifier
    }

    static func find(_ name: String) throws -> Target {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression) != nil { return .link(try link(name)) }
        let home = NSHomeDirectory(), folders = ["home": home, "applications": "/Applications"]
        let path = name.hasPrefix("~") ? home + name.dropFirst() : name.hasPrefix("/") ? name : folders[name.lowercased()]
            ?? (["desktop", "documents", "downloads", "pictures", "music", "movies", "public"].contains(name.lowercased()) ? "\(home)/\(name.capitalized)" : nil)
        if let path {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            // macOS shows the user an error for the Trash, which is closed to every app.
            if url.lastPathComponent == ".Trash" { throw Refused("open_failed: the Trash cannot be opened this way") }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue, !NSWorkspace.shared.isFilePackage(atPath: url.path) {
                return .folder(url)
            }
        }
        if !name.contains("/"), let url = app(name) { return .app(url) }
        throw Refused("open_not_found: no app or folder with this name")
    }

    /// Only plain web and mail addresses: no passwords, files or attachments in them.
    private static func link(_ text: String) throws -> URL {
        guard text.count <= 2000, !text.contains("\\"), let url = URL(string: text, encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.user == nil, parts.password == nil,
              text.removingPercentEncoding?.rangeOfCharacter(from: .controlCharacters) == nil else { throw Refused("open_failed: not a web address") }
        switch parts.scheme?.lowercased() {
        case "http", "https": if parts.host?.isEmpty == false { return url }
        case "mailto": if parts.queryItems?.allSatisfy({ ["subject", "body"].contains($0.name.lowercased()) }) ?? true { return url }
        default: break
        }
        throw Refused("open_failed: only http, https and mailto addresses are opened")
    }

    /// In the folders for apps, and one folder down. Safari is a hidden link there.
    static func installed() -> [URL] {
        func inside(_ folder: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        let top = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"].flatMap { inside(URL(fileURLWithPath: $0)) }
        return (top + top.filter { $0.pathExtension != "app" }.flatMap(inside)).filter { $0.pathExtension == "app" }
    }

    /// By its file name, then a running app, then the name it shows or its own names ("Code" for Visual Studio Code).
    private static func app(_ name: String) -> URL? {
        let apps = installed()
        let same = { (other: String?) in other?.caseInsensitiveCompare(name) == .orderedSame }
        return apps.first { same($0.lastPathComponent) || same($0.deletingPathExtension().lastPathComponent) }
            ?? NSWorkspace.shared.runningApplications.first { same($0.localizedName) || same($0.bundleIdentifier) }?.bundleURL
            ?? apps.first { url in
                let info = Bundle(url: url)
                return [FileManager.default.displayName(atPath: url.path), info?.bundleIdentifier, info?.infoDictionary?["CFBundleDisplayName"] as? String,
                        info?.infoDictionary?["CFBundleName"] as? String].contains(where: same)
            }
    }

    /// Terminals and editors open web addresses too, but only a browser says this of itself.
    static func isBrowser(_ app: URL) -> Bool {
        (Bundle(url: app)?.infoDictionary?["NSUserActivityTypes"] as? [String])?.contains(NSUserActivityTypeBrowsingWeb) == true
    }
}
