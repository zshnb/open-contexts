import XCTest
@testable import OpenContextsCore

final class WindowNumberingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func window(_ id: String, app: String, system: UInt32? = nil, pid: Int32 = 1) -> WindowInfo {
        WindowInfo(id: id, appID: app, appName: app, title: id, processID: pid, systemWindowID: system)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func labels(_ numbering: WindowNumbering, _ windows: [WindowInfo]) -> [String: String] {
        numbering.numbers(for: windows).mapValues(\.label)
    }

    private func update(_ numbering: inout WindowNumbering, _ windows: [WindowInfo],
                        active: Set<String>? = nil, at seconds: TimeInterval) {
        numbering.update(windows: windows, activeAppIDs: active ?? Set(windows.map(\.appID)), now: at(seconds))
    }

    // MARK: Assignment

    func testRecentAppGetsOneAndWindowsCountWithinApp() {
        let windows = [window("f1", app: "finder", system: 1), window("t1", app: "iterm", system: 4),
                       window("f2", app: "finder", system: 2), window("t2", app: "iterm", system: 5),
                       window("f3", app: "finder", system: 3)]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        XCTAssertEqual(labels(numbering, windows),
                       ["f1": "11", "f2": "12", "f3": "13", "t1": "21", "t2": "22"])
    }

    func testNumbersStayWhenRecentOrderChanges() {
        let windows = [window("f1", app: "finder", system: 1), window("f2", app: "finder", system: 2),
                       window("t1", app: "iterm", system: 3)]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        let before = labels(numbering, windows)
        update(&numbering, windows.reversed(), at: 0.4)
        XCTAssertEqual(labels(numbering, windows), before)
    }

    func testAppSeenFirstGetsLowerNumberAcrossScans() {
        let a = window("a", app: "alpha", system: 1)
        let b = window("b", app: "beta", system: 2)
        var numbering = WindowNumbering()
        update(&numbering, [a], at: 0)
        update(&numbering, [b, a], at: 0.4)
        XCTAssertEqual(numbering.label(for: a), "11")
        XCTAssertEqual(numbering.label(for: b), "21")
    }

    func testTwoProcessesOfOneAppShareTheAppNumber() {
        let one = window("one", app: "chrome", system: 1, pid: 10)
        let two = window("two", app: "chrome", system: 2, pid: 11)
        var numbering = WindowNumbering()
        update(&numbering, [one, two], at: 0)
        XCTAssertEqual(numbering.label(for: one), "11")
        XCTAssertEqual(numbering.label(for: two), "12")
    }

    func testWindowLabelHasOnlyTheWindowDigit() {
        let windows = [window("a", app: "alpha", system: 1), window("b", app: "beta", system: 2),
                       window("b2", app: "beta", system: 3)]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        XCTAssertEqual(numbering.windowLabel(for: windows[2]), "2")
        XCTAssertEqual(numbering.label(for: windows[2]), "22")
    }

    // MARK: Limits

    func testTenthAppHasNoNumberUntilAnAppQuits() {
        let windows = (1...10).map { window("w\($0)", app: "app\($0)", system: UInt32($0)) }
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        XCTAssertNil(numbering.label(for: windows[9]))
        XCTAssertEqual(numbering.label(for: windows[8]), "91")

        // app3 quits; the tenth app takes its number in the same scan.
        let remaining = windows.filter { $0.appID != "app3" }
        update(&numbering, remaining, at: 0.4)
        XCTAssertEqual(numbering.label(for: windows[9]), "31")
    }

    func testTenthWindowOfAnAppHasNoNumber() {
        let windows = (1...10).map { window("w\($0)", app: "finder", system: UInt32($0)) }
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        XCTAssertEqual(numbering.label(for: windows[8]), "19")
        XCTAssertNil(numbering.label(for: windows[9]))
    }

    // MARK: Release

    func testQuitAppFreesItsNumberInTheSameScan() {
        let finder = window("f", app: "finder", system: 1)
        let iterm = window("t", app: "iterm", system: 2)
        let slack = window("s", app: "slack", system: 3)
        var numbering = WindowNumbering()
        update(&numbering, [finder, iterm], at: 0)
        update(&numbering, [slack, finder], active: ["finder", "slack"], at: 0.4)
        XCTAssertEqual(numbering.label(for: slack), "21")
        XCTAssertEqual(numbering.label(for: finder), "11")
    }

    func testRunningAppWithoutWindowsKeepsItsNumberBrieflyThenFreesIt() {
        let finder = window("f", app: "finder", system: 1)
        let iterm = window("t", app: "iterm", system: 2)
        let iterm2 = window("t2", app: "iterm", system: 3)
        let slack = window("s", app: "slack", system: 4)
        let active: Set<String> = ["finder", "iterm", "slack"]
        var numbering = WindowNumbering()
        update(&numbering, [finder, iterm], active: active, at: 0)

        // iterm has no windows for less than the delay, then opens one again: same app number.
        // Its old window is still held, so the new window takes window number 2.
        update(&numbering, [finder], active: active, at: 0.4)
        update(&numbering, [iterm2, finder], active: active, at: 0.8)
        XCTAssertEqual(numbering.label(for: iterm2), "22")

        // iterm has no windows for longer than the delay: slack can take number 2.
        update(&numbering, [finder], active: active, at: 1.2)
        update(&numbering, [finder], active: active, at: 2.0)
        update(&numbering, [slack, finder], active: active, at: 2.4)
        XCTAssertEqual(numbering.label(for: slack), "21")
    }

    func testMissedScanKeepsTheWindowNumber() {
        let a = window("a", app: "finder", system: 1)
        let b = window("b", app: "finder", system: 2)
        var numbering = WindowNumbering()
        update(&numbering, [a, b], at: 0)
        update(&numbering, [a], at: 0.4)
        update(&numbering, [b, a], at: 0.8)
        XCTAssertEqual(numbering.label(for: b), "12")
    }

    func testClosedWindowNumberIsHeldDuringTheDelay() {
        let a = window("a", app: "finder", system: 1)
        let b = window("b", app: "finder", system: 2)
        let c = window("c", app: "finder", system: 3)
        var numbering = WindowNumbering()
        update(&numbering, [a, b], at: 0)
        update(&numbering, [c, a], at: 0.4)
        XCTAssertEqual(numbering.label(for: c), "13")
    }

    func testClosedWindowNumberIsReusedAfterTheDelay() {
        let a = window("a", app: "finder", system: 1)
        let b = window("b", app: "finder", system: 2)
        let c = window("c", app: "finder", system: 3)
        var numbering = WindowNumbering()
        update(&numbering, [a, b], at: 0)
        update(&numbering, [a], at: 0.4)
        update(&numbering, [a], at: 1.5)
        update(&numbering, [c, a], at: 1.9)
        XCTAssertEqual(numbering.label(for: c), "12")
    }

    func testReleaseHappensWhenTheListStaysTheSame() {
        let windows = (1...10).map { window("w\($0)", app: "app\($0)", system: UInt32($0)) }
        let tenth = windows[9]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        // app1 keeps running with no windows; the list then stays unchanged.
        let remaining = Array(windows.dropFirst())
        let active = Set(windows.map(\.appID))
        update(&numbering, remaining, active: active, at: 0.4)
        XCTAssertNil(numbering.label(for: tenth))
        update(&numbering, remaining, active: active, at: 0.8)
        update(&numbering, remaining, active: active, at: 1.6)
        XCTAssertEqual(numbering.label(for: tenth), "11")
    }

    // MARK: Window identity

    func testInternalIDChangeKeepsNumberWhenSystemIDIsSame() {
        let first = window("uuid-1", app: "finder", system: 42)
        let other = window("uuid-2", app: "finder", system: 43)
        let renamed = window("uuid-3", app: "finder", system: 42)
        var numbering = WindowNumbering()
        update(&numbering, [first, other], at: 0)
        update(&numbering, [renamed, other], at: 0.4)
        XCTAssertEqual(numbering.label(for: renamed), "11")
        XCTAssertEqual(numbering.label(for: other), "12")
    }

    func testWindowThatGainsASystemIDKeepsItsNumberAndOneSlot() {
        let unknown = window("w", app: "finder", system: nil)
        let known = window("w", app: "finder", system: 7)
        let next = window("n", app: "finder", system: 8)
        var numbering = WindowNumbering()
        update(&numbering, [unknown], at: 0)
        XCTAssertEqual(numbering.label(for: unknown), "11")
        update(&numbering, [known, next], at: 0.4)
        XCTAssertEqual(numbering.label(for: known), "11")
        XCTAssertEqual(numbering.label(for: next), "12")
    }

    func testWindowWithoutSystemIDIsNumberedByInternalID() {
        let windows = [window("a", app: "finder"), window("b", app: "finder")]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        update(&numbering, windows.reversed(), at: 0.4)
        XCTAssertEqual(labels(numbering, windows), ["a": "11", "b": "12"])
    }

    // MARK: Filter

    func testFilterKeepsOrderAndMatchesPrefix() {
        let windows = [window("t1", app: "iterm", system: 1), window("f1", app: "finder", system: 2),
                       window("t2", app: "iterm", system: 3)]
        var numbering = WindowNumbering()
        update(&numbering, windows, at: 0)
        let results = WindowSwitcher.filter(windows, query: "", allSpaces: false)
        func ids(_ prefix: String) -> [String] {
            WindowNumbering.filter(results, prefix: prefix, label: numbering.label(for:)).map(\.window.id)
        }
        XCTAssertEqual(ids("1"), ["t1", "t2"])
        XCTAssertEqual(ids("12"), ["t2"])
        XCTAssertEqual(ids("2"), ["f1"])
        XCTAssertEqual(ids("0"), [])
        XCTAssertEqual(ids("9"), [])
        XCTAssertEqual(ids(""), ["t1", "f1", "t2"])
    }
}
