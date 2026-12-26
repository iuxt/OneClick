import Foundation

nonisolated extension FileActionWorker {
    @concurrent
    static func transfer(_ inputs: [Target], to destination: URL, move: Bool) async -> [Failure] {
        let fm = FileManager.default
        var failures: [Failure] = []
        for input in inputs {
            let source = input.url
            do {
                try Task.checkCancellation()
                guard !input.isProtected else { throw CocoaError(.fileWriteNoPermission) }
                let attributes = try fm.attributesOfItem(atPath: source.path)
                let directory = attributes[.type] as? FileAttributeType == .typeDirectory
                if directory {
                    var relation: FileManager.URLRelationship = .other
                    try fm.getRelationship(&relation, ofDirectoryAt: source.resolvingSymlinksInPath(), toItemAt: destination)
                    guard relation == .other else { throw CocoaError(.fileWriteInvalidFileName) }
                }
                if move && input.directory.path == destination.path { continue }
                _ = try withAvailableName(source, directory: directory, in: destination) { output in
                    if move { try fm.moveItem(at: source, to: output) }
                    else { try fm.copyItem(at: source, to: output) }
                }
            } catch {
                failures.append(Failure(url: source, message: error.localizedDescription))
            }
        }
        return failures
    }

    /// Retry only a name collision. The operation must refuse to replace an existing item.
    static func withAvailableName(_ source: URL, directory: Bool, in parent: URL,
                                  perform: (URL) throws -> Void) throws -> URL {
        let hasExtension = !directory && !source.pathExtension.isEmpty
        let stem = hasExtension ? source.deletingPathExtension().lastPathComponent : source.lastPathComponent
        let ext = hasExtension ? "." + source.pathExtension : ""
        for index in 1...10_000 {
            try Task.checkCancellation()
            let name = index == 1 ? source.lastPathComponent : "\(stem) (\(index))\(ext)"
            let output = parent.appendingPathComponent(name, isDirectory: directory)
            do {
                try perform(output)
                return output
            } catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
