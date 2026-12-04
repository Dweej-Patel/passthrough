import XCTest
import PassthroughCore
@testable import ScreenClient

@MainActor
final class MacMacroTests: XCTestCase {
    private final class Recorder: MacMacroTarget {
        var events: [String] = []
        func key(_ keysym: UInt32, modifiers: ScreenVideoWire.Modifiers) { events.append("key \(keysym) \(modifiers.rawValue)") }
        func text(_ text: String) { events.append("text \(text)") }
        func function(_ down: Bool) { events.append("fn \(down)") }
    }

    private actor Sleeps {
        var seconds: [Double] = []
        func add(_ value: Double) { seconds.append(value) }
    }

    func testStepsRunInOrderWithGaps() async {
        let target = Recorder()
        let sleeps = Sleeps()
        let macro = MacMacro(name: "Test", steps: [
            .shortcut(key: RFBKeys.right, modifiers: .control),
            .text("hi"),
            .globe,
            .wait(milliseconds: 500),
            .shortcut(key: 0x61, modifiers: [.command, .shift]),
        ])
        await MacMacroRunner.run(macro, on: target) { await sleeps.add($0) }
        XCTAssertEqual(target.events, [
            "key \(RFBKeys.right) 8", "text hi", "fn true", "fn false", "key 97 3",
        ])
        let gap = MacMacroRunner.stepGap, hold = MacMacroRunner.globeHold
        // After each step but the last; the wait step waits its own time, and the globe press holds first.
        let slept = await sleeps.seconds
        XCTAssertEqual(slept, [gap, gap, hold, gap, 0.5])
    }

    func testLongTextWaitsForTheTyping() async {
        let target = Recorder()
        let sleeps = Sleeps()
        let text = String(repeating: "a", count: 16384)
        await MacMacroRunner.run(MacMacro(name: "T", steps: [.text(text), .globe]), on: target) { await sleeps.add($0) }
        let first = await sleeps.seconds.first
        XCTAssertEqual(first ?? 0, 2, accuracy: 0.001)
    }

    func testCancellingLetsTheGlobeKeyGo() async {
        let target = Recorder()
        struct Stop: Error {}
        await MacMacroRunner.run(MacMacro(name: "T", steps: [.globe, .text("never")]), on: target) { _ in throw Stop() }
        XCTAssertEqual(target.events, ["fn true", "fn false"])
    }

    func testWaitsAreCapped() async {
        let target = Recorder()
        let sleeps = Sleeps()
        await MacMacroRunner.run(MacMacro(name: "T", steps: [.wait(milliseconds: 999_999), .globe]), on: target) { await sleeps.add($0) }
        let first = await sleeps.seconds.first
        XCTAssertEqual(first, Double(MacMacroStep.longestWait) / 1000)
    }

    func testRoundTripsThroughJSON() throws {
        let macros = MacMacro.starters + [MacMacro(name: "Sign", steps: [.text("Best,\nMichael"), .wait(milliseconds: 200)], inToolbar: true)]
        let data = try JSONEncoder().encode(macros)
        XCTAssertEqual(try JSONDecoder().decode([MacMacro].self, from: data), macros)
    }

    func testStartersUseKeysTheOtherMacCanPress() {
        let pressable = Set(MacMacroKey.named.map(\.key) + MacMacroKey.characters)
        for macro in MacMacro.starters {
            for case let .shortcut(key, _) in macro.steps {
                XCTAssertTrue(pressable.contains(key), "\(macro.name)")
            }
        }
        XCTAssertEqual(MacMacro.starters.first { $0.name == "Next Desktop" }?.summary, "⌃→")
        XCTAssertEqual(MacMacro.starters.first { $0.name == "Spotlight" }?.summary, "⌘Space")
        XCTAssertEqual(MacMacro.starters.first { $0.name == "Dictation" }?.summary, "🌐, 🌐")
    }

    func testLabels() {
        XCTAssertEqual(MacMacroKey.label(0x61, modifiers: [.command, .shift, .option, .control]), "⌃⌥⇧⌘A")
        XCTAssertEqual(MacMacroKey.label(RFBKeys.returnKey, modifiers: []), "↩")
        XCTAssertEqual(MacMacroKey.label(RFBKeys.function(5), modifiers: []), "F5")
        XCTAssertEqual(MacMacroStep.text("a\nb").summary, "Type “a ↩ b”")
    }
}
