import AppKit
import Combine
import SwiftUI

@MainActor
protocol ArchivePresenting: AnyObject {
    func show(requests: [ArchiveRequest])
}

@MainActor
final class ArchiveWindowPresenter: ArchivePresenting {
    private var windows: [UUID: ArchiveWindowController] = [:]

    func show(requests: [ArchiveRequest]) {
        guard !requests.isEmpty else { return }
        let id = UUID()
        let controller = ArchiveWindowController(requests: requests) { [weak self] in self?.windows[id] = nil }
        windows[id] = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class ArchiveWindowController: NSWindowController, NSWindowDelegate {
    private let model: ArchiveViewModel
    private let onClose: () -> Void
    private var sizing: AnyCancellable?
    private var automaticCloseScheduled = false

    init(requests: [ArchiveRequest], onClose: @escaping () -> Void) {
        model = ArchiveViewModel(requests: requests)
        self.onClose = onClose
        let window = NSWindow()
        let sizesToContent = model.rows.contains { $0.needsConfiguration }
        let minimumWidth: CGFloat = sizesToContent ? 400 : 500
        window.title = AppLocalization.localized("Archives")
        window.styleMask = sizesToContent
            ? [.titled, .closable, .miniaturizable]
            : [.titled, .closable, .miniaturizable, .resizable]
        let screenHeight = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let titlebarHeight = window.frameRect(forContentRect: .zero).height
        window.contentViewController = NSHostingController(rootView: ArchiveView(
            model: model,
            maximumContentHeight: max(280, screenHeight - titlebarHeight),
            contentHeightChanged: { [weak window, weak model = model] height in
                guard let window, let model, !model.isRunning,
                      model.pendingRow?.needsConfiguration == true else { return }
                Self.setContentHeight(height, for: window)
            },
            close: { [weak window] in window?.performClose(nil) },
            minimumContentWidth: minimumWidth
        ))
        window.setContentSize(NSSize(width: sizesToContent ? minimumWidth : 520, height: model.preferredWindowHeight))
        window.contentMinSize = NSSize(width: minimumWidth, height: 280)
        window.center()
        super.init(window: window)
        window.delegate = self
        sizing = model.$rows.combineLatest(model.$isRunning)
            .sink { [weak self, weak window] values in
                guard let self, let window else { return }
                let (rows, running) = values
                // Close successful operations directly from the same state
                // transition. Restoring the result height first briefly shows
                // a huge 100% progress view, while relying on a later SwiftUI
                // update can leave the compact window stuck onscreen.
                if ArchiveViewModel.shouldCloseAutomatically(rows: rows, isRunning: running) {
                    guard !self.automaticCloseScheduled else { return }
                    self.automaticCloseScheduled = true
                    DispatchQueue.main.async { [weak window] in window?.performClose(nil) }
                    return
                }
                let height = ArchiveViewModel.windowHeight(rows: rows, isRunning: running)
                let operation = rows.first(where: { $0.isRunning })?.request.operation ?? rows.first?.request.operation
                window.title = running
                    ? AppLocalization.localized(operation?.isExtraction == true ? "Extracting…" : "Processing archive…")
                    : AppLocalization.localized("Archives")
                window.contentMinSize = NSSize(width: minimumWidth, height: running ? height : 280)
                window.contentMaxSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: running ? height : CGFloat.greatestFiniteMagnitude
                )
                // The configuration view measures its actual content, including
                // options and validation messages that do not change the rows.
                guard running || !rows.contains(where: { $0.needsConfiguration }) else { return }
                // The form disappears in the same update that progress appears.
                // Animating that large height change exposes an empty intermediate
                // frame, which reads as a flash when the user clicks Compress.
                Self.setContentHeight(height, for: window, animate: window.isVisible && !running)
            }
    }

    required init?(coder: NSCoder) { nil }

    private static func setContentHeight(_ height: CGFloat, for window: NSWindow, animate: Bool = false) {
        let size = NSSize(width: window.contentLayoutRect.width, height: ceil(height))
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        guard abs(frame.height - window.frame.height) > 0.5 else { return }
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        if let screen = window.screen, frame.minY < screen.visibleFrame.minY {
            frame.origin.y = screen.visibleFrame.minY
        }
        window.setFrame(frame, display: true, animate: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func windowWillClose(_ notification: Notification) {
        // Cancellation publishes row changes synchronously. Stop sizing and
        // hide the window before those changes replace the form/progress UI.
        sizing?.cancel()
        sizing = nil
        window?.orderOut(nil)
        model.cancel()
        onClose()
    }
}
