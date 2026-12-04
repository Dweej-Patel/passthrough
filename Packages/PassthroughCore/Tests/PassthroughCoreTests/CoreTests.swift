import XCTest
import Network
@testable import PassthroughCore
@testable import PhoneTransport

/// A UDP peer refused for resolving to a private address goes idle however
/// long the Mac keeps sending, so the sweep drops it and the next datagram
/// gets a fresh peer that resolves the name again.
final class UDPQueryFlowTests: XCTestCase {
    private func question(_ id: UInt16, additional: UInt8 = 0) -> Data {
        Data([UInt8(id >> 8), UInt8(id & 0xFF), 1, 0, 0, 1, 0, 0, 0, 0, 0, additional]) + Data("name".utf8)
    }
    private func answer(_ id: UInt16) -> Data {
        Data([UInt8(id >> 8), UInt8(id & 0xFF), 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0]) + Data("name+address".utf8)
    }

    func testEndsWhenEveryQuestionIsAnswered() {
        var flow = UDPQueryFlow()
        flow.fromMac(question(7))
        flow.fromMac(question(8, additional: 1))   // with EDNS
        flow.fromMac(question(7))                  // asked again
        XCTAssertFalse(flow.fromServer(answer(8)))
        XCTAssertTrue(flow.fromServer(answer(7)))
        XCTAssertTrue(flow.isQuery)
    }

    func testAnythingButDNSMakesItAnOrdinaryFlowForGood() {
        // A WireGuard handshake: type 1, three zero bytes, then random bytes.
        var vpn = UDPQueryFlow()
        vpn.fromMac(Data([1, 0, 0, 0, 0x12, 0x34, 0x56, 0x78] + [UInt8](repeating: 0xAB, count: 140)))
        XCTAssertFalse(vpn.isQuery)
        XCTAssertFalse(vpn.fromServer(answer(0x0100)))
        vpn.fromMac(question(1))
        XCTAssertFalse(vpn.fromServer(answer(1)))

        var short = UDPQueryFlow()
        short.fromMac(Data("ping".utf8))
        XCTAssertFalse(short.isQuery)

        // A reply that answers nothing that was asked, or is not a response.
        var unasked = UDPQueryFlow()
        unasked.fromMac(question(1))
        XCTAssertFalse(unasked.fromServer(answer(2)))
        XCTAssertFalse(unasked.isQuery)
        var echoed = UDPQueryFlow()
        echoed.fromMac(question(1))
        XCTAssertFalse(echoed.fromServer(question(1)))
        XCTAssertFalse(echoed.isQuery)

        // A response sent as if it were a question.
        var backwards = UDPQueryFlow()
        backwards.fromMac(answer(1))
        XCTAssertFalse(backwards.isQuery)
    }
}

final class UDPPeerActivityTests: XCTestCase {
    func testARefusedPeerIdlesOutWhileTheMacKeepsSending() {
        let start = Date(timeIntervalSince1970: 1000)
        var activity = UDPPeerActivity(now: start)
        XCTAssertTrue(activity.fromMac(now: start.addingTimeInterval(10)))
        XCTAssertFalse(activity.isIdle(since: start.addingTimeInterval(5)))
        activity.refuse()
        for second in stride(from: 11.0, through: 100, by: 1) {
            XCTAssertFalse(activity.fromMac(now: start.addingTimeInterval(second)), "dropped, and not activity")
        }
        XCTAssertTrue(activity.isIdle(since: start.addingTimeInterval(40)), "a 60 s idle sweep at 100 s drops it")
    }

    func testTrafficEitherWayKeepsAPeer() {
        let start = Date(timeIntervalSince1970: 1000)
        var activity = UDPPeerActivity(now: start)
        XCTAssertTrue(activity.fromMac(now: start.addingTimeInterval(50)))
        activity.fromServer(now: start.addingTimeInterval(90))
        XCTAssertFalse(activity.isIdle(since: start.addingTimeInterval(40)))
        XCTAssertTrue(activity.isIdle(since: start.addingTimeInterval(91)))
    }
}

/// Minimal blocking TCP client for exercising the servers from tests.
final class TestClient {
    let connection: NWConnection
    let queue = DispatchQueue(label: "test.client")
    init(port: UInt16) {
        connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let ready = DispatchSemaphore(value: 0)
        connection.stateUpdateHandler = { [connection, queue] state in
            switch state {
            case .ready: ready.signal()
            // A server's `start()` returns before its listener accepts: a connection made right
            // after it can be refused, and would then wait for the network to change. Tried again
            // until the listener is up (or the wait below gives up).
            case .waiting: queue.asyncAfter(deadline: .now() + 0.02) { connection.restart() }
            default: break
            }
        }
        connection.start(queue: queue)
        XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
    }
    func send(_ bytes: [UInt8]) { send(Data(bytes)) }
    func send(_ data: Data) {
        let done = DispatchSemaphore(value: 0)
        connection.send(content: data, completion: .contentProcessed { _ in done.signal() })
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
    }
    func read(_ n: Int, timeout: TimeInterval = 5) -> Data {
        let done = DispatchSemaphore(value: 0)
        var out = Data()
        connection.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, _ in out = data ?? Data(); done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + timeout), .success)
        return out
    }
    func readLine(timeout: TimeInterval = 5) -> Data {
        var line = Data()
        while true {
            let b = read(1, timeout: timeout)
            guard !b.isEmpty else { return line }
            if b[0] == 0x0A { return line }
            line.append(b)
        }
    }
    func close() { connection.cancel() }
}

/// The same for a client that is a `ByteStream`: a stream handed to
/// `SOCKS5Server.accept`, as the wireless link does.
final class StreamClient {
    let stream: ByteStream
    init(_ stream: ByteStream) { self.stream = stream }
    func send(_ bytes: [UInt8]) { send(Data(bytes)) }
    func send(_ data: Data, isComplete: Bool = false) {
        let done = DispatchSemaphore(value: 0)
        stream.send(data, isComplete: isComplete) { _ in done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
    }
    /// `n` bytes, or fewer if the stream ends first.
    func read(_ n: Int, timeout: TimeInterval = 5) -> Data {
        var out = Data()
        while out.count < n {
            let done = DispatchSemaphore(value: 0)
            let got = Locked<(data: Data?, ended: Bool)>((nil, true))
            stream.receive(maximumLength: n - out.count) { data, complete, error in
                got.set((data, complete || error != nil)); done.signal()
            }
            guard done.wait(timeout: .now() + timeout) == .success else { XCTFail("read timed out"); return out }
            if let data = got.get().data { out.append(data) }
            if got.get().ended { break }
        }
        return out
    }
}

func freePort() -> UInt16 {
    let sock = socket(AF_INET, SOCK_STREAM, 0)
    var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = 0; addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, len) } }
    _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) } }
    close(sock)
    return UInt16(bigEndian: addr.sin_port)
}

/// TCP echo server used as a stand-in for "the internet".
final class EchoServer {
    let listener: NWListener
    let port: UInt16
    init() throws {
        port = freePort()
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            func loop() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, _ in
                    if let data, !data.isEmpty { c.send(content: data, completion: .contentProcessed { _ in complete ? c.cancel() : loop() }) }
                    else if complete { c.cancel() } else { loop() }
                }
            }
            loop()
        }
        // Listening before anyone connects: a client with no socket of its own to open first (a stream
        // handed over in memory) asks at once, and is refused if the listener isn't up yet.
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
    }
}

final class UDPEchoServer {
    let listener: NWListener
    let port: UInt16
    /// How many sockets have sent it something: each is one of the proxy's peers.
    let flows = Locked(0)
    /// `reply` makes the answer to a datagram; nil sends none.
    init(reply: @escaping @Sendable (Data) -> Data? = { Data("echo:".utf8) + $0 }) throws {
        port = freePort()
        listener = try NWListener(using: .udp, on: NWEndpoint.Port(rawValue: port)!)
        let flows = self.flows
        listener.newConnectionHandler = { c in
            flows.set(flows.get() + 1)
            c.start(queue: .global())
            func loop() {
                c.receiveMessage { data, _, _, _ in
                    if let data, let answer = reply(data) { c.send(content: answer, completion: .idempotent) }
                    loop()
                }
            }
            loop()
        }
        listener.start(queue: .global())
    }
}

final class SOCKS5ServerTests: XCTestCase {
    var server: SOCKS5Server!
    var port: UInt16!

    override func setUpWithError() throws {
        port = freePort()
        var config = SOCKS5Server.Configuration()
        config.refuseLocalDestinations = false   // tests talk to loopback echo servers
        config.port = port
        server = SOCKS5Server(configuration: config) { user, pass in user == "mac" && pass == "secret" }
        try server.start()
    }

    override func tearDown() { server.stop() }

    private func handshake(_ client: TestClient, user: String = "mac", pass: String = "secret") {
        client.send([5, 1, 2])
        XCTAssertEqual(Array(client.read(2)), [5, 2])
        client.send([1, UInt8(user.utf8.count)] + Array(user.utf8) + [UInt8(pass.utf8.count)] + Array(pass.utf8))
    }

    func testRejectsBadPassword() {
        let client = TestClient(port: port)
        handshake(client, pass: "wrong")
        XCTAssertEqual(Array(client.read(2)), [1, 1])
        client.close()
    }

    func testRejectsClientsWithoutPasswordMethod() {
        let client = TestClient(port: port)
        client.send([5, 1, 0])
        XCTAssertEqual(Array(client.read(2)), [5, 0xFF])
        client.close()
    }

    func testConnectEchoesThroughProxy() throws {
        let echo = try EchoServer()
        let client = TestClient(port: port)
        handshake(client)
        XCTAssertEqual(Array(client.read(2)), [1, 0])
        client.send([5, 1, 0, 1, 127, 0, 0, 1, UInt8(echo.port >> 8), UInt8(echo.port & 0xFF)])
        let reply = client.read(10)
        XCTAssertEqual(Array(reply.prefix(2)), [5, 0])
        let payload = Data((0..<20000).map { UInt8($0 % 251) })
        client.send(payload)
        XCTAssertEqual(client.read(payload.count), payload)
        let snap = server.counter.snapshot()
        XCTAssertEqual(snap.rx, Int64(payload.count))
        XCTAssertEqual(snap.tx, Int64(payload.count))
        XCTAssertEqual(snap.active, 1)
        client.close()
    }

    func testConnectByDomainName() throws {
        let echo = try EchoServer()
        let client = TestClient(port: port)
        handshake(client)
        XCTAssertEqual(Array(client.read(2)), [1, 0])
        let name = Array("localhost".utf8)
        client.send([5, 1, 0, 3, UInt8(name.count)] + name + [UInt8(echo.port >> 8), UInt8(echo.port & 0xFF)])
        XCTAssertEqual(Array(client.read(10).prefix(2)), [5, 0])
        client.send(Data("hi".utf8))
        XCTAssertEqual(client.read(2), Data("hi".utf8))
        client.close()
    }

    func testConnectionRefusedIsReported() throws {
        let dead = freePort()
        let client = TestClient(port: port)
        handshake(client)
        XCTAssertEqual(Array(client.read(2)), [1, 0])
        client.send([5, 1, 0, 1, 127, 0, 0, 1, UInt8(dead >> 8), UInt8(dead & 0xFF)])
        let reply = client.read(10, timeout: 20)
        XCTAssertEqual(reply.count, 10)
        XCTAssertNotEqual(reply[1], 0)
        client.close()
    }

    func testUDPOverStream() throws {
        let udp = try UDPEchoServer()
        let client = TestClient(port: port)
        handshake(client)
        XCTAssertEqual(Array(client.read(2)), [1, 0])
        client.send([5, 5, 0, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(client.read(10).prefix(2)), [5, 0])
        let address = SOCKS5.Address.ipv4([127, 0, 0, 1], port: udp.port)
        let payload = Data("ping".utf8)
        client.send(SOCKS5.frameDatagram(address: address, payload: payload))
        let head = client.read(3)
        let length = Int(head[0]) << 8 | Int(head[1])
        XCTAssertEqual(Int(head[2]), 3 + address.count)
        XCTAssertEqual(client.read(address.count), address)
        XCTAssertEqual(client.read(length), Data("echo:ping".utf8))
        client.close()
    }

    // A stream handed over in-process (the wireless link's) is a client like
    // any other: same handshake, same proxying, and it ends the same way.

    private func handshake(_ client: StreamClient) {
        client.send([5, 1, 2])
        XCTAssertEqual(Array(client.read(2)), [5, 2])
        client.send([1, 3] + Array("mac".utf8) + [6] + Array("secret".utf8))
        XCTAssertEqual(Array(client.read(2)), [1, 0])
    }

    private func waitForNoSessions(file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while server.activeSessions > 0, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(server.activeSessions, 0, file: file, line: line)
    }

    func testHandedOverStreamIsProxied() throws {
        let echo = try EchoServer()
        let (mac, phone) = MemoryStream.pair()
        server.accept(phone)
        let client = StreamClient(mac)
        handshake(client)
        client.send([5, 1, 0, 1, 127, 0, 0, 1, UInt8(echo.port >> 8), UInt8(echo.port & 0xFF)])
        XCTAssertEqual(Array(client.read(10).prefix(2)), [5, 0])
        // Bytes sent in pieces arrive whole and in order, both ways.
        let payload = Data((0..<300_000).map { UInt8($0 % 251) })
        for start in stride(from: 0, to: payload.count, by: 50_000) {
            client.send(payload.subdata(in: start ..< start + 50_000))
        }
        XCTAssertEqual(client.read(payload.count), payload)
        let snap = server.counter.snapshot()
        XCTAssertEqual(snap.rx, Int64(payload.count))
        XCTAssertEqual(snap.tx, Int64(payload.count))
        XCTAssertEqual(snap.active, 1)
        XCTAssertEqual(server.activeSessions, 1)
        // The Mac finishing its side ends the destination's, and the session.
        client.send(Data(), isComplete: true)
        XCTAssertEqual(client.read(1), Data())
        waitForNoSessions()
        XCTAssertEqual(server.counter.snapshot().active, 0)
    }

    func testHandedOverStreamCarriesUDP() throws {
        let udp = try UDPEchoServer()
        let (mac, phone) = MemoryStream.pair()
        server.accept(phone)
        let client = StreamClient(mac)
        handshake(client)
        client.send([5, 5, 0, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(client.read(10).prefix(2)), [5, 0])
        let address = SOCKS5.Address.ipv4([127, 0, 0, 1], port: udp.port)
        client.send(SOCKS5.frameDatagram(address: address, payload: Data("ping".utf8)))
        let head = client.read(3)
        XCTAssertEqual(head.count, 3)
        guard head.count == 3 else { return }
        XCTAssertEqual(client.read(address.count), address)
        XCTAssertEqual(client.read(Int(head[0]) << 8 | Int(head[1])), Data("echo:ping".utf8))
        // The stream dropping underneath (the link ending) ends the session.
        mac.cancel()
        waitForNoSessions()
    }

    /// Sends `payload` ("ping" by default) to `udp` on a UDP session and
    /// reads the answer (the echo by default).
    private func ask(_ client: StreamClient, _ udp: UDPEchoServer, _ payload: Data = Data("ping".utf8), expecting: Data? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        let address = SOCKS5.Address.ipv4([127, 0, 0, 1], port: udp.port)
        client.send(SOCKS5.frameDatagram(address: address, payload: payload))
        let head = client.read(3)
        guard head.count == 3 else { return XCTFail("no reply", file: file, line: line) }
        XCTAssertEqual(client.read(address.count), address, file: file, line: line)
        XCTAssertEqual(client.read(Int(head[0]) << 8 | Int(head[1])), expecting ?? Data("echo:".utf8) + payload, file: file, line: line)
    }

    /// The header of a DNS question with this ID, and the response to it.
    private static func dnsQuestion(_ id: UInt16) -> Data { Data([UInt8(id >> 8), UInt8(id & 0xFF), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]) + Data("name".utf8) }
    private static func dnsAnswer(to question: Data) -> Data {
        var answer = question
        answer[answer.startIndex + 2] |= 0x80
        return answer
    }

    /// A proxy whose question-and-answer ports are `ports`.
    private func restart(queryPorts ports: Set<UInt16>, queryTimeout: TimeInterval = 10) throws {
        server.stop()
        var config = SOCKS5Server.Configuration()
        config.refuseLocalDestinations = false
        config.port = port
        config.udpQueryPorts = ports
        config.udpQueryTimeout = queryTimeout
        server = SOCKS5Server(configuration: config) { user, pass in user == "mac" && pass == "secret" }
        try server.start()
    }

    private func udpSession() -> StreamClient {
        let (mac, phone) = MemoryStream.pair()
        server.accept(phone)
        let client = StreamClient(mac)
        handshake(client)
        client.send([5, 5, 0, 1, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(Array(client.read(10).prefix(2)), [5, 0])
        return client
    }

    /// A DNS-like flow gives its socket up once answered, and the flow's next
    /// question gets a fresh one; any other flow keeps its socket.
    func testAnsweredQueryPeerEndsAndTheNextQuestionGetsANewOne() throws {
        let queries = try UDPEchoServer(reply: { Self.dnsAnswer(to: $0) }), other = try UDPEchoServer()
        try restart(queryPorts: [queries.port])

        let client = udpSession()
        for id in UInt16(1)...3 {
            let question = Self.dnsQuestion(id)
            ask(client, queries, question, expecting: Self.dnsAnswer(to: question))
        }
        XCTAssertEqual(queries.flows.get(), 3)
        for _ in 0..<3 { ask(client, other) }
        XCTAssertEqual(other.flows.get(), 1)
        client.stream.cancel()
        waitForNoSessions()
    }

    /// Something on a query port that is not DNS (a VPN on port 53) keeps its
    /// socket: ending it on the first reply would lose what the far end sends
    /// next, and change the port it sees with every datagram.
    func testAFlowOnAQueryPortThatIsNotDNSKeepsItsPeer() throws {
        let vpn = try UDPEchoServer()
        try restart(queryPorts: [vpn.port])
        let client = udpSession()
        for _ in 0..<3 { ask(client, vpn) }
        // A question whose "answer" is not one is no query flow either.
        for id in UInt16(1)...2 { ask(client, vpn, Self.dnsQuestion(id)) }
        XCTAssertEqual(vpn.flows.get(), 1)
        client.stream.cancel()
        waitForNoSessions()
    }

    /// A question nobody answers gives its socket up after the query timeout,
    /// not the idle timeout: the next one gets a new socket.
    func testUnansweredQueryPeerEndsAfterTheQueryTimeout() throws {
        let silent = try UDPEchoServer(reply: { _ in nil })
        try restart(queryPorts: [silent.port], queryTimeout: 0.3)
        let client = udpSession()
        let address = SOCKS5.Address.ipv4([127, 0, 0, 1], port: silent.port)
        // Asked again within the timeout: still the same socket.
        client.send(SOCKS5.frameDatagram(address: address, payload: Self.dnsQuestion(1)))
        usleep(100_000)
        client.send(SOCKS5.frameDatagram(address: address, payload: Self.dnsQuestion(1)))
        usleep(100_000)
        XCTAssertEqual(silent.flows.get(), 1)
        usleep(600_000)
        client.send(SOCKS5.frameDatagram(address: address, payload: Self.dnsQuestion(2)))
        let deadline = Date().addingTimeInterval(5)
        while silent.flows.get() < 2, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(silent.flows.get(), 2)
        client.stream.cancel()
        waitForNoSessions()
    }

    func testHandedOverStreamStillNeedsThePassword() {
        let (mac, phone) = MemoryStream.pair()
        server.accept(phone)
        let client = StreamClient(mac)
        client.send([5, 1, 2])
        XCTAssertEqual(Array(client.read(2)), [5, 2])
        client.send([1, 3] + Array("mac".utf8) + [5] + Array("wrong".utf8))
        XCTAssertEqual(Array(client.read(2)), [1, 1])
        waitForNoSessions()
    }

    func testStoppedServerRefusesAHandedOverStream() {
        server.stop()
        let (mac, phone) = MemoryStream.pair()
        let refused = expectation(description: "refused")
        mac.onTerminated = { _ in refused.fulfill() }
        server.accept(phone)
        wait(for: [refused], timeout: 5)
        XCTAssertEqual(server.activeSessions, 0)
    }
}

/// The phone's default: destinations nothing on its uplink can answer are refused.
final class SOCKS5LocalRefusalTests: XCTestCase {
    var server: SOCKS5Server!
    var port: UInt16!

    override func setUpWithError() throws {
        port = freePort()
        var config = SOCKS5Server.Configuration()
        config.port = port
        server = SOCKS5Server(configuration: config, authenticator: nil)
        try server.start()
    }

    override func tearDown() { server.stop() }

    private func connectReply(_ request: [UInt8]) -> [UInt8] {
        let client = TestClient(port: port)
        defer { client.close() }
        client.send([5, 1, 0])
        XCTAssertEqual(Array(client.read(2)), [5, 0])
        client.send(request)
        return Array(client.read(10).prefix(2))
    }

    func testRefusesLoopbackSpelledAsAName() throws {
        let echo = try EchoServer()
        let portBytes = [UInt8(echo.port >> 8), UInt8(echo.port & 0xFF)]
        for spelling in ["127.0.0.1", "127.1", "2130706433", "[::1]", "localhost."] {
            let name = Array(spelling.utf8)
            XCTAssertEqual(connectReply([5, 1, 0, 3, UInt8(name.count)] + name + portBytes), [5, SOCKS5.Reply.networkUnreachable], spelling)
        }
        XCTAssertEqual(connectReply([5, 1, 0, 1, 127, 0, 0, 1] + portBytes), [5, SOCKS5.Reply.networkUnreachable])
    }
}

final class LogPrivacyTests: XCTestCase {
    func testPrivatePartsAreRedactedOnlyWhenAsked() {
        let marked = "connect to \(ptPrivate("example.com:443")) failed: \(ptPrivate(42)) timed out"
        let shown = PassthroughLog.render(marked, redacting: false)
        XCTAssertEqual(shown.text, "connect to example.com:443 failed: 42 timed out")
        XCTAssertEqual(shown.hidden, [])
        let hidden = PassthroughLog.render(marked, redacting: true)
        XCTAssertEqual(hidden.text, "connect to <private> failed: <private> timed out")
        XCTAssertEqual(hidden.hidden, ["example.com:443", "42"])
        XCTAssertEqual(PassthroughLog.render("plain", redacting: true).text, "plain")
    }
}

final class ProtocolTests: XCTestCase {
    func testAddressParsing() {
        XCTAssertNil(SOCKS5.Address(raw: Data([1, 1, 2, 3])))
        let v4 = SOCKS5.Address(raw: Data([1, 10, 0, 0, 1, 0x1F, 0x90]))
        XCTAssertEqual(v4?.port.rawValue, 8080)
        XCTAssertEqual("\(v4!.host)", "10.0.0.1")
        let name = SOCKS5.Address(raw: Data([3, 3] + Array("a.b".utf8) + [0, 53]))
        XCTAssertEqual(name?.port.rawValue, 53)
        if case .name(let n, _)? = name?.host { XCTAssertEqual(n, "a.b") } else { XCTFail() }
        XCTAssertNil(SOCKS5.Address(raw: Data([3, 5] + Array("a.b".utf8) + [0, 53])))
        XCTAssertNotNil(SOCKS5.Address(raw: Data([4] + [UInt8](repeating: 0, count: 15) + [1] + [0, 80])))
    }

    func testControlEnvelopeRoundTrip() throws {
        var m = ControlEnvelope(t: "hello")
        m.clientID = "abc"; m.protocolVersion = 1; m.rxBytes = 42
        let line = try m.encodedLine()
        XCTAssertEqual(line.last, 0x0A)
        XCTAssertEqual(try ControlEnvelope.decode(line.dropLast()), m)
    }

    func testUSBMuxPacketFraming() throws {
        let packet = try USBMux.packet(["MessageType": "Listen"], tag: 7)
        let header = USBMux.parseHeader(packet.prefix(16))
        XCTAssertEqual(header?.length, packet.count)
        XCTAssertEqual(header?.tag, 7)
        let plist = try PropertyListSerialization.propertyList(from: packet.dropFirst(16), format: nil) as? [String: Any]
        XCTAssertEqual(plist?["MessageType"] as? String, "Listen")
        XCTAssertEqual(plist?["kLibUSBMuxVersion"] as? Int, 3)
    }
}

final class PairingTests: XCTestCase {
    var defaults: UserDefaults!
    var registry: PairingRegistry!
    let suite = "\(PassthroughProtocol.identifier).tests.\(UUID().uuidString)"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        registry = PairingRegistry(defaults: defaults)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testPairVerifyRevoke() {
        let (code, _) = registry.issueCode()
        XCTAssertEqual(code.count, 6)
        XCTAssertEqual(registry.pair(code: "000000" == code ? "111111" : "000000", clientID: "m1", name: "Mac"), .failure(.badCode))
        guard case .success(let token) = registry.pair(code: code, clientID: "m1", name: "Mac") else { return XCTFail() }
        XCTAssertNil(registry.activeCode, "code is single use")
        XCTAssertTrue(registry.verify(clientID: "m1", token: token))
        XCTAssertFalse(registry.verify(clientID: "m1", token: token + "x"))
        XCTAssertFalse(registry.verify(clientID: "m2", token: token))
        XCTAssertEqual(registry.clients.map(\.name), ["Mac"])
        registry.revoke(clientID: "m1")
        XCTAssertFalse(registry.verify(clientID: "m1", token: token))
    }

    func testExpiredCodeRejected() {
        registry.issueCode()
        defaults.set(Date().timeIntervalSince1970 - 1, forKey: PairingRegistry.codeExpiryKey)
        XCTAssertEqual(registry.pair(code: defaults.string(forKey: PairingRegistry.codeKey) ?? "", clientID: "m", name: "Mac"), .failure(.expired))
    }

    /// The iOS app issues codes and the tunnel extension checks them: two
    /// registries on one set of defaults. Wrong guesses never lock the right
    /// code out; the tenth in all withdraws the code, and says so.
    func testWrongGuessesWithdrawTheCodeAcrossProcesses() {
        let app = registry!
        let tunnel = PairingRegistry(defaults: defaults)
        func wrong(_ code: String) -> String { code == "000000" ? "111111" : "000000" }

        // Up to the budget, the right code still works.
        var code = app.issueCode().code
        for _ in 1..<PassthroughProtocol.pairingMaxWrongCodesPerCode {
            XCTAssertEqual(tunnel.pair(code: wrong(code), clientID: "m", name: "Mac"), .failure(.badCode))
        }
        guard case .success = tunnel.pair(code: code, clientID: "m", name: "Mac") else { return XCTFail("the right code is never locked out") }

        // The last wrong guess of the budget withdraws the code, whichever registry counted the others.
        code = app.issueCode().code
        for n in 1..<PassthroughProtocol.pairingMaxWrongCodesPerCode {
            XCTAssertEqual((n.isMultiple(of: 2) ? app : tunnel).pair(code: wrong(code), clientID: "m2", name: "Mac"), .failure(.badCode))
        }
        XCTAssertFalse(app.codeWasWithdrawn)
        XCTAssertEqual(tunnel.pair(code: wrong(code), clientID: "m2", name: "Mac"), .failure(.codeWithdrawn))
        XCTAssertNil(app.activeCode, "withdrawn")
        XCTAssertTrue(app.codeWasWithdrawn, "and the app can say why")
        XCTAssertEqual(tunnel.pair(code: code, clientID: "m2", name: "Mac"), .failure(.expired), "not even the right code once withdrawn")
        XCTAssertFalse(app.clients.contains { $0.id == "m2" })

        // A new code starts over.
        code = app.issueCode().code
        XCTAssertFalse(app.codeWasWithdrawn)
        XCTAssertEqual(tunnel.pair(code: wrong(code), clientID: "m2", name: "Mac"), .failure(.badCode))
        guard case .success = tunnel.pair(code: code, clientID: "m2", name: "Mac") else { return XCTFail() }
    }

    /// A malformed pair costs the code nothing and learns nothing about it.
    func testMalformedPairIsRefusedBeforeTheCode() {
        let code = registry.issueCode().code
        let long = String(repeating: "m", count: 65)
        for _ in 0..<PassthroughProtocol.pairingMaxWrongCodesPerCode {
            XCTAssertEqual(registry.pair(code: code, clientID: long, name: "Mac"), .failure(.badCode))
            XCTAssertEqual(registry.pair(code: "000000", clientID: "", name: "Mac"), .failure(.badCode))
        }
        XCTAssertEqual(registry.activeCode?.code, code)
        guard case .success = registry.pair(code: code, clientID: "m", name: "Mac") else { return XCTFail() }
    }

    /// The SOCKS5 password is derived from the pairing, never the token itself.
    func testSOCKSPasswordIsDerivedFromThePairing() {
        let (code, _) = registry.issueCode()
        guard case .success(let token) = registry.pair(code: code, clientID: "m1", name: "Mac") else { return XCTFail() }
        XCTAssertTrue(registry.verifySOCKS(clientID: "m1", password: ControlAuth.socksPassword(token: token)))
        XCTAssertFalse(registry.verifySOCKS(clientID: "m1", password: token), "the token is not the password")
        XCTAssertFalse(registry.verifySOCKS(clientID: "m2", password: ControlAuth.socksPassword(token: token)))
        XCTAssertFalse(registry.verifySOCKS(clientID: "m1", password: ControlAuth.socksPassword(token: PairingToken.generate())))
    }
}

final class ControlServerTests: XCTestCase {
    private var defaults: UserDefaults!
    private var trouble: PairingTrouble!
    private var registry: PairingRegistry!
    private var server: ControlServer!
    private var port: UInt16 = 0
    private let suite = "\(PassthroughProtocol.identifier).tests.\(UUID().uuidString)"

    override func tearDown() {
        server?.stop()
        defaults?.removePersistentDomain(forName: suite)
    }

    private func start(unauthenticatedTimeout: TimeInterval = PassthroughProtocol.unauthenticatedTimeout,
                       cableSilenceLimit: TimeInterval = PassthroughProtocol.cableSilenceLimit,
                       offers: [String] = PassthroughProtocol.Offer.full) throws {
        defaults = UserDefaults(suiteName: suite)!
        registry = PairingRegistry(defaults: defaults, secrets: InMemorySecrets())
        let counter = ByteCounter()
        counter.addRx(100)
        port = freePort()
        trouble = PairingTrouble(defaults: defaults)
        server = ControlServer(port: port, socksPort: 7890, offers: offers, trouble: trouble, registry: registry, counter: counter,
                               unauthenticatedTimeout: unauthenticatedTimeout, cableSilenceLimit: cableSilenceLimit) {
            DeviceStatus(deviceName: "Test iPhone", radio: "5G", hosting: "test", internetFrom: "Upstream iPhone")
        }
        try server.start()
    }

    private func send(_ m: ControlEnvelope, on client: TestClient) throws { client.send(try m.encodedLine()) }
    private func receive(_ client: TestClient) throws -> ControlEnvelope { try ControlEnvelope.decode(client.readLine()) }

    /// Says hello as the Mac would; returns the welcome and the nonce sent.
    private func hello(_ client: TestClient, clientID: String = "mac1", version: Int = 2) throws -> (welcome: ControlEnvelope, macNonce: Data) {
        let nonce = ControlAuth.nonce()
        var hello = ControlEnvelope(t: "hello"); hello.protocolVersion = version; hello.clientID = clientID; hello.name = "MacBook"
        hello.nonce = nonce.base64EncodedString()
        try send(hello, on: client)
        return (try receive(client), nonce)
    }

    private func paired(_ clientID: String = "mac1") -> String {
        let (code, _) = registry.issueCode()
        guard case .success(let token) = registry.pair(code: code, clientID: clientID, name: "MacBook") else { XCTFail(); return "" }
        return token
    }

    private func auth(_ client: TestClient, token: String, welcome: ControlEnvelope, macNonce: Data, clientID: String = "mac1") throws {
        var auth = ControlEnvelope(t: "auth")
        auth.proof = ControlAuth.macProof(key: ControlAuth.key(token: token), clientID: clientID, macNonce: macNonce,
                                          phoneNonce: try XCTUnwrap(ControlAuth.decodeNonce(welcome.nonce))).base64EncodedString()
        try send(auth, on: client)
    }

    /// Everything sent before it has been handled; returns what came first.
    private func sync(_ client: TestClient) throws -> [ControlEnvelope] {
        try send(ControlEnvelope(t: "ping"), on: client)
        var seen: [ControlEnvelope] = []
        while true {
            let m = try receive(client)
            if m.t == "pong" { return seen }
            seen.append(m)
        }
    }

    func testHelloPairAndStatus() throws {
        try start()
        let client = TestClient(port: port)
        let (welcome, _) = try hello(client)
        XCTAssertEqual(welcome.t, "welcome")
        XCTAssertEqual(welcome.paired, false)
        XCTAssertNil(welcome.proof)
        XCTAssertNotNil(ControlAuth.decodeNonce(welcome.nonce), "a nonce even when unpaired")
        XCTAssertNil(welcome.deviceName, "nothing about the phone before the Mac is proven")

        var pair = ControlEnvelope(t: "pair"); pair.clientID = "mac1"; pair.name = "MacBook"; pair.code = "nope"
        try send(pair, on: client)
        XCTAssertEqual(try receive(client).reason, "expired")

        let (code, _) = registry.issueCode()
        pair.code = code
        try send(pair, on: client)
        let paired = try receive(client)
        XCTAssertEqual(paired.t, "paired")
        let token = try XCTUnwrap(paired.token)
        XCTAssertTrue(registry.verify(clientID: "mac1", token: token))
        let status = try receive(client)
        XCTAssertEqual(status.t, "status")
        XCTAssertEqual(status.rxBytes, 100)
        XCTAssertEqual(server.connectedMacs.map(\.name), ["MacBook"])
        client.close()

        // Reconnect: the phone proves the pairing first, then the Mac does.
        let client2 = TestClient(port: port)
        let (again, macNonce) = try hello(client2)
        XCTAssertEqual(again.paired, true)
        XCTAssertNil(again.token)
        let phoneNonce = try XCTUnwrap(ControlAuth.decodeNonce(again.nonce))
        XCTAssertTrue(ControlAuth.isValidPhoneProof(again.proof, key: ControlAuth.key(token: token), clientID: "mac1", macNonce: macNonce, phoneNonce: phoneNonce))
        XCTAssertFalse(ControlAuth.isValidPhoneProof(again.proof, key: ControlAuth.key(token: token), clientID: "mac1", macNonce: ControlAuth.nonce(), phoneNonce: phoneNonce),
                       "the proof is bound to this connection's nonce")
        try auth(client2, token: token, welcome: again, macNonce: macNonce)
        let first = try receive(client2)
        XCTAssertEqual(first.t, "status", "authenticated: status flows, the first at once")
        XCTAssertEqual(first.deviceName, "Test iPhone")
        XCTAssertEqual(first.internetFrom, "Upstream iPhone", "an iPad says which iPhone it uses")
        client2.close()
    }

    /// A welcome holds what the handshake needs and nothing else: no name,
    /// radio, carrier, battery, hosting, IPv6 or port, paired or not. `offers`
    /// says only which app this is (whether it shares its internet), which the
    /// Mac needs before it routes, right after a paired welcome.
    func testWelcomeTellsAStrangerNothingAboutThePhone() throws {
        try start()
        func welcomeKeys(_ clientID: String) throws -> Set<String> {
            let client = TestClient(port: port)
            defer { client.close() }
            var hello = ControlEnvelope(t: "hello"); hello.protocolVersion = 2; hello.clientID = clientID; hello.name = "MacBook"
            hello.nonce = ControlAuth.nonce().base64EncodedString()
            try send(hello, on: client)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: client.readLine()) as? [String: Any])
            return Set(object.keys)
        }
        XCTAssertEqual(try welcomeKeys("stranger"), ["t", "protocolVersion", "paired", "nonce", "offers"])
        _ = paired("mac1")
        XCTAssertEqual(try welcomeKeys("mac1"), ["t", "protocolVersion", "paired", "nonce", "proof", "offers"])
    }

    private func pair(_ code: String, on client: TestClient) throws -> String? {
        var pair = ControlEnvelope(t: "pair"); pair.clientID = "mac1"; pair.name = "MacBook"; pair.code = code
        try send(pair, on: client)
        let reply = try receive(client)
        return reply.t == "paired" ? reply.t : reply.reason
    }

    /// A few wrong codes close the connection that sent them; the code still
    /// works on a new one, so guessing from elsewhere can't keep the user out.
    func testWrongCodesCloseTheirConnectionOnly() throws {
        try start()
        let code = registry.issueCode().code
        let wrong = code == "000000" ? "111111" : "000000"
        let guesser = TestClient(port: port)
        _ = try hello(guesser)
        for _ in 1..<PassthroughProtocol.pairingMaxWrongCodesPerConnection { XCTAssertEqual(try pair(wrong, on: guesser), "bad_code") }
        XCTAssertEqual(try pair(wrong, on: guesser), "locked")
        XCTAssertTrue(guesser.readLine().isEmpty, "and the connection is closed")

        let mac = TestClient(port: port)
        _ = try hello(mac)
        XCTAssertEqual(try pair(code, on: mac), "paired", "the right code works on a new connection")
        mac.close()
    }

    /// Opening connection after connection buys no more guesses: the code
    /// takes so many wrong ones in all, then is withdrawn.
    func testWrongCodesOverManyConnectionsWithdrawTheCode() throws {
        try start()
        let code = registry.issueCode().code
        let wrong = code == "000000" ? "111111" : "000000"
        var guesses = 0
        var last: String?
        while guesses < PassthroughProtocol.pairingMaxWrongCodesPerCode {
            let guesser = TestClient(port: port)
            _ = try hello(guesser)
            for _ in 0..<PassthroughProtocol.pairingMaxWrongCodesPerConnection where guesses < PassthroughProtocol.pairingMaxWrongCodesPerCode {
                last = try pair(wrong, on: guesser)
                guesses += 1
            }
            guesser.close()
        }
        XCTAssertEqual(last, "code_withdrawn")
        XCTAssertNil(registry.activeCode)
        XCTAssertTrue(registry.codeWasWithdrawn)
        let mac = TestClient(port: port)
        _ = try hello(mac)
        XCTAssertEqual(try pair(code, on: mac), "expired", "a new code must be shown")
        mac.close()
    }

    /// A Mac from before version 2 (token in hello) is refused, with our version so it knows who to update.
    func testRefusesOldProtocolVersion() throws {
        try start()
        let token = paired()
        let client = TestClient(port: port)
        var hello = ControlEnvelope(t: "hello"); hello.protocolVersion = 1; hello.clientID = "mac1"; hello.name = "MacBook"; hello.token = token
        try send(hello, on: client)
        let reply = try receive(client)
        XCTAssertEqual(reply.t, "error")
        XCTAssertEqual(reply.reason, "unsupported_version")
        XCTAssertEqual(reply.protocolVersion, 2)
        XCTAssertTrue(client.readLine().isEmpty, "and the connection is closed")
        XCTAssertTrue(server.connectedMacs.isEmpty)
    }

    /// A newer Mac is let in: it talks this phone's version, or refuses the
    /// phone by its own minimum. The welcome lists what the phone offers.
    func testNewerMacIsWelcomedWithTheOffers() throws {
        try start()
        let token = paired()
        let client = TestClient(port: port)
        let (welcome, macNonce) = try hello(client, version: PassthroughProtocol.version + 1)
        XCTAssertEqual(welcome.t, "welcome")
        XCTAssertEqual(welcome.protocolVersion, PassthroughProtocol.version)
        XCTAssertEqual(welcome.offers, ["internet", "remote"])
        XCTAssertTrue(welcome.phoneOffers(PassthroughProtocol.Offer.internet))
        try auth(client, token: token, welcome: welcome, macNonce: macNonce)
        XCTAssertEqual(try receive(client).t, "status", "and the pairing is proved as usual")
    }

    /// Passthrough Remote leaves `internet` out.
    func testWelcomeListsOnlyWhatThePhoneOffers() throws {
        try start(offers: [PassthroughProtocol.Offer.remote])
        let (welcome, _) = try hello(TestClient(port: port))
        XCTAssertEqual(welcome.offers, ["remote"])
        XCTAssertFalse(welcome.phoneOffers(PassthroughProtocol.Offer.internet))
        XCTAssertTrue(ControlEnvelope(t: "welcome").phoneOffers(PassthroughProtocol.Offer.internet), "no list: a full app")
    }

    /// A computer that says it holds a different pairing is noted for the app,
    /// and cleared once it proves a pairing. A connection that just ends never is.
    func testOnlyAComputerSayingItsPairingWasReplacedIsNoted() throws {
        try start()
        let token = paired()
        var replaced = ControlEnvelope(t: "error"); replaced.reason = "pairing_replaced"

        // Dropped after the welcome: a failed connection, not a replaced pairing.
        let dropped = TestClient(port: port)
        _ = try hello(dropped)
        dropped.close()
        // Said by a computer this phone holds no pairing for: nothing was proved to it.
        let stranger = TestClient(port: port)
        _ = try hello(stranger, clientID: "mac2")
        try send(replaced, on: stranger)
        _ = try sync(stranger)
        XCTAssertTrue(trouble.clientIDs.isEmpty)

        // An iPad that says so shows its own notice: nothing here.
        let pad = try XCTUnwrap(registry.prepareClient(id: "pad1", name: "iPad", kind: .ipad, certificateSHA256: "aa", linkKey: Data(count: 32)))
        XCTAssertTrue(registry.commit(pad))
        let iPad = TestClient(port: port)
        _ = try hello(iPad, clientID: "pad1")
        try send(replaced, on: iPad)

        let other = TestClient(port: port)
        _ = try hello(other)
        try send(replaced, on: other)
        let deadline = Date().addingTimeInterval(5)
        while trouble.clientIDs.isEmpty, Date() < deadline { usleep(20_000) }
        XCTAssertEqual(trouble.clientIDs, ["mac1"])
        // Taken once: that connection is done, and hears nothing more.
        XCTAssertEqual(trouble.clientIDs, ["mac1"], "not the iPad")
        trouble.clear("mac1")
        try send(replaced, on: other)
        usleep(300_000)
        XCTAssertTrue(trouble.clientIDs.isEmpty)
        trouble.note("mac1")

        let client = TestClient(port: port)
        let (welcome, macNonce) = try hello(client)
        try auth(client, token: token, welcome: welcome, macNonce: macNonce)
        XCTAssertEqual(try receive(client).t, "status")
        XCTAssertTrue(trouble.clientIDs.isEmpty, "proved again: nothing to say")
        // Said after proving: ignored.
        try send(replaced, on: client)
        _ = try sync(client)
        XCTAssertTrue(trouble.clientIDs.isEmpty)
    }

    /// Passthrough Remote keeps no wireless-link key, even from a Mac that proved its pairing.
    func testAPhoneThatDoesNotShareInternetTakesNoLink() throws {
        try start(offers: [PassthroughProtocol.Offer.remote])
        let token = paired()
        let client = TestClient(port: port)
        let (welcome, macNonce) = try hello(client)
        try auth(client, token: token, welcome: welcome, macNonce: macNonce)
        XCTAssertEqual(try receive(client).t, "status")
        var link = ControlEnvelope(t: "link"); link.linkKey = WirelessLink.randomBytes(32).base64EncodedString(); link.certSHA256 = String(repeating: "b", count: 64)
        try send(link, on: client)
        XCTAssertFalse(try sync(client).map(\.t).contains("linked"))
        XCTAssertTrue(registry.linkCredentials().isEmpty)
    }

    /// Before the Mac proves the pairing, nothing privileged is acted on; a wrong proof ends the connection.
    func testPrivilegedMessagesNeedTheMacsProof() throws {
        try start()
        let token = paired()
        let client = TestClient(port: port)
        let (welcome, macNonce) = try hello(client)
        XCTAssertEqual(welcome.paired, true)

        var link = ControlEnvelope(t: "link"); link.linkKey = WirelessLink.randomBytes(32).base64EncodedString(); link.certSHA256 = String(repeating: "b", count: 64)
        var grant = ControlEnvelope(t: "shellGrant"); grant.shellKey = WirelessLink.randomBytes(32).base64EncodedString()
        grant.certSHA256 = String(repeating: "b", count: 64); grant.shellPort = 7893; grant.addresses = []; grant.macName = "M"
        try send(link, on: client)
        try send(grant, on: client)
        XCTAssertEqual(try sync(client).map(\.t), [], "no linked, shellGranted or status before auth")
        XCTAssertTrue(registry.linkCredentials().isEmpty)
        XCTAssertNil(registry.sealedPendingShellKey(clientID: "mac1"))
        XCTAssertTrue(server.connectedMacs.isEmpty)

        // A proof made with another token (or over other nonces) is refused.
        try auth(client, token: PairingToken.generate(), welcome: welcome, macNonce: macNonce)
        let refused = try receive(client)
        XCTAssertEqual(refused.t, "error")
        XCTAssertEqual(refused.reason, "not_authenticated")
        XCTAssertTrue(client.readLine().isEmpty, "and the connection is closed")
        XCTAssertTrue(server.connectedMacs.isEmpty)

        // The right proof lets the same messages through.
        let good = TestClient(port: port)
        let (w, n) = try hello(good)
        try auth(good, token: token, welcome: w, macNonce: n)
        try send(link, on: good)
        XCTAssertTrue(try sync(good).contains { $0.t == "linked" })
        XCTAssertEqual(registry.linkCredentials().count, 1)
        good.close()
    }

    /// A connection that proves nothing is closed after the timeout, unless a
    /// code is showing; once it goes, so does the extra time.
    func testUnauthenticatedConnectionsAreClosed() throws {
        try start(unauthenticatedTimeout: 1)
        let silent = TestClient(port: port)
        let start = Date()
        XCTAssertTrue(silent.readLine(timeout: 5).isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)

        registry.issueCode()
        let pairing = TestClient(port: port)
        _ = try hello(pairing, clientID: "mac2")
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertEqual(try sync(pairing).count, 0, "still open while the code shows")
        registry.clearCode()
        XCTAssertTrue(pairing.readLine(timeout: 5).isEmpty)
    }

    /// An authenticated Mac that stops talking is dropped.
    func testSilentMacIsDropped() throws {
        try start(cableSilenceLimit: 1)
        let token = paired()
        let client = TestClient(port: port)
        let (welcome, macNonce) = try hello(client)
        try auth(client, token: token, welcome: welcome, macNonce: macNonce)
        _ = try sync(client)
        XCTAssertEqual(server.connectedMacs.count, 1)
        var lines = 0
        while !client.readLine(timeout: 5).isEmpty { lines += 1 }
        XCTAssertLessThan(lines, 5, "closed after a second or two of silence")
        XCTAssertTrue(server.connectedMacs.isEmpty)
    }

    /// A pair before hello (which checks the version) is not taken.
    func testPairNeedsHello() throws {
        try start()
        let (code, _) = registry.issueCode()
        let client = TestClient(port: port)
        var pair = ControlEnvelope(t: "pair"); pair.clientID = "mac1"; pair.name = "MacBook"; pair.code = code
        try send(pair, on: client)
        XCTAssertEqual(try receive(client).reason, "not_authenticated")
        XCTAssertTrue(registry.clients.isEmpty)
        XCTAssertNotNil(registry.activeCode)
        client.close()
    }
}
