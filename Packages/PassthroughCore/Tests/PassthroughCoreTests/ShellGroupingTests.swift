import XCTest
@testable import PassthroughCore

final class ShellGroupingTests: XCTestCase {
    private let now: Double = 1_000_000

    private func session(_ id: String, in group: String? = nil, quietFor: Double = 60, waiting: String? = nil) -> ShellSessionInfo {
        ShellSessionInfo(id: id, title: id, startedAt: 0, lastOutputAt: now - quietFor, running: true, waiting: waiting,
                         place: group.map { ShellPlace(directory: $0, group: $0, project: ($0 as NSString).lastPathComponent) })
    }

    func testProjectsAndTheirSessionsAreMostRecentOutputFirst() {
        let layout = ShellGrouping.layout([session("a", in: "/x/app", quietFor: 300), session("b", in: "/x/site", quietFor: 200),
                                           session("c", in: "/x/app", quietFor: 100), session("d", in: "/x/site", quietFor: 200)], now: now)
        XCTAssertEqual(layout.projects.map(\.project), ["app", "site"])
        XCTAssertEqual(layout.projects.map { $0.sessions.map(\.id) }, [["c", "a"], ["b", "d"]])
        XCTAssertTrue(layout.idle.isEmpty)
    }

    func testSessionsWithNoPlaceComeLastUnderNoProject() {
        let layout = ShellGrouping.layout([session("a"), session("b", in: "/x/app")], now: now)
        XCTAssertEqual(layout.projects.map(\.project), ["app", nil])
        XCTAssertEqual(layout.projects.last?.sessions.map(\.id), ["a"])
    }

    func testAnOlderHostsSessionsAreOneGroupWithNoHeading() {
        let layout = ShellGrouping.layout([session("a"), session("b")], now: now)
        XCTAssertEqual(layout.projects.count, 1)
        XCTAssertNil(layout.projects[0].project)
    }

    /// With no places at all the list is as it always was: the host's order, nothing set apart.
    func testAnOlderHostsListKeepsItsOrderAndHasNoIdleSection() {
        let layout = ShellGrouping.layout([session("a", quietFor: 50), session("b", quietFor: ShellGrouping.idleAfter * 3),
                                           session("c", quietFor: 10)], now: now)
        XCTAssertEqual(layout.projects.first?.sessions.map(\.id), ["a", "b", "c"])
        XCTAssertTrue(layout.idle.isEmpty)
        XCTAssertTrue(ShellGrouping.layout([], now: now).projects.isEmpty)
    }

    func testASessionQuietForADayIsIdleUnlessItIsAskingSomething() {
        let day = ShellGrouping.idleAfter
        let layout = ShellGrouping.layout([session("old", in: "/x/app", quietFor: day), session("asks", in: "/x/app", quietFor: day * 2, waiting: "Go on?"),
                                           session("new", in: "/x/app", quietFor: day - 1)], now: now)
        XCTAssertEqual(layout.idle.map(\.id), ["old"])
        XCTAssertEqual(layout.projects.first?.sessions.map(\.id), ["new", "asks"])
    }

    func testAnOlderListWithoutAPlaceStillDecodesAndANewOneCarriesIt() throws {
        let old = try JSONDecoder().decode(ShellSessionInfo.self, from: Data(#"{"id":"a","title":"t","startedAt":1,"lastOutputAt":2,"running":true}"#.utf8))
        XCTAssertNil(old.place)
        let sent = session("b", in: "/x/app")
        XCTAssertEqual(try JSONDecoder().decode(ShellSessionInfo.self, from: JSONEncoder().encode(sent)).place, sent.place)
    }
}
