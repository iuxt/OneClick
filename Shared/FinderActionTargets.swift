import Foundation

nonisolated enum FinderActionTargets {
    static func resolve(trigger: MenuTrigger, selected: [URL], container: URL?) -> [String] {
        // Finder can keep an unrelated window selection while targeting the sidebar.
        if trigger == .contextualContainer || trigger == .contextualSidebar {
            return container.map { [$0.path] } ?? []
        }
        return selected.map(\.path)
    }

    static func canDelete(trigger: MenuTrigger, hasSelection: Bool) -> Bool {
        hasSelection && (trigger == .contextualItems || trigger == .toolbar)
    }

    static func canSetHidden(trigger: MenuTrigger) -> Bool {
        trigger == .contextualItems || trigger == .contextualContainer
    }

    static func openApp(trigger: MenuTrigger, selected: [URL], container: URL?) -> [String] {
        let paths = resolve(trigger: trigger, selected: selected, container: container)
        if paths.isEmpty && trigger == .toolbar { return container.map { [$0.path] } ?? [] }
        return paths
    }
}
