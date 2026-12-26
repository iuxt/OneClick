import Foundation
import Testing
@testable import Cat

@MainActor
private final class FakeInputMethods: InputMethodProviding {
    var current = "english"
    var selected: [String] = []
    var delayed = false
    private let selections = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    func waitForSelection() async {
        // Other suites can occupy the main actor before the switch task even starts.
        for await _ in selections.stream { return }
    }

    func sources() -> [InputMethodSource] { [InputMethodSource(id: "english", name: "English"), InputMethodSource(id: "chinese", name: "Chinese")] }
    func currentID() -> String? { current }
    func select(_ id: String) -> Bool {
        selected.append(id)
        if !delayed { current = id }
        selections.continuation.yield(())
        return true
    }
}

@MainActor
struct InputMethodServiceTests {
    @Test func togglingAutomaticSwitchingPersistsWithoutChangingRules() throws {
        let name = "cat-input-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let service = InputMethodService(defaults: defaults, provider: FakeInputMethods())
        let rule = InputMethodRule(bundleID: "editor", name: "Editor", sourceID: "chinese")
        service.update { $0.setRule(rule) }
        for enabled in [true, false] {
            service.isEnabled = enabled
            let restored = InputMethodService(defaults: defaults, provider: FakeInputMethods())
            #expect(restored.isEnabled == enabled)
            #expect(restored.configuration.rules == [rule])
        }
    }

    @Test func restoringARuleKeepsNameOrderAndOneEntryPerApp() {
        var config = InputMethodConfiguration()
        let editor = InputMethodRule(bundleID: "edit", name: "Editor", sourceID: "english")
        config.setRule(editor)
        config.setRule(InputMethodRule(bundleID: "chat", name: "Chat", sourceID: "chinese"))
        config.setRule(InputMethodRule(bundleID: "edit", name: "Editor", sourceID: "chinese"))
        #expect(config.rules.map(\.id) == ["chat", "edit"])
        #expect(config.target(for: "edit") == "chinese")
        config.rules.removeAll { $0.id == editor.id }
        config.setRule(editor)
        #expect(config.rules.last == editor)
        #expect(!config.enabled)
    }

    @Test func rulePriorityAndFallback() {
        var config = InputMethodConfiguration(enabled: true, defaultSourceID: "english", remember: true,
                                            rules: [InputMethodRule(bundleID: "editor", name: "Editor", sourceID: "chinese")],
                                            rememberedSources: ["editor": "english", "chat": "chinese"])
        #expect(config.target(for: "editor") == "chinese")
        #expect(config.target(for: "chat") == "chinese")
        #expect(config.target(for: "other") == "english")
        config.remember = false
        #expect(config.target(for: "chat") == "english")
        config.defaultSourceID = ""
        #expect(config.target(for: "other") == nil)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledSwitchDoesNotApplyToNextApplication() async throws {
        let name = "cat-input-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = FakeInputMethods()
        let service = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { false })
        service.update { $0.enabled = true; $0.rules = [InputMethodRule(bundleID: "editor", name: "Editor", sourceID: "chinese")] }
        service.activate(bundleID: "editor")
        service.activate(bundleID: "unconfigured")
        try await Task.sleep(for: .milliseconds(350))
        #expect(provider.selected.isEmpty)
        service.activate(bundleID: "editor")
        await provider.waitForSelection()
        #expect(provider.selected == ["chinese"])
        service.stop()
        let restored = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { false })
        #expect(restored.configuration.enabled)
        #expect(restored.configuration.target(for: "editor") == "chinese")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func completedSwitchDoesNotOverwriteManualChoice(delayed: Bool) async throws {
        let name = "cat-input-manual-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = FakeInputMethods()
        provider.delayed = delayed
        let service = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { false })
        defer { service.stop() }
        service.update { $0.enabled = true; $0.defaultSourceID = "chinese"; $0.remember = true }
        service.activate(bundleID: "editor")
        await provider.waitForSelection()
        try #require(provider.selected == ["chinese"])
        if delayed {
            provider.current = "chinese"
            service.sourceChanged(frontmostBundleID: "editor")
            #expect(service.configuration.rememberedSources.isEmpty)
        }
        provider.current = "english"
        try await Task.sleep(for: .milliseconds(380))
        #expect(provider.selected == ["chinese"])
        service.sourceChanged(frontmostBundleID: "editor")
        #expect(service.configuration.rememberedSources["editor"] == "english")
    }

    @Test(.timeLimit(.minutes(1))) func cancelledRetryCannotClearNextAppsSwitchState() async throws {
        let name = "cat-input-retry-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = FakeInputMethods()
        provider.delayed = true
        let service = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { false })
        defer { service.stop() }
        service.update { $0.enabled = true; $0.defaultSourceID = "chinese"; $0.remember = true }
        service.activate(bundleID: "editor")
        await provider.waitForSelection()
        try #require(!provider.selected.isEmpty)
        service.activate(bundleID: "chat")
        await Task.yield()
        service.sourceChanged(frontmostBundleID: "chat")
        #expect(service.configuration.rememberedSources["chat"] == nil)
    }

    @Test func disabledServiceNeverSwitches() async throws {
        let name = "cat-input-disabled-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = FakeInputMethods()
        let service = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { false })
        service.update { $0.defaultSourceID = "chinese" }
        service.activate(bundleID: "editor")
        try await Task.sleep(for: .milliseconds(300))
        #expect(provider.selected.isEmpty)
        service.stop()
    }

    @Test func secureInputPreventsSwitching() async throws {
        let name = "cat-input-secure-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let provider = FakeInputMethods()
        let service = InputMethodService(defaults: defaults, provider: provider, secureInputEnabled: { true })
        service.update { $0.enabled = true; $0.defaultSourceID = "chinese" }
        service.activate(bundleID: "editor")
        try await Task.sleep(for: .milliseconds(350))
        #expect(provider.selected.isEmpty)
        service.stop()
    }
}
