#if os(macOS)
import Foundation
import Network
import CryptoKit
import XCTest
import PhoneTransport
import ScreenClient
import TestSupport
@testable import PassthroughCore
@testable import ShellHost

/// The remote shell end to end over loopback: TLS 1.3 pinned to a test
/// identity, the shell-key challenge, and a real `/bin/sh` behind it.
@available(macOS 15, *)
final class ShellListenerTests: XCTestCase {
    private var identity: MacIdentity!
    private var directory: URL!
    private var store: TranscriptStore!
    private var manager: ShellSessionManager!
    private let key = WirelessLink.randomBytes(32)

    override func setUpWithError() throws {
        // The openssl/PKCS#12 step very rarely fails on a busy machine; retry.
        identity = try (try? makeTestIdentity()) ?? (try? makeTestIdentity()) ?? makeTestIdentity()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellListenerTests-\(UUID().uuidString)", isDirectory: true)
        store = try TranscriptStore(directory: directory)
        manager = ShellSessionManager(
            transcripts: store,
            command: { ("/bin/sh", []) },
            environment: { ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "$ "] },
            directory: URL(fileURLWithPath: "/tmp"))
    }

    override func tearDown() {
        manager.closeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Helpers

    private func startListener(peerAllowed: @escaping @Sendable (String) -> Bool = ShellAddressPolicy.isAllowed,
                               arrivalAllowed: @escaping @Sendable (String, String?) -> Bool = ShellListener.defaultArrivalAllowed,
                               localAddress: (@Sendable (NWPath?) -> String?)? = nil,
                               events: Locked<[String]>? = nil, keys: Locked<[String: Data]>? = nil) -> ShellListener {
        let keys = keys ?? Locked(["phone-1": key])
        let listener = ShellListener(identity: identity, port: 0, advertise: false, manager: manager, transcripts: store,
                                     shellKeys: { keys.get()[$0].map { [$0] } ?? [] },
                                     phoneLabel: { $0 == "phone-1" ? "Test iPhone" : "?" },
                                     peerAllowed: peerAllowed, arrivalAllowed: arrivalAllowed)
        if let localAddress { listener.localAddress = localAddress }
        if let events { listener.onSessionEvent = { events.set(events.get() + [$0]) } }
        let listening = expectation(description: "listening")
        try! listener.start { _ in listening.fulfill() }
        wait(for: [listening], timeout: 5)
        addTeardownBlock { listener.stop() }
        return listener
    }

    /// Collects a client's events and fulfils expectations on them.
    private final class Probe: @unchecked Sendable {
        /// Recursive: a condition may read the probe's own accessors.
        private let lock = NSRecursiveLock()
        private var _events: [ShellClient.Event] = []
        private var waiters: [(([ShellClient.Event]) -> Bool, XCTestExpectation)] = []

        var events: Locked<[ShellClient.Event]> { Locked(snapshot()) }

        private func snapshot() -> [ShellClient.Event] { lock.lock(); defer { lock.unlock() }; return _events }

        /// Appending the event and fulfilling the waiters it satisfies is one critical section,
        /// as is `expect`'s check-then-register: no event can land between the halves.
        func record(_ event: ShellClient.Event) {
            lock.lock(); defer { lock.unlock() }
            _events.append(event)
            let all = _events
            waiters = waiters.filter { condition, expectation in
                guard condition(all) else { return true }
                expectation.fulfill()
                return false
            }
        }

        func expect(_ test: XCTestCase, _ description: String, _ condition: @escaping ([ShellClient.Event]) -> Bool) -> XCTestExpectation {
            let e = test.expectation(description: description)
            lock.lock(); defer { lock.unlock() }
            if condition(_events) { e.fulfill() } else { waiters.append((condition, e)) }
            return e
        }

        func output(_ session: String) -> String {
            String(decoding: events.get().reduce(Data()) { acc, e in
                if case .output(let s, let d) = e, s == session { return acc + d }
                return acc
            }, as: UTF8.self)
        }
        var opened: String? {
            for case .opened(let id) in events.get() { return id }
            return nil
        }
        var isReady: Bool { events.get().contains { if case .ready = $0 { return true } else { return false } } }
        var failures: [ShellError] { events.get().compactMap { if case .failed(let e, _) = $0 { return e } else { return nil } } }
        var disconnected: Bool { events.get().contains { if case .disconnected = $0 { return true } else { return false } } }
    }

    private func client(_ listener: ShellListener, phoneID: String = "phone-1", key: Data? = nil,
                        pin: String? = nil, queue: DispatchQueue = DispatchQueue(label: "probe")) -> (ShellClient, Probe) {
        let credential = ShellCredential(macID: "mac", macName: "Test Mac", certSHA256: pin ?? identity.fingerprint,
                                         shellKey: key ?? self.key, phoneID: phoneID, port: listener.port!, addresses: [])
        let probe = Probe()
        let client = ShellClient(credential: credential, queue: queue) { probe.record($0) }
        client.connect(discovered: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: listener.port!)!))
        addTeardownBlock { client.disconnect() }
        return (client, probe)
    }

    private func readyClient(_ listener: ShellListener, phoneID: String = "phone-1", key: Data? = nil,
                             queue: DispatchQueue = DispatchQueue(label: "probe")) -> (ShellClient, Probe) {
        let (c, probe) = client(listener, phoneID: phoneID, key: key, queue: queue)
        wait(for: [probe.expect(self, "ready") { $0.contains { if case .ready = $0 { return true } else { return false } } }], timeout: 5)
        return (c, probe)
    }

    private func openSession(_ c: ShellClient, _ probe: Probe) -> String {
        c.open(cols: 80, rows: 24)
        wait(for: [probe.expect(self, "opened") { _ in probe.opened != nil }], timeout: 5)
        return probe.opened!
    }

    // MARK: Refusals

    func testAListenerOnATakenPortReportsFailure() throws {
        let first = startListener()
        let port = try XCTUnwrap(first.port)
        let second = ShellListener(identity: identity, port: port, advertise: false, manager: manager, transcripts: store,
                                   shellKeys: { _ in [] }, phoneLabel: { _ in "?" })
        let failed = expectation(description: "failed")
        second.onFailure = { _ in failed.fulfill() }
        try second.start()
        addTeardownBlock { second.stop() }
        wait(for: [failed], timeout: 5)
    }

    func testAStoppedListenersPortCanBeBoundAgainAtOnce() throws {
        let first = startListener()
        let port = try XCTUnwrap(first.port)
        let (_, probe) = readyClient(first)
        let stopped = expectation(description: "stopped")
        first.stop { stopped.fulfill() }
        wait(for: [stopped, probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 5)

        let second = ShellListener(identity: identity, port: port, advertise: false, manager: manager, transcripts: store,
                                   shellKeys: { [key] in $0 == "phone-1" ? [key] : [] }, phoneLabel: { _ in "Test iPhone" })
        second.onFailure = { error in XCTFail("could not bind again: \(error)") }
        let listening = expectation(description: "listening again")
        try second.start { _ in listening.fulfill() }
        addTeardownBlock { second.stop() }
        wait(for: [listening], timeout: 5)
        XCTAssertEqual(second.port, port)
        _ = readyClient(second)
    }

    func testStopCompletesForAListenerThatNeverStarted() {
        let listener = ShellListener(identity: identity, port: 0, advertise: false, manager: manager, transcripts: store,
                                     shellKeys: { _ in [] }, phoneLabel: { _ in "?" })
        let stopped = expectation(description: "stopped")
        listener.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)
    }

    func testWrongKeyIsRefused() {
        let listener = startListener()
        let (_, probe) = client(listener, key: WirelessLink.randomBytes(32))
        wait(for: [probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
        XCTAssertEqual(probe.failures, [.notAuthorized])
    }

    func testUnknownPhoneIsRefused() {
        let listener = startListener()
        let (_, probe) = client(listener, phoneID: "stranger")
        wait(for: [probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
        XCTAssertEqual(probe.failures, [.notAuthorized])
    }

    func testDisallowedPeerIsClosedBeforeChallenge() {
        let asked = Locked<[String]>([])
        let listener = startListener(peerAllowed: { asked.set(asked.get() + [$0]); return false })
        let (_, probe) = client(listener)
        wait(for: [probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
        XCTAssertTrue(probe.failures.isEmpty, "no challenge, so no protocol error either")
        XCTAssertEqual(Set(asked.get()), ["127.0.0.1"], "IPv4 peers are checked as plain IPv4")
    }

    /// A connection that arrived where its peer may not (an overlay source on
    /// a LAN address) is closed before TLS, as one from a disallowed peer.
    func testAPeerArrivingOnTheWrongAddressIsClosedBeforeChallenge() {
        let asked = Locked<[String?]>([])
        let listener = startListener(arrivalAllowed: { _, local in asked.set(asked.get() + [local]); return false })
        let (_, probe) = client(listener)
        wait(for: [probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
        XCTAssertTrue(probe.failures.isEmpty, "no challenge")
        XCTAssertEqual(asked.get(), ["127.0.0.1"], "decided at accept, on the address it arrived on")
    }

    /// Where the accepted connection does not know yet which address it
    /// arrived on (and the policy needs it), the listener waits for its path
    /// and decides then; a peer allowed there goes on as usual.
    func testAnArrivalUnknownAtAcceptIsCheckedOnceTheConnectionKnowsIt() {
        let calls = Locked(0)
        let asked = Locked<[String?]>([])
        let listener = startListener(
            arrivalAllowed: { _, local in asked.set(asked.get() + [local]); return local == "127.0.0.1" },
            localAddress: { path in
                calls.set(calls.get() + 1)
                return calls.get() == 1 ? nil : path?.localEndpoint.map(PeerAddress.host(of:))
            })
        _ = readyClient(listener)
        XCTAssertEqual(asked.get(), [nil, "127.0.0.1"])
    }

    /// An arrival that is still unknown once the connection is up is refused
    /// before the handshake reads or sends anything, and its slot is freed.
    func testAnArrivalNeverKnownIsRefused() {
        let asked = Locked<[String?]>([])
        let listener = startListener(arrivalAllowed: { _, local in asked.set(asked.get() + [local]); return local != nil },
                                     localAddress: { _ in nil })
        let (_, probe) = client(listener)
        wait(for: [probe.expect(self, "disconnected") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
        XCTAssertTrue(probe.failures.isEmpty, "no challenge")
        XCTAssertEqual(asked.get(), [nil, nil], "asked at accept, then once the connection was up")
        XCTAssertEqual(listener.queue.sync { listener.gate.pendingHandshakes }, 0)
    }

    /// Revoking a phone cuts its live connection at once and ends the
    /// sessions it opened; another phone, and the sessions that phone opened
    /// (even one the revoked phone was attached to), carry on, and the
    /// revoked phone cannot return.
    func testDisconnectPhoneCutsOnlyThatPhone() {
        let otherKey = WirelessLink.randomBytes(32)
        let keys = Locked(["phone-1": key, "phone-2": otherKey])
        let listener = startListener(keys: keys)
        let (a, aProbe) = readyClient(listener)
        let (b, bProbe) = readyClient(listener, phoneID: "phone-2", key: otherKey)
        let mine = openSession(a, aProbe)
        let theirs = openSession(b, bProbe)
        a.attach(theirs, cols: 80, rows: 24)
        wait(for: [aProbe.expect(self, "A attached to B's session") { events in
            events.contains { if case .attached(let id) = $0 { return id == theirs } else { return false } }
        }], timeout: 5)

        keys.set(["phone-2": otherKey])
        listener.disconnect(phoneID: "phone-1")
        wait(for: [aProbe.expect(self, "A disconnected") { _ in aProbe.disconnected }], timeout: 5)

        let deadline = Date().addingTimeInterval(5)
        while manager.sessions.contains(where: { $0.id == mine && $0.running }), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertFalse(manager.sessions.contains { $0.id == mine && $0.running }, "the revoked phone's session ended")
        b.list()
        wait(for: [bProbe.expect(self, "B still served") { events in
            events.contains { if case .sessions(let list) = $0 { return list.contains { $0.id == theirs && $0.running } } else { return false } }
        }], timeout: 5)
        XCTAssertFalse(bProbe.disconnected)

        let (_, again) = client(listener)
        wait(for: [again.expect(self, "revoked phone refused") { _ in again.disconnected }], timeout: 8)
        XCTAssertFalse(again.isReady)
        XCTAssertEqual(again.failures, [.notAuthorized])
    }

    /// Plugging a phone in again re-grants it; until the phone uses the new
    /// key its old one still works, and once it has, the old one no longer does.
    func testRegrantedPhoneKeepsItsOldKeyUntilTheNewOneIsUsed() {
        let access = ShellAccessStore(secrets: InMemorySecrets())
        let old = WirelessLink.randomBytes(32), new = WirelessLink.randomBytes(32)
        access.record(ShellPhone(phoneID: "phone-1", label: "Test iPhone", pairingSlot: "s", key: old, grantedAt: Date()))
        access.record(ShellPhone(phoneID: "phone-1", label: "Test iPhone", pairingSlot: "s", key: new, grantedAt: Date()))
        let listener = ShellListener(identity: identity, port: 0, advertise: false, manager: manager, transcripts: store,
                                     shellKeys: { access.candidateKeys(forPhone: $0) },
                                     keyConfirmed: { access.confirmCurrentKey(phoneID: $0, proven: $1) },
                                     phoneLabel: { _ in "Test iPhone" })
        let listening = expectation(description: "listening")
        try! listener.start { _ in listening.fulfill() }
        wait(for: [listening], timeout: 5)
        addTeardownBlock { listener.stop() }

        let (oldClient, _) = readyClient(listener, key: old)
        oldClient.disconnect()
        _ = readyClient(listener, key: new)
        waitUntil("previous key dropped") { access.phones.first?.previousKey == nil }
        let (_, refused) = client(listener, key: old)
        wait(for: [refused.expect(self, "old key refused") { _ in refused.disconnected }], timeout: 8)
        XCTAssertFalse(refused.isReady)
        XCTAssertEqual(refused.failures, [.notAuthorized])

        access.record(ShellPhone(phoneID: "phone-1", label: "Test iPhone", pairingSlot: "s", key: old, grantedAt: Date()))
        access.revoke(phoneID: "phone-1")
        for key in [old, new] {
            let (_, probe) = client(listener, key: key)
            wait(for: [probe.expect(self, "revoked") { _ in probe.disconnected }], timeout: 8)
            XCTAssertFalse(probe.isReady)
        }
    }

    /// A stored key too short to be one of ours never authenticates.
    func testShortStoredKeyIsRefused() {
        let short = Data(repeating: 9, count: 16)
        let listener = startListener(keys: Locked(["phone-1": short]))
        let (_, probe) = client(listener, key: short)
        wait(for: [probe.expect(self, "refused") { _ in probe.disconnected }], timeout: 8)
        XCTAssertFalse(probe.isReady)
    }

    // MARK: Sessions

    func testOpenInputOutput() {
        let events = Locked<[String]>([])
        let listener = startListener(events: events)
        let (c, probe) = readyClient(listener)
        // The list may arrive in a later read than `ready`.
        wait(for: [probe.expect(self, "ready is followed by the session list") {
            $0.contains { if case .sessions = $0 { return true } else { return false } }
        }], timeout: 5)
        let id = openSession(c, probe)
        c.attach(id, cols: 80, rows: 24)
        c.input(Data("echo over-tls-$((6*7))\n".utf8))
        wait(for: [probe.expect(self, "output") { _ in probe.output(id).contains("over-tls-42\r\n") }], timeout: 10)
        XCTAssertTrue(events.get().contains("Test iPhone opened a session"))
        XCTAssertFalse(events.get().joined().contains("over-tls"), "events never carry terminal bytes")
        c.close(id)
        wait(for: [probe.expect(self, "ended") { $0.contains { if case .ended(id, _) = $0 { return true } else { return false } } }], timeout: 10)
    }

    /// A new tab's keyboard comes up before the Mac answers `open`: the
    /// smaller grid reaches the new session once it's opened.
    func testAResizeWhileOpeningReachesTheNewSession() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        c.open(cols: 80, rows: 40)
        c.resize(cols: 80, rows: 20)
        wait(for: [probe.expect(self, "opened") { _ in probe.opened != nil }], timeout: 5)
        let id = probe.opened!
        c.input(Data("stty size\n".utf8))
        wait(for: [probe.expect(self, "resized") { _ in probe.output(id).contains("20 80\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    /// With a session already attached, a resize made while a new one opens
    /// is for the new one: sent for the old one, the Mac would refuse it.
    func testAResizeWhileOpeningIsNotSentToTheOldSession() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        let first = openSession(c, probe)
        c.open(cols: 80, rows: 40)
        c.resize(cols: 80, rows: 20)
        func newID(_ events: [ShellClient.Event]) -> String? {
            events.lazy.compactMap { if case .opened(let id) = $0, id != first { return id } else { return nil } }.first
        }
        wait(for: [probe.expect(self, "second opened") { newID($0) != nil }], timeout: 5)
        let second = newID(probe.events.get())!
        c.input(Data("stty size\n".utf8))
        wait(for: [probe.expect(self, "resized") { _ in probe.output(second).contains("20 80\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    /// Two opens before the first is answered: the resize is for the last,
    /// the one the Mac leaves attached.
    func testAResizeAfterTwoQuickOpensReachesTheLast() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        c.open(cols: 80, rows: 40)
        c.open(cols: 80, rows: 40)
        c.resize(cols: 80, rows: 20)
        func opened(_ events: [ShellClient.Event]) -> [String] {
            events.compactMap { if case .opened(let id) = $0 { return id } else { return nil } }
        }
        wait(for: [probe.expect(self, "both opened") { opened($0).count == 2 }], timeout: 5)
        let last = opened(probe.events.get())[1]
        c.input(Data("stty size\n".utf8))
        wait(for: [probe.expect(self, "resized") { _ in probe.output(last).contains("20 80\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    /// A refusal of something else, answered before `opened`, doesn't
    /// change where the resize goes.
    func testAResizeWhileOpeningSurvivesAnUnrelatedRefusal() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        c.requestEvents(since: Date())   // no timeline here: refused, with no session
        c.open(cols: 80, rows: 40)
        c.resize(cols: 80, rows: 20)
        wait(for: [probe.expect(self, "opened") { _ in probe.opened != nil }], timeout: 5)
        let id = probe.opened!
        c.input(Data("stty size\n".utf8))
        wait(for: [probe.expect(self, "resized") { _ in probe.output(id).contains("20 80\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [.badRequest])
    }

    /// The user goes back to a tab before the Mac answers a new one's `open`:
    /// the Mac ends up attached to that tab, and so does the client.
    func testAnAttachBeforeOpenedKeepsTheTabItNames() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        let first = openSession(c, probe)
        c.open(cols: 80, rows: 24)
        c.attach(first, cols: 80, rows: 24)
        func detachedID(_ events: [ShellClient.Event]) -> String? {
            events.lazy.compactMap { if case .openedDetached(let id) = $0 { return id } else { return nil } }.first
        }
        wait(for: [probe.expect(self, "opened detached") { detachedID($0) != nil }], timeout: 5)
        XCTAssertNotEqual(detachedID(probe.events.get()), first)
        XCTAssertEqual(probe.events.get().filter { if case .opened = $0 { return true } else { return false } }.count, 1)
        c.input(Data("echo still-$((6*7))\n".utf8))
        wait(for: [probe.expect(self, "typed into the tab it named") { _ in probe.output(first).contains("still-42\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    /// `opened` reaches the client before an `attach` the app made first
    /// does: the attach still overtakes the open, since that's judged as
    /// `opened` is delivered to the app, in order with its own calls.
    func testAnAttachMadeBeforeOpenedIsDeliveredOvertakesIt() {
        let listener = startListener()
        let delivery = DispatchQueue(label: "delivery")
        let (c, probe) = readyClient(listener, queue: delivery)
        let first = openSession(c, probe)
        let readOpened = expectation(description: "the client read opened")
        c.lineHandled.set { if $0 == ShellEnvelope.opened { readOpened.fulfill() } }
        delivery.suspend()
        c.open(cols: 80, rows: 24)
        wait(for: [readOpened], timeout: 5)
        // The client has read `opened`, but the app hasn't been given it, and attaches first.
        c.attach(first, cols: 80, rows: 24)
        delivery.resume()
        wait(for: [probe.expect(self, "opened detached") {
            $0.contains { if case .openedDetached = $0 { return true } else { return false } }
        }], timeout: 5)
        c.input(Data("echo still-$((6*7))\n".utf8))
        wait(for: [probe.expect(self, "typed into the tab attached") { _ in probe.output(first).contains("still-42\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    /// The new session ends before the app is given its `opened`: the Mac
    /// has nothing attached, so typing goes nowhere (not to it, nor to the
    /// tab before).
    func testANewSessionEndedBeforeItsOpenedIsDeliveredTakesNoInput() {
        let listener = startListener()
        let delivery = DispatchQueue(label: "delivery")
        let (c, probe) = readyClient(listener, queue: delivery)
        let first = openSession(c, probe)
        let readOpened = expectation(description: "the client read opened")
        let readEnded = expectation(description: "the client read ended")
        c.lineHandled.set {
            if $0 == ShellEnvelope.opened { readOpened.fulfill() }
            if $0 == ShellEnvelope.ended { readEnded.fulfill() }
        }
        delivery.suspend()
        c.open(cols: 80, rows: 24)
        wait(for: [readOpened], timeout: 5)
        let second = manager.sessions.first { $0.id != first && $0.running }!.id
        manager.close(second)
        wait(for: [readEnded], timeout: 10)
        delivery.resume()
        wait(for: [probe.expect(self, "opened, then ended") {
            $0.contains { if case .ended(second, _) = $0 { return true } else { return false } }
        }], timeout: 5)
        XCTAssertTrue(probe.events.get().contains { if case .opened(second) = $0 { return true } else { return false } },
                      "the new session is still the tab opened, not one left detached")
        c.lineHandled.set(nil)
        let listed = probe.events.get().filter { if case .sessions = $0 { return true } else { return false } }.count
        c.input(Data("echo nowhere-$((6*7))\n".utf8))
        c.list()   // answered after any refusal of that input
        wait(for: [probe.expect(self, "listed") {
            $0.filter { if case .sessions = $0 { return true } else { return false } }.count > listed
        }], timeout: 5)
        XCTAssertEqual(probe.failures, [], "the input wasn't sent, for the dead session or the tab before")
    }

    /// Keys typed after + but before the app is given `opened` go nowhere:
    /// the Mac reads them after attaching the new session, and would refuse
    /// them for the old one.
    func testInputWhileAnOpenIsPendingIsDropped() {
        let listener = startListener()
        let delivery = DispatchQueue(label: "delivery")
        let (c, probe) = readyClient(listener, queue: delivery)
        let first = openSession(c, probe)
        delivery.suspend()
        c.open(cols: 80, rows: 24)
        XCTAssertTrue(c.openPending)
        c.input(Data("echo early-$((6*7))\n".utf8))
        delivery.resume()
        func opened(_ events: [ShellClient.Event]) -> [String] {
            events.compactMap { if case .opened(let id) = $0 { return id } else { return nil } }
        }
        wait(for: [probe.expect(self, "opened") { opened($0).count == 2 }], timeout: 5)
        let second = opened(probe.events.get())[1]
        XCTAssertFalse(c.openPending)
        c.input(Data("echo late-$((6*7))\n".utf8))
        wait(for: [probe.expect(self, "typed into the new tab") { _ in probe.output(second).contains("late-42\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [], "the early keys weren't sent for the old tab")
        XCTAssertFalse(probe.output(first).contains("early-42"))
        XCTAssertFalse(probe.output(second).contains("early-42"))
    }

    /// A refused `open` is answered too: it doesn't leave the next one
    /// looking overtaken.
    func testARefusedOpenIsAnswered() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        func opened(_ events: [ShellClient.Event]) -> [String] {
            events.compactMap { if case .opened(let id) = $0 { return id } else { return nil } }
        }
        for n in 1...RemoteShell.maxSessions {
            c.open(cols: 80, rows: 24)
            wait(for: [probe.expect(self, "opened \(n)") { opened($0).count == n }], timeout: 5)
        }
        c.open(cols: 80, rows: 24)
        wait(for: [probe.expect(self, "refused") { $0.contains { if case .openFailed(.tooManySessions) = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertEqual(probe.failures, [], "a refused open isn't reported as any other failure")
        XCTAssertFalse(c.openPending)
        let ids = opened(probe.events.get())
        c.close(ids.last!)
        wait(for: [probe.expect(self, "ended") { $0.contains { if case .ended(ids.last!, _) = $0 { return true } else { return false } } }], timeout: 10)
        c.attach(ids[0], cols: 80, rows: 24)
        c.open(cols: 80, rows: 24)
        wait(for: [probe.expect(self, "opened again") { opened($0).count == ids.count + 1 }], timeout: 5)
        XCTAssertFalse(probe.events.get().contains { if case .openedDetached = $0 { return true } else { return false } })
    }

    /// With nothing attached, a resize has nowhere to go and isn't refused.
    func testAResizeWithNothingAttachedIsIgnored() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        c.resize(cols: 80, rows: 20)
        let id = openSession(c, probe)
        c.input(Data("stty size\n".utf8))
        wait(for: [probe.expect(self, "sized by open") { _ in probe.output(id).contains("24 80\r\n") }], timeout: 10)
        XCTAssertEqual(probe.failures, [])
    }

    func testReattachReplaysOverTheWire() {
        let listener = startListener()
        let (first, firstProbe) = readyClient(listener)
        let id = openSession(first, firstProbe)
        first.input(Data("echo replay-$((6*7))\n".utf8))
        wait(for: [firstProbe.expect(self, "output") { _ in firstProbe.output(id).contains("replay-42\r\n") }], timeout: 10)
        first.disconnect()

        let (second, secondProbe) = readyClient(listener)
        second.list()
        wait(for: [secondProbe.expect(self, "listed") { events in
            events.contains { if case .sessions(let list) = $0 { return list.contains { $0.id == id } } else { return false } }
        }], timeout: 5)
        second.attach(id, cols: 100, rows: 30)
        wait(for: [secondProbe.expect(self, "replay") { _ in secondProbe.output(id).contains("replay-42\r\n") }], timeout: 10)
    }

    func testAttachedFollowsReplayAndPrecedesLiveOutput() throws {
        let listener = startListener()
        let (first, firstProbe) = readyClient(listener)
        let id = openSession(first, firstProbe)
        first.input(Data("echo replay-$((6*7))\n".utf8))
        wait(for: [firstProbe.expect(self, "output") { _ in firstProbe.output(id).contains("replay-42\r\n") }], timeout: 10)
        first.disconnect()

        let (second, probe) = readyClient(listener)
        second.attach(id, cols: 80, rows: 24)
        wait(for: [probe.expect(self, "attached") { $0.contains { if case .attached(id) = $0 { return true } else { return false } } }],
             timeout: 10)
        second.input(Data("echo live-$((6*7))\n".utf8))
        wait(for: [probe.expect(self, "live") { _ in probe.output(id).contains("live-42\r\n") }], timeout: 10)

        let events = probe.events.get()
        let marker = try XCTUnwrap(events.firstIndex { if case .attached(id) = $0 { return true } else { return false } })
        func text(_ slice: ArraySlice<ShellClient.Event>) -> String {
            String(decoding: slice.reduce(Data()) { acc, e in
                if case .output(id, let d) = e { return acc + d } else { return acc }
            }, as: UTF8.self)
        }
        XCTAssertTrue(text(events[..<marker]).contains("replay-42\r\n"))
        XCTAssertFalse(text(events[..<marker]).contains("live-"))
        XCTAssertTrue(text(events[(marker + 1)...]).contains("live-42\r\n"))
    }

    func testTakeoverOverTheWire() {
        let listener = startListener()
        let (first, firstProbe) = readyClient(listener)
        let id = openSession(first, firstProbe)
        let (second, secondProbe) = readyClient(listener)
        second.attach(id, cols: 80, rows: 24)
        wait(for: [firstProbe.expect(self, "detached") { $0.contains { if case .detached(id) = $0 { return true } else { return false } } }],
             timeout: 5)
        second.input(Data("echo second-$((6*7))\n".utf8))
        wait(for: [secondProbe.expect(self, "output") { _ in secondProbe.output(id).contains("second-42\r\n") }], timeout: 10)
        XCTAssertFalse(firstProbe.output(id).contains("second-42"), "the first client no longer gets output")
    }

    /// X is taken over by Y, then attaches again before the detach meant for
    /// its first attach is delivered: that late detach must not cut X off.
    func testStaleDetachDoesNotDetachAReattachedClient() {
        let listener = startListener()
        let (x, xProbe) = readyClient(listener)
        let id = openSession(x, xProbe)
        wait(for: [xProbe.expect(self, "X attached") { $0.contains { if case .attached(id) = $0 { return true } else { return false } } }],
             timeout: 5)
        let (y, _) = readyClient(listener)

        manager.suspendCallouts()
        var resumed = false
        defer { if !resumed { manager.resumeCallouts() } }
        let first = manager.attachmentGeneration(id)
        y.attach(id, cols: 80, rows: 24)
        waitUntil("Y took over") { self.manager.attachmentGeneration(id) != first }
        let second = manager.attachmentGeneration(id)
        x.attach(id, cols: 80, rows: 24)
        waitUntil("X attached again") { self.manager.attachmentGeneration(id) != second }
        manager.resumeCallouts()
        resumed = true

        wait(for: [xProbe.expect(self, "X re-attached") {
            $0.filter { if case .attached(id) = $0 { return true } else { return false } }.count >= 2
        }], timeout: 5)
        x.input(Data("echo still-$((6*7))\n".utf8))
        wait(for: [xProbe.expect(self, "X keeps receiving") { _ in xProbe.output(id).contains("still-42\r\n") }], timeout: 10)
        XCTAssertFalse(xProbe.events.get().contains { if case .detached(id) = $0 { return true } else { return false } },
                       "the detach for X's first attach was dropped")
    }

    private func waitUntil(_ message: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out: \(message)") }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func testHistoryAndTranscript() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        let id = openSession(c, probe)
        c.input(Data("echo hist-$((6*7))\nexit\n".utf8))
        wait(for: [probe.expect(self, "ended") { $0.contains { if case .ended(id, _) = $0 { return true } else { return false } } }],
             timeout: 10)
        c.requestHistory()
        wait(for: [probe.expect(self, "history") { events in
            events.contains { if case .history(let list) = $0 { return list.contains { $0.id == id && $0.phoneLabel == "Test iPhone" } } else { return false } }
        }], timeout: 5)
        c.requestTranscript(id)
        wait(for: [probe.expect(self, "transcript done") { events in
            events.contains { if case .transcript(id, _, true, _) = $0 { return true } else { return false } }
        }], timeout: 5)
        let text = probe.events.get().reduce(Data()) { acc, e in
            if case .transcript(id, let d, _, _) = e { return acc + d } else { return acc }
        }
        XCTAssertTrue(String(decoding: text, as: UTF8.self).contains("hist-42\r\n"))
        // With a `ref`, the refusal is still the transcript's, not an `open`'s.
        let refused = c.requestTranscript("no-such-session")
        XCTAssertLessThan(refused, 0)
        wait(for: [probe.expect(self, "unknown transcript") { _ in probe.failures.contains(.noSuchSession) }], timeout: 5)
        XCTAssertFalse(probe.events.get().contains { if case .openFailed = $0 { return true } else { return false } })
        // The failure names the session it was about, so a phone can tell
        // an unrelated refusal from one that ends its pending transcript.
        let sessions = probe.events.get().compactMap { e -> String? in
            if case .failed(.noSuchSession, let session) = e { return session } else { return nil }
        }
        XCTAssertEqual(sessions, ["no-such-session"])
    }

    /// A pasted image arrives whole in the paste folder, and the phone hears its path.
    func testUploadSavesTheFileAndAnswersItsPath() throws {
        let listener = startListener()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        listener.pasteFolder = PasteFolder(directory: folder, keep: 2)
        let (c, probe) = readyClient(listener)
        let image = Data((0..<(RemoteShell.uploadChunk * 2 + 77)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let id = c.upload(image, name: "Screenshot.PNG")
        wait(for: [probe.expect(self, "uploaded") { events in
            events.contains { if case .uploaded(id, _, _) = $0 { return true } else { return false } }
        }], timeout: 10)
        let answer = probe.events.get().compactMap { e -> (String?, String?)? in
            if case .uploaded(id, let path, let reason) = e { return (path, reason) } else { return nil }
        }.first
        let path = try XCTUnwrap(answer?.0, "refused: \(answer?.1 ?? "")")
        XCTAssertTrue(path.hasPrefix(folder.path))
        XCTAssertTrue(path.hasSuffix(".png"))
        XCTAssertFalse(path.contains(" "))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), image)

        // Only the newest `keep` stay.
        for n in 0..<3 {
            let more = c.upload(Data([UInt8(n)]), name: "x.jpg")
            wait(for: [probe.expect(self, "uploaded \(n)") { events in
                events.contains { if case .uploaded(more, _, _) = $0 { return true } else { return false } }
            }], timeout: 5)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    /// A file of many pieces goes a few at a time, each taken piece answered
    /// `uploadReady`, and arrives whole.
    func testLargeUploadIsPacedAndArrivesWhole() throws {
        let listener = startListener()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        listener.pasteFolder = PasteFolder(directory: folder)
        let (c, probe) = readyClient(listener)
        let pieces = ShellUpload.window * 3 + 1
        let image = Data((0..<(RemoteShell.uploadChunk * (pieces - 1) + 5)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let id = c.upload(image, name: "big.jpg")
        wait(for: [probe.expect(self, "uploaded") { events in
            events.contains { if case .uploaded(id, _, _) = $0 { return true } else { return false } }
        }], timeout: 20)
        let path = probe.events.get().compactMap { e -> String? in if case .uploaded(id, let path?, _) = e { return path } else { return nil } }.first
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(path))), image)
    }

    /// Past `keepBytes`, older files go, but never the newest, nor one still being written.
    func testPasteFolderKeepsAtMostKeepBytes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let paste = PasteFolder(directory: folder, keep: 10, keepBytes: 10)
        let (unfinished, open) = try paste.create(extension: "png")
        try open.write(contentsOf: Data(count: 6))
        for _ in 0..<3 {
            let (url, handle) = try paste.create(extension: "png")
            try handle.write(contentsOf: Data(count: 6))
            try handle.close()
            paste.finished(url)
        }
        paste.prune()
        XCTAssertTrue(FileManager.default.fileExists(atPath: unfinished.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        try open.close()
        paste.finished(unfinished)
        // Just saved, though the oldest: spared, so the path the phone is sent exists.
        paste.prune(sparing: unfinished)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unfinished.path))
        paste.prune()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        let big = PasteFolder(directory: folder, keep: 10, keepBytes: 0)
        big.prune()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testUploadRefusesWhatCantBePasted() {
        let listener = startListener()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        listener.pasteFolder = PasteFolder(directory: folder)
        let (c, probe) = readyClient(listener)
        let script = c.upload(Data("echo hi".utf8), name: "run.sh")
        let huge = c.upload(Data(count: RemoteShell.maxUpload + 1), name: "big.png")
        wait(for: [probe.expect(self, "both refused") { events in
            let ids = events.compactMap { e -> String? in if case .uploaded(let id, nil, _) = e { return id } else { return nil } }
            return ids.contains(script) && ids.contains(huge)
        }], timeout: 10)
        let reasons = Dictionary(uniqueKeysWithValues: probe.events.get().compactMap { e -> (String, String)? in
            if case .uploaded(let id, nil, let reason?) = e { return (id, reason) } else { return nil }
        })
        XCTAssertEqual(reasons[script], ShellUpload.badRequest)
        XCTAssertEqual(reasons[huge], ShellUpload.tooLarge)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0, 0)
    }

    /// `tail` asks for the end of a transcript only: the latest output, not the start.
    func testTranscriptTail() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        let id = openSession(c, probe)
        c.input(Data("echo first-$((6*7)); i=0; while [ $i -lt 400 ]; do echo filler-$i-xxxxxxxxxxxxxxxxxxxx; i=$((i+1)); done; echo last-$((6*7))\nexit\n".utf8))
        wait(for: [probe.expect(self, "ended") { $0.contains { if case .ended(id, _) = $0 { return true } else { return false } } }],
             timeout: 20)
        // Two requests for the same session at once: each piece names the one it answers.
        let all = c.requestTranscript(id)
        let end = c.requestTranscript(id, tail: 2048)
        XCTAssertNotEqual(all, end)
        wait(for: [probe.expect(self, "both transcripts done") { events in
            Set(events.compactMap { if case .transcript(id, _, true, let ref) = $0 { return ref } else { return nil } }) == [all, end]
        }], timeout: 5)
        let text = probe.events.get().reduce(Data()) { acc, e in
            if case .transcript(id, let d, _, end) = e { return acc + d } else { return acc }
        }
        XCTAssertLessThanOrEqual(text.count, 2048)
        XCTAssertTrue(String(decoding: text, as: UTF8.self).contains("last-42\r\n"))
        XCTAssertFalse(String(decoding: text, as: UTF8.self).contains("first-42\r\n"))
        // The host starts a tail at a line, not partway through one.
        XCTAssertTrue(String(decoding: text, as: UTF8.self).hasPrefix("filler-"), String(decoding: text.prefix(40), as: UTF8.self))
        let whole = probe.events.get().reduce(Data()) { acc, e in
            if case .transcript(id, let d, _, all) = e { return acc + d } else { return acc }
        }
        XCTAssertTrue(String(decoding: whole, as: UTF8.self).contains("first-42\r\n"))
        XCTAssertFalse(probe.events.get().contains { if case .transcript(_, _, _, nil) = $0 { return true } else { return false } })
    }

    /// Output larger than one chunk arrives in several `output` lines and in full.
    func testLargeOutputIsChunked() {
        let listener = startListener()
        let (c, probe) = readyClient(listener)
        let id = openSession(c, probe)
        c.input(Data("i=0; while [ $i -lt 2000 ]; do echo line-$i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; i=$((i+1)); done; echo all-$((6*7))-done\n".utf8))
        wait(for: [probe.expect(self, "all output") { _ in probe.output(id).contains("all-42-done\r\n") }], timeout: 20)
        XCTAssertTrue(probe.output(id).contains("line-1999-"))
        for case .output(_, let d) in probe.events.get() { XCTAssertLessThanOrEqual(d.count, RemoteShell.outputChunk) }
    }

    /// After proof, malformed or unknown requests are answered, not fatal.
    func testBadRequestsAreAnswered() {
        let listener = startListener()
        let (stream, _) = rawAuthorized(listener)
        let replies = Locked(Data())
        stream.send(Data("not json\n{\"t\":\"frobnicate\"}\n{\"t\":\"attach\",\"session\":\"nope\",\"cols\":80,\"rows\":24}\n{\"t\":\"ping\"}\n".utf8),
                    isComplete: false) { _ in }
        let got = expectation(description: "replies")
        func read() {
            stream.receive(maximumLength: 65536) { data, complete, error in
                if let data { replies.set(replies.get() + data) }
                let lines = replies.get().split(separator: 0x0A).compactMap { try? ShellEnvelope.decode(Data($0)) }
                if lines.contains(where: { $0.t == "pong" }) {
                    let errors = lines.filter { $0.t == "error" }.map(\.reason)
                    XCTAssertEqual(errors, ["bad_request", "bad_request", "no_such_session"])
                    got.fulfill(); return
                }
                if complete || error != nil { return }
                read()
            }
        }
        read()
        wait(for: [got], timeout: 5)
    }

    /// Requests sent right after `open` are answered after it, in order.
    func testRequestsAfterOpenWaitForIt() {
        let listener = startListener()
        let (stream, _) = rawAuthorized(listener)
        let replies = Locked(Data())
        stream.send(Data("{\"t\":\"open\",\"cols\":80,\"rows\":24}\n{\"t\":\"list\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let got = expectation(description: "replies")
        func read() {
            stream.receive(maximumLength: 65536) { data, complete, error in
                if let data { replies.set(replies.get() + data) }
                let lines = replies.get().split(separator: 0x0A).compactMap { try? ShellEnvelope.decode(Data($0)) }
                if lines.contains(where: { $0.t == "pong" }) {
                    let kinds = lines.map(\.t).filter { ["opened", "sessions", "pong"].contains($0) }
                    XCTAssertEqual(Array(kinds.suffix(3)), ["opened", "sessions", "pong"])
                    let id = lines.first { $0.t == "opened" }?.session
                    XCTAssertNotNil(id)
                    XCTAssertTrue(lines.last { $0.t == "sessions" }?.sessions?.contains { $0.id == id } ?? false,
                                  "the list sent after open has the new session")
                    got.fulfill(); return
                }
                if complete || error != nil { return }
                read()
            }
        }
        read()
        wait(for: [got], timeout: 10)
    }

    /// A shell that is slow to start holds up only the phone that asked for it.
    func testASlowOpenDoesNotHoldUpOtherPhones() {
        manager.closeAll()
        manager = ShellSessionManager(
            transcripts: store,
            command: { Thread.sleep(forTimeInterval: 1.5); return ("/bin/sh", []) },
            environment: { ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "$ "] },
            directory: URL(fileURLWithPath: "/tmp"))
        let listener = startListener()
        let (a, aProbe) = readyClient(listener)
        let (b, bProbe) = readyClient(listener)
        let listed = { bProbe.events.get().filter { if case .sessions = $0 { return true } else { return false } }.count }
        let before = listed()
        a.open(cols: 80, rows: 24)
        Thread.sleep(forTimeInterval: 0.2)   // the open is under way
        let asked = Date()
        b.list()
        wait(for: [bProbe.expect(self, "B answered") { _ in listed() > before }], timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 0.8, "B was answered while A's shell was starting")
        wait(for: [aProbe.expect(self, "A opened") { _ in aProbe.opened != nil }], timeout: 5)
    }

    /// An authorized connection that sends a line longer than the limit is closed.
    func testOverlongLineAfterProofCloses() {
        let listener = startListener()
        let (stream, _) = rawAuthorized(listener)
        let closed = expectation(description: "closed")
        stream.send(Data(repeating: 0x61, count: RemoteShell.lineLimit + 70_000), isComplete: false) { _ in }
        func drain() {
            stream.receive(maximumLength: 65536) { _, complete, error in
                if complete || error != nil { closed.fulfill() } else { drain() }
            }
        }
        drain()
        wait(for: [closed], timeout: 5)
    }

    /// Dials with TLS, answers the challenge, and reads up to `ready`'s line.
    private func rawAuthorized(_ listener: ShellListener) -> (ConnectionStream, Data) {
        let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: listener.port!)!),
                                      using: WirelessLink.pinnedClientParameters(pin: identity.fingerprint, peerToPeer: false))
        let stream = ConnectionStream(connection, queue: .global())
        addTeardownBlock { stream.cancel() }
        let ready = expectation(description: "ready")
        let rest = Locked(Data())
        let key = self.key
        WirelessLink.readLine(stream) { result in
            guard case .success(let (line, _)) = result, let challenge = try? ShellEnvelope.decode(line),
                  let nonce = challenge.nonce.flatMap({ Data(base64Encoded: $0) }) else { return XCTFail("no challenge") }
            var proof = ShellEnvelope(t: ShellEnvelope.proof)
            proof.phoneID = "phone-1"
            proof.mac = RemoteShell.proof(shellKey: key, nonce: nonce).base64EncodedString()
            stream.send(try! proof.encodedLine(), isComplete: false) { _ in }
            WirelessLink.readLine(stream) { result in
                guard case .success(let (line, more)) = result, (try? ShellEnvelope.decode(line))?.t == "ready" else { return XCTFail("not ready") }
                rest.set(more)
                ready.fulfill()
            }
        }
        wait(for: [ready], timeout: 5)
        return (stream, rest.get())
    }

    // MARK: Pre-auth limits (as the wireless listener)

    /// Anyone on the network can connect: one address may hold two
    /// handshakes, and a third from it is refused at once.
    func testOneAddressCannotHoldEveryHandshakeSlot() {
        let port = NWEndpoint.Port(rawValue: startListener().port!)!
        let held = Locked<[NWConnection]>([])
        addTeardownBlock { held.get().forEach { $0.cancel() } }
        func connect(_ closed: XCTestExpectation) {
            let c = NWConnection(host: "127.0.0.1", port: port, using: .tcp)   // never starts TLS
            held.set(held.get() + [c])
            c.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, complete, error in
                    if complete || error != nil { closed.fulfill() }
                }
            }
            c.start(queue: .global())
        }
        let first = expectation(description: "first kept"), second = expectation(description: "second kept")
        first.isInverted = true; second.isInverted = true
        connect(first); connect(second)
        Thread.sleep(forTimeInterval: 0.3)   // both accepted before the third arrives
        let third = expectation(description: "third refused")
        connect(third)
        wait(for: [third], timeout: 3)
        wait(for: [first, second], timeout: 0.5)
    }

    /// Before it has proved anything, a connection may not send more than a
    /// proof's worth: it is closed long before the handshake would time out.
    func testOversizedFirstLineIsRefused() {
        let port = NWEndpoint.Port(rawValue: startListener().port!)!
        let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: port),
                                      using: WirelessLink.pinnedClientParameters(pin: identity.fingerprint, peerToPeer: false))
        let stream = ConnectionStream(connection, queue: .global())
        addTeardownBlock { stream.cancel() }
        let closed = expectation(description: "closed")
        WirelessLink.readLine(stream) { result in   // the challenge
            guard case .success = result else { return XCTFail("no challenge") }
            stream.send(Data(repeating: 0x61, count: ShellListener.proofLineLimit + 4096), isComplete: false) { _ in }
            func drain() {
                stream.receive(maximumLength: 65536) { _, complete, error in
                    if complete || error != nil { closed.fulfill() } else { drain() }
                }
            }
            drain()
        }
        wait(for: [closed], timeout: WirelessLink.handshakeTimeout / 2)
    }

    // MARK: Client

    /// An address that accepts TCP but never answers TLS (a blackholed route,
    /// say) does not hold up the next one beyond the stagger.
    func testASilentFirstAddressDoesNotDelayAGoodSecondOne() throws {
        let listener = startListener()
        let silent = try NWListener(using: .tcp)
        let held = Locked<[NWConnection]>([])
        silent.newConnectionHandler = { c in held.set(held.get() + [c]); c.start(queue: .global()) }
        let silentReady = expectation(description: "silent listening")
        silent.stateUpdateHandler = { if case .ready = $0 { silentReady.fulfill() } }
        silent.start(queue: .global())
        addTeardownBlock { silent.cancel(); held.get().forEach { $0.cancel() } }
        wait(for: [silentReady], timeout: 5)

        let credential = ShellCredential(macID: "mac", macName: "Test Mac", certSHA256: identity.fingerprint, shellKey: key,
                                         phoneID: "phone-1", port: listener.port!, addresses: ["127.0.0.1"])
        let probe = Probe()
        let c = ShellClient(credential: credential, queue: DispatchQueue(label: "probe")) { probe.record($0) }
        addTeardownBlock { c.disconnect() }
        let started = Date()
        c.connect(discovered: .hostPort(host: "127.0.0.1", port: silent.port!))
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.25 + 1.5,
                          "the good address must not wait for the silent one to time out")
        XCTAssertGreaterThanOrEqual(held.get().count, 1, "the silent address was dialled first")
        c.list()
        wait(for: [probe.expect(self, "served") { $0.filter { if case .sessions = $0 { return true } else { return false } }.count >= 2 }],
             timeout: 5)
        XCTAssertFalse(probe.disconnected)
    }

    /// A ready connection whose path goes dead without closing (the cable
    /// pulled while it used the cable's network) is given up once the Mac
    /// has been silent for `Liveness.silence`, so the phone can dial again.
    func testASilentConnectionIsGivenUp() throws {
        let listener = startListener()
        let proxy = try StallingProxy(to: listener.port!)
        addTeardownBlock { proxy.stop() }
        let liveness = ShellClient.Liveness(interval: 0.2, silence: 0.6, probe: 0.5)
        let (c, probe) = proxiedClient(proxy, listener: listener, liveness: liveness)
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 5)

        proxy.stall()
        let stalled = Date()
        wait(for: [probe.expect(self, "given up") { _ in probe.disconnected }], timeout: 3)
        XCTAssertLessThan(Date().timeIntervalSince(stalled), liveness.silence + 0.6)
        let error = probe.events.get().compactMap { if case .disconnected(let e) = $0 { return e } else { return nil } }.first
        XCTAssertEqual(error as? ShellClient.ConnectError, .stoppedAnswering)
        _ = c
    }

    /// A quiet connection stays: the client pings and the Mac's pongs keep
    /// it alive well past `Liveness.silence`.
    func testAQuietConnectionThatAnswersPingsStays() throws {
        let listener = startListener()
        let proxy = try StallingProxy(to: listener.port!)
        addTeardownBlock { proxy.stop() }
        let (c, probe) = proxiedClient(proxy, listener: listener, liveness: ShellClient.Liveness(interval: 0.2, silence: 0.6, probe: 0.5))
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 5)

        let quiet = expectation(description: "quiet")
        quiet.isInverted = true
        wait(for: [quiet], timeout: 2)
        XCTAssertFalse(probe.disconnected)
        XCTAssertGreaterThan(proxy.forwardedToMac.get(), 0, "pings went to the Mac")
        c.list()
        wait(for: [probe.expect(self, "served") { $0.filter { if case .sessions = $0 { return true } else { return false } }.count >= 2 }],
             timeout: 5)
    }

    private func proxiedClient(_ proxy: StallingProxy, listener: ShellListener, liveness: ShellClient.Liveness) -> (ShellClient, Probe) {
        let credential = ShellCredential(macID: "mac", macName: "Test Mac", certSHA256: identity.fingerprint, shellKey: key,
                                         phoneID: "phone-1", port: listener.port!, addresses: [])
        let probe = Probe()
        let client = ShellClient(credential: credential, queue: DispatchQueue(label: "probe"), liveness: liveness) { probe.record($0) }
        addTeardownBlock { client.disconnect() }
        client.connect(discovered: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: proxy.port)!))
        return (client, probe)
    }

    /// Forwards TCP to the listener until `stall()`, then forwards nothing
    /// more either way and closes nothing: a path that died underneath.
    private final class StallingProxy: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "stalling-proxy")
        private var stalled = false
        private var connections: [NWConnection] = []
        /// Bytes passed from the client to the listener.
        let forwardedToMac = Locked(0)
        var port: UInt16 { listener.port!.rawValue }

        init(to target: UInt16) throws {
            listener = try NWListener(using: .tcp)
            listener.newConnectionHandler = { [unowned self] inbound in
                let upstream = NWConnection(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: target)!), using: .tcp)
                connections += [inbound, upstream]
                pump(inbound, to: upstream, counting: forwardedToMac)
                pump(upstream, to: inbound, counting: nil)
                inbound.start(queue: queue)
                upstream.start(queue: queue)
            }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.start(queue: queue)
            _ = ready.wait(timeout: .now() + 5)
        }

        private func pump(_ from: NWConnection, to: NWConnection, counting: Locked<Int>?) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
                guard let self, !self.stalled else { return }
                if let data, !data.isEmpty {
                    counting?.set(counting!.get() + data.count)
                    to.send(content: data, completion: .contentProcessed { _ in })
                }
                if complete || error != nil { return }
                self.pump(from, to: to, counting: counting)
            }
        }

        func stall() { queue.sync { stalled = true } }

        func stop() {
            queue.sync {
                listener.cancel()
                connections.forEach { $0.cancel() }
            }
        }
    }

    // MARK: Screen

    /// Reads from `stream` until `done` holds for everything read so far
    /// (or, with `orEnd`, until the stream ends).
    private func read(_ stream: ConnectionStream, _ description: String, orEnd: Bool = false, timeout: TimeInterval = 5,
                      until done: @escaping @Sendable (Data) -> Bool) -> Data {
        let got = expectation(description: description)
        let buffer = Locked(Data())
        @Sendable func next() {
            stream.receive(maximumLength: 65536) { data, complete, error in
                if let data { buffer.set(buffer.get() + data) }
                if done(buffer.get()) { got.fulfill(); return }
                if complete || error != nil { if orEnd { got.fulfill() }; return }
                next()
            }
        }
        next()
        wait(for: [got], timeout: timeout)
        return buffer.get()
    }

    private static func lines(_ data: Data) -> [ShellEnvelope] {
        data.split(separator: 0x0A).compactMap { try? ShellEnvelope.decode(Data($0)) }
    }

    /// A stand-in for Screen Sharing on loopback: says the RFB banner, then
    /// records what it is sent.
    private final class FakeScreenSharing: @unchecked Sendable {
        let listener: NWListener
        let received = Locked(Data())
        let connection = Locked<NWConnection?>(nil)
        var port: UInt16 { listener.port!.rawValue }

        init(_ test: XCTestCase) throws {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
            let ready = test.expectation(description: "fake Screen Sharing listening")
            listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
            listener.newConnectionHandler = { [self] connection in
                self.connection.set(connection)
                connection.start(queue: .global())
                connection.send(content: Data("RFB 003.889\n".utf8), completion: .idempotent)
                read(connection)
            }
            listener.start(queue: .global())
            test.wait(for: [ready], timeout: 5)
        }

        private func read(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, complete, error in
                if let data { received.set(received.get() + data) }
                if !complete && error == nil { read(connection) }
            }
        }

        func stop() { connection.get()?.cancel(); listener.cancel() }
    }

    /// A port nothing listens on.
    private func closedPort() throws -> UInt16 {
        let probe = try FakeScreenSharing(self)
        let port = probe.port
        probe.stop()
        return port
    }

    func testScreenNeedsScreenAccess() {
        let listener = startListener()
        let (stream, _) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"screen\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(read(stream, "replies") { Self.lines($0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["screen_not_allowed"])
        XCTAssertFalse(replies.contains { $0.t == ShellEnvelope.screenReady })
    }

    func testScreenSharingOffIsReportedAndTheConnectionCarriesOn() throws {
        let listener = startListener()
        listener.screenAllowed = { $0 == "phone-1" }
        listener.gate.screenPort.set(try closedPort())
        listener.screenSharingVerified = { true }
        let (stream, _) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"screen\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(read(stream, "replies") { Self.lines($0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["screen_unavailable"])
    }

    /// A process of the user's can listen on Screen Sharing's port while it
    /// is off, and the phone would send it the Mac password: nothing is
    /// relayed until the check says the port is really Screen Sharing's, and
    /// nothing at all without a check.
    func testScreenIsNotRelayedToAnUnverifiedListener() throws {
        let refuses: @Sendable () async -> Bool = { false }
        let hangs: @Sendable () async -> Bool = { try? await Task.sleep(for: .seconds(30)); return true }
        for check in [refuses, nil, hangs] {
            let fake = try FakeScreenSharing(self)
            addTeardownBlock { fake.stop() }
            let listener = startListener()
            listener.screenAllowed = { _ in true }
            listener.gate.screenPort.set(fake.port)
            listener.screenSharingVerified = check
            let (stream, _) = rawAuthorized(listener)
            stream.send(Data("{\"t\":\"screen\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
            let replies = Self.lines(read(stream, "replies", timeout: 10) { Self.lines($0).contains { $0.t == "pong" } })
            XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["screen_unavailable"])
            XCTAssertFalse(replies.contains { $0.t == ShellEnvelope.screenReady })
            XCTAssertNil(fake.connection.get(), "the impostor was never dialled")
        }
    }

    /// The check runs before the dial, and once per request.
    func testScreenSharingIsCheckedBeforeEveryRelay() throws {
        let fake = try FakeScreenSharing(self)
        addTeardownBlock { fake.stop() }
        let checks = Locked(0)
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.gate.screenPort.set(fake.port)
        listener.screenSharingVerified = {
            XCTAssertNil(fake.connection.get(), "checked before dialling")
            checks.set(checks.get() + 1)
            return true
        }
        let (stream, _) = rawAuthorized(listener)
        stream.send(try ShellEnvelope(t: ShellEnvelope.screen).encodedLine(), isComplete: false) { _ in }
        _ = read(stream, "screenReady") { $0.firstRange(of: Data("RFB".utf8)) != nil }
        XCTAssertEqual(checks.get(), 1)
    }

    /// After `screenReady` the connection is Screen Sharing's, both ways,
    /// until either end closes; the owner hears who started and stopped.
    func testScreenIsRelayedBothWays() throws {
        let fake = try FakeScreenSharing(self)
        addTeardownBlock { fake.stop() }
        let events = Locked<[String]>([])
        let viewers = Locked<[Bool]>([])
        let listener = startListener(events: events)
        listener.screenAllowed = { _ in true }
        listener.onScreenViewer = { phoneID, label, viewing in
            XCTAssertEqual(phoneID, "phone-1"); XCTAssertEqual(label, "Test iPhone")
            viewers.set(viewers.get() + [viewing])
        }
        listener.gate.screenPort.set(fake.port)
        listener.screenSharingVerified = { true }
        let (stream, _) = rawAuthorized(listener)
        stream.send(try ShellEnvelope(t: ShellEnvelope.screen).encodedLine(), isComplete: false) { _ in }
        let banner = Data("RFB 003.889\n".utf8)
        let got = read(stream, "screenReady and the banner") { data in
            guard let ready = data.firstRange(of: Data("{\"t\":\"screenReady\"}\n".utf8)) else { return false }
            return data[ready.upperBound...].count >= banner.count
        }
        let afterReady = got[got.firstRange(of: Data("{\"t\":\"screenReady\"}\n".utf8))!.upperBound...]
        XCTAssertEqual(Data(afterReady), banner, "nothing between screenReady and Screen Sharing's bytes")
        XCTAssertEqual(viewers.get(), [true])

        stream.send(Data("RFB 003.008\n".utf8), isComplete: false) { _ in }
        waitUntil("Screen Sharing got the phone's bytes") { fake.received.get() == Data("RFB 003.008\n".utf8) }

        // Screen Sharing hangs up: so does the phone's connection.
        fake.connection.get()?.cancel()
        _ = read(stream, "closed", orEnd: true) { _ in false }
        waitUntil("the owner heard the viewer leave") { viewers.get() == [true, false] }
        XCTAssertEqual(events.get().filter { $0.contains("screen") },
                       ["Test iPhone started viewing the screen", "Test iPhone stopped viewing the screen"])
    }

    func testScreenVideoUnavailableIsReportedAndTheConnectionCarriesOn() {
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.screenVideo = { _, _ in nil }
        let (stream, _) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"screenVideo\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(read(stream, "replies") { Self.lines($0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["screen_video_unavailable"])
    }

    /// A phone gets two views of the screen at once; a third is refused
    /// with a reason, and a refused or closed view frees its place.
    func testScreenViewsAreCapped() {
        let listener = startListener()
        let views = ScreenViewLimit()
        listener.screenViews = views
        listener.screenAllowed = { _ in true }
        let available = Locked(true)
        let sources = Locked<[FakeVideoSource]>([])
        listener.screenVideo = { _, _ in
            guard available.get() else { return nil }
            let source = FakeVideoSource()
            sources.set(sources.get() + [source])
            return source
        }

        available.set(false)
        let (shell, _) = rawAuthorized(listener)
        shell.send(Data("{\"t\":\"screenVideo\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        _ = read(shell, "unavailable") { Self.lines($0).contains { $0.t == "pong" } }
        XCTAssertEqual(views.count, 0, "a view the Mac could not make holds no place")
        available.set(true)

        for _ in 0..<2 {
            let (stream, _) = rawAuthorized(listener)
            stream.send(try! ShellEnvelope(t: ShellEnvelope.screenVideo).encodedLine(), isComplete: false) { _ in }
            _ = read(stream, "screenVideoReady") { $0.firstRange(of: Data("{\"t\":\"screenVideoReady\"}\n".utf8)) != nil }
        }
        XCTAssertEqual(views.count, 2)
        shell.send(Data("{\"t\":\"screenVideo\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(read(shell, "refused") { Self.lines($0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["too_many_screens"])

        waitUntil("both sources started") { sources.get().count == 2 && sources.get().allSatisfy { $0.ended.get() != nil } }
        sources.get()[0].ended.get()?()
        waitUntil("the closed view's place is free") { views.count == 1 }
    }

    func testScreenViewLimitCountsInAll() {
        let views = ScreenViewLimit(maxPerPhone: 2, maxTotal: 3)
        XCTAssertTrue(views.take("a")); XCTAssertTrue(views.take("a"))
        XCTAssertFalse(views.take("a"), "two per phone")
        XCTAssertTrue(views.take("b"))
        XCTAssertFalse(views.take("c"), "three in all")
        views.release("a")
        XCTAssertTrue(views.take("c"))
        XCTAssertEqual(RemoteShell.maxScreenViewsPerPhone, 2)
        XCTAssertEqual(RemoteShell.maxScreenViews, 4)
    }

    func testScreenVideoNeedsScreenAccess() {
        let made = Locked(false)
        let listener = startListener()
        listener.screenVideo = { _, _ in made.set(true); return FakeVideoSource() }
        let (stream, _) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"screenVideo\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(read(stream, "replies") { Self.lines($0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["screen_not_allowed"])
        XCTAssertFalse(made.get())
    }

    /// After `screenVideoReady` the connection is the source's, both ways;
    /// the source ending closes it, and the owner hears who came and went.
    func testScreenVideoHandsTheConnectionToTheSource() throws {
        let source = FakeVideoSource()
        let viewers = Locked<[Bool]>([])
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.screenVideo = { phoneID, _ in XCTAssertEqual(phoneID, "phone-1"); return source }
        listener.onScreenViewer = { _, _, viewing in viewers.set(viewers.get() + [viewing]) }
        let (stream, _) = rawAuthorized(listener)
        stream.send(try ShellEnvelope(t: ShellEnvelope.screenVideo).encodedLine(), isComplete: false) { _ in }
        _ = read(stream, "screenVideoReady") { $0.firstRange(of: Data("{\"t\":\"screenVideoReady\"}\n".utf8)) != nil }
        waitUntil("the source started") { source.stream.get() != nil }
        XCTAssertEqual(viewers.get(), [true])

        stream.send(Data([1, 2, 3]), isComplete: false) { _ in }
        let received = Locked(Data())
        source.stream.get()?.receive(maximumLength: 100) { data, _, _ in received.set(data ?? Data()) }
        waitUntil("the source reads the phone's bytes") { received.get() == Data([1, 2, 3]) }
        source.stream.get()?.send(Data([9, 9]), isComplete: false) { _ in }
        _ = read(stream, "the source's bytes") { $0.firstRange(of: Data([9, 9])) != nil }

        source.ended.get()?()
        _ = read(stream, "closed", orEnd: true) { _ in false }
        waitUntil("the owner heard the viewer leave") { viewers.get() == [true, false] }
        XCTAssertTrue(source.stopped.get(), "closing the connection stops the source")
    }

    /// Turning screen access off ends a view of the screen at once; the same
    /// phone's shell connection stays.
    func testDisconnectScreenLeavesShellConnections() throws {
        let fake = try FakeScreenSharing(self)
        addTeardownBlock { fake.stop() }
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.gate.screenPort.set(fake.port)
        listener.screenSharingVerified = { true }
        let (shell, _) = rawAuthorized(listener)
        let (screen, _) = rawAuthorized(listener)
        screen.send(try ShellEnvelope(t: ShellEnvelope.screen).encodedLine(), isComplete: false) { _ in }
        _ = read(screen, "screenReady") { $0.firstRange(of: Data("RFB".utf8)) != nil }
        listener.disconnectScreen(phoneID: "phone-1")
        let ended = expectation(description: "screen connection closed")
        @Sendable func drain() {
            screen.receive(maximumLength: 65536) { _, complete, error in
                if complete || error != nil { ended.fulfill() } else { drain() }
            }
        }
        drain()
        wait(for: [ended], timeout: 5)
        shell.send(Data("{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        _ = read(shell, "pong") { Self.lines($0).contains { $0.t == "pong" } }
    }

    /// The phone's client end to end: it asks, gets the stream handed over,
    /// and reads Screen Sharing's banner from it (some of it may have come
    /// with `screenReady`).
    func testClientHandsOverTheScreenStream() throws {
        let fake = try FakeScreenSharing(self)
        addTeardownBlock { fake.stop() }
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.gate.screenPort.set(fake.port)
        listener.screenSharingVerified = { true }
        let (client, probe) = readyClient(listener)
        client.requestScreen()
        wait(for: [probe.expect(self, "handed over") { $0.contains { if case .screen = $0 { true } else { false } } }], timeout: 5)
        guard case let .screen(stream, initial)? = probe.events.get().last else { return XCTFail("no screen") }
        addTeardownBlock { stream.cancel() }
        let banner = Data("RFB 003.889\n".utf8)
        let got = Locked(initial)
        let done = expectation(description: "banner")
        @Sendable func next() {
            if got.get().count >= banner.count { return done.fulfill() }
            stream.receive(maximumLength: 65536) { data, complete, error in
                if let data { got.set(got.get() + data) }
                if complete || error != nil { return }
                next()
            }
        }
        next()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(got.get(), banner)
        XCTAssertFalse(probe.disconnected, "a hand-over is not a disconnect")
    }

    // MARK: Mac state and control

    private static func state(_ events: [ShellClient.Event]) -> [MacState] {
        events.compactMap { if case .macState(let s) = $0 { s } else { nil } }
    }

    func testMacStateFollowsReadyAndIsPushedAgain() {
        let listener = startListener()
        let awake = Locked(false)
        listener.macState = { $0 == "phone-1" ? MacState(awake: awake.get(), control: true) : nil }
        let (_, probe) = readyClient(listener)
        wait(for: [probe.expect(self, "state") { Self.state($0) == [MacState(awake: false, control: true)] }], timeout: 5)
        awake.set(true)
        listener.pushMacState()
        wait(for: [probe.expect(self, "pushed") { Self.state($0).last == MacState(awake: true, control: true) }], timeout: 5)
    }

    func testNoMacStateWithoutAProvider() {
        let listener = startListener()
        let (_, probe) = readyClient(listener)
        wait(for: [probe.expect(self, "sessions") { $0.contains { if case .sessions = $0 { true } else { false } } }], timeout: 5)
        listener.pushMacState()
        let (_, second) = readyClient(listener)
        wait(for: [second.expect(self, "sessions") { $0.contains { if case .sessions = $0 { true } else { false } } }], timeout: 5)
        XCTAssertTrue(Self.state(probe.events.get()).isEmpty)
    }

    func testSessionsArePushedUnasked() throws {
        let listener = startListener()
        let (_, probe) = readyClient(listener)
        wait(for: [probe.expect(self, "first list") { $0.contains { if case .sessions = $0 { true } else { false } } }], timeout: 5)
        let id = try manager.open(phoneLabel: "Test iPhone", cols: 80, rows: 24)
        listener.pushSessions()
        wait(for: [probe.expect(self, "pushed") { events in
            events.contains { if case .sessions(let list) = $0 { list.map(\.id) == [id] } else { false } }
        }], timeout: 5)
    }

    func testEventsAreAnsweredFromTheProvider() {
        let listener = startListener()
        listener.macEvents = { phoneID, since in
            ([MacEvent(t: since + 1, kind: "awake", title: "\(phoneID) asked")], [BatterySample(t: since, level: 0.5)])
        }
        let (client, probe) = readyClient(listener)
        client.requestEvents(since: Date(timeIntervalSince1970: 1_800_000_000))
        wait(for: [probe.expect(self, "events") { events in
            events.contains { if case let .events(since, list, battery) = $0 {
                since == 1_800_000_000 && list.map(\.title) == ["phone-1 asked"] && battery.map(\.level) == [0.5]
            } else { false } }
        }], timeout: 5)
    }

    func testEventsWithoutAProviderAreABadRequest() {
        let listener = startListener()
        let (client, probe) = readyClient(listener)
        client.requestEvents(since: .now)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.badRequest] }], timeout: 5)
    }

    private static let pushRegistration = PushRegistration(token: String(repeating: "ab", count: 32), environment: PushRegistration.sandbox,
                                                           topic: "dev.example.ios", key: Data(repeating: 7, count: 32).base64EncodedString(), mac: "mac-1")

    /// A phone asking for notices reaches the handler with its ID, and hears whether the Mac will send them.
    func testAPushRegistrationReachesTheHandlerAndIsAnswered() {
        let listener = startListener()
        let asked = Locked<[String]>([])
        listener.onPushRegistration = { phoneID, registration in
            asked.set(asked.get() + ["\(phoneID) \(registration?.mac ?? "stop")"])
            return true
        }
        let (client, probe) = readyClient(listener)
        client.setPush(Self.pushRegistration)
        wait(for: [probe.expect(self, "answered") { Self.pushStates($0) == [true] }], timeout: 5)
        client.setPush(nil)
        wait(for: [probe.expect(self, "stopped") { Self.pushStates($0) == [true, false] }], timeout: 5)
        XCTAssertEqual(asked.get(), ["phone-1 mac-1", "phone-1 stop"])
        XCTAssertTrue(probe.failures.isEmpty)
    }

    func testAPushRegistrationWithoutAKeyOnTheMacIsAnsweredFalse() {
        let listener = startListener()
        let (client, probe) = readyClient(listener)
        client.setPush(Self.pushRegistration)
        wait(for: [probe.expect(self, "answered") { Self.pushStates($0) == [false] }], timeout: 5)
    }

    func testAMalformedPushRegistrationIsABadRequest() {
        let listener = startListener()
        listener.onPushRegistration = { _, _ in XCTFail("never asked"); return true }
        let (client, probe) = readyClient(listener)
        var bad = Self.pushRegistration
        bad.token = "../../evil"
        client.setPush(bad)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.badRequest] }], timeout: 5)
    }

    private static func pushStates(_ events: [ShellClient.Event]) -> [Bool] {
        events.compactMap { if case .pushState(let on) = $0 { on } else { nil } }
    }

    func testControlRequestsReachTheHandlerWithThePhone() {
        let listener = startListener()
        let asked = Locked<[String]>([])
        listener.onMacControl = { phoneID, label, change in
            asked.set(asked.get() + ["\(phoneID) \(label) \(change)"])
            return nil
        }
        let (client, probe) = readyClient(listener)
        client.setAwake(true)
        client.setVPN(false)
        waitUntil("both asked") { asked.get().count == 2 }
        XCTAssertEqual(asked.get(), ["phone-1 Test iPhone awake(true)", "phone-1 Test iPhone vpn(false)"])
        XCTAssertTrue(probe.failures.isEmpty)
    }

    /// Locking goes through the same gate as Keep awake and the VPN, and is answered with the Mac's state.
    func testALockRequestReachesTheHandlerAndIsAnswered() {
        let listener = startListener()
        let asked = Locked<[MacControl]>([])
        listener.macState = { _ in MacState(control: true, locked: !asked.get().isEmpty) }
        listener.onMacControl = { _, _, change in
            asked.set(asked.get() + [change])
            return nil
        }
        let (client, probe) = readyClient(listener)
        wait(for: [probe.expect(self, "state") { Self.state($0).count == 1 }], timeout: 5)
        client.lockMac()
        wait(for: [probe.expect(self, "answered") { Self.state($0).last?.locked == true }], timeout: 5)
        XCTAssertEqual(asked.get(), [.lock])
        XCTAssertTrue(probe.failures.isEmpty)
    }

    func testALockRequestFromAPhoneNotAllowedIsRefused() {
        let listener = startListener()
        listener.onMacControl = { _, _, _ in .notAllowed }
        let (client, probe) = readyClient(listener)
        client.lockMac()
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.notAllowed] }], timeout: 5)
    }

    /// The Mac holding its state (a limit refusing Keep awake) still answers
    /// the phone that asked, so its spinner always stops.
    func testAnAcceptedRequestIsAnsweredEvenWhenNothingChanges() {
        let listener = startListener()
        listener.macState = { _ in MacState(awake: false, awakeStopped: MacState.stoppedBattery, control: true) }
        listener.onMacControl = { _, _, _ in nil }
        let (client, probe) = readyClient(listener)
        wait(for: [probe.expect(self, "state") { Self.state($0).count == 1 }], timeout: 5)
        client.setAwake(true)
        wait(for: [probe.expect(self, "answered") { Self.state($0).count == 2 }], timeout: 5)
        XCTAssertTrue(probe.failures.isEmpty)
    }

    func testARefusedControlRequestIsAnswered() {
        let listener = startListener()
        listener.onMacControl = { _, _, _ in .notAllowed }
        let (client, probe) = readyClient(listener)
        client.setVPN(false)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.notAllowed] }], timeout: 5)
        XCTAssertFalse(probe.disconnected, "the connection carries on")
    }

    func testControlWithoutAHandlerIsABadRequest() {
        let listener = startListener()
        let (client, probe) = readyClient(listener)
        client.setAwake(true)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.badRequest] }], timeout: 5)
    }

    func testClientIsToldWhenTheScreenIsNotAllowed() {
        let listener = startListener()
        let (client, probe) = readyClient(listener)
        client.requestScreen()
        wait(for: [probe.expect(self, "refused") { $0.contains { if case .failed(.screenNotAllowed, _) = $0 { true } else { false } } }],
             timeout: 5)
    }

    /// Against this Mac's real Screen Sharing, when asked for
    /// (`PASSTHROUGH_LIVE_SCREEN=1`) and it is on: Apple's banner comes
    /// through the relay.
    func testLiveScreenSharingBanner() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PASSTHROUGH_LIVE_SCREEN"] == "1",
                          "set PASSTHROUGH_LIVE_SCREEN=1 with Screen Sharing on")
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.screenSharingVerified = { true }   // the test asserts it is the real one
        let (stream, _) = rawAuthorized(listener)
        stream.send(try ShellEnvelope(t: ShellEnvelope.screen).encodedLine(), isComplete: false) { _ in }
        let got = read(stream, "banner", orEnd: true) { $0.firstRange(of: Data("RFB 003.".utf8)) != nil || Self.lines($0).contains { $0.t == "error" } }
        XCTAssertNotNil(got.firstRange(of: Data("{\"t\":\"screenReady\"}\nRFB 003.".utf8)), String(decoding: got, as: UTF8.self))
    }

    /// The whole path against this Mac's real Screen Sharing: the phone's
    /// client asks, the relay hands over, and the viewer logs in with
    /// Apple's method and gets a frame. Needs Screen Sharing on and
    /// `PASSTHROUGH_LIVE_SCREEN=1`, `PASSTHROUGH_SCREEN_USER` and
    /// `PASSTHROUGH_SCREEN_PASSWORD` (this Mac's account).
    func testLiveScreenSharingLogin() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PASSTHROUGH_LIVE_SCREEN"] == "1", let user = env["PASSTHROUGH_SCREEN_USER"],
              let password = env["PASSTHROUGH_SCREEN_PASSWORD"] else {
            throw XCTSkip("set PASSTHROUGH_LIVE_SCREEN=1, PASSTHROUGH_SCREEN_USER and PASSTHROUGH_SCREEN_PASSWORD with Screen Sharing on")
        }
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.screenSharingVerified = { true }
        let (client, probe) = readyClient(listener)
        client.requestScreen()
        wait(for: [probe.expect(self, "handed over") { $0.contains { if case .screen = $0 { true } else { false } } }], timeout: 10)
        guard case let .screen(stream, initial)? = probe.events.get().last else { return XCTFail("no screen") }
        let events = Locked<[RFBClient.Event]>([])
        let framed = expectation(description: "a frame")
        let rfb = RFBClient(stream: stream, initialBytes: initial, login: .init(username: user, password: password), queue: .global()) { event in
            events.set(events.get() + [event])
            switch event {
            case .frame: framed.fulfill()
            case let .closed(failure): XCTFail("closed: \(String(describing: failure))"); framed.fulfill()
            default: break
            }
        }
        rfb.start()
        wait(for: [framed], timeout: 20)
        rfb.close()
        guard case let .connected(width, height, name)? = events.get().first else { return XCTFail("\(events.get())") }
        print("Screen Sharing: \(name), \(width)×\(height)")
        XCTAssertGreaterThan(width, 0)
    }

    func testCandidatesOrder() {
        let credential = ShellCredential(macID: "m", macName: "Mac", certSHA256: "x", shellKey: Data(), phoneID: "p",
                                         port: 7893, addresses: ["192.168.1.2", "fd00::2", "100.100.1.1"])
        let discovered = NWEndpoint.service(name: "Mac", type: RemoteShell.serviceType, domain: "local.", interface: nil)
        let port = NWEndpoint.Port(rawValue: 7893)!
        XCTAssertEqual(ShellClient.candidates(for: credential, discovered: discovered), [
            discovered,
            .hostPort(host: "192.168.1.2", port: port),
            .hostPort(host: "fd00::2", port: port),
            .hostPort(host: "100.100.1.1", port: port),
        ])
        XCTAssertEqual(ShellClient.candidates(for: credential, discovered: nil).count, 3)
    }
}

private final class FakeVideoSource: ScreenVideoSource, @unchecked Sendable {
    let stream = Locked<(any ByteStream)?>(nil)
    let ended = Locked<(@Sendable () -> Void)?>(nil)
    let stopped = Locked(false)

    func start(stream: any ByteStream, initialBytes: Data, ended: @escaping @Sendable () -> Void) {
        self.ended.set(ended)
        self.stream.set(stream)
    }

    func stop() { stopped.set(true) }
}

// MARK: - Screen passes

@available(macOS 15, *)
extension ShellListenerTests {
    /// A screen pass hears nothing about the Mac after `ready` (no sessions,
    /// no state) and is refused everything but the screen and pings.
    func testAScreenPassMayOnlyAskForTheScreen() {
        let listener = startListener()
        listener.screenOnly = { $0 == "phone-1" }
        listener.screenAllowed = { _ in true }
        listener.screenVideo = { _, _ in nil }
        listener.macState = { _ in MacState(awake: true) }
        let (stream, rest) = rawAuthorized(listener)
        let requests = ["list", "history", "open", "setAwake", "lock", "screenGrant", "events", "screen"]
            .map { "{\"t\":\"\($0)\",\"cols\":80,\"rows\":24,\"on\":true,\"since\":0,\"name\":\"x\",\"viewer\":\"y\"}\n" }.joined()
        stream.send(Data((requests + "{\"t\":\"screenVideo\"}\n{\"t\":\"ping\"}\n").utf8), isComplete: false) { _ in }
        let replies = Self.lines(rest + read(stream, "replies") { Self.lines(rest + $0).contains { $0.t == "pong" } })
        XCTAssertFalse(replies.contains { $0.t == ShellEnvelope.sessions || $0.t == ShellEnvelope.macState || $0.t == ShellEnvelope.opened })
        let reasons = replies.filter { $0.t == "error" }.compactMap(\.reason)
        XCTAssertEqual(reasons.filter { $0 == "screen_only" }.count, 8, "every request but the screen video, Screen Sharing's tunnel too: \(reasons)")
        XCTAssertTrue(reasons.contains("screen_video_unavailable"), "the screen request gets past the gate")
        XCTAssertTrue(manager.sessions.isEmpty)
    }

    /// The app hears when a pass connects (so earlier passes for its Mac can
    /// go), and not when a phone does.
    func testTheAppHearsWhenAPassConnects() {
        let viewerKey = WirelessLink.randomBytes(32)
        let listener = startListener(keys: Locked(["phone-1": key, "viewer.x": viewerKey]))
        let used = Locked<[String]>([])
        listener.onScreenPassUsed = { used.set(used.get() + [$0]) }
        _ = readyClient(listener)
        _ = readyClient(listener, phoneID: "viewer.x", key: viewerKey)
        let heard = expectation(description: "heard")
        DispatchQueue.global().async {
            for _ in 0..<100 where used.get().isEmpty { Thread.sleep(forTimeInterval: 0.02) }
            heard.fulfill()
        }
        wait(for: [heard], timeout: 5)
        XCTAssertEqual(used.get(), ["viewer.x"])
    }

    /// A pass's id is screen-only even when the store doesn't say so (it was
    /// removed in between) or the hook isn't set: it never gets a phone's connection.
    func testAPasssIdIsScreenOnlyWithoutTheHook() {
        let viewerKey = WirelessLink.randomBytes(32)
        let listener = startListener(keys: Locked(["viewer.x": viewerKey]))
        listener.macState = { _ in MacState(awake: true) }
        let (c, probe) = readyClient(listener, phoneID: "viewer.x", key: viewerKey)
        c.list()
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.screenOnly] }], timeout: 5)
        XCTAssertFalse(probe.events.get().contains {
            switch $0 {
            case .sessions, .macState, .macInfo: return true
            default: return false
            }
        })
    }

    func testAPhoneTakesBackAPassItCouldntHandOver() {
        let listener = startListener()
        let taken = Locked<[String]>([])
        listener.onScreenRevoke = { phoneID, viewer in taken.set(taken.get() + [phoneID, viewer]); return true }
        let (c, probe) = readyClient(listener)
        c.revokeScreen("viewer.abc")
        wait(for: [probe.expect(self, "revoked") { $0.contains { if case .screenRevoked = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertEqual(taken.get(), ["phone-1", "viewer.abc"])
    }

    func testAPhoneGetsAScreenPassForAnotherMac() {
        let listener = startListener()
        let asked = Locked<[String]>([])
        let viewerKey = WirelessLink.randomBytes(32)
        listener.onScreenGrant = { phoneID, _, name, viewer in
            asked.set(asked.get() + [phoneID, name, viewer])
            return .success(("viewer.abc", viewerKey))
        }
        let (c, probe) = readyClient(listener)
        c.grantScreen(name: "Studio", viewer: "mac-2")
        wait(for: [probe.expect(self, "granted") { $0.contains { if case .screenGranted = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertEqual(asked.get(), ["phone-1", "Studio", "mac-2"])
        for case let .screenGranted(id, key) in probe.events.get() {
            XCTAssertEqual(id, "viewer.abc")
            XCTAssertEqual(key, viewerKey)
        }
    }

    func testARefusedScreenPassSaysWhy() {
        let listener = startListener()
        listener.onScreenGrant = { _, _, _, _ in .failure(.screenNotAllowed) }
        let (c, probe) = readyClient(listener)
        c.grantScreen(name: "Studio", viewer: "mac-2")
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.screenNotAllowed] }], timeout: 5)
        XCTAssertFalse(probe.disconnected, "the connection carries on")
    }

    func testAMacKeepsAPassHandedToIt() {
        let listener = startListener()
        let kept = Locked<[ShellCredential]>([])
        listener.onScreenPass = { _, _, pass in kept.set(kept.get() + [pass]); return true }
        let (c, probe) = readyClient(listener)
        let pass = ShellCredential(macID: "mac-2", macName: "Studio", certSHA256: String(repeating: "a", count: 64),
                                   shellKey: WirelessLink.randomBytes(32), phoneID: "viewer.abc", port: 7893, addresses: ["192.168.1.9"])
        c.giveScreenPass(pass)
        wait(for: [probe.expect(self, "saved") { $0.contains { if case .screenPassSaved = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertEqual(kept.get(), [pass])

        // One it couldn't use (not a viewer's id) is refused without asking the app.
        var bad = pass
        bad.phoneID = "phone-9"
        c.giveScreenPass(bad)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.badRequest] }], timeout: 5)
        XCTAssertEqual(kept.get().count, 1)
    }

    // MARK: Computers (stage 7 a.1, a.3)

    /// A computer's identity key, signing as a real one does.
    private struct KeyIdentity: ComputerIdentitySigning {
        let raw = P256.Signing.PrivateKey().rawRepresentation
        var publicKey: Data { (try! P256.Signing.PrivateKey(rawRepresentation: raw)).publicKey.x963Representation }
        func sign(_ message: Data) throws -> Data {
            try P256.Signing.PrivateKey(rawRepresentation: raw).signature(for: message).rawRepresentation
        }
    }

    // Static: an extension can't hold stored instance properties.
    private static let computerIDValue = "computer.0b1e2a3c-4d5e-4f60-8a71-92b3c4d5e6f7"
    private static let computerKeyValue = WirelessLink.randomBytes(32)
    private var computerID: String { Self.computerIDValue }
    private var computerKey: Data { Self.computerKeyValue }

    /// A listener that knows the phone and one computer, recorded with `recorded`'s key and `scopes`.
    private func computerListener(recorded: KeyIdentity, scopes: Set<String>) -> ShellListener {
        let listener = startListener(keys: Locked(["phone-1": key, computerID: computerKey]))
        let id = computerID, point = recorded.publicKey
        listener.computerKey = { $0 == id ? point : nil }
        listener.computerScopes = { $0 == id ? scopes : [] }
        listener.macState = { _ in MacState(awake: true, control: true) }
        listener.hostInfo = { _ in HostInfo(kind: HostInfo.kindMac, shells: [HostShell(id: HostShell.loginID, name: "zsh", default: true)]) }
        return listener
    }

    private func computerClient(_ listener: ShellListener, identity: (any ComputerIdentitySigning)?) -> (ShellClient, Probe) {
        let credential = ShellCredential(macID: "mac", macName: "Test Mac", certSHA256: self.identity.fingerprint,
                                         shellKey: computerKey, phoneID: computerID, port: listener.port!, addresses: [])
        let probe = Probe()
        let client = ShellClient(credential: credential, queue: DispatchQueue(label: "probe"), identity: identity) { probe.record($0) }
        client.connect(discovered: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: listener.port!)!))
        addTeardownBlock { client.disconnect() }
        return (client, probe)
    }

    func testAComputerSignsItsProofAndMayOnlyUseItsShells() {
        let me = KeyIdentity()
        let listener = computerListener(recorded: me, scopes: [Computers.scopeShell])
        let (c, probe) = computerClient(listener, identity: me)
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 5)
        wait(for: [probe.expect(self, "state") { $0.contains { if case let .macState(state) = $0 { return state.control == false } else { return false } } }],
             timeout: 5)
        _ = openSession(c, probe)
        // Nothing a computer may not ask: no history, no lock, no onward grant, no Screen Sharing relay.
        c.requestHistory()
        c.lockMac()
        c.grantComputer(name: "Other", viewer: "v", scopes: ["shell"], idKey: me.publicKey, kind: nil)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.notAllowed, .notAllowed, .notAllowed] }], timeout: 5)
        XCTAssertFalse(probe.disconnected, "refusals leave the connection up")
    }

    func testACopiedCredentialOpensNothingWithoutTheIdentityKey() {
        let listener = computerListener(recorded: KeyIdentity(), scopes: [Computers.scopeShell])
        // Another key signs: refused, as a wrong shell key is.
        let (_, forged) = computerClient(listener, identity: KeyIdentity())
        wait(for: [forged.expect(self, "refused") { _ in forged.failures == [.notAuthorized] }], timeout: 5)
        XCTAssertFalse(forged.isReady)
        // No key at all: the client sends nothing and gives up.
        let (_, unsigned) = computerClient(listener, identity: nil)
        wait(for: [unsigned.expect(self, "gave up") { _ in unsigned.disconnected }], timeout: 5)
        XCTAssertFalse(unsigned.isReady)
    }

    func testAComputerWithTheScreenOnlyIsToldNoShells() {
        let me = KeyIdentity()
        let listener = computerListener(recorded: me, scopes: [Computers.scopeScreen])
        let (c, probe) = computerClient(listener, identity: me)
        wait(for: [probe.expect(self, "host") { $0.contains { if case .host = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertTrue(probe.events.get().contains { if case let .host(info) = $0 { return info.shells == nil } else { return false } })
        c.list()
        c.requestScreen()
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.notAllowed, .screenNotAllowed] }], timeout: 5)
        XCTAssertFalse(probe.events.get().contains {
            switch $0 {
            case .sessions, .macState: return true
            default: return false
            }
        })
    }

    func testAPhoneGivesAComputerAccess() {
        let listener = startListener()
        let asked = Locked<[ComputerGrantRequest]>([])
        let granted = WirelessLink.randomBytes(32), id = computerID
        listener.onComputerGrant = { phoneID, _, request in
            XCTAssertEqual(phoneID, "phone-1")
            asked.set(asked.get() + [request])
            return .success((id, granted, request.scopes))
        }
        let (c, probe) = readyClient(listener)
        let point = KeyIdentity().publicKey
        c.grantComputer(name: "Office-PC", viewer: "pc-1", scopes: ["screen", "shell"], idKey: point, kind: HostInfo.kindWindows)
        wait(for: [probe.expect(self, "granted") { $0.contains { if case .computerGranted = $0 { return true } else { return false } } }], timeout: 5)
        XCTAssertEqual(asked.get(), [ComputerGrantRequest(name: "Office-PC", viewer: "pc-1", kind: HostInfo.kindWindows, identityKey: point,
                                                          scopes: ["shell", "screen"])])
        for case let .computerGranted(gotID, key, scopes, pending) in probe.events.get() {
            XCTAssertEqual(gotID, id)
            XCTAssertEqual(key, granted)
            XCTAssertEqual(scopes, ["shell", "screen"])
            XCTAssertEqual(pending, [])
        }
        // One without a valid identity key never reaches the app.
        c.grantComputer(name: "Office-PC", viewer: "pc-1", scopes: ["shell"], idKey: Data(repeating: 4, count: 10), kind: nil)
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.badRequest] }], timeout: 5)
        XCTAssertEqual(asked.get().count, 1)
    }

    private func computerLists(_ probe: Probe) -> [[ComputerAccess]] {
        probe.events.get().compactMap { if case let .computerList(list) = $0 { return list } else { return nil } }
    }

    func testAPhoneListsItsComputersAndHearsOneConnect() {
        let me = KeyIdentity()
        let listener = computerListener(recorded: me, scopes: [Computers.scopeShell])
        let id = computerID
        listener.computerList = { phoneID in
            phoneID == "phone-1"
                ? [ComputerAccess(phoneID: id, viewer: "mac-2", name: "Office\tMac", kind: HostInfo.kindMac, scopes: ["shell"],
                                  connected: true, grantedAt: 1_763_790_000)]
                : []
        }
        let (phone, probe) = readyClient(listener)
        phone.listComputers()
        wait(for: [probe.expect(self, "list") { _ in !self.computerLists(probe).isEmpty }], timeout: 5)
        // The listener says whether it is connected, whatever the store did; the name arrives cleaned.
        XCTAssertEqual(computerLists(probe).first, [ComputerAccess(phoneID: id, viewer: "mac-2", name: "Office Mac", kind: HostInfo.kindMac,
                                                                     scopes: ["shell"], connected: false, grantedAt: 1_763_790_000)])
        // The computer connects: the phone that asked hears it, unasked.
        let (_, computer) = computerClient(listener, identity: me)
        wait(for: [computer.expect(self, "ready") { _ in computer.isReady }], timeout: 5)
        wait(for: [probe.expect(self, "connected") { _ in self.computerLists(probe).last?.first?.connected == true }], timeout: 5)
    }

    /// A computer on the other listener is connected too: both share one presence, and both push the lists.
    func testAComputerOnEitherListenerShowsAsConnected() {
        let me = KeyIdentity()
        let shared = ComputerPresence()
        let phoneSide = computerListener(recorded: me, scopes: [Computers.scopeShell])
        let computerSide = computerListener(recorded: me, scopes: [Computers.scopeShell])
        phoneSide.computerPresence = shared
        computerSide.computerPresence = shared
        let id = computerID
        phoneSide.computerList = { phoneID in
            phoneID == "phone-1" ? [ComputerAccess(phoneID: id, viewer: "mac-2", name: "Office Mac", scopes: ["shell"], connected: false,
                                                   grantedAt: 1_763_790_000)] : []
        }
        let (phone, probe) = readyClient(phoneSide)
        phone.listComputers()
        wait(for: [probe.expect(self, "list") { _ in self.computerLists(probe).first?.first?.connected == false }], timeout: 5)
        let (computer, computerProbe) = computerClient(computerSide, identity: me)
        wait(for: [computerProbe.expect(self, "ready") { _ in computerProbe.isReady }], timeout: 5)
        wait(for: [probe.expect(self, "connected") { _ in self.computerLists(probe).last?.first?.connected == true }], timeout: 5)
        XCTAssertTrue(shared.isConnected(id))
        // It leaves: the phone hears that too.
        computer.disconnect()
        wait(for: [probe.expect(self, "gone") { _ in self.computerLists(probe).last?.first?.connected == false }], timeout: 5)
        XCTAssertFalse(shared.isConnected(id))
    }

    /// A computer that proves itself is reported, so the grant it replaced can go; a phone isn't.
    func testAComputerConnectingIsReportedAsUsed() {
        let me = KeyIdentity()
        let listener = computerListener(recorded: me, scopes: [Computers.scopeShell])
        let used = Locked<[String]>([])
        listener.onComputerUsed = { id in used.set(used.get() + [id]) }
        _ = readyClient(listener)
        let (_, probe) = computerClient(listener, identity: me)
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 5)
        let reported = expectation(description: "reported")
        let id = computerID
        func check() {
            if used.get() == [id] { return reported.fulfill() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
        }
        check()
        wait(for: [reported], timeout: 5)
    }

    func testAComputerMayNotListComputers() {
        let me = KeyIdentity()
        let listener = computerListener(recorded: me, scopes: [Computers.scopeShell, Computers.scopeScreen])
        listener.computerList = { _ in [] }
        let (c, probe) = computerClient(listener, identity: me)
        wait(for: [probe.expect(self, "ready") { _ in probe.isReady }], timeout: 5)
        c.listComputers()
        wait(for: [probe.expect(self, "refused") { _ in probe.failures == [.notAllowed] }], timeout: 5)
        XCTAssertTrue(computerLists(probe).isEmpty)
    }

    func testAPhoneThatNeverAskedHearsNoList() {
        let listener = startListener()
        listener.computerList = { _ in [] }
        let (_, probe) = readyClient(listener)
        listener.pushComputerLists()
        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertTrue(computerLists(probe).isEmpty)
    }
}
#endif

// MARK: - Clipboard sync

private final class FakeClipSource: ClipSyncSource, @unchecked Sendable {
    let stream = Locked<(any ByteStream)?>(nil)
    let stopped = Locked(false)

    func start(stream: any ByteStream, initialBytes: Data, ended: @escaping @Sendable () -> Void) {
        self.stream.set(stream)
    }

    func stop() { stopped.set(true) }
}

@available(macOS 15, *)
extension ShellListenerTests {
    /// Between computers only: a phone's `clipSync` is refused before the app is asked.
    func testAPhoneIsRefusedClipSync() {
        let asked = Locked(false)
        let listener = startListener()
        listener.screenAllowed = { _ in true }
        listener.clipSync = { _, _ in asked.set(true); return .success(FakeClipSource()) }
        let (stream, rest) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"clipSync\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(rest + read(stream, "replies") { Self.lines(rest + $0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["not_allowed"])
        XCTAssertFalse(asked.get())
    }

    /// A screen pass gets the connection handed to clipboard sync after `clipSyncReady`.
    func testAPassGetsClipSync() {
        let source = FakeClipSource()
        let listener = startListener()
        listener.screenOnly = { $0 == "phone-1" }
        listener.screenAllowed = { _ in true }
        listener.clipSync = { id, _ in XCTAssertEqual(id, "phone-1"); return .success(source) }
        let (stream, _) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"clipSync\"}\n".utf8), isComplete: false) { _ in }
        _ = read(stream, "clipSyncReady") { $0.firstRange(of: Data("{\"t\":\"clipSyncReady\"}\n".utf8)) != nil }
        waitUntil("the source started") { source.stream.get() != nil }
        listener.disconnect(phoneID: "phone-1")
        waitUntil("closing stops the source") { source.stopped.get() }
    }

    /// The app's reason reaches the viewer, and the connection stays a shell connection.
    func testClipSyncRefusalIsPassedOn() {
        let listener = startListener()
        listener.screenOnly = { $0 == "phone-1" }
        listener.screenAllowed = { _ in true }
        listener.clipSync = { _, _ in .failure(.noScreenView) }
        let (stream, rest) = rawAuthorized(listener)
        stream.send(Data("{\"t\":\"clipSync\"}\n{\"t\":\"ping\"}\n".utf8), isComplete: false) { _ in }
        let replies = Self.lines(rest + read(stream, "replies") { Self.lines(rest + $0).contains { $0.t == "pong" } })
        XCTAssertEqual(replies.filter { $0.t == "error" }.map(\.reason), ["no_screen_view"])
    }
}
