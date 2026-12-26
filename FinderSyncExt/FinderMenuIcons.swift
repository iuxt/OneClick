import AppKit
import OSLog

/// Only the main queue touches the cache. Workers build local dictionaries.
final class FinderMenuIcons: @unchecked Sendable {
    /// 图标内存缓存，避免每次构建菜单都重新创建 NSImage
    private var iconCache: [String: NSImage] = [:]

    /// 文件类型图标提供者
    let iconProvider = FileTypeIconProvider.shared

    /// 无效/旧版图标名 → SF Symbol 映射
    private let iconFallbackMap: [String: String] = [
        "icon-file-json": "curlybraces",
        "icon-file-txt": "doc.text",
        "icon-file-md": "doc.richtext",
        "icon-file-docx": "doc.richtext.fill",
        "icon-file-pptx": "rectangle.on.rectangle.fill",
        "icon-file-xlsx": "tablecells",
        "document": "doc",
        "apps.iphone.badge.checkmark": "square.grid.2x2",
    ]

    /// 处理菜单配置
    ///
    /// 注意：不要在这里清 iconCache。缓存键是图标名 / App 路径 / SF Symbol 名，
    /// 配置内容不变就不会脏。此前每次收到配置都 removeAll，而主程序曾每 10 秒随
    /// 心跳推送一次配置，下一次右键就得在 Finder 主线程同步重建全部 App 图标
    /// （NSWorkspace.icon(forFile:) 是磁盘查询），菜单弹出明显卡顿。
    func preload(_ config: MenuConfigPayload) {
        let apps = config.apps
        DispatchQueue.global(qos: .utility).async {
            AppPresets.prewarm(forAppPaths: apps.compactMap { $0.appURL })
            DispatchQueue.main.async {
                for app in apps { _ = AppPresets.simpleIcon(forAppPath: app.appURL) }
            }
        }
        preloadIcons(for: config)
    }

    /// 后台预热图标缓存
    ///
    /// 图标缓存是懒加载的：扩展每次重启后（重装、系统重启、Finder 回收进程）
    /// 首次构建菜单都要在 Finder 主线程同步执行 NSWorkspace.icon(forFile:)——
    /// LaunchServices 磁盘查询，每个 App 项几十毫秒，第一次右键明显偏慢。
    /// 这里在配置到达/更新时于后台把 App 图标先加载好，再一次性合并回缓存。
    ///
    /// 线程安全：iconCache 只在主线程读写，后台先把结果装进局部字典，回主线程
    /// 合并，无数据竞争。NSWorkspace.icon(forFile:) 官方文档标注为线程安全。
    private func preloadIcons(for config: MenuConfigPayload) {
        let apps = config.apps
        let newFiles = config.newFiles
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var warmed: [String: NSImage] = [:]
            for url in apps.compactMap(\.appURL) + newFiles.compactMap(\.appURL) {
                let key = "app:\(url)"
                let icon = NSWorkspace.shared.icon(forFile: url)
                if icon.size.width > 0 { warmed[key] = icon }
            }
            // 新建文件图标：iconProvider 首次构建会同步查询 NSWorkspace（实测首次 30-40ms），
            // 同样在后台预热，主线程只做合并
            let warmedFiles = newFiles.isEmpty
                ? [:]
                : FileTypeIconProvider.shared.computeWorkspaceIcons(forExts: newFiles.map { $0.ext })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for (key, icon) in warmed where self.iconCache[key] == nil {
                    self.iconCache[key] = icon
                }
                FileTypeIconProvider.shared.mergeWarmedIcons(warmedFiles)
                finderLogger.debug("图标预热完成: app \(warmed.count) 项, file \(warmedFiles.count) 项")
            }
        }
    }

    // MARK: - Icon Helpers

    /// 获取 App 图标（带缓存）
    func cachedAppIcon(app: AppMenuItem, iconStyle: Int?) -> NSImage? {
        let style = iconStyle.flatMap { RCAppIconStyle(rawValue: $0) } ?? .original
        switch style {
        case .none: return nil
        case .simple: return AppPresets.simpleIcon(forAppPath: app.appURL) ?? cachedOriginalAppIcon(app: app)
        case .original: return cachedOriginalAppIcon(app: app)
        }
    }

    func cachedOriginalAppIcon(app: AppMenuItem) -> NSImage? {
        if let appURL = app.appURL {
            let cacheKey = "app:\(appURL)"
            if let cached = iconCache[cacheKey] { return cached }
            let icon: NSImage
            if Thread.isMainThread {
                icon = MainActor.assumeIsolated { NSWorkspace.shared.icon(forFile: appURL) }
            } else {
                icon = DispatchQueue.main.sync { NSWorkspace.shared.icon(forFile: appURL) }
            }
            if icon.size.width > 0 {
                iconCache[cacheKey] = icon
                return icon
            }
        }
        if let icon = NSImage(named: app.icon) { return icon }
        return MenuSymbolIcon.image(named: app.icon)
    }

    /// 从 Assets 或 SF Symbol 加载图标（带缓存）
    func loadIcon(named iconName: String) -> NSImage? {
        let cacheKey = "load:\(iconName)"
        if let cached = iconCache[cacheKey] { return cached }
        if let icon = NSImage(named: iconName) {
            // Assets 位图不受系统外观影响，可以缓存
            iconCache[cacheKey] = icon
            return icon
        }
        // SF Symbol 兜底：MenuSymbolIcon 使用外观感知缓存。
        if let icon = MenuSymbolIcon.image(named: iconName) { return icon }
        if let fallback = iconFallbackMap[iconName] {
            return MenuSymbolIcon.image(named: fallback)
        }
        return nil
    }
}
