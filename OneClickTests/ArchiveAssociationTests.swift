import Foundation
import Testing
@testable import OneClick

struct ArchiveAssociationTests {
    @Test func builtApplicationDeclaresEveryAssociableArchiveType() throws {
        let documents = try #require(Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        let viewerTypes = Set(documents.filter { $0["CFBundleTypeRole"] as? String == "Viewer" }
            .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
        #expect(Set(FileAssociationFormat.archives.map(\.typeID)).isSubset(of: viewerTypes))

        let imported = try #require(Bundle.main.infoDictionary?["UTImportedTypeDeclarations"] as? [[String: Any]])
        for format in FileAssociationFormat.archives where format.id != "ZIP" {
            let declaration = try #require(imported.first { $0["UTTypeIdentifier"] as? String == format.typeID })
            let tags = try #require(declaration["UTTypeTagSpecification"] as? [String: Any])
            #expect((tags["public.filename-extension"] as? [String])?.contains(format.id.lowercased()) == true)
        }
    }

    @Test func pgpAssociationUsesTheSameTypeAsTheDocumentHandler() throws {
        let documents = try #require(Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]])
        let types = try #require(documents.first { ($0["LSItemContentTypes"] as? [String])?.contains(PGPEncryptedFile.typeID) == true })
        #expect(types["CFBundleTypeRole"] as? String == "Viewer")
        #expect(FileAssociationFormat.pgp.map(\.typeID) == [PGPEncryptedFile.typeID])

        let imported = try #require(Bundle.main.infoDictionary?["UTImportedTypeDeclarations"] as? [[String: Any]])
        let declared = try #require(imported.first { $0["UTTypeIdentifier"] as? String == PGPEncryptedFile.typeID })
        let tags = try #require(declared["UTTypeTagSpecification"] as? [String: Any])
        let extensions = try #require(tags["public.filename-extension"] as? [String])
        #expect(Set(extensions) == PGPEncryptedFile.extensions)
    }
}
