import Foundation

/// The app delegate owns one composition root for the lifetime of the host.
@MainActor
final class RCRuntime {
    let state: AppState
    let inputMethods: InputMethodService
    let decryption = PGPDecryptionWindowPresenter()
    let archiveBrowser: ArchiveBrowserPresenter
    let connection: HostConnection
    let actions: ActionService

    init(state: AppState = AppState(), inputMethods: InputMethodService = InputMethodService(),
         messaging: any HostMessaging = Messager.shared) {
        self.state = state
        self.inputMethods = inputMethods
        actions = ActionService(state: state, permission: PermissionService(), confirmation: AlertDeleteConfirmation())
        archiveBrowser = ArchiveBrowserPresenter(extractArchive: actions.extractArchive)
        connection = HostConnection(state: state, messaging: messaging, handleClick: actions.handleClickEvent)
    }

    func run(_ tool: FileTool) async {
        let urls = await tool.chooseFiles()
        guard !urls.isEmpty else { return }
        switch tool {
        case .openArchive:
            for url in urls { archiveBrowser.open(url) }
        case .compress:
            await actions.showArchives(urls.map(\.path), operation: .compress)
        case .checksums:
            await actions.showChecksums(urls.map(\.path))
        case .encrypt:
            await actions.showPGPEncryption(urls.map(\.path))
        case .verify:
            if let signature = urls.first { decryption.openVerification(signature) }
        case .decrypt:
            await decryption.openMessages(urls)
        }
    }
}
