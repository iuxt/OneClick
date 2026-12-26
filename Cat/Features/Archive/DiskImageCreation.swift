import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func isValidVolumeName(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.contains { $0 == "/" || $0 == ":" || $0.isNewline || $0 == "\0" }
            && name != "." && name != ".."
    }

    private final class ImageCopyFilter: NSObject, FileManagerDelegate {
        let patterns: [String]
        let root: URL

        init(patterns: [String], root: URL) {
            self.patterns = patterns
            self.root = root
        }

        func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
            let path = dstURL.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            return !ArchiveService.excluded(patterns, path: path, name: srcURL.lastPathComponent)
        }
    }

    static func createDiskImage(_ request: ArchiveRequest, settings: ArchiveCompressionSettings,
                                       password: String?, staging: URL,
                                       sourceSnapshot: ArchiveSourceSnapshot?, progress: ArchiveProgress) throws -> URL {
        let fm = FileManager.default
        guard isValidVolumeName(request.volumeName), let first = request.urls.first else {
            throw ArchiveError.failed(AppLocalization.localized("Enter a volume name without slashes, colons or line breaks (up to 255 UTF-8 bytes)."))
        }
        let parent = first.deletingLastPathComponent()
        let payload = staging.appendingPathComponent("contents", isDirectory: true)
        try fm.createDirectory(at: payload, withIntermediateDirectories: false)
        // Use a private manager so concurrent image jobs cannot share filters.
        let copier = FileManager()
        let filter = ImageCopyFilter(patterns: settings.exclusionPatterns, root: payload)
        try withExtendedLifetime(filter) {
            if !filter.patterns.isEmpty { copier.delegate = filter }
            for source in request.urls {
                try Task.checkCancellation()
                try copier.copyItem(at: source, to: payload.appendingPathComponent(source.lastPathComponent))
            }
        }
        let result = staging.appendingPathComponent("archive.dmg")
        let name = request.urls.count == 1 ? first.lastPathComponent : AppLocalization.localized("Archive")
        let defaultName = String(name.prefix(60))
        let volumeName = request.volumeName.isEmpty
            ? (isValidVolumeName(defaultName) ? defaultName : AppLocalization.localized("Archive"))
            : request.volumeName
        let format = request.compressionLevel == .store ? ArchiveDiskImageFormat.readOnly : request.diskImageFormat
        var arguments = ["create", "-srcfolder", payload.path, "-volname", volumeName,
                         "-fs", "HFS+", "-format", format.rawValue, "-puppetstrings"]
        if format == .zlib {
            arguments += ["-imagekey", "zlib-level=\(request.compressionLevel?.rawValue ?? 5)"]
        }
        if password != nil { arguments += ["-encryption", "AES-256", "-stdinpass"] }
        arguments.append(result.path)
        try run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: arguments,
                directory: parent, password: password, progress: progress, passwordTerminator: "\0")
        if request.verifyAfterCompression || request.deletesSourcesAfterSuccess {
            try verifyArchive(at: result, operation: request.operation, password: password, progress: progress)
        }
        var deletionError: Error?
        if let sourceSnapshot {
            // Read the actual image before authorizing deletion of any original.
            let mount = staging.appendingPathComponent("mounted", isDirectory: true)
            try fm.createDirectory(at: mount, withIntermediateDirectories: false)
            var needsDetach = true
            defer {
                // Use a separate progress object so cancellation cannot prevent unmounting.
                if needsDetach {
                    try? run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                             arguments: ["detach", "-force", mount.path], directory: parent,
                             password: nil, progress: ArchiveProgress())
                }
            }
            do {
                var attach = ["attach", result.path, "-readonly", "-nobrowse", "-mountpoint", mount.path]
                if password != nil { attach.append("-stdinpass") }
                try run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: attach,
                        directory: parent, password: password, progress: progress, passwordTerminator: "\0")
                let sources = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
                try sourceSnapshot.requireCoverage(in: compressionEntries(sources, settings: .init()), relativeTo: parent)
                try run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                        arguments: ["detach", mount.path], directory: parent, password: nil, progress: ArchiveProgress())
                needsDetach = false
            } catch is CancellationError { throw CancellationError() }
            catch { deletionError = error }
        }
        var published: URL?
        for index in 0...10_000 {
            try Task.checkCancellation()
            let suffix = index == 0 ? "" : " (\(index + 1))"
            let destination = parent.appendingPathComponent(name + suffix + ".dmg")
            do {
                try moveExclusively(from: result, to: destination)
                published = destination
                break
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        guard let published else { throw CocoaError(.fileWriteFileExists) }
        if request.deletesSourcesAfterSuccess {
            do {
                try Task.checkCancellation()
                if let deletionError { throw deletionError }
                try sourceSnapshot?.removeUnchanged()
            } catch is CancellationError { return published }
            catch { throw ArchiveError.sourceDeletionFailed(output: published, detail: error.localizedDescription) }
        }
        progress.complete()
        return published
    }
}
