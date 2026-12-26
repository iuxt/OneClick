import Foundation
import Darwin

nonisolated extension ArchiveService {
    static func sevenZipURL() throws -> URL {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw ArchiveError.toolUnavailable }
        return url
    }

    static func pigzURL() throws -> URL {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pigz")
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw ArchiveError.toolUnavailable }
        return url
    }

    /// Stream PAX/TAR directly into the parallel gzip encoder. Both helpers
    /// share cancellation and diagnostics; neither failure may publish output.
    static func runTarGzip(arguments: [String], output: URL, directory: URL,
                                   level: Int, threadCount: Int, progress: ArchiveProgress) throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw ArchiveError.failed("Could not create the staged TAR.GZ archive.")
        }
        let destination = try FileHandle(forWritingTo: output)
        defer { try? destination.close() }
        let stream = Pipe(), diagnostics = Pipe()
        defer {
            try? stream.fileHandleForReading.close()
            try? stream.fileHandleForWriting.close()
            try? diagnostics.fileHandleForReading.close()
            try? diagnostics.fileHandleForWriting.close()
        }
        let tar = Process(), gzip = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = arguments
        tar.standardInput = FileHandle.nullDevice
        tar.standardOutput = stream.fileHandleForWriting
        gzip.executableURL = try pigzURL()
        gzip.arguments = ["-c", "-\(level)", "-p", String(threadCount)]
        gzip.standardInput = stream.fileHandleForReading
        gzip.standardOutput = destination
        for process in [tar, gzip] {
            process.currentDirectoryURL = directory
            process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
            // Explicit handles keep Process from auto-closing a shared Pipe
            // endpoint while launching the first of the two children.
            process.standardError = diagnostics.fileHandleForWriting
        }
        var launched: [Process] = []
        defer {
            for process in launched where process.isRunning { process.terminate() }
            for process in launched { process.waitUntilExit() }
        }
        // Launch the consumer first; a failure to start the producer must also
        // terminate and reap the consumer waiting on its input pipe.
        try progress.launch(gzip)
        launched.append(gzip)
        try progress.launch(tar, resetting: false)
        launched.append(tar)
        try stream.fileHandleForReading.close()
        try stream.fileHandleForWriting.close()
        try diagnostics.fileHandleForWriting.close()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let count = Darwin.read(diagnostics.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            progress.append(Data(buffer.prefix(count)))
        }
        for process in launched { process.waitUntilExit() }
        try progress.finish()
        guard launched.allSatisfy({ $0.terminationStatus == 0 }) else { throw ArchiveError.failed(progress.detail) }
    }

    static func runParallelZIP(arguments: [String], input: URL, output: URL, directory: URL,
                                       progress: ArchiveProgress) throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw ArchiveError.failed("Could not create the staged ZIP archive.")
        }
        let destination = try FileHandle(forWritingTo: output)
        defer { try? destination.close() }
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        let inputSize = Double(try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let process = Process()
        process.executableURL = try pigzURL()
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        // The child and parent share the same open-file description. Polling
        // its offset provides total input progress without copying bytes through
        // another pipe, while fstat() in pigz still sees the source modification time.
        process.standardInput = source
        process.standardOutput = destination
        let pipe = Pipe()
        process.standardError = pipe
        try progress.launch(process)
        try? pipe.fileHandleForWriting.close()
        defer { try? pipe.fileHandleForReading.close() }
        do {
            while process.isRunning {
                if inputSize > 0, let offset = try? source.offset() {
                    // Reading can finish slightly before the compression queue
                    // drains, so reserve the final 5% for flushing and publish.
                    progress.reportFraction(min(0.95, Double(offset) / inputSize * 0.95))
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            var buffer = [UInt8](repeating: 0, count: 8_192)
            while true {
                let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                progress.append(Data(buffer.prefix(count)))
            }
        } catch {
            progress.cancel()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        try progress.finish()
        guard process.terminationStatus == 0 else { throw ArchiveError.failed(progress.detail) }
    }

    static func run(executable: URL, arguments: [String], directory: URL,
                            password: String?, progress: ArchiveProgress, passwordTerminator: String = "\n") throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        let input: Pipe?
        if let password {
            let pipe = Pipe()
            // Preload a bounded line before spawning. This avoids a broken-pipe
            // signal if the tool exits before it reads the password.
            try pipe.fileHandleForWriting.write(contentsOf: Data((password + passwordTerminator).utf8))
            try pipe.fileHandleForWriting.close()
            process.standardInput = pipe.fileHandleForReading
            input = pipe
        } else {
            input = nil
        }
        defer { try? input?.fileHandleForReading.close() }
        // A single pipe is continuously drained to avoid stdout/stderr deadlocks.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try progress.launch(process)
        // Close our writer, so EOF is delivered once the child exits.
        try? pipe.fileHandleForWriting.close()
        defer { try? pipe.fileHandleForReading.close() }
        do {
            var buffer = [UInt8](repeating: 0, count: 8_192)
            while true {
                // A POSIX pipe read returns as soon as any output is available.
                // FileHandle.read(upToCount:) may wait to fill its entire buffer,
                // delaying activity until the archive operation has finished.
                let count = Darwin.read(pipe.fileHandleForReading.fileDescriptor, &buffer, buffer.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                progress.append(Data(buffer.prefix(count)))
            }
        } catch {
            progress.cancel()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        try progress.finish()
        guard process.terminationStatus == 0 else {
            if progress.passwordFailure {
                throw password == nil ? ArchiveError.passwordRequired : ArchiveError.incorrectPassword
            }
            throw ArchiveError.failed(progress.detail)
        }
    }
}
