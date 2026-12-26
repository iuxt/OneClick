import Foundation

nonisolated enum FinderActionTargets {
    static func visible(_ id: String, trigger: MenuTrigger, selected: [URL]) -> Bool {
        let hasItems = trigger == .contextualItems && !selected.isEmpty
        if RCAction.archiveIDs.contains(id) {
            return hasItems && (!RCAction.archiveExtractionIDs.contains(id)
                || selected.allSatisfy { !$0.hasDirectoryPath && ArchiveFormat.suffix(for: $0) != nil })
        }
        switch id {
        case RCAction.moveToID, RCAction.copyToID, "checksum": return hasItems
        case RCAction.pgpEncryptID: return hasItems && !selected.contains(where: \.hasDirectoryPath)
        case "airdrop": return !selected.isEmpty && (trigger == .contextualItems || trigger == .toolbar) && !selected.contains(where: \.hasDirectoryPath)
        case "delete-direct": return canDelete(trigger: trigger, hasSelection: !selected.isEmpty)
        case "hide", "unhide": return canSetHidden(trigger: trigger)
        default: return true
        }
    }

    static func clipboardText(_ paths: [String], namesOnly: Bool = false, shellQuoted: Bool = false) -> String? {
        guard !paths.isEmpty else { return nil }
        let values = namesOnly ? paths.map { ($0 as NSString).lastPathComponent } : paths
        if shellQuoted {
            return values.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        }
        return values.joined(separator: "\n")
    }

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
