//
//  RCBase.swift
//  Cat
//
//  Created by 李旭 on 2024/9/26.
//
import AppKit
import Foundation

protocol RCBase: Hashable, Identifiable, Codable {
    var id: String { get }
}

struct OpenWithApp: @MainActor RCBase {
    var id: String

    init(id: String = UUID().uuidString, appURL url: URL) {
        self.id = id
        self.url = url
        itemName = url.deletingPathExtension().lastPathComponent
    }

    var url: URL
    var itemName: String
    var inheritFromGlobalArguments = true
    var inheritFromGlobalEnvironment = true
    var arguments: [String] = []
    var environment: [String: String] = [:]
    /// 是否以新实例（新窗口）打开（对应 NSWorkspace.OpenConfiguration.createsNewApplicationInstance）
    var opensNewInstance = false
    /// 是否在 Finder 自定义工具栏菜单中显示
    var showInToolbar = true
    /// 是否在右键菜单中显示
    var showInContextMenu = true
    /// 选中文件交给该应用时是否改为打开所在目录（终端类行为）
    /// `nil` = 未手动设置，运行时按预设终端分类（AppPresets.terminalBundleIDs）兜底
    var opensContainingDir: Bool? = nil

    nonisolated var appName: String {
        FileManager.default.displayName(atPath: url.path)
    }

    nonisolated var name: String {
        itemName.isEmpty ? appName : itemName
    }
}

@MainActor
extension OpenWithApp {
    init?(bundleIdentifier identifier: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            return nil
        }
        self.init(appURL: url)
    }

    static var vscode: OpenWithApp? {
        // 尝试多个 VS Code 变体的 bundle identifier
        let identifiers = [
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
        ]
        if let id = identifiers.first(where: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return OpenWithApp(appURL: url)
        }
        // 回退：搜索常见路径
        let commonPaths = [
            "/Applications/Visual Studio Code.app",
            "/Applications/Visual Studio Code - Insiders.app",
            NSHomeDirectory() + "/Applications/Visual Studio Code.app",
        ]
        for path in commonPaths {
            if FileManager.default.fileExists(atPath: path) {
                return OpenWithApp(appURL: URL(fileURLWithPath: path))
            }
        }
        return nil
    }
    static let terminal = OpenWithApp(bundleIdentifier: "com.apple.Terminal")
    static var defaultApps: [OpenWithApp] {
        [
            .terminal,
            vscode,
        ].compactMap { $0 }
    }
}


// MARK: - Common Directory Icon Resolution

/// 根据目录路径返回对应的 SF Symbol 图标名称
/// 优先使用直接的路径拼接比较（不受 iCloud 重定向影响），FileManager API 作为补充
nonisolated func iconForDirectory(url: URL) -> String {
    let resolvedPath = url.resolvingSymlinksInPath().path
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser

    // 第一优先级：用户主目录下的标准子目录（直接路径拼接，不受 iCloud 影响）
    let userDirs: [(String, String)] = [
        ("Desktop", "desktopcomputer"),
        ("Documents", "doc"),
        ("Downloads", "arrow.down.circle"),
        ("Pictures", "photo"),
        ("Music", "music.note"),
        ("Movies", "film"),
        ("Library", "books.vertical"),
        ("Public", "person.2"),
        ("Sites", "globe"),
        ("Applications", "square.grid.2x2"),
    ]

    for (subPath, icon) in userDirs {
        if home.appendingPathComponent(subPath).resolvingSymlinksInPath().path == resolvedPath {
            return icon
        }
    }

    // 用户主目录
    if resolvedPath == home.resolvingSymlinksInPath().path {
        return "house.fill"
    }

    // 第二优先级：FileManager 标准目录（可能被 iCloud 重定向）
    let standardDirs: [(FileManager.SearchPathDirectory, String)] = [
        (.desktopDirectory, "desktopcomputer"),
        (.documentDirectory, "doc"),
        (.downloadsDirectory, "arrow.down.circle"),
        (.musicDirectory, "music.note"),
        (.moviesDirectory, "film"),
        (.picturesDirectory, "photo"),
        (.libraryDirectory, "books.vertical"),
    ]

    for (dir, icon) in standardDirs {
        if let standardURL = fm.urls(for: dir, in: .userDomainMask).first,
           standardURL.resolvingSymlinksInPath().path == resolvedPath {
            return icon
        }
    }

    // 系统级目录
    let systemPaths: [(String, String)] = [
        ("/Applications", "square.grid.2x2"),
        ("/System", "gearshape.2"),
        ("/Library", "building.columns"),
        ("/Users", "person.3"),
        ("/usr", "terminal"),
        ("/tmp", "clock"),
        ("/opt", "externaldrive"),
        ("/Volumes", "externaldrive"),
    ]

    for (sysPath, icon) in systemPaths {
        if URL(fileURLWithPath: sysPath).resolvingSymlinksInPath().path == resolvedPath {
            return icon
        }
    }

    // 默认图标
    return "folder"
}

// 常用目录
struct CommonDir: @MainActor RCBase {
    var id: String
    var name: String
    var url: URL
    var icon: String
    init(id: String, name: String, url: URL, icon: String) {
        self.id = id
        self.name = name
        self.url = url
        self.icon = icon
    }

    var displayName: String {
        switch id {
        case "desktop": return AppLocalization.localized("Desktop")
        case "documents": return AppLocalization.localized("Documents")
        case "downloads": return AppLocalization.localized("Downloads")
        case "applications": return AppLocalization.localized("Applications")
        case "home": return AppLocalization.localized("Home")
        default: return name
        }
    }
}

struct RCAction: @MainActor RCBase {
    static func == (lhs: RCAction, rhs: RCAction) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var id: String

    var name: String
    var enabled = true
    var idx: Int
    var icon: String

    init(id: String, name: String, enabled: Bool = true, idx: Int, icon: String) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.idx = idx
        self.icon = icon
    }
}


extension RCAction {

    nonisolated static let pgpEncryptID = "pgp-encrypt"
    nonisolated static let archiveExtractionIDs: Set<String> = ["extract", "auto-extract", "extract-and-delete"]
    nonisolated static let archiveIDs: Set<String> = archiveExtractionIDs.union([
        "compress", "compress-zip", "compress-7z", "compress-targz",
        "compress-zip-separately", "compress-7z-separately",
        "compress-zip-and-delete", "compress-7z-and-delete",
        "compress-zip-separately-and-delete", "compress-7z-separately-and-delete",
        "compress-zip-encrypted", "compress-7z-encrypted",
    ])
    nonisolated static let destructiveArchiveIDs: Set<String> = [
        "compress-zip-and-delete", "compress-7z-and-delete", "compress-zip-separately-and-delete",
        "compress-7z-separately-and-delete", "extract-and-delete",
    ]
    var isArchive: Bool { Self.archiveIDs.contains(id) }

    nonisolated static let copyToID = "copy-to"
    nonisolated static let moveToID = "move-to"
    static let copyTo = RCAction(id: copyToID, name: "Copy To", idx: 20, icon: "doc.on.doc")
    static let moveTo = RCAction(id: moveToID, name: "Move To", idx: 21, icon: "folder")
    static let copyPath = RCAction(id: "copy-path", name: "Copy Path", enabled: true, idx: 0, icon: "doc.on.doc")
    static let deleteDirect = RCAction(id: "delete-direct", name: "Delete Direct", enabled: true, idx: 1, icon: "trash")
    static let hideFileDir = RCAction(id: "hide", name: "Hide", enabled: false, idx: 2, icon: "eye.slash")
    static let unhideFileDir = RCAction(id: "unhide", name: "Unhide", enabled: false, idx: 3, icon: "eye")
    static let airdrop = RCAction(id: "airdrop", name: "AirDrop", enabled: false, idx: 4, icon: "paperplane")
    static let checksum = RCAction(id: "checksum", name: "File Checksums", enabled: true, idx: 5, icon: "number.square")
    static let compressZip = RCAction(id: "compress-zip", name: "Compress to ZIP", idx: 6, icon: "archivebox")
    static let compressSevenZip = RCAction(id: "compress-7z", name: "Compress to 7Z", idx: 7, icon: "archivebox")
    static let compressTarGzip = RCAction(id: "compress-targz", name: "Compress to TAR.GZ", idx: 8, icon: "archivebox")
    static let extract = RCAction(id: "extract", name: "Extract Here", idx: 9, icon: "shippingbox")
    // Retained for legacy action dispatch; excluded from the available menu actions.
    static let compressEncryptedZip = RCAction(id: "compress-zip-encrypted", name: "Compress to Encrypted ZIP…", idx: 9, icon: "lock.doc")
    static let compressEncryptedSevenZip = RCAction(id: "compress-7z-encrypted", name: "Compress to Encrypted 7Z…", idx: 10, icon: "lock.doc")
    static let compress = RCAction(id: "compress", name: "Compress…", idx: 10, icon: "archivebox")
    static let compressZipSeparately = RCAction(id: "compress-zip-separately", name: "Compress to Separate ZIPs", idx: 11, icon: "archivebox")
    static let compressSevenZipSeparately = RCAction(id: "compress-7z-separately", name: "Compress to Separate 7Zs", idx: 12, icon: "archivebox")
    static let compressZipAndDelete = RCAction(id: "compress-zip-and-delete", name: "Compress to ZIP and Delete Originals", enabled: false, idx: 13, icon: "exclamationmark.triangle")
    static let compressSevenZipAndDelete = RCAction(id: "compress-7z-and-delete", name: "Compress to 7Z and Delete Originals", enabled: false, idx: 14, icon: "exclamationmark.triangle")
    static let compressZipSeparatelyAndDelete = RCAction(id: "compress-zip-separately-and-delete", name: "Compress to Separate ZIPs and Delete Originals", enabled: false, idx: 15, icon: "exclamationmark.triangle")
    static let compressSevenZipSeparatelyAndDelete = RCAction(id: "compress-7z-separately-and-delete", name: "Compress to Separate 7Zs and Delete Originals", enabled: false, idx: 16, icon: "exclamationmark.triangle")
    static let extractAndDelete = RCAction(id: "extract-and-delete", name: "Extract and Delete Archive", enabled: false, idx: 17, icon: "exclamationmark.triangle")
    static let autoExtract = RCAction(id: "auto-extract", name: "Auto Extract", idx: 18, icon: "shippingbox")
    static let pgpEncrypt = RCAction(id: pgpEncryptID, name: "Sign/Encrypt with PGP…", idx: 19, icon: "lock.doc")

    static let all: [RCAction] = [
        .copyPath, .deleteDirect, .hideFileDir, .unhideFileDir, .airdrop, .checksum,
        .compressZip, .compressSevenZip, .compressTarGzip, .extract, .compress,
        .compressZipSeparately, .compressSevenZipSeparately,
        .compressZipAndDelete, .compressSevenZipAndDelete,
        .compressZipSeparatelyAndDelete, .compressSevenZipSeparatelyAndDelete,
        .extractAndDelete, .autoExtract, .pgpEncrypt, .copyTo, .moveTo,
    ]
}

// New File Type
struct NewFile: @MainActor RCBase {
    static func == (lhs: NewFile, rhs: NewFile) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var ext: String
    var name: String
    var enabled = true
    var idx: Int
    var icon: String
    var id: String
    var openApp: URL?
    var template: URL?

    init(ext: String, name: String, enabled: Bool = true, idx: Int, icon: String = "document", id: String = UUID().uuidString) {
        self.ext = ext
        self.name = name
        self.enabled = enabled
        self.idx = idx
        self.icon = icon
        self.id = id
    }
}


extension NewFile {
    static let all: [NewFile] = [.txt, .md, .json, .docx, .pptx, .xlsx, .pages, .key, .numbers]

    // `id` 必须逐字对上 `NewFileTypeEntity.createDefaultFileTypes()`。
    // 这几个字面量原本不传 id，于是全都取了 init 的默认值 `UUID()`——「恢复默认」
    // 写回数据库的就是一排随机 id，和种子数据对不上，`displayName` 查译文也就没了依据。
    //
    // icon 字段为 SF Symbol 名称，作为 NSWorkspace 获取失败时的 fallback
    static let json = NewFile(ext: ".json", name: "JSON", enabled: false, idx: 0, icon: "curlybraces", id: "json")
    static let txt = NewFile(ext: ".txt", name: "TXT", idx: 1, icon: "doc.text", id: "txt")
    static let md = NewFile(ext: ".md", name: "Markdown", idx: 2, icon: "doc.richtext", id: "md")
    static let docx = NewFile(ext: ".docx", name: "DOCX", idx: 3, icon: "doc.richtext.fill", id: "docx")
    static let pptx = NewFile(ext: ".pptx", name: "PPTX", idx: 4, icon: "rectangle.on.rectangle.fill", id: "pptx")
    static let xlsx = NewFile(ext: ".xlsx", name: "XLSX", idx: 5, icon: "tablecells", id: "xlsx")
    static let pages = NewFile(ext: ".pages", name: "Pages", idx: 6, icon: "doc.richtext", id: "pages")
    static let key = NewFile(ext: ".key", name: "Keynote", idx: 7, icon: "rectangle.on.rectangle", id: "key")
    static let numbers = NewFile(ext: ".numbers", name: "Numbers", idx: 8, icon: "tablecells", id: "numbers")
}

extension NewFile {
    /// 本地化显示名称。
    ///
    /// 内置类型按 id 取译文；用户自己添加的类型走 `name`，用户填的名字不该被翻译。
    /// 和 `RCAction.displayName`、`CommonDir.displayName` 是同一个模式——NewFile
    /// 此前是唯一没有这个属性的模型，所以「新建文件」子菜单在每个语言下都是英文原文。
    ///
    /// JSON / TXT / Markdown / Pages / Keynote / Numbers 刻意不进字符串目录：它们是
    /// 格式缩写和 Apple 产品名，各语言都不翻译，`localized` 查不到就回落到 key 本身，
    /// 正好是想要的显示文本。只有三个 Office 格式有各语言通用的描述性叫法。
    var displayName: String {
        if let original = Self.all.first(where: { $0.id == id }), name != original.name { return name }
        switch id {
        case "json": return AppLocalization.localized("JSON")
        case "txt": return AppLocalization.localized("TXT")
        case "md": return AppLocalization.localized("Markdown")
        case "docx": return AppLocalization.localized("DOCX")
        case "pptx": return AppLocalization.localized("PPTX")
        case "xlsx": return AppLocalization.localized("XLSX")
        case "pages": return AppLocalization.localized("Pages")
        case "key": return AppLocalization.localized("Keynote")
        case "numbers": return AppLocalization.localized("Numbers")
        default: return name
        }
    }
}

// MARK: - Menu Item Models for Extension Communication

/// Menu item for opening files with external applications
struct AppMenuItem: Codable {
    let id: String
    let name: String
    let icon: String
    let tag: Int
    let appURL: String?  // 应用路径，用于获取应用图标
    /// 是否以新实例打开（浏览器类 app 新开窗口而非新 tab）。
    /// 扩展端快链路直接打开 App 时需要这个字段。
    let opensNewInstance: Bool
    /// 是否在 Finder 自定义工具栏菜单中显示
    let showInToolbar: Bool
    /// 是否在右键菜单中显示
    let showInContextMenu: Bool
    /// 「选中文件时打开所在目录」显式开关；nil = 未手动设置（跟随预设终端分类）
    let opensContainingDir: Bool?

    init(id: String, name: String, icon: String, tag: Int, appURL: String? = nil, opensNewInstance: Bool = false,
         showInToolbar: Bool = true, showInContextMenu: Bool = true, opensContainingDir: Bool? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.tag = tag
        self.appURL = appURL
        self.opensNewInstance = opensNewInstance
        self.showInToolbar = showInToolbar
        self.showInContextMenu = showInContextMenu
        self.opensContainingDir = opensContainingDir
    }

    func isVisible(for trigger: MenuTrigger) -> Bool {
        trigger == .toolbar ? showInToolbar : showInContextMenu
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, tag, appURL, opensNewInstance
        case showInToolbar, showInContextMenu, opensContainingDir
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        icon = try values.decode(String.self, forKey: .icon)
        tag = try values.decode(Int.self, forKey: .tag)
        appURL = try values.decodeIfPresent(String.self, forKey: .appURL)
        opensNewInstance = try values.decodeIfPresent(Bool.self, forKey: .opensNewInstance) ?? false
        showInToolbar = try values.decodeIfPresent(Bool.self, forKey: .showInToolbar) ?? true
        showInContextMenu = try values.decodeIfPresent(Bool.self, forKey: .showInContextMenu) ?? true
        opensContainingDir = try values.decodeIfPresent(Bool.self, forKey: .opensContainingDir)
    }

}

/// Menu item for custom actions (copy path, delete, etc.)
struct ActionMenuItem: Codable {
    let id: String
    let name: String
    let icon: String
    let tag: Int

    init(id: String, name: String, icon: String, tag: Int) {
        self.id = id
        self.name = name
        self.icon = icon
        self.tag = tag
    }
}

/// Menu item for creating new files
struct NewFileMenuItem: Codable {
    static let customFileId = "__cat_custom_new_file"

    let id: String
    let name: String
    let ext: String
    let icon: String
    let appURL: String?

    init(id: String, name: String, ext: String, icon: String, appURL: String? = nil) {
        self.id = id
        self.name = name
        self.ext = ext
        self.icon = icon
        self.appURL = appURL
    }
}

/// Menu item for common directories
struct CommonDirMenuItem: Codable {
    let id: String
    let name: String
    let icon: String
    let url: String?  // 文件夹路径，用于获取文件夹图标

    init(id: String, name: String, icon: String, url: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
        self.url = url
    }
}

// MARK: - Conversion Extensions

extension RCAction {
    /// 本地化显示名称
    var displayName: String {
        switch id {
        case Self.copyToID: return AppLocalization.localized("Copy To")
        case Self.moveToID: return AppLocalization.localized("Move To")
        case "copy-path": return AppLocalization.localized("Copy Path")
        case "delete-direct": return AppLocalization.localized("Delete Direct")
        case "hide": return AppLocalization.localized("Hide")
        case "unhide": return AppLocalization.localized("Unhide")
        case "airdrop": return AppLocalization.localized("AirDrop")
        case "checksum": return AppLocalization.localized("File Checksums")
        case Self.pgpEncryptID: return AppLocalization.localized("Sign/Encrypt with PGP…")
        case "compress-zip": return AppLocalization.localized("Compress to ZIP")
        case "compress-7z": return AppLocalization.localized("Compress to 7Z")
        case "compress-zip-separately": return AppLocalization.localized("Compress to Separate ZIPs")
        case "compress-7z-separately": return AppLocalization.localized("Compress to Separate 7Zs")
        case "compress-zip-and-delete": return AppLocalization.localized("Compress to ZIP and Delete Originals")
        case "compress-7z-and-delete": return AppLocalization.localized("Compress to 7Z and Delete Originals")
        case "compress-zip-separately-and-delete": return AppLocalization.localized("Compress to Separate ZIPs and Delete Originals")
        case "compress-7z-separately-and-delete": return AppLocalization.localized("Compress to Separate 7Zs and Delete Originals")
        case "compress": return AppLocalization.localized("Compress…")
        case "compress-targz": return AppLocalization.localized("Compress to TAR.GZ")
        case "extract": return AppLocalization.localized("Extract Here")
        case "auto-extract": return AppLocalization.localized("Auto Extract")
        case "extract-and-delete": return AppLocalization.localized("Extract and Delete Archive")
        case "compress-zip-encrypted": return AppLocalization.localized("Compress to Encrypted ZIP…")
        case "compress-7z-encrypted": return AppLocalization.localized("Compress to Encrypted 7Z…")
        default: return name
        }
    }

    /// Convert RCAction to ActionMenuItem for the extension
    func toActionMenuItem() -> ActionMenuItem {
        return ActionMenuItem(
            id: id,
            name: displayName,
            icon: icon,
            tag: idx
        )
    }
}

extension OpenWithApp {
    /// Convert OpenWithApp to AppMenuItem for the extension
    func toAppMenuItem() -> AppMenuItem {
        return AppMenuItem(
            id: id,
            name: name,
            icon: "app",
            tag: 0,
            appURL: url.path,
            opensNewInstance: opensNewInstance,
            showInToolbar: showInToolbar,
            showInContextMenu: showInContextMenu,
            opensContainingDir: opensContainingDir
        )
    }
}
