import XCTest
import PassthroughCore
@testable import ShellHost

final class ShellPlaceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func make(_ path: String, _ text: String? = nil) throws {
        let url = root.appendingPathComponent(path)
        if let text {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    func testAFolderOutsideACheckoutIsItsOwnProject() throws {
        try make("notes")
        let place = ShellPlace.at(root.appendingPathComponent("notes").path, home: "/nowhere")
        XCTAssertEqual(place.project, "notes")
        XCTAssertEqual(place.group, root.appendingPathComponent("notes").path)
        XCTAssertNil(place.branch)
        XCTAssertNil(place.worktree)
    }

    func testAFolderInsideACheckoutIsListedUnderItWithItsBranch() throws {
        try make("app/.git/HEAD", "ref: refs/heads/dev\n")
        try make("app/Sources/Deep")
        let place = ShellPlace.at(root.appendingPathComponent("app/Sources/Deep").path, home: "/nowhere")
        XCTAssertEqual(place.project, "app")
        XCTAssertEqual(place.group, root.appendingPathComponent("app").path)
        XCTAssertEqual(place.branch, "dev")
        XCTAssertNil(place.worktree)
    }

    func testALinkedWorktreeIsListedUnderItsMainCheckout() throws {
        try make("app/.git/HEAD", "ref: refs/heads/dev\n")
        try make("app/.git/worktrees/fix/HEAD", "ref: refs/heads/fix-it\n")
        try make("app-fix/.git", "gitdir: \(root.appendingPathComponent("app/.git/worktrees/fix").path)\n")
        let place = ShellPlace.at(root.appendingPathComponent("app-fix").path, home: "/nowhere")
        XCTAssertEqual(place.project, "app")
        XCTAssertEqual(place.group, root.appendingPathComponent("app").path)
        XCTAssertEqual(place.branch, "fix-it")
        XCTAssertEqual(place.worktree, "app-fix")
    }

    func testADetachedHeadShowsTheStartOfItsCommit() throws {
        try make("app/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        XCTAssertEqual(ShellPlace.at(root.appendingPathComponent("app").path, home: "/nowhere").branch, "0123456")
    }

    func testACheckoutOfTheHomeFolderIsNotEveryShellsProject() throws {
        try make(".git/HEAD", "ref: refs/heads/dotfiles\n")
        try make("Downloads")
        let place = ShellPlace.at(root.appendingPathComponent("Downloads").path, home: root.path)
        XCTAssertEqual(place.project, "Downloads")
        XCTAssertNil(place.branch)
        XCTAssertEqual(ShellPlace.at(root.path, home: root.path).project, "Home")
    }

    func testTheShellsOwnProcessHasAPlace() {
        // The process's folder comes with symlinks resolved (/tmp is /private/tmp).
        let directory = ShellPlace.of(processID: getpid())?.directory
        XCTAssertEqual(directory.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path)
    }
}
