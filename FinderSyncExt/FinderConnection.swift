import AppKit

/// Finder callbacks and verified message delivery are serialized on the main queue.
final class FinderConnection: @unchecked Sendable {
    private let messager: Messager
    private var session = FinderMenuSession()
    private var pendingAcks = PendingClickAcks()

    var cachedMenuConfig: MenuConfigPayload? { session.config }
    var menuTooLarge: Bool { session.tooLarge }
    var isHostAppRunning: Bool { session.activity.isActive() }

    init(messager: Messager) {
        self.messager = messager
    }

    func start(onConfig: @escaping (MenuConfigPayload) -> Void) {
        messager.onMainMessage(.menuConfig) { [weak self] data in
            guard let self, let config: MenuConfigPayload = messager.decode(data) else { return }
            if session.receive(config) { onConfig(config) }
        }
        messager.onMainMessage(.menuTooLarge) { [weak self] data in
            guard let self else { return }
            session.rejectOversizedMenu(version: messager.decode(data))
        }
        messager.onMainMessage(.running) { [weak self] data in
            guard let self, messager.decode(data, as: RunningPayload.self) != nil else { return }
            session.receiveHeartbeat()
        }
        messager.onMainMessage(.quit) { [weak self] _ in
            self?.session.disconnect()
        }
        // 点击事件确认：主程序已收到 click，取消 ack 超时提示
        messager.onMainMessage(.actionAck) { [weak self] data in
            guard let id = self?.messager.decode(data, as: UUID.self) else { return }
            self?.pendingAcks.finish(id)
        }
        messager.start()
        scheduleHeartbeat()
    }

    func requestMenuConfig() {
        messager.requestMenuConfig()
    }

    private func scheduleHeartbeat() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self else { return }
            messager.sendHeartbeat(menuVersion: session.version)
            scheduleHeartbeat()
        }
    }

    /// 发送点击事件：离线先提示；在线则等待 ack，超时无响应再提示
    func sendClickEvent(_ event: ClickEventPayload) {
        guard isHostAppRunning else {
            Task { @MainActor in
                self.showAlert(
                    title: AppLocalization.localized("Cat is not running"),
                    message: AppLocalization.localized("This action requires Cat to be running. Please launch Cat and try again.")
                )
            }
            return
        }
        let id = UUID()
        switch messager.sendClickEvent(event, id: id) {
        case .queued:
            pendingAcks.begin(id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, pendingAcks.finish(id) else { return }
                showAlert(title: AppLocalization.localized("Cat did not respond"),
                          message: AppLocalization.localized("The operation may not have been executed. Please check that Cat is running."))
            }
        case .tooLarge:
            Task { @MainActor in
                self.showAlert(title: AppLocalization.localized("Selection Too Large"),
                               message: AppLocalization.localized("Select fewer items and try again. No items were sent."))
            }
        case .unavailable:
            Task { @MainActor in
                self.showAlert(title: AppLocalization.localized("Cat is not running"),
                               message: AppLocalization.localized("This action requires Cat to be running. Please launch Cat and try again."))
            }
        }
    }

    @MainActor private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: AppLocalization.localized("OK"))
        alert.runModal()
    }
}
