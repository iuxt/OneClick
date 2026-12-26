import AppKit
import Combine
import SwiftUI

@MainActor
final class ArchiveViewModel: ObservableObject {
    struct Row: Identifiable {
        let id: Int
        var request: ArchiveRequest
        var output: URL?
        var error: String?
        var isRunning = false
        var needsPassword = false
        var needsConfiguration = false
    }

    @Published private(set) var rows: [Row]
    private var pendingRowIndex: Int?
    var pendingRow: Row? { pendingRowIndex.map { rows[$0] } }

    /// Progress invalidates only the activity view, not the entire batch list.
    final class Activity: ObservableObject {
        struct State: Equatable {
            var progress = ArchiveProgress.Snapshot()
            var overallFraction: Double?
        }
        @Published private(set) var state = State()
        var isVerifying: Bool { state.progress.isVerifying }

        func update(_ snapshot: ArchiveProgress.Snapshot, completedCount: Int = 0, totalCount: Int = 1,
                    includesVerification: Bool = false) {
            let fraction = includesVerification && snapshot.isVerifying
                ? 0.9 + (snapshot.fraction ?? 0) * 0.1
                : snapshot.fraction.map { includesVerification ? $0 * 0.9 : $0 }
            let overall = fraction.map { (Double(completedCount) + $0) / Double(max(1, totalCount)) }
                ?? (completedCount > 0 ? Double(completedCount) / Double(max(1, totalCount)) : nil)
            let updated = State(progress: snapshot, overallFraction: overall)
            if state != updated { state = updated }
        }

        func update(_ snapshots: [ArchiveProgress.Snapshot], completedCount: Int, totalCount: Int) {
            let known = snapshots.contains { $0.fraction != nil }
            let sum = snapshots.reduce(0) { $0 + ($1.fraction ?? 0) }
            let overall = known || completedCount > 0
                ? (Double(completedCount) + sum) / Double(max(1, totalCount)) : nil
            let updated = State(progress: .init(fraction: known ? sum / Double(max(1, snapshots.count)) : nil),
                                overallFraction: overall)
            if state != updated { state = updated }
        }
    }
    let activity = Activity()
    var isVerifying: Bool { activity.isVerifying }
    @Published private(set) var isRunning = false
    private var task: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var activeProgress: [Int: ArchiveProgress] = [:]
    private var hasStarted = false
    private let compressionSettings: ArchiveCompressionSettings
    private let performArchive: @Sendable (ArchiveRequest, String?, ArchiveCompressionSettings, ArchiveProgress) async throws -> URL

    var preferredWindowHeight: CGFloat { Self.windowHeight(rows: rows, isRunning: isRunning) }

    static func windowHeight(rows: [Row], isRunning: Bool) -> CGFloat {
        if isRunning || shouldCloseAutomatically(rows: rows, isRunning: isRunning) { return 80 }
        if rows.contains(where: { $0.needsConfiguration }) { return 500 }
        if !isRunning, rows.contains(where: { $0.needsPassword }) { return 360 }
        return 340 + CGFloat(min(3, max(0, rows.count - 1))) * 72
    }

    var shouldCloseAutomatically: Bool {
        Self.shouldCloseAutomatically(rows: rows, isRunning: isRunning)
    }

    static func shouldCloseAutomatically(rows: [Row], isRunning: Bool) -> Bool {
        !isRunning && !rows.isEmpty && rows.allSatisfy {
            $0.output != nil && $0.error == nil && !$0.isRunning && !$0.needsPassword && !$0.needsConfiguration
        }
    }

    init(requests: [ArchiveRequest], compressionSettings: ArchiveCompressionSettings = .load(from: .group),
         performArchive: @escaping @Sendable (ArchiveRequest, String?, ArchiveCompressionSettings, ArchiveProgress) async throws -> URL = {
             try await ArchiveService.perform($0, password: $1, settings: $2, progress: $3)
         }) {
        self.compressionSettings = compressionSettings
        self.performArchive = performArchive
        rows = requests.enumerated().map {
            Row(id: $0.offset, request: $0.element, error: $0.element.error,
                needsPassword: $0.element.operation.isEncryptedCompression && $0.element.error == nil,
                needsConfiguration: $0.element.operation == .compress && $0.element.error == nil)
        }
        pendingRowIndex = rows.firstIndex { $0.needsConfiguration || $0.needsPassword }
    }

    private func refreshPendingRow() {
        pendingRowIndex = rows.firstIndex { $0.needsConfiguration || $0.needsPassword }
    }

    func start() {
        guard !hasStarted, !rows.isEmpty else { return }
        hasStarted = true
        run(indices: rows.indices.filter { !rows[$0].needsPassword && !rows[$0].needsConfiguration && rows[$0].error == nil })
    }

    func submitCompression(for index: Int, format: ArchiveCompressionFormat,
                           level: ArchiveCompressionLevel, password: String?,
                           volumeSize: UInt64? = nil, solid: Bool? = nil, verifyAfterCompression: Bool = false,
                           excludeMacResourceFiles: Bool? = nil, deletesSourcesAfterSuccess: Bool = false,
                           separately: Bool = false, zipUsesAES256: Bool = true, encryptFileNames: Bool = true,
                           windowsSelfExtracting: Bool = false, diskImageFormat: ArchiveDiskImageFormat = .lzfse,
                           volumeName: String = "") {
        guard !isRunning, rows.indices.contains(index), rows[index].needsConfiguration else { return }
        // Never silently discard a requested password for an unsupported format.
        guard format.supportsPassword || password == nil else {
            rows[index].error = ArchiveError.encryptionNotSupported.localizedDescription
            return
        }
        if let volumeSize, volumeSize == 0 || volumeSize > Int64.max {
            rows[index].error = ArchiveError.invalidVolumeSize.localizedDescription
            return
        }
        guard format.supportsVolumes || volumeSize == nil else {
            rows[index].error = ArchiveError.splittingNotSupported.localizedDescription
            return
        }
        guard format == .sevenZip || solid == nil else {
            rows[index].error = ArchiveError.solidNotSupported.localizedDescription
            return
        }
        guard !windowsSelfExtracting || (format == .sevenZip && volumeSize == nil) else {
            rows[index].error = AppLocalization.localized("Windows self-extracting archives require 7Z without split volumes.")
            return
        }
        let original = rows[index].request
        let groups = separately ? original.urls.map { [$0] } : [original.urls]
        let requests = groups.map { urls in
            ArchiveRequest(operation: format.operation(encrypted: password != nil), urls: urls,
                           compressionLevel: level, volumeSize: volumeSize, solid: solid,
                           verifyAfterCompression: verifyAfterCompression,
                           deletesSourcesAfterSuccess: deletesSourcesAfterSuccess || original.deletesSourcesAfterSuccess,
                           excludeMacResourceFiles: format == .dmg ? nil : excludeMacResourceFiles,
                           zipUsesAES256: zipUsesAES256, encryptFileNames: encryptFileNames,
                           windowsSelfExtracting: windowsSelfExtracting, diskImageFormat: diskImageFormat,
                           volumeName: volumeName)
        }
        guard let request = requests.first else { return }
        let newIndices = Array(rows.count..<(rows.count + requests.count - 1))
        run(indices: [index] + newIndices, password: password) {
            // Enter the running state before removing the form. Window sizing
            // then observes one direct configuration-to-progress transition
            // instead of briefly expanding the intermediate result layout.
            self.rows[index].request = request
            self.rows[index].error = nil
            self.rows[index].needsConfiguration = false
            for (id, request) in zip(newIndices, requests.dropFirst()) {
                self.rows.append(Row(id: id, request: request))
            }
            self.refreshPendingRow()
        }
    }

    func submitPassword(for index: Int, password: String) {
        guard !isRunning, rows.indices.contains(index), rows[index].needsPassword else { return }
        run(indices: [index], password: password) {
            self.rows[index].error = nil
            self.rows[index].needsPassword = false
            self.refreshPendingRow()
        }
    }

    private func run(indices: [Int], password: String? = nil, prepare: () -> Void = {}) {
        guard !indices.isEmpty, !isRunning else { return }
        isRunning = true
        prepare()
        task = Task { [weak self] in
            guard let self else { return }
            self.polling = Task { [weak self] in
                while !Task.isCancelled {
                    self?.updateActivity()
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { break }
                }
            }
            // Parallelize only ordinary extraction. Compression already uses
            // multiple CPUs, and deletion jobs must retain their ordered safety
            // checks (including when the same source is selected twice).
            let limit = indices.allSatisfy {
                let request = self.rows[$0].request
                return request.operation.isExtraction && request.operation != .extractAndDelete && !request.deletesSourcesAfterSuccess
            } ? 2 : 1
            await withTaskGroup(of: Void.self) { group in
                var pending = indices.makeIterator()
                for _ in 0..<min(limit, indices.count) {
                    guard !Task.isCancelled, let index = pending.next() else { break }
                    group.addTask { await self.runRow(index, password: password) }
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, let index = pending.next() else { continue }
                    group.addTask { await self.runRow(index, password: password) }
                }
            }
            self.polling?.cancel()
            self.polling = nil
            self.updateActivity()
            self.isRunning = false
            self.task = nil
        }
    }

    private func runRow(_ index: Int, password: String?) async {
        guard !Task.isCancelled else { return }
        if let error = rows[index].request.error {
            rows[index].error = error
            return
        }
        let progress = ArchiveProgress()
        activeProgress[index] = progress
        rows[index].isRunning = true
        updateActivity()
        defer {
            rows[index].isRunning = false
            activeProgress[index] = nil
            refreshPendingRow()
            updateActivity()
        }
        do {
            rows[index].output = try await performArchive(rows[index].request, password, compressionSettings, progress)
        } catch is CancellationError {
            rows[index].error = AppLocalization.localized("Cancelled")
        } catch let error as ArchiveError {
            switch error {
            case .sourceDeletionFailed(let output, _):
                rows[index].output = output
            case .passwordRequired, .incorrectPassword, .invalidPassword, .invalidZIPPassword:
                rows[index].needsPassword = true
            default: break
            }
            rows[index].error = error.localizedDescription
        } catch {
            rows[index].error = error.localizedDescription
        }
    }

    private func updateActivity() {
        let completed = rows.filter { !$0.isRunning && ($0.output != nil || ($0.error != nil && !$0.needsPassword)) }.count
        if activeProgress.count == 1, let (index, progress) = activeProgress.first {
            let request = rows[index].request
            activity.update(progress.snapshot, completedCount: completed, totalCount: rows.count,
                            includesVerification: !request.operation.isExtraction
                                && (request.verifyAfterCompression || request.deletesSourcesAfterSuccess))
        } else {
            activity.update(activeProgress.values.map(\.snapshot), completedCount: completed, totalCount: rows.count)
        }
    }

    func cancel() {
        hasStarted = true
        task?.cancel()
        for progress in activeProgress.values { progress.cancel() }
        for index in rows.indices where rows[index].output == nil && (rows[index].error == nil || rows[index].needsPassword || rows[index].needsConfiguration) {
            rows[index].error = AppLocalization.localized("Cancelled")
            rows[index].needsPassword = false
            rows[index].needsConfiguration = false
        }
        refreshPendingRow()
        // Keep isRunning until the worker exits and cleans its staging folder.
    }
}
