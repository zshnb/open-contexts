import Foundation

/// The number shown for a window in the switcher: an app number plus a window number within that app.
public struct WindowNumber: Equatable {
    public let app: Int
    public let window: Int

    public init(app: Int, window: Int) {
        self.app = app
        self.window = window
    }

    /// Two digits, e.g. "21", used when the switcher lists every app.
    public var label: String { "\(app)\(window)" }
    /// One digit, used when the switcher lists the current app only.
    public var windowLabel: String { "\(window)" }
}

/// Assigns stable app and window numbers (1–9) to windows.
///
/// Numbers stay with an app or window while it exists. An app that quits frees its numbers at once;
/// an app with no windows, or a window that disappears, frees them after `releaseDelay`, so a single
/// missed scan does not renumber anything.
public struct WindowNumbering {
    public static let maxIndex = 9
    public static let releaseDelay: TimeInterval = 1.0

    private struct AppRecord {
        var number: Int?
        var lastSeen: Date
    }

    private struct WindowRecord {
        let appID: String
        var number: Int?
        var lastSeen: Date
    }

    private var apps: [String: AppRecord] = [:]
    private var windows: [String: WindowRecord] = [:]
    /// The key each internal window id used last time, so a window that later gains a system id keeps its number.
    private var keyByWindowID: [String: String] = [:]

    public init() {}

    /// Updates the numbers from one scan.
    /// - Parameters:
    ///   - windows: every known window, most recently used first.
    ///   - activeAppIDs: the apps that are running in this scan.
    ///   - now: the time of this scan.
    public mutating func update(windows current: [WindowInfo], activeAppIDs: Set<String>, now: Date) {
        migrateKeys(for: current)

        var presentApps = Set<String>()
        var presentKeys = Set<String>()
        for window in current {
            let key = Self.key(for: window)
            presentApps.insert(window.appID)
            presentKeys.insert(key)
            keyByWindowID[window.id] = key
            apps[window.appID, default: AppRecord(number: nil, lastSeen: now)].lastSeen = now
            windows[key, default: WindowRecord(appID: window.appID, number: nil, lastSeen: now)].lastSeen = now
        }

        releaseExpired(presentApps: presentApps, presentKeys: presentKeys, activeAppIDs: activeAppIDs, now: now)
        assignNumbers(in: current)
    }

    public func number(for window: WindowInfo) -> WindowNumber? {
        guard let record = windows[Self.key(for: window)],
              let windowNumber = record.number,
              let appNumber = apps[record.appID]?.number else { return nil }
        return WindowNumber(app: appNumber, window: windowNumber)
    }

    public func label(for window: WindowInfo) -> String? {
        number(for: window)?.label
    }

    public func windowLabel(for window: WindowInfo) -> String? {
        number(for: window)?.windowLabel
    }

    /// The numbers of the given windows, keyed by `WindowInfo.id`. Windows without a number are left out.
    /// This value only changes when a visible number changes, so it is safe to publish.
    public func numbers(for windows: [WindowInfo]) -> [String: WindowNumber] {
        var result: [String: WindowNumber] = [:]
        for window in windows {
            if let number = number(for: window) { result[window.id] = number }
        }
        return result
    }

    /// Keeps the results whose label starts with `prefix`, in their original order.
    public static func filter(_ results: [WindowSearch.Match], prefix: String,
                              label: (WindowInfo) -> String?) -> [WindowSearch.Match] {
        guard !prefix.isEmpty else { return results }
        return results.filter { label($0.window)?.hasPrefix(prefix) == true }
    }

    // MARK: - Private

    private static func key(for window: WindowInfo) -> String {
        window.systemWindowID.map { "sys:\($0)" } ?? "id:\(window.id)"
    }

    /// A window first numbered by its internal id moves its record to its system id once it has one.
    private mutating func migrateKeys(for current: [WindowInfo]) {
        for window in current where window.systemWindowID != nil {
            let newKey = Self.key(for: window)
            guard let oldKey = keyByWindowID[window.id], oldKey != newKey, oldKey.hasPrefix("id:"),
                  let record = windows[oldKey] else { continue }
            windows[oldKey] = nil
            if windows[newKey] == nil { windows[newKey] = record }
        }
    }

    private mutating func releaseExpired(presentApps: Set<String>, presentKeys: Set<String>,
                                         activeAppIDs: Set<String>, now: Date) {
        let expiredApps = apps.filter { appID, record in
            guard !presentApps.contains(appID) else { return false }
            return !activeAppIDs.contains(appID) || now.timeIntervalSince(record.lastSeen) >= Self.releaseDelay
        }.keys
        for appID in expiredApps { apps[appID] = nil }

        windows = windows.filter { key, record in
            guard apps[record.appID] != nil else { return false }
            return presentKeys.contains(key) || now.timeIntervalSince(record.lastSeen) < Self.releaseDelay
        }
        keyByWindowID = keyByWindowID.filter { windows[$0.value] != nil }
    }

    private mutating func assignNumbers(in current: [WindowInfo]) {
        for window in current where apps[window.appID]?.number == nil {
            let used = Set(apps.values.compactMap(\.number))
            apps[window.appID]?.number = (1...Self.maxIndex).first { !used.contains($0) }
        }
        for window in current {
            let key = Self.key(for: window)
            guard let record = windows[key], record.number == nil,
                  apps[record.appID]?.number != nil else { continue }
            let used = Set(windows.values.filter { $0.appID == record.appID }.compactMap(\.number))
            windows[key]?.number = (1...Self.maxIndex).first { !used.contains($0) }
        }
    }
}
