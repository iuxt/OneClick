//
//  MenuService.swift
//  Cat
//
//  菜单配置构建服务：从 AppState 生成发往 Finder Extension 的 MenuConfigPayload。
//  版本号在这里维护，用于防重复和防乱序。
//

import Foundation

@MainActor
final class MenuService {
    /// 菜单版本号（防重复 / 防乱序）
    private var menuVersion = 0

    /// 从 AppState 实时构建菜单配置
    func buildConfig(from state: AppState) -> MenuConfigPayload {
        menuVersion += 1
        return MenuConfigPayload(
            version: menuVersion,
            actions: state.actions.filter(\.enabled).map { $0.toActionMenuItem() },
            apps: state.apps.map { $0.toAppMenuItem() },
            newFiles: state.newFiles.filter(\.enabled).map {
                NewFileMenuItem(id: $0.id, name: $0.displayName, ext: $0.ext, icon: $0.icon, appURL: $0.openApp?.path)
            },
            commonDirs: state.folderMenuItems,
            actionsCollapsed: state.foldActionsMenu,
            archivesCollapsed: state.foldArchivesMenu,
            appsCollapsed: state.foldAppsMenu,
            newFilesCollapsed: state.foldNewFileMenu,
            commonDirsCollapsed: state.foldCommonDirMenu,
            iconStyle: state.appIconStyle
        )
    }
}

extension AppState {
    /// Both menus must show the same destination for a given ID.
    var folderMenuItems: [CommonDirMenuItem] {
        guard showCommonDirs else { return [] }
        let groups = Dictionary(grouping: cdirs, by: \.displayName)
        return cdirs.map { folder in
            let name = folder.displayName
            let matches = groups[name] ?? []
            var title = name
            if matches.count > 1 {
                let parent = folder.url.deletingLastPathComponent().pathComponents
                let others = matches.filter { $0.id != folder.id }.map { $0.url.deletingLastPathComponent().pathComponents }
                var depth = 1
                while depth < parent.count && others.contains(where: { $0.suffix(depth) == parent.suffix(depth) }) {
                    depth += 1
                }
                let suffix = NSString.path(withComponents: Array(parent.suffix(depth)))
                title += " — " + (others.contains(parent) ? folder.url.path : suffix)
            }
            return CommonDirMenuItem(id: folder.id, name: title, icon: folder.icon, url: folder.url.path)
        }
    }
}
