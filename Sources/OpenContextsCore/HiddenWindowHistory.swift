import Foundation

/// Window numbers are only meaningful for the same running instance of a hidden app.
public struct HiddenWindowHistory: Codable, Sendable {
    private struct Entry: Codable, Sendable {
        let launchDate: Date
        let windows: Set<UInt32>
    }

    private var entries: [Int32: Entry] = [:]

    public init() {}

    public mutating func record(processID: Int32, launchDate: Date, windowIDs: Set<UInt32>) {
        entries[processID] = Entry(launchDate: launchDate, windows: windowIDs)
    }

    public mutating func candidates(processID: Int32, launchDate: @autoclosure () -> Date?,
                                    isHidden: @autoclosure () -> Bool) -> Set<UInt32> {
        guard let entry = entries[processID] else { return [] }
        guard isHidden(), entry.launchDate == launchDate() else {
            entries.removeValue(forKey: processID)
            return []
        }
        return entry.windows
    }
}
