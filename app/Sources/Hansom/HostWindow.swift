import AppKit
import ApplicationServices
import UniformTypeIdentifiers

/// One focused native document. The host never supplies a file URL or AX selector.
final class HostWindow: HostSurface {
    let app: NSRunningApplication
    private let root: AXNode, window: AXNode, node: AXNode, scroll: AXNode
    private let title: String, document: String, systemTextEdit: Bool
    var localName: String {
        let name = title.components(separatedBy: .controlCharacters).joined(separator: " ")
        return "\(app.localizedName ?? "App") — \(name.prefix(96))"
    }

    init?(bundleID: String) {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard apps.count == 1, let app = apps.first, app != .current, app.activationPolicy == .regular,
              let url = app.bundleURL, Access().allows(url), !Access.isTerminal(bundleID), !Opener.isBrowser(url),
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleID else { return nil }
        let root = AXNode(pid: app.processIdentifier)
        AXUIElementSetMessagingTimeout(root.element, 0.2)
        guard let window = root.node(kAXFocusedWindowAttribute), let node = root.focused else { return nil }
        let document = Self.documentID(window)
        let systemTextEdit = bundleID == "com.apple.TextEdit" && url.standardizedFileURL.path == "/System/Applications/TextEdit.app"
        // Generic AXTextArea also describes terminals and message composers. For an unknown
        // app require a file-backed text document it declares it can edit, with a single editor.
        guard Self.documentAllowed(document, systemTextEdit: systemTextEdit, types: bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []),
              let scroll = Self.documentScroll(node, in: window, systemTextEdit: systemTextEdit) else { return nil }
        let title = window.title
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        (self.app, self.root, self.window, self.title) = (app, root, window, title)
        (self.document, self.node, self.scroll, self.systemTextEdit) = (document, node, scroll, systemTextEdit)
        guard current() else { return nil }
    }

    private static func documentID(_ window: AXNode) -> String {
        let value = window.attr(kAXDocumentAttribute)
        return (value as? URL)?.absoluteString ?? value as? String ?? ""
    }

    static func documentAllowed(_ document: String, systemTextEdit: Bool, types: [[String: Any]]) -> Bool {
        if document.isEmpty { return systemTextEdit }  // other unsaved windows have no evidence of what the editor edits
        guard let url = URL(string: document), url.isFileURL, let type = UTType(filenameExtension: url.pathExtension),
              (type.conforms(to: .plainText) || type.conforms(to: .rtf)), !type.conforms(to: .sourceCode) else { return false }
        if systemTextEdit { return true }
        return types.contains { entry in
            guard entry["CFBundleTypeRole"] as? String == "Editor" else { return false }
            if let ext = entry["CFBundleTypeExtensions"] as? [String], ext.contains(where: { $0.caseInsensitiveCompare(url.pathExtension) == .orderedSame }) { return true }
            return (entry["LSItemContentTypes"] as? [String] ?? []).compactMap { UTType($0) }.contains {
                $0.conforms(to: .text) && type.conforms(to: $0)
            }
        }
    }

    /// In a third-party app the scroll view must be the window's document content,
    /// never a sidebar, compose panel, web view, table, sheet or embedded console.
    private static func documentScroll(_ node: AXNode, in window: AXNode, systemTextEdit: Bool) -> AXNode? {
        guard node.mayReadContent, node.role == "AXTextArea", node.enabled, node.settable(kAXSelectedTextAttribute) else { return nil }
        var child = node, scroll: AXNode?
        for _ in 0..<12 {
            guard let parent = child.parent, parent.pid == window.pid, parent.mayReadContent else { return nil }
            let role = parent.role
            if !systemTextEdit {
                let allowedSiblings: Set<String> = parent.same(window) ? ["AXToolbar", "AXButton", "AXStaticText", "AXImage", "AXGrowArea"] : ["AXScrollBar", "AXStaticText", "AXImage", "AXGrowArea"]
                guard let children = parent.attr(kAXChildrenAttribute) as? [AXUIElement], children.count <= 50 else { return nil }
                let peers = children.map(AXNode.init)
                guard peers.contains(where: child.same), peers.allSatisfy({ child.same($0) || allowedSiblings.contains($0.role) }) else { return nil }
            }
            if parent.same(window) { return scroll }
            if role == "AXScrollArea", scroll == nil { scroll = parent } else if !["AXGroup", "AXLayoutArea", "AXLayoutItem"].contains(role) { return nil }
            child = parent
        }
        return nil
    }

    func current() -> Bool {
        guard AXIsProcessTrusted(), !app.isTerminated, !app.isHidden, let url = app.bundleURL, Access().allows(url),
              let focused = root.node(kAXFocusedWindowAttribute), window.same(focused), focused.pid == app.processIdentifier,
              focused.role == "AXWindow", focused.subrole == "AXStandardWindow", focused.title == title,
              Self.documentID(focused) == document, focused.attr(kAXMinimizedAttribute) as? Bool != true,
              root.mayReadContent, !root.menuIsOpen, !focused.children.contains(where: { Reading.layer($0.role, $0.subrole) != nil }),
              belongs(node), root.focused.map(node.same) == true,
              Self.documentScroll(node, in: window, systemTextEdit: systemTextEdit).map(scroll.same) == true else { return false }
        return true
    }

    private func belongs(_ node: AXNode) -> Bool {
        node.pid == app.processIdentifier && node.node(kAXWindowAttribute).map(window.same) == true
    }

    func replaceSelection(_ text: String) -> Bool { node.set(kAXSelectedTextAttribute, text as CFString) }

    func read() -> HostDocument? {
        guard root.focused.map(node.same) == true, node.mayReadContent,
              let count = node.attr(kAXNumberOfCharactersAttribute) as? Int, (0...HostDocument.limit).contains(count),
              let range = node.selectedRange, let text = node.attr(kAXValueAttribute) as? String, text.utf16.count == count else { return nil }
        return HostDocument(text, selection: range)
    }
}
