import Foundation
import Testing
@testable import OneClick

struct ArchiveDeletionSafetyTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oneclick-deletion-safety-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func extractionKeepsTheOriginalWhenArchiveEntriesCollide() async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        try Data("first".utf8).write(to: root.appendingPathComponent("one"))
        try Data("second".utf8).write(to: root.appendingPathComponent("two"))
        let archive = root.appendingPathComponent("notes.zip")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.currentDirectoryURL = root
        let caseSensitive = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true
        let secondName = caseSensitive ? "Notes.txt" : "notes.txt"
        tar.arguments = ["-acf", archive.path, "-s", "/^one$/Notes.txt/", "-s", "/^two$/\(secondName)/", "one", "two"]
        try tar.run()
        tar.waitUntilExit()
        try #require(tar.terminationStatus == 0)
        let contents = try Data(contentsOf: archive)

        do {
            _ = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [archive]))
            Issue.record("An incomplete extraction must preserve the archive")
        } catch let ArchiveError.sourceDeletionFailed(output, _) {
            #expect(try fm.contentsOfDirectory(atPath: output.path).count == 1)
        }
        #expect(try Data(contentsOf: archive) == contents)
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip])
    func compressionUsesLiteralSelectionsAndWildcardExclusions(operation: ArchiveOperation) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let literal = root.appendingPathComponent("note?.txt")
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for file in [literal, root.appendingPathComponent("note1.txt"), folder.appendingPathComponent("excluded.tmp"),
                     folder.appendingPathComponent("included.txt")] {
            try Data("content".utf8).write(to: file)
        }
        let archive = try await ArchiveService.perform(.init(operation: operation, urls: [literal, folder]),
                                                        settings: .init(excludeFiles: true, exclusionList: "*.tmp"))
        let entries = try await ArchiveBrowserService.list(archive)
        #expect(Set(entries.filter { !$0.isDirectory }.map(\.normalizedPath)) == ["note?.txt", "folder/included.txt"])
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip, .tarGzip], [false, true])
    func excludedSourcesAreKeptEvenWhenArchiveVerificationPasses(operation: ArchiveOperation, directory: Bool) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent(directory ? "folder" : "excluded.tmp")
        let excluded: URL
        if directory {
            try fm.createDirectory(at: source, withIntermediateDirectories: false)
            try Data("included".utf8).write(to: source.appendingPathComponent("included.txt"))
            excluded = source.appendingPathComponent("excluded.tmp")
        } else { excluded = source }
        let contents = Data("must survive".utf8)
        try contents.write(to: excluded)
        do {
            _ = try await ArchiveService.perform(.init(operation: operation, urls: [source], deletesSourcesAfterSuccess: true),
                                                 settings: .init(excludeFiles: true, exclusionList: "*.tmp"))
            Issue.record("Exclusions must prevent source deletion")
        } catch let ArchiveError.sourceDeletionFailed(output, _) {
            #expect(fm.fileExists(atPath: output.path))
            let entries = try await ArchiveBrowserService.list(output)
            #expect(!entries.contains { $0.path.hasSuffix("excluded.tmp") })
        }
        #expect(try Data(contentsOf: excluded) == contents)
        if directory { #expect(fm.fileExists(atPath: source.appendingPathComponent("included.txt").path)) }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [ArchiveOperation.zip, .sevenZip])
    func newFilesDuringVerificationPreventDeletingTheLiveFolder(operation: ArchiveOperation) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("live-folder")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let original = source.appendingPathComponent("original.bin")
        try Data(repeating: 0x61, count: 32 * 1_048_576).write(to: original)
        let progress = ArchiveProgress()
        let task = Task { try await ArchiveService.perform(.init(operation: operation, urls: [source], deletesSourcesAfterSuccess: true),
                                                          progress: progress) }
        defer { task.cancel() }
        let added = source.appendingPathComponent("new-document.txt")
        let contents = Data("not in the archive".utf8)
        let addedDuringVerification = try await duringArchivePhase({ progress.isVerifying }) {
            try contents.write(to: added)
        }
        try #require(addedDuringVerification)
        do {
            _ = try await task.value
            Issue.record("A changed source must not be deleted")
        } catch let ArchiveError.sourceDeletionFailed(output, _) {
            #expect(fm.fileExists(atPath: output.path))
            #expect(try await ArchiveBrowserService.list(output).allSatisfy { !$0.path.hasSuffix("new-document.txt") })
        }
        #expect(fm.fileExists(atPath: original.path))
        #expect(try Data(contentsOf: added) == contents)
    }

    @Test(arguments: [true, false])
    func protectedDirectoryStopsEntireDeletionBeforeRemovingChildren(selectParent: Bool) throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        let folder = parent.appendingPathComponent("protected", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("keep.txt")
        let other = root.appendingPathComponent("other.txt")
        for item in [file, other] { try Data("keep".utf8).write(to: item) }
        let snapshot = try ArchiveSourceSnapshot([other, selectParent ? parent : folder])
        let protected = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents

        #expect(throws: ArchiveError.protectedDirectory(NSString.path(withComponents: protected))) {
            try snapshot.removeUnchanged(protectedPaths: [protected])
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
        #expect(try String(contentsOf: other, encoding: .utf8) == "keep")

        // Selecting a file inside a protected directory is still allowed.
        try ArchiveSourceSnapshot([file]).removeUnchanged(protectedPaths: [protected])
        #expect(!fm.fileExists(atPath: file.path))
        #expect(fm.fileExists(atPath: folder.path))
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip, .encryptedZip, .encryptedSevenZip], [false, true])
    func adjacentUnrelatedVolumeKeepsAllOriginalsAndPublishesExtraction(operation: ArchiveOperation, empty: Bool) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source.bin")
        let contents = Data(repeating: 0x61, count: 4_096)
        try contents.write(to: source)
        let password = operation.isEncryptedCompression ? "test-password" : nil
        let first = try await ArchiveService.perform(.init(operation: operation, urls: [source], compressionLevel: .store,
                                                           volumeSize: 1_024), password: password)
        let volumes = try await ArchiveBrowserService.sourceVolumes(first, password: password)
        try #require(volumes.count > 1)
        let originals = try volumes.map { try Data(contentsOf: $0) }
        let orphan = first.deletingPathExtension().appendingPathExtension(String(format: "%03d", volumes.count + 1))
        let unrelated = empty ? Data() : Data("old unrelated backup".utf8)
        try unrelated.write(to: orphan, options: .withoutOverwriting)

        do {
            _ = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [first]), password: password)
            Issue.record("Ambiguous volume membership must prevent deletion")
        } catch let ArchiveError.sourceDeletionFailed(output, detail) {
            #expect(detail == ArchiveSourceSnapshot.Failure.ambiguousVolumes.localizedDescription)
            #expect(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)) == contents)
        }
        #expect(try Data(contentsOf: orphan) == unrelated)
        #expect(try volumes.map { try Data(contentsOf: $0) } == originals)
    }

    @Test func editedOrReplacedFilesPreventAnyDeletion() throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let first = root.appendingPathComponent("first.txt")
        let second = root.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let snapshot = try ArchiveSourceSnapshot([first, second])
        try Data("edited".utf8).write(to: second, options: .atomic)
        #expect(throws: ArchiveSourceSnapshot.Failure.self) { try snapshot.removeUnchanged() }
        #expect(try String(contentsOf: first, encoding: .utf8) == "first")
        #expect(try String(contentsOf: second, encoding: .utf8) == "edited")
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip, .encryptedZip, .encryptedSevenZip])
    func extractAndDeleteRemovesActualVolumesAndPreservesOrphans(operation: ArchiveOperation) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("split.bin")
        let contents = Data(repeating: 0x61, count: 16_384)
        try contents.write(to: source)
        let password = operation.isEncryptedCompression ? "test-password" : nil
        let first = try await ArchiveService.perform(.init(operation: operation, urls: [source], compressionLevel: .store,
                                                           volumeSize: 1_024), password: password)
        let volumes = try await ArchiveBrowserService.sourceVolumes(first, password: password)
        #expect(volumes.count > 1)
        let orphan = first.deletingPathExtension().appendingPathExtension("999")
        try Data("unrelated orphan".utf8).write(to: orphan)
        let output = try await ArchiveService.perform(.init(operation: .extractAndDelete, urls: [first]), password: password)
        #expect(volumes.allSatisfy { !fm.fileExists(atPath: $0.path) })
        #expect(try String(contentsOf: orphan, encoding: .utf8) == "unrelated orphan")
        #expect(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)) == contents)
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip, .tarGzip])
    func unmatchedExclusionsStillAllowVerifiedSourceDeletion(operation: ArchiveOperation) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("included.txt")
        let contents = Data("included".utf8)
        try contents.write(to: source)
        let archive = try await ArchiveService.perform(.init(operation: operation, urls: [source], deletesSourcesAfterSuccess: true),
                                                       settings: .init(excludeFiles: true, exclusionList: "*.tmp"))
        #expect(!fm.fileExists(atPath: source.path))
        let output = try await ArchiveService.perform(.init(operation: .extract, urls: [archive]))
        #expect(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)) == contents)
    }

    @Test func splitCompressionAlsoDeletesVerifiedUnchangedSources() async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("split.bin")
        let contents = Data(repeating: 0x61, count: 4_096)
        try contents.write(to: source)
        let archive = try await ArchiveService.perform(.init(operation: .sevenZip, urls: [source], compressionLevel: .store,
                                                             volumeSize: 1_024, deletesSourcesAfterSuccess: true))
        #expect(!fm.fileExists(atPath: source.path))
        let output = try await ArchiveService.perform(.init(operation: .extract, urls: [archive]))
        #expect(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)) == contents)
    }

    @Test(arguments: [ArchiveOperation.zip, .sevenZip])
    func compressionDeletionPreservesSymlinkTargets(operation: ArchiveOperation) async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        defer { try? fm.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outside)
        let source = root.appendingPathComponent("folder")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: source.appendingPathComponent("link"), withDestinationURL: outside)
        let output = try await ArchiveService.perform(.init(operation: operation, urls: [source], deletesSourcesAfterSuccess: true))
        #expect(fm.fileExists(atPath: output.path))
        #expect(!fm.fileExists(atPath: source.path))
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
    }
}
