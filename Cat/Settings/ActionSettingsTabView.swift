import SwiftUI

struct ActionSettingsTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var confirmingRestore = false

    var body: some View {
        SettingsSection {
            SettingsRow {
                SettingsSwitch("Collapse actions menu", isOn: $appState.foldActionsMenu)
            }
        }

        ActionSettingsList(archives: false) {
            Button(AppLocalization.localized("Restore Defaults")) { confirmingRestore = true }
        }
        .alert(Text(appLocalized: "Restore Default Actions?"), isPresented: $confirmingRestore) {
            Button(AppLocalization.localized("Cancel"), role: .cancel) {}
            Button(AppLocalization.localized("Restore Defaults"), role: .destructive) {
                appState.resetActionItems(archives: false)
            }
        } message: {
            Text(appLocalized: "This resets which actions are enabled and restores their original order.")
        }
    }
}

struct ActionSettingsList<Actions: View>: View {
    @EnvironmentObject private var appState: AppState
    private func archiveGroup(_ item: RCAction) -> String? {
        guard archives else { return nil }
        if RCAction.destructiveArchiveIDs.contains(item.id) { return "Delete Originals After Success" }
        if item.id == RCAction.compressZipSeparately.id || item.id == RCAction.compressSevenZipSeparately.id {
            return "Separate Archives"
        }
        if item.id == RCAction.autoExtract.id { return "Extraction Options" }
        return "Common Actions"
    }

    let archives: Bool
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        SettingsCollection(
            title: "Menu Items",
            items: appState.actionItems(archives: archives),
            move: { appState.moveActions(from: $0, to: $1, archives: archives) },
            actions: actions,
            groupTitle: { archiveGroup($0) }
        ) { item, reordering in
            let destructive = RCAction.destructiveArchiveIDs.contains(item.id) || item.id == RCAction.deleteDirect.id
            let detail: String? = switch item.id {
            case RCAction.deleteDirect.id: AppLocalization.localized("Permanently deletes items without moving them to Trash.")
            case RCAction.copyPath.id: AppLocalization.localized("Shift for names only, Option for shell quoting.")
            default: nil
            }
            SettingsItemLabel(title: item.displayName, detail: detail) {
                Image(systemName: item.icon).foregroundStyle(destructive ? Color.orange : Color.secondary)
            }
            Spacer(minLength: 8)
            if !reordering {
                Toggle(item.displayName, isOn: Binding(
                    get: { appState.getActionItem(rid: item.id)?.enabled ?? item.enabled },
                    set: { appState.setActionItemEnabled(rid: item.id, enabled: $0) }
                ))
                .labelsHidden()
            }
        }
    }
}
