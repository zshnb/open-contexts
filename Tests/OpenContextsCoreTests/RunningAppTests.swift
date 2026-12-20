import XCTest
@testable import OpenContextsCore

final class RunningAppTests: XCTestCase {
    private let editor = RunningApp(processID: 1, appID: "editor", name: "Editor")
    private let browser = RunningApp(processID: 2, appID: "browser", name: "Browser")
    private let document = WindowInfo(id: "doc", appID: "editor", appName: "Editor", title: "Doc", processID: 1)

    func testAppReturnsAfterLastDocumentClosesAndDisappearsOnQuit() {
        let apps = [editor, browser]
        XCTAssertEqual(RunningApp.withoutWindows(apps, windows: [], otherSpaceOwners: []), [browser, editor])
        XCTAssertEqual(RunningApp.withoutWindows(apps, windows: [document], otherSpaceOwners: []), [browser])
        XCTAssertEqual(RunningApp.withoutWindows([editor], windows: [], otherSpaceOwners: []), [editor])
        XCTAssertTrue(RunningApp.withoutWindows([], windows: [], otherSpaceOwners: []).isEmpty)
    }

    func testWindowsOnOtherSpacesCountEvenBeforeAccessibilityDiscovery() {
        var remote = document
        remote.space = WindowSpace(id: 2, index: 2, isCurrent: false)
        XCTAssertTrue(RunningApp.withoutWindows([editor, browser], windows: [remote], otherSpaceOwners: [2]).isEmpty)
    }
}
