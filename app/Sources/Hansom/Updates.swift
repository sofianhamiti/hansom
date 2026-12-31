import AppKit
import Sparkle

/// New versions, once a day: Sparkle looks, checks the signature and installs. A new one is a button in the bar,
/// not a window over what the user is doing. A build of one's own has no key, and only opens the download page.
final class Updates: NSObject, SPUStandardUserDriverDelegate {
    private let found: (Bool) -> Void
    private var sparkle: SPUStandardUpdaterController?

    init(found: @escaping (Bool) -> Void) {
        self.found = found
        super.init()
        guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        sparkle = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
    }

    var on: Bool? {
        get { sparkle?.updater.automaticallyChecksForUpdates }
        set { sparkle?.updater.automaticallyChecksForUpdates = newValue ?? false }
    }

    func show() {
        guard let sparkle else { 
            NSWorkspace.shared.open(URL(string: "https://github.com/sofianhamiti/hansom/releases/latest")!)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        sparkle.checkForUpdates(nil)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus now: Bool) -> Bool { false }
    func standardUserDriverWillHandleShowingUpdate(_ shows: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) { found(!shows) }
}
