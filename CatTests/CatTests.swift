//
//  CatTests.swift
//  CatTests
//
//  Created by luke on 2026/4/6.
//

import Foundation
import Testing
@testable import Cat

struct CatTests {

    @Test func hostAndFinderExtensionUseMatchingIdentifiers() throws {
        let host = Bundle.main
        #expect(host.bundleIdentifier == "iuxt.cat")
        #expect(host.bundleIdentifier == SharedAppGroup.hostBundleIdentifier)
        #expect(SharedAppGroup.identifier == "group.iuxt.cat")
        let plugins = try #require(host.builtInPlugInsURL)
        let finder = try #require(Bundle(url: plugins.appendingPathComponent("FinderSyncExt.appex")))
        #expect(finder.bundleIdentifier == "iuxt.cat.FinderSyncExt")
        for bundle in [host, finder] {
            #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Cat")
        }
    }

}
