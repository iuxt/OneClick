import Foundation

nonisolated enum PGPEncryptedFile {
    static let typeID = "com.iuxt.oneclick.openpgp-encrypted"
    static let extensions: Set<String> = ["pgp", "gpg"]

    static func isCandidate(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return url.isFileURL && (ext == "asc" || extensions.contains(ext))
    }

    static func matches(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        // .asc also identifies public keys and detached signatures. Only route
        // the armor header for messages to the decryption window.
        guard ext == "asc" else { return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 64) else { return false }
        return String(decoding: header, as: UTF8.self).split(whereSeparator: \.isNewline).first == "-----BEGIN PGP MESSAGE-----"
    }

    @concurrent
    static func group(_ urls: [URL]) async -> [Bool: [URL]] {
        Dictionary(grouping: urls, by: matches)
    }
}

nonisolated struct PGPDecryptionResult: Sendable {
    let output: URL?
    let report: PGPDecryptionReport
    let recipientNames: [String: String]
    let diagnostics: String
}

nonisolated struct PGPDecryptionReport: Decodable, Sendable {
    struct Signature: Decodable, Sendable {
        let keyID: String
        let identity: String?
        let status: String
        let fingerprint: String?

        var statusKey: String {
            switch status {
            case "valid": "Signature matches the key"
            case "validSHA1": "Signature matches the key (legacy SHA-1)"
            case "expiredSignature": "Signature expired"
            case "expiredKey": "Signing key expired"
            case "revokedKey": "Signing key revoked"
            case "invalid": "Invalid signature"
            default: "Signature could not be verified"
            }
        }
    }

    let recipientIDs: Set<String>
    let signatures: [Signature]
    let fileName: String?
    let symmetric: Bool
    let needsPassphrase: Bool
    let missingSecretKey: Bool
    let integrityFailed: Bool
    let invalidData: Bool
    let hasEncryptedData: Bool
    let hasPlaintext: Bool
    let diagnostics: String

    var canAttemptDecryption: Bool { hasEncryptedData && !invalidData && !integrityFailed && !missingSecretKey }
    var hasMissingSigner: Bool { signatures.contains { $0.status == "unknownSigner" } }
}

nonisolated extension PGPService {
    static func acceptsDecryptionPassphrase(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count < 512 && !value.contains { $0.isNewline || $0 == "\0" }
    }

    static func decryptedFileName(_ embedded: String?, for source: URL) -> String {
        guard let embedded, !embedded.trimmingCharacters(in: .whitespaces).isEmpty,
              embedded != ".", embedded != "..", embedded != "_CONSOLE",
              embedded.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
        else { return source.deletingPathExtension().lastPathComponent }
        return embedded
    }

    @concurrent
    static func inspectEncryptedFile(_ source: URL, home: URL = keyringHome) async throws -> PGPDecryptionResult {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try validateEncryptedFile(source)

        var request = PGPEngine.Request(operation: "inspect", home: home.path)
        request.input = source.path
        let response = try await PGPEngine.run(request)
        guard let report = response.report else { throw PGPError.failed("") }
        return try await decryptionResult(report: report, output: nil, home: home)
    }

    @concurrent
    static func decrypt(_ source: URL, passphrase: String? = nil, home: URL = keyringHome) async throws -> PGPDecryptionResult {
        try Task.checkCancellation()
        if let passphrase, !acceptsDecryptionPassphrase(passphrase) {
            throw PGPError.failed(AppLocalization.localized("Enter a single-line passphrase (up to 511 UTF-8 bytes)."))
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try validateEncryptedFile(source)

        let fm = FileManager.default
        let parent = source.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".oneclick-pgp-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }

        let plaintext = staging.appendingPathComponent("plaintext")
        var request = PGPEngine.Request(operation: "decrypt", home: home.path)
        request.input = source.path
        request.output = plaintext.path
        request.password = passphrase
        let response = try await PGPEngine.run(request)
        guard let report = response.report else { throw PGPError.failed("") }

        var output: URL?
        if report.hasPlaintext {
            let name = decryptedFileName(report.fileName, for: source)
            let destination = parent.appendingPathComponent(name)
            let stem = destination.deletingPathExtension().lastPathComponent
            let suffix = destination.pathExtension.isEmpty ? "" : "." + destination.pathExtension
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plaintext.path)
            output = try publish(plaintext, to: destination) { index in "\(stem) (\(index))\(suffix)" }
        }
        return try await decryptionResult(report: report, output: output, home: home)
    }

    private static func validateEncryptedFile(_ source: URL) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PGPError.failed(AppLocalization.localized("Choose a regular OpenPGP encrypted file."))
        }
    }

    private static func decryptionResult(report: PGPDecryptionReport, output: URL?, home: URL) async throws -> PGPDecryptionResult {
        var recipientNames: [String: String] = [:]
        if output == nil, !report.recipientIDs.isEmpty, let listing = try? await keys(home: home) {
            for key in listing {
                guard let identity = key.primaryIdentity else { continue }
                for id in [key.keyID] + key.subkeyIDs where report.recipientIDs.contains(id) {
                    recipientNames[id] = identity
                }
            }
        }
        try Task.checkCancellation()
        return PGPDecryptionResult(output: output, report: report, recipientNames: recipientNames, diagnostics: report.diagnostics)
    }
}
