//
//  ConfigService.swift
//  Cat
//
//  配置持久化服务：负责配置数据的读取、保存（SwiftData）。
//  与 AppState 分离：AppState 持有运行时状态（内存数组），ConfigService 负责持久化。
//

import Foundation
import SwiftData
import os.log

/// 配置数据快照（AppState 持有的内存配置）
struct AppConfigData: Codable {
    var apps: [OpenWithApp] = []
    var actions: [RCAction] = []
    var newFiles: [NewFile] = []
    var commonDirs: [CommonDir] = []
}

@MainActor
protocol ConfigFetching {
    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T]
}

extension ModelContext: ConfigFetching {}

@MainActor
final class ConfigService {
    @AppLog(category: "ConfigService")
    private var logger

    let modelContext: ModelContext
    let templateDirectory: URL
    private let reader: any ConfigFetching
    private var loadFailure: Error?

    // This service owns configuration writes. A reload or pending context changes
    // invalidates the baseline; failed transactions never advance it.
    private var lastSaved: AppConfigData?

    init(modelContext: ModelContext? = nil, reader: (any ConfigFetching)? = nil, templateDirectory: URL? = nil) {
        self.templateDirectory = templateDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Constants.templatesPath, isDirectory: true)
        let context = modelContext ?? ModelContext(SharedDataManager.sharedModelContainer)
        self.modelContext = context
        self.reader = reader ?? context
    }

    /// Never publish a partial snapshot or reconcile it against a recovered store.
    func load() throws -> AppConfigData {
        lastSaved = nil
        do {
            let data = try readConfiguration()
            if modelContext.hasChanges { try modelContext.save() }
            loadFailure = nil
            return data
        } catch {
            modelContext.rollback()
            loadFailure = error
            throw error
        }
    }

    /// The first menu after importing a backup must match the next launch.
    static func migratedActions(_ saved: [RCAction]) -> [RCAction] {
        let retired: Set<String> = ["compress-zip-encrypted", "compress-7z-encrypted"]
        var actions = saved.filter { !retired.contains($0.id) }
        guard !actions.isEmpty else { return [] }
        for index in actions.indices {
            let action = actions[index]
            if action.id == RCAction.moveToID && action.icon == "folder.badge.arrow.forward" {
                actions[index].icon = RCAction.moveTo.icon
            } else if RCAction.destructiveArchiveIDs.contains(action.id),
                      ["archivebox", "shippingbox", "archivebox.badge.arrow.trianglehead.2.clockwise"].contains(action.icon) {
                actions[index].icon = RCAction.extractAndDelete.icon
            }
        }

        // Append newly introduced actions once, preserving saved ordering and
        // disabled choices on subsequent loads.
        let newActions: [RCAction] = [
            .checksum, .compressZip, .compressSevenZip, .compressTarGzip, .extract, .compress,
            .compressZipSeparately, .compressSevenZipSeparately,
            .compressZipAndDelete, .compressSevenZipAndDelete,
            .compressZipSeparatelyAndDelete, .compressSevenZipSeparatelyAndDelete,
            .extractAndDelete, .autoExtract, .pgpEncrypt, .copyTo, .moveTo,
        ]
        for var action in newActions where !actions.contains(where: { $0.id == action.id }) {
            let last = actions.map(\.idx).max() ?? -1
            if last == Int.max {
                for index in actions.indices { actions[index].idx = index }
                action.idx = actions.count
            } else {
                action.idx = last + 1
            }
            actions.append(action)
        }
        return actions
    }

    private func readConfiguration() throws -> AppConfigData {
        // Read every category before making any migration changes.
        let savedApps = try reader.fetch(FetchDescriptor<AppEntity>(sortBy: [SortDescriptor(\.sortOrder)]))
        let savedActions = try reader.fetch(FetchDescriptor<ActionEntity>(sortBy: [SortDescriptor(\.sortOrder)]))
        let savedFiles = try reader.fetch(FetchDescriptor<NewFileTypeEntity>(sortBy: [SortDescriptor(\.sortOrder)]))
        let savedDirs = try reader.fetch(FetchDescriptor<CommonDirEntity>(sortBy: [SortDescriptor(\.sortOrder)]))

        var data = AppConfigData()
        data.apps = savedApps.map { entity in
            var app = OpenWithApp(id: entity.id, appURL: entity.url)
            app.itemName = entity.itemName
            app.inheritFromGlobalArguments = entity.inheritFromGlobalArguments
            app.inheritFromGlobalEnvironment = entity.inheritFromGlobalEnvironment
            app.arguments = entity.arguments
            app.environment = entity.environment
            app.opensNewInstance = entity.opensNewInstance
            app.showInToolbar = entity.showInToolbar
            app.showInContextMenu = entity.showInContextMenu
            app.opensContainingDir = entity.opensContainingDir
            return app
        }

        data.actions = Self.migratedActions(savedActions.map {
            RCAction(id: $0.id, name: $0.name, enabled: $0.isEnabled, idx: $0.sortOrder, icon: $0.icon)
        })
        var migrated = Dictionary(uniqueKeysWithValues: data.actions.map { ($0.id, $0) })
        for entity in savedActions {
            guard let action = migrated.removeValue(forKey: entity.id) else {
                modelContext.delete(entity)
                continue
            }
            if entity.icon != action.icon { entity.icon = action.icon }
            if entity.sortOrder != action.idx { entity.sortOrder = action.idx }
        }
        for action in migrated.values { modelContext.insert(ActionEntity(from: action)) }

        try enableNewlyBundledFileTypes(savedFiles)
        data.newFiles = savedFiles.map { entity in
            var file = NewFile(
                ext: entity.fileExtension,
                name: entity.name,
                enabled: entity.isEnabled,
                idx: entity.sortOrder,
                icon: entity.icon,
                id: entity.id
            )
            file.template = entity.templatePath.map { URL(fileURLWithPath: $0) }
            file.openApp = entity.openAppPath.map { URL(fileURLWithPath: $0) }
            return file
        }

        // CommonDirs（含旧图标自动修复）
        data.commonDirs = savedDirs.map { entity in
            _ = entity.migratePath()
            let resolvedIcon: String
            if entity.icon == "folder" || entity.icon.isEmpty {
                let newIcon = iconForDirectory(url: entity.path)
                entity.icon = newIcon
                resolvedIcon = newIcon
            } else {
                resolvedIcon = entity.icon
            }
            return CommonDir(
                id: entity.id,
                name: entity.name,
                url: entity.path,
                icon: resolvedIcon
            )
        }

        logger.debug("Load from SwiftData: \(data.apps.count) apps, \(data.actions.count) actions, \(data.newFiles.count) newFiles, \(data.commonDirs.count) commonDirs")
        return data
    }

    /// The previous release disabled these defaults because their templates were
    /// absent. Enable unchanged built-ins once when upgrading, then honor later
    /// disabled choices. Custom types, templates and app choices stay untouched.
    private func enableNewlyBundledFileTypes(_ files: [NewFileTypeEntity]) throws {
        guard !files.isEmpty else { return }
        let key = "built-in-document-templates-enabled"
        guard try modelContext.fetchCount(FetchDescriptor<DataVersion>(predicate: #Predicate { $0.key == key })) == 0 else { return }
        let newlyAvailable: Set<String> = ["docx", "pptx", "pages", "key", "numbers"]
        let defaults = NewFile.all.filter { newlyAvailable.contains($0.id) }
        for entity in files where !entity.isEnabled && entity.templatePath == nil && entity.openAppPath == nil {
            guard let original = defaults.first(where: { $0.id == entity.id }),
                  entity.fileExtension == original.ext, entity.name == original.name,
                  entity.icon == original.icon,
                  FileCreationPolicy.builtInTemplate(for: original.ext) != nil else { continue }
            entity.isEnabled = true
            entity.updatedAt = Date()
        }
        modelContext.insert(DataVersion(key: key, version: 1))
    }

    /// Reconcile stable IDs in place. Unchanged rows never become database writes.
    func save(_ data: AppConfigData) throws {
        if let loadFailure { throw loadFailure }
        if modelContext.hasChanges { lastSaved = nil }
        var oldTemplates = Set<String>()
        func rememberTemplate(_ entity: NewFileTypeEntity) {
            if let path = entity.templatePath { oldTemplates.insert(path) }
        }
        do {
            try modelContext.transaction {
                try reconcile(data.apps, previous: lastSaved?.apps, id: \.id, entityID: \AppEntity.id,
                              same: Self.sameApp, create: { AppEntity(from: $0, sortOrder: $1) }) { entity, app, index in
                    var changed = false
                    self.assign(entity, \.urlString, app.url.path(percentEncoded: false), changed: &changed)
                    self.assign(entity, \.itemName, app.name, changed: &changed)
                    self.assign(entity, \.inheritFromGlobalArguments, app.inheritFromGlobalArguments, changed: &changed)
                    self.assign(entity, \.inheritFromGlobalEnvironment, app.inheritFromGlobalEnvironment, changed: &changed)
                    if entity.arguments != app.arguments {
                        entity.argumentsData = try JSONEncoder().encode(app.arguments)
                        changed = true
                    }
                    if entity.environment != app.environment {
                        entity.environmentData = try JSONEncoder().encode(app.environment)
                        changed = true
                    }
                    self.assign(entity, \.sortOrder, index, changed: &changed)
                    self.assign(entity, \.opensNewInstance, app.opensNewInstance, changed: &changed)
                    self.assign(entity, \.showInToolbar, app.showInToolbar, changed: &changed)
                    self.assign(entity, \.showInContextMenu, app.showInContextMenu, changed: &changed)
                    self.assign(entity, \.opensContainingDir, app.opensContainingDir, changed: &changed)
                    if changed { entity.updatedAt = Date() }
                }
                try reconcile(data.actions, previous: lastSaved?.actions, id: \.id, entityID: \ActionEntity.id,
                              same: { $0.name == $1.name && $0.icon == $1.icon && $0.enabled == $1.enabled && $0.idx == $1.idx },
                              create: { action, _ in ActionEntity(from: action) }) { entity, action, _ in
                    var changed = false
                    self.assign(entity, \.name, action.name, changed: &changed)
                    self.assign(entity, \.icon, action.icon, changed: &changed)
                    self.assign(entity, \.isEnabled, action.enabled, changed: &changed)
                    self.assign(entity, \.sortOrder, action.idx, changed: &changed)
                    if changed { entity.updatedAt = Date() }
                }
                try reconcile(data.newFiles, previous: lastSaved?.newFiles, id: \.id, entityID: \NewFileTypeEntity.id,
                              same: Self.sameFile, create: { file, _ in NewFileTypeEntity(from: file) },
                              onDelete: rememberTemplate) { entity, file, _ in
                    if entity.templatePath != file.template?.path { rememberTemplate(entity) }
                    var changed = false
                    self.assign(entity, \.fileExtension, file.ext, changed: &changed)
                    self.assign(entity, \.name, file.name, changed: &changed)
                    self.assign(entity, \.icon, file.icon, changed: &changed)
                    self.assign(entity, \.isEnabled, file.enabled, changed: &changed)
                    self.assign(entity, \.sortOrder, file.idx, changed: &changed)
                    self.assign(entity, \.templatePath, file.template?.path, changed: &changed)
                    self.assign(entity, \.openAppPath, file.openApp?.path, changed: &changed)
                    if changed { entity.updatedAt = Date() }
                }
                try reconcile(data.commonDirs, previous: lastSaved?.commonDirs, id: \.id, entityID: \CommonDirEntity.id,
                              same: { $0.name == $1.name && $0.url == $1.url && $0.icon == $1.icon },
                              create: { directory, index in
                    let entity = CommonDirEntity(from: directory)
                    entity.sortOrder = index
                    return entity
                }) { entity, directory, index in
                    var changed = false
                    self.assign(entity, \.name, directory.name, changed: &changed)
                    self.assign(entity, \.pathString, directory.url.path, changed: &changed)
                    self.assign(entity, \.pathEncodingVersion, 1, changed: &changed)
                    self.assign(entity, \.icon, directory.icon, changed: &changed)
                    self.assign(entity, \.sortOrder, index, changed: &changed)
                    if changed { entity.updatedAt = Date() }
                }
                if modelContext.hasChanges { try modelContext.save() }
            }
            lastSaved = data
            if !oldTemplates.isEmpty {
                removeUnusedImports(oldTemplates, keeping: data.newFiles.compactMap(\.template))
            }
        } catch {
            lastSaved = nil
            modelContext.rollback()
            throw error
        }
    }

    /// Only retire paths previously committed by backup restore. Never sweep the
    /// template root, which also holds user-selected files and in-flight imports.
    private func removeUnusedImports(_ oldPaths: Set<String>, keeping templates: [URL]) {
        let fm = FileManager.default
        let root = templateDirectory
        func type(of url: URL) -> FileAttributeType? {
            (try? fm.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType
        }
        guard type(of: root) == .typeDirectory else { return }

        // An alias or a file inside a template package can keep the copy alive.
        var retained = Set<String>()
        for template in templates where template.isFileURL {
            var url = template.resolvingSymlinksInPath()
            while url.pathComponents.count > 1 {
                if !retained.insert(url.path.lowercased()).inserted { break }
                url.deleteLastPathComponent()
            }
        }
        for path in oldPaths {
            let item = URL(fileURLWithPath: path, isDirectory: false)
            let batch = item.deletingLastPathComponent()
            let name = batch.lastPathComponent
            guard batch.deletingLastPathComponent().path == root.path,
                  name.hasPrefix("import-"), UUID(uuidString: String(name.dropFirst("import-".count))) != nil,
                  UUID(uuidString: item.lastPathComponent) != nil,
                  type(of: batch) == .typeDirectory,
                  let kind = type(of: item), kind == .typeDirectory || kind == .typeRegular,
                  !retained.contains(item.resolvingSymlinksInPath().path.lowercased()) else { continue }
            do {
                try fm.removeItem(at: item)
                // rmdir only succeeds after the last sibling has gone.
                _ = rmdir(batch.path)
            } catch {
                logger.error("Could not remove unused template: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func reconcile<Value, Entity: PersistentModel>(
        _ values: [Value], previous: [Value]?, id: KeyPath<Value, String>, entityID: KeyPath<Entity, String>,
        same: (Value, Value) -> Bool, create: (Value, Int) -> Entity,
        onDelete: (Entity) -> Void = { _ in }, update: (Entity, Value, Int) throws -> Void
    ) throws {
        if let previous, previous.count == values.count,
           zip(previous, values).allSatisfy({ $0[keyPath: id] == $1[keyPath: id] && same($0, $1) }) { return }
        let baseline = Dictionary(uniqueKeysWithValues: (previous ?? []).enumerated().map {
            ($0.element[keyPath: id], (index: $0.offset, value: $0.element))
        })
        var remaining = Dictionary(uniqueKeysWithValues:
            try modelContext.fetch(FetchDescriptor<Entity>()).map { ($0[keyPath: entityID], $0) })
        for (index, value) in values.enumerated() {
            if let entity = remaining.removeValue(forKey: value[keyPath: id]) {
                if let old = baseline[value[keyPath: id]], old.index == index, same(old.value, value) { continue }
                try update(entity, value, index)
            } else {
                modelContext.insert(create(value, index))
            }
        }
        for entity in remaining.values {
            onDelete(entity)
            modelContext.delete(entity)
        }
    }

    // RCBase equality compares IDs only, so persistence must compare every stored field.
    private static func sameApp(_ a: OpenWithApp, _ b: OpenWithApp) -> Bool {
        a.url == b.url && a.itemName == b.itemName
            && a.inheritFromGlobalArguments == b.inheritFromGlobalArguments
            && a.inheritFromGlobalEnvironment == b.inheritFromGlobalEnvironment
            && a.arguments == b.arguments && a.environment == b.environment
            && a.opensNewInstance == b.opensNewInstance && a.showInToolbar == b.showInToolbar
            && a.showInContextMenu == b.showInContextMenu && a.opensContainingDir == b.opensContainingDir
    }

    private static func sameFile(_ a: NewFile, _ b: NewFile) -> Bool {
        a.ext == b.ext && a.name == b.name && a.icon == b.icon && a.enabled == b.enabled
            && a.idx == b.idx && a.template == b.template && a.openApp == b.openApp
    }

    private func assign<Entity: AnyObject, Value: Equatable>(
        _ entity: Entity, _ key: ReferenceWritableKeyPath<Entity, Value>, _ value: Value, changed: inout Bool
    ) {
        if entity[keyPath: key] != value {
            entity[keyPath: key] = value
            changed = true
        }
    }
}
