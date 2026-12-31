import SwiftUI

/// Where the user types. An AppKit text: its lines follow its width at once,
/// also with the caret in it, and SwiftUI's field keeps the width it had.
struct Field: NSViewRepresentable {
    @Binding var text: String
    var hint: String
    /// Higher than this, it scrolls.
    var most: CGFloat
    var send: () -> Void

    static let font = NSFont.systemFont(ofSize: 18)
    /// With less than this beside them, the buttons go under it. However long the text: they do not jump while one types or speaks.
    static let ideal = 300.0

    final class Words: NSTextView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        /// Half a letter counts too, and macOS does not tell of it.
        override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
            delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
        }
    }

    final class Typed: NSObject, NSTextViewDelegate {
        var field: Field
        init(_ field: Field) { self.field = field }
        func textDidChange(_ n: Notification) { (n.object as? NSTextView).map { field.text = $0.string } }
        func textView(_ v: NSTextView, doCommandBy what: Selector) -> Bool {
            if v.hasMarkedText() { return false }  // that Return is for the half-typed letter
            switch what {
            case #selector(NSResponder.insertNewline): field.send()
            case #selector(NSResponder.insertTab): v.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab): v.window?.selectPreviousKeyView(nil)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Typed { Typed(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(), v = Words(usingTextLayoutManager: false)
        (v.isVerticallyResizable, v.autoresizingMask, v.textContainer!.widthTracksTextView) = (true, .width, true)
        (v.maxSize, v.textContainerInset, v.textContainer!.lineFragmentPadding) = (NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), .zero, 0)
        (v.isRichText, v.importsGraphics, v.allowsUndo, v.drawsBackground, v.font, v.textColor) = (false, false, true, false, Self.font, .textColor)
        (v.isAutomaticQuoteSubstitutionEnabled, v.isAutomaticDashSubstitutionEnabled, v.delegate) = (false, false, context.coordinator)
        (scroll.documentView, scroll.drawsBackground, scroll.hasVerticalScroller, scroll.autohidesScrollers, scroll.scrollerStyle) = (v, false, true, true, .overlay)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.field = self
        guard let v = scroll.documentView as? Words else { return }
        v.setAccessibilityLabel(hint)
        guard v.string != text else { return }
        v.string = text
        v.undoManager?.removeAllActions()
        v.moveToEndOfDocument(nil)
    }

    func sizeThatFits(_ size: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        // The line after a last Return counts too.
        let width = size.width ?? Self.ideal, all = text.isEmpty || text.hasSuffix("\n") ? text + " " : text
        let high = (all as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.font]).height
        return CGSize(width: width, height: min(high.rounded(.up), most))
    }
}
