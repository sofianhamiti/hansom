import SwiftUI
import UniformTypeIdentifiers

struct GuideLibrary: View {
    @ObservedObject var guides: TaskGuides
    @StateObject private var panel = Panel()
    private final class Panel: ObservableObject {
        @Published var query = ""
        @Published var preview: TaskGuide?
        @Published var problem: String?
        @Published var replacement: TaskGuide?
        var original: UUID?
    }

    var body: some View {
        let enabled = Set(guides.allowed.map(\.id))
        let groups = TaskGuide.Kind.allCases.map { (kind: $0, entries: guides.matching(panel.query, kind: $0)) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search guides", text: $panel.query).textFieldStyle(.plain)
                if !panel.query.isEmpty {
                    Button { panel.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(TaskGuide.Kind.allCases, id: \.self) { kind in
                        Button("Import " + kind.rawValue + " Guide…") { add(kind) }
                    }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Import guide").help("Import a Markdown guide")
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.kind) { group in
                        if !group.entries.isEmpty {
                            Text(group.kind == .app ? "Apps" : "Workflows").font(.caption).foregroundStyle(.secondary)
                                .padding(.vertical, 4).accessibilityAddTraits(.isHeader)
                            ForEach(group.entries) { guide in
                                HStack(spacing: 8) {
                                    Button { panel.preview = guide } label: {
                                        Text(guide.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain).help("Read guide").accessibilityLabel("Read " + guide.name)
                                    Toggle("Enable " + guide.name, isOn: Binding {
                                        enabled.contains(guide.id)
                                    } set: { guides.enable(guide, $0) })
                                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                }.frame(minHeight: 30)
                            }
                        }
                    }
                    if groups.allSatisfy({ $0.entries.isEmpty }) {
                        Text(panel.query.isEmpty ? "Import a Markdown guide with the + button." : "No guides match your search.")
                            .foregroundStyle(.secondary).padding(.vertical, 10)
                    }
                }
            }.frame(height: 176).scrollBounceBehavior(.basedOnSize).accessibilityLabel("Task guides")
            if let problem = panel.problem { Text(problem).foregroundStyle(.secondary) }
        }
        .sheet(item: $panel.preview) { guide in
            VStack(alignment: .leading, spacing: 12) {
                Text(guide.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                ScrollView {
                    Text(verbatim: guide.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
                HStack {
                    if !guides.isBundled(guide) {
                        Button("Remove Guide") { guides.remove(guide.id); panel.preview = nil }
                    }
                    Spacer()
                    Button("Done") { panel.preview = nil }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 420)
        }
        .alert("Replace this guide?", isPresented: Binding { panel.replacement != nil } set: { if !$0 { panel.replacement = nil } }, presenting: panel.replacement) { guide in
            Button("Replace") { _ = guides.add(guide, replacing: panel.original) }
            Button("Cancel", role: .cancel) {}
        } message: { guide in
            Text("Replace the saved copy of “\(guide.name)” with this file? Choose it again to send the new text.")
        }
    }

    private func add(_ kind: TaskGuide.Kind) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "Add"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let guide = try TaskGuide(file: url, kind: kind)
            panel.problem = nil
            if let old = guides.sameName(as: guide), old.text != guide.text {
                (panel.original, panel.replacement) = (old.id, guide)
            } else if let old = guides.sameName(as: guide) { guides.enable(old, true) }
            else { guides.add(guide) }
            panel.query = ""
        } catch { panel.problem = error.localizedDescription }
    }
}

struct GuidePicker: View {
    @ObservedObject var guides: TaskGuides
    @ObservedObject var settings: Settings

    var body: some View {
        if !guides.allowed.isEmpty {
            Menu {
                ForEach(TaskGuide.Kind.allCases, id: \.self) { kind in
                    let matching = guides.allowed.filter { $0.kind == kind }
                    if !matching.isEmpty {
                        Section(kind.rawValue) {
                            ForEach(matching) { guide in
                                Toggle(guide.name, isOn: Binding {
                                    guides.choices(for: settings.guideConnection).contains { $0.id == guide.id }
                                } set: { _ in guides.toggle(guide.id, for: settings.guideConnection) })
                            }
                        }
                    }
                }
            } label: { Image(systemName: "book") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 24).help("Choose task guides").accessibilityLabel("Choose task guides")
                .onChange(of: settings.guideConnection) { guides.providerChanged(to: settings.guideConnection) }
        }
    }
}

struct GuideSelectionRow: View {
    @ObservedObject var guides: TaskGuides
    @ObservedObject var settings: Settings

    var body: some View {
        let chosen = guides.choices(for: settings.guideConnection)
        if !chosen.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send to " + settings.guideProvider).font(.caption).foregroundStyle(Color.hint)
                ForEach(chosen) { guide in
                    HStack(spacing: 6) {
                        Text(guide.kind.rawValue + " · " + guide.name).font(.callout).lineLimit(1)
                        Button { guides.toggle(guide.id, for: settings.guideConnection) } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24).contentShape(Rectangle())
                        }
                            .buttonStyle(.plain).accessibilityLabel("Remove " + guide.name + " from this task")
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
