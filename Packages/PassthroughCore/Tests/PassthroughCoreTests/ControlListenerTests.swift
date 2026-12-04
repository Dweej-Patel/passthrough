import XCTest
import Foundation
@testable import PassthroughCore

/// The control port taken by something else when the service starts (the other
/// Passthrough app on the device): the service takes it as soon as it's free.
final class ControlListenerTests: XCTestCase {
    private let suite = "ControlListenerTests.\(UUID().uuidString)"

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// A plain listening socket on the loopback address, v4 or v6, without address reuse.
    private func hold(port: UInt16, v6: Bool) -> Int32 {
        // A listener just cancelled lets go of the port a moment later: tried for a while.
        let deadline = Date().addingTimeInterval(5)
        while true {
            if let sock = tryHold(port: port, v6: v6) { return sock }
            if Date() > deadline { XCTFail("the test could not take the port"); return -1 }
            usleep(50_000)
        }
    }

    private func tryHold(port: UInt16, v6: Bool) -> Int32? {
        let sock = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        var bound: Int32 = -1
        if v6 {
            var addr = sockaddr_in6(); addr.sin6_family = sa_family_t(AF_INET6); addr.sin6_port = port.bigEndian; addr.sin6_addr = in6addr_loopback
            bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian; addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard bound == 0, listen(sock, 4) == 0 else { close(sock); return nil }
        return sock
    }

    /// Says hello on the port; whether a welcome came back within half a second.
    private func welcomed(port: UInt16) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(sock) }
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian; addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard connected == 0 else { return false }
        var wait = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var hello = ControlEnvelope(t: "hello"); hello.protocolVersion = PassthroughProtocol.version; hello.clientID = "mac1"; hello.name = "MacBook"
        hello.nonce = ControlAuth.nonce().base64EncodedString()
        guard let line = try? hello.encodedLine() else { return false }
        guard line.withUnsafeBytes({ send(sock, $0.baseAddress, $0.count, 0) }) == line.count else { return false }
        var buffer = [UInt8](repeating: 0, count: 1024)
        let n = recv(sock, &buffer, buffer.count, 0)
        return n > 0 && String(decoding: buffer[0..<n], as: UTF8.self).contains("\"welcome\"")
    }

    func testAServiceWhosePortIsTakenGetsItOnceItIsFree() throws {
        let port = freePort()
        let holders = [hold(port: port, v6: false), hold(port: port, v6: true)]
        let defaults = UserDefaults(suiteName: suite)!
        let server = ControlServer(port: port, socksPort: 7890, registry: PairingRegistry(defaults: defaults, secrets: InMemorySecrets()),
                                   counter: ByteCounter(), listenerRetry: 0.2) { DeviceStatus(deviceName: "Test iPhone", hosting: "test") }
        try server.start()
        defer { server.stop() }
        XCTAssertFalse(welcomed(port: port), "something else has the port")

        holders.forEach { close($0) }
        let deadline = Date().addingTimeInterval(8)
        var answered = false
        while !answered, Date() < deadline { answered = welcomed(port: port); if !answered { usleep(50_000) } }
        XCTAssertTrue(answered, "the service took the port once it was free")
    }

    /// In the background the port is given up for another app, and taken back in front.
    func testAServiceNotListeningLeavesThePortToAnother() throws {
        let port = freePort()
        let defaults = UserDefaults(suiteName: suite)!
        let server = ControlServer(port: port, socksPort: 7890, registry: PairingRegistry(defaults: defaults, secrets: InMemorySecrets()),
                                   counter: ByteCounter(), listenerRetry: 0.2) { DeviceStatus(deviceName: "Test iPhone", hosting: "test") }
        try server.start()
        defer { server.stop() }
        var deadline = Date().addingTimeInterval(5)
        var answered = false
        while !answered, Date() < deadline { answered = welcomed(port: port); if !answered { usleep(50_000) } }
        XCTAssertTrue(answered)

        server.setListening(false)
        server.setListening(false)
        usleep(200_000)
        // Free for another app: a plain socket can take it.
        let holders = [hold(port: port, v6: false), hold(port: port, v6: true)]
        XCTAssertFalse(welcomed(port: port))
        holders.forEach { close($0) }

        server.setListening(true)
        server.setListening(true)
        deadline = Date().addingTimeInterval(5)
        answered = false
        while !answered, Date() < deadline { answered = welcomed(port: port); if !answered { usleep(50_000) } }
        XCTAssertTrue(answered, "listening again")
        XCTAssertTrue(server.isRunning)
    }

    /// Stopped while still waiting for the port: it doesn't come up later.
    func testAServiceStoppedWhileItsPortIsTakenStaysStopped() throws {
        let port = freePort()
        let holders = [hold(port: port, v6: false), hold(port: port, v6: true)]
        let defaults = UserDefaults(suiteName: suite)!
        let server = ControlServer(port: port, socksPort: 7890, registry: PairingRegistry(defaults: defaults, secrets: InMemorySecrets()),
                                   counter: ByteCounter(), listenerRetry: 0.2) { DeviceStatus(deviceName: "Test iPhone", hosting: "test") }
        try server.start()
        usleep(300_000)
        server.stop()
        holders.forEach { close($0) }
        usleep(800_000)
        XCTAssertFalse(welcomed(port: port))
    }
}
