import Foundation

enum HostCommand {
    case start(String), observe(UUID), act(UUID, UUID, String), stop(UUID)

    static let replaceSelection = "replace_selection"
    static let names = ["host_start", "host_observe", "host_act", "host_stop"]

    init(_ tool: String, _ args: [String: Any]) throws {
        func matches(_ keys: String...) -> Bool { Set(args.keys) == Set(keys) }
        func id(_ key: String) -> UUID? { (args[key] as? String).flatMap(UUID.init(uuidString:)) }
        let invalid = Refused("Invalid host tool arguments.")
        if tool == "host_start" {
            guard matches("app"), let app = args["app"] as? String, app.utf8.count <= 255, app.contains("."),
                  app.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 45 }) else { throw invalid }
            self = .start(app)
            return
        }
        guard let session = id("session") else { throw invalid }
        switch tool {
        case "host_observe" where matches("session"): self = .observe(session)
        case "host_stop" where matches("session"): self = .stop(session)
        case "host_act":
            guard matches("session", "target", "action", "text"), let target = id("target"),
                  args["action"] as? String == Self.replaceSelection, let text = args["text"] as? String,
                  text.utf16.count <= HostDocument.limit, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || "\t\r\n".unicodeScalars.contains($0) })
            else { throw invalid }
            self = .act(session, target, text)
        default: throw invalid
        }
    }
}

struct HostDocument: Equatable {
    static let limit = 12_000
    let text: String, selection: NSRange

    init?(_ text: String, selection: NSRange) {
        let native = text as NSString, length = native.length
        func boundary(_ index: Int) -> Bool { index == length || !(0xDC00...0xDFFF).contains(native.character(at: index)) }
        guard length <= Self.limit, selection.location >= 0, selection.length >= 0,
              selection.location <= length, selection.length <= length - selection.location,
              boundary(selection.location), boundary(selection.location + selection.length) else { return nil }
        (self.text, self.selection) = (text, selection)
    }

    // Compare UTF-16 literally so canonically equivalent edits also invalidate the observation.
    static func == (a: Self, b: Self) -> Bool { a.selection == b.selection && a.text.utf16.elementsEqual(b.text.utf16) }

    func replacing(with replacement: String) throws -> String {
        guard text.utf16.count - selection.length + replacement.utf16.count <= Self.limit else { throw Refused("The edited document would exceed 12,000 UTF-16 units.") }
        return (text as NSString).replacingCharacters(in: selection, with: replacement)
    }
}

protocol HostSurface {
    var localName: String { get }
    func current() -> Bool
    func read() -> HostDocument?
    func replaceSelection(_ text: String) -> Bool
}

/// All reads and writes run on one serial queue. The bar and the connection can revoke
/// a session on the main thread, including while the app is answering AX reads.
final class HostSession {
    let id = UUID(), owner: UUID, surface: HostSurface
    var code: String { String(id.uuidString.prefix(8)) }
    private let clock: () -> Double, expires: Double, permitted: () -> Bool
    private let lock = NSLock()
    private var approved = false, revoked = false
    private var target: UUID?, expected: HostDocument?

    init(owner: UUID, surface: HostSurface, permitted: @escaping () -> Bool, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        (self.owner, self.surface, self.permitted, self.clock) = (owner, surface, permitted, clock)
        expires = clock() + 600
    }

    var expired: Bool { clock() >= expires }
    var ended: Bool { expired || lock.withLock { revoked } }
    @discardableResult func approve() -> Bool {
        guard permitted(), !expired, surface.current() else { return false }
        return lock.withLock {
            guard !revoked else { return false }
            approved = true
            return true
        }
    }
    func revoke() { lock.withLock { revoked = true } }

    private func check() throws {
        guard permitted(), !expired, lock.withLock({ approved && !revoked }) else { throw Refused("The host session has no current local approval.") }
        guard surface.current() else {
            revoke()
            throw Refused("The approved window changed or is unavailable. Start a new session.")
        }
        guard permitted(), !ended else { throw Refused("The host session ended.") }
    }

    private func document() throws -> HostDocument {
        try check()
        guard let current = surface.read() else {
            revoke()
            throw Refused("The editor must expose complete text and selection within 12,000 UTF-16 units. Start a new session.")
        }
        if let expected, current != expected {
            revoke()
            throw Refused("The document or selection changed outside the session. Start a new session.")
        }
        return current
    }

    func run(_ command: HostCommand, from client: UUID) throws -> String {
        guard client == owner else { throw Refused("There is no host session of yours.") }
        switch command {
        case .observe(let session) where session == id:
            target = nil
            let current = try document(), token = UUID()
            try check()
            (expected, target) = (current, token)
            let item: [String: Any] = ["role": "document", "text": current.text, "selectionUTF16": [current.selection.location, current.selection.length],
                                       "target": token.uuidString, "actions": [HostCommand.replaceSelection]]
            let data = try JSONSerialization.data(withJSONObject: ["items": [item]], options: [.sortedKeys])
            return String(decoding: data, as: UTF8.self)
        case .act(let session, let supplied, let text) where session == id:
            let previous = target
            target = nil  // one edit per observation, including failed edits
            guard supplied == previous else { throw Refused("This target is stale. Observe again.") }
            let before = try document(), wanted = try before.replacing(with: text)
            // Linearize the native write with a stop or disconnect.
            let sent = try lock.withLock {
                guard approved, !revoked, permitted(), !expired else { throw Refused("The session ended.") }
                return surface.replaceSelection(text)
            }
            guard let after = surface.read(), after.text.utf16.elementsEqual(wanted.utf16) else {
                revoke()
                throw Refused("The edit could not be verified. It may have applied. Check the document before retrying.")
            }
            expected = after
            do { try check() } catch { throw Refused("The session or window changed after the edit. Check the document before retrying.") }
            guard sent || !wanted.utf16.elementsEqual(before.text.utf16) else { throw Refused("The editor did not accept the edit.") }
            return "Verified the edited text in the approved document."
        default: throw Refused("There is no host session of yours.")
        }
    }
}
