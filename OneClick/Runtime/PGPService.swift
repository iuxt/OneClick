import Darwin
import Foundation

nonisolated struct PGPRecipient: Identifiable, Sendable {
    let fingerprint: String
    var userIDs: [String] = []

    var id: String { fingerprint }
    var displayName: String { userIDs.first ?? fingerprint }
}

nonisolated enum PGPOutputFormat: String, CaseIterable, Sendable {
    case pgp, gpg, asc

    static let preferenceKey = "pgpOutputFormat"
    static let separateFilesKey = "pgpEncryptSeparately"
    static let defaultFormat = Self.pgp
    static let defaultSeparately = true

    var titleKey: String {
        switch self {
        case .pgp: "Binary (.pgp)"
        case .gpg: "Binary (.gpg)"
        case .asc: "ASCII Armor (.asc)"
        }
    }
}

nonisolated struct PGPEncryptionJob: Sendable {
    let files: [URL]
    let destination: URL
    let fileName: String
    let format: PGPOutputFormat

    static func make(files: [URL], separately: Bool, format: PGPOutputFormat = .defaultFormat,
                     detachedSignature: Bool = false, outputFile: URL? = nil, outputDirectory: URL? = nil) -> [Self] {
        let files = files.map(\.standardizedFileURL)
        var seen = Set<URL>()
        let uniqueFiles = files.filter { seen.insert($0).inserted }
        let groups = separately || detachedSignature ? uniqueFiles.map { [$0] } : [uniqueFiles]
        return groups.compactMap { group in
            guard let file = group.first else { return nil }
            let name = file.lastPathComponent + (group.count > 1 ? ".zip" : "")
            let suffix = detachedSignature && format != .asc ? "sig" : format.rawValue
            let directory = (groups.count > 1 ? outputDirectory : nil) ?? file.deletingLastPathComponent()
            let destination = (groups.count == 1 ? outputFile : nil) ?? directory.appendingPathComponent(name + "." + suffix)
            return Self(files: group, destination: destination, fileName: name, format: format)
        }
    }
}

nonisolated struct PGPProtectionOptions: Sendable {
    var recipients: Set<String> = []
    var signingKey: String?
    var signingPassphrase: String?
    var password: String?
    var compressZIP = false

    var encrypts: Bool { !recipients.isEmpty || password != nil }
}

nonisolated enum PGPError: LocalizedError {
    case engineUnavailable, noOperation, noRecipients, signingKeyRequired, signingPassphraseRequired, invalidPassphrase
    case zipCompressionUnsupported
    case duplicateNames, regularFilesOnly(String), failed(String)

    var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            AppLocalization.localized("The bundled OpenPGP engine is missing. Please reinstall OneClick.")
        case .noOperation:
            AppLocalization.localized("Choose signing or encryption.")
        case .noRecipients:
            AppLocalization.localized("Select at least one PGP recipient.")
        case .signingKeyRequired:
            AppLocalization.localized("Select a signing key.")
        case .signingPassphraseRequired:
            AppLocalization.localized("Enter the signing key passphrase.")
        case .invalidPassphrase:
            AppLocalization.localized("Enter a single-line passphrase (up to 511 UTF-8 bytes).")
        case .zipCompressionUnsupported:
            AppLocalization.localized("OpenPGP ZIP compression requires every selected recipient key to advertise ZIP support.")
        case .duplicateNames:
            AppLocalization.localized("Files with the same name must be encrypted separately.")
        case .regularFilesOnly(let name):
            String(format: AppLocalization.localized("“%@” must be a regular file for OpenPGP."), name)
        case .failed(let detail):
            [AppLocalization.localized("The PGP operation failed."), detail].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}

nonisolated enum PGPService {
    static var keyringHome: URL {
        URL.applicationSupportDirectory.appendingPathComponent("OneClick/OpenPGP", isDirectory: true)
    }

    @concurrent
    static func recipients(home: URL = keyringHome) async throws -> [PGPRecipient] {
        try await keys(home: home).compactMap(\.recipient)
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func isFingerprint(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    @concurrent
    static func encrypt(_ job: PGPEncryptionJob, recipients: Set<String>, home: URL = keyringHome) async throws -> URL {
        guard !recipients.isEmpty else { throw PGPError.noRecipients }
        return try await protect(job, options: PGPProtectionOptions(recipients: recipients), home: home)
    }

    @concurrent
    static func protect(_ job: PGPEncryptionJob, options: PGPProtectionOptions, home: URL = keyringHome) async throws -> URL {
        try Task.checkCancellation()
        guard options.encrypts || options.signingKey != nil else { throw PGPError.noOperation }
        guard options.recipients.allSatisfy({ isFingerprint($0) }) else { throw PGPError.noRecipients }
        if let signingKey = options.signingKey, !isFingerprint(signingKey) { throw PGPError.signingKeyRequired }
        for passphrase in [options.password, options.signingPassphrase].compactMap({ $0 }) {
            guard acceptsDecryptionPassphrase(passphrase) else { throw PGPError.invalidPassphrase }
        }
        guard !job.files.isEmpty, options.encrypts || job.files.count == 1 else { throw PGPError.noOperation }
        for file in job.files {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PGPError.regularFilesOnly(file.lastPathComponent)
            }
        }
        let isArchive = job.files.count > 1
        if isArchive {
            let names = job.files.map { $0.lastPathComponent.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping }
            guard Set(names).count == names.count else { throw PGPError.duplicateNames }
        }
        let scoped = job.destination.startAccessingSecurityScopedResource()
        defer { if scoped { job.destination.stopAccessingSecurityScopedResource() } }
        let parent = job.destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".oneclick-pgp-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent("output")
        var request = PGPEngine.Request(operation: "protect", home: home.path)
        request.files = job.files.map(\.path)
        request.output = output.path
        request.fileName = job.fileName
        request.armor = job.format == .asc
        request.recipients = options.recipients.sorted()
        request.signingKey = options.signingKey
        request.signingPassphrase = options.signingPassphrase
        request.password = options.password
        request.compressZIP = options.encrypts && options.compressZIP
        _ = try await PGPEngine.run(request)

        let stem = job.destination.deletingPathExtension().lastPathComponent
        let suffix = job.destination.pathExtension.isEmpty ? "" : "." + job.destination.pathExtension
        return try publish(output, to: job.destination) { index in
            "\(stem) (\(index))\(suffix)"
        }
    }

    static func publish(_ output: URL, to destination: URL, collisionName: (Int) -> String) throws -> URL {
        let parent = destination.deletingLastPathComponent()
        for index in 1...10_000 {
            try Task.checkCancellation()
            let destination = index == 1 ? destination : parent.appendingPathComponent(collisionName(index))
            if renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            let code = errno
            if code != EEXIST {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
