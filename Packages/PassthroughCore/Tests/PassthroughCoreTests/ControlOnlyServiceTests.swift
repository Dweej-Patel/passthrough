import XCTest
import Darwin
@testable import PassthroughCore

/// Passthrough Remote's service: the control channel alone, no proxy.
final class ControlOnlyServiceTests: XCTestCase {
    private var service: PassthroughService!
    private var defaults: UserDefaults!
    private let suite = "test.control-only.\(UUID().uuidString)"

    override func tearDown() {
        service?.stop()
        defaults?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// Whether anything accepts TCP connections on loopback `port`.
    private func listening(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    func testControlOnlyServesPairingWithoutAProxy() throws {
        defaults = UserDefaults(suiteName: suite)!
        var options = PassthroughService.Options()
        options.socksPort = freePort()
        options.controlPort = freePort()
        options.sharesInternet = false
        options.wireless = true   // ignored: the wireless link only carries internet
        XCTAssertEqual(options.offers, ["remote"])
        service = PassthroughService(registry: PairingRegistry(defaults: defaults, secrets: InMemorySecrets()), options: options) {
            DeviceStatus(deviceName: "Remote iPhone", hosting: "foreground")
        }
        try service.start()
        XCTAssertTrue(service.isRunning)
        XCTAssertNil(service.socks, "no SOCKS5 server")

        let client = TestClient(port: options.controlPort)
        var hello = ControlEnvelope(t: "hello"); hello.protocolVersion = PassthroughProtocol.version
        hello.clientID = "mac1"; hello.name = "MacBook"; hello.nonce = ControlAuth.nonce().base64EncodedString()
        client.send(try hello.encodedLine())
        let welcome = try ControlEnvelope.decode(client.readLine())
        XCTAssertEqual(welcome.t, "welcome")
        XCTAssertEqual(welcome.offers, ["remote"])
        XCTAssertFalse(welcome.phoneOffers(PassthroughProtocol.Offer.internet))
        XCTAssertFalse(listening(options.socksPort), "nothing on the proxy's port")

        service.stop()
        XCTAssertFalse(service.isRunning)
    }

    func testFullServiceStillOffersEverything() {
        XCTAssertEqual(PassthroughService.Options().offers, ["internet", "remote"])
    }
}
