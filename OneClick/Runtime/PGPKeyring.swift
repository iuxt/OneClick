import Foundation

nonisolated struct PGPKey: Decodable, Identifiable, Sendable {
    struct Identity: Decodable, Sendable {
        let value: String
        let usable: Bool
    }

    let fingerprint: String
    let keyID: String
    let subkeyIDs: [String]
    let created: Date?
    let expires: Date?
    let validity: String
    let canEncrypt: Bool
    let canSign: Bool
    let hasSecret: Bool
    let hasEncryptionSecret: Bool
    let identities: [Identity]

    var id: String { fingerprint }

    var primaryIdentity: String? {
        (identities.first(where: \.usable) ?? identities.first)?.value
    }

    var email: String {
        guard let identity = primaryIdentity else { return "" }
        if identity.hasSuffix(">"), let start = identity.lastIndex(of: "<") {
            return String(identity[identity.index(after: start)..<identity.index(before: identity.endIndex)])
        }
        return !identity.contains(where: \.isWhitespace) && identity.contains("@") ? identity : ""
    }

    var name: String {
        guard let identity = primaryIdentity else { return keyID }
        guard !email.isEmpty, let start = identity.lastIndex(of: "<") else { return identity }
        let name = identity[..<start].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? email : name
    }

    var statusKey: String {
        switch validity {
        case "expired": "Expired Key"
        case "revoked": "Revoked Key"
        case "invalid": "Invalid Key"
        default: "Unknown Trust"
        }
    }

    var recipient: PGPRecipient? {
        guard canEncrypt else { return nil }
        return PGPRecipient(fingerprint: fingerprint, userIDs: identities.filter(\.usable).map(\.value))
    }
}

nonisolated enum PGPKeyExpiration: String, CaseIterable, Sendable {
    case oneYear = "1y"
    case twoYears = "2y"
    case never = "never"

    var years: Int {
        switch self {
        case .oneYear: 1
        case .twoYears: 2
        case .never: 0
        }
    }

    var titleKey: String {
        switch self {
        case .oneYear: "1 Year"
        case .twoYears: "2 Years"
        case .never: "Never"
        }
    }
}

nonisolated struct PGPKeyIdentity: Sendable {
    let name: String
    let email: String

    var userID: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard !name.isEmpty, parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
              !email.contains(where: \.isWhitespace),
              !name.contains(where: { $0.isNewline || "()<>\0".contains($0) }),
              !email.contains(where: { "()<>\0".contains($0) }) else { return nil }
        let userID = "\(name) <\(email)>"
        return userID.utf8.count <= 512 ? userID : nil
    }

    static func supportsPassphrase(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count < 512
            && !value.contains { $0.isNewline || $0 == "\0" }
    }
}

nonisolated extension PGPService {
    @concurrent
    static func keys(home: URL = keyringHome) async throws -> [PGPKey] {
        let response = try await PGPEngine.run(.init(operation: "list", home: home.path))
        return (response.keys ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @concurrent
    static func generateKey(identity: PGPKeyIdentity, passphrase: String, expires: PGPKeyExpiration,
                            home: URL = keyringHome) async throws -> String {
        guard identity.userID != nil, PGPKeyIdentity.supportsPassphrase(passphrase) else {
            throw PGPError.failed(AppLocalization.localized("Enter a valid name, email address, and passphrase."))
        }
        var request = PGPEngine.Request(operation: "generate", home: home.path)
        request.name = identity.name.trimmingCharacters(in: .whitespacesAndNewlines)
        request.email = identity.email.trimmingCharacters(in: .whitespacesAndNewlines)
        request.password = passphrase
        request.years = expires.years
        let response = try await PGPEngine.run(request)
        guard let fingerprint = response.fingerprint, isFingerprint(fingerprint) else { throw PGPError.failed("") }
        return fingerprint
    }

    @concurrent
    static func importKeys(from file: URL, home: URL = keyringHome) async throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var request = PGPEngine.Request(operation: "import", home: home.path)
        request.input = file.resolvingSymlinksInPath().path
        _ = try await PGPEngine.run(request)
    }

    @concurrent
    static func deleteKey(_ fingerprint: String, home: URL = keyringHome) async throws {
        guard isFingerprint(fingerprint) else { throw PGPError.failed("") }
        var request = PGPEngine.Request(operation: "delete", home: home.path)
        request.fingerprint = fingerprint
        _ = try await PGPEngine.run(request)
    }

    @concurrent
    static func exportPublicKey(_ fingerprint: String, to destination: URL, home: URL = keyringHome) async throws {
        guard isFingerprint(fingerprint) else { throw PGPError.failed("") }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("oneclick-public-key-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("public.asc")
        var request = PGPEngine.Request(operation: "export", home: home.path)
        request.fingerprint = fingerprint
        request.output = file.path
        _ = try await PGPEngine.run(request)
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        try Data(contentsOf: file).write(to: destination, options: .atomic)
    }
}
