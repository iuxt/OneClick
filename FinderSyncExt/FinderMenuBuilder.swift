import AppKit
import FinderSync
import OSLog

/// The extension remains the Objective-C target after this builder is released.
struct FinderMenuBuilder {
    let target: FinderSyncExt
    private var isHostAppRunning: Bool { target.connection.isHostAppRunning }

    func buildMenu(for menuKind: FIMenuKind) -> NSMenu {

        let menuKindLabel: String = {
            switch menuKind {
            case .contextualMenuForItems: return "右键菜单(选中项)"
            case .contextualMenuForContainer: return "右键菜单(空白处)"
            case .contextualMenuForSidebar: return "右键菜单(侧边栏)"
            case .toolbarItemMenu: return "工具栏按钮"
            default: return "其他(\(menuKind.rawValue))"
            }
        }()
        finderLogger.info("构建菜单，触发方式: \(menuKindLabel)")

        let menu = NSMenu(title: "Cat")
        // 关闭自动校验：FIFinderSync 的菜单跨进程交给 Finder 显示，跟踪循环在 Finder
        // 进程里执行，扩展侧的 validateMenuItem 不会被回调——启用状态必须在构建时
        // （menu(for:) 调用时刻）通过显式 isEnabled 定死。
        menu.autoenablesItems = false

        // 主程序离线时快链路项（复制路径）照常可用，其余项由 make*Item 置灰，
        // 菜单尾部追加说明。
        let offline = !isHostAppRunning

        // 如果缓存为空，触发请求并返回加载中的菜单
        guard let config = target.connection.cachedMenuConfig else {
            if offline {
                appendOfflineHint(menu, offline: true)
            } else {
                if !target.connection.menuTooLarge { target.connection.requestMenuConfig() }
                let message = target.connection.menuTooLarge ? "Menu too large. Disable some items in Cat." : "Cat (loading...)"
                menu.addItem(withTitle: AppLocalization.localized(message), action: nil, keyEquivalent: "").isEnabled = false
            }
            return menu
        }

        let archiveActions = config.actions.filter { RCAction.archiveIDs.contains($0.id) }
        let regularActions = config.actions.filter { !RCAction.archiveIDs.contains($0.id) }
        // 构建动作菜单
        if !regularActions.isEmpty {
            if config.actionsCollapsed {
                // 折叠：使用子菜单
                let actionsTitle = AppLocalization.localized("Actions")
                let actionsSubMenu = NSMenu(title: actionsTitle)
                actionsSubMenu.autoenablesItems = false
                for action in regularActions {
                    let item = makeActionItem(action)
                    actionsSubMenu.addItem(item)
                }
                let actionsItem = NSMenuItem(title: actionsTitle, action: nil, keyEquivalent: "")
                actionsItem.submenu = actionsSubMenu
                actionsItem.image = MenuSymbolIcon.image(named: "ellipsis.circle")
                menu.addItem(actionsItem)
            } else {
                // 不折叠：直接显示菜单项
                for action in regularActions {
                    let item = makeActionItem(action)
                    menu.addItem(item)
                }
            }
        }

        if !archiveActions.isEmpty {
            if config.archivesCollapsed {
                let title = AppLocalization.localized("Compression & Extraction")
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                for action in archiveActions { submenu.addItem(makeActionItem(action)) }
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = submenu
                item.image = MenuSymbolIcon.image(named: "archivebox")
                menu.addItem(item)
            } else {
                for action in archiveActions { menu.addItem(makeActionItem(action)) }
            }
        }

        // Apply the same per-app visibility to default and custom layouts.
        let visibleApps = config.apps.filter { $0.isVisible(for: target.getTriggerForMenuKind()) }
        if !visibleApps.isEmpty {
            if config.appsCollapsed {
                // 折叠：使用子菜单
                let appsTitle = AppLocalization.localized("Open With")
                let appsSubMenu = NSMenu(title: appsTitle)
                for app in visibleApps {
                    let item = makeAppItem(app)
                    appsSubMenu.addItem(item)
                }
                let appsItem = NSMenuItem(title: appsTitle, action: nil, keyEquivalent: "")
                appsItem.submenu = appsSubMenu
                appsItem.image = MenuSymbolIcon.image(named: "arrow.up.forward.app")
                menu.addItem(appsItem)
            } else {
                // 不折叠：直接显示菜单项
                for app in visibleApps {
                    let item = makeAppItem(app)
                    menu.addItem(item)
                }
            }
        }

        // 构建新建文件菜单
        if config.showsNewFileSubmenu {
            // 折叠：使用子菜单
            let newFilesTitle = AppLocalization.localized("New File")
            let newFilesSubMenu = NSMenu(title: newFilesTitle)
            for newFile in config.newFiles {
                let item = makeNewFileItem(newFile)
                newFilesSubMenu.addItem(item)
            }
            let newFilesItem = NSMenuItem(title: newFilesTitle, action: nil, keyEquivalent: "")
            newFilesItem.submenu = newFilesSubMenu
            newFilesItem.image = MenuSymbolIcon.image(named: "doc.badge.plus")
            menu.addItem(newFilesItem)
        } else {
            // 不折叠：直接显示菜单项
            for newFile in config.newFiles {
                let item = makeNewFileItem(newFile)
                menu.addItem(item)
            }
        }

        // 构建常用目录菜单
        if !config.commonDirs.isEmpty {
            if config.commonDirsCollapsed {
                // 折叠：使用子菜单
                let commonDirsTitle = AppLocalization.localized("Common Dirs")
                let commonDirsSubMenu = NSMenu(title: commonDirsTitle)
                for commonDir in config.commonDirs {
                    let item = makeCommonDirItem(commonDir)
                    commonDirsSubMenu.addItem(item)
                }
                let commonDirsItem = NSMenuItem(title: commonDirsTitle, action: nil, keyEquivalent: "")
                commonDirsItem.submenu = commonDirsSubMenu
                commonDirsItem.image = MenuSymbolIcon.image(named: "folder")
                menu.addItem(commonDirsItem)
            } else {
                // 不折叠：直接显示菜单项
                for commonDir in config.commonDirs {
                    let item = makeCommonDirItem(commonDir)
                    menu.addItem(item)
                }
            }
        }

        appendOfflineHint(menu, offline: offline)
        return menu
    }

    /// 主程序离线时在菜单尾部追加持灰说明（快链路项不受影响，仍可点击）。
    /// 两行提示均可点击：启动主程序（仅菜单栏常驻，不弹设置窗口）。
    private func appendOfflineHint(_ menu: NSMenu, offline: Bool) {
        guard offline else { return }
        menu.addItem(NSMenuItem.separator())
        let gray = [NSAttributedString.Key.foregroundColor: NSColor.secondaryLabelColor]
        let titles = [
            AppLocalization.localized("Cat is not running"),
            AppLocalization.localized("Restart Cat to restore the menu"),
        ]
        for title in titles {
            let item = menu.addItem(withTitle: "", action: #selector(FinderSyncExt.handleLaunchHostClick(_:)), keyEquivalent: "")
            item.attributedTitle = NSAttributedString(string: title, attributes: gray)
            item.target = target
        }
    }

    private func makeActionItem(_ action: ActionMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: action.name, action: #selector(FinderSyncExt.handleActionClick(_:)), keyEquivalent: "")
        item.tag = target.hashForAction(action)
        item.target = target
        // Another menu can be built before this item is invoked.
        let trigger = target.getTriggerForMenuKind()
        item.representedObject = trigger.rawValue
        // Replace the built-in copy icon for existing configurations too.
        let symbolName = action.id == FinderSyncExt.copyPathActionId && action.icon == "doc.on.doc"
            ? "rectangle.portrait.on.rectangle.portrait"
            : action.icon
        item.image = MenuSymbolIcon.image(named: symbolName)
        // 主程序离线时只有复制路径是快链路，其余动作需要主程序的授权与执行，置灰
        if !isHostAppRunning && action.id != FinderSyncExt.copyPathActionId {
            item.isEnabled = false
        }
        if action.id == RCAction.copyToID || action.id == RCAction.moveToID {
            let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
            let enabled = isHostAppRunning && trigger == .contextualItems && !selected.isEmpty
            item.isEnabled = enabled
            let folders = target.connection.cachedMenuConfig?.commonDirs ?? []
            if folders.isEmpty {
                item.title += "…"
            } else {
                let menu = NSMenu(title: action.name)
                menu.autoenablesItems = false
                func add(_ title: String, id: String? = nil) {
                    let child = menu.addItem(withTitle: title, action: item.action, keyEquivalent: "")
                    child.target = target
                    child.tag = item.tag
                    child.isEnabled = enabled
                    var data = ["trigger": trigger.rawValue]
                    data["destination"] = id
                    child.representedObject = data
                }
                for folder in folders { add(folder.name, id: folder.id) }
                menu.addItem(.separator())
                add(AppLocalization.localized("Choose Folder…"))
                item.action = nil
                item.submenu = menu
            }
        }
        if action.id == FinderSyncExt.deleteDirectActionId {
            let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
            item.isEnabled = isHostAppRunning && FinderActionTargets.canDelete(
                trigger: trigger, hasSelection: !selected.isEmpty)
        }
        if action.id == "hide" || action.id == "unhide" {
            item.isEnabled = isHostAppRunning && FinderActionTargets.canSetHidden(trigger: trigger)
        }
        if action.id == "checksum" {
            let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
            item.isEnabled = isHostAppRunning && target.currentMenuKind == .contextualMenuForItems && !selected.isEmpty
        }
        if action.id == RCAction.pgpEncryptID {
            let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
            item.isEnabled = isHostAppRunning && target.currentMenuKind == .contextualMenuForItems
                && !selected.isEmpty && !selected.contains(where: \.hasDirectoryPath)
        }
        if RCAction.archiveIDs.contains(action.id) {
            let selected = FIFinderSyncController.default().selectedItemURLs() ?? []
            let hasSelection = target.currentMenuKind == .contextualMenuForItems && !selected.isEmpty
            item.isEnabled = isHostAppRunning && hasSelection
            if RCAction.archiveExtractionIDs.contains(action.id) {
                item.isEnabled = item.isEnabled && selected.allSatisfy { ArchiveFormat.suffix(for: $0) != nil }
            }
        }
        return item
    }

    private func makeAppItem(_ app: AppMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: app.name, action: #selector(FinderSyncExt.handleAppClick(_:)), keyEquivalent: "")
        item.tag = target.hashForApp(app)
        item.target = target
        item.image = target.icons.cachedAppIcon(app: app, iconStyle: target.connection.cachedMenuConfig?.iconStyle)
        // 沙盒限制：扩展内 NSWorkspace.open 传递文件 URL 必触发 TCC 弹窗，
        // 离线快开不可行，维持与主程序一致的离线置灰
        if !isHostAppRunning {
            item.isEnabled = false
        }
        return item
    }

    private func makeNewFileItem(_ newFile: NewFileMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: newFile.name, action: #selector(FinderSyncExt.handleNewFileClick(_:)), keyEquivalent: "")
        item.tag = target.hashForNewFile(newFile)
        item.target = target
        if let appURL = newFile.appURL {
            item.image = target.icons.cachedOriginalAppIcon(app: AppMenuItem(id: newFile.id, name: newFile.name,
                                                               icon: newFile.icon, tag: 0, appURL: appURL))
        } else {
            item.image = target.icons.iconProvider.icon(for: newFile.ext, fallbackSymbol: newFile.icon)
        }
        item.image?.accessibilityDescription = newFile.name
        // 新建文件需要往目标目录写入，必须由主程序执行，离线置灰
        if !isHostAppRunning {
            item.isEnabled = false
        }
        return item
    }

    private func makeCommonDirItem(_ commonDir: CommonDirMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: commonDir.name, action: #selector(FinderSyncExt.handleCommonDirectorySelection(_:)), keyEquivalent: "")
        item.tag = target.hashForCommonDir(commonDir)
        item.target = target
        item.image = target.icons.loadIcon(named: commonDir.icon)
        // 打开目录需要主程序执行，离线置灰
        if !isHostAppRunning {
            item.isEnabled = false
        }
        return item
    }

}

// MARK: - NSMenu Extension

extension NSMenu {
    /// 添加菜单分组标题（带分隔符）
    func addSection(_ title: String) {
        let header = NSMenuItem.separator()
        self.addItem(header)

        let sectionHeader = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        sectionHeader.isEnabled = false
        self.addItem(sectionHeader)
    }

    /// 添加菜单分组标题（无分隔符，仅标题）
    func addSectionHeader(_ title: String) {
        let sectionHeader = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        sectionHeader.isEnabled = false
        self.addItem(sectionHeader)
    }
}
