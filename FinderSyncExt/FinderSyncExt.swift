//
//  FinderSyncExt.swift
//  FinderSyncExt
//
//  Created by luke on 2026/4/6.
//

import Cocoa
import FinderSync
import OSLog
import AppKit

// MARK: - Logger

let finderLogger = Logger(
    subsystem: "Cat.FinderSyncExt",
    category: "FinderSyncExt"
)

// MARK: - FinderSync Extension

/// FinderSync Extension - 瘦 Extension 架构
/// 只负责菜单渲染和事件转发，不读取 SwiftData
final class FinderSyncExt: FIFinderSync, @unchecked Sendable {

    private var volumeObserver: MountedVolumeObserver?

    let connection = FinderConnection(messager: .shared)
    let icons = FinderMenuIcons()

    /// 当前菜单触发类型（工具栏 or 右键）
    private(set) var currentMenuKind: FIMenuKind = .contextualMenuForItems

    /// 快链路动作 id：主程序离线时仍可在扩展内完成的操作
    static let copyPathActionId = "copy-path"

    /// 「直接删除」动作 id：按住 Option 时跳过二次确认
    static let deleteDirectActionId = "delete-direct"

    // MARK: - Initialization

    override init() {
        super.init()

        finderLogger.info("FinderSyncExt launched from \(Bundle.main.bundlePath)")

        // 设置监听目录（全盘监听）
        setupObservingDirectories()

        connection.start { [weak self] config in self?.icons.preload(config) }
    }

    // MARK: - Directory Observing

    /// Register each mounted volume explicitly; filesystem ancestry alone is not
    /// a reliable observation boundary for Finder Sync across mount points.
    ///
    /// This is also what makes Finder redraw those volumes' sidebar icons with
    /// Cat's app icon (#158) — a trade-off, not an oversight: a sandboxed
    /// extension cannot read a volume root (`/Volumes` is readable, `/Volumes/<a
    /// volume>` is not), so it cannot discover the volume's contents to observe
    /// anything narrower. See specs/external-volumes-observation.md.
    private func setupObservingDirectories() {
        // Finder Sync requires an initial set during extension startup.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
        Task { @MainActor [weak self] in
            self?.volumeObserver = MountedVolumeObserver { directories in
                FIFinderSyncController.default().directoryURLs = directories
                finderLogger.info("Observing \(directories.count) filesystem roots")
            }
        }
    }

    // MARK: - Primary Finder Sync protocol methods

    override func beginObservingDirectory(at url: URL) {
        finderLogger.debug("beginObservingDirectoryAtURL: \(url.path)")
    }

    override func endObservingDirectory(at url: URL) {
        finderLogger.debug("endObservingDirectoryAtURL: \(url.path)")
    }

    /// Finder 会为观察范围内的每个项目回调这里，问它该显示什么徽章。
    ///
    /// Cat 不使用徽章，所以留空：扩展包里没有任何 badge 图（FinderSync 只认
    /// Resources 下的 `<id>.png` 散文件，不认 asset catalog），没有可设的标识。
    ///
    /// ⚠️ 这两行**不是**"外置盘图标变成 Cat 图标"的修复。#155 那个现象在这里
    /// 被误判过两次：25b69e8 把随机标识改成空串，b697cc3 改成干脆不调用 —— 两次
    /// 都没有解决，第二次还实测过"不调用时图标照旧"。真正的原因在观察根：Finder
    /// 会把扩展的图标画到每个**被当作根观察**的文件夹上，扩展则把每个卷根放进了
    /// `directoryURLs`，于是这些卷的侧边栏图标被重画（见 setupObservingDirectories）。
    /// 换成像"只观察卷内一级子目录"这种绕法行不通：沙盒下扩展读不到卷根。
    /// 别再往 badge 上找了。
    override func requestBadgeIdentifier(for url: URL) {
        // 故意留空，见上。
    }

    // MARK: - Menu and toolbar item support

    override var toolbarItemName: String {
        return "Cat"
    }

    override var toolbarItemToolTip: String {
        return AppLocalization.localized("Cat: Click for menu options")
    }

    override var toolbarItemImage: NSImage {
        let image = NSImage(named: "toolbar") ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// 构建并返回 Finder 上下文菜单
    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let start = DispatchTime.now()
        currentMenuKind = menuKind
        let menu = FinderMenuBuilder(target: self).buildMenu(for: menuKind)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        finderLogger.info("菜单构建耗时: \(ms, format: .fixed(precision: 1), privacy: .public)ms")
        return menu
    }
}
