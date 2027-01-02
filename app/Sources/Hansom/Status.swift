import Foundation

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

    /// Waiting for the model is distinct from carrying out a step in an app.
    static func isWait(_ doing: String) -> Bool { ["Starting", "Thinking"].contains(doing) }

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
