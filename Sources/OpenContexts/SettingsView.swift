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
        guard initial.sidebarMode == .always, initial.sidebarVerticalAlignment == .center,
              initial.showUngrouped, initial.showCreateGroup,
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
        initial.setShowUngrouped(false)
        initial.setShowCreateGroup(false)
        let hidden = AppSettings(defaults: defaults)
        guard hidden.sidebarMode == .hidden, hidden.sidebarVerticalAlignment == .top,
              !hidden.showUngrouped, !hidden.showCreateGroup else { return false }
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

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case sidebar = "Sidebar"
    case shortcuts = "Shortcuts"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .sidebar: "sidebar.left"
        case .shortcuts: "keyboard"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var windowService: WindowService
    @ObservedObject var groupStore: GroupStore
    @ObservedObject var shortcuts: ShortcutController
    @ObservedObject var launchAtLogin: LaunchAtLoginController
    @State private var page: SettingsPage = .general

    private var language: AppLanguage { settings.language }

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $page) {
                navigationItem(.general)
                Section(L10n.text("Features", language: language)) {
                    navigationItem(.sidebar)
                    navigationItem(.shortcuts)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 170)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    switch page {
                    case .general: generalSettings
                    case .sidebar: sidebarSettings
                    case .shortcuts: shortcutSettings
                    }
                }
                .padding(30)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .font(.system(size: 13))
        .tint(Color(nsColor: appAccentColor))
        .frame(width: 840, height: 600)
        .onChange(of: page) { _ in shortcuts.cancelRecording() }
        .onDisappear { shortcuts.cancelRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            shortcuts.cancelRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private func navigationItem(_ destination: SettingsPage) -> some View {
        Label(L10n.text(destination.rawValue, language: language), systemImage: destination.symbol)
            .font(.system(size: 14))
            .padding(.vertical, 5)
            .tag(destination)
    }

    private func settingsRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(L10n.text(title, language: language) + ":")
                .multilineTextAlignment(.trailing)
                .frame(width: 130, alignment: .trailing)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var generalSettings: some View {
        Group {
            settingsRow("Window switcher") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.text("Enable window switcher groups", language: language), isOn: Binding(
                        get: { settings.switcherGroupsEnabled }, set: settings.setSwitcherGroupsEnabled
                    ))
                    Toggle(L10n.text("Open switcher in group mode", language: language), isOn: Binding(
                        get: { settings.startsInGroupMode }, set: settings.setStartsInGroupMode
                    ))
                    .disabled(!settings.switcherGroupsEnabled)
                    Toggle(L10n.text("Show windows from all desktops", language: language), isOn: Binding(
                        get: { settings.showWindowsFromAllDesktops }, set: settings.setShowWindowsFromAllDesktops
                    ))
                    Text(L10n.text("The current desktop comes first in recent order. Other desktops stay grouped in a stable order.", language: language))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
            }
            settingsRow("Show switcher on") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L10n.text("Show switcher on", language: language), selection: Binding(
                        get: { settings.switcherDisplayMode }, set: settings.setSwitcherDisplayMode
                    )) {
                        ForEach(SwitcherDisplayMode.allCases) { mode in
                            Text(mode.title(language)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    if let caption = settings.switcherDisplayMode.caption(language) {
                        Text(caption).foregroundStyle(.secondary)
                    }
                }
            }
            settingsRow("Window search") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.text("Open the switcher with a shortcut to search", language: language), isOn: Binding(
                        get: { settings.searchShortcutEnabled }, set: settings.setSearchShortcutEnabled
                    ))
                    Text(L10n.format("Press %@, type to filter, then press Return to switch. Esc cancels.",
                                     settings.searchShortcut.display, language: language))
                        .foregroundStyle(.secondary)
                    if settings.searchShortcutEnabled, settings.searchShortcutHasConflict {
                        Text(L10n.text("This shortcut is already in use. Change it in Shortcuts.", language: language))
                            .foregroundStyle(.red)
                    }
                }
                .toggleStyle(.checkbox)
            }
            settingsRow("Menu bar") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.text("Hide menu bar icon", language: language), isOn: Binding(
                        get: { settings.hideMenuBarIcon }, set: settings.setHideMenuBarIcon
                    ))
                    Text(L10n.text("While the icon is hidden, open OpenContexts again from Applications or Spotlight to show Settings.",
                                   language: language))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.checkbox)
            }
            settingsRow("Startup") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.text("Open at login", language: language), isOn: Binding(
                        get: { launchAtLogin.state.isOn }, set: launchAtLogin.setEnabled
                    ))
                    if launchAtLogin.state.needsApproval {
                        Text(L10n.text("Allow OpenContexts in System Settings to finish turning this on.", language: language))
                            .foregroundStyle(.secondary)
                        Button(L10n.text("Open System Settings", language: language)) {
                            launchAtLogin.openSystemSettings()
                        }
                    }
                    if let error = launchAtLogin.state.errorDescription {
                        Text(L10n.format("Could not change the login setting: %@", error, language: language))
                            .foregroundStyle(.red)
                    }
                }
                .toggleStyle(.checkbox)
            }
            settingsRow("Language") {
                Picker(L10n.text("Language", language: language), selection: Binding(
                    get: { settings.language }, set: settings.setLanguage
                )) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(option == .system ? L10n.text("System", language: language) : option.name).tag(option)
                    }
                }
                .labelsHidden()
                .frame(width: 200)
            }
            settingsRow("Accessibility") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text(windowService.hasAccessibility ? "Granted" : "Not granted", language: language))
                        Button(L10n.text("Accessibility Settings…", language: language)) {
                            AccessibilitySettings.open(language: language)
                        }
                    }
                    if !windowService.hasAccessibility {
                        Text(AccessibilitySettings.instructions(language: language))
                            .foregroundStyle(.secondary)
                    } else if windowService.hasCompletedInitialScan &&
                                !windowService.windows.contains(where: { $0.processID != ProcessInfo.processInfo.processIdentifier }) {
                        Text(L10n.text("No other windows detected. If other apps have open windows, turn access off and on again for OpenContexts.", language: language))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            settingsRow("Global shortcuts") {
                HStack {
                    Text(L10n.text(shortcuts.isRunning ? "Running" : "Not running", language: language))
                    if windowService.hasAccessibility && !shortcuts.isRunning {
                        Button(L10n.text("Retry", language: language)) { _ = shortcuts.start() }
                    }
                }
            }
            if let detail = groupStore.persistenceErrorDetail,
               let operation = groupStore.persistenceErrorOperation {
                settingsRow("Groups") {
                    Text(L10n.format(operation == .read ? "Could not read group data: %@" : "Could not save group data: %@",
                                     detail, language: language))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var sidebarSettings: some View {
        Group {
            settingsRow("Sidebar") {
                Picker(L10n.text("Sidebar", language: language), selection: Binding(
                    get: { settings.sidebarMode }, set: settings.setSidebarMode
                )) {
                    ForEach(SidebarVisibilityMode.allCases) { mode in
                        Text(mode.title(language)).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            settingsRow("Sidebar position") {
                Picker(L10n.text("Sidebar position", language: language), selection: Binding(
                    get: { settings.sidebarPosition }, set: settings.setSidebarPosition
                )) {
                    ForEach(SidebarPosition.allCases) { position in
                        Text(position.title(language)).tag(position)
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            if settings.sidebarPosition != .bottom {
                settingsRow("Vertical alignment") {
                    Picker(L10n.text("Vertical alignment", language: language), selection: Binding(
                        get: { settings.sidebarVerticalAlignment }, set: settings.setSidebarVerticalAlignment
                    )) {
                        ForEach(SidebarVerticalAlignment.allCases) { alignment in
                            Text(alignment.title(language)).tag(alignment)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                }
            }
            settingsRow("Display") {
                Picker(L10n.text("Display", language: language), selection: Binding(
                    get: { settings.sidebarItemDisplayMode }, set: settings.setSidebarItemDisplayMode
                )) {
                    ForEach(SidebarItemDisplayMode.allCases) { mode in
                        Text(mode.title(language)).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
            }
            if settings.sidebarPosition != .bottom {
                settingsRow("Sidebar width") {
                    HStack(spacing: 12) {
                        SidebarWidthSlider(
                            value: Binding(get: { settings.sidebarWidth }, set: settings.setSidebarWidth),
                            language: language
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        Button {
                            settings.setSidebarWidth(AppSettings.defaultSidebarWidth)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .help(L10n.text("Restore defaults", language: language))
                        .accessibilityLabel(L10n.text("Restore defaults", language: language))
                    }
                    .disabled(settings.sidebarItemDisplayMode == .icon)
                }
            }
            settingsRow("Groups") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(L10n.text("Show Ungrouped (hidden when empty)", language: language), isOn: Binding(
                        get: { settings.showUngrouped }, set: settings.setShowUngrouped
                    ))
                    Toggle(L10n.text("Show New Group button", language: language), isOn: Binding(
                        get: { settings.showCreateGroup }, set: settings.setShowCreateGroup
                    ))
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private var shortcutSettings: some View {
        Group {
            ForEach(ShortcutTarget.allCases, id: \.self) { target in
                settingsRow(target.title) {
                    HStack {
                        shortcutButton(target: target)
                        if target == .sidebar, settings.sidebarShortcut != nil {
                            Button(L10n.text("Disable", language: language)) {
                                shortcuts.cancelRecording()
                                settings.disableSidebarShortcut()
                            }
                        }
                        if target == .groupMode, settings.groupModeShortcut != nil {
                            Button(L10n.text("Restore defaults", language: language)) {
                                shortcuts.cancelRecording()
                                settings.resetGroupModeShortcut()
                            }
                        }
                    }
                    .disabled(target == .groupMode && !settings.switcherGroupsEnabled)
                }
            }
            settingsRow("Shortcuts") {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.text("Click a shortcut to record. Esc cancels; Shift switches backward.", language: language))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("Move the pointer into the sidebar and away, press its shortcut again or Esc to restore its visibility setting.", language: language))
                        .foregroundStyle(.secondary)
                    Button(L10n.text("Restore defaults", language: language)) {
                        shortcuts.cancelRecording()
                        settings.resetShortcuts()
                    }
                    if let error = shortcuts.recordingErrorKey {
                        Text(L10n.text(error, language: language)).foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private func shortcutButton(target: ShortcutTarget) -> some View {
        let recording = shortcuts.recordingTarget == target
        let display = settings.shortcut(for: target)?.display
            ?? (target == .groupMode ? "← / →" : L10n.text("Off", language: language))
        return Button(recording ? L10n.text("Press shortcut…", language: language) : display) {
            if recording {
                shortcuts.cancelRecording()
            } else {
                shortcuts.beginRecording(target: target) { shortcut in
                    settings.setShortcut(shortcut, target: target)
                }
            }
        }
        .accessibilityLabel(L10n.text(target.title, language: language))
        .accessibilityValue(recording ? L10n.text("Press shortcut…", language: language) : display)
    }

    @MainActor
    static func selfCheck() -> Bool {
        let suite = "OpenContexts.settings-layout-check.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let service = WindowService()
        let groups = GroupStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suite).json"))
        let shortcuts = ShortcutController()
        let launchAtLogin = LaunchAtLoginController(registry: LaunchAtLoginController.SelfCheckRegistry())
        func sliders(in view: NSView) -> [NSSlider] {
            (view as? NSSlider).map { [$0] } ?? view.subviews.flatMap { sliders(in: $0) }
        }
        for page in SettingsPage.allCases {
            for position in SidebarPosition.allCases {
                settings.setSidebarPosition(position)
                var view = Self(settings: settings, windowService: service, groupStore: groups,
                                shortcuts: shortcuts, launchAtLogin: launchAtLogin)
                view._page = State(initialValue: page)
                let host = NSHostingView(rootView: view)
                host.frame = NSRect(x: 0, y: 0, width: 840, height: 600)
                host.layoutSubtreeIfNeeded()
                let controls = sliders(in: host)
                let showsWidth = page == .sidebar && position != .bottom
                guard controls.count == (showsWidth ? 1 : 0) else { return false }
                if let slider = controls.first {
                    guard slider.doubleValue == AppSettings.defaultSidebarWidth,
                          slider.frame.width > 100 else { return false }
                }
            }
        }
        return true
    }
}

struct SidebarWidthSlider: NSViewRepresentable {
    @Binding var value: Double
    var language: AppLanguage

    func makeCoordinator() -> Coordinator { Coordinator(value: $value) }

    func makeNSView(context: Context) -> NSSlider { makeControl(coordinator: context.coordinator) }

    private func makeControl(coordinator: Coordinator) -> NSSlider {
        let slider = NSSlider(frame: .zero)
        slider.cell = WidthSliderCell()
        slider.minValue = AppSettings.sidebarWidthRange.lowerBound
        slider.maxValue = AppSettings.sidebarWidthRange.upperBound
        slider.doubleValue = value
        slider.isContinuous = true
        slider.target = coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.setAccessibilityLabel(L10n.text("Sidebar width", language: language))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        slider.doubleValue = value
        slider.isEnabled = context.environment.isEnabled
        slider.setAccessibilityLabel(L10n.text("Sidebar width", language: language))
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>
        init(value: Binding<Double>) { self.value = value }

        @objc func changed(_ slider: NSSlider) { value.wrappedValue = slider.doubleValue.rounded() }
    }

    private final class WidthSliderCell: NSSliderCell {
        override func drawBar(inside rect: NSRect, flipped: Bool) {
            let knob = knobRect(flipped: flipped)
            let track = NSRect(x: rect.minX + knob.width / 2, y: knob.midY - 4,
                               width: max(0, rect.width - knob.width), height: 8)
            appAccentColor.withAlphaComponent(isEnabled ? 0.18 : 0.08).setFill()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
            let filled = NSRect(x: track.minX, y: track.minY,
                                width: min(max(0, knob.midX - track.minX), track.width), height: track.height)
            appAccentColor.withAlphaComponent(isEnabled ? 1 : 0.3).setFill()
            NSBezierPath(roundedRect: filled, xRadius: 4, yRadius: 4).fill()
        }

        override func drawKnob(_ knobRect: NSRect) {
            let knob = NSBezierPath(ovalIn: NSRect(x: knobRect.midX - 8, y: knobRect.midY - 8, width: 16, height: 16))
            NSColor.windowBackgroundColor.setFill()
            knob.fill()
            appAccentColor.withAlphaComponent(isEnabled ? 1 : 0.3).setStroke()
            knob.lineWidth = 2
            knob.stroke()
        }
    }

    static func selfCheck() -> Bool {
        var width = AppSettings.defaultSidebarWidth
        let view = Self(value: Binding(get: { width }, set: { width = $0 }), language: .zh)
        let coordinator = view.makeCoordinator()
        let slider = view.makeControl(coordinator: coordinator)
        guard slider.isContinuous, slider.numberOfTickMarks == 0,
              slider.accessibilityLabel() == "侧边栏宽度" else { return false }
        for value in [94.0, 188.4, 376.0] {
            slider.doubleValue = value
            guard slider.sendAction(slider.action, to: slider.target), width == value.rounded() else { return false }
        }
        slider.doubleValue = AppSettings.defaultSidebarWidth
        slider.appearance = NSAppearance(named: .aqua)
        for height in [20.0, 28.0] {
            slider.frame = NSRect(x: 0, y: 0, width: 400, height: height)
            guard let bitmap = slider.bitmapImageRepForCachingDisplay(in: slider.bounds),
                  let cell = slider.cell as? NSSliderCell else { return false }
            slider.cacheDisplay(in: slider.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / slider.bounds.width
            func blueCenter(at x: CGFloat) -> Double? {
                let rows = (0..<bitmap.pixelsHigh).filter { y in
                    guard let color = bitmap.colorAt(x: Int(x * scale), y: y)?.usingColorSpace(.sRGB) else { return false }
                    return color.blueComponent > 0.8 && color.redComponent < 0.5 && color.greenComponent < 0.75
                }
                guard let first = rows.first, let last = rows.last else { return nil }
                return Double(first + last) / 2
            }
            guard let trackCenter = blueCenter(at: 30),
                  let knobCenter = blueCenter(at: cell.knobRect(flipped: slider.isFlipped).midX),
                  abs(trackCenter - knobCenter) <= 1 else { return false }
        }
        return true
    }
}
