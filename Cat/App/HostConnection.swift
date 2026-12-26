import Foundation

@MainActor
protocol HostMessaging: AnyObject {
    func onExtensionMessage(_ action: ExtensionToMainAction, handler: @escaping (Data?, Messager.Request?) -> Void)
    func start()
    func sendActionAck(for request: Messager.Request)
    func sendRunningNotification(to connectionID: UUID)
    func sendMenuConfig(_ config: MenuConfigPayload, to connectionID: UUID?)
    func sendQuitNotification()
}

extension Messager: HostMessaging {}

/// The transport owns reconnection. A new extension requests a snapshot,
/// then reports its version on each heartbeat to repair missed updates.
@MainActor
final class HostConnection {
    private let state: AppState
    private let messaging: any HostMessaging
    private let handleClick: (ClickEventPayload) async -> Void
    private let menu = MenuService()
    private var snapshot: MenuConfigPayload?
    private var started = false

    init(state: AppState, messaging: any HostMessaging, handleClick: @escaping (ClickEventPayload) async -> Void) {
        self.state = state
        self.messaging = messaging
        self.handleClick = handleClick
    }

    func start() {
        guard !started else { return }
        started = true
        state.onMenuChange = { [weak self] in
            guard let self else { return }
            snapshot = menu.buildConfig(from: state)
            sendSnapshot(to: nil)
        }
        messaging.onExtensionMessage(.click) { [weak self] data, request in
            guard let self, let request, let data,
                  let event = try? JSONDecoder().decode(ClickEventPayload.self, from: data) else { return }
            // Acknowledge receipt before starting potentially long-running work.
            messaging.sendActionAck(for: request)
            Task { @MainActor in await self.handleClick(event) }
        }
        messaging.onExtensionMessage(.requestConfig) { [weak self] _, request in
            guard let self, let request else { return }
            messaging.sendRunningNotification(to: request.connectionID)
            sendSnapshot(to: request.connectionID)
        }
        messaging.onExtensionMessage(.heartbeat) { [weak self] data, request in
            guard let self, let request else { return }
            messaging.sendRunningNotification(to: request.connectionID)
            // Legacy peers send a heartbeat with no payload.
            if let data, let version = try? JSONDecoder().decode(Int.self, from: data), version != snapshot?.version {
                sendSnapshot(to: request.connectionID)
            }
        }
        messaging.start()
    }

    private func sendSnapshot(to connectionID: UUID?) {
        let current = snapshot ?? menu.buildConfig(from: state)
        snapshot = current
        messaging.sendMenuConfig(current, to: connectionID)
    }

    func sendQuit() {
        messaging.sendQuitNotification()
    }
}
