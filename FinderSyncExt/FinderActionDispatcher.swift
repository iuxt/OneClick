import AppKit
import FinderSync
import OSLog

extension FinderSyncExt {
    /// 点击离线提示：启动主程序。不带任何文档 URL，纯启动不受 TCC 文件弹窗限制；
    /// activates = false 不抢焦点。主程序对这种启动保持静默（不打开设置窗口），
    /// 识别信号见 HintClickLaunch。
    @objc func handleLaunchHostClick(_ sender: NSMenuItem) {
        let hostURL = Bundle.main.bundleURL
            .deletingLastPathComponent()   // PlugIns/
            .deletingLastPathComponent()   // Contents/
            .deletingLastPathComponent()   // Cat.app
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        // RC_QUIET_LAUNCH=1 只在「本次真的拉起新进程」时送达主程序；App 已在运行
        // （刚点过退出还没退完、或启动后菜单尚未刷新）时系统会忽略环境变量、只
        // 派发 reopen——所以同时写一个时间戳，主程序在两条路径上都能识别提示点击
        config.environment = ["RC_QUIET_LAUNCH": "1"]
        HintClickLaunch.mark()
        NSWorkspace.shared.openApplication(at: hostURL, configuration: config) { _, error in
            if let error {
                finderLogger.warning("Launch host app failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Menu Item Hash Functions

    func hashForAction(_ action: ActionMenuItem) -> Int {
        return "action_\(action.id)".hash
    }

    func hashForApp(_ app: AppMenuItem) -> Int {
        return "app_\(app.id)".hash
    }

    func hashForNewFile(_ newFile: NewFileMenuItem) -> Int {
        return "newfile_\(newFile.id)".hash
    }

    func hashForCommonDir(_ commonDir: CommonDirMenuItem) -> Int {
        return "commondir_\(commonDir.id)".hash
    }

    // MARK: - Menu Action Handlers

    @objc func handleActionClick(_ sender: NSMenuItem) {
        let optionPressed = NSEvent.modifierFlags.contains(.option)
        guard let config = connection.cachedMenuConfig,
              let action = config.actions.first(where: { hashForAction($0) == sender.tag }) else {
            finderLogger.warning("Action not found for tag: \(sender.tag)")
            return
        }

        finderLogger.debug("Action clicked: \(action.name) (id: \(action.id))")

        // 获取选中的文件/目录
        let selectedItems = FIFinderSyncController.default().selectedItemURLs() ?? []
        let transfer = sender.representedObject as? [String: String]
        guard let rawTrigger = transfer?["trigger"] ?? sender.representedObject as? String,
              let trigger = MenuTrigger(rawValue: rawTrigger) else { return }
        if (action.id == "hide" || action.id == "unhide") && !FinderActionTargets.canSetHidden(trigger: trigger) { return }
        if action.id == Self.deleteDirectActionId,
           !FinderActionTargets.canDelete(trigger: trigger, hasSelection: !selectedItems.isEmpty) { return }
        let itemPaths = FinderActionTargets.resolve(
            trigger: trigger, selected: selectedItems,
            container: FIFinderSyncController.default().targetedURL()
        )
        finderLogger.info("[Action] selectedItemURLs 返回 \(selectedItems.count) 个文件: \(itemPaths)")

        // 快链路：复制路径是纯剪贴板操作，扩展内直接完成（零 IPC）
        if action.id == Self.copyPathActionId {
            copyPathsLocally(itemPaths)
            return
        }

        let event = ClickEventPayload(
            itemId: action.id,
            itemType: .action,
            target: itemPaths,
            trigger: trigger,
            optionKeyPressed: action.id == Self.deleteDirectActionId && optionPressed,
            destinationID: transfer?["destination"]
        )
        connection.sendClickEvent(event)
    }

    /// 快链路：复制路径（主程序离线时仍可用）
    private func copyPathsLocally(_ itemPaths: [String]) {
        let modifiers = NSEvent.modifierFlags
        guard let text = FinderActionTargets.clipboardText(itemPaths, namesOnly: modifiers.contains(.shift),
                                                          shellQuoted: modifiers.contains(.option)) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func handleAppClick(_ sender: NSMenuItem) {
        finderLogger.debug("handleAppClick called with sender: \(sender.title), tag: \(sender.tag)")

        guard let config = connection.cachedMenuConfig,
              let app = config.apps.first(where: { hashForApp($0) == sender.tag }) else {
            finderLogger.warning("App not found for tag: \(sender.tag)")
            return
        }

        finderLogger.debug("App clicked: \(app.name) (id: \(app.id))")

        let selectedItems = FIFinderSyncController.default().selectedItemURLs() ?? []
        let itemPaths = FinderActionTargets.openApp(
            trigger: getTriggerForMenuKind(), selected: selectedItems,
            container: FIFinderSyncController.default().targetedURL()
        )
        finderLogger.info("[App] selectedItemURLs 返回 \(selectedItems.count) 个文件: \(itemPaths)")

        let event = ClickEventPayload(
            itemId: app.id,
            itemType: .app,
            target: itemPaths,
            trigger: getTriggerForMenuKind()
        )
        connection.sendClickEvent(event)
    }

    @objc func handleNewFileClick(_ sender: NSMenuItem) {
        guard let config = connection.cachedMenuConfig,
              let newFile = config.newFiles.first(where: { hashForNewFile($0) == sender.tag }) else {
            finderLogger.warning("NewFile not found for tag: \(sender.tag)")
            return
        }
        let itemId = newFile.id
        finderLogger.debug("NewFile clicked: \(newFile.name) (id: \(newFile.id))")

        let event = ClickEventPayload(
            itemId: itemId,
            itemType: .newFile,
            target: newFileTargetPaths(),
            trigger: getTriggerForMenuKind()
        )
        connection.sendClickEvent(event)
    }

    @objc func handleCommonDirectorySelection(_ sender: NSMenuItem) {
        guard let config = connection.cachedMenuConfig,
              let commonDir = config.commonDirs.first(where: { hashForCommonDir($0) == sender.tag }) else {
            finderLogger.warning("CommonDir not found for tag: \(sender.tag)")
            return
        }

        finderLogger.debug("CommonDir clicked: \(commonDir.name) (id: \(commonDir.id))")

        let event = ClickEventPayload(
            itemId: commonDir.id,
            itemType: .commonDir,
            target: commonDir.url.map { [$0] } ?? [],
            trigger: getTriggerForMenuKind()
        )
        connection.sendClickEvent(event)
    }

    // MARK: - Helper Methods

    /// 获取触发来源
    func getTriggerForMenuKind() -> MenuTrigger {
        switch currentMenuKind {
        case .toolbarItemMenu:
            return .toolbar
        case .contextualMenuForItems:
            return .contextualItems
        case .contextualMenuForContainer:
            return .contextualContainer
        case .contextualMenuForSidebar:
            return .contextualSidebar
        default:
            return .contextualItems
        }
    }

    private func newFileTargetPaths() -> [String] {
        if currentMenuKind == .contextualMenuForContainer || currentMenuKind == .contextualMenuForSidebar {
            return FIFinderSyncController.default().targetedURL().map { [$0.path] } ?? []
        }

        let selectedItems = FIFinderSyncController.default().selectedItemURLs() ?? []
        if !selectedItems.isEmpty {
            return selectedItems.map { $0.path }
        }

        if let targetURL = FIFinderSyncController.default().targetedURL() {
            return [targetURL.path]
        }

        return []
    }
}
