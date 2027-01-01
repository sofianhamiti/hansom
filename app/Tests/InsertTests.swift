import AppKit
import Testing
@testable import Hansom

/// Cells that take a pasted block at once, as a spreadsheet does, and say what is in them.
@MainActor private final class Sheet: NSView {
    final class Cell: NSAccessibilityElement {
        var row = 0, column = 0
        /// Asked where it is, and what it shows, when that changes from look to look.
        var looked: () -> Void = {}, shows: (() -> String)?
        override func accessibilityRowIndexRange() -> NSRange { looked(); return super.accessibilityRowIndexRange() }
        override func accessibilityValue() -> Any? { titled ? nil : shows?() ?? super.accessibilityValue() }
        /// Numbers says what is in a cell as its title.
        var titled = false
        override func accessibilityTitle() -> String? { titled ? super.accessibilityValue() as? String : nil }
    }
    let columns = 3
    var texts = [String](repeating: "", count: 12), selected: [Int] = [0], pastes = 0, got = ""
    lazy var cells: [Cell] = texts.indices.map { i in
        let cell = Cell()
        (cell.row, cell.column) = (i / columns, i % columns)
        cell.setAccessibilityRole(.cell)
        cell.setAccessibilityParent(self)
        cell.setAccessibilityRowIndexRange(NSRange(location: cell.row, length: 1))
        cell.setAccessibilityColumnIndexRange(NSRange(location: cell.column, length: 1))
        cell.setAccessibilityFrameInParentSpace(NSRect(x: cell.column * 40, y: cell.row * 20, width: 40, height: 20))
        return cell
    }
    private func told() -> [Cell] {
        for (cell, text) in zip(cells, texts) { cell.setAccessibilityValue(text) }
        return cells
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .table }
    override func accessibilityChildren() -> [Any]? { told() }
    override func accessibilitySelectedCells() -> [Any]? { selected.map { told()[$0] } }

    func paste(from board: NSPasteboard) {
        (pastes, got) = (pastes + 1, board.string(forType: .string) ?? "")
        for (r, row) in (board.string(forType: .string) ?? "").components(separatedBy: "\n").enumerated() {
            for (c, text) in row.components(separatedBy: "\t").enumerated() { texts[selected[0] + r * columns + c] = text }
        }
        _ = told()
    }
}

/// Through the real Accessibility calls, to views of this test only: no other app, no key, and a clipboard of its own.
@MainActor private final class Desk {
    let window: NSWindow, board = NSPasteboard.withUniqueName()
    init(_ view: NSView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()  // Accessibility answers only from then on
        window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 300, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = view
        window.orderBack(nil)
    }
    func close() {
        window.close()
        board.releaseGlobally()
    }

    /// Why it was refused, or nil.
    func insert(_ text: String, role: String, agreed: Bool = false, theirs: Bool = false, lost: Bool = false, meanwhile: (@MainActor () -> Void)? = nil, paste: @escaping @MainActor (NSPasteboard) -> Void = { _ in Issue.record("pasted") }) -> String? {
        // Within one process macOS runs these calls on the thread that asks. Off the main thread that locks up with the layout of the view.
        var stack = AXNode(pid: getpid()).allWindows.filter { Behind.window($0).map { Int($0.id) == window.windowNumber } == true }, node: AXNode?
        while node == nil, let next = stack.popLast() { if next.role == role { node = next } else { stack += next.children } }
        guard let node else { return "no \(role) in the window" }
        do {
            try Insert(text: text, clipboard: board, clipboardIsTheirs: theirs, agreed: { _, _ in agreed },
                       check: { if lost { throw Refused("lost") } else { MainActor.assumeIsolated { meanwhile?() } } }, stopped: {},
                       paste: { MainActor.assumeIsolated { paste(self.board) } }).run(in: node)
            return nil
        } catch { return (error as? Refused)?.why ?? "\(error)" }
    }
}

@MainActor @Suite(.serialized) struct InsertTests {
    @Test func aDocumentKeepsWhatIsAroundTheSelection() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200)), bold = NSFont.boldSystemFont(ofSize: 20)
        view.allowsUndo = true
        view.textStorage?.setAttributedString(NSAttributedString(string: "Title\nold\nend 👋", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        view.textStorage?.addAttribute(.font, value: bold, range: NSRange(location: 0, length: 5))
        view.setSelectedRange(NSRange(location: 6, length: 3))
        let desk = Desk(view)
        defer { desk.close() }
        let count = desk.board.changeCount
        #expect(desk.insert("one\n\ttwo 😀", role: "AXTextArea") == nil)
        #expect(view.string == "Title\none\n\ttwo 😀\nend 👋")
        #expect(view.textStorage?.attribute(.font, at: 4, effectiveRange: nil) as? NSFont == bold)
        #expect((view.textStorage?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont)?.pointSize == 12)
        #expect(desk.board.changeCount == count)  // no clipboard for a text
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        #expect(desk.insert("!", role: "AXTextArea", lost: true) == "lost")
        #expect(view.string.hasSuffix("👋"))
    }

    /// On a page: with only WebKit's own marker of the cursor, or with no text to compare, nothing is sent.
    @Test func aPageThatCannotTellIsLeftAlone() {
        final class Page: NSView {
            override func isAccessibilityElement() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { NSAccessibility.Role(rawValue: "AXWebArea") }
        }
        final class Editor: NSView {
            var text: String? = "ab", range: NSRange? = NSRange(location: 1, length: 0)
            override func isAccessibilityElement() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
            override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] { [.role, .value, .parent, .window, .position, .size, .selectedTextRange, .init(rawValue: "AXSelectedTextMarkerRange")] }
            override func isAccessibilitySelectorAllowed(_ s: Selector) -> Bool { range != nil || s != #selector(accessibilitySelectedTextRange) }
            override func accessibilitySelectedTextRange() -> NSRange { range ?? NSRange(location: NSNotFound, length: 0) }
            override func accessibilityAttributeValue(_ a: NSAccessibility.Attribute) -> Any? {
                switch a.rawValue {
                case "AXValue": return text
                case "AXSelectedTextRange": return range.map { NSValue(range: $0) }
                case "AXSelectedTextMarkerRange": return "marker"
                default: return super.accessibilityAttributeValue(a)
                }
            }
        }
        let page = Page(frame: NSRect(x: 0, y: 0, width: 300, height: 200)), editor = Editor(frame: NSRect(x: 0, y: 0, width: 200, height: 100)), desk = Desk(page)
        defer { desk.close() }
        page.addSubview(editor)
        editor.setAccessibilityParent(page)
        let count = desk.board.changeCount
        for (text, range) in [("ab", nil), (nil, NSRange(location: 1, length: 0)), ("ab", NSRange(location: 3, length: 0)), ("ab", NSRange(location: 1, length: Int.max))] as [(String?, NSRange?)] {
            (editor.text, editor.range) = (text, range)
            #expect(desk.insert("x", role: "AXTextArea")?.contains("exactly where the cursor is") == true, "\(text ?? "nil") \(range.map(NSStringFromRange) ?? "nil")")
        }
        #expect(desk.board.changeCount == count)
        (editor.text, editor.range) = ("ab", NSRange(location: 1, length: 0))
        #expect(desk.insert("x", role: "AXTextArea", paste: { editor.text = "a" + ($0.string(forType: .string) ?? "") + "b" }) == nil)
    }

    @Test func fieldsThatAreNotForIt() {
        let secret = NSSecureTextField(string: "x"), line = NSTextField(string: "x"), fixed = NSTextView()
        fixed.isEditable = false
        for (view, role, text) in [(secret, "AXTextField", "a"), (line, "AXTextField", "a\nb"), (fixed, "AXTextArea", "a")] as [(NSView, String, String)] {
            let desk = Desk(view)
            view.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
            #expect(desk.insert(text, role: role)?.hasPrefix(view === secret ? "secure_field" : "insert_unsupported") == true, "\(type(of: view))")
            desk.close()
        }
        #expect(secret.stringValue == "x" && line.stringValue == "x" && fixed.string.isEmpty)
    }

    @Test func cellsTakeOneBlock() {
        let sheet = Sheet(frame: NSRect(x: 0, y: 0, width: 120, height: 80)), desk = Desk(sheet)
        defer { desk.close() }
        let paste: @MainActor (NSPasteboard) -> Void = { sheet.paste(from: $0) }
        sheet.selected = [0, 1, 3, 4]
        #expect(desk.insert("a\tb\nc", role: "AXTable")?.contains("same number") == true)
        #expect(desk.insert("a\tb\tc", role: "AXTable")?.contains("not that block") == true)
        #expect(desk.insert("a\tb\nc\td", role: "AXTable", theirs: true)?.contains("clipboard") == true)
        #expect(sheet.pastes == 0)
        #expect(desk.insert("a\tb\nc\td", role: "AXTable", paste: paste) == nil)
        #expect(sheet.texts.prefix(6) == ["a", "b", "", "c", "d", ""] && sheet.pastes == 1)
        // One cell takes one cell, whatever is or seems to be next to it: a formula can show nothing.
        sheet.selected = [6]
        #expect(desk.insert("1\t2", role: "AXTable", paste: paste)?.contains("not that block") == true)
        #expect(desk.insert("\"x", role: "AXTable", paste: paste)?.contains("quote") == true)
        #expect(sheet.pastes == 1)
        sheet.cells.forEach { $0.titled = true }
        (sheet.selected, sheet.texts[8]) = ([7, 8], "old")
        #expect(desk.insert("n\t", role: "AXTable", paste: { _ in sheet.texts[7] = "n"; _ = sheet.accessibilityChildren() })?.contains("1 of 2 cells") == true)
        #expect(desk.insert("m\t", role: "AXTable", paste: paste) == nil)
        sheet.cells.forEach { $0.titled = false }
        (sheet.selected, sheet.pastes) = ([6], 1)
        // The line at the end of a text is no row: it would empty the cell below.
        sheet.texts[9] = "keep"
        for text in ["x\n", "y\r\n", "z\r"] {
            #expect(desk.insert(text, role: "AXTable", paste: paste) == nil)
            #expect(sheet.got == String(text.prefix(1)) && sheet.texts[6] == sheet.got && sheet.texts[9] == "keep")
        }
    }

    @Test func whatTheUserCopiedOnlyGoesWithAYes() {
        let sheet = Sheet(frame: NSRect(x: 0, y: 0, width: 120, height: 80)), desk = Desk(sheet)
        defer { desk.close() }
        desk.board.clearContents()
        desk.board.setString("mine", forType: .string)
        #expect(desk.insert("a", role: "AXTable")?.hasPrefix("clipboard_in_use") == true)
        #expect(desk.board.string(forType: .string) == "mine")
        #expect(desk.insert("a", role: "AXTable", agreed: true, paste: { sheet.paste(from: $0) }) == nil)
        #expect(desk.insert("b", role: "AXTable", paste: { sheet.paste(from: $0) }) == nil)  // its own is there now
        #expect(sheet.texts[0] == "b")
        // An app that does nothing: said, and not tried again.
        var tries = 0
        #expect(desk.insert("c", role: "AXTable", paste: { _ in tries += 1 })?.hasPrefix("insert_unconfirmed") == true)
        #expect(tries == 1)
    }

    @Test func blocksAndCells() {
        #expect(Insert.block("a\t\r\nc\td\n") == [["a", ""], ["c", "d"]] && Insert.block("a\tb\nc") == nil)
        // Nothing but the very text: not another sign, unit, case or format, and no formula by what it shows.
        for (now, want) in [("1,000.00", "1000"), ("5 kg", "5"), ("-5", "5"), ("a-b", "ab"), ("Yes", "yes"), ("3", "=1+2"), ("=1+2", "=1+2"), ("x", "")] { #expect(!Insert.holds(now, want), "\(now)") }
        #expect(Insert.holds("5 kg", "5 kg") && Insert.holds("", "") && !Insert.holds(nil, ""))
    }

    @Test func onlyWhatReadsBackCounts() {
        let sheet = Sheet(frame: NSRect(x: 0, y: 0, width: 120, height: 80)), desk = Desk(sheet)
        defer { desk.close() }
        // A formula over cells that held something, and an app that did nothing with it.
        (sheet.selected, sheet.texts[0], sheet.texts[1]) = ([0, 1], "3", "4")
        #expect(desk.insert("=1+2\t4", role: "AXTable", paste: { _ in })?.contains("1 of 2 cells") == true)
        // Each cell is right for a moment, never both at once.
        var look = 0
        sheet.selected = [6, 7]
        #expect(desk.insert("p\tq", role: "AXTable", paste: { _ in
            sheet.cells[6].looked = { look += 1 }
            sheet.cells[6].shows = { look % 2 == 0 ? "p" : "" }
            sheet.cells[7].shows = { look % 2 == 0 ? "" : "q" }
        })?.contains("1 of 2 cells") == true)
        #expect(look > 5)
        sheet.selected = [0, 1]
        // The selection moves after the first look: the block goes nowhere.
        #expect(desk.insert("a\tb", role: "AXTable", meanwhile: { sheet.selected = [3, 4] })?.contains("changed just now") == true)
        #expect(sheet.pastes == 0)

        // A text view that changes what it is given.
        final class Loud: NSTextView {
            override func insertText(_ s: Any, replacementRange: NSRange) { super.insertText((s as? String)?.uppercased() ?? s, replacementRange: replacementRange) }
            override func setAccessibilitySelectedText(_ s: String?) { super.setAccessibilitySelectedText(s?.uppercased()) }
        }
        let view = Loud(frame: NSRect(x: 0, y: 0, width: 300, height: 200)), other = Desk(view)
        defer { other.close() }
        #expect(other.insert("quiet", role: "AXTextArea")?.hasPrefix("insert_unconfirmed") == true)
        #expect(view.string == "QUIET")
    }
}
