import AppKit
import SwiftUI

typealias ArchiveExtraction = @MainActor (URL, String?) async throws -> URL

@MainActor
final class ArchiveBrowserPresenter {
    private let extractArchive: ArchiveExtraction

    init(extractArchive: @escaping ArchiveExtraction) {
        self.extractArchive = extractArchive
    }

    private var windows: [URL: ArchiveBrowserWindowController] = [:]

    func open(_ url: URL) {
        let key = url.standardizedFileURL
        let controller: ArchiveBrowserWindowController
        if let existing = windows[key] { controller = existing }
        else {
            controller = ArchiveBrowserWindowController(url: url, extractArchive: extractArchive) { [weak self] in self?.windows[key] = nil }
            windows[key] = controller
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class ArchiveBrowserWindowController: NSWindowController, NSWindowDelegate {
    private let model: ArchiveBrowserModel
    private let onClose: () -> Void

    init(url: URL, extractArchive: @escaping ArchiveExtraction, onClose: @escaping () -> Void) {
        model = ArchiveBrowserModel(url: url, extractArchive: extractArchive)
        self.onClose = onClose
        let window = NSWindow()
        window.contentViewController = NSHostingController(rootView: ArchiveBrowserView(model: model) { [weak window] in
            window?.performClose(nil)
        })
        window.title = url.lastPathComponent
        window.representedURL = url
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.applyCatChrome()
        window.setContentSize(NSSize(width: 1280, height: 780))
        window.contentMinSize = NSSize(width: 1060, height: 500)
        window.center()
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) { model.close(); onClose() }
}
