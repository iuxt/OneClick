import Foundation
import Testing
import SwiftData
@testable import OneClick

@MainActor
struct MenuCompatibilityTests {
    @Test func menuItemIdentitySurvivesEditing() {
        func checkIdentity<Item: Hashable>(_ original: Item, _ edited: Item) {
            #expect(original == edited)
            #expect(original.hashValue == edited.hashValue)
            var items: Set = [original]
            #expect(items.contains(edited))
            let inserted = items.insert(edited).inserted
            #expect(!inserted)
            let removed = items.remove(edited)
            #expect(removed == original && items.isEmpty)
            #expect([original: 1][edited] == 1)
        }

        var action = RCAction.copyPath
        action.enabled.toggle()
        action.idx += 1
        checkIdentity(RCAction.copyPath, action)
        var file = NewFile.txt
        file.name = "Edited"
        file.template = URL(fileURLWithPath: "/tmp/example.txt")
        checkIdentity(NewFile.txt, file)
    }

    @Test func archiveCollapseOptionSurvivesIPCAndDefaultsForOldPayloads() throws {
        let payload = MenuConfigPayload(archivesCollapsed: true)
        let encoded = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(MenuConfigPayload.self, from: encoded).archivesCollapsed)
        var oldPayload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        oldPayload.removeValue(forKey: "archivesCollapsed")
        let oldData = try JSONSerialization.data(withJSONObject: oldPayload)
        #expect(try !JSONDecoder().decode(MenuConfigPayload.self, from: oldData).archivesCollapsed)
    }

    @Test func oldAppPayloadKeepsBothMenusVisible() throws {
        let json = #"{"id":"terminal","name":"Terminal","icon":"terminal","tag":0,"appURL":"/Applications/Terminal.app"}"#
        let app = try JSONDecoder().decode(AppMenuItem.self, from: Data(json.utf8))
        #expect(app.showInToolbar)
        #expect(app.showInContextMenu)
        #expect(!app.opensNewInstance)
        #expect(app.opensContainingDir == nil)
    }

    @Test(arguments: [nil, true, false] as [Bool?], [false, true])
    func appOptionsSurvivePersistenceAndIPC(explicit: Bool?, toolbarVisible: Bool) throws {
        let container = try SwiftData.ModelContainer(
            for: AppEntity.self, ActionEntity.self, NewFileTypeEntity.self, CommonDirEntity.self,
            configurations: SwiftData.ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let service = ConfigService(modelContext: ModelContext(container))
        var app = OpenWithApp(appURL: URL(fileURLWithPath: "/Applications/Terminal.app"))
        app.opensContainingDir = explicit
        app.showInToolbar = toolbarVisible
        app.showInContextMenu = !toolbarVisible
        app.opensNewInstance = true
        try service.save(AppConfigData(apps: [app]))

        // Reload through the production mapping in a fresh context, so missing
        // ConfigService.load fields cannot be hidden by the original app value.
        let restored = try #require(ConfigService(modelContext: ModelContext(container)).load().apps.first)
        #expect(restored.id == app.id)
        #expect(restored.opensContainingDir == explicit)
        #expect(restored.showInToolbar == toolbarVisible)
        #expect(restored.showInContextMenu == !toolbarVisible)
        #expect(restored.opensNewInstance)
        let data = try JSONEncoder().encode(restored.toAppMenuItem())
        let decoded = try JSONDecoder().decode(AppMenuItem.self, from: data)
        #expect(decoded.opensContainingDir == explicit)
        #expect(decoded.showInToolbar == toolbarVisible)
        #expect(decoded.showInContextMenu == !toolbarVisible)
        #expect(decoded.opensNewInstance)
        #expect(decoded.isVisible(for: .toolbar) == toolbarVisible)
        #expect(decoded.isVisible(for: .contextualItems) == !toolbarVisible)
        #expect(decoded.isVisible(for: .contextualContainer) == !toolbarVisible)
        #expect(decoded.isVisible(for: .contextualSidebar) == !toolbarVisible)
    }
}
