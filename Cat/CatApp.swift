//
//  CatApp.swift
//  Cat
//
//  Created by 李旭 on 2024/4/4.
//
import AppKit
import Foundation
import SwiftUI
import SwiftData

import FinderSync
import os.log

extension NSNotification.Name {
    static let openSettingsRequested = NSNotification.Name("Cat.openSettingsRequested")
}

@main
@available(macOS 27, *)
struct CatApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    @AppStorage(Key.showMenuBarExtra, store: .group) private var showMenuBarExtra = true

    @StateObject private var updateManager = UpdateManager()

    var body: some Scene {
        SettingsWindow(appState: appDelegate.runtime.state, inputMethods: appDelegate.runtime.inputMethods,
                       decryption: appDelegate.runtime.decryption)
            .defaultAppStorage(.group)
            .environmentObject(updateManager)
            .modelContainer(SharedDataManager.sharedModelContainer)

        // SettingsWindow receives open/reopen requests independently of this icon.
        MenuBarExtra(
            isInserted: $showMenuBarExtra
        ) {
            MenuBarView(onQuit: appDelegate.runtime.connection.sendQuit)
        } label: {
            CatMenuBarLabel()
        }
        .defaultAppStorage(.group)
        .menuBarExtraStyle(.window)
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    @AppLog(category: "AppDelegate")
    private var logger

    // Create the application services only after bootstrap has opened SwiftData.
    private(set) lazy var runtime = RCRuntime()
    private var openedFileDuringLaunch = false

    override init() {
        super.init()

        // 先把共享库打开：失败就带着原因退出，而不是等到 AppState 构造时才崩。
        // 这是启动路径上唯一一处主动打开容器的地方，其余访问都指望它先跑过。
        do {
            try SharedDataManager.bootstrap()
        } catch {
            StartupFailure.presentAndExit(error)
        }
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        logger.info("applicationDidFinishLaunching called")
        // Tests explicitly create the services/windows they exercise. A normal
        // launch here would open settings after 0.3s and cover their test window,
        // as well as start input method switching against real preferences.
        guard ProcessInfo.processInfo.environment["CAT_TESTING"] != "1" else { return }
        runtime.inputMethods.start()

        // 设置窗口打开策略。注意 Cat 是 LSUIElement 应用，启动时系统不会
        // 激活它（NSApp.isActive 恒为 false），无法用激活状态区分启动来源，
        // 改用两个显式信号：
        // - 扩展离线提示点击 → OpenConfiguration.environment 带 RC_QUIET_LAUNCH=1，
        //   外加 HintClickLaunch 时间戳（环境变量对已运行的 App 无效，见其注释）
        // - 开机自启 → 系统运行时长 < 3 分钟（实测 SMAppService 登录项与手动
        //   open 的 launchd 标签格式一致，环境变量无法区分，时长是唯一可用信号）
        // 其余（手动 open/双击、崩溃后重启）→ 打开设置窗口
        // App 已运行时再次 open 不会重跑本方法，由 applicationShouldHandleReopen
        // 接住，同样打开设置窗口
        // 时长判定仅在登录项开启时参与：用户没开自启就不存在"开机自启"场景，
        // 开机后手动打开的行为与任何时刻一致
        let processInfo = ProcessInfo.processInfo
        let isHintClickLaunch = processInfo.environment["RC_QUIET_LAUNCH"] == "1" || HintClickLaunch.isRecent()
        let isBootLaunch = LaunchAtLogin.isEnabled && processInfo.systemUptime < 180
        let willOpenSettings = !isHintClickLaunch && !isBootLaunch
        logger.info("launch decision: hintClick=\(isHintClickLaunch, privacy: .public) bootLaunch=\(isBootLaunch, privacy: .public) uptime=\(Int(processInfo.systemUptime), privacy: .public)s openSettings=\(willOpenSettings, privacy: .public)")
        if willOpenSettings {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if !self.openedFileDuringLaunch {
                    NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
                }
            }
        }

        // Cat 是菜单栏应用，Dock 里不该出现它。这件事由 Info.plist 的
        // `LSUIElement`（构建设置 `INFOPLIST_KEY_LSUIElement`）声明，进程从第一
        // 瞬间就是 agent —— 不再像以前那样先作为普通 App 启动、再在这里用
        // `setActivationPolicy(.accessory)` 补救：那条路要求本次启动走到这一行，
        // 而启动早期的失败路径（见 AppDelegate.init）和首启异常都会留下一个带
        // Dock 图标的普通 App。曾经读 `SHOW_IN_DOCK` 做开关，但没有任何代码写过
        // 那个键、设置页也没有开关，只有"看起来可配"的假象，一并删掉了。

        // 迁移旧的"开机登录"设置（修复前该开关只写入 UserDefaults，未真正注册登录项）
        migrateLegacyLaunchAtLoginSetting()

        runtime.connection.start()
        Task { @MainActor in
            for url in runtime.state.apps.map(\.url) {
                _ = await IconCache.shared.loadIcon(for: url)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    /// 用户在 App 已运行时再次打开（Finder 双击 / `open` 命令）：launch 流程不会
    /// 重跑，applicationDidFinishLaunching 不再执行——这正是"App 明明开着，
    /// 再点一次却什么都没发生"的原因。这里把它转成与首次手动启动一致的行为：
    /// 调出设置窗口。订阅方由 SettingsWindow scene 持有，不依赖菜单栏图标。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // 提示点击落在「App 已在运行 / 正在退出收尾」的窗口里时，系统忽略
        // RC_QUIET_LAUNCH 环境变量、只派发 reopen——时间戳是识别这种点击的唯一
        // 信号，此时保持静默，不把设置页弹出来
        if HintClickLaunch.isRecent() {
            logger.info("reopen suppressed: recent hint-click launch")
            return true
        }
        logger.info("reopen: hasVisibleWindows=\(flag, privacy: .public)")
        NotificationCenter.default.post(name: .openSettingsRequested, object: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["CAT_TESTING"] != "1" else { return }
        runtime.inputMethods.stop()
        runtime.connection.sendQuit()
        logger.info("applicationWillTerminate")
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedFileDuringLaunch = true
        let grouped = Dictionary(grouping: urls, by: PGPEncryptedFile.isCandidate)
        if let files = grouped[true] {
            Task { await runtime.decryption.openMessages(files) }
        }
        for url in grouped[false] ?? [] { runtime.archiveBrowser.open(url) }
    }

    /// 迁移旧的"开机登录"设置。
    /// 修复前该开关仅写入 UserDefaults("launchAtLogin")，并未真正调用 SMAppService 注册登录项。
    /// 若检测到旧值为开启，则补齐注册，并清除旧标记避免重复迁移。
    private func migrateLegacyLaunchAtLoginSetting() {
        let legacyKey = "launchAtLogin"
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: legacyKey) else { return }

        defaults.removeObject(forKey: legacyKey)

        if !LaunchAtLogin.isEnabled {
            LaunchAtLogin.isEnabled = true
        }
    }
}
