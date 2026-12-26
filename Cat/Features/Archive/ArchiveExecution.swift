import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func execute(_ request: ArchiveRequest, first: URL, parent: URL, staging: URL,
                        settings: ArchiveCompressionSettings, password: String?, progress: ArchiveProgress)
        throws -> (result: URL, name: String, ext: String) {
        let fm = FileManager.default
        let result: URL
        let name: String
        let ext: String
        let arguments: [String]
        let useSevenZip: Bool
        if request.operation.isExtraction {
            result = staging.appendingPathComponent("contents", isDirectory: true)
            try fm.createDirectory(at: result, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            name = ArchiveFormat.extractionName(for: first)
            ext = ""
            useSevenZip = usesSevenZip(for: first)
            // Keep libarchive's default path traversal / symlink protection.
            // Never use -P (absolute paths) or restore privileged metadata.
            if useSevenZip {
                // No -p on extraction: 7-Zip prompts on stdin only when the
                // archive is encrypted. An empty -p would force an empty
                // password on some versions. snld0 rejects unsafe symlinks.
                arguments = ["x", "-y", "-bsp1", "-bb0", "-sccUTF-8", "-snld0", "-o" + result.path, "--", first.path]
            } else {
                arguments = ["-xvf", first.path, "-C", result.path, "--safe-writes",
                             "--no-same-owner", "--no-same-permissions", "--no-acls", "--no-xattrs", "--no-fflags"]
            }
        } else {
            useSevenZip = request.operation != .tarGzip
            result = staging.appendingPathComponent("archive." + request.operation.fileExtension)
            name = request.urls.count == 1 ? first.lastPathComponent : AppLocalization.localized("Archive")
            ext = request.windowsSelfExtracting ? ".exe" : "." + request.operation.fileExtension
            // ./ also prevents bsdtar's special @archive syntax and options
            // from interpreting filenames such as @file or -file.
            if useSevenZip {
                let isZIP = request.operation == .zip || request.operation == .encryptedZip
                let formatOptions = [isZIP ? "-tzip" : "-t7z", "-mmt=\(settings.effectiveThreadCount)"]
                let encryption = request.operation.isEncryptedCompression
                    ? (isZIP ? [request.zipUsesAES256 ? "-mem=AES256" : "-mem=ZipCrypto", "-p"]
                       : [request.encryptFileNames ? "-mhe=on" : "-mhe=off", "-p"]) : []
                let level = request.compressionLevel.map { ["-mx=\($0.rawValue)"] } ?? []
                // Selection paths are literal. Enable wildcards only for the exclusion switches.
                let exclusions = settings.exclusionPatterns.map { "-xrw!" + $0 }
                let volumes = request.volumeSize.map { ["-v\($0)b"] } ?? []
                let solid = request.solid.map { [$0 ? "-ms=on" : "-ms=off"] } ?? []
                arguments = ["a"] + formatOptions + encryption + level + exclusions + volumes + solid + ["-spd", "-snl", "-y", "-bsp1", "-bb0", "-sccUTF-8", result.path, "--"]
                    + request.urls.map { "./" + $0.lastPathComponent }
            } else {
                let exclusions = settings.exclusionPatterns.flatMap { ["--exclude", $0] }
                let metadata = settings.excludeMacResourceFiles ? ["--no-mac-metadata", "--no-xattrs"] : []
                arguments = ["-cvf", "-", "--format", "pax"] + exclusions + metadata + ["-C", parent.path, "--"]
                    + request.urls.map { "./" + $0.lastPathComponent }
            }
        }
        if request.operation == .tarGzip {
            try runTarGzip(arguments: arguments, output: result, directory: parent,
                           // Match the system gzip default for direct shortcuts.
                           level: request.compressionLevel?.rawValue ?? 6,
                           threadCount: settings.effectiveThreadCount, progress: progress)
        } else if shouldUseParallelZIP(request, settings: settings) {
            let level = request.compressionLevel?.rawValue ?? ArchiveCompressionLevel.normal.rawValue
            try runParallelZIP(arguments: ["-K", "-c", "-A", first.lastPathComponent,
                                           "-p", String(settings.parallelZIPThreadCount), "-\(level)"],
                               input: first, output: result, directory: parent, progress: progress)
        } else {
            let executable = useSevenZip ? try sevenZipURL() : URL(fileURLWithPath: "/usr/bin/tar")
            try run(executable: executable, arguments: arguments, directory: parent,
                    password: useSevenZip ? password : nil, progress: progress)
        }
        return (result, name, ext)
    }

    static func usesSevenZip(for url: URL) -> Bool {
        ["zip", "zip.001", "zipx", "7z", "7z.001", "rar", "jar", "war", "apk", "ipa", "xpi"].contains(ArchiveFormat.suffix(for: url) ?? "")
    }

    /// The caller validates the selected subtree and supplies a private directory.
    static func extractEntries(at archive: URL, paths: [String], to directory: URL, password: String?, progress: ArchiveProgress) throws {
        // Bound each argument vector even when the entire outline is selected.
        var batch: [String] = []
        var bytes = 0
        func runBatch() throws {
            try Task.checkCancellation()
            try run(executable: sevenZipURL(),
                arguments: ["x", "-y", "-spd", "-ssc", "-bsp1", "-bb0", "-sccUTF-8", "-snld0", "-o" + directory.path, "--", archive.path] + batch,
                directory: archive.deletingLastPathComponent(), password: password, progress: progress)
        }
        for path in paths {
            if bytes >= 64 * 1024 {
                try runBatch()
                batch.removeAll(keepingCapacity: true)
                bytes = 0
            }
            batch.append(path)
            bytes += path.utf8.count + 16
        }
        if !batch.isEmpty { try runBatch() }
    }

    /// pigz 2.8 writes a standard single-entry DEFLATE ZIP, but not ZIP64 or
    /// Unix mode metadata. Keep the parallel path deliberately narrow and use
    /// 7-Zip for every input whose behaviour could differ.
    static func shouldUseParallelZIP(_ request: ArchiveRequest, settings: ArchiveCompressionSettings) -> Bool {
        guard request.operation == .zip, request.urls.count == 1,
              request.compressionLevel != .store, request.volumeSize == nil,
              settings.exclusionPatterns.isEmpty, (try? pigzURL()) != nil,
              let source = request.urls.first else { return false }
        var info = stat()
        guard lstat(source.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & (S_IXUSR | S_IXGRP | S_IXOTH) == 0 else { return false }
        let size = UInt64(max(0, info.st_size))
        return size >= 8 * 1_048_576 && size < UInt64(UInt32.max) - 1_048_576
    }
}
