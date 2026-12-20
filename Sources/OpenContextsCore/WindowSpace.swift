import Foundation

public struct WindowSpace: Equatable, Sendable {
    public let id: UInt64
    public let index: Int
    public let isCurrent: Bool
    public let isFullscreen: Bool

    public init(id: UInt64, index: Int, isCurrent: Bool, isFullscreen: Bool = false) {
        self.id = id
        self.index = index
        self.isCurrent = isCurrent
        self.isFullscreen = isFullscreen
    }
}

public enum WindowSwitcher {
    public static func filter(_ windows: [WindowInfo], query: String, allSpaces: Bool) -> [WindowSearch.Match] {
        sections(windows, allSpaces: allSpaces).flatMap { WindowSearch.filter($0, query: query) }
    }

    static func sections(_ windows: [WindowInfo], allSpaces: Bool) -> [[WindowInfo]] {
        guard allSpaces else { return [windows.filter(\.isOnCurrentSpace)] }
        let ordered = windows.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if a.isOnCurrentSpace != b.isOnCurrentSpace { return a.isOnCurrentSpace }
            if a.space?.id != b.space?.id {
                return (a.space?.index ?? 0) < (b.space?.index ?? 0)
            }
            if a.isOnCurrentSpace { return lhs.offset < rhs.offset }
            let appOrder = a.appName.localizedStandardCompare(b.appName)
            if appOrder != .orderedSame { return appOrder == .orderedAscending }
            let titleOrder = a.displayTitle.localizedStandardCompare(b.displayTitle)
            return titleOrder == .orderedSame ? a.id < b.id : titleOrder == .orderedAscending
        }.map(\.element)
        var sections: [[WindowInfo]] = []
        for window in ordered {
            if sections.isEmpty || sections.last?.last?.space?.id != window.space?.id {
                sections.append([])
            }
            sections[sections.count - 1].append(window)
        }
        return sections
    }
}
