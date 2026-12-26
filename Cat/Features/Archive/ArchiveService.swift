import Foundation
import Darwin

/// System bsdtar handles TAR compression and extraction; the bundled
/// 7-Zip helper handles ZIP/7Z creation and ZIP/7Z/RAR extraction. Neither is
/// invoked through a shell. Passwords travel only through a private stdin pipe.
/// Work is staged in a private sibling directory; only successful output is
/// published. Originals and existing destinations are never overwritten.
nonisolated enum ArchiveService {
    @concurrent
    static func perform(_ request: ArchiveRequest, password: String? = nil,
                        settings: ArchiveCompressionSettings = ArchiveCompressionSettings(),
                        progress: ArchiveProgress = ArchiveProgress()) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let (first, parent) = try validate(request, password: password)
            var settings = settings
            if let exclude = request.excludeMacResourceFiles { settings.excludeMacResourceFiles = exclude }
            let fm = FileManager.default

            var deletionError: Error?
            let sourceSnapshot: ArchiveSourceSnapshot?
            if request.operation == .extractAndDelete {
                do {
                    let sources = try await ArchiveBrowserService.sourceVolumes(first, password: password)
                    sourceSnapshot = try ArchiveSourceSnapshot(sources)
                } catch ArchiveSourceSnapshot.Failure.ambiguousVolumes {
                    // Still extract and publish the output, but keep the entire set.
                    sourceSnapshot = nil
                    deletionError = ArchiveSourceSnapshot.Failure.ambiguousVolumes
                }
            } else if request.deletesSourcesAfterSuccess {
                sourceSnapshot = try ArchiveSourceSnapshot(request.urls)
            } else {
                sourceSnapshot = nil
            }

            if !request.operation.isExtraction && request.operation == .tarGzip {
                // bsdtar has no native byte percentage, so it still needs size
                // metadata. 7-Zip already scans ZIP/7Z inputs and reports an
                // aggregate percentage; enumerating those trees here would read
                // all metadata twice before useful compression work begins.
                progress.configure(entries: try compressionEntries(request.urls, settings: settings))
            }
            try Task.checkCancellation()
            let staging = parent.appendingPathComponent(".cat-archive-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            if request.operation.isDiskImage {
                return try createDiskImage(request, settings: settings, password: password, staging: staging,
                                           sourceSnapshot: sourceSnapshot, progress: progress)
            }

            let (result, name, ext) = try execute(request, first: first, parent: parent, staging: staging,
                                                  settings: settings, password: password, progress: progress)
            try Task.checkCancellation()
            if !request.operation.isExtraction && (request.verifyAfterCompression || request.deletesSourcesAfterSuccess) {
                let archive = request.volumeSize == nil ? result : result.appendingPathExtension("001")
                try verifyArchive(at: archive, operation: request.operation, password: password, progress: progress)
                try Task.checkCancellation()
            }
            if let sourceSnapshot {
                do {
                    if request.operation.isExtraction {
                        let entries = try await ArchiveBrowserService.list(first, password: password)
                        try ArchiveSourceSnapshot.requireExtractedCoverage(of: entries, in: result)
                    } else {
                        let archive = request.volumeSize == nil ? result : result.appendingPathExtension("001")
                        let entries = try await ArchiveBrowserService.list(archive, password: password)
                        try sourceSnapshot.requireCoverage(in: entries, relativeTo: parent)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Publish what the tool produced and keep every original if
                    // coverage could not be established.
                    deletionError = error
                }
            }
            let published = try publish(request, result: result, name: name, extension: ext,
                                        in: parent, password: password, progress: progress)
            progress.complete()
            if request.operation == .extractAndDelete || request.deletesSourcesAfterSuccess {
                do {
                    try Task.checkCancellation()
                    if let deletionError { throw deletionError }
                    try sourceSnapshot?.removeUnchanged()
                } catch is CancellationError {
                    // Published output remains available; cancellation preserves
                    // every source not already removed.
                    return published
                } catch {
                    throw ArchiveError.sourceDeletionFailed(output: published, detail: error.localizedDescription)
                }
            }
            return published
        } onCancel: {
            progress.cancel()
        }
    }
}
