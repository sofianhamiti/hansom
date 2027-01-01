import SwiftUI

/// Settings, Apps: a switch per app, like macOS has for what an app may do.
struct AccessPage: View {
    @ObservedObject var settings: Settings
    @StateObject private var list = Installed()

    var body: some View {
        Section {
            Picker(selection: $settings.access.every) {
                Text("Only apps I allow").tag(false)
                Text("All apps, except ones I turn off").tag(true)
            } label: { Text("Hansom can use") }.pickerStyle(.radioGroup)
        }
        AppList(settings: settings, list: list, height: 399).onAppear { list.load() }
    }
}

/// The apps of this Mac under a search, also in the first start. Only the list scrolls.
struct AppList: View {
    @ObservedObject var settings: Settings
    @ObservedObject var list: Installed
    let height: Double
    var hostSetup = false

    var body: some View {
        let shown = list.shown(hostSetup: hostSetup, access: settings.access)
        let searchLabel = hostSetup ? "Search installed apps" : "Search"
        Section {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.hint).accessibilityHidden(true)
                TextField(searchLabel, text: $list.search, prompt: Text("")).labelsHidden().textFieldStyle(.plain).onExitCommand { list.search = "" }
                    .overlay(alignment: .leading) { if list.search.isEmpty { Welcome.hint(searchLabel) } }
                if list.search.isEmpty {
                    if !hostSetup { Text(count).font(.callout).foregroundStyle(Color.hint) }
                } else {
                    Button { list.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.hint) }.buttonStyle(.plain).help("Clear").accessibilityLabel("Clear search")
                }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { app in
                        row(app)
                        if app.id != shown.last?.id { Divider().padding(.leading, 38) }
                    }
                }
            }.frame(height: min(hostSetup && list.search.isEmpty ? max(1, Double(shown.count)) * 42 : height,
                                height, (NSScreen.main?.visibleFrame.height ?? 800) - 245)).scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true).padding(.vertical, -10)  // up to the edge of the card
                .overlay {
                    if shown.isEmpty, !list.apps.isEmpty {
                        if !list.search.isEmpty { Text("No app is called “\(list.search)”").lineLimit(1).truncationMode(.middle).foregroundStyle(Color.hint) }
                        else if hostSetup { Text("Search for your editor above.").foregroundStyle(Color.hint) }
                    }
                }
        }
    }

    private var count: String {
        let on = list.apps.filter { settings.access.allows($0) }.count
        return list.apps.isEmpty ? "" : "\(on) of \(list.apps.count) allowed"
    }

    private func row(_ app: Access.App) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                if let text = app.never ? "Never allowed, because it keeps your passwords" : app.note { Text(text).font(.callout).foregroundStyle(Color.hint) }
            }.lineLimit(1)
            Spacer()
            if app.never { Image(systemName: "lock.fill").foregroundStyle(Color.hint).accessibilityHidden(true).padding(.trailing, 11) } else {
                Toggle(app.name, isOn: Binding { settings.access.allows(app) } set: { settings.access.set(app.id, $0) }).labelsHidden().toggleStyle(.switch).controlSize(.mini).accessibilityHint(app.note ?? "")
            }
        }.frame(height: 41).padding(.trailing, 2)
    }
}

final class Installed: ObservableObject {
    @Published var apps: [Access.App] = []
    @Published var search = ""

    func shown(hostSetup: Bool, access: Access) -> [Access.App] {
        if !search.isEmpty { return apps.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        guard hostSetup else { return apps }
        // An all-apps policy is not an explicit choice of 100 different editors.
        return apps.filter { $0.id == "com.apple.TextEdit" || access.on.contains($0.id) && access.allows($0) }
    }

    /// Those that are on come first, after the few that the first start suggests; they keep their place while the page is shown.
    func load(first: [URL]? = nil, forHost: Bool = false) {
        DispatchQueue.global(qos: .userInitiated).async {
            let access = Access(), all = Access.apps().filter { first == nil || !$0.never }, ids = (first ?? []).map(Access.id)
            let top = all.filter { ids.contains($0.id) }.sorted { ids.firstIndex(of: $0.id)! < ids.firstIndex(of: $1.id)! }.prefix(4)
            let rest = all.filter { a in !top.contains { $0.id == a.id } }, apps = Array(top) + rest.filter(access.allows) + rest.filter { !access.allows($0) }
            let shown = forHost ? Self.hostChoices(apps) : apps
            RunLoop.main.perform { self.apps = shown }
        }
    }

    /// Access.note marks browsers and terminals when it reads the bundle on the loading queue.
    /// Other native editors stay selectable. HostWindow checks their actual document on first use.
    static func hostChoices(_ apps: [Access.App]) -> [Access.App] {
        let candidates = apps.filter { !$0.never && $0.note == nil && !["com.apple.finder", "com.apple.systempreferences"].contains($0.id) }
        return candidates.filter { $0.id == "com.apple.TextEdit" } + candidates.filter { $0.id != "com.apple.TextEdit" }
    }
}
