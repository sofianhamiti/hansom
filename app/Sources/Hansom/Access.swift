import AppKit

/// The apps the user lets Hansom use. Asked
/// before an app is opened, looked at, clicked or typed in, also when another
/// agent gave the task.
struct Access: Equatable {
    /// Every app but those in `off`; else only those in `on`.
    var every: Bool, off: Set<String>, on: Set<String>

    init(_ store: UserDefaults = .standard) {
        every = store.object(forKey: "everyApp") as? Bool ?? false
        off = Set(store.stringArray(forKey: "appsOff") ?? [])
        on = Set(store.stringArray(forKey: "appsOn") ?? ["com.apple.finder"])
    }

    func save(_ store: UserDefaults) {
        store.set(every, forKey: "everyApp")
        store.set(off.sorted(), forKey: "appsOff")
        store.set(on.sorted(), forKey: "appsOn")
    }

    static func id(_ app: URL) -> String { Bundle(url: app)?.bundleIdentifier ?? app.path }

    func allows(_ app: URL) -> Bool { !Self.never(app) && allows(Self.id(app)) }
    func allows(_ app: App) -> Bool { !app.never && allows(app.id) }
    private func allows(_ id: String) -> Bool { every ? !off.contains(id) : on.contains(id) }

    mutating func set(_ id: String, _ yes: Bool) {
        if every { off = yes ? off.subtracting([id]) : off.union([id]) } else { on = yes ? on.union([id]) : on.subtracting([id]) }
    }

    /// Password managers, the system's own questions, and Hansom: no setting changes that.
    static func never(_ app: URL) -> Bool {
        let id = Bundle(url: app)?.bundleIdentifier ?? ""
        let name = String(app.deletingPathExtension().lastPathComponent.lowercased().filter { $0.isLetter || $0.isNumber })
        let ids = ["com.1password.", "com.agilebits.", "com.bitwarden.", "org.keepassxc.", "com.dashlane.", "com.lastpass.", "me.proton.pass", "ch.protonmail.pass",
                   "com.apple.keychainaccess", "com.apple.passwords", "com.apple.securityagent", "com.apple.usernotificationcenter", "com.apple.coreservices.uiagent",
                   "com.apple.accessibility.universalaccessauthwarn", "com.apple.loginwindow", "com.apple.notificationcenterui", "local.hansom."]
        let names = ["1password", "bitwarden", "keepass", "dashlane", "lastpass", "protonpass", "keychainaccess", "passwords", "enpass", "nordpass", "roboform", "keeper", "strongbox"]
        return ids.contains { id.lowercased().hasPrefix($0) } || names.contains { name.hasPrefix($0) } || noBrowser && Opener.isBrowser(app)
    }

    /// Our own tests leave the user's browser alone.
    private static let noBrowser = ProcessInfo.processInfo.environment["HANSOM_NO_BROWSER"] == "1"

    /// What the model is told: it knows best which one the user means, also when it was misheard.
    var names: String {
        let all = Self.apps().filter(allows).map { "\"" + $0.name.replacingOccurrences(of: "[\\p{C}\"\\s]+", with: " ", options: .regularExpression).prefix(40) + "\"" }
        return all.prefix(200).joined(separator: ", ") + (all.count > 200 ? ", and others" : "")
    }

    // MARK: the apps of this Mac

    struct App: Identifiable {
        var id: String, name: String, url: URL, note: String?, never: Bool
    }

    static func apps() -> [App] {
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        var seen: Set<String> = []
        return ([finder] + Opener.installed() + running).compactMap { url in
            let id = id(url)
            guard seen.insert(id).inserted, !id.hasPrefix("local.hansom.") else { return nil }
            let name = FileManager.default.displayName(atPath: url.path)
            return App(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, url: url, note: note(id, url), never: never(url))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Terminals and script apps.
    static func isTerminal(_ id: String) -> Bool {
        let runs = ["com.apple.terminal", "com.googlecode.iterm2", "dev.warp.", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "com.cmuxterm.",
                    "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts"]
        return runs.contains { id.lowercased().hasPrefix($0) }
    }

    /// Two kinds of app open more than themselves.
    static func note(_ id: String, _ url: URL) -> String? {
        if Opener.isBrowser(url) { return "Includes the websites you are signed in to" }
        return isTerminal(id) ? "What runs in it can reach your other apps and files" : nil
    }
}
