//
//  AppState.swift
//  Cat
//
//  运行时状态：持有配置数据的内存快照和菜单偏好设置。
//  配置持久化（SwiftData load/save）已抽到 ConfigService。
//

import Combine
import Foundation
import SwiftUI
import OSLog

@MainActor
final class AppState: ObservableObject, ActionStateProviding {
    @AppLog(category: "AppState")
    private var logger

    @Published private(set) var apps: [OpenWithApp] = []
    @Published private(set) var actions: [RCAction] = []
    @Published private(set) var newFiles: [NewFile] = []
    @Published private(set) var cdirs: [CommonDir] = []

    /// Called after a complete snapshot or preference change is visible to MenuService.
    var onMenuChange: (() -> Void)?

    // Read the same store that restore/reset writes. AppStorage outside a View
    // can retain a stale value after an external change to UserDefaults.
    private let menuDefaults: UserDefaults

    private func setMenuPreference(_ value: Any, forKey key: String) {
        objectWillChange.send()
        menuDefaults.set(value, forKey: key)
        onMenuChange?()
    }

    var foldAppsMenu: Bool {
        get { menuDefaults.object(forKey: "foldAppsMenu") as? Bool ?? false }
        set { setMenuPreference(newValue, forKey: "foldAppsMenu") }
    }

    var foldActionsMenu: Bool {
        get { menuDefaults.object(forKey: "foldActionsMenu") as? Bool ?? false }
        set { setMenuPreference(newValue, forKey: "foldActionsMenu") }
    }

    var foldArchivesMenu: Bool {
        get { menuDefaults.object(forKey: "foldArchivesMenu") as? Bool ?? false }
        set { setMenuPreference(newValue, forKey: "foldArchivesMenu") }
    }

    var foldNewFileMenu: Bool {
        get { menuDefaults.object(forKey: "foldNewFileMenu") as? Bool ?? true }
        set { setMenuPreference(newValue, forKey: "foldNewFileMenu") }
    }

    var foldCommonDirMenu: Bool {
        get { menuDefaults.object(forKey: "foldCommonDirMenu") as? Bool ?? true }
        set { setMenuPreference(newValue, forKey: "foldCommonDirMenu") }
    }

    var showCommonDirs: Bool {
        get { menuDefaults.object(forKey: "showCommonDirs") as? Bool ?? false }
        set { setMenuPreference(newValue, forKey: "showCommonDirs") }
    }

    var appIconStyle: Int {
        get { menuDefaults.object(forKey: "appIconStyle") as? Int ?? RCAppIconStyle.simple.rawValue }
        set { setMenuPreference(newValue, forKey: "appIconStyle") }
    }

    /// 配置持久化服务
    private let configService: ConfigService
    private let management: SettingsManagementService

    private var snapshot: AppConfigData {
        AppConfigData(apps: apps, actions: actions, newFiles: newFiles, commonDirs: cdirs)
    }

    func exportSettings(to url: URL) async throws {
        try await management.export(snapshot, to: url)
    }

    func restoreSettings(from url: URL) async throws {
        applyConfiguration(try await management.restore(from: url))
    }

    func resetSettings() throws {
        applyConfiguration(try management.reset())
    }

    /// Layout toggles that used to live in `UserDefaults.standard`.
    ///
    /// Listed by name because the migration has to find them in the old store, and
    /// because renaming one without updating this list would silently strand the
    /// user's value there.
    nonisolated static let layoutToggleKeys = [
        "foldAppsMenu", "foldActionsMenu", "foldNewFileMenu", "foldCommonDirMenu", "showCommonDirs",
    ]

    /// Moves the layout toggles into the shared group, once.
    ///
    /// Splitting these across two stores is the defect this fixes. It needs a
    /// migration rather than a plain store swap because the old values would
    /// otherwise become invisible and every switch would fall back to its
    /// declaration default. "Enable common folders" going back to off is the one
    /// that bites: it empties `payload.commonDirs`, so any custom menu referencing a
    /// common folder stops resolving and the whole custom layout reverts.
    ///
    /// Takes both stores explicitly so a test can drive it with throwaway suites
    /// rather than the real ones.
    nonisolated static func migrateLayoutToggles(from old: UserDefaults, to new: UserDefaults) {
        for key in layoutToggleKeys {
            guard new.object(forKey: key) == nil, let existing = old.object(forKey: key) else { continue }
            new.set(existing, forKey: key)
            old.removeObject(forKey: key)
        }
    }

    init(configService: ConfigService? = nil, menuDefaults: UserDefaults? = nil) {
        self.configService = configService ?? ConfigService()
        self.menuDefaults = menuDefaults ?? .group
        self.management = SettingsManagementService(config: self.configService, defaults: self.menuDefaults)
        if menuDefaults == nil { Self.migrateLayoutToggles(from: .standard, to: self.menuDefaults) }
        // SharedDataManager commits defaults before exposing its container.
        refresh()
    }

    // MARK: - Apps

    @MainActor func deleteApp(index: Int) {
        apps.remove(at: index)
        persist()
    }

    @MainActor func addApp(item: OpenWithApp) {
        logger.debug("start add app")
        apps.append(item)

        persist()
    }

    @MainActor func moveApps(from source: IndexSet, to destination: Int) {
        apps.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    @MainActor
    func updateApp(id: String, itemName: String, arguments: [String], environment: [String: String], opensNewInstance: Bool = false, opensContainingDir: Bool? = nil) {
        if let index = apps.firstIndex(where: { $0.id == id }) {
            var updatedApp = apps[index]
            updatedApp.itemName = itemName
            updatedApp.arguments = arguments
            updatedApp.environment = environment
            updatedApp.opensNewInstance = opensNewInstance
            updatedApp.opensContainingDir = opensContainingDir
            apps[index] = updatedApp
            persist()
        }
    }

    /// 更新某个应用在工具栏/右键菜单中的可见性（应用列表行的两个开关）
    @MainActor
    func updateAppVisibility(id: String, showInToolbar: Bool, showInContextMenu: Bool) {
        if let index = apps.firstIndex(where: { $0.id == id }) {
            var updatedApp = apps[index]
            updatedApp.showInToolbar = showInToolbar
            updatedApp.showInContextMenu = showInContextMenu
            apps[index] = updatedApp
            persist()
        }
    }

    /// 更新某个应用的「选中文件时打开所在目录」开关（`nil` 恢复为跟随预设终端分类）
    @MainActor
    func updateAppOpensContainingDir(id: String, value: Bool?) {
        if let index = apps.firstIndex(where: { $0.id == id }) {
            var updatedApp = apps[index]
            updatedApp.opensContainingDir = value
            apps[index] = updatedApp
            persist()
        }
    }

    func getAppItem(rid: String) -> OpenWithApp? {
        return apps.first { rid == $0.id }
    }

    func getFileType(rid: String) -> NewFile? {
        return newFiles.first(where: { nf in
            rid == nf.id
        })
    }

    // MARK: - NewFiles

    @MainActor func deleteNewFile(id: String) {
        newFiles.removeAll { $0.id == id }
        persist()
    }

    @MainActor func addNewFile(_ item: NewFile) {
        logger.debug("start add new file type")
        newFiles.append(item)

        persist()
    }

    @MainActor func moveNewFiles(from source: IndexSet, to destination: Int) {
        newFiles.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    func updateNewFile(_ file: NewFile) {
        guard let index = newFiles.firstIndex(where: { $0.id == file.id }) else { return }
        newFiles[index] = file
        persist()
    }

    func setNewFileEnabled(id: String, enabled: Bool) {
        guard var file = getFileType(rid: id), file.enabled != enabled else { return }
        file.enabled = enabled
        updateNewFile(file)
    }

    // MARK: - Common directories

    @discardableResult
    func addCommonDirectory(_ folder: CommonDir, at index: Int? = nil) -> Bool {
        guard !cdirs.contains(where: {
            $0.id == folder.id || $0.url.standardizedFileURL == folder.url.standardizedFileURL
        }) else { return false }
        cdirs.insert(folder, at: min(max(0, index ?? cdirs.count), cdirs.count))
        persist()
        return true
    }

    func removeCommonDirectory(id: String) -> Int? {
        guard let index = cdirs.firstIndex(where: { $0.id == id }) else { return nil }
        cdirs.remove(at: index)
        persist()
        return index
    }

    func moveCommonDirectories(from source: IndexSet, to destination: Int) {
        cdirs.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    // MARK: - Actions

    func getActionItem(rid: String) -> RCAction? {
        actions.first(where: { rcAtion in
            rcAtion.id == rid
        })
    }

    func setActionItemEnabled(rid: String, enabled: Bool) {
        guard let index = actions.firstIndex(where: { $0.id == rid }), actions[index].enabled != enabled else { return }
        actions[index].enabled = enabled
        persist()
    }

    @MainActor func moveActions(from source: IndexSet, to destination: Int) {
        actions.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    @MainActor func resetActionItems() {
        actions = RCAction.all
        persist()
    }

    /// Reorder only the visible category, retaining every other category's slots.
    @MainActor func moveActions(from source: IndexSet, to destination: Int, archives: Bool) {
        let slots = actions.indices.filter { isActionInList(actions[$0], archives: archives) }
        var items = slots.map { actions[$0] }
        items.move(fromOffsets: source, toOffset: destination)
        for (slot, item) in zip(slots, items) { actions[slot] = item }
        for index in actions.indices { actions[index].idx = index }
        persist()
    }

    @MainActor func resetActionItems(archives: Bool) {
        // Replace this category in place. Finder displays PGP among regular actions,
        // even though its switch lives on a separate settings page.
        var defaults = RCAction.all.filter { isActionInList($0, archives: archives) }.makeIterator()
        var restored = actions.compactMap { action in
            isActionInList(action, archives: archives) ? defaults.next() : action
        }
        // Older configurations may be missing some built-in actions.
        while let action = defaults.next() { restored.append(action) }
        actions = restored
        persist()
    }

    func actionItems(archives: Bool) -> [RCAction] {
        actions.filter { isActionInList($0, archives: archives) }
    }

    private func isActionInList(_ action: RCAction, archives: Bool) -> Bool {
        action.id != RCAction.pgpEncryptID && action.isArchive == archives
    }

    @MainActor func resetFiletypeItems() {
        newFiles = NewFile.all
        persist()
    }

    @Published private(set) var loadError: String?

    @MainActor func refresh() {
        do {
            applyConfiguration(try configService.load())
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            logger.error("Could not load settings: \(error.localizedDescription)")
        }
    }

    /// Apply a snapshot only after SettingsManagementService has committed it.
    func applyConfiguration(_ data: AppConfigData) {
        apps = data.apps
        actions = data.actions
        newFiles = data.newFiles
        cdirs = data.commonDirs
        lastSaveError = nil
        onMenuChange?()
    }

    // MARK: - 持久化

    /// Set when the last write to SwiftData failed, cleared on the next success.
    ///
    /// Persistence failures used to be logged at `.info`, which never reaches the
    /// log store: a failed save looked exactly like a successful one, and the only
    /// symptom was a setting that had silently not been kept.
    @Published private(set) var lastSaveError: String?

    /// Dismisses the alert in the settings window and arms it for the next failure.
    @MainActor
    func clearSaveError() {
        lastSaveError = nil
    }

    /// Writes the in-memory configuration to SwiftData and tells the app to rebuild
    /// the menu from it.
    ///
    /// One entry point on purpose. Every mutation used to persist and notify by
    /// hand and the call sites disagreed about both halves: most dropped the error,
    /// and several skipped the notification entirely - adding an app, adding a file
    /// type, resetting either list and syncing common folders all stayed invisible
    /// until the next heartbeat. Doing both here means a mutation cannot get one
    /// without the other.
    ///
    /// Deliberately non-throwing; a failure lands in `lastSaveError` for the
    /// settings window to show, and is logged at `.error`.
    @MainActor
    private func persist() {
        guard loadError == nil else { return }
        reindexMenuItems()
        do {
            try configService.save(snapshot)
            lastSaveError = nil
        } catch {
            lastSaveError = error.localizedDescription
            logger.error("save error: \(error.localizedDescription)")
        }
        // Posted even when persisting failed: the menu is built from these in-memory
        // arrays, so suppressing it would leave the app and the menu disagreeing
        // about what is configured.
        onMenuChange?()
    }

    @MainActor
    private func reindexMenuItems() {
        actions = actions.enumerated().map { index, action in
            var action = action
            action.idx = index
            return action
        }
        newFiles = newFiles.enumerated().map { index, newFile in
            var newFile = newFile
            newFile.idx = index
            return newFile
        }
    }
}
