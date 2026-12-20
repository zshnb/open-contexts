import XCTest
@testable import OpenContextsCore

final class InstalledAppsTests: XCTestCase {
    func testLoadsInstalledAppsWithNamesAndBundleIDs() {
        let apps = InstalledApps.load()
        XCTAssertFalse(apps.isEmpty)
        XCTAssertTrue(apps.allSatisfy { !$0.name.isEmpty && !$0.bundleID.isEmpty })
        XCTAssertEqual(Set(apps.map(\.bundleID)).count, apps.count)
    }
}
