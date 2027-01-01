import Foundation

/// The approved copy of a short guide. Sending a task never reopens the original file.
struct TaskGuide: Codable, Identifiable, Equatable {
    enum Kind: String, CaseIterable, Codable { case app = "App", workflow = "Workflow" }
    let id: UUID
    let kind: Kind
    let name: String
    let text: String
    var disabled: Bool?  // Absent in earlier saved guides, which were all enabled.
    static let limit = 8192

    init(file: URL, kind: Kind) throws {
        guard file.isFileURL, file.host == nil || file.host == "" || file.host == "localhost", file.pathExtension.lowercased() == "md",
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw GuideError("Choose a local Markdown (.md) file.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.limit + 1) ?? Data()
        guard data.count <= Self.limit else { throw GuideError("Choose a guide of 8 KB or less.") }
        guard let text = String(data: data, encoding: .utf8), Self.valid(text) else {
            throw GuideError("Choose a nonempty UTF-8 text file.")
        }
        let stem = file.deletingPathExtension().lastPathComponent
        let name = stem.lowercased() == "skill" ? file.deletingLastPathComponent().lastPathComponent : stem
        self.id = UUID()
        self.kind = kind
        let clean = name.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = clean.isEmpty ? "Untitled guide" : String(clean.prefix(80))
        self.text = text
    }

    private static func valid(_ text: String) -> Bool {
        !text.contains("\0") && text.utf8.count <= limit && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var valid: Bool { Self.valid(text) && !name.isEmpty && name.count <= 80 }
}

struct GuideError: LocalizedError {
    let errorDescription: String?
    init(_ words: String) { errorDescription = words }
}

final class TaskGuides: ObservableObject {
    @Published private var saved: [TaskGuide]
    var allowed: [TaskGuide] { saved.filter { $0.disabled != true } }
    private let folder: URL?
    private lazy var bundled: [TaskGuide] = {
        guard let folder else { return [] }
        return TaskGuide.Kind.allCases.flatMap { kind -> [TaskGuide] in
            let dir = folder.appendingPathComponent(kind == .app ? "apps" : "workflows")
            let entries = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            return entries.compactMap { try? TaskGuide(file: $0.appendingPathComponent("SKILL.md"), kind: kind) }
        }
    }()
    @Published private(set) var selected: Set<UUID> = []
    private var destination: String?
    private let store: UserDefaults
    private static let key = "approved task guides"

    init(store: UserDefaults, folder: URL? = Bundle.main.url(forResource: "skills", withExtension: nil)) {
        self.folder = folder
        self.store = store
        let existing = store.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([TaskGuide].self, from: $0) } ?? []
        saved = []
        for guide in existing where guide.valid {
            // Older libraries could contain several indistinguishable revisions. Keep the last one imported.
            if let index = saved.firstIndex(where: { $0.kind == guide.kind && $0.name == guide.name }) { saved[index] = guide }
            else { saved.append(guide) }
        }
    }

    func sameName(as guide: TaskGuide) -> TaskGuide? {
        saved.first { $0.kind == guide.kind && $0.name == guide.name }
    }

    func matching(_ query: String, kind: TaskGuide.Kind) -> [TaskGuide] {
        let local = saved.filter { $0.kind == kind }
        let names = Set(local.map(\.name))
        let all = local + bundled.filter { $0.kind == kind && !names.contains($0.name) }
        let terms = query.split(whereSeparator: \.isWhitespace)
        return all.filter { guide in
            let fields = [guide.name, guide.kind.rawValue, guide.text]
            return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(String(term)) } }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func isBundled(_ guide: TaskGuide) -> Bool {
        bundled.contains { $0.kind == guide.kind && $0.name == guide.name && $0.text == guide.text }
    }

    func enable(_ guide: TaskGuide, _ on: Bool) {
        if let index = saved.firstIndex(where: { $0.id == guide.id }) {
            if !on { selected.remove(guide.id) }
            saved[index].disabled = on ? nil : true
            save()
        } else if on, isBundled(guide) { add(guide) }
    }

    @discardableResult func add(_ guide: TaskGuide, replacing oldID: UUID? = nil) -> UUID? {
        guard guide.valid else { return nil }
        if let old = sameName(as: guide) {
            if old.text == guide.text { return old.id }
            guard old.id == oldID, let index = saved.firstIndex(of: old) else { return nil }
            selected.remove(old.id)  // approval of the old copy never chooses its replacement for a task
            saved[index] = guide
        } else { saved.append(guide) }
        save()
        return guide.id
    }

    func remove(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) }
        saved.removeAll { $0.id == id }
        save()
    }

    private func save() { store.set(try? JSONEncoder().encode(saved), forKey: Self.key) }

    func toggle(_ id: UUID, for connection: String) {
        if destination != connection { clear() }
        guard let guide = allowed.first(where: { $0.id == id && $0.valid }) else { return }
        destination = connection
        if selected.contains(id) { selected.remove(id) } else {
            selected.subtract(allowed.lazy.filter { $0.kind == guide.kind }.map(\.id))
            selected.insert(id)
        }
    }

    func choices(for connection: String) -> [TaskGuide] {
        guard destination == connection else { return [] }
        return allowed.filter { selected.contains($0.id) && $0.valid }
    }

    func take(for connection: String) -> [String] {
        defer { clear() }
        return choices(for: connection).map(\.text)
    }

    func providerChanged(to connection: String) {
        if destination != nil, destination != connection { clear() }
    }

    func clear() {
        destination = nil
        if !selected.isEmpty { selected = [] }
    }
}
