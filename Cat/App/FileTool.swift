import AppKit
import UniformTypeIdentifiers

/// Tools that work on an explicit selection, independently of the Finder extension.
enum FileTool: String, CaseIterable {
    case openArchive = "Open Archive…"
    case compress = "Compress Files…"
    case checksums = "Calculate Checksums…"
    case encrypt = "Sign/Encrypt with PGP…"
    case verify = "Verify PGP Signature…"
    case decrypt = "Open Encrypted Files…"

    var title: String { AppLocalization.localized(rawValue) }

    @MainActor
    func chooseFiles() async -> [URL] {
        let panel = makePanel()
        NSApp.activate(ignoringOtherApps: true)
        guard await panel.begin() == .OK else { return [] }
        return panel.urls
    }

    @MainActor
    func makePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = self == .compress
        panel.allowsMultipleSelection = self != .openArchive && self != .verify
        switch self {
        case .openArchive:
            panel.delegate = ArchiveFilter.shared
        case .verify:
            panel.allowedContentTypes = ["sig", "asc"].compactMap { UTType(filenameExtension: $0) }
        case .decrypt:
            panel.allowedContentTypes = PGPEncryptedFile.extensions.union(["asc"]).compactMap {
                UTType(filenameExtension: $0)
            }
        default:
            break
        }
        return panel
    }

    // A type filter alone can't distinguish e.g. .7z.001 from unrelated .001 files.
    @MainActor
    private final class ArchiveFilter: NSObject, NSOpenSavePanelDelegate {
        static let shared = ArchiveFilter()

        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            url.hasDirectoryPath || ArchiveFormat.suffix(for: url) != nil
        }
    }
}
