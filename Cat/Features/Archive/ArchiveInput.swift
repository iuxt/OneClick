import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func excluded(_ patterns: [String], path: String, name: String) -> Bool {
        patterns.contains { fnmatch($0, path, 0) == 0 || fnmatch($0, name, 0) == 0 }
    }

    static func compressionEntries(_ urls: [URL], settings: ArchiveCompressionSettings) throws -> [ArchiveEntry] {
        guard let parent = urls.first?.deletingLastPathComponent() else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let exclusions = settings.exclusionPatterns
        let prefix = parent.path == "/" ? "/" : parent.path + "/"
        var entries: [ArchiveEntry] = []
        for source in urls {
            let sourceValues = try? source.resourceValues(forKeys: keys)
            let enumerator = sourceValues?.isDirectory == true && sourceValues?.isSymbolicLink != true
                ? FileManager.default.enumerator(at: source, includingPropertiesForKeys: Array(keys)) : nil
            var next: URL? = source
            while let url = next {
                try Task.checkCancellation()
                let path = String(url.path.dropFirst(prefix.count))
                if excluded(exclusions, path: path, name: url.lastPathComponent) {
                    if url == source { break }
                    enumerator?.skipDescendants()
                } else if let values = try? url.resourceValues(forKeys: keys) {
                    entries.append(ArchiveEntry(path: path, size: Int64(values.fileSize ?? 0),
                                                isDirectory: values.isDirectory == true, isLink: values.isSymbolicLink == true))
                    // Progress metadata must remain bounded for huge trees.
                    if entries.count > 200_000 { return [] }
                }
                next = enumerator?.nextObject() as? URL
            }
        }
        return entries
    }
}
