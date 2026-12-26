import AppKit
import Combine
import SwiftUI

@MainActor
final class ArchiveBrowserModel: ObservableObject {
    let url: URL
    @Published private(set) var entries: [ArchiveEntry] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var needsPassword = false
    @Published private(set) var previewing = false
    @Published private(set) var previewURL: URL?
    @Published private(set) var previewName: String?
    @Published private(set) var previewText: String?
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var previewError: String?
    @Published private(set) var outline = ArchiveBrowserOutline()
    @Published private(set) var fileCount = 0
    @Published private(set) var folderCount = 0
    @Published private(set) var archiveSize: Int64 = 0
    @Published var filter: ArchiveEntryFilter = .all { didSet { updateVisibleEntries() } }
    @Published var folder = "" { didSet { updateVisibleEntries() } }
    @Published var search = "" { didSet { updateVisibleEntries() } }
    @Published var sortOrder = [ArchiveEntrySortComparator()] {
        didSet { if sortOrder != oldValue { updateVisibleEntries() } }
    }
    @Published var selectedIDs: [String] = []
    var selection: String? {
        get { selectedIDs.count == 1 ? selectedIDs.first : nil }
        set { selectedIDs = newValue.map { [$0] } ?? [] }
    }
    @Published private(set) var encoding: ArchiveNameEncoding = .automatic
    private var dragTasks: [UUID: Task<Void, Error>] = [:]

    private var index = ArchiveBrowserIndex()
    private var searchTask: Task<Void, Never>?
    private var password: String?
    private var task: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var previewDirectory: URL?
    private var closed = false
    @Published private(set) var extracting = false
    @Published private(set) var dragExtracting = false
    @Published private(set) var extractionError: String?
    @Published private(set) var verifying = false
    @Published private(set) var verificationPassed = false
    @Published private(set) var verificationError: String?
    private var verificationTask: Task<Void, Never>?
    private var verificationNeedsPassword = false
    private var extractionTask: Task<Void, Never>?
    private var dragExtractionTask: Task<Void, Error>?
    private let extractArchive: ArchiveExtraction

    init(url: URL, extractArchive: @escaping ArchiveExtraction) {
        self.url = url
        self.extractArchive = extractArchive
    }

    private var previewEntryID: String?
    var hasCurrentPreview: Bool {
        previewURL != nil && previewEntryID == selection && !previewing && !loading && error == nil
    }

    var isFiltering: Bool {
        filter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func resetFilters() {
        search = ""
        filter = .all
    }

    var selectedEntry: ArchiveEntry? { selection.flatMap { index.byID[$0] } }

    func changeEncoding(_ value: ArchiveNameEncoding) {
        guard !closed, !loading, !verifying, !extracting, !dragExtracting, value != encoding else { return }
        encoding = value
        selection = nil
        folder = ""
        reload()
    }

    func reload() { load(password: password) }

    private func updateVisibleEntries() {
        searchTask?.cancel()
        guard !closed else { return }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let sortOrder = self.sortOrder
        if query.isEmpty && filter == .all && ArchiveEntrySortComparator.isDefault(sortOrder) {
            outline = ArchiveBrowserOutline(roots: index.children[folder] ?? [], children: index.children)
            return
        }
        let snapshot = index
        let folder = self.folder
        let filter = self.filter
        searchTask = Task { [weak self] in
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
                let outline = try await snapshot.outline(folder: folder, query: query, filter: filter, sortOrder: sortOrder)
                try Task.checkCancellation()
                self?.outline = outline
            } catch { /* A new query or closing the window cancels stale results. */ }
        }
    }

    func load(password: String? = nil) {
        guard !closed, !verifying, !extracting, !dragExtracting else { return }
        task?.cancel()
        previewTask?.cancel()
        previewing = false
        previewError = nil
        clearPreview()
        self.password = password
        clearVerificationResult()
        clearExtractionError()
        error = nil; needsPassword = false; loading = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let listed = try await ArchiveBrowserService.list(url, password: password, encoding: encoding)
                try Task.checkCancellation()
                let built = try await ArchiveBrowserIndex.build(listed)
                try Task.checkCancellation()
                index = built
                entries = built.entries
                fileCount = built.entries.lazy.filter { !$0.isDirectory }.count
                folderCount = built.entries.count - fileCount
                archiveSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                updateVisibleEntries()
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                if let archiveError = error as? ArchiveError,
                   [.passwordRequired, .incorrectPassword, .invalidPassword].contains(archiveError) { needsPassword = true }
            }
            loading = false
            selectedIDs = error == nil ? selectedIDs.filter { index.byID[$0] != nil } : []
            if selectedEntry != nil { showPreview() }
            if error == nil, verificationNeedsPassword, password != nil { verify() }
        }
    }

    nonisolated static func directoryEntries(_ listed: [ArchiveEntry]) throws -> [ArchiveEntry] {
        var nodes: [String: ArchiveEntry] = [:]
        for entry in listed {
            try Task.checkCancellation()
            let path = entry.normalizedPath
            guard !path.isEmpty else { continue }
            if var duplicate = nodes[path] {
                // A synthetic folder can be replaced with its real metadata.
                if !duplicate.isDirectory || !entry.isDirectory { duplicate.isLink = true }
                nodes[path] = duplicate
            } else { nodes[path] = entry }
        }
        for entry in Array(nodes.values) {
            try Task.checkCancellation()
            let parts = entry.normalizedPath.components(separatedBy: "/")
            guard parts.count <= 256 else { throw ArchiveBrowserError.listingTooLarge }
            guard !parts.contains(".."), !parts.contains("") else { continue }
            var path = ""
            for part in parts.dropLast() {
                path = path.isEmpty ? part : path + "/" + part
                if nodes[path] == nil {
                    guard nodes.count < 100_000 else { throw ArchiveBrowserError.listingTooLarge }
                    nodes[path] = ArchiveEntry(path: path, size: 0, isDirectory: true)
                }
            }
        }
        return Array(nodes.values)
    }

    func showPreview() {
        guard !closed, !loading, error == nil else { return }
        previewTask?.cancel()
        previewError = nil
        guard let entry = selectedEntry, !entry.isDirectory else {
            clearPreview(); previewing = false
            return
        }
        guard entry.canPreview else {
            clearPreview(); previewing = false
            previewError = ArchiveBrowserError.entryUnavailable.localizedDescription
            return
        }
        // Keep the current content mounted until its replacement is ready.
        previewing = true
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await ArchivePreparedPreview.prepare(url, entry: entry, password: password, encoding: encoding)
                guard !Task.isCancelled else {
                    await ArchivePreparedPreview.removeDirectory(prepared.directory)
                    return
                }
                let previous = previewDirectory
                previewDirectory = prepared.directory
                previewEntryID = entry.id
                previewURL = prepared.file
                previewName = entry.name
                previewText = prepared.text
                previewImage = prepared.image.map { NSImage(cgImage: $0, size: .zero) }
                if let previous { Task { await ArchivePreparedPreview.removeDirectory(previous) } }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                clearPreview()
                previewError = error.localizedDescription
                if let archiveError = error as? ArchiveError,
                   archiveError == .passwordRequired || archiveError == .incorrectPassword { needsPassword = true }
            }
            previewing = false
        }
    }

    private func clearPreview() {
        previewEntryID = nil
        previewURL = nil; previewName = nil; previewText = nil; previewImage = nil
        if let directory = previewDirectory {
            previewDirectory = nil
            Task { await ArchivePreparedPreview.removeDirectory(directory) }
        }
    }

    func navigate(to path: String) { selection = nil; folder = path; search = ""; showPreview() }

    func extractSelected(into folder: URL) {
        let selected = selectedIDs.compactMap { index.byID[$0] }
        guard !selected.isEmpty, selected.count == selectedIDs.count else { return }
        extract(selection: selected, destination: folder, closeWindow: {})
    }

    func extract(selection: [ArchiveEntry]? = nil, destination: URL? = nil,
                 reveal: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
                 closeWindow: @escaping () -> Void) {
        guard !closed, !loading, !extracting, !verifying, !dragExtracting else { return }
        extracting = true
        extractionError = nil
        clearVerificationResult()
        extractionTask = Task {
            defer { extracting = false }
            do {
                if let selection, let destination {
                    let outputs = try await ArchiveDragExtraction.extract(url, selection: selection, into: destination,
                                                                          password: password, encoding: encoding)
                    try Task.checkCancellation()
                    reveal(outputs)
                    return
                }
                let outputs: [URL]
                if encoding == .automatic {
                    outputs = [try await extractArchive(url, password)]
                } else {
                    outputs = try await ArchiveDragExtraction.extract(url, selection: nil, into: url.deletingLastPathComponent(),
                                                                 password: password, encoding: encoding)
                }
                try Task.checkCancellation()
                reveal(outputs)
                close()
                closeWindow()
            } catch is CancellationError {
                // Closing the browser cancels extraction and its temporary output.
            } catch {
                guard !closed else { return }
                extractionError = error.localizedDescription
                if let archiveError = error as? ArchiveError,
                   [.passwordRequired, .incorrectPassword, .invalidPassword].contains(archiveError) {
                    needsPassword = true
                }
            }
        }
    }

    func verify() {
        guard !closed, !loading, !extracting, !verifying, !dragExtracting else { return }
        verifying = true
        clearVerificationResult()
        clearExtractionError()
        verificationNeedsPassword = false
        let password = self.password
        verificationTask = Task { [weak self] in
            guard let self else { return }
            defer { verifying = false }
            do {
                try await ArchiveBrowserService.verify(url, password: password)
                try Task.checkCancellation()
                if let error { verificationError = error }
                else { verificationPassed = true }
            } catch is CancellationError {
                // Closing the browser cancels the archive test process.
            } catch {
                guard !closed, !Task.isCancelled else { return }
                verificationError = error.localizedDescription
                if let archiveError = error as? ArchiveError,
                   [.passwordRequired, .incorrectPassword, .invalidPassword].contains(archiveError) {
                    needsPassword = true
                    verificationNeedsPassword = true
                }
            }
        }
    }

    func clearVerificationResult() {
        verificationPassed = false
        verificationError = nil
    }

    func clearExtractionError() { extractionError = nil }

    func clearPreviewError() { previewError = nil }

    func canDrag(_ entry: ArchiveEntry) -> Bool {
        !closed && !loading && !extracting && !verifying && !dragExtracting && entry.canExtract
    }

    func extractDraggedEntry(_ entry: ArchiveEntry, to destination: URL) async throws {
        guard !closed, !loading, !extracting, !verifying, entry.canExtract else {
            throw ArchiveBrowserError.extractionUnavailable
        }
        // Finder asks for multiple promised files concurrently. Run them in order
        // to bound memory and the number of simultaneous archive readers.
        let previous = dragExtractionTask
        if dragTasks.isEmpty { extractionError = nil }
        dragExtracting = true
        clearVerificationResult()
        let archive = url
        let password = self.password
        let encoding = self.encoding
        let id = UUID()
        let extraction = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            try await ArchiveDragExtraction.extract(archive, entry: entry, to: destination,
                                                    password: password, encoding: encoding)
        }
        dragExtractionTask = extraction
        dragTasks[id] = extraction
        defer {
            dragTasks[id] = nil
            if dragTasks.isEmpty { dragExtracting = false; dragExtractionTask = nil }
        }
        do {
            try await withTaskCancellationHandler { try await extraction.value } onCancel: { extraction.cancel() }
        } catch {
            if !closed, !(error is CancellationError) {
                extractionError = error.localizedDescription
                if let archiveError = error as? ArchiveError,
                   [.passwordRequired, .incorrectPassword, .invalidPassword].contains(archiveError) { needsPassword = true }
            }
            throw error
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        task?.cancel(); previewTask?.cancel(); searchTask?.cancel(); extractionTask?.cancel(); verificationTask?.cancel()
        for drag in dragTasks.values { drag.cancel() }
        password = nil
        if let previewDirectory { Task { await ArchivePreparedPreview.removeDirectory(previewDirectory) } }
    }
}
