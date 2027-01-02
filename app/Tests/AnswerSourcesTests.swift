import AppKit
import SwiftUI
import Testing
@testable import Hansom

@MainActor @Suite struct AnswerSourcesTests {
    static let quotes = "\n\n**Exact quotes**\n1. “Quiet, with a desk”\n2. “thin \\*walls\\*” ([a.com](https://www.a.com/x#:~:text=thin%20%2Awalls%2A))"
    static let new = "**Garden flat.** Quiet [^1], but the walls are thin [^2].\nRooms 2 and 3 are in [1, 2]." + quotes
    static let old = "**Garden flat**: quiet [1]\nDownside: thin walls [2] [1]\nBuilt in [2026]" + quotes

    @Test func theAnswerComesWithoutItsEvidence() {
        for (text, answer) in [
            (Self.new, "**Garden flat.** Quiet, but the walls are thin.\nRooms 2 and 3 are in [1, 2]."),
            (Self.old, "**Garden flat**: quiet\nDownside: thin walls\nBuilt in [2026]"),
            ("Good [^1], [^2]. So ( [^1]) yes\n [^2] Then `a [^1]` and [1]" + Self.quotes, "Good. So yes\nThen `a [^1]` and [1]"),
        ] {
            let parts = AnswerSources(text)
            #expect(parts.answer == answer)
            #expect(parts.list == "- “Quiet, with a desk”\n- “thin \\*walls\\*” ([a.com](https://www.a.com/x#:~:text=thin%20%2Awalls%2A))")
        }
    }

    @Test func whatIsNotOursStays() {
        for text in ["Done.", "", "items[0] and [1]", "He said “I will [1] come”.",
                     "No number names them." + Self.quotes, "Only one [1]." + Self.quotes, "Wrong order [2] [1]." + Self.quotes,
                     "More after it [1] [2]." + Self.quotes + "\n\nMore.", "As asked [1]\n\n**Exact quotes**\nTo be or not to be",
                     "```tsv\n=A1 [1]\t[2]" + Self.quotes + "\n```"] {
            let parts = AnswerSources(text)
            #expect(parts.answer == text && parts.list == nil)
        }
    }

    @Test func sourcesOpenUnderTheAnswer() {
        func height(_ text: String, _ opened: String?) -> CGFloat {
            NSHostingView(rootView: SourcedAnswer(text: text, most: 400, opened: .constant(opened)).frame(width: 504)).fittingSize.height
        }
        let plain = height(AnswerSources(Self.new).answer, nil), shut = height(Self.new, nil)
        #expect(shut == plain + 32)
        #expect(height(Self.new, "another answer") == shut && height(Self.new, Self.new) > shut + 30)
        let long = String(repeating: "A long line of the answer.\n", count: 60) + Self.new
        #expect(height(long, nil) <= 400 && height(long, long) <= 400)
        let links = Answer.styled(AnswerSources(Self.new).list!)
        #expect(links.string == "•  “Quiet, with a desk”\n•  “thin *walls*” (a.com)")
    }

    /// From the log on disk to the clipboard, and back through Last Answer. What is kept and told to the AI has its evidence.
    @Test func anAnswerOpenedFromRecentsIsCleanToo() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hansom-sources-\(UUID())"), usage = Usage(folder)
        let store = try #require(UserDefaults(suiteName: folder.lastPathComponent)), board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: folder); store.removePersistentDomain(forName: folder.lastPathComponent); board.releaseGlobally() }
        try FileManager.default.createDirectory(at: usage.runs, withIntermediateDirectories: true)
        let settings = Settings(store: store), worker = Worker(setup: Setup(settings: settings), harness: Harness(logs: folder))
        settings.pick(.local)
        let bar = HiddenBar(worker: worker, voice: FakeVoice(home: folder), settings: { _ in })
        for (i, text) in [Self.old, Self.new, "Plain, in room [1]."].enumerated() {
            var task = Usage.Task(at: Date() + Double(i), settings: settings)
            (task.text, task.log, task.end) = ("Task \(i)", "\(i).jsonl", .finished)
            let said = String(decoding: try JSONSerialization.data(withJSONObject: [["parts": [["content": text]]]]), as: UTF8.self)
            let span: [String: Any] = ["name": "invoke_agent hansom", "attributes": [["key": "gen_ai.output.messages", "value": ["stringValue": said]]]]
            try JSONSerialization.data(withJSONObject: ["resourceSpans": [["scopeSpans": [["spans": [span]]]]]]).write(to: usage.runs.appendingPathComponent(task.log!))
            usage.add(task)
            bar.open(try #require(usage.sessions(1).first))
            #expect(worker.phase == .answer(text))
            #expect(worker.before == [["Task \(i)", text]])
            guard case .answer(let shown, _) = worker.phase else { continue }
            bar.copy(shown, to: board)
            #expect(board.string(forType: .string) == Answer.plain(AnswerSources(text).answer))
            #expect(board.string(forType: .string)?.contains("Exact quotes") == false)
        }
    }

    /// HANSOM_SHOTS=folder: a new, a plain and an old answer, shut and open.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANSOM_SHOTS"] != nil)) func pictures() throws {
        let folder = ProcessInfo.processInfo.environment["HANSOM_SHOTS"]!
        for (name, text, opened) in [("new", Self.new, false), ("new-open", Self.new, true), ("plain", "The meeting is at **3 pm** in room [1].", false), ("old", Self.old, false), ("old-open", Self.old, true)] {
            let host = NSHostingView(rootView: SourcedAnswer(text: text, most: 400, opened: .constant(opened ? text : nil)).frame(width: 504).padding(16).background(Color.white).environment(\.colorScheme, .light))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: true)
            (window.isReleasedWhenClosed, window.appearance, window.contentView) = (false, NSAppearance(named: .aqua), host)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date() + 0.2)
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
    }
}
