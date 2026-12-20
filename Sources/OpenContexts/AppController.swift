import AppKit
import Combine
import OpenContextsCore
import Sparkle
import SwiftUI

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let settingsWindowID = "local:settings"
    private let windowService = WindowService()
    private let groupStore = GroupStore()
    private let shortcuts = ShortcutController()
    private let settings = AppSettings()
    private lazy var launchAtLogin = LaunchAtLoginController()
    private lazy var installedApps = InstalledApps.load()
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    private var sidebars: [CGDirectDisplayID: SidebarPanel] = [:]
    private var switchers: [CGDirectDisplayID: SwitcherPanel] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?

    private var session: SwitcherSession?
    private var switcherAnchorDisplayID: CGDirectDisplayID?
    private var didRestoreGroups = false
    private var searchDismissMonitors: [Any] = []
    private var searchDismissObserver: NSObjectProtocol?
    private var searchSessionID: UUID?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureMenuBar()
        configureShortcuts()
        observeState()
        rebuildPanels()
        windowService.restoreHiddenWindowHistory()
        windowService.setIncludeAllSpaces(settings.showWindowsFromAllDesktops)
        windowService.start()
        if !windowService.hasAccessibility { showSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopSearchDismissal()
        shortcuts.stop()
        windowService.saveHiddenWindowHistory()
        windowService.stop()
        sidebars.values.forEach { $0.close() }
        switchers.values.forEach { $0.close() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func configureShortcuts() {
        applyShortcutSettings()
        shortcuts.canBegin = { [weak self] currentAppOnly in
            guard let self else { return false }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let hasWindows = self.windowService.windows.contains {
                (self.settings.showWindowsFromAllDesktops || $0.isOnCurrentSpace)
                    && (!currentAppOnly || $0.processID == pid)
            }
            return hasWindows || (!currentAppOnly && self.settings.launchOnNoWindowMatch)
        }
        shortcuts.onAction = { [weak self] action in self?.handle(action) }
        shortcuts.canDismissSidebar = { [weak self] in
            self?.sidebars.values.contains(where: { $0.canDismissShortcut }) == true
        }
    }

    private func observeState() {
        windowService.$windows.sink { [weak self] windows in
            guard let self else { return }
            if self.windowService.hasCompletedInitialScan && !self.didRestoreGroups {
                self.didRestoreGroups = true
                self.groupStore.reconcile(windows)
            } else {
                self.groupStore.updateLiveWindows(windows)
            }
            DispatchQueue.main.async { [weak self] in
                self?.updateSidebars()
                self?.refreshVisibleSwitcher()
            }
        }.store(in: &cancellables)

        windowService.$windowlessApps.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateSidebars()
        }.store(in: &cancellables)

        windowService.$fullscreenScreenIDs.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateSidebars() }
        }
            .store(in: &cancellables)

        windowService.$appBadges.removeDuplicates().sink { [weak self] badges in
            self?.sidebars.values.forEach { $0.updateBadges(badges) }
        }.store(in: &cancellables)

        windowService.$focusedWindowID.removeDuplicates().sink { [weak self] id in
            self?.sidebars.values.forEach { $0.updateFocusedWindow(id) }
        }.store(in: &cancellables)

        windowService.$hasAccessibility.removeDuplicates().sink { [weak self] trusted in
            guard let self else { return }
            if trusted { _ = self.shortcuts.start() } else { self.shortcuts.stop() }
        }.store(in: &cancellables)

        groupStore.$revision.dropFirst().sink { [weak self] _ in
            self?.updateSidebars()
            self?.refreshVisibleSwitcher()
        }
            .store(in: &cancellables)

        // objectWillChange fires before the new value is stored, so read settings on the next turn.
        settings.objectWillChange.sink { [weak self] _ in
            let previousSwitcherDisplayMode = self?.settings.switcherDisplayMode
            DispatchQueue.main.async {
                self?.updateSidebars()
                self?.configureMenuBar()
                if let self {
                    if previousSwitcherDisplayMode != self.settings.switcherDisplayMode {
                        self.switcherAnchorDisplayID = nil
                    }
                    self.applyShortcutSettings()
                    self.windowService.setIncludeAllSpaces(self.settings.showWindowsFromAllDesktops)
                    if self.settings.sidebarShortcut == nil { self.dismissSidebar() }
                    self.settingsWindow?.title = L10n.text("OpenContexts Settings", language: self.settings.language)
                    self.refreshVisibleSwitcher()
                }
            }
        }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.rebuildPanels() }
            .store(in: &cancellables)
    }

    private func rebuildPanels() {
        sidebars.values.forEach { $0.close() }
        switchers.values.forEach { $0.close() }
        sidebars = [:]
        switchers = [:]

        for screen in NSScreen.screens {
            let id = Self.displayID(for: screen)
            sidebars[id] = SidebarPanel(
                screen: screen,
                onActivate: { [weak self] in self?.windowService.activate($0) },
                onReopen: { [weak self] in self?.windowService.reopen($0) },
                canCloseWindow: { [weak self] in self?.windowService.canClose($0) ?? false },
                onCloseWindow: { [weak self] in self?.windowService.close($0) },
                windowPinPosition: { [weak self] in self?.groupStore.pinPosition(id: $0) },
                onTogglePin: { [weak self] in self?.groupStore.togglePin(id: $0) },
                onMoveWindow: { [weak self] id, groupID, beforeID, order in
                    self?.groupStore.moveWindow(id: id, to: groupID, before: beforeID,
                                                visibleOrderByGroup: order)
                },
                onMoveGroup: { [weak self] id, beforeID in
                    self?.groupStore.moveGroup(id: id, before: beforeID)
                },
                onCreateGroup: { [weak self] in self?.groupStore.createGroup(name: $0) },
                onRenameGroup: { [weak self] id, name in self?.groupStore.renameGroup(id: id, name: name) },
                onDeleteGroup: { [weak self] in self?.groupStore.deleteGroup(id: $0) }
            )
            switchers[id] = SwitcherPanel(
                screen: screen,
                onActivate: { [weak self] id in self?.finishSwitcher(activating: id) },
                onSelect: { [weak self] id in self?.selectSwitcherWindow(id: id) },
                onSelectGroup: { [weak self] id in self?.changeSwitcherGroup(to: id) },
                onToggleGroups: { [weak self] in self?.toggleSwitcherGroups() }
            )
        }
        updateSidebars()
        updateSwitchers(resetHover: true)
    }

    private func updateSidebars() {
        let windowsByGroup = Dictionary(uniqueKeysWithValues: groupStore.groups.map {
            ($0.id, groupStore.windows(in: $0.id).filter(\.isOnCurrentSpace))
        })
        for (id, panel) in sidebars {
            panel.update(
                groups: groupStore.groups,
                windowsByGroup: windowsByGroup,
                windowlessApps: settings.showWindowlessApps ? windowService.windowlessApps : [],
                alwaysVisible: settings.sidebarMode == .always,
                fullscreen: windowService.fullscreenScreenIDs.contains(id),
                enabled: settings.sidebarMode != .hidden,
                showUngrouped: settings.showUngrouped,
                showCreateGroup: settings.showCreateGroup,
                verticalAlignment: settings.sidebarVerticalAlignment,
                sidebarWidth: CGFloat(settings.sidebarWidth),
                position: settings.sidebarPosition,
                itemDisplayMode: settings.sidebarItemDisplayMode,
                language: settings.language
            )
            panel.updateBadges(windowService.appBadges)
            panel.updateFocusedWindow(windowService.focusedWindowID)
        }
    }

    private func applyShortcutSettings() {
        shortcuts.configure(allWindows: settings.allWindowsShortcut, currentApp: settings.currentAppShortcut,
                            sidebar: settings.sidebarShortcut, search: settings.activeSearchShortcut,
                            groupMode: settings.groupModeShortcut, switcherGroupsEnabled: settings.switcherGroupsEnabled)
    }

    private var groupAssignments: [String: String]? {
        settings.switcherGroupsEnabled ? groupStore.groupIDsByWindowID : nil
    }

    private func launchCandidates(for query: String) -> [WindowSearch.Match] {
        let launchTitle = L10n.text("Launch", language: settings.language)
        return installedApps.compactMap { app in
            guard let match = WindowSearch.matchName(app.name, query: query) else { return nil }
            let window = WindowInfo(id: "\(SwitcherSession.launchIDPrefix)\(app.bundleID)",
                                    appID: app.bundleID,
                                    appName: app.name,
                                    title: launchTitle,
                                    processID: 0)
            return WindowSearch.Match(window: window,
                                      appRanges: match.ranges,
                                      titleRanges: [],
                                      score: match.score)
        }
        .sorted { $0.rank > $1.rank }
    }

    private var availableSwitcherGroupIDs: [String] {
        groupStore.groups.map(\.id).filter { session?.groupCounts[$0] != nil }
    }

    private func toggleSwitcherGroups() {
        guard let session else { return }
        if session.groupID != nil {
            changeSwitcherGroup(to: nil)
        } else if let groupID = session.selectedWindowID.flatMap({ session.groupIDs[$0] })
                    ?? windowService.focusedWindowID.flatMap({ session.groupIDs[$0] })
                    ?? availableSwitcherGroupIDs.first {
            changeSwitcherGroup(to: groupID)
        }
    }

    private func changeSwitcherGroup(to groupID: String?) {
        guard settings.switcherGroupsEnabled, session?.changeGroup(to: groupID) == true else { return }
        updateSwitchers(resetHover: true)
    }

    private func handle(_ action: SwitcherAction) {
        windowService.cancelActivation()
        switch action {
        case .toggleSidebar:
            finishSwitcher(activating: nil)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                    ?? NSScreen.main,
                  let panel = sidebars[Self.displayID(for: screen)] else { return }
            let expanded = !panel.isShortcutExpanded
            dismissSidebar()
            panel.setShortcutExpanded(expanded)
        case .dismissSidebar:
            dismissSidebar()
        case .beginSearch:
            beginSwitcher(currentAppOnly: false, reverse: false, searchSession: true)
        case let .begin(currentAppOnly, reverse):
            beginSwitcher(currentAppOnly: currentAppOnly, reverse: reverse, searchSession: false)
        case let .step(amount):
            session?.step(amount)
            updateSwitchers(resetHover: true)
        case let .groupArrow(direction, shifted):
            if let switchingGroupID = session?.groupID {
                if shifted {
                    if settings.groupModeShortcut == nil { changeSwitcherGroup(to: nil) }
                } else {
                    let groups = availableSwitcherGroupIDs
                    guard !groups.isEmpty else { return }
                    let index = groups.firstIndex(of: switchingGroupID).map {
                        ($0 + direction + groups.count) % groups.count
                    } ?? (direction < 0 ? groups.count - 1 : 0)
                    changeSwitcherGroup(to: groups[index])
                }
            } else if !shifted, settings.groupModeShortcut == nil {
                toggleSwitcherGroups()
            }
        case .toggleGroups:
            toggleSwitcherGroups()
        case let .search(query):
            session?.search(query)
            updateSwitchers(resetHover: true)
        case .commit:
            finishSwitcher(activating: session?.selectedWindowID)
        case .cancel:
            finishSwitcher(activating: nil)
        }
    }

    private func beginSwitcher(currentAppOnly: Bool, reverse: Bool, searchSession: Bool) {
        stopSearchDismissal()
        dismissSidebar()
        let pid = currentAppOnly ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        guard !currentAppOnly || pid != nil else { finishSwitcher(activating: nil); return }
        let launchProvider: SwitcherSession.LaunchCandidateProvider? =
            (!currentAppOnly && settings.launchOnNoWindowMatch)
                ? { [weak self] query in self?.launchCandidates(for: query) ?? [] }
                : nil
        session = SwitcherSession(windows: windowService.windows, processID: pid,
                                  allSpaces: settings.showWindowsFromAllDesktops,
                                  assignments: groupAssignments, startsInGroupMode: settings.startsInGroupMode,
                                  focusedID: windowService.focusedWindowID, reverse: reverse,
                                  launchCandidateProvider: launchProvider)
        guard session != nil else { finishSwitcher(activating: nil); return }
        switcherAnchorDisplayID = nil
        if searchSession { startSearchDismissal() }
        updateSwitchers(resetHover: true)
    }

    private func startSearchDismissal() {
        let sessionID = UUID()
        searchSessionID = sessionID
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            DispatchQueue.main.async { self?.dismissSearchSession(sessionID) }
        }) { searchDismissMonitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            if !(event.window is SwitcherPanel) {
                DispatchQueue.main.async { self?.dismissSearchSession(sessionID) }
            }
            return event
        }) { searchDismissMonitors.append(monitor) }
        searchDismissObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.dismissSearchSession(sessionID) }
        }
    }

    private func dismissSearchSession(_ sessionID: UUID) {
        guard searchSessionID == sessionID else { return }
        finishSwitcher(activating: nil)
    }

    private func stopSearchDismissal() {
        searchDismissMonitors.forEach(NSEvent.removeMonitor)
        searchDismissMonitors = []
        if let searchDismissObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(searchDismissObserver)
        }
        searchDismissObserver = nil
        searchSessionID = nil
    }

    private func refreshVisibleSwitcher() {
        guard session != nil else { return }
        guard session?.refresh(windows: windowService.windows, allSpaces: settings.showWindowsFromAllDesktops,
                               assignments: groupAssignments) == true else {
            finishSwitcher(activating: nil)
            return
        }
        updateSwitchers()
    }

    private func dismissSidebar() {
        sidebars.values.filter { $0.isShortcutExpanded }.forEach { $0.setShortcutExpanded(false) }
    }

    private func selectSwitcherWindow(id: String) {
        guard session?.select(id: id) == true else { return }
        updateSwitchers()
    }

    private func switcherTargetDisplayIDs() -> Set<CGDirectDisplayID> {
        let displays = NSScreen.screens.map(Self.displayID)
        let mode = settings.switcherDisplayMode
        if mode.usesAnchorDisplay {
            if switcherAnchorDisplayID.map(displays.contains) != true {
                switcherAnchorDisplayID = currentFocusedDisplayID() ?? displays.first
            }
        } else {
            switcherAnchorDisplayID = nil
        }
        return Set(mode.targetDisplays(from: displays, anchor: switcherAnchorDisplayID))
    }

    private func currentFocusedDisplayID() -> CGDirectDisplayID? {
        let displays = NSScreen.screens.map(Self.displayID).map { (id: $0, bounds: CGDisplayBounds($0)) }
        return SwitcherDisplayMode.focusedDisplay(windowFrame: windowService.frontmostWindowFrame(), in: displays)
    }

    private func updateSwitchers(resetHover: Bool = false) {
        guard let session else { return }
        let scope = switcherGroupScope(session)
        let targets = switcherTargetDisplayIDs()
        for (id, panel) in switchers {
            guard targets.contains(id) else { panel.hideSwitcher(); continue }
            let isPresented = panel.isVisible
            panel.update(results: session.results, selectedIndex: session.selectedIndex, resetHover: resetHover || !isPresented,
                         groupBySpace: settings.showWindowsFromAllDesktops,
                         query: session.query,
                         totalWindowCount: max(session.windowCount, session.results.count),
                         language: settings.language,
                         searchFocused: searchSessionID != nil, scope: scope)
            if !isPresented { panel.present() }
        }
    }

    private func switcherGroupScope(_ session: SwitcherSession) -> SwitcherPanel.GroupScope? {
        guard settings.switcherGroupsEnabled else { return nil }
        let groups = groupStore.groups.filter {
            $0.id != GroupStore.ungroupedID || session.groupCounts[$0.id, default: 0] > 0
        }
        let names = Dictionary(uniqueKeysWithValues: groups.filter { $0.id != GroupStore.ungroupedID }
            .map { ($0.id, $0.name) })
        return SwitcherPanel.GroupScope(
            selectedID: session.groupID,
            tabs: groups.map { SwitcherPanel.GroupTab(group: $0, count: session.groupCounts[$0.id, default: 0]) },
            windowGroupNames: session.groupIDs.compactMapValues { names[$0] },
            shortcut: settings.groupModeShortcut?.display
        )
    }

    private func finishSwitcher(activating id: String?) {
        stopSearchDismissal()
        session = nil
        shortcuts.resetState()
        switchers.values.forEach { $0.hideSwitcher() }
        switcherAnchorDisplayID = nil
        if let id {
            if id.hasPrefix(SwitcherSession.launchIDPrefix) {
                windowService.launch(bundleIdentifier: String(id.dropFirst(SwitcherSession.launchIDPrefix.count)))
            } else {
                windowService.activate(id)
            }
        }
    }

    private func configureMenuBar() {
        if settings.hideMenuBarIcon {
            if let statusItem {
                NSStatusBar.system.removeStatusItem(statusItem)
                self.statusItem = nil
            }
            return
        }

        let item = statusItem ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "OpenContexts")
        image?.size = NSSize(width: 18, height: 18)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.setAccessibilityLabel("OpenContexts")
        let menu = NSMenu()
        menu.addItem(withTitle: L10n.text("Settings…", language: settings.language), action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: L10n.text("Check for Updates…", language: settings.language), action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
            .target = updaterController
        menu.addItem(withTitle: L10n.text("Accessibility Settings…", language: settings.language), action: #selector(requestAccessibility), keyEquivalent: "")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: L10n.text("Quit OpenContexts", language: settings.language), action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
        statusItem = item
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(
                settings: settings,
                windowService: windowService,
                groupStore: groupStore,
                shortcuts: shortcuts,
                launchAtLogin: launchAtLogin
            ))
            let window = NSWindow(contentViewController: controller)
            window.title = L10n.text("OpenContexts Settings", language: settings.language)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        } else {
            launchAtLogin.refresh()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        if let settingsWindow {
            windowService.registerLocalWindow(settingsWindow, id: Self.settingsWindowID)
        }
    }

    @objc private func requestAccessibility() {
        AccessibilitySettings.open(language: settings.language)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        shortcuts.cancelRecording()
        windowService.unregisterLocalWindow(id: Self.settingsWindowID)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        shortcuts.cancelRecording()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        windowService.registerLocalWindow(window, id: Self.settingsWindowID)
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
