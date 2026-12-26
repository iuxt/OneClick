import Darwin
import Foundation

nonisolated enum PGPEngine {
    struct Request: Encodable, Sendable {
        let operation: String
        let home: String
        var input: String?
        var signature: String?
        var output: String?
        var files: [String]?
        var fileName: String?
        var armor: Bool?
        var compressZIP: Bool?
        var recipients: [String]?
        var signingKey: String?
        var signingPassphrase: String?
        var password: String?
        var fingerprint: String?
        var name: String?
        var email: String?
        var years: Int?
    }

    struct Response: Decodable, Sendable {
        let error: String?
        let code: String?
        let fingerprint: String?
        let keys: [PGPKey]?
        let report: PGPDecryptionReport?
    }

    private static var executable: URL {
        Bundle(for: BundleToken.self).bundleURL.appendingPathComponent("Contents/Helpers/cat-pgp")
    }

    private final class BundleToken: NSObject {}

    @concurrent
    static func run(_ request: Request) async throws -> Response {
        try Task.checkCancellation()
        let executable = executable
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw PGPError.engineUnavailable }
        let input = Pipe()
        let output = Pipe()
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        // Cancellation may terminate the child while the request is being written.
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let process = Process()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let execution = Execution(process)
        let payload = try JSONEncoder().encode(request)
        let response = try await withTaskCancellationHandler {
            defer {
                try? input.fileHandleForReading.close()
                try? writer.close()
                try? output.fileHandleForWriting.close()
                try? reader.close()
                execution.cancel()
                if execution.started { process.waitUntilExit() }
            }
            try execution.start()
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            do {
                try writer.write(contentsOf: payload)
            } catch {
                try Task.checkCancellation()
                throw error
            }
            try writer.close()
            let result = try reader.readToEnd() ?? Data()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                throw PGPError.failed("")
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            return try decoder.decode(Response.self, from: result)
        } onCancel: {
            execution.cancel()
        }
        switch response.code {
        case "signingPassphraseRequired": throw PGPError.signingPassphraseRequired
        case "zipCompressionUnsupported": throw PGPError.zipCompressionUnsupported
        case "keyNotFound": throw PGPError.failed(AppLocalization.localized("The key is no longer in the OpenPGP keyring."))
        default:
            if let error = response.error { throw PGPError.failed(error) }
            return response
        }
    }

    private final class Execution: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false
        private var launched = false

        init(_ process: Process) { self.process = process }

        var started: Bool { lock.withLock { launched } }

        func start() throws {
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try process.run()
                launched = true
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if launched && process.isRunning { process.terminate() }
            }
        }
    }
}
