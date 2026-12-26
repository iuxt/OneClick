import AppKit
import SwiftData
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Cat

@MainActor
struct MenuBarLayoutTests {
    @Test func mainIconHasAnExplicitMenuBarSize() {
        let view = NSHostingView(rootView: CatMenuBarLabel())
        #expect(view.fittingSize == NSSize(width: 20, height: 20))
    }

    @Test func menuBarAssetHasNativeStatusBarSize() throws {
        let image = try #require(NSImage(named: "MenuBar"))
        #expect(image.size == NSSize(width: 20, height: 20))
        #expect(image.isTemplate)
    }

    @Test func nativeMenuUsesShortcutsAndShowsOnlyEnabledNonemptyFolders() throws {
        let suite = "cat-menu-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try ModelContainer(
            for: AppEntity.self, ActionEntity.self, NewFileTypeEntity.self, CommonDirEntity.self,
            BookmarkEntity.self, DataVersion.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let state = AppState(configService: ConfigService(modelContext: ModelContext(container)), menuDefaults: defaults)
        let runtime = RCRuntime(state: state, inputMethods: InputMethodService(defaults: defaults))
        func makeMenu() -> NSMenu {
            let menu = NSHostingMenu(rootView: MenuBarView(runtime: runtime))
            menu.update()
            return menu
        }
        let folderTitle = AppLocalization.localized("Common Dir")
        state.showCommonDirs = true
        let menu = makeMenu()
        #expect(menu.item(withTitle: folderTitle) == nil)
        #expect(menu.item(withTitle: FileTool.openArchive.title)?.keyEquivalent == "o")
        #expect(menu.item(withTitle: AppLocalization.localized("Settings…"))?.keyEquivalent == ",")
        #expect(menu.item(withTitle: AppLocalization.localized("Quit"))?.keyEquivalent == "q")
        for tool in FileTool.allCases {
            #expect(menu.item(withTitle: tool.title) != nil)
        }
        state.addCommonDirectory(CommonDir(id: "a", name: "Example", url: URL(fileURLWithPath: "/tmp"), icon: "folder"))
        let populated = makeMenu()
        let submenu = try #require(populated.item(withTitle: folderTitle)?.submenu)
        #expect(submenu.items.map(\.title) == ["Example"])
        state.showCommonDirs = false
        #expect(makeMenu().item(withTitle: folderTitle) == nil)
    }

    @Test func filePickersMatchTheirOperations() throws {
        for tool in FileTool.allCases {
            let panel = tool.makePanel()
            #expect(panel.canChooseFiles)
            #expect(panel.canChooseDirectories == (tool == .compress))
            #expect(panel.allowsMultipleSelection == (tool != .openArchive && tool != .verify))
            if tool == .decrypt {
                for ext in ["pgp", "gpg", "asc"] {
                    let type = try #require(UTType(filenameExtension: ext))
                    #expect(panel.allowedContentTypes.contains(type))
                }
                #expect(!panel.allowedContentTypes.contains(.zip))
            }
        }
    }

    @Test func archivePickerAllowsNavigationAndRecognizesCompoundExtensions() throws {
        let panel = FileTool.openArchive.makePanel()
        let delegate = try #require(panel.delegate)
        let folder = URL(fileURLWithPath: "/tmp/example", isDirectory: true)
        #expect(delegate.panel?(panel, shouldEnable: folder) == true)
        for name in ["example.ZIP", "example.7z.001", "example.tar.gz"] {
            #expect(delegate.panel?(panel, shouldEnable: folder.appendingPathComponent(name)) == true)
        }
        for name in ["example.001", "example.txt", "example.zip.txt"] {
            #expect(delegate.panel?(panel, shouldEnable: folder.appendingPathComponent(name)) == false)
        }
    }
}
