import Foundation

public struct WindowInfo: Identifiable, Equatable {
    public let id: String
    public let appID: String
    public let appName: String
    public var title: String
    public var documentURL: String?
    public let processID: Int32
    public var space: WindowSpace?
    /// The system window id (CGWindowID). It stays the same for the window's whole life; nil when unknown.
    public var systemWindowID: UInt32?
    public var isOnCurrentSpace: Bool { space?.isCurrent ?? true }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }

    public init(id: String, appID: String, appName: String, title: String,
                documentURL: String? = nil, processID: Int32, space: WindowSpace? = nil,
                systemWindowID: UInt32? = nil) {
        self.id = id
        self.appID = appID
        self.appName = appName
        self.title = title
        self.documentURL = documentURL
        self.processID = processID
        self.space = space
        self.systemWindowID = systemWindowID
    }
}
