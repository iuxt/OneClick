import CryptoKit
import Foundation

/// A release signature authenticates the manifest's exact bytes, including the
/// version, intended app and SHA-256 digest of the archive.
nonisolated struct UpdateManifest: Decodable, Sendable {
    static let assetName = "oneclick-update.json"
    static let maximumSize = 16 * 1_024

    let version: String
    private let bundleIdentifier: String
    private let asset: String
    private let size: UInt64
    private let sha256: String

    private struct Envelope: Decodable {
        let manifest: Data
        let signature: Data
    }

    static func authenticate(_ data: Data, using key: P256.Signing.PublicKey, version: String,
                             bundleIdentifier: String, asset: String) throws -> Self {
        guard data.count <= maximumSize else { throw Failure.unverified }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: envelope.signature),
              key.isValidSignature(signature, for: envelope.manifest),
              let manifest = try? decoder.decode(Self.self, from: envelope.manifest),
              manifest.version == version, manifest.bundleIdentifier == bundleIdentifier,
              manifest.asset == asset, manifest.size > 0,
              manifest.sha256.utf8.count == 64,
              manifest.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw Failure.unverified }
        return manifest
    }

    @concurrent
    func verifyPackage(at url: URL) async throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let length = values.fileSize, UInt64(exactly: length) == size else {
            throw Failure.unverified
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var bytesRead: UInt64 = 0
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            bytesRead += UInt64(chunk.count)
            guard bytesRead <= size else { throw Failure.unverified }
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard bytesRead == size, digest == sha256 else { throw Failure.unverified }
    }

    enum Failure: LocalizedError {
        case unverified

        var errorDescription: String? {
            AppLocalization.localized("The update could not be verified.")
        }
    }
}
