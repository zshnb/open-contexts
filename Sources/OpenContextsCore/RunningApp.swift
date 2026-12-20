import Foundation

public struct RunningApp: Equatable, Sendable {
    public let processID: Int32
    public let appID: String
    public let name: String

    public init(processID: Int32, appID: String, name: String) {
        self.processID = processID
        self.appID = appID
        self.name = name
    }

    /// Check every Space before projecting windows onto the current sidebar.
    public static func withoutWindows(_ apps: [RunningApp], windows: [WindowInfo],
                                      otherSpaceOwners: Set<Int32>) -> [RunningApp] {
        let owners = otherSpaceOwners.union(windows.map(\.processID))
        return apps.filter { !owners.contains($0.processID) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.processID < $1.processID : order == .orderedAscending
        }
    }
}
