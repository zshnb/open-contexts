import AppKit
import OpenContextsCore
import SwiftUI

extension SwitcherDisplayMode {
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .allDisplays: L10n.text("All displays", language: language)
        case .primaryDisplay: L10n.text("Primary display", language: language)
        case .focusedDisplay: L10n.text("Focused display", language: language)
        }
    }

    func caption(_ language: AppLanguage) -> String? {
        switch self {
        case .allDisplays: nil
        case .primaryDisplay:
            L10n.text("The primary display is the one set as Main display in System Settings → Displays.", language: language)
        case .focusedDisplay:
            L10n.text("Shows on the display with the focused window, or on the primary display if there is none.", language: language)
        }
    }
}

enum SidebarVisibilityMode: String, CaseIterable, Identifiable {
    case always
    case hover
    case hidden

    var id: String { rawValue }
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .always: L10n.text("Always visible", language: language)
        case .hover: L10n.text("Show on hover", language: language)
        case .hidden: L10n.text("Off", language: language)
        }
    }
}

enum SidebarPosition: String, CaseIterable, Identifiable {
    case left
    case right
    case bottom

    var id: String { rawValue }
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .left: L10n.text("Left", language: language)
        case .right: L10n.text("Right", language: language)
        case .bottom: L10n.text("Bottom", language: language)
        }
    }
}

enum SidebarVerticalAlignment: String, CaseIterable, Identifiable {
    case top, center, bottom

    var id: String { rawValue }
    func title(_ language: AppLanguage) -> String {
        switch self {
        case .top: L10n.text("Top", language: language)
        case .center: L10n.text("Center", language: language)
        case .bottom: L10n.text("Bottom", language: language)
        }
    }
}

enum SidebarItemDisplayMode: String, CaseIterable, Identifiable {
    case icon
    case iconAndTitle

    var id: String { rawValue }
    func title(_ language: AppLanguage) -> String {
        L10n.text(self == .icon ? "Icons only" : "Icons and titles", language: language)
    }
}

@MainActor
final class AppSettings: ObservableObject {
    nonisolated static let defaultSidebarWidth = 188.0
    nonisolated static let sidebarWidthRange = 94.0...376.0

    @Published private(set) var sidebarMode: SidebarVisibilityMode
    @Published private(set) var sidebarPosition: SidebarPosition
    @Published private(set) var sidebarItemDisplayMode: SidebarItemDisplayMode
    @Published private(set) var sidebarVerticalAlignment: SidebarVerticalAlignment
    @Published private(set) var sidebarWidth: Double
    @Published private(set) var showWindowlessApps: Bool
    @Published private(set) var showUngrouped: Bool
    @Published private(set) var showCreateGroup: Bool
    @Published private(set) var language: AppLanguage
    @Published private(set) var allWindowsShortcut: KeyboardShortcut
    @Published private(set) var currentAppShortcut: KeyboardShortcut
    @Published private(set) var sidebarShortcut: KeyboardShortcut?
    @Published private(set) var searchShortcut: KeyboardShortcut
    @Published private(set) var searchShortcutEnabled: Bool
    @Published private(set) var groupModeShortcut: KeyboardShortcut?
    @Published private(set) var switcherGroupsEnabled: Bool
    @Published private(set) var startsInGroupMode: Bool
    @Published private(set) var hideMenuBarIcon: Bool
    @Published private(set) var showWindowsFromAllDesktops: Bool
    @Published private(set) var launchOnNoWindowMatch: Bool
    @Published private(set) var switcherDisplayMode: SwitcherDisplayMode

    private let defaults: UserDefaults

    var searchShortcutHasConflict: Bool {
        [allWindowsShortcut, currentAppShortcut, sidebarShortcut].compactMap { $0 }
            .contains { searchShortcut.conflicts(with: $0) }
            || groupModeShortcut?.keyCode == searchShortcut.keyCode
    }

    var activeSearchShortcut: KeyboardShortcut? {
        searchShortcutEnabled && !searchShortcutHasConflict ? searchShortcut : nil
    }

    func setSearchShortcutEnabled(_ enabled: Bool) {
        searchShortcutEnabled = enabled
        defaults.set(enabled, forKey: "searchShortcutEnabled")
    }

    func setHideMenuBarIcon(_ hidden: Bool) {
        hideMenuBarIcon = hidden
        defaults.set(hidden, forKey: "hideMenuBarIcon")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        switcherGroupsEnabled = defaults.object(forKey: "switcherGroupsEnabled") as? Bool ?? true
        startsInGroupMode = defaults.bool(forKey: "startsInGroupMode")
        showWindowsFromAllDesktops = defaults.object(forKey: "showWindowsFromAllDesktops") as? Bool ?? false
        launchOnNoWindowMatch = defaults.object(forKey: "launchOnNoWindowMatch") as? Bool ?? false
        switcherDisplayMode = SwitcherDisplayMode(rawValue: defaults.string(forKey: "switcherDisplayMode") ?? "") ?? .allDisplays
        func loadShortcut(_ key: String, fallback: KeyboardShortcut) -> KeyboardShortcut {
            guard let data = defaults.data(forKey: key),
                  let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
                  shortcut.isValid else { return fallback }
            return shortcut
        }
        let allWindows = loadShortcut("allWindowsShortcut", fallback: .allWindows)
        searchShortcut = loadShortcut("searchShortcut", fallback: .search)
        searchShortcutEnabled = defaults.object(forKey: "searchShortcutEnabled") as? Bool ?? false
        hideMenuBarIcon = defaults.bool(forKey: "hideMenuBarIcon")
        let currentApp = loadShortcut("currentAppShortcut", fallback: .currentApp)
        let conflict = allWindows.conflicts(with: currentApp)
        allWindowsShortcut = conflict ? .allWindows : allWindows
        currentAppShortcut = conflict ? .currentApp : currentApp
        let sidebar = loadShortcut("sidebarShortcut", fallback: .sidebar)
        sidebarShortcut = defaults.object(forKey: "sidebarShortcutEnabled") as? Bool == false
            || sidebar.conflicts(with: conflict ? .allWindows : allWindows)
            || sidebar.conflicts(with: conflict ? .currentApp : currentApp)
            ? nil : sidebar
        language = AppLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .system
        sidebarMode = SidebarVisibilityMode(rawValue: defaults.string(forKey: "sidebarMode") ?? "") ?? .always
        sidebarVerticalAlignment = SidebarVerticalAlignment(
            rawValue: defaults.string(forKey: "sidebarVerticalAlignment") ?? ""
        ) ?? .center
        showWindowlessApps = defaults.object(forKey: "showWindowlessApps") as? Bool ?? true
        showUngrouped = defaults.object(forKey: "showUngrouped") as? Bool ?? true
        showCreateGroup = defaults.object(forKey: "showCreateGroup") as? Bool ?? true
        let savedWidth = defaults.object(forKey: "sidebarWidth") as? Double ?? Self.defaultSidebarWidth
        sidebarWidth = savedWidth.isFinite
            ? min(max(savedWidth, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
            : Self.defaultSidebarWidth
        sidebarItemDisplayMode = SidebarItemDisplayMode(
            rawValue: defaults.string(forKey: "sidebarItemDisplayMode") ?? ""
        ) ?? .iconAndTitle
        let savedPosition = defaults.string(forKey: "sidebarPosition")
        if let savedPosition, let position = SidebarPosition(rawValue: savedPosition) {
            sidebarPosition = position
        } else {
            sidebarPosition = .right
            if savedPosition != nil { defaults.set(SidebarPosition.right.rawValue, forKey: "sidebarPosition") }
        }
        if let data = defaults.data(forKey: "groupModeShortcut"),
           let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
           shortcut.isValidGroupMode,
           ![allWindowsShortcut, currentAppShortcut, sidebarShortcut].compactMap({ $0 }).contains(where: {
               $0.keyCode == shortcut.keyCode
           }) {
            groupModeShortcut = shortcut
        }
    }

    func setSidebarMode(_ mode: SidebarVisibilityMode) {
        sidebarMode = mode
        defaults.set(mode.rawValue, forKey: "sidebarMode")
    }

    func setSwitcherDisplayMode(_ mode: SwitcherDisplayMode) {
        switcherDisplayMode = mode
        defaults.set(mode.rawValue, forKey: "switcherDisplayMode")
    }

    func setSidebarPosition(_ position: SidebarPosition) {
        sidebarPosition = position
        defaults.set(position.rawValue, forKey: "sidebarPosition")
    }

    func setSidebarVerticalAlignment(_ alignment: SidebarVerticalAlignment) {
        sidebarVerticalAlignment = alignment
        defaults.set(alignment.rawValue, forKey: "sidebarVerticalAlignment")
    }

    func setShowUngrouped(_ show: Bool) {
        showUngrouped = show
        defaults.set(show, forKey: "showUngrouped")
    }

    func setSidebarWidth(_ width: Double) {
        guard width.isFinite else { return }
        sidebarWidth = min(max(width, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
        defaults.set(sidebarWidth, forKey: "sidebarWidth")
    }

    func setShowWindowlessApps(_ show: Bool) {
        showWindowlessApps = show
        defaults.set(show, forKey: "showWindowlessApps")
    }

    func setShowCreateGroup(_ show: Bool) {
        showCreateGroup = show
        defaults.set(show, forKey: "showCreateGroup")
    }

    func setSidebarItemDisplayMode(_ mode: SidebarItemDisplayMode) {
        sidebarItemDisplayMode = mode
        defaults.set(mode.rawValue, forKey: "sidebarItemDisplayMode")
    }

    func setLanguage(_ language: AppLanguage) {
        self.language = language
        defaults.set(language.rawValue, forKey: "language")
    }

    func setShowWindowsFromAllDesktops(_ enabled: Bool) {
        showWindowsFromAllDesktops = enabled
        defaults.set(enabled, forKey: "showWindowsFromAllDesktops")
    }

    func setLaunchOnNoWindowMatch(_ enabled: Bool) {
        launchOnNoWindowMatch = enabled
        defaults.set(enabled, forKey: "launchOnNoWindowMatch")
    }

    func setSwitcherGroupsEnabled(_ enabled: Bool) {
        switcherGroupsEnabled = enabled
        defaults.set(enabled, forKey: "switcherGroupsEnabled")
    }

    func setStartsInGroupMode(_ enabled: Bool) {
        startsInGroupMode = enabled
        defaults.set(enabled, forKey: "startsInGroupMode")
    }

    @discardableResult
    func setShortcut(_ shortcut: KeyboardShortcut, target: ShortcutTarget) -> Bool {
        let conflicts = ShortcutTarget.allCases.filter {
            $0 != target && (searchShortcutEnabled || $0 != .search)
        }.contains { other in
            guard let assigned = self.shortcut(for: other) else { return false }
            if target == .groupMode || other == .groupMode { return shortcut.keyCode == assigned.keyCode }
            return shortcut.conflicts(with: assigned)
        }
        guard (target == .groupMode ? shortcut.isValidGroupMode : shortcut.isValid), !conflicts,
              let data = try? JSONEncoder().encode(shortcut) else { return false }
        switch target {
        case .allWindows: allWindowsShortcut = shortcut
        case .currentApp: currentAppShortcut = shortcut
        case .sidebar:
            sidebarShortcut = shortcut
            defaults.set(true, forKey: "sidebarShortcutEnabled")
        case .search: searchShortcut = shortcut
        case .groupMode: groupModeShortcut = shortcut
        }
        defaults.set(data, forKey: target.rawValue + "Shortcut")
        return true
    }

    func shortcut(for target: ShortcutTarget) -> KeyboardShortcut? {
        switch target {
        case .allWindows: allWindowsShortcut
        case .currentApp: currentAppShortcut
        case .sidebar: sidebarShortcut
        case .search: searchShortcut
        case .groupMode: groupModeShortcut
        }
    }

    func disableSidebarShortcut() {
        sidebarShortcut = nil
        defaults.set(false, forKey: "sidebarShortcutEnabled")
    }

    func resetGroupModeShortcut() {
        groupModeShortcut = nil
        defaults.removeObject(forKey: "groupModeShortcut")
    }

    func resetShortcuts() {
        resetGroupModeShortcut()
        allWindowsShortcut = .allWindows
        currentAppShortcut = .currentApp
        sidebarShortcut = .sidebar
        searchShortcut = .search
        defaults.removeObject(forKey: "allWindowsShortcut")
        defaults.removeObject(forKey: "currentAppShortcut")
        defaults.removeObject(forKey: "sidebarShortcut")
        defaults.removeObject(forKey: "sidebarShortcutEnabled")
        defaults.removeObject(forKey: "searchShortcut")
    }

    static func selfCheck() -> Bool {
        guard searchShortcutSelfCheck() else { return false }
        let suite = "OpenContexts.self-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = AppSettings(defaults: defaults)
        guard initial.switcherDisplayMode == .allDisplays else { return false }
        for mode in SwitcherDisplayMode.allCases {
            initial.setSwitcherDisplayMode(mode)
            guard initial.switcherDisplayMode == mode,
                  AppSettings(defaults: defaults).switcherDisplayMode == mode else { return false }
        }
        defaults.set("invalid", forKey: "switcherDisplayMode")
        guard AppSettings(defaults: defaults).switcherDisplayMode == .allDisplays else { return false }
        initial.setSwitcherDisplayMode(.allDisplays)
        guard !initial.showWindowsFromAllDesktops, initial.switcherGroupsEnabled, !initial.startsInGroupMode,
              initial.groupModeShortcut == nil else { return false }
        initial.setStartsInGroupMode(true)
        let groupKey = KeyboardShortcut(keyCode: 118, modifiers: [], keyLabel: "F4")
        guard initial.setShortcut(groupKey, target: .groupMode),
              !initial.setShortcut(.allWindows, target: .groupMode),
              !initial.setShortcut(KeyboardShortcut(keyCode: 118, modifiers: .maskCommand, keyLabel: "F4"),
                                   target: .allWindows),
              AppSettings(defaults: defaults).startsInGroupMode,
              AppSettings(defaults: defaults).groupModeShortcut == groupKey else { return false }
        initial.setSwitcherGroupsEnabled(false)
        let groupsDisabled = AppSettings(defaults: defaults)
        guard !groupsDisabled.switcherGroupsEnabled, groupsDisabled.startsInGroupMode,
              groupsDisabled.groupModeShortcut == groupKey else { return false }
        initial.setSwitcherGroupsEnabled(true)
        guard AppSettings(defaults: defaults).switcherGroupsEnabled else { return false }
        initial.resetGroupModeShortcut()
        guard AppSettings(defaults: defaults).groupModeShortcut == nil else { return false }
        guard !initial.hideMenuBarIcon else { return false }
        initial.setHideMenuBarIcon(true)
        guard AppSettings(defaults: defaults).hideMenuBarIcon else { return false }
        initial.setHideMenuBarIcon(false)
        guard !AppSettings(defaults: defaults).hideMenuBarIcon else { return false }
        initial.setShowWindowsFromAllDesktops(true)
        guard AppSettings(defaults: defaults).showWindowsFromAllDesktops else { return false }
        initial.setShowWindowsFromAllDesktops(false)
        guard !AppSettings(defaults: defaults).showWindowsFromAllDesktops else { return false }
        guard !initial.launchOnNoWindowMatch else { return false }
        initial.setLaunchOnNoWindowMatch(true)
        guard AppSettings(defaults: defaults).launchOnNoWindowMatch else { return false }
        initial.setLaunchOnNoWindowMatch(false)
        guard !AppSettings(defaults: defaults).launchOnNoWindowMatch else { return false }
        guard initial.sidebarMode == .always, initial.sidebarVerticalAlignment == .center,
              initial.showUngrouped, initial.showCreateGroup, initial.showWindowlessApps,
              initial.sidebarWidth == Self.defaultSidebarWidth else { return false }
        for width in [Self.sidebarWidthRange.lowerBound, Self.defaultSidebarWidth, Self.sidebarWidthRange.upperBound] {
            initial.setSidebarWidth(width)
            guard AppSettings(defaults: defaults).sidebarWidth == width else { return false }
        }
        initial.setSidebarWidth(1000)
        guard initial.sidebarWidth == Self.sidebarWidthRange.upperBound else { return false }
        initial.setSidebarWidth(.nan)
        guard initial.sidebarWidth == Self.sidebarWidthRange.upperBound else { return false }
        initial.setSidebarWidth(Self.defaultSidebarWidth)
        guard initial.sidebarWidth == Self.defaultSidebarWidth,
              AppSettings(defaults: defaults).sidebarWidth == Self.defaultSidebarWidth else { return false }
        defaults.set(-1.0, forKey: "sidebarWidth")
        guard AppSettings(defaults: defaults).sidebarWidth == Self.sidebarWidthRange.lowerBound else { return false }
        defaults.set(Double.infinity, forKey: "sidebarWidth")
        guard AppSettings(defaults: defaults).sidebarWidth == Self.defaultSidebarWidth else { return false }
        defaults.set("invalid", forKey: "sidebarWidth")
        guard AppSettings(defaults: defaults).sidebarWidth == Self.defaultSidebarWidth else { return false }
        initial.setSidebarMode(.hidden)
        initial.setSidebarVerticalAlignment(.top)
        initial.setShowWindowlessApps(false)
        initial.setShowUngrouped(false)
        initial.setShowCreateGroup(false)
        let hidden = AppSettings(defaults: defaults)
        guard hidden.sidebarMode == .hidden, hidden.sidebarVerticalAlignment == .top,
              !hidden.showWindowlessApps, !hidden.showUngrouped, !hidden.showCreateGroup else { return false }
        initial.setSidebarVerticalAlignment(.bottom)
        guard AppSettings(defaults: defaults).sidebarVerticalAlignment == .bottom else { return false }
        defaults.set("invalid", forKey: "sidebarVerticalAlignment")
        defaults.set("invalid", forKey: "sidebarMode")
        guard AppSettings(defaults: defaults).sidebarVerticalAlignment == .center,
              AppSettings(defaults: defaults).sidebarMode == .always else { return false }
        defaults.set(16, forKey: "allWindowsKeyCode")
        defaults.set(17, forKey: "currentAppKeyCode")
        defaults.set("top", forKey: "sidebarPosition")
        let migratedTop = AppSettings(defaults: defaults)
        guard migratedTop.sidebarPosition == .right,
              defaults.string(forKey: "sidebarPosition") == SidebarPosition.right.rawValue else { return false }
        defaults.set("bottom", forKey: "sidebarPosition")
        defaults.set("icon", forKey: "sidebarItemDisplayMode")
        let bottom = AppSettings(defaults: defaults)
        guard bottom.sidebarPosition == .bottom,
              bottom.sidebarItemDisplayMode == .icon,
              defaults.string(forKey: "sidebarPosition") == SidebarPosition.bottom.rawValue else { return false }
        defaults.set("left", forKey: "sidebarPosition")
        let settings = AppSettings(defaults: defaults)
        settings.setLanguage(.ja)
        guard AppSettings(defaults: defaults).language == .ja,
              defaults.string(forKey: "language") == "ja" else { return false }
        defaults.set("unsupported", forKey: "language")
        guard AppSettings(defaults: defaults).language == .system else { return false }
        let custom = KeyboardShortcut(keyCode: 16, modifiers: [.maskControl, .maskAlternate], keyLabel: "Y")
        guard settings.sidebarShortcut == .sidebar,
              !settings.setShortcut(.sidebar, target: .allWindows),
              !settings.setShortcut(.allWindows, target: .sidebar),
              settings.setShortcut(custom, target: .sidebar),
              AppSettings(defaults: defaults).sidebarShortcut == custom,
              !settings.setShortcut(custom, target: .currentApp) else { return false }
        settings.disableSidebarShortcut()
        guard settings.sidebarShortcut == nil,
              AppSettings(defaults: defaults).sidebarShortcut == nil else { return false }
        guard settings.setShortcut(.sidebar, target: .sidebar),
              AppSettings(defaults: defaults).sidebarShortcut == .sidebar else { return false }
        defaults.set(Data("invalid".utf8), forKey: "sidebarShortcut")
        guard AppSettings(defaults: defaults).sidebarShortcut == .sidebar else { return false }
        // Preserve an existing window shortcut that already uses the new sidebar default.
        defaults.set(try? JSONEncoder().encode(KeyboardShortcut.sidebar), forKey: "allWindowsShortcut")
        guard AppSettings(defaults: defaults).allWindowsShortcut == .sidebar,
              AppSettings(defaults: defaults).sidebarShortcut == nil else { return false }
        defaults.removeObject(forKey: "allWindowsShortcut")
        guard settings.allWindowsShortcut == .allWindows, settings.currentAppShortcut == .currentApp,
              !settings.setShortcut(.currentApp, target: .allWindows),
              settings.setShortcut(custom, target: .allWindows),
              AppSettings(defaults: defaults).allWindowsShortcut == custom,
              !settings.setShortcut(custom, target: .currentApp),
              settings.setShortcut(KeyboardShortcut(keyCode: 16, modifiers: .maskCommand, keyLabel: "Y"),
                                   target: .currentApp),
              AppSettings(defaults: defaults).currentAppShortcut.keyCode == 16 else { return false }
        // Corrupt or conflicting saved values fall back to the original shortcuts.
        defaults.set(try? JSONEncoder().encode(custom), forKey: "currentAppShortcut")
        guard AppSettings(defaults: defaults).allWindowsShortcut == .allWindows,
              AppSettings(defaults: defaults).currentAppShortcut == .currentApp else { return false }
        defaults.set(Data("invalid".utf8), forKey: "allWindowsShortcut")
        guard AppSettings(defaults: defaults).allWindowsShortcut == .allWindows else { return false }
        settings.resetShortcuts()
        return AppSettings(defaults: defaults).allWindowsShortcut == .allWindows
            && AppSettings(defaults: defaults).currentAppShortcut == .currentApp
            && AppSettings(defaults: defaults).sidebarShortcut == .sidebar
            && settings.sidebarPosition == .left
            && settings.sidebarItemDisplayMode == .icon
            && defaults.string(forKey: "sidebarPosition") == SidebarPosition.left.rawValue
    }

    private static func searchShortcutSelfCheck() -> Bool {
        let suite = "OpenContexts.search-shortcut-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }
        func check(_ passed: Bool, _ message: String) -> Bool {
            if !passed {
                FileHandle.standardError.write(Data("AppSettings.selfCheck assertion failed: \(message)\n".utf8))
            }
            return passed
        }
        let settings = AppSettings(defaults: defaults)
        guard check(!settings.searchShortcutEnabled && settings.searchShortcut == .search
                  && settings.activeSearchShortcut == nil, "search must default to disabled") else { return false }
        settings.setSearchShortcutEnabled(true)
        guard check(AppSettings(defaults: defaults).searchShortcutEnabled
                  && settings.activeSearchShortcut == .search, "enabled search must persist and become active") else { return false }
        let custom = KeyboardShortcut(keyCode: 16, modifiers: [.maskControl, .maskAlternate], keyLabel: "Y")
        guard check(settings.setShortcut(custom, target: .search)
                  && AppSettings(defaults: defaults).searchShortcut == custom, "custom search shortcut must persist") else { return false }
        settings.setSearchShortcutEnabled(false)
        guard check(settings.activeSearchShortcut == nil && AppSettings(defaults: defaults).searchShortcut == custom,
                    "disabling must preserve custom shortcut") else { return false }
        settings.setSearchShortcutEnabled(true)
        guard check(settings.activeSearchShortcut == custom, "reenabling must restore custom shortcut") else { return false }
        settings.resetShortcuts()
        guard check(settings.searchShortcut == .search && settings.searchShortcutEnabled
                  && AppSettings(defaults: defaults).activeSearchShortcut == .search
                  && defaults.object(forKey: "searchShortcut") == nil, "reset must restore shortcut and preserve enabled state") else { return false }
        settings.setSearchShortcutEnabled(false)
        settings.resetShortcuts()
        guard check(!AppSettings(defaults: defaults).searchShortcutEnabled,
                    "reset must preserve disabled state"),
              check(settings.setShortcut(.search, target: .allWindows),
                    "disabled search must not reserve Option-Space") else { return false }
        settings.setSearchShortcutEnabled(true)
        guard check(settings.searchShortcutHasConflict && settings.activeSearchShortcut == nil
                  && AppSettings(defaults: defaults).activeSearchShortcut == nil,
                    "enabling conflicting search must expose conflict and stay inactive"),
              check(settings.setShortcut(.allWindows, target: .allWindows)
                  && !settings.searchShortcutHasConflict && settings.activeSearchShortcut == .search,
                    "resolving conflict must activate search"),
              check(!settings.setShortcut(.search, target: .currentApp)
                  && !settings.setShortcut(.search, target: .sidebar), "enabled search must reserve its shortcut"),
              check(!settings.setShortcut(.currentApp, target: .search),
                    "search must reject other active shortcuts"),
              check(!settings.setShortcut(KeyboardShortcut(keyCode: 49, modifiers: [], keyLabel: "Space"),
                                          target: .groupMode), "group mode must not reuse the search key") else { return false }
        return true
    }
}
