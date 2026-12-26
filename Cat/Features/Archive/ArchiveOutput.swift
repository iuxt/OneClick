import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func publish(_ request: ArchiveRequest, result: URL, name: String, extension ext: String,
                        in parent: URL, password: String?, progress: ArchiveProgress) throws -> URL {
        var result = result
        var name = name
        var ext = ext
        if request.windowsSelfExtracting {
            result = try makeWindowsSelfExtracting(result)
            // Test the final executable container as well as the 7Z payload.
            try verifyArchive(at: result, operation: request.operation, password: password, progress: progress)
        }
        if request.operation == .autoExtract, let item = try singleExtractedItem(in: result) {
            result = item
            if !item.hasDirectoryPath && !item.pathExtension.isEmpty {
                name = item.deletingPathExtension().lastPathComponent
                ext = "." + item.pathExtension
            } else {
                name = item.lastPathComponent
            }
        }
        // Reserve each destination with an exclusive rename. A separate
        // existence check followed by rename can overwrite a concurrent job.
        var published: URL?
        if request.volumeSize != nil {
            published = try publishVolumes(of: result, to: parent, name: name, extension: ext)
        }
        if published == nil {
            for index in 0...10_000 {
                try Task.checkCancellation()
                let suffix = index == 0 ? "" : " (\(index + 1))"
                let destination = parent.appendingPathComponent(name + suffix + ext)
                do {
                    try moveExclusively(from: result, to: destination)
                    published = destination
                    break
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
        }
        guard let published else { throw CocoaError(.fileWriteFileExists) }
        return published
    }

    private static func singleExtractedItem(in directory: URL) throws -> URL? {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)),
              items.count == 1, let item = items.first,
              let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
        if values.isRegularFile == true { return item }
        guard values.isDirectory == true else { return nil }

        var scanFailed = false
        guard let descendants = fm.enumerator(at: item, includingPropertiesForKeys: [.isSymbolicLinkKey], errorHandler: { _, _ in
            scanFailed = true
            return false
        }) else { return nil }
        for case let entry as URL in descendants {
            try Task.checkCancellation()
            guard let values = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]) else { return nil }
            if values.isSymbolicLink == true {
                guard let target = try? fm.destinationOfSymbolicLink(atPath: entry.path),
                      !target.hasPrefix("/"), !target.split(separator: "/").contains("..") else { return nil }
            }
        }
        return scanFailed ? nil : item
    }

    private static func makeWindowsSelfExtracting(_ archive: URL) throws -> URL {
        let module = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/7zip/7z.sfx")
        guard FileManager.default.fileExists(atPath: module.path) else { throw ArchiveError.toolUnavailable }
        let result = archive.deletingPathExtension().appendingPathExtension("exe")
        guard FileManager.default.createFile(atPath: result.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: result)
        defer { try? output.close() }
        for source in [module, archive] {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
            }
        }
        return result
    }

    static func moveExclusively(from source: URL, to destination: URL) throws {
        // Staging is a sibling of the destination, so this never crosses devices.
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw CocoaError(.fileWriteFileExists) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    private static func publishVolumes(of archive: URL, to parent: URL, name: String, extension ext: String) throws -> URL {
        let fm = FileManager.default
        let prefix = archive.lastPathComponent + "."
        let volumes = try fm.contentsOfDirectory(at: archive.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        guard volumes.first?.lastPathComponent == prefix + "001" else {
            throw ArchiveError.failed("No archive volumes were produced.")
        }
        for index in 0...10_000 {
            try Task.checkCancellation()
            let suffix = index == 0 ? "" : " (\(index + 1))"
            let base = name + suffix + ext
            // An existing later volume also reserves the name, even if .001
            // was removed. Never mix a new set with an older incomplete set.
            let existing = try fm.contentsOfDirectory(atPath: parent.path)
            if existing.contains(where: { entry in
                if entry.compare(base, options: .caseInsensitive) == .orderedSame { return true }
                guard entry.range(of: base + ".", options: [.anchored, .caseInsensitive]) != nil else { return false }
                let number = entry.dropFirst(base.count + 1)
                return number.count >= 3 && number.utf8.allSatisfy { (48...57).contains($0) }
            }) { continue }
            var moved: [(source: URL, destination: URL)] = []
            do {
                for volume in volumes {
                    try Task.checkCancellation()
                    let number = String(volume.lastPathComponent.dropFirst(prefix.count))
                    let destination = parent.appendingPathComponent(base + "." + number)
                    try moveExclusively(from: volume, to: destination)
                    moved.append((volume, destination))
                }
                try Task.checkCancellation()
                return moved[0].destination
            } catch {
                // Roll back only files this job moved. Returning them to staging
                // allows a collision retry; the outer defer cleans up failures.
                for item in moved.reversed() {
                    try moveExclusively(from: item.destination, to: item.source)
                }
                if let error = error as? CocoaError, error.code == .fileWriteFileExists { continue }
                throw error
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
