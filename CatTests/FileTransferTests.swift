import Foundation
import Testing
@testable import Cat

struct FileTransferTests {
    @Test func pathList() {
        #expect(FinderActionTargets.clipboardText([]) == nil)
        #expect(FinderActionTargets.clipboardText(["/a b", "/dir/文.txt"], namesOnly: true) == "a b\n文.txt")
        #expect(FinderActionTargets.clipboardText(["/a b", "/it's"], shellQuoted: true) == "'/a b' '/it'\\''s'")
        #expect(FinderActionTargets.clipboardText(["/a b", "/中文%"]) == "/a b\n/中文%")
    }

    @Test func copyAndMove() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("target")
        let folder = root.appendingPathComponent("files")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("a.txt")
        try Data([1]).write(to: file)
        try Data([2]).write(to: target.appendingPathComponent("a.txt"))
        let paths = [file.path, folder.path]
        let inputs = await FileActionWorker.inspect(paths, checkProtection: true)
        #expect(await FileActionWorker.transfer(inputs, to: target, move: false).isEmpty)
        #expect(try Data(contentsOf: target.appendingPathComponent("a (2).txt")) == Data([1]))
        #expect(try Data(contentsOf: target.appendingPathComponent("a.txt")) == Data([2]))
        #expect(await FileActionWorker.transfer([inputs[1]], to: folder, move: false).count == 1)
        #expect(await FileActionWorker.transfer(inputs, to: target, move: true).isEmpty)
        #expect(paths.allSatisfy { !fm.fileExists(atPath: $0) })
        #expect(fm.fileExists(atPath: target.appendingPathComponent("files (2)").path))
        #expect(try Data(contentsOf: target.appendingPathComponent("a (3).txt")) == Data([1]))
    }
}
