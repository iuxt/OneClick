import SwiftUI
import UniformTypeIdentifiers

struct CommonDirsSettingTabView: View {
    @EnvironmentObject private var appState: AppState
    @Binding var removal: SettingsRemoval?
    @State private var choosingFolder = false
    @State private var folderError: String?

    var body: some View {
        SettingsSection {
            SettingsRow {
                SettingsSwitch("Enable common folders", isOn: $appState.showCommonDirs)
            }
            SettingsRow {
                SettingsSwitch("Collapse common folders menu", isOn: $appState.foldCommonDirMenu)
                    .disabled(!appState.showCommonDirs)
            }
        }

        if !appState.showCommonDirs && !appState.cdirs.isEmpty {
            HStack {
                Label(AppLocalization.localized("Saved folders are hidden from menus."), systemImage: "eye.slash")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(AppLocalization.localized("Enable Now")) { appState.showCommonDirs = true }
            }
        }

        SettingsCollection(
            title: "Added Folders",
            items: appState.cdirs,
            emptyTitle: "No Folders Added",
            emptyIcon: "folder",
            move: appState.moveCommonDirectories(from:to:)
        ) {
            Button(AppLocalization.localized("Add Folder"), systemImage: "plus") { choosingFolder = true }
                .buttonStyle(.borderedProminent)
        } row: { folder, reordering in
            SettingsItemLabel(title: folder.displayName, detail: folder.url.path) {
                Image(systemName: folder.icon.isEmpty ? "folder" : folder.icon)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !reordering {
                SettingsIconButton(title: "Remove Folder", symbol: "trash", subject: folder.displayName) {
                    guard let index = appState.removeCommonDirectory(id: folder.id) else { return }
                    removal = SettingsRemoval(name: folder.displayName) { [appState] in
                        appState.addCommonDirectory(folder, at: index)
                    }
                }
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.directory]) { result in
            switch result {
            case .success(let url):
                let folderURL = url.standardizedFileURL
                let folder = CommonDir(
                    id: UUID().uuidString, name: folderURL.lastPathComponent, url: folderURL, icon: iconForDirectory(url: folderURL)
                )
                guard appState.addCommonDirectory(folder) else {
                    folderError = AppLocalization.localized("This folder has already been added.")
                    return
                }
                removal = nil
            case .failure(let error):
                folderError = error.localizedDescription
            }
        }
        .alert(Text(appLocalized: "Add Folder"), isPresented: Binding(
            get: { folderError != nil }, set: { if !$0 { folderError = nil } }
        )) {
            Button(AppLocalization.localized("OK"), role: .cancel) { folderError = nil }
        } message: { Text(folderError ?? "") }
    }
}
