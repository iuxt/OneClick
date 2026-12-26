import AppKit
import SwiftUI
import Testing
@testable import Cat

@MainActor
struct ArchiveOutlineInteractionTests {
    @Test func nativeTreeExpandsSelectsPreviewsAndSortsWithoutChangingSelection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cat-outline-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("temp/data/certs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = "{\n  \"server\": \"https://example.com\",\n  \"tls\": {\n    \"server_name\": \"example.com\"\n  }\n}\n"
        try Data(contents.utf8).write(to: root.appendingPathComponent("temp/data/config.json"))
        try Data("#!/bin/sh\necho hello\n".utf8).write(to: root.appendingPathComponent("temp/run.sh"))
        let archive = try await ArchiveService.perform(ArchiveRequest(operation: .zip, urls: [root.appendingPathComponent("temp")]))
        let model = ArchiveBrowserModel(url: archive)
        defer { model.close() }
        let controller = NSHostingController(rootView: ArchiveBrowserView(model: model, close: {}))
        let host = controller.view
        let window = NSWindow(contentRect: NSRect(x: -8000, y: -5000, width: 1280, height: 780),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1280, height: 780))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentViewController = nil }
        try await waitUntil(host) { !model.loading && !model.entries.isEmpty && Self.outline(in: host) != nil }
        let toolbar = try #require(window.toolbar)
        let labels = toolbar.items.map(\.label)
        #expect(labels.contains(AppLocalization.localized("Refresh")))
        #expect(labels.contains(AppLocalization.localized("Verify Archive")))
        #expect(labels.contains(AppLocalization.localized("Extract Selected…")))
        #expect(window.title == archive.lastPathComponent)
        let outline = try #require(Self.outline(in: host))
        let rootItem = try #require(outline.item(atRow: 0))
        #expect(outline.isItemExpanded(rootItem))
        let folder = try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ArchiveOutlineView.Node }
            .first { $0.entry.normalizedPath == "temp/data" })
        outline.expandItem(folder)
        let config = try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? ArchiveOutlineView.Node }
            .first { $0.entry.name == "config.json" })
        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: config)), byExtendingSelection: false)
        try await waitUntil(host) { model.previewText == contents }
        #expect(model.selection == config.entry.id)
        #expect(model.fileCount == 2)
        #expect(model.folderCount == 3)
        let previousTree = model.outline.id
        outline.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
        try await waitUntil(host) { model.outline.id != previousTree && outline.selectedRow >= 0 }
        #expect(model.selection == config.entry.id)
        #expect((outline.item(atRow: outline.selectedRow) as? ArchiveOutlineView.Node)?.entry.id == config.entry.id)
        #expect(outline.isItemExpanded(folder))
        let scroll = try #require(outline.enclosingScrollView)
        #expect(outline.tableColumns.filter { !$0.isHidden }.map(\.identifier.rawValue) == ["name", "size", "modified", "kind"])
        #expect(outline.rect(ofColumn: 3).maxX <= scroll.contentSize.width + 1)
        window.setContentSize(NSSize(width: 1060, height: 500))
        try await waitUntil(host) {
            scroll.frame.width < 600
                && outline.rect(ofColumn: 3).maxX <= scroll.contentSize.width + 1
        }

        let indices = IndexSet([outline.row(forItem: config), outline.row(forItem: folder)])
        outline.selectRowIndexes(indices, byExtendingSelection: false)
        try await waitUntil(host) { model.selectedIDs.count == 2 && model.previewURL == nil }
        #expect(outline.selectedRowIndexes == indices)
        model.filter = .files
        try await waitUntil(host) { model.outline.children.isEmpty && model.outline.roots.count == 2 && model.previewText == contents }
        #expect(model.outline.roots.allSatisfy { !$0.isDirectory })
        model.filter = .all
        try await waitUntil(host) { !model.outline.children.isEmpty && outline.row(forItem: config) >= 0 }
        #expect(model.selection == config.entry.id)
        window.makeFirstResponder(outline)
        let find = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        window.sendEvent(find)
        try await waitUntil(host) { window.firstResponder is NSTextView }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.insertText("config", replacementRange: editor.selectedRange())
        try await waitUntil(host) { model.search == "config" }
        try await waitUntil(host) { model.outline.roots.map(\.name) == ["config.json"] }
        #expect(model.previewText == contents)
    }

    @Test func verificationToastPreservesOutlineLayoutAndDismisses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cat-verification-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.txt")
        try Data("Archive contents".utf8).write(to: file)
        let archive = try await ArchiveService.perform(ArchiveRequest(operation: .zip, urls: [file]))
        let model = ArchiveBrowserModel(url: archive)
        defer { model.close() }
        let host = NSHostingView(rootView: ArchiveBrowserView(model: model, close: {}))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        model.load()
        try await waitUntil(host) { !model.loading && Self.outline(in: host) != nil }
        let scroll = try #require(Self.outline(in: host)?.enclosingScrollView)
        let originalFrame = scroll.convert(scroll.bounds, to: host)

        model.verify()
        try await waitUntil(host) { model.verificationPassed && !model.verifying }
        #expect(scroll.convert(scroll.bounds, to: host) == originalFrame)
        try await waitUntil(host) { !model.verificationPassed }
        #expect(scroll.convert(scroll.bounds, to: host) == originalFrame)
    }

    private static func outline(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        for child in view.subviews {
            if let outline = outline(in: child) { return outline }
        }
        return nil
    }

    private func waitUntil(_ host: NSView, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        host.layoutSubtreeIfNeeded()
    }
}
