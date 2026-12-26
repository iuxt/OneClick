import Foundation

/// The app delegate owns one composition root for the lifetime of the host.
@MainActor
final class RCRuntime {
    let state: AppState
    let inputMethods: InputMethodService
    let decryption = PGPDecryptionWindowPresenter()
    let archiveBrowser: ArchiveBrowserPresenter
    let connection: HostConnection

    init(state: AppState = AppState(), inputMethods: InputMethodService = InputMethodService(),
         messaging: any HostMessaging = Messager.shared) {
        self.state = state
        self.inputMethods = inputMethods
        let actions = ActionService(state: state, permission: PermissionService(), confirmation: AlertDeleteConfirmation())
        archiveBrowser = ArchiveBrowserPresenter(extractArchive: actions.extractArchive)
        connection = HostConnection(state: state, messaging: messaging, handleClick: actions.handleClickEvent)
    }
}
