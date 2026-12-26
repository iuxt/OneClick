import AppKit
import Combine
import Sparkle

/// Keep one Sparkle session alive even when the settings window closes.
@MainActor
final class UpdateManager: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    private let controller: SPUStandardUpdaterController?

    init() {
        let receipt = Bundle.main.bundleURL.appending(path: "Contents/_MASReceipt/receipt")
        if FileManager.default.fileExists(atPath: receipt.path) {
            controller = nil
            canCheckForUpdates = true
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        if let controller {
            controller.checkForUpdates(nil)
        } else if let url = URL(string: "macappstore://showUpdatesPage") {
            NSWorkspace.shared.open(url)
        }
    }
}
