import SwiftUI

/// What each task took: a line of JSON per task beside its log, and gone with it.
/// A vote adds the task again, and the last line of a task counts.
struct Usage {
    struct Task: Codable, Identifiable, Equatable {
        enum End: String, Codable {
            case finished = "Finished", submitted = "Submitted", problem = "Problem", stopped = "Stopped"
            init(_ phase: Worker.Phase) {
                switch phase {
                case .answer: self = .finished
                case .submitted: self = .submitted
                case .problem: self = .problem
                default: self = .stopped
                }
            }
        }
        var id = UUID(), at: Date, took = 0.0, end = End.stopped
        var provider: String, model: String
        var destination: String?
        var text = "", log: String?
        var hadCells: Bool?  // presence only, so a reopened receipt can explain missing paste data
        /// In, out, and of those in: from the cache and into it.
        var tokens = [0, 0, 0, 0], steps = 0, errors = 0, repeats = 0, sites: [String] = []
        /// In dollars, by the public prices of the day.
        var cost: Double?
        var good: Bool?, why: String?
        /// The conversation it is from, and whether another assistant asked.
        var session: UUID?, agent: Bool?
    }

    let file: URL
    init(_ logs: URL = Harness.logs) { file = logs.appendingPathComponent("usage.jsonl") }

    var runs: URL { file.deletingLastPathComponent().appendingPathComponent("runs") }

    /// Not without its log.
    func add(_ task: Task) {
        guard let log = task.log, FileManager.default.fileExists(atPath: runs.appendingPathComponent(log).path), let line = try? JSONEncoder().encode(task) else { return }
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let to = try? FileHandle(forWritingTo: file) else { return }
        _ = try? to.seekToEnd()
        try? to.write(contentsOf: line + [10])
        try? to.close()
    }

    /// The newest first, of those whose log is still there; none if that cannot be read.
    private func read() throws -> (tasks: [Task], gone: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return ([], false) }
        var logs: Set<String> = []
        do { logs = Set(try fm.contentsOfDirectory(atPath: runs.path)) } catch CocoaError.fileReadNoSuchFile {}  // not readable is not gone
        var tasks: [UUID: Task] = [:], gone = false
        for line in try Data(contentsOf: file).split(separator: 10) {
            guard let t = try? JSONDecoder().decode(Task.self, from: line) else {
                gone = true  // damaged: it may still hold a request
                continue
            }
            if t.log.map(logs.contains) == true { tasks[t.id] = t } else { gone = true }
        }
        return (tasks.values.sorted { $0.at > $1.at }, gone)
    }

    func all() -> [Task] { (try? read().tasks) ?? [] }

    /// Conversations of the user, the newest first.
    func sessions(_ most: Int) -> [Session] {
        var found: [UUID] = [], tasks: [UUID: [Task]] = [:]
        for t in all() where t.agent != true && !t.text.isEmpty {
            let id = t.session ?? t.id
            if tasks[id] == nil { found.append(id) }
            tasks[id, default: []].insert(t, at: 0)
        }
        return Array(found.prefix(most)).map { Session(tasks: tasks[$0]!) }
    }

    /// What it answered, from its log.
    func answer(_ task: Task) -> String? {
        guard let log = task.log, let all = try? Data(contentsOf: runs.appendingPathComponent(log)) else { return nil }
        struct Line: Decodable {
            struct Value: Decodable { var stringValue: String? }
            struct Pair: Decodable { var key: String, value: Value }
            struct Span: Decodable { var name: String, attributes: [Pair] }
            struct Scope: Decodable { var spans: [Span] }
            struct Resource: Decodable { var scopeSpans: [Scope] }
            var resourceSpans: [Resource]
        }
        struct Said: Decodable {
            struct Part: Decodable { var content: String? }
            var parts: [Part]
        }
        for line in all.split(separator: 10).reversed() {
            guard let spans = try? JSONDecoder().decode(Line.self, from: line).resourceSpans.flatMap(\.scopeSpans).flatMap(\.spans) else { continue }
            for span in spans.reversed() where span.name.hasPrefix("invoke_agent") {
                guard let said = span.attributes.first(where: { $0.key == "gen_ai.output.messages" })?.value.stringValue else { continue }
                return (try? JSONDecoder().decode([Said].self, from: Data(said.utf8)))?.flatMap(\.parts).compactMap(\.content).joined(separator: "\n")
            }
        }
        return nil
    }

    func deleteLogs(_ logs: Set<String>) throws {
        // Retrying a partially removed conversation may encounter logs that are already gone.
        guard !logs.isEmpty else { return }
        var failure: Error?
        for log in logs {
            do { try FileManager.default.removeItem(at: runs.appendingPathComponent(log)) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { failure = error }
        }
        try prune()
        if let failure { throw failure }
    }

    /// Those whose log is gone go too.
    func clean() { try? prune() }

    private func prune() throws {
        let (kept, gone) = try read()
        guard gone else { return }
        if kept.isEmpty { return try FileManager.default.removeItem(at: file) }
        let encoder = JSONEncoder()
        var data = Data()
        for task in kept.reversed() {
            data.append(try encoder.encode(task))
            data.append(10)
        }
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Provider > model > dollars for a million tokens: in, out, from the cache, into it.
    fileprivate static let prices: [String: [String: [Double]]] = Bundle.main.url(forResource: "prices", withExtension: "json")
        .flatMap { try? JSONDecoder().decode([String: [String: [Double]]].self, from: Data(contentsOf: $0)) } ?? [:]
}

/// One conversation: its tasks, the oldest first.
struct Session {
    /// What to retry if the files or their index could only be partly removed.
    struct Removal {
        let id: UUID, logs: Set<String>
    }
    var removal: Removal { Removal(id: id, logs: Set(tasks.compactMap(\.log))) }
    let tasks: [Usage.Task]
    /// The last answer, when there is no log of it.
    var said: String?
    var id: UUID { tasks[0].session ?? tasks[0].id }
    var at: Date { tasks.last!.at }
    var day: String { Calendar.current.isDateInToday(at) ? "Today" : Calendar.current.isDateInYesterday(at) ? "Yesterday" : "Earlier" }
    /// The first request, in one line.
    var line: String { tasks[0].title.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    /// For a menu.
    var title: String {
        line.count > 48 ? line.prefix(47).trimmingCharacters(in: .whitespaces) + "…" : line
    }
    /// What was asked and answered, each time.
    func turns(_ usage: Usage) -> [(task: Usage.Task, answer: String)] {
        tasks.filter { $0.end == .finished }.compactMap { t in (usage.answer(t) ?? (t.id == tasks.last?.id ? said : nil)).map { (t, $0) } }
    }
}

extension Usage.Task {
    private static let plan = "ChatGPT plan"

    init(at: Date, settings: Settings) {
        (self.at, model, destination) = (at, settings.model, settings.historyDestination)
        provider = settings.plan ? Self.plan : settings.provider == .local ? settings.runner.name : settings.provider.rawValue
    }

    /// Unstamped records identify an on-device runner, but cannot prove which remote account was used.
    func canRestore(at current: Usage.Task) -> Bool {
        if let destination { return destination == current.destination }
        return provider == current.provider && Settings.runners.contains { $0.name == provider }
    }

    /// With what the harness counted.
    func with(_ used: [String: Any]) -> Self? {
        guard let text = used["text"] as? String, let tokens = used["tokens"] as? [Int], tokens.count == 4 else { return nil }
        var t = self
        (t.text, t.tokens, t.log, t.sites) = (text, tokens, used["log"] as? String, used["sites"] as? [String] ?? [])
        (t.steps, t.errors, t.repeats) = (used["steps"] as? Int ?? 0, used["errors"] as? Int ?? 0, used["repeats"] as? Int ?? 0)
        let names = [Settings.Provider.bedrock: "amazon-bedrock", .anthropic: "anthropic", .gemini: "google", .azure: "azure", .openai: "openai", .openrouter: "openrouter"]
        if let p = Settings.Provider(rawValue: provider).flatMap({ names[$0] }).flatMap({ Usage.prices[$0]?[model] }), p.count == 4 {
            t.cost = (Double(tokens[0] - tokens[2] - tokens[3]) * p[0] + Double(tokens[1]) * p[1] + Double(tokens[2]) * p[2] + Double(tokens[3]) * p[3]) / 1e6
        }
        return t
    }

    /// What Hansom typed is hidden in it, as in the log.
    var title: String { text.replacing(#/\[typed \d+ chars\]/#, with: "…") }

    var named: [String] { sites.filter { !$0.contains("[typed") } }

    /// By hand, from research. A visit to a web page lasts a little less than a minute (Liu, White and Dumais, 2010).
    /// To think, point and click takes 2.65 seconds (Card, Moran and Newell's keystroke-level model, 1980), and to type a line longer.
    var byHand: Double { Double(sites.count) * 50 + Double(steps - errors) * 3 }
    /// What was not finished or not right only cost time.
    var saved: Double { (end == .finished && good != false ? byHand : 0) - took }

    var price: String { cost.map(Usage.dollars) ?? (provider == Self.plan ? "In your plan" : Settings.runners.contains { $0.name == provider } ? "Free" : "Unknown") }
    var tokenText: String { Usage.short(tokens[0] + tokens[1]) + (tokens[2] > 0 ? ", \(100 * tokens[2] / max(tokens[0], 1))% cached" : "") }

    /// Why it is worth a look; none if it is not.
    var trouble: String? {
        if good == false { return why ?? "You marked it wrong" }
        if repeats > 2 { return "Tried the same step \(repeats) times" }
        if end == .problem { return "Ended with a problem" }
        if errors > 2 { return "\(errors) steps failed" }
        return end == .stopped ? "Stopped before the end" : nil
    }

    var facts: [(String, String)] {
        [("Time", Usage.time(took)), byHand > took && end == .finished ? ("By hand", "about " + Usage.time(byHand, rough: true)) : nil, sites.isEmpty ? nil : ("Websites", "\(sites.count)"),
         ("Steps", "\(steps)" + (errors > 0 ? ", \(errors) failed" : "")), ("Tokens", tokenText), ("Estimated cost", price)].compactMap { $0 }
    }
}

extension Usage {
    /// `rough`: an estimate has no seconds after the first minute.
    static func time(_ seconds: Double, rough: Bool = false) -> String {
        let s = max(seconds > 0 ? 1 : 0, Int(seconds.rounded()))
        if s < 60 { return "\(s) s" }
        if s < 3600 { return rough || s % 60 == 0 ? "\(Int((Double(s) / 60).rounded())) min" : "\(s / 60) min \(s % 60) s" }
        let m = Int((Double(s) / 60).rounded())
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }
    static func dollars(_ d: Double) -> String { d > 0 && d < 0.01 ? "under $0.01" : String(format: "$%.2f", d) }
    static func short(_ n: Int) -> String { n < 1000 ? "\(n)" : n < 999_500 ? "\(Int((Double(n) / 1000).rounded()))K" : String(format: "%.1fM", Double(n) / 1e6) }
}

/// What a task took, line by line.
struct Facts: View {
    let task: Usage.Task

    var body: some View {
        VStack(spacing: 6) {
            ForEach(task.facts, id: \.0) { name, what in
                HStack { Text(name).foregroundStyle(Color.hint); Spacer(minLength: 16); Text(what).monospacedDigit() }
            }
        }.font(.system(size: 13))
    }
}

/// Thumbs up and down; the one that is on, pressed again, takes the vote back.
struct Votes: View {
    let good: Bool?, vote: (Bool?) -> Void

    var body: some View {
        HStack(spacing: 0) {
            thumb(true, "hand.thumbsup", "Good Answer")
            thumb(false, "hand.thumbsdown", "Bad Answer")
        }
    }

    private func thumb(_ up: Bool, _ sign: String, _ name: String) -> some View {
        Button { vote(good == up ? nil : up) } label: {
            Image(systemName: good == up ? sign + ".fill" : sign).font(.system(size: 12)).foregroundStyle(good == up ? Color.primary : .hint).frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(good == up ? .isSelected : [])
    }
}

/// The window: totals, a chart, what went wrong, and every task.
struct UsageView: View {
    final class Model: ObservableObject {
        enum Span: String, CaseIterable {
            case week = "7 days", month = "30 days", all = "All"

            var start: Date? {
                guard self != .all else { return nil }
                let calendar = Calendar.current
                return calendar.date(byAdding: .day, value: self == .week ? -6 : -29, to: calendar.startOfDay(for: Date()))
            }
        }
        enum Metric: String, CaseIterable { case tasks = "Tasks", saved = "Time saved", cost = "Cost", tokens = "Tokens" }
        @Published var tasks: [Usage.Task] = []
        @Published var span = Span.month
        @Published var metric = Metric.tasks
        @Published var search = ""
        /// The task that shows its facts, and which list it was opened in.
        @Published var open: String?
        let usage: Usage
        init(_ usage: Usage = Usage()) { self.usage = usage }

        /// `task`: with that one open.
        func load(_ task: Usage.Task? = nil) {
            tasks = usage.all()
            if let task {
                if let start = span.start, task.at < start { span = .all }
                (open, search) = ("all\(task.id)", "")
            }
        }

        func vote(_ task: Usage.Task, _ good: Bool?) {
            var task = task
            (task.good, task.why) = (good, nil)
            usage.add(task)
            load()
        }
    }

    @ObservedObject var model: Model
    @ObservedObject var settings: Settings

    let openLogSettings: () -> Void

    var body: some View { page.onChange(of: settings.keepLogs) { model.load() } }

    private var shown: [Usage.Task] {
        guard let start = model.span.start else { return model.tasks }
        return model.tasks.filter { $0.at >= start }
    }

    @ViewBuilder private var page: some View {
        if model.tasks.isEmpty {
            VStack(spacing: 8) {
                Face(mood: .waiting, size: 48)
                Text(settings.keepLogs == 0 ? "Usage is off" : "No tasks yet").font(.headline).padding(.top, 8)
                if settings.keepLogs == 0 {
                    Button("Open Log Settings…", action: openLogSettings)
                } else {
                    Text("Your tasks will appear here.").foregroundStyle(Color.hint)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let tasks = shown
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        HStack {
                            Picker("Period", selection: $model.span) { ForEach(Model.Span.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            Spacer()
                            Text("Only on this Mac").foregroundStyle(Color.hint)
                        }
                        totals(tasks)
                        chart(tasks)
                        let odd = tasks.filter { $0.trouble != nil }.sorted { ($0.good == false ? 0 : 1, -$0.at.timeIntervalSince1970) < ($1.good == false ? 0 : 1, -$1.at.timeIntervalSince1970) }.prefix(3)
                        if !odd.isEmpty {
                            card { Text("Worth a look").fontWeight(.semibold); ForEach(odd) { row($0, in: "odd", last: $0.id == odd.last?.id) } }
                        }
                        every(tasks)
                    }.font(.system(size: 13)).padding(20)
                }
                .onAppear { if let open = model.open { reader.scrollTo(open, anchor: .center) } }
                .onChange(of: model.open) { _, open in if let open { reader.scrollTo(open) } }
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content).frame(maxWidth: .infinity, alignment: .leading).padding(13).background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
    }

    private func totals(_ tasks: [Usage.Task]) -> some View {
        let count = tasks.count, done = tasks.filter { $0.end == .finished }.count, wrong = tasks.filter { $0.good == false }.count, right = tasks.filter { $0.good == true }.count
        let costs = tasks.compactMap(\.cost), saved = tasks.map(\.saved).reduce(0, +)
        return HStack(spacing: 13) {
            tile("Est. time saved", count == 0 ? "–" : (saved < 0 ? "~−" : "~") + Usage.time(abs(saved), rough: true), "Hansom took " + Usage.time(tasks.map(\.took).reduce(0, +), rough: true))
                .help("A rough estimate, based on research on how people use computers: 50 seconds for each website and 3 for each step that worked, less the time Hansom took. Tasks that did not finish or that you marked wrong only take time off.")
            tile("Tasks", count.formatted(), "\(tasks.map(\.steps).reduce(0, +).formatted()) steps")
            tile("Finished", count == 0 ? "–" : "\(100 * done / count)%", right + wrong == 0 ? "No votes yet" : "\(right) good, \(wrong) bad")
            tile("Estimated cost", costs.isEmpty ? "–" : Usage.dollars(costs.reduce(0, +)), costs.isEmpty && count > 0 ? "No price available" : costs.count == count ? "From public prices" : "For \(costs.count) of \(count) tasks")
        }
    }

    private func tile(_ name: String, _ value: String, _ more: String) -> some View {
        card {
            Text(name).foregroundStyle(Color.hint)
            Text(value).font(.system(size: 21, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(more).font(.system(size: 11)).foregroundStyle(Color.hint).lineLimit(1)
        }.accessibilityElement(children: .combine)
    }

    /// A bar for each day; for each month once there are more than two of them.
    private func chart(_ tasks: [Usage.Task]) -> some View {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        let first = tasks.last.map { calendar.startOfDay(for: $0.at) } ?? today
        let days = model.span == .week ? 7 : model.span == .month ? 30 : max(7, (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1), monthly = days > 62
        let unit: Calendar.Component = monthly ? .month : .day
        let last = calendar.dateInterval(of: unit, for: today)!.start, count = monthly ? (calendar.dateComponents([.month], from: calendar.dateInterval(of: .month, for: first)!.start, to: last).month ?? 0) + 1 : days
        let groups = Dictionary(grouping: tasks) { calendar.dateInterval(of: unit, for: $0.at)!.start }
        let bars = (0..<count).map { i -> (at: Date, value: Double) in
            let at = calendar.date(byAdding: unit, value: i - count + 1, to: last)!, these = groups[at] ?? []
            switch model.metric {
            case .tasks: return (at, Double(these.count))
            case .saved: return (at, max(0, these.map(\.saved).reduce(0, +)))
            case .cost: return (at, these.compactMap(\.cost).reduce(0, +))
            case .tokens: return (at, Double(these.map { $0.tokens[0] + $0.tokens[1] }.reduce(0, +)))
            }
        }
        let top = bars.map(\.value).max() ?? 0
        func say(_ v: Double) -> String {
            switch model.metric {
            case .tasks: "\(Int(v)) \(v == 1 ? "task" : "tasks")"
            case .saved: v > 0 ? "about \(Usage.time(v, rough: true))" : "none"
            case .cost: Usage.dollars(v)
            case .tokens: "\(Usage.short(Int(v))) tokens"
            }
        }
        func label(_ at: Date, _ value: Double) -> String {
            if model.metric == .cost, let group = groups[at] {
                let priced = group.compactMap(\.cost).count
                if priced == 0 { return "No price available" }
                if priced < group.count { return "\(say(value)) for \(priced) of \(group.count) tasks" }
            }
            return say(value)
        }
        func day(_ d: Date) -> String { d.formatted(monthly ? .dateTime.month(.abbreviated).year() : .dateTime.month(.abbreviated).day()) }
        return card {
            HStack {
                Text("\(model.metric == .saved ? "Est. time saved" : model.metric.rawValue) per \(monthly ? "month" : "day")").fontWeight(.semibold)
                Spacer()
                Picker("Show", selection: $model.metric) { ForEach(Model.Metric.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(top > 0 ? "Most: \(say(top))" : model.metric == .saved ? "No time saved" : "–").font(.system(size: 11)).foregroundStyle(Color.hint)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(bars, id: \.at) { bar in
                        UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3).fill(Color(red: 0.85, green: 0.47, blue: 0.06))
                            .frame(height: top > 0 && bar.value > 0 ? max(2, 89 * bar.value / top) : 0).frame(maxWidth: 24).padding(.horizontal, 1)
                            .frame(maxWidth: .infinity, minHeight: 89, maxHeight: 89, alignment: .bottom).contentShape(Rectangle())
                            .help("\(day(bar.at)): \(label(bar.at, bar.value))").accessibilityElement().accessibilityLabel("\(day(bar.at)): \(label(bar.at, bar.value))")
                    }
                }
                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                HStack { Text(day(bars[0].at)); Spacer(); Text(day(bars[count / 2].at)); Spacer(); Text(monthly ? day(last) : "Today") }.font(.system(size: 11)).foregroundStyle(Color.hint)
            }
        }
    }

    @ViewBuilder private func every(_ tasks: [Usage.Task]) -> some View {
        let words = model.search.lowercased().split(separator: " ")
        let found = tasks.filter { t in words.allSatisfy { (t.title + " " + t.named.joined(separator: " ") + " " + t.end.rawValue + " " + (t.trouble ?? "") + (t.good.map { $0 ? " good" : " bad wrong" } ?? "")).lowercased().contains($0) } }
        HStack {
            Text("All tasks").fontWeight(.semibold)
            Spacer()
            TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(width: 180)
        }.padding(.top, 8)
        if found.isEmpty { Text(tasks.isEmpty ? "None in this time." : "None with these words.").foregroundStyle(Color.hint) }
        ForEach(found) { row($0, in: "all") }  // only those on the screen are made
    }

    private func row(_ t: Usage.Task, in list: String, last: Bool = false) -> some View {
        let id = "\(list)\(t.id)", open = model.open == id
        return VStack(alignment: .leading, spacing: 10) {
            Button { model.open = open ? nil : id } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).lineLimit(open ? nil : 1).multilineTextAlignment(.leading)
                        Text([t.at.formatted(.dateTime.month(.abbreviated).day().hour().minute()), t.trouble ?? t.end.rawValue].joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Color.hint)
                    }
                    Spacer(minLength: 0)
                    if let good = t.good { Image(systemName: good ? "hand.thumbsup.fill" : "hand.thumbsdown.fill").font(.system(size: 11)).foregroundStyle(Color.hint).accessibilityLabel(good ? "Good" : "Bad") }
                    Text(Usage.time(t.took)).monospacedDigit().foregroundStyle(Color.hint).frame(width: 88, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.hint).rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                Facts(task: t).frame(maxWidth: 320)
                Text([t.model, t.provider].joined(separator: " · ") + (t.named.isEmpty ? "" : "\n" + t.named.joined(separator: ", "))).font(.system(size: 11)).foregroundStyle(Color.hint).textSelection(.enabled)
                HStack {
                    if t.end == .finished { Votes(good: t.good) { model.vote(t, $0) }.padding(.leading, -6) }
                    Spacer()
                    if let log = t.log.map(model.usage.runs.appendingPathComponent) {
                        Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([log]) }.controlSize(.small)
                    }
                }
            }
            if !last { Divider() }
        }.id(id)
    }
}
