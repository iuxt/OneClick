import Foundation

/// All extraction paths validate a fresh listing and publish only checked, staged output.
nonisolated enum ArchiveDragExtraction {
    static func selectedEntries(_ selected: ArchiveEntry, in listed: [ArchiveEntry]) throws -> [ArchiveEntry] {
        try plan([selected], in: listed).entries
    }

    /// A selected folder covers its descendants, even in flat search results.
    static func plan(_ selection: [ArchiveEntry]?, in listed: [ArchiveEntry]) throws
        -> (roots: [ArchiveEntry], entries: [ArchiveEntry]) {
        let entries = try ArchiveBrowserModel.directoryEntries(listed)
        let byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.normalizedPath, $0) })
        let requested = selection ?? entries.filter { $0.parent.isEmpty }
        guard !requested.isEmpty || selection == nil else { throw ArchiveBrowserError.extractionUnavailable }
        let paths = Set(requested.map(\.normalizedPath))
        var roots: [ArchiveEntry] = []
        var seen = Set<String>()
        for item in requested {
            try Task.checkCancellation()
            guard let current = byPath[item.normalizedPath], current.isDirectory == item.isDirectory,
                  current.canExtract else { throw ArchiveBrowserError.extractionUnavailable }
            if seen.insert(current.normalizedPath).inserted && !hasAncestor(current, in: paths) {
                roots.append(current)
            }
        }
        let result = selection == nil ? entries : entries.filter {
            paths.contains($0.normalizedPath) || hasAncestor($0, in: paths)
        }
        var names = Set<String>()
        for entry in result {
            try Task.checkCancellation()
            guard entry.canExtract,
                  names.insert(entry.normalizedPath.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw ArchiveBrowserError.extractionUnavailable
            }
            var parent = entry.parent
            while !parent.isEmpty {
                guard let ancestor = byPath[parent], ancestor.isDirectory, ancestor.canExtract else {
                    throw ArchiveBrowserError.extractionUnavailable
                }
                parent = ancestor.parent
            }
        }
        return (roots, result)
    }

    private static func hasAncestor(_ entry: ArchiveEntry, in paths: Set<String>) -> Bool {
        var path = entry.normalizedPath
        while let slash = path.lastIndex(of: "/") {
            path.removeSubrange(slash...)
            if paths.contains(path) { return true }
        }
        return false
    }

    static func extract(_ archive: URL, entry: ArchiveEntry, to destination: URL, password: String?,
                        encoding: ArchiveNameEncoding = .automatic, progress: ArchiveProgress = ArchiveProgress()) async throws {
        _ = try await extract(archive, selection: [entry], into: destination.deletingLastPathComponent(),
                              password: password, encoding: encoding, promisedURL: destination, progress: progress)
    }

    /// A nil selection extracts the complete archive into a new folder.
    @concurrent
    static func extract(_ archive: URL, selection: [ArchiveEntry]?, into directory: URL, password: String?,
                        encoding: ArchiveNameEncoding = .automatic, promisedURL: URL? = nil,
                        progress: ArchiveProgress = ArchiveProgress()) async throws -> [URL] {
        try await withTaskCancellationHandler {
            guard directory.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
            let request = ArchiveRequest(operation: .extract, urls: [archive])
            _ = try ArchiveService.validate(request, password: password)
            let listed = try await ArchiveBrowserService.list(archive, password: password, encoding: encoding, progress: progress)
            let (roots, selected) = try plan(selection, in: listed)
            let staging = directory.appendingPathComponent(".cat-drag-\(UUID())", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            let contents = staging.appendingPathComponent("contents", isDirectory: true)
            try fm.createDirectory(at: contents, withIntermediateDirectories: false)
            if encoding == .automatic && ArchiveService.usesSevenZip(for: archive) {
                try ArchiveService.extractEntries(at: archive, paths: roots.map(\.path), to: contents,
                                                  password: password, progress: progress)
            } else {
                try SystemArchiveReader.extract(archive, entries: selected, to: contents, encoding: encoding, password: password)
            }
            try Task.checkCancellation()
            try validateOutput(contents, roots: roots, selected: selected)
            if selection == nil {
                return [try ArchiveService.publish(request, result: contents, name: ArchiveFormat.extractionName(for: archive),
                                                   extension: "", in: directory, password: password, progress: progress)]
            }
            return try roots.map { root in
                try Task.checkCancellation()
                let output = contents.appendingPathComponent(root.normalizedPath)
                if let promisedURL {
                    try ArchiveService.moveExclusively(from: output, to: promisedURL)
                    return promisedURL
                }
                return try FileActionWorker.withAvailableName(output, directory: root.isDirectory, in: directory) {
                    try ArchiveService.moveExclusively(from: output, to: $0)
                }
            }
        } onCancel: { progress.cancel() }
    }

    private static func validateOutput(_ staging: URL, roots: [ArchiveEntry], selected: [ArchiveEntry]) throws {
        let fm = FileManager.default
        // Recheck actual output before moving it outside the private directory.
        let allowed = Set(selected.map(\.normalizedPath))
        var parents = Set<String>()
        for root in roots {
            var path = root.normalizedPath
            while let slash = path.lastIndex(of: "/") {
                path.removeSubrange(slash...)
                parents.insert(path)
            }
        }
        // Relative names also avoid /var versus /private/var URL aliases.
        guard let enumerator = fm.enumerator(atPath: staging.path) else {
            throw ArchiveBrowserError.extractionUnavailable
        }
        for case let path as String in enumerator {
            try Task.checkCancellation()
            let file = staging.appendingPathComponent(path)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            let isParent = parents.contains(path)
            guard values.isSymbolicLink != true,
                  values.isRegularFile == true || values.isDirectory == true,
                  allowed.contains(path) || (isParent && values.isDirectory == true) else {
                throw ArchiveBrowserError.extractionUnavailable
            }
        }
        for item in selected {
            try Task.checkCancellation()
            let file = staging.appendingPathComponent(item.normalizedPath)
            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
            guard item.isDirectory ? values.isDirectory == true : values.isRegularFile == true && Int64(values.fileSize ?? -1) == item.size else {
                throw ArchiveBrowserError.extractionUnavailable
            }
        }
    }
}
