/// Menu versions belong to a single host connection. Keep the old snapshot
/// for offline actions, but accept a restarted host beginning at version one.
struct FinderMenuSession {
    private(set) var activity = PeerActivity()
    private(set) var config: MenuConfigPayload?
    private(set) var tooLarge = false
    private(set) var version: Int?

    mutating func receive(_ incoming: MenuConfigPayload) -> Bool {
        receiveHeartbeat()
        if let version, incoming.version <= version { return false }
        version = incoming.version
        config = incoming
        tooLarge = false
        return true
    }

    mutating func receiveHeartbeat() {
        _ = activity.receive()
    }

    mutating func rejectOversizedMenu(version incoming: Int?) {
        receiveHeartbeat()
        if let version, let incoming, incoming <= version { return }
        config = nil
        tooLarge = true
        version = incoming
    }

    mutating func disconnect() {
        activity.disconnect()
        version = nil
    }
}
