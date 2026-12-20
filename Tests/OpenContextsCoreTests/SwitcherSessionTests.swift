import XCTest
@testable import OpenContextsCore

final class SwitcherSessionTests: XCTestCase {
    private let a = WindowInfo(id: "a", appID: "app", appName: "Editor", title: "Alpha", processID: 1)
    private let b = WindowInfo(id: "b", appID: "app", appName: "Editor", title: "Beta", processID: 1)
    private let c = WindowInfo(id: "c", appID: "web", appName: "Browser", title: "Gamma", processID: 2)
    private let groups = ["a": "work", "b": "work"]

    private func start(grouped: Bool = false, reverse: Bool = false) throws -> SwitcherSession {
        try XCTUnwrap(SwitcherSession(windows: [a, b, c], processID: nil, allSpaces: false,
                                     assignments: groups, startsInGroupMode: grouped,
                                     focusedID: "a", reverse: reverse))
    }

    func testInitialSelectionAndWrapping() throws {
        var session = try start()
        XCTAssertEqual(session.selectedWindowID, "b")
        session.step(-5)
        XCTAssertEqual(session.selectedWindowID, "c")
        session.step(1)
        XCTAssertEqual(session.selectedWindowID, "a")
        XCTAssertEqual(try start(reverse: true).selectedWindowID, "c")
    }

    func testEmptySearchResultRestoresPreviousSelectionOnClear() throws {
        var session = try start()
        session.search(" Alpha ")
        XCTAssertEqual(session.selectedWindowID, "a")
        session.search("no match")
        session.step(1)
        XCTAssertNil(session.selectedWindowID)
        XCTAssertEqual(session.windowCount, 3)
        session.search("  ")
        XCTAssertEqual(session.selectedWindowID, "b")
    }

    func testScopeChangeWhileSearching() throws {
        var session = try start(grouped: true)
        XCTAssertEqual(session.groupID, "work")
        XCTAssertEqual(session.groupCounts, ["work": 2, GroupStore.ungroupedID: 1])
        session.search("Gamma")
        XCTAssertTrue(session.results.isEmpty)
        XCTAssertFalse(session.changeGroup(to: "missing"))
        XCTAssertTrue(session.changeGroup(to: GroupStore.ungroupedID))
        XCTAssertEqual(session.selectedWindowID, "c")
        XCTAssertTrue(session.changeGroup(to: nil))
        session.search("")
        XCTAssertEqual(session.selectedWindowID, "a")
    }

    func testLastWindowLeavingGroupFallsBackToAllWindows() throws {
        var session = try start(grouped: true)
        XCTAssertTrue(session.refresh(windows: [c], allSpaces: false, assignments: groups))
        XCTAssertNil(session.groupID)
        XCTAssertEqual(session.selectedWindowID, "c")
        XCTAssertFalse(session.refresh(windows: [], allSpaces: false, assignments: groups))
        XCTAssertNil(session.selectedWindowID)
    }

    func testSelectionSurvivesReorderingAndDisablingGroups() throws {
        var session = try start(grouped: true)
        XCTAssertTrue(session.select(id: "a"))
        XCTAssertFalse(session.select(id: "c"))
        XCTAssertTrue(session.refresh(windows: [c, b, a], allSpaces: false, assignments: nil))
        XCTAssertNil(session.groupID)
        XCTAssertTrue(session.groupCounts.isEmpty)
        XCTAssertEqual(session.selectedIndex, 2)
        XCTAssertTrue(session.refresh(windows: [c, b], allSpaces: false, assignments: nil))
        XCTAssertEqual(session.selectedWindowID, "b")
    }

    func testApplicationAndSpaceRestrictionsApplyBeforeCounting() throws {
        var remote = b
        remote.space = WindowSpace(id: 2, index: 2, isCurrent: false)
        let windows = [remote, c, a]
        var session = try XCTUnwrap(SwitcherSession(windows: windows, processID: 1, allSpaces: false,
                                                    assignments: groups, startsInGroupMode: true,
                                                    focusedID: "c", reverse: false))
        XCTAssertEqual(session.groupCounts, ["work": 1])
        XCTAssertEqual(session.selectedWindowID, "a")
        XCTAssertTrue(session.refresh(windows: windows, allSpaces: true, assignments: groups))
        session.search("Editor")
        XCTAssertEqual(session.results.map(\.window.id), ["a", "b"])
        XCTAssertFalse(session.refresh(windows: [c], allSpaces: true, assignments: groups))
        XCTAssertNil(SwitcherSession(windows: [c], processID: 1, allSpaces: true, assignments: nil,
                                     startsInGroupMode: false, focusedID: nil, reverse: true))
    }

    private func launchCandidate(id: String, name: String) -> WindowSearch.Match {
        let window = WindowInfo(id: "\(SwitcherSession.launchIDPrefix)\(id)", appID: id, appName: name, title: "Launch", processID: 0)
        return WindowSearch.Match(window: window, appRanges: [], titleRanges: [], score: 0)
    }

    func testLaunchFallbackWhenNoWindowMatches() throws {
        let provider: SwitcherSession.LaunchCandidateProvider = { query in
            query == "ghost" ? [self.launchCandidate(id: "ghostty", name: "Ghostty")] : []
        }
        var session = try XCTUnwrap(SwitcherSession(windows: [a], processID: nil, allSpaces: false,
                                                   assignments: nil, startsInGroupMode: false,
                                                   focusedID: nil, reverse: false,
                                                   launchCandidateProvider: provider))
        session.search("ghost")
        XCTAssertEqual(session.selectedWindowID, "\(SwitcherSession.launchIDPrefix)ghostty")
        session.search("zzzz")
        XCTAssertTrue(session.results.isEmpty)
    }

    func testSessionCanOpenWithNoWindowsWhenLaunchEnabled() throws {
        let provider: SwitcherSession.LaunchCandidateProvider = { _ in
            [self.launchCandidate(id: "ghostty", name: "Ghostty")]
        }
        var session = try XCTUnwrap(SwitcherSession(windows: [], processID: nil, allSpaces: false,
                                                   assignments: nil, startsInGroupMode: false,
                                                   focusedID: nil, reverse: false,
                                                   launchCandidateProvider: provider))
        XCTAssertTrue(session.results.isEmpty)
        session.search("ghost")
        XCTAssertEqual(session.selectedWindowID, "\(SwitcherSession.launchIDPrefix)ghostty")
        XCTAssertTrue(session.refresh(windows: [], allSpaces: false, assignments: nil))
    }

}
