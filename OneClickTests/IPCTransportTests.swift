import Darwin
import Foundation
import Testing
@testable import OneClick

struct IPCTransportTests {
    @Test @MainActor func testHostNeverStartsTheApplicationTransport() throws {
        try #require(ProcessInfo.processInfo.environment["ONECLICK_TESTING"] == "1")
        #expect(!Messager.shared.didAttemptTransportStartup)
    }

    private nonisolated final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [Data] = []
        private var senders: [UUID] = []
        func record(_ data: Data, from sender: UUID) {
            lock.withLock { frames.append(data); senders.append(sender) }
        }
        var source: UUID? { lock.withLock { senders.first } }
        private var count = 0
        func receive(_ data: Data) { lock.withLock { frames.append(data) } }
        func increment() { lock.withLock { count += 1 } }
        var messages: [Data] { lock.withLock { frames } }
        var total: Int { lock.withLock { count } }
    }

    @Test @MainActor func finalEnvelopeSizeControlsDeliveryAndOversizedClicksAreRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let transport = LocalIPCTransport(socketURL: url, isServer: false, verifyPeer: { _ in true }, receive: { _, _ in })
        let paths = (0..<20_000).map { "/tmp/\(String(repeating: "a", count: 150))/\($0)" }
        let event = ClickEventPayload(itemId: "delete-direct", itemType: .action, target: paths, trigger: .contextualItems)
        let payload = try JSONEncoder().encode(event)
        let frame = try JSONEncoder().encode(IPCEnvelope(direction: .extensionToMain, action: "click", payload: payload))
        #expect(payload.count < LocalIPCTransport.maximumFrameSize)
        #expect(frame.count > LocalIPCTransport.maximumFrameSize)
        #expect(transport.send(frame) == .tooLarge)
        #expect(transport.send(Data(count: LocalIPCTransport.maximumFrameSize)) == .unavailable)
    }

    @Test func acknowledgementIsSentOnlyToTheOriginatingConnection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ipc-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("s")
        let inbox = Events(), first = Events(), second = Events()
        let host = LocalIPCTransport(socketURL: url, isServer: true, verifyPeer: { _ in true },
                                     receive: { inbox.record($0, from: $1) }, connected: { inbox.increment() })
        func client(_ events: Events) -> LocalIPCTransport {
            LocalIPCTransport(socketURL: url, isServer: false, verifyPeer: { _ in true },
                              receive: { data, _ in events.receive(data) }, connected: { events.increment() })
        }
        let a = client(first), b = client(second)
        defer { a.stop(); b.stop(); host.stop() }
        host.start(); a.start(); b.start()
        try await wait { inbox.total == 2 && first.total == 1 && second.total == 1 }
        #expect(a.send(Data("click".utf8)) == .queued)
        try await wait { inbox.source != nil }
        let origin = try #require(inbox.source)
        let ack = Data("ack".utf8), marker = Data("broadcast".utf8)
        #expect(host.send(ack, to: UUID()) == .unavailable)
        #expect(host.send(ack, to: origin) == .queued)
        host.send(marker)
        try await wait { first.messages.last == marker && second.messages.last == marker }
        #expect(first.messages == [ack, marker])
        #expect(second.messages == [marker])
    }

    @Test func multipleExtensionsExchangeFramesAndReconnectAfterHostRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ipc-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("s")
        let hostEvents = Events()
        let connections = Events()
        let firstEvents = Events()
        let secondEvents = Events()
        let host = LocalIPCTransport(socketURL: url, isServer: true, verifyPeer: { _ in true },
                                     receive: { data, _ in hostEvents.receive(data) }, connected: { connections.increment() })
        let first = LocalIPCTransport(socketURL: url, isServer: false, verifyPeer: { _ in true }, receive: { data, _ in firstEvents.receive(data) })
        let second = LocalIPCTransport(socketURL: url, isServer: false, verifyPeer: { _ in true }, receive: { data, _ in secondEvents.receive(data) })
        defer { first.stop(); second.stop(); host.stop() }
        host.start()
        first.start()
        second.start()
        try await wait { connections.total == 2 }
        let event = Data("literal%20.txt".utf8)
        first.send(event)
        second.send(event)
        try await wait { hostEvents.messages.count == 2 }
        #expect(hostEvents.messages == [event, event])
        // Back-to-back frames larger than a typical socket read preserve boundaries.
        let large = Data(repeating: 0x43, count: 131_072)
        host.send(large)
        host.send(event)
        try await wait { firstEvents.messages.count == 2 && secondEvents.messages.count == 2 }
        #expect(firstEvents.messages == [large, event])
        #expect(secondEvents.messages == [large, event])
        host.stop()
        try await wait {
            var info = stat()
            return lstat(url.path, &info) != 0
        }
        let restarted = LocalIPCTransport(socketURL: url, isServer: true, verifyPeer: { _ in true },
                                          receive: { data, _ in hostEvents.receive(data) }, connected: { connections.increment() })
        defer { restarted.stop() }
        restarted.start()
        try await wait { connections.total == 4 }
        first.send(Data("after restart".utf8))
        try await wait { hostEvents.messages.count == 3 }
        #expect(hostEvents.messages.last == Data("after restart".utf8))
    }

    @Test func failedPeerValidationNeverDispatchesPayloads() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ipc-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let rejected = Events()
        let received = Events()
        let host = LocalIPCTransport(socketURL: root.appendingPathComponent("s"), isServer: true,
                                     verifyPeer: { _ in rejected.increment(); return false }, receive: { data, _ in received.receive(data) })
        let client = LocalIPCTransport(socketURL: root.appendingPathComponent("s"), isServer: false,
                                       verifyPeer: { _ in true }, receive: { _, _ in })
        defer { host.stop(); client.stop() }
        host.start()
        client.start()
        try await wait { rejected.total > 0 }
        client.send(Data("delete-direct".utf8))
        #expect(received.messages.isEmpty)
    }

    @Test func listenerDoesNotReplaceAnExistingRegularFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ipc-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("s")
        let contents = Data("retain this file".utf8)
        try contents.write(to: url)
        let host = LocalIPCTransport(socketURL: url, isServer: true, verifyPeer: { _ in true }, receive: { _, _ in })
        host.start()
        defer { host.stop() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try Data(contentsOf: url) == contents)
    }

    private func wait(_ condition: @Sendable () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}
