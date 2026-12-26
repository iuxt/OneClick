import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func validate(_ request: ArchiveRequest, password: String?) throws -> (first: URL, parent: URL) {
        if let error = request.error { throw ArchiveError.failed(error) }
        guard request.operation != .compress else { throw ArchiveError.configurationRequired }
        if request.windowsSelfExtracting && (![.sevenZip, .encryptedSevenZip].contains(request.operation) || request.volumeSize != nil) {
            throw ArchiveError.failed(AppLocalization.localized("Windows self-extracting archives require 7Z without split volumes."))
        }
        if let volumeSize = request.volumeSize {
            guard volumeSize > 0, volumeSize <= Int64.max else { throw ArchiveError.invalidVolumeSize }
            guard [.zip, .sevenZip, .encryptedZip, .encryptedSevenZip].contains(request.operation) else {
                throw ArchiveError.splittingNotSupported
            }
        }
        if request.solid != nil && ![.sevenZip, .encryptedSevenZip].contains(request.operation) {
            throw ArchiveError.solidNotSupported
        }
        if let password {
            guard !password.isEmpty, password.utf8.count <= 1_024,
                  !password.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else {
                throw ArchiveError.invalidPassword
            }
            if request.operation == .encryptedZip && !isValidZIPPassword(password) { throw ArchiveError.invalidZIPPassword }
            guard request.operation.isExtraction || request.operation.isEncryptedCompression else {
                throw ArchiveError.encryptionNotSupported
            }
        } else if request.operation.isEncryptedCompression {
            throw ArchiveError.passwordRequired
        }
        guard let first = request.urls.first, first.isFileURL,
              request.urls.allSatisfy({ $0.standardizedFileURL.path != "/" && ![".", ".."].contains($0.lastPathComponent) }) else {
            throw ArchiveError.invalidSelection
        }
        let parent = first.deletingLastPathComponent().standardizedFileURL
        if request.operation.isExtraction {
            guard request.urls.count == 1, ArchiveFormat.suffix(for: first) != nil,
                  try first.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try first.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ArchiveError.notArchive
            }
        } else {
            guard request.urls.allSatisfy({ $0.isFileURL && $0.deletingLastPathComponent().standardizedFileURL == parent }) else {
                throw ArchiveError.invalidSelection
            }
        }
        return (first, parent)
    }

    static func isValidZIPPassword(_ password: String) -> Bool {
        !password.isEmpty && password.utf8.count <= 99 && password.utf8.allSatisfy { (0x20...0x7e).contains($0) }
    }

    /// Read and validate every compressed stream before publishing the staged archive.
    /// Split ZIP/7Z archives are tested through their first volume; 7-Zip reads the rest.
    static func verifyArchive(at archive: URL, operation: ArchiveOperation, password: String? = nil,
                              progress: ArchiveProgress = ArchiveProgress()) throws {
        do {
            try testArchive(at: archive, operation: operation, password: password, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ArchiveError.verificationFailed(error.localizedDescription)
        }
    }

    /// Test without publishing or changing the archive. Preserve password errors
    /// so the browser can request a password and retry.
    static func testArchive(at archive: URL, operation: ArchiveOperation, password: String? = nil,
                            progress: ArchiveProgress = ArchiveProgress()) throws {
        progress.setVerifying(true)
        defer { progress.setVerifying(false) }
        let directory = archive.deletingLastPathComponent()
        try Task.checkCancellation()
        if operation.isDiskImage {
            var arguments = ["verify", archive.path, "-puppetstrings"]
            if password != nil { arguments.append("-stdinpass") }
            try run(executable: URL(fileURLWithPath: "/usr/bin/hdiutil"), arguments: arguments,
                    directory: directory, password: password, progress: progress, passwordTerminator: "\0")
        } else if operation == .tarGzip {
            // Validate gzip's payload CRC as well as the enclosed TAR structure.
            try run(executable: URL(fileURLWithPath: "/usr/bin/gzip"), arguments: ["-t", "--", archive.path],
                    directory: directory, password: nil, progress: progress)
        } else {
            try run(executable: sevenZipURL(), arguments: ["t", "-y", "-bsp1", "-bb0", "-sccUTF-8", "--", archive.path],
                    directory: directory, password: password, progress: progress)
        }
        // A valid outer compression stream can contain an unreadable TAR.
        if operation == .tarGzip || ArchiveFormat.isCompressedTar(archive) {
            try Task.checkCancellation()
            try run(executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-tf", archive.path],
                    directory: directory, password: nil, progress: progress)
        }
    }
}
