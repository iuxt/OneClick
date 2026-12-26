import Foundation
import Testing
@testable import Cat

struct UpdaterTests {
    @Test func releaseConfigurationRequiresSignedSparkleUpdates() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(info["SUFeedURL"] as? String == "https://github.com/iuxt/Cat/releases/latest/download/appcast.xml")
        let publicKey = try #require(info["SUPublicEDKey"] as? String)
        #expect(Data(base64Encoded: publicKey)?.count == 32)
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SURequireFeedBundleIdentifier"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUEnableAutomaticChecks"] as? Bool == false)
        #expect(info["CFBundleVersion"] as? String == info["CFBundleShortVersionString"] as? String)
    }
}
