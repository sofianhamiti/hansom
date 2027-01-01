import Foundation

/// What is said with the talk key held during a task changes that task by itself
/// once the key is let go, after a moment to read it. Anything else the user does
/// in that moment leaves the words in the field, and the task paused.
struct Redirect: Equatable {
    /// Seconds to read it. A Return out of habit still comes to the bar then, and not to the app under it.
    static let moment = 2

    /// The task it is for, by when the one before it ended.
    let task: Double
    /// All that it may send, once it was heard, and the seconds left.
    var words: String?, left: Int?
    /// The pointer is on the bar: the seconds do not count.
    var rests = false

    /// Still that task, still paused, and nothing else in the field.
    func fits(_ worker: Worker, _ text: String) -> Bool {
        guard case .paused = worker.phase else { return false }
        return worker.known && worker.endedAt == task && words == text
    }

    /// A noise is no change, and who says only "stop" wants no more steps: both wait for the user.
    static func counts(_ words: String) -> Bool {
        let plain = words.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.joined(separator: " ")
        return !plain.isEmpty && !["stop", "stop it", "stop that", "cancel", "cancel that", "wait", "never mind", "nevermind"].contains(plain)
    }
}

/// What the bar says about the task: only what the worker is known to do.
enum Status {
    /// `waited`: seconds since the worker said so.
    static func working(_ doing: String, waited: Double, changing: Bool) -> String {
        switch doing {
        case "Starting" where changing: "Changing the task"
        case "Thinking" where waited >= 10: "Waiting for the AI"
        default: doing
        }
    }

    /// Nothing is under way in an app, so there is time to read how to change the task.
    static func isWait(_ doing: String) -> Bool { ["Starting", "Thinking"].contains(doing) }

    /// Before a correction is sent.
    static func sends(_ left: Int, rests: Bool) -> String { (rests ? "Waits while the pointer is here." : "Changes the task in \(left) s.") + " Type to edit." }

    /// The step it was at. Whether that still worked, nobody knows.
    static func paused(_ doing: String) -> String {
        guard !doing.isEmpty, !isWait(doing), !["Continuing", "Waiting for your Yes or No"].contains(doing) else { return "Paused" }
        return "Paused at: " + (doing.count > 40 ? doing.prefix(39) + "…" : doing)
    }
}

extension Worker {
    /// While the user still speaks: the harness runs, with the settings as they are now, and has read the sign-in
    /// or loaded a model of this Mac. No model is asked, and no app is looked at or touched.
    func prepare() {
        guard !busy, setup.settings.filledIn else { return }
        try? tellSettings()
    }
}
