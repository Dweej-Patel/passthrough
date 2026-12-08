#if os(macOS)
import Foundation
import PassthroughCore
import XCTest
@testable import ShellHost

/// A terminal on the Mac and a phone looking at one session at once.
final class SharedSessionTests: XCTestCase {
    private var directory: URL!
    private var store: TranscriptStore!
    private var manager: ShellSessionManager!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedSessionTests-\(UUID().uuidString)", isDirectory: true)
        store = try TranscriptStore(directory: directory)
        manager = ShellSessionManager(
            transcripts: store,
            command: { ("/bin/sh", []) },
            environment: { ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "$ "] },
            directory: URL(fileURLWithPath: "/tmp"),
            endedRetention: 600,
            quietBeforeAsking: 0.2)
    }

    override func tearDown() {
        manager.closeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    final class Client: ShellAttachment, @unchecked Sendable {
        private let lock = NSLock()
        private var awayNow = false
        /// Says it isn't showing the session, as a phone back at its list does.
        var isAway: Bool {
            get { lock.lock(); defer { lock.unlock() }; return awayNow }
            set { lock.lock(); awayNow = newValue; lock.unlock() }
        }
        private var data = Data()
        private var endStatus: Int32?
        private var detachCount = 0
        private var sizeList: [String] = []
        /// Each size the session said it has, as "120x40".
        var sizes: [String] { lock.lock(); defer { lock.unlock() }; return sizeList }
        var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
        var bytes: Int { lock.lock(); defer { lock.unlock() }; return data.count }
        var exitStatus: Int32? { lock.lock(); defer { lock.unlock() }; return endStatus }
        var detaches: Int { lock.lock(); defer { lock.unlock() }; return detachCount }
        func shellOutput(_ data: Data, session: String) { lock.lock(); self.data.append(data); lock.unlock() }
        func shellEnded(session: String, exitStatus: Int32) { lock.lock(); endStatus = exitStatus; lock.unlock() }
        func shellDetached(session: String, generation: UInt64) { lock.lock(); detachCount += 1; lock.unlock() }
        func shellResized(session: String, cols: Int, rows: Int) { lock.lock(); sizeList.append("\(cols)x\(rows)"); lock.unlock() }
    }

    private func wait(_ message: String, timeout: TimeInterval = 10, until condition: () -> Bool,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("timed out: \(message)", file: file, line: line); return }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    func testAPhoneAndAMacTerminalBothSeeAndTypeIntoOneSession() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.input(id, Data("echo from-$((1+1))-phone\n".utf8), from: phone)
        wait("both see the phone's line") { phone.text.contains("from-2-phone") && mac.text.contains("from-2-phone") }
        manager.input(id, Data("echo from-$((2+1))-mac\n".utf8), from: mac)
        wait("both see the Mac's line") { phone.text.contains("from-3-mac") && mac.text.contains("from-3-mac") }
        XCTAssertEqual(phone.detaches, 0)
        XCTAssertEqual(mac.detaches, 0, "a viewer is never taken over")
        manager.input(id, Data("exit 4\n".utf8))
        wait("both hear the end") { phone.exitStatus == 4 && mac.exitStatus == 4 }
    }

    /// A window joined beside a wider one keeps hearing the session's size:
    /// the other's on joining, its own once it is typed into.
    func testAJoiningViewerIsToldTheSessionsSizeAndWhenItChanges() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 120, rows: 40, origin: .mac)
        let wide = Client(), narrow = Client()
        try manager.attach(id, client: wide, cols: 120, rows: 40, shared: true)
        try manager.attach(id, client: narrow, cols: 90, rows: 30, shared: true)
        wait("told the wider window's size on joining") { narrow.sizes == ["120x40"] }
        manager.input(id, Data("echo hi\n".utf8), from: narrow)
        wait("both told once the narrow one is typed into") { narrow.sizes.last == "90x30" && wide.sizes.last == "90x30" }
    }

    /// Looking at a shell in the Shells window changes nothing in it: the
    /// session keeps its size (no redrawn prompt, so it stays idle) until the
    /// view is typed into, and the view isn't a terminal window showing it.
    func testAWatchingViewTakesItsSizeOnlyOnceTypedInto() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client(), view = Client()
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        try manager.attach(id, client: view, cols: 120, rows: 40, shared: true, watching: true)
        wait("told the session's own size") { view.sizes == ["80x24"] }
        manager.resize(id, cols: 130, rows: 45, from: view)
        XCTAssertEqual(manager.details.first { $0.id == id }?.macViewers, 0)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(view.sizes, ["80x24"], "the view's window changing size isn't the session's")
        manager.input(id, Data("echo hi\n".utf8), from: view)
        wait("its size once typed into") { view.sizes.last == "130x45" }
    }

    /// A phone that went back to its list stays attached to the session, but
    /// the Shells window showing it draws it at its own size, keeps that size
    /// when it moves on, and the phone takes its own back when it shows it again.
    func testAPhoneThatLooksAwayLeavesTheSizeToTheMacsWindow() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 40, rows: 20)
        let phone = Client(), view = Client()
        try manager.attach(id, client: phone, cols: 40, rows: 20)
        phone.isAway = true
        manager.lookedAway(client: phone)
        try manager.attach(id, client: view, cols: 120, rows: 40, shared: true, watching: true)
        wait("the window's size, untyped") { view.sizes.last == "120x40" }
        manager.resize(id, cols: 40, rows: 22, from: phone)
        manager.detach(client: view)
        let again = Client()
        try manager.attach(id, client: again, cols: 130, rows: 45, shared: true, watching: true)
        wait("the next look takes its size too") { again.sizes.last == "130x45" }
        XCTAssertFalse(again.sizes.contains("40x22"), "the phone's resize while away isn't applied")
        // As the phone does: says it is looking, then attaches.
        phone.isAway = false
        manager.lookedAt(client: phone)
        try manager.attach(id, client: phone, cols: 40, rows: 22)
        wait("the phone takes its own size back") { again.sizes.last == "40x22" }
    }

    /// The phone leaving one session for another (looking, then attaching to
    /// the other) leaves the first at the Mac window's size.
    func testAPhoneOpeningAnotherSessionLeavesTheFirstAtTheWindowsSize() throws {
        let first = try manager.open(phoneLabel: "Pixel", cols: 40, rows: 20)
        let second = try manager.open(phoneLabel: "Pixel", cols: 40, rows: 20)
        let phone = Client(), view = Client()
        try manager.attach(first, client: phone, cols: 40, rows: 20)
        phone.isAway = true
        manager.lookedAway(client: phone)
        try manager.attach(first, client: view, cols: 120, rows: 40, shared: true, watching: true)
        wait("the window's size") { view.sizes.last == "120x40" }
        phone.isAway = false
        manager.lookedAt(client: phone)
        manager.detach(client: phone)
        try manager.attach(second, client: phone, cols: 40, rows: 20)
        manager.input(first, Data("stty size\n".utf8), from: nil)
        wait("still the window's size") { view.text.contains("40 120") }
        XCTAssertEqual(view.sizes.last, "120x40")
    }

    /// Going back to the list leaves the session's size alone, even with a
    /// Mac terminal window showing it: nobody may be at that window.
    func testAPhoneLookingAwayDoesNotHandTheSizeToAMacTerminal() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 200, rows: 50, origin: .mac)
        let mac = Client(), phone = Client()
        try manager.attach(id, client: mac, cols: 200, rows: 50, shared: true)
        try manager.attach(id, client: phone, cols: 40, rows: 20)
        wait("the phone's size") { mac.sizes.last == "40x20" }
        phone.isAway = true
        manager.lookedAway(client: phone)
        manager.input(id, Data("stty size\n".utf8), from: nil)
        wait("still the phone's size") { mac.text.contains("20 40") }
        XCTAssertEqual(mac.sizes.last, "40x20")
    }

    /// A session nobody follows (its phone went away) takes the window's size when shown.
    func testAWatchingViewTakesTheSizeOfASessionNobodyFollows() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 40, rows: 20)
        let phone = Client(), view = Client()
        try manager.attach(id, client: phone, cols: 40, rows: 20)
        manager.detach(client: phone)
        try manager.attach(id, client: view, cols: 120, rows: 40, shared: true, watching: true)
        wait("the window's size") { view.sizes.last == "120x40" }
    }

    /// With the phone still showing the session, its size stands until the window is typed into.
    func testAWatchingViewLeavesAPhoneThatIsLookingItsSize() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 40, rows: 20)
        let phone = Client(), view = Client()
        try manager.attach(id, client: phone, cols: 40, rows: 20)
        try manager.attach(id, client: view, cols: 120, rows: 40, shared: true, watching: true)
        wait("told the phone's size") { view.sizes == ["40x20"] }
        manager.detach(client: view)
        manager.input(id, Data("stty size\n".utf8), from: phone)
        wait("still the phone's") { phone.text.contains("20 40") }
    }

    func testASecondPhoneStillTakesOverTheFirstAndLeavesTheMacTerminal() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let first = Client(), second = Client(), mac = Client()
        try manager.attach(id, client: first, cols: 80, rows: 24)
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        XCTAssertEqual(first.detaches, 0, "a Mac terminal takes nothing over")
        try manager.attach(id, client: second, cols: 80, rows: 24)
        wait("the first phone is taken over") { first.detaches == 1 }
        let before = first.text
        manager.input(id, Data("echo to-$((40+2))\n".utf8), from: second)
        wait("the second phone and the Mac see it") { second.text.contains("to-42") && mac.text.contains("to-42") }
        XCTAssertEqual(first.text, before)
        XCTAssertEqual(mac.detaches, 0)
    }

    func testAViewerAttachingLaterIsReplayedWhatWasPrinted() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client()
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.input(id, Data("echo early-$((3+4))\n".utf8), from: phone)
        wait("printed") { phone.text.contains("early-7") }
        let mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        wait("replayed to the Mac terminal") { mac.text.contains("early-7") }
    }

    func testTheTerminalsSizeFollowsWhoeverTypedLast() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 120, rows: 40, origin: .mac)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: mac, cols: 120, rows: 40, shared: true)
        try manager.attach(id, client: phone, cols: 50, rows: 30)
        // The phone attached last: the terminal is its size.
        manager.input(id, Data("echo a; stty size\n".utf8), from: phone)
        wait("the phone's size") { phone.text.contains("30 50") }
        // The Mac's window changes size while the phone is the one typing: remembered, not applied.
        manager.resize(id, cols: 100, rows: 35, from: mac)
        manager.input(id, Data("echo b; stty size\n".utf8), from: phone)
        wait("still the phone's size") { phone.text.components(separatedBy: "30 50").count >= 3 }
        XCTAssertFalse(phone.text.contains("35 100"))
        // The Mac types: the terminal takes the size its window has now.
        manager.input(id, Data("echo c; stty size\n".utf8), from: mac)
        wait("the Mac's size") { mac.text.contains("35 100") }
        // And the phone's own resize applies again once it types.
        manager.resize(id, cols: 60, rows: 20, from: phone)
        manager.input(id, Data("echo d; stty size\n".utf8), from: phone)
        wait("the phone's new size") { phone.text.contains("20 60") }
    }

    /// Both terminals answer a program's question (where is the cursor?):
    /// only the one the session follows gets through, so the shell never
    /// reads the other answer as typing.
    func testOnlyTheFollowedTerminalsAnswersReachTheShell() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.input(id, Data("stty -echo; IFS= read -r x; printf '<%s>\\n' \"$x\" | cat -v\n".utf8), from: phone)
        manager.input(id, Data("\u{1B}[24;1R\u{1B}]11;rgb:0000/0000/0000\u{07}".utf8), from: mac)
        manager.input(id, Data("\u{1B}[5;5Rok\n".utf8), from: phone)
        wait("the phone's answer and typing, not the Mac's answer") { phone.text.contains("<^[[5;5Rok>") }
        XCTAssertFalse(phone.text.contains("24;1R"), phone.text)
    }

    /// Focus in and out, and answers, are not someone taking the keyboard:
    /// the session keeps following the phone, at its size.
    func testATerminalsReportsDoNotMoveTheSession() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: mac, cols: 120, rows: 40, shared: true)
        try manager.attach(id, client: phone, cols: 50, rows: 30)
        manager.input(id, Data("\u{1B}[I".utf8), from: mac)
        manager.input(id, Data("\u{1B}[O\u{1B}[?1;2c".utf8), from: mac)
        // Still the phone's session: its own resize applies, and the Mac window's size never did.
        manager.resize(id, cols: 60, rows: 20, from: phone)
        manager.input(id, Data("stty size\n".utf8))
        wait("the phone's new size") { phone.text.contains("20 60") }
        XCTAssertFalse(phone.text.contains("40 120"), phone.text)
        // Typing in the window does move it.
        manager.input(id, Data("stty size\n".utf8), from: mac)
        wait("the window's size once it types") { mac.text.contains("40 120") }
    }

    /// The one the session followed leaves: what is left takes it, at its size.
    func testWhenTheFollowedTerminalLeavesTheOtherOnesSizeApplies() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: mac, cols: 120, rows: 40, shared: true)
        try manager.attach(id, client: phone, cols: 50, rows: 30)
        manager.input(id, Data("stty size\n".utf8))
        wait("the phone's size") { mac.text.contains("30 50") }
        manager.detach(client: phone)
        manager.input(id, Data("stty size\n".utf8))
        wait("the window's size once the phone is gone") { mac.text.contains("40 120") }

        // And the other way round: the window leaves, the phone left attached takes it back.
        let other = Client()
        try manager.attach(id, client: other, cols: 44, rows: 22)
        manager.input(id, Data("echo x\n".utf8), from: mac)
        manager.input(id, Data("stty size\n".utf8))
        wait("the window's again") { other.text.contains("40 120") }
        manager.detach(client: mac)
        manager.input(id, Data("stty size\n".utf8))
        wait("the phone's once the window is gone") { other.text.contains("22 44") }
    }

    /// A Mac terminal opening clears ended Mac terminals only: a phone's
    /// ended session stays listed with its exit status for its time.
    func testAMacTerminalOpeningKeepsAPhonesEndedSession() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        manager.input(id, Data("exit 3\n".utf8))
        wait("ended") { self.manager.sessions.first { $0.id == id }?.running == false }
        let mac = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        XCTAssertEqual(manager.sessions.first { $0.id == id }?.exitStatus, 3, "still listed")
        manager.input(mac, Data("exit 0\n".utf8))
        wait("the Mac's ended") { self.manager.sessions.first { $0.id == mac }?.running == false }
        _ = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        XCTAssertNil(manager.sessions.first { $0.id == mac }, "an ended Mac terminal makes room")
        XCTAssertNotNil(manager.sessions.first { $0.id == id })
        _ = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        XCTAssertNil(manager.sessions.first { $0.id == id }, "a phone's new session makes room, as before")
    }

    func testTerminalReportsAreToldFromTyping() {
        func kept(_ text: String) -> String { String(decoding: TerminalReports.removing(from: Data(text.utf8)), as: UTF8.self) }
        // Answers and focus: removed.
        XCTAssertEqual(kept("\u{1B}[24;80R"), "")
        XCTAssertEqual(kept("\u{1B}[?1;2c\u{1B}[>0;276;0c\u{1B}[0n\u{1B}[?2004;1$y\u{1B}[?0u\u{1B}[8;24;80t"), "")
        XCTAssertEqual(kept("\u{1B}[I\u{1B}[O"), "")
        XCTAssertEqual(kept("\u{1B}]11;rgb:1e1e/1e1e/1e1e\u{07}\u{1B}]10;rgb:ffff/ffff/ffff\u{1B}\\"), "")
        XCTAssertEqual(kept("\u{1B}P>|xterm(390)\u{1B}\\"), "")
        XCTAssertEqual(kept("a\u{1B}[3;1Rb"), "ab")
        // Keys, mouse and paste: kept.
        for keys in ["ls\r", "\u{1B}[A\u{1B}[B\u{1B}[C\u{1B}[D", "\u{1B}OP", "\u{1B}[3~", "\u{1B}[1;5C", "\u{1B}[<0;10;5M\u{1B}[<0;10;5m",
                     "\u{1B}[200~text\u{1B}[201~", "\u{1B}", "\u{1B}b", "\u{1B}[Z"] {
            XCTAssertEqual(kept(keys), keys, keys.debugDescription)
        }
        // Not finished: left as it is.
        XCTAssertEqual(kept("\u{1B}]11;rgb:1e1e"), "\u{1B}]11;rgb:1e1e")
        XCTAssertEqual(kept("\u{1B}[24;8"), "\u{1B}[24;8")
    }

    func testAMacSessionStartsInTheTerminalsFolderWithItsEnvironmentAndSaysItIsOne() throws {
        let folder = directory.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac,
                                  environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "FROM_WINDOW": "yes"],
                                  directory: folder)
        let mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        manager.input(id, Data("echo \"[$FROM_WINDOW|$\(RemoteShell.sessionVariable)|$(pwd -P)]\"\n".utf8), from: mac)
        // As the kernel names it (Foundation's own resolving leaves /private off).
        let real = try XCTUnwrap(realpath(folder.path, nil).map { pointer -> String in defer { free(pointer) }; return String(cString: pointer) })
        let expected = "[yes|\(id)|\(real)]"
        wait("the window's environment and folder") { mac.text.contains(expected) }

        let info = try XCTUnwrap(manager.sessions.first { $0.id == id })
        XCTAssertTrue(info.isOnMac)
        let detail = try XCTUnwrap(manager.details.first { $0.id == id })
        XCTAssertEqual(detail.origin, .mac)
        XCTAssertEqual(detail.macViewers, 1)
        XCTAssertFalse(detail.phoneAttached)
    }

    func testAPhonesSessionAlsoSaysItIsOneAndIsNotMarkedAsTheMacs() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client()
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.input(id, Data("echo \"[$\(RemoteShell.sessionVariable)]\"\n".utf8), from: phone)
        wait("the session's id in its environment") { phone.text.contains("[\(id)]") }
        XCTAssertFalse(try XCTUnwrap(manager.sessions.first { $0.id == id }).isOnMac)
        XCTAssertTrue(try XCTUnwrap(manager.details.first { $0.id == id }).phoneAttached)
    }

    func testTheMacsTerminalsDoNotUseUpThePhonesSessions() throws {
        for _ in 0..<RemoteShell.maxSessions { _ = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24) }
        XCTAssertThrowsError(try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)) {
            XCTAssertEqual($0 as? ShellError, .tooManySessions)
        }
        XCTAssertNoThrow(try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac))
    }

    func testViewersChangeIsReportedWhenSomeoneStartsOrStopsLooking() throws {
        let changes = Locked(0)
        manager.onViewersChange = { changes.set(changes.get() + 1) }
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        let mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        wait("attach reported") { changes.get() == 1 }
        manager.detach(client: mac)
        wait("detach reported") { changes.get() == 2 }
        XCTAssertEqual(manager.details.first { $0.id == id }?.macViewers, 0)
    }

    /// A Mac terminal that can't keep up holds the shell's output back, for
    /// everyone, instead of it piling up; nothing is lost once it catches up.
    func testAPausedViewerHoldsOutputBackUntilItResumes() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        let mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        manager.input(id, Data("echo ready-$((1+1))\n".utf8), from: mac)
        wait("ready") { mac.text.contains("ready-2") }

        manager.setOutputPaused(id, true, by: mac)
        manager.input(id, Data("echo held-$((2+2))\n".utf8), from: mac)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(mac.text.contains("held-4"), "nothing is read from the shell while a viewer is paused")
        manager.setOutputPaused(id, false, by: mac)
        wait("delivered after resuming") { mac.text.contains("held-4") }
    }

    func testAPausedViewerThatLeavesNoLongerHoldsOutputBack() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        let mac = Client(), phone = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.setOutputPaused(id, true, by: mac)
        manager.input(id, Data("echo after-$((5+5))\n".utf8), from: phone)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertFalse(phone.text.contains("after-10"))
        manager.detach(client: mac)
        wait("the phone gets it once the Mac terminal is gone") { phone.text.contains("after-10") }
    }

    func testASessionEndsWhilePaused() throws {
        let id = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        let mac = Client()
        try manager.attach(id, client: mac, cols: 80, rows: 24, shared: true)
        manager.setOutputPaused(id, true, by: mac)
        manager.close(id)
        wait("ended") { mac.exitStatus != nil }
        XCTAssertEqual(manager.sessions.first { $0.id == id }?.running, false)
    }

    func testSomeoneWhoIsNotAViewerCannotPauseASession() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        let phone = Client()
        try manager.attach(id, client: phone, cols: 80, rows: 24)
        manager.setOutputPaused(id, true, by: phone)
        manager.input(id, Data("echo still-$((6+1))\n".utf8), from: phone)
        wait("output keeps coming") { phone.text.contains("still-7") }
    }

    func testAMacWindowJoiningASessionInUseLeavesItsSizeUntilItTypes() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 50, rows: 30)
        let phone = Client(), mac = Client()
        try manager.attach(id, client: phone, cols: 50, rows: 30)
        manager.input(id, Data("echo kept-$((1+2))\n".utf8), from: phone)
        wait("printed") { phone.text.contains("kept-3") }
        try manager.attach(id, client: mac, cols: 120, rows: 40, shared: true)
        wait("replayed") { mac.text.contains("kept-3") }
        manager.input(id, Data("echo a; stty size\n".utf8), from: phone)
        wait("still the phone's size") { phone.text.contains("30 50") }
        XCTAssertFalse(phone.text.contains("40 120"))
        manager.input(id, Data("echo b; stty size\n".utf8), from: mac)
        wait("the window's size once it types") { mac.text.contains("40 120") }
    }

    func testAMacWindowJoiningASessionNobodyUsesTakesItsSize() throws {
        let id = try manager.open(phoneLabel: "Pixel", cols: 50, rows: 30)
        let mac = Client(), probe = Client()
        try manager.attach(id, client: mac, cols: 120, rows: 40, shared: true)
        manager.input(id, Data("stty size\n".utf8))
        try manager.attach(id, client: probe, cols: 120, rows: 40, shared: true)
        wait("the window's size") { mac.text.contains("40 120") }
    }

    func testPhoneSessionsTakeTheMacTerminalsColoursOnceOneToldThem() throws {
        let phoneSession = try manager.open(phoneLabel: "Pixel", cols: 80, rows: 24)
        XCTAssertNil(manager.sessions.first { $0.id == phoneSession }?.theme)
        let theme = ShellTheme(foreground: "#e6e6e6", background: "#212734")
        let macSession = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac, theme: theme)
        XCTAssertEqual(manager.sessions.first { $0.id == macSession }?.theme, theme)
        XCTAssertEqual(manager.sessions.first { $0.id == phoneSession }?.theme, theme, "a phone's session is listed with the Mac terminal's colours")
        XCTAssertEqual(manager.defaultTheme, theme)
        // And a Mac terminal that told none keeps the last known ones too.
        let quiet = try manager.open(phoneLabel: "This Mac", cols: 80, rows: 24, origin: .mac)
        XCTAssertEqual(manager.sessions.first { $0.id == quiet }?.theme, theme)
        manager.defaultTheme = ShellTheme(background: "not a colour")
        XCTAssertNil(manager.defaultTheme)
    }
}
#endif
