import SwiftUI

/// Hansom's icon inside System Settings, under the list it belongs in. Recordings have a second list, for sound
/// alone, right below: this lies over it, so that nothing can be dropped there by mistake.
final class Guide {
    private var panel: NSPanel?, timer: Timer?
    private var page = "", setup: Setup?
    /// He was seen off, or not there, in this list: only then "on" is news, and not the list of another page.
    private var wasOff = false
    private let now = GuideNow()
    private var dropped: Date?

    /// Follows the window of System Settings until there is no page left to allow.
    func show(_ page: String?, _ setup: Setup) {
        guard let page else {
            timer?.invalidate()
            panel?.orderOut(nil)
            return (timer, panel) = (nil, nil)
        }
        if panel == nil || page != self.page { (wasOff, dropped, _) = (false, nil, make()) }
        (self.page, self.setup) = (page, setup)
        timer = timer ?? .scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.follow() }
    }

    private func make() {
        panel?.orderOut(nil)
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        (p.isOpaque, p.backgroundColor, p.level, p.hidesOnDeactivate, p.hasShadow) = (false, .clear, .floating, false, false)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: GuideView(now: now) { [weak self] in self?.dropped = Date() })
        panel = p
    }

    private func follow() {
        guard let panel, let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == "com.apple.systempreferences", let window = Self.window(front.processIdentifier),
              let top = NSScreen.screens.first?.frame.maxY else { return panel?.orderOut(nil) ?? () }
        var place = CGRect(x: window.minX + 233, y: window.maxY - 87, width: window.width - 243, height: 77)  // right of its sidebar
        // macOS may ask for a password after the drop. Was that refused, there is something to drag again.
        var step = dropped.map { $0.timeIntervalSinceNow > -30 } == true ? GuideNow.Step.added : page == "Accessibility" ? .drag : .again
        if AXIsProcessTrusted(), let list = Self.list(front.processIdentifier) {
            if list.on != true { wasOff = true } else if page == "ScreenCapture", wasOff { setup?.screenGiven = true }
            if list.on == false { step = .off } else if list.on == true { step = .added }
            let y = max(window.minY + 60, min(list.frame.maxY + 6, place.minY))
            place = CGRect(x: list.frame.minX, y: y, width: list.frame.width, height: window.maxY - 10 - y)
        }
        if now.step != step { now.step = step }
        let frame = NSRect(x: place.minX, y: top - place.maxY, width: place.width, height: place.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private static func window(_ pid: pid_t) -> CGRect? {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.first { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            .flatMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }.flatMap { $0.height > 300 ? $0 : nil }
    }

    /// The first list on the page, with the buttons under it, and whether Hansom is on in it: nil when he is not there.
    private static func list(_ pid: pid_t) -> (frame: CGRect, on: Bool?)? {
        guard let window = AXNode(pid: pid).nodes(kAXWindowsAttribute).first else { return nil }
        // The sidebar is a list too; the page is the scroll area with a text or a group right in it.
        func page(_ n: AXNode, _ depth: Int) -> AXNode? {
            let inside = n.children
            if n.role == "AXScrollArea" { return inside.contains { $0.role == "AXGroup" } ? n : nil }
            return depth == 0 ? nil : inside.lazy.compactMap { page($0, depth - 1) }.first
        }
        guard let group = page(window, 6)?.children.first(where: { $0.role == "AXGroup" }), let frame = group.frame, frame.width > 200 else { return nil }
        let rows = group.children.first { $0.role == "AXScrollArea" }?.children.first { $0.role == "AXOutline" }?.children ?? []
        let mine = rows.lazy.flatMap { $0.children.flatMap(\.children) }.first { $0.string("AXIdentifier") == "Hansom_Toggle" }
        return (frame, mine.map { $0.string(kAXValueAttribute) == "1" })
    }
}

/// What there is to do in the list.
final class GuideNow: ObservableObject {
    enum Step { case drag, again, added, off }
    @Published var step = Step.drag
}

struct GuideView: View {
    @ObservedObject var now: GuideNow
    var dropped: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var still
    private var drags: Bool { now.step == .drag || now.step == .again }

    private var words: String {
        switch now.step {
        case .drag: "Drag Hansom up into the list"
        case .again: "Last one: drag Hansom up here too"
        case .added: "Added. Its switch must be on."
        case .off: "Turn on Hansom’s switch"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                // It shows how: up, and up again.
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    .phaseAnimator([0.0, 1.0]) { $0.offset(y: still || !drags ? 0 : -9 * $1) } animation: { $0 == 1 ? .easeInOut(duration: 0.7) : .easeIn(duration: 0.4).delay(0.3) }
                Text(words).font(.system(size: 13, weight: .medium)).fixedSize()
                if now.step == .added { Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(.green) } else {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.hint).symbolEffect(.pulse, options: .repeating)
                }
            }.padding(.leading, 13).padding(.trailing, 21).frame(height: 55)
                .background(RoundedRectangle(cornerRadius: 13).fill(Color(nsColor: .controlBackgroundColor)).shadow(color: .black.opacity(0.12), radius: 8, y: 2))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.08)))
                .overlay { if drags { DragSource(dropped: dropped) } }
                .accessibilityElement(children: .ignore).accessibilityLabel(words)
            Spacer(minLength: 0)
        }.padding(.top, 8).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
    }
}
