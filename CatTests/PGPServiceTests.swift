import Foundation
import Testing
@testable import Cat

struct PGPServiceTests {
    @Test func outputPlanningPreservesOriginalNamesAndDirectory() throws {
        let files = [URL(fileURLWithPath: "/tmp/pgp-test-a/report.txt"), URL(fileURLWithPath: "/tmp/pgp-test-b/表格.csv")]
        let separate = PGPEncryptionJob.make(files: files + files, separately: true)
        #expect(separate.map(\.destination) == files.map { $0.standardizedFileURL.appendingPathExtension("pgp") })
        let combined = try #require(PGPEncryptionJob.make(files: files, separately: false).first)
        #expect(combined.files == files.map(\.standardizedFileURL))
        #expect(combined.destination.path == "/tmp/pgp-test-a/report.txt.zip.pgp")
        let single = try #require(PGPEncryptionJob.make(files: Array(files.prefix(1)), separately: false).first)
        #expect(single.destination.path == "/tmp/pgp-test-a/report.txt.pgp")
        let armored = try #require(PGPEncryptionJob.make(files: files, separately: false, format: .asc).first)
        #expect(armored.destination.path == "/tmp/pgp-test-a/report.txt.zip.asc")
        let destination = URL(fileURLWithPath: "/tmp/pgp-test-output")
        let signatures = PGPEncryptionJob.make(files: files, separately: false, format: .gpg,
                                               detachedSignature: true, outputDirectory: destination)
        #expect(signatures.allSatisfy { $0.files.count == 1 })
        #expect(signatures.map(\.destination.path) == ["/tmp/pgp-test-output/report.txt.sig", "/tmp/pgp-test-output/表格.csv.sig"])
        let customOutput = destination.appendingPathComponent("signed.asc")
        let armoredSignature = PGPEncryptionJob.make(files: [files[0]], separately: false, format: .asc,
                                                     detachedSignature: true, outputFile: customOutput)
        #expect(armoredSignature.first?.destination == customOutput)
    }

    @Test func decryptionRejectsUnsafeEmbeddedNames() {
        let source = URL(fileURLWithPath: "/tmp/pgp-test/report.txt.pgp")
        for name in [nil, "", "../../report.txt", "/tmp/report.txt", "..", "foo\\bar", "bad\nname"] {
            #expect(PGPService.decryptedFileName(name, for: source) == "report.txt")
        }
        #expect(PGPService.decryptedFileName("报告 100%.txt", for: source) == "报告 100%.txt")
        #expect(PGPEncryptedFile.matches(URL(fileURLWithPath: "/tmp/pgp-test/report.txt.GPG")))
        #expect(!PGPEncryptedFile.matches(URL(fileURLWithPath: "/tmp/pgp-test/public-key.asc")))
    }

    @Test func deletesPrivateAndPublicKeysByFingerprint() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pgp-delete-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }

        let home = root.appendingPathComponent("keyring")
        let otherHome = root.appendingPathComponent("other-keyring")
        let identity = PGPKeyIdentity(name: "Cat Test", email: "pgp@example.test")
        let password = "temporary integration passphrase"
        let privateID = try await PGPService.generateKey(identity: identity, passphrase: password, expires: .never, home: home)
        let publicID = try await PGPService.generateKey(identity: identity, passphrase: password, expires: .never, home: otherHome)
        let exported = root.appendingPathComponent("public.asc")
        try await PGPService.exportPublicKey(publicID, to: exported, home: otherHome)
        try await PGPService.importKeys(from: exported, home: home)

        try await PGPService.deleteKey(privateID.lowercased(), home: home)
        await #expect(throws: PGPError.self) { try await PGPService.deleteKey(privateID, home: home) }
        let remaining = try await PGPService.keys(home: home)
        #expect(remaining.map(\.fingerprint) == [publicID])
        #expect(remaining.first?.hasSecret == false)
        #expect(try await PGPService.recipients(home: home).map(\.fingerprint) == [publicID])

        try await PGPService.deleteKey(publicID, home: home)
        #expect(try await PGPService.keys(home: home).isEmpty)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("keyring.pgp").path))
        try await PGPService.importKeys(from: exported, home: home)
        #expect(try await PGPService.keys(home: home).map(\.fingerprint) == [publicID])
    }

    @Test func generateExportImportEncryptAndDecryptUsingIsolatedKeyrings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pgp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let personalHome = root.appendingPathComponent("personal")
        let recipientHome = root.appendingPathComponent("recipient")
        let passwordHome = root.appendingPathComponent("password")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await PGPService.keys(home: personalHome).isEmpty)
        let identity = PGPKeyIdentity(name: "Cat Test", email: "pgp@example.test")
        let password = "temporary integration passphrase"
        let id = try await PGPService.generateKey(identity: identity, passphrase: password, expires: .oneYear, home: personalHome)
        let personalKeys = try await PGPService.keys(home: personalHome)
        #expect(personalKeys.first?.fingerprint == id)
        #expect(personalKeys.first?.hasSecret == true)
        #expect(personalKeys.first?.name == "Cat Test")
        #expect(personalKeys.first?.email == "pgp@example.test")
        #expect(personalKeys.first?.expires != nil)
        #expect(personalKeys.first?.canSign == true)
        #expect(personalKeys.first?.hasEncryptionSecret == true)

        let exported = root.appendingPathComponent("recipient.asc")
        try await PGPService.exportPublicKey(id, to: exported, home: personalHome)
        #expect(try String(contentsOf: exported, encoding: .utf8).hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----"))
        try await PGPService.importKeys(from: exported, home: recipientHome)
        try await PGPService.importKeys(from: exported, home: recipientHome)
        let imported = try await PGPService.keys(home: recipientHome)
        #expect(imported.first?.fingerprint == id)
        #expect(imported.first?.hasSecret == false)
        #expect(imported.first?.canSign == false)
        #expect(imported.first?.hasEncryptionSecret == false)
        #expect(try await PGPService.recipients(home: recipientHome).map(\.fingerprint) == [id])
        let privateKey = personalHome.appendingPathComponent("keyring.pgp")
        try await PGPService.importKeys(from: privateKey, home: recipientHome)
        try await PGPService.importKeys(from: exported, home: recipientHome)
        #expect(try await PGPService.keys(home: recipientHome).first?.hasSecret == true)
        #expect(try FileManager.default.attributesOfItem(atPath: privateKey.path)[.posixPermissions] as? Int == 0o600)
        let publicOnlyHome = root.appendingPathComponent("public")
        try await PGPService.importKeys(from: exported, home: publicOnlyHome)

        let source = root.appendingPathComponent("message.txt")
        try Data("Cat OpenPGP test".utf8).write(to: source)
        await #expect(throws: PGPError.self) { try await PGPService.importKeys(from: source, home: recipientHome) }
        let job = try #require(PGPEncryptionJob.make(files: [source], separately: true, format: .asc).first)
        let first = try await PGPService.encrypt(job, recipients: [id], home: recipientHome)
        let second = try await PGPService.encrypt(job, recipients: [id], home: recipientHome)
        #expect(first.lastPathComponent == "message.txt.asc")
        #expect(second.lastPathComponent == "message.txt (2).asc")
        #expect(try String(contentsOf: first, encoding: .utf8).hasPrefix("-----BEGIN PGP MESSAGE-----"))

        #expect(PGPEncryptedFile.isCandidate(first))
        #expect(!PGPEncryptedFile.isCandidate(source))
        let grouped = await PGPEncryptedFile.group([first, second, exported])
        #expect(grouped[true] == [first, second])
        #expect(grouped[false] == [exported])
        let armoredPreview = try await PGPService.inspectEncryptedFile(first, home: personalHome)
        #expect(armoredPreview.report.canAttemptDecryption)

        let binaryJob = try #require(PGPEncryptionJob.make(files: [source], separately: true, format: .gpg).first)
        let encrypted = try await PGPService.encrypt(binaryJob, recipients: [id], home: recipientHome)
        let contentsBeforeInspection = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        let lockedPreview = try await PGPService.inspectEncryptedFile(encrypted, home: personalHome)
        #expect(lockedPreview.report.canAttemptDecryption)
        #expect(lockedPreview.report.needsPassphrase)
        #expect(lockedPreview.output == nil)
        #expect(!lockedPreview.report.hasPlaintext)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == contentsBeforeInspection)

        let missingKeyPreview = try await PGPService.inspectEncryptedFile(encrypted, home: publicOnlyHome)
        #expect(!missingKeyPreview.report.canAttemptDecryption)
        #expect(missingKeyPreview.report.missingSecretKey)
        #expect(missingKeyPreview.recipientNames.values.contains("Cat Test <pgp@example.test>"))

        let unreadablePreview = try await PGPService.inspectEncryptedFile(source, home: personalHome)
        #expect(!unreadablePreview.report.canAttemptDecryption)
        #expect(unreadablePreview.report.invalidData)

        let missingKey = try await PGPService.decrypt(encrypted, home: publicOnlyHome)
        #expect(missingKey.output == nil)
        #expect(missingKey.report.missingSecretKey)
        #expect(missingKey.recipientNames.values.contains("Cat Test <pgp@example.test>"))

        let locked = try await PGPService.decrypt(encrypted, home: personalHome)
        #expect(locked.output == nil)
        #expect(locked.report.needsPassphrase)
        let decrypted = try await PGPService.decrypt(encrypted, passphrase: password, home: personalHome)
        let output = try #require(decrypted.output)
        #expect(output.lastPathComponent == "message (2).txt")
        #expect(try Data(contentsOf: output) == Data(contentsOf: source))
        #expect(try FileManager.default.attributesOfItem(atPath: output.path)[.posixPermissions] as? Int == 0o600)

        let armoredResult = try await PGPService.decrypt(first, passphrase: password, home: personalHome)
        let armoredOutput = try #require(armoredResult.output)
        #expect(try Data(contentsOf: armoredOutput) == Data(contentsOf: source))

        var corruptData = try Data(contentsOf: encrypted)
        corruptData[corruptData.count - 1] ^= 1
        let corruptFile = root.appendingPathComponent("corrupt.pgp")
        try corruptData.write(to: corruptFile)
        let corrupt = try await PGPService.decrypt(corruptFile, passphrase: password, home: personalHome)
        #expect(corrupt.output == nil)
        #expect(corrupt.report.integrityFailed)
        #expect(!corrupt.diagnostics.isEmpty)

        let otherIdentity = PGPKeyIdentity(name: "Test Signer", email: "signer@example.test")
        let signer = try await PGPService.generateKey(identity: otherIdentity, passphrase: password, expires: .oneYear, home: recipientHome)
        do {
            _ = try await PGPService.protect(binaryJob, options: PGPProtectionOptions(recipients: [id], signingKey: signer), home: recipientHome)
            Issue.record("Expected the OpenPGP engine to require the signing key passphrase")
        } catch PGPError.signingPassphraseRequired {
        }
        let signedFile = try await PGPService.protect(binaryJob, options: PGPProtectionOptions(
            recipients: [id], signingKey: signer, signingPassphrase: password
        ), home: recipientHome)
        let signed = try await PGPService.decrypt(signedFile, passphrase: password, home: personalHome)
        #expect(signed.output != nil)
        #expect(signed.report.signatures.first?.fingerprint == signer)
        #expect(signed.report.hasMissingSigner)

        let signatureFile = try #require(PGPEncryptionJob.make(files: [source], separately: false, format: .asc,
                                                              detachedSignature: true).first)
        let signature = try await PGPService.protect(signatureFile, options: PGPProtectionOptions(
            signingKey: signer, signingPassphrase: password
        ), home: recipientHome)
        #expect(try String(contentsOf: signature, encoding: .utf8).hasPrefix("-----BEGIN PGP SIGNATURE-----"))

        #expect(!PGPEncryptedFile.matches(signature))
        let verified = try await PGPService.verify(signature: signature, original: source, home: recipientHome)
        #expect(verified.first?.status == "valid")
        #expect(verified.first?.fingerprint == signer)
        #expect(try await PGPService.verify(signature: signature, original: source, home: personalHome).first?.status == "unknownSigner")
        #expect(try await PGPService.verify(signature: signature, original: exported, home: recipientHome).first?.status == "invalid")
        let detached = try #require(PGPEncryptionJob.make(files: [source], separately: false, detachedSignature: true).first)
        let binarySignature = try await PGPService.protect(detached, options: PGPProtectionOptions(
            signingKey: signer, signingPassphrase: password
        ), home: recipientHome)
        #expect(try await PGPService.verify(signature: binarySignature, original: source, home: recipientHome).first?.status == "valid")
        await #expect(throws: PGPError.self) { try await PGPService.verify(signature: exported, original: source, home: recipientHome) }

        let filePassword = "文件 password " + String(repeating: "x", count: 120)
        let symmetricFile = try await PGPService.protect(binaryJob, options: PGPProtectionOptions(password: filePassword), home: passwordHome)
        let symmetricPreview = try await PGPService.inspectEncryptedFile(symmetricFile, home: passwordHome)
        #expect(symmetricPreview.report.canAttemptDecryption)
        #expect(symmetricPreview.report.symmetric)
        #expect(symmetricPreview.report.needsPassphrase)
        let wrongPassword = try await PGPService.decrypt(symmetricFile, passphrase: "wrong password", home: personalHome)
        #expect(wrongPassword.output == nil)
        #expect(wrongPassword.report.symmetric)
        #expect(wrongPassword.report.needsPassphrase)
        let symmetric = try await PGPService.decrypt(symmetricFile, passphrase: filePassword, home: passwordHome)
        #expect(try Data(contentsOf: #require(symmetric.output)) == Data(contentsOf: source))

        let signerPublicKey = root.appendingPathComponent("signer.asc")
        try await PGPService.exportPublicKey(signer, to: signerPublicKey, home: recipientHome)
        try await PGPService.importKeys(from: signerPublicKey, home: personalHome)
        try await PGPService.importKeys(from: signerPublicKey, home: passwordHome)
        let secondSource = root.appendingPathComponent("second.txt")
        try Data("second file in ZIP".utf8).write(to: secondSource)
        let combined = try #require(PGPEncryptionJob.make(files: [source, secondSource], separately: false).first)
        let hybrid = try await PGPService.protect(combined, options: PGPProtectionOptions(
            recipients: [id, signer], signingKey: signer, signingPassphrase: password, password: filePassword, compressZIP: true
        ), home: recipientHome)
        for (home, passphrase) in [(personalHome, password), (recipientHome, password), (passwordHome, filePassword)] {
            let result = try await PGPService.decrypt(hybrid, passphrase: passphrase, home: home)
            let zip = try #require(result.output, Comment(rawValue: result.diagnostics))
            #expect(result.report.signatures.first?.fingerprint == signer)
            #expect(result.report.signatures.first?.statusKey == "Signature matches the key")
            #expect(result.report.recipientIDs.count == 2)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzip.arguments = ["-Z1", zip.path]
            let listing = Pipe()
            unzip.standardOutput = listing
            try unzip.run()
            let output = try listing.fileHandleForReading.readToEnd()
            let data = try #require(output)
            unzip.waitUntilExit()
            #expect(unzip.terminationStatus == 0)
            #expect(Set(String(decoding: data, as: UTF8.self).split(separator: "\n")) == ["./message.txt", "./second.txt"])
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".cat-pgp-") })
    }
}
