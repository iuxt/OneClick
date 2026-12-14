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
                    .onChange(of: appState.showCommonDirs) { updateMenu() }
            }
            SettingsRow {
                SettingsSwitch("Collapse common folders menu", isOn: $appState.foldCommonDirMenu)
                    .disabled(!appState.showCommonDirs)
                    .onChange(of: appState.foldCommonDirMenu) { updateMenu() }
            }
        }

        SettingsCollection(
            title: "Added Folders",
            items: appState.cdirs,
            emptyTitle: "No Folders Added",
            emptyIcon: "folder",
            move: { source, destination in
                appState.cdirs.move(fromOffsets: source, toOffset: destination)
                appState.sync()
            }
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
                    guard let index = appState.cdirs.firstIndex(where: { $0.id == folder.id }) else { return }
                    appState.cdirs.remove(at: index)
                    appState.sync()
                    removal = SettingsRemoval(name: folder.displayName) { [appState] in
                        guard !appState.cdirs.contains(where: {
                            $0.id == folder.id || $0.url.standardizedFileURL == folder.url.standardizedFileURL
                        }) else { return }
                        appState.cdirs.insert(folder, at: min(index, appState.cdirs.count))
                        appState.sync()
                    }
                }
            }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.directory]) { result in
            switch result {
            case .success(let url):
                let folderURL = url.standardizedFileURL
                guard !appState.cdirs.contains(where: { $0.url.standardizedFileURL == folderURL }) else {
                    folderError = AppLocalization.localized("This folder has already been added.")
                    return
                }
                removal = nil
                appState.cdirs.append(CommonDir(
                    id: UUID().uuidString, name: folderURL.lastPathComponent, url: folderURL, icon: iconForDirectory(url: folderURL)
                ))
                appState.sync()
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

    private func updateMenu() {
        NotificationCenter.default.post(name: .menuConfigShouldUpdate, object: nil)
    }
}
