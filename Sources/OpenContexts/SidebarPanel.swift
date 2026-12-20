import AppKit
import OpenContextsCore
import QuartzCore

@MainActor
final class SidebarPanel: NSPanel, NSMenuDelegate {
    typealias WindowMove = (_ id: String, _ groupID: String, _ beforeWindowID: String?,
                            _ visibleOrderByGroup: [String: [String]]) -> Void
    typealias GroupMove = (_ id: String, _ beforeGroupID: String?) -> Void

    private var sidebarWidth = CGFloat(AppSettings.defaultSidebarWidth)
    private let edgeWidth: CGFloat = 8
    private let rootView = NSView()
    private let effect = NSVisualEffectView()
    private let scroll = NSScrollView()
    private let stack = SidebarStackView()
    private let onReopen: (RunningApp) -> Void
    private let onActivate: (String) -> Void
    private let canCloseWindow: (String) -> Bool
    private let onCloseWindow: (String) -> Void
    private let windowPinPosition: (String) -> Int?
    private let onTogglePin: (String) -> Void
    private let onMoveWindow: WindowMove
    private let onMoveGroup: GroupMove
    private let onCreateGroup: (String) -> Void
    private let onRenameGroup: (String, String) -> Void
    private let onDeleteGroup: (String) -> Void
    private let displayScreen: NSScreen
    private var alwaysVisible = false
    private var fullscreen = false
    private var enabled = true
    private var showUngrouped = true
    private var showCreateGroup = true
    private var hasVisibleContent = true
    private var verticalAlignment: SidebarVerticalAlignment = .center
    private var position: SidebarPosition = .right
    private var itemDisplayMode: SidebarItemDisplayMode = .iconAndTitle
    private var language: AppLanguage = .system
    private var hoverState = SidebarHoverState()
    private var hoverTimer: Timer?
    private var contextMenuOpen = false
    private var dragging = false
    private var sourceDragging = false
    private var destinationDragging = false
    private var originalRowOrder: [SidebarItemView]?
    private var renderedGroups: [WindowGroup] = []
    private var renderedApps: [RunningApp] = []
    private var renderedWindows: [String: [WindowInfo]] = [:]
    private var renderedPosition: SidebarPosition = .right
    private var renderedItemDisplayMode: SidebarItemDisplayMode = .iconAndTitle
    private var renderedLanguage: AppLanguage = .system
    private var naturalContentHeight: CGFloat = 52
    private var naturalContentWidth: CGFloat = 52
    private var pendingUpdate: PendingSidebarUpdate?
    private var iconRetryTasks: [String: Task<Void, Never>] = [:]
    private var iconRetrySchedules: [String: IconRetrySchedule] = [:]
    private var iconCache: [String: NSImage] = [:]
    private var renderedBadges: [String: String] = [:]
    private var focusedWindowID: String?
    private var positionConstraints: [NSLayoutConstraint] = []
    private var stackCrossAxisConstraint: NSLayoutConstraint?
    private var bottomItemWidthConstraints: [NSLayoutConstraint] = []
    private var previewDrop: SidebarDrop?

    private struct PendingSidebarUpdate {
        let groups: [WindowGroup]
        let windowlessApps: [RunningApp]
        let windowsByGroup: [String: [WindowInfo]]
        let alwaysVisible: Bool
        let fullscreen: Bool
        let enabled: Bool
        let showUngrouped: Bool
        let showCreateGroup: Bool
        let verticalAlignment: SidebarVerticalAlignment
        let sidebarWidth: CGFloat
        let position: SidebarPosition
        let itemDisplayMode: SidebarItemDisplayMode
        let language: AppLanguage
    }

    private enum SidebarDrop: Equatable {
        case window(id: String, groupID: String, beforeWindowID: String?)
        case group(id: String, beforeGroupID: String?)
    }

    init(screen: NSScreen, onActivate: @escaping (String) -> Void,
         onReopen: @escaping (RunningApp) -> Void,
         canCloseWindow: @escaping (String) -> Bool, onCloseWindow: @escaping (String) -> Void,
         windowPinPosition: @escaping (String) -> Int?,
         onTogglePin: @escaping (String) -> Void,
         onMoveWindow: @escaping WindowMove, onMoveGroup: @escaping GroupMove,
         onCreateGroup: @escaping (String) -> Void,
         onRenameGroup: @escaping (String, String) -> Void,
         onDeleteGroup: @escaping (String) -> Void) {
        self.displayScreen = screen
        self.onReopen = onReopen
        self.onActivate = onActivate
        self.canCloseWindow = canCloseWindow
        self.onCloseWindow = onCloseWindow
        self.windowPinPosition = windowPinPosition
        self.onTogglePin = onTogglePin
        self.onMoveWindow = onMoveWindow
        self.onMoveGroup = onMoveGroup
        self.onCreateGroup = onCreateGroup
        self.onRenameGroup = onRenameGroup
        self.onDeleteGroup = onDeleteGroup
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)

        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false

        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false

        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.onDraggingUpdated = { [weak self] in self?.updateDragPreview($0) ?? [] }
        stack.onPerformDrag = { [weak self] in self?.performDrop($0) ?? false }
        stack.onDraggingChanged = { [weak self] active, restore in
            self?.destinationDraggingChanged(active, restorePreview: restore)
        }
        scroll.documentView = stack

        rootView.addSubview(effect)
        effect.addSubview(scroll)
        contentView = rootView
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: effect.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: effect.bottomAnchor)
        ])
        configurePosition()
        layoutPanel()
        layoutDocumentView()
        startHoverPolling()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isShortcutExpanded: Bool { hoverState.isShortcutExpanded }
    var canDismissShortcut: Bool { isShortcutExpanded && !contextMenuOpen && !dragging }

    func setShortcutExpanded(_ expanded: Bool) {
        hoverState.setShortcutExpanded(expanded)
        layoutPanel()
        if isShortcutExpanded {
            startHoverPolling()
        } else if !enabled {
            hoverTimer?.invalidate()
            hoverTimer = nil
        }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func close() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        cancelIconRetries()
        super.close()
    }

    func update(groups: [WindowGroup], windowsByGroup: [String: [WindowInfo]],
                windowlessApps: [RunningApp] = [],
                alwaysVisible: Bool, fullscreen: Bool, enabled: Bool = true,
                showUngrouped: Bool = true, showCreateGroup: Bool = true,
                verticalAlignment: SidebarVerticalAlignment = .center,
                sidebarWidth: CGFloat = CGFloat(AppSettings.defaultSidebarWidth),
                position: SidebarPosition = .right,
                itemDisplayMode: SidebarItemDisplayMode = .iconAndTitle,
                language: AppLanguage = .system) {
        let presentationChanged = self.alwaysVisible != alwaysVisible || self.fullscreen != fullscreen
            || self.enabled != enabled || self.verticalAlignment != verticalAlignment
            || self.sidebarWidth != sidebarWidth
        if self.enabled != enabled {
            hoverState = SidebarHoverState()
            if enabled {
                startHoverPolling()
            } else {
                hoverTimer?.invalidate()
                hoverTimer = nil
            }
        }
        self.enabled = enabled
        self.alwaysVisible = alwaysVisible
        self.fullscreen = fullscreen
        guard !dragging else {
            pendingUpdate = PendingSidebarUpdate(groups: groups, windowlessApps: windowlessApps,
                                                 windowsByGroup: windowsByGroup,
                                                 alwaysVisible: alwaysVisible, fullscreen: fullscreen,
                                                 enabled: enabled, showUngrouped: showUngrouped,
                                                 showCreateGroup: showCreateGroup,
                                                 verticalAlignment: verticalAlignment,
                                                 sidebarWidth: sidebarWidth,
                                                 position: position, itemDisplayMode: itemDisplayMode,
                                                 language: language)
            layoutPanel()
            return
        }
        self.position = position
        let widthChanged = self.sidebarWidth != sidebarWidth
        self.sidebarWidth = sidebarWidth
        self.verticalAlignment = verticalAlignment
        let groupVisibilityChanged = self.showUngrouped != showUngrouped
            || self.showCreateGroup != showCreateGroup
        self.showUngrouped = showUngrouped
        self.showCreateGroup = showCreateGroup
        self.itemDisplayMode = itemDisplayMode
        self.language = language
        let positionChanged = renderedPosition != position
        let displayModeChanged = renderedItemDisplayMode != itemDisplayMode
        let languageChanged = renderedLanguage != language
        if positionChanged || displayModeChanged || widthChanged {
            renderedPosition = position
            configurePosition()
        }
        if displayModeChanged { renderedItemDisplayMode = itemDisplayMode }
        if languageChanged { renderedLanguage = language }
        guard groups != renderedGroups || windowsByGroup != renderedWindows || windowlessApps != renderedApps
                || positionChanged || displayModeChanged || languageChanged || groupVisibilityChanged else {
            if presentationChanged {
                if position == .bottom { configureBottomItemWidths() }
                layoutPanel()
                layoutDocumentView()
            }
            return
        }
        renderedApps = windowlessApps
        renderedGroups = groups
        renderedWindows = windowsByGroup
        let activeIconKeys = Set(windowsByGroup.values.flatMap { $0 }.map(applicationIconKey))
        for key in iconRetryTasks.keys.filter({ !activeIconKeys.contains($0) }) {
            iconRetryTasks.removeValue(forKey: key)?.cancel()
        }
        iconRetrySchedules = iconRetrySchedules.filter { activeIconKeys.contains($0.key) }
        iconCache = iconCache.filter { activeIconKeys.contains($0.key) }
        NSLayoutConstraint.deactivate(bottomItemWidthConstraints)
        bottomItemWidthConstraints = []
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let visibleGroups = groups.filter {
            $0.id != GroupStore.ungroupedID
                || (showUngrouped && !windowsByGroup[$0.id, default: []].isEmpty)
        }
        hasVisibleContent = !visibleGroups.isEmpty || !windowlessApps.isEmpty || showCreateGroup
        for group in visibleGroups {
            let header = SidebarItemView(
                title: group.id == GroupStore.ungroupedID
                    ? L10n.text("Ungrouped", language: language) : group.name,
                style: .group(id: group.id),
                onClick: nil,
                onDraggingChanged: { [weak self] in self?.sourceDraggingChanged($0) }
            )
            if group.id != GroupStore.ungroupedID {
                let menu = NSMenu()
                let rename = NSMenuItem(title: L10n.text("Rename", language: language), action: #selector(renameGroup(_:)), keyEquivalent: "")
                rename.target = self
                rename.representedObject = group.id
                let delete = NSMenuItem(title: L10n.text("Delete Group", language: language), action: #selector(deleteGroup(_:)), keyEquivalent: "")
                delete.target = self
                delete.representedObject = group.id
                menu.items = [rename, delete]
                menu.delegate = self
                header.menu = menu
            }
            stack.addArrangedSubview(header)
            constrainSidebarItem(header)

            for window in windowsByGroup[group.id, default: []] {
                let iconKey = applicationIconKey(for: window)
                let icon = iconCache[iconKey]
                    ?? (iconRetrySchedules[iconKey] == nil ? resolvedApplicationIcon(for: window) : nil)
                if let icon { iconCache[iconKey] = icon }
                let row = SidebarItemView(
                    title: window.displayTitle,
                    icon: icon ?? fallbackApplicationIcon(for: window),
                    iconKey: iconKey,
                    badgeKey: window.appID,
                    badge: renderedBadges[window.appID],
                    showsTitle: itemDisplayMode == .iconAndTitle,
                    style: .window(id: window.id, groupID: group.id),
                    onClick: { [weak self] in self?.onActivate(window.id) },
                    onDraggingChanged: { [weak self] in self?.sourceDraggingChanged($0) }
                )
                row.setSelected(window.id == focusedWindowID)
                let menu = NSMenu(title: window.id)
                menu.autoenablesItems = false
                menu.delegate = self
                row.setContextMenu(menu)
                stack.addArrangedSubview(row)
                constrainSidebarItem(row)
                if icon == nil, iconRetrySchedules[iconKey] == nil {
                    iconRetrySchedules[iconKey] = IconRetrySchedule()
                    retryApplicationIcon(for: window, iconKey: iconKey)
                }
            }
        }
        if !windowlessApps.isEmpty {
            let header = SidebarItemView(title: L10n.text("Apps Without Windows", language: language),
                                         style: .appHeader, onClick: nil)
            stack.addArrangedSubview(header)
            constrainSidebarItem(header)
            for app in windowlessApps {
                let icon = NSRunningApplication(processIdentifier: app.processID)?.icon
                    ?? NSImage(systemSymbolName: "app", accessibilityDescription: app.name)
                let row = SidebarItemView(title: app.name, icon: icon, badgeKey: app.appID,
                                          badge: renderedBadges[app.appID], showsTitle: itemDisplayMode == .iconAndTitle,
                                          style: .app(app.processID), onClick: { [weak self] in self?.onReopen(app) })
                stack.addArrangedSubview(row)
                constrainSidebarItem(row)
            }
        }
        if showCreateGroup {
            let create = CallbackButton(title: L10n.text("＋ New Group", language: language)) { [weak self] in self?.createGroup() }
            stack.addArrangedSubview(create)
            constrainAuxiliaryItem(create)
        }
        let endDrop = GroupEndDropView(language: language)
        stack.addArrangedSubview(endDrop)
        constrainAuxiliaryItem(endDrop)
        if position == .bottom {
            naturalContentHeight = 44
            configureBottomItemWidths()
        } else {
            naturalContentHeight = Self.contentHeight(groupCount: visibleGroups.count + (windowlessApps.isEmpty ? 0 : 1),
                                                      windowCount: visibleGroups.reduce(windowlessApps.count) {
                $0 + windowsByGroup[$1.id, default: []].count
            }, showCreateGroup: showCreateGroup)
        }
        layoutPanel()
        layoutDocumentView()
    }

    func menuWillOpen(_ menu: NSMenu) {
        contextMenuOpen = true
        updateHover(pointer: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
    }

    func menuDidClose(_ menu: NSMenu) {
        contextMenuOpen = false
        updateHover(pointer: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Only window menus use their title as an ID; group menus keep their static items.
        guard !menu.title.isEmpty else { return }
        menu.removeAllItems()
        guard let target = renderedWindows.values.joined().first(where: { $0.id == menu.title }) else { return }
        let processID = target.processID
        let pin = NSMenuItem(title: L10n.text("Pin", language: language), action: #selector(togglePinMenuWindow(_:)), keyEquivalent: "")
        pin.target = self
        pin.representedObject = target.id
        pin.state = windowPinPosition(target.id) != nil ? .on : .off
        menu.addItem(pin)
        let close = NSMenuItem(title: L10n.text("Close Window", language: language),
                               action: #selector(closeMenuWindow(_:)), keyEquivalent: "")
        close.target = self
        close.representedObject = target.id
        close.isEnabled = canCloseWindow(target.id)
        menu.addItem(close)
        menu.addItem(.separator())
        let windows = renderedGroups.flatMap { renderedWindows[$0.id, default: []] }
            .filter { $0.processID == processID }
        for window in windows {
            let item = NSMenuItem(title: window.displayTitle, action: #selector(activateMenuWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = window.id
            menu.addItem(item)
        }
        guard NSRunningApplication(processIdentifier: processID) != nil else { return }
        if !windows.isEmpty { menu.addItem(.separator()) }
        for (title, action) in [(L10n.text("Hide App", language: language), #selector(hideMenuApplication(_:))),
                                (L10n.text("Quit App", language: language), #selector(terminateMenuApplication(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = processID
            menu.addItem(item)
        }
    }

    @objc private func togglePinMenuWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              renderedWindows.values.joined().contains(where: { $0.id == id }) else { return }
        onTogglePin(id)
    }

    @objc private func closeMenuWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              renderedWindows.values.joined().contains(where: { $0.id == id }),
              canCloseWindow(id) else { return }
        onCloseWindow(id)
    }

    @objc private func activateMenuWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              renderedWindows.values.joined().contains(where: { $0.id == id }) else { return }
        onActivate(id)
    }

    @objc private func hideMenuApplication(_ sender: NSMenuItem) {
        guard let processID = sender.representedObject as? Int32 else { return }
        NSRunningApplication(processIdentifier: processID)?.hide()
    }

    @objc private func terminateMenuApplication(_ sender: NSMenuItem) {
        guard let processID = sender.representedObject as? Int32 else { return }
        NSRunningApplication(processIdentifier: processID)?.terminate()
    }

    func updateBadges(_ badges: [String: String]) {
        guard badges != renderedBadges else { return }
        renderedBadges = badges
        sidebarRows.forEach { $0.setBadge($0.badgeKey.flatMap { badges[$0] }) }
    }

    func updateFocusedWindow(_ id: String?) {
        guard focusedWindowID != id else { return }
        focusedWindowID = id
        for row in sidebarRows {
            if case let .window(rowID, _) = row.style { row.setSelected(rowID == id) }
        }
    }

    private func retryApplicationIcon(for window: WindowInfo, iconKey: String) {
        iconRetryTasks[iconKey] = Task { [weak self] in
            while var schedule = self?.iconRetrySchedules[iconKey],
                  let delay = schedule.nextDelay() {
                self?.iconRetrySchedules[iconKey] = schedule
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                if let icon = resolvedApplicationIcon(for: window) {
                    self.iconCache[iconKey] = icon
                    self.iconRetrySchedules[iconKey]?.stop()
                    self.sidebarRows
                        .filter { $0.iconKey == iconKey }
                        .forEach { $0.setIcon(icon) }
                    self.iconRetryTasks[iconKey] = nil
                    return
                }
            }
            self?.iconRetryTasks[iconKey] = nil
        }
    }

    private func cancelIconRetries() {
        iconRetryTasks.values.forEach { $0.cancel() }
        iconRetryTasks.removeAll()
    }

    private func restartExhaustedIconRetries() {
        for window in renderedWindows.values.flatMap({ $0 }) {
            let iconKey = applicationIconKey(for: window)
            guard iconCache[iconKey] == nil, iconRetryTasks[iconKey] == nil,
                  iconRetrySchedules[iconKey]?.isExhausted == true else { continue }
            iconRetrySchedules[iconKey] = IconRetrySchedule()
            retryApplicationIcon(for: window, iconKey: iconKey)
        }
    }

    private func layoutPanel() {
        guard enabled || isShortcutExpanded, hasVisibleContent else {
            hoverState = SidebarHoverState()
            if !enabled {
                hoverTimer?.invalidate()
                hoverTimer = nil
            }
            if isVisible { orderOut(nil) }
            return
        }
        let frames = sidebarFrames()
        let expanded = hoverState.isExpanded || dragging || contextMenuOpen || (alwaysVisible && !fullscreen)
        let target = expanded ? frames.expanded : frames.edge
        if expanded {
            if !frame.approximatelyEquals(target) { setFrame(target, display: true) }
            if !isVisible {
                restartExhaustedIconRetries()
                orderFrontRegardless()
            }
        } else {
            if isVisible { orderOut(nil) }
            if !frame.approximatelyEquals(target) { setFrame(target, display: false) }
        }
    }

    private func sidebarFrames() -> (edge: NSRect, expanded: NSRect) {
        let area = fullscreen ? displayScreen.frame : displayScreen.visibleFrame
        let height = min(naturalContentHeight, area.height)
        let y: CGFloat = switch verticalAlignment {
        case .top: area.maxY - height
        case .center: area.midY - height / 2
        case .bottom: area.minY
        }
        let expandedWidth = itemDisplayMode == .icon ? CGFloat(44) : sidebarWidth
        switch position {
        case .left:
            return (
                NSRect(x: area.minX, y: y, width: edgeWidth, height: height),
                NSRect(x: area.minX, y: y, width: expandedWidth, height: height)
            )
        case .right:
            return (
                NSRect(x: area.maxX - edgeWidth, y: y, width: edgeWidth, height: height),
                NSRect(x: area.maxX - expandedWidth, y: y, width: expandedWidth, height: height)
            )
        case .bottom:
            let width = min(naturalContentWidth, area.width)
            let x = area.midX - width / 2
            return (
                NSRect(x: x, y: area.minY, width: width, height: edgeWidth),
                NSRect(x: x, y: area.minY, width: width, height: height)
            )
        }
    }

    private func startHoverPolling() {
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateHover(pointer: NSEvent.mouseLocation,
                                  now: ProcessInfo.processInfo.systemUptime)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func updateHover(pointer: CGPoint, now: TimeInterval) {
        guard enabled || isShortcutExpanded, hasVisibleContent else { return }
        let frames = sidebarFrames()
        if hoverState.update(pointer: pointer, edgeFrame: frames.edge, expandedFrame: frames.expanded,
                             dragging: dragging, menuOpen: contextMenuOpen, now: now) {
            layoutPanel()
        }
    }

    private func sourceDraggingChanged(_ active: Bool) {
        sourceDragging = active
        if !active { destinationDragging = false }
        updateDraggingState()
    }

    private func destinationDraggingChanged(_ active: Bool, restorePreview: Bool) {
        destinationDragging = active
        if restorePreview { restorePreviewOrder() }
        updateDraggingState()
    }

    private func updateDraggingState() {
        let active = sourceDragging || destinationDragging
        guard dragging != active else { return }
        dragging = active
        updateHover(pointer: NSEvent.mouseLocation, now: ProcessInfo.processInfo.systemUptime)
        guard !active else {
            originalRowOrder = groupRows
            previewDrop = nil
            return
        }
        let next = pendingUpdate ?? PendingSidebarUpdate(
            groups: renderedGroups, windowlessApps: renderedApps, windowsByGroup: renderedWindows,
            alwaysVisible: alwaysVisible, fullscreen: fullscreen,
            enabled: enabled, showUngrouped: showUngrouped, showCreateGroup: showCreateGroup,
            verticalAlignment: verticalAlignment, sidebarWidth: sidebarWidth, position: position,
            itemDisplayMode: itemDisplayMode, language: language
        )
        self.pendingUpdate = nil
        previewDrop = nil
        originalRowOrder = nil
        renderedGroups = []
        renderedWindows = [:]
        update(groups: next.groups, windowsByGroup: next.windowsByGroup, windowlessApps: next.windowlessApps,
               alwaysVisible: next.alwaysVisible, fullscreen: next.fullscreen,
               enabled: next.enabled, showUngrouped: next.showUngrouped,
               showCreateGroup: next.showCreateGroup, verticalAlignment: next.verticalAlignment,
               sidebarWidth: next.sidebarWidth,
               position: next.position, itemDisplayMode: next.itemDisplayMode,
               language: next.language)
    }

    private func restorePreviewOrder() {
        guard previewDrop != nil, let originalRowOrder,
              Set(originalRowOrder.map(ObjectIdentifier.init)) == Set(groupRows.map(ObjectIdentifier.init)) else {
            previewDrop = nil
            return
        }
        groupRows.forEach { stack.removeArrangedSubview($0) }
        for (index, row) in originalRowOrder.enumerated() { stack.insertArrangedSubview(row, at: index) }
        previewDrop = nil
        stack.needsLayout = true
        layoutDocumentView()
    }

    private func updateDragPreview(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let drop = proposedDrop(sender) else { return [] }
        preview(drop)
        return .move
    }

    private func preview(_ drop: SidebarDrop) {
        if previewDrop != drop {
            previewDrop = drop
            applyPreview(drop)
        }
    }

    private func performDrop(_ sender: NSDraggingInfo) -> Bool {
        guard let drop = proposedDrop(sender) else { return false }
        preview(drop)
        commit(drop)
        return true
    }

    private func commit(_ drop: SidebarDrop) {
        switch drop {
        case let .window(id, groupID, beforeWindowID):
            let order = Dictionary(uniqueKeysWithValues: renderedGroups.map { group in
                (group.id, visibleWindowIDs(in: group.id))
            })
            onMoveWindow(id, groupID, beforeWindowID, order)
        case let .group(id, beforeGroupID):
            if id != beforeGroupID { onMoveGroup(id, beforeGroupID) }
        }
    }

    private func visibleWindowIDs(in groupID: String) -> [String] {
        let rows = groupRows
        guard let header = rows.firstIndex(where: {
            if case .group(let id) = $0.style { return id == groupID }
            return false
        }) else { return [] }
        return rows.dropFirst(header + 1).prefix {
            if case .window = $0.style { return true }
            return false
        }.compactMap { row in
            if case .window(let id, _) = row.style { return id }
            return nil
        }
    }

    private func proposedDrop(_ sender: NSDraggingInfo) -> SidebarDrop? {
        let pasteboard = sender.draggingPasteboard
        let point = stack.convert(sender.draggingLocation, from: nil)
        let coordinate = position == .bottom ? point.x : point.y
        if let id = pasteboard.string(forType: .openContextsWindow),
           let destination = windowDestination(at: coordinate) {
            return normalizedWindowDrop(id: id, destination: destination)
        }
        if let id = pasteboard.string(forType: .openContextsGroup) {
            guard id != GroupStore.ungroupedID else { return nil }
            let beforeGroupID = groupDestination(at: coordinate)
            guard beforeGroupID != GroupStore.ungroupedID else { return nil }
            if beforeGroupID == id {
                guard case .group(let previewID, _)? = previewDrop, previewID == id else { return nil }
                return previewDrop
            }
            return .group(id: id, beforeGroupID: beforeGroupID)
        }
        return nil
    }

    private func normalizedWindowDrop(
        id: String, destination: (groupID: String, beforeWindowID: String?)
    ) -> SidebarDrop? {
        if destination.beforeWindowID == id {
            guard case .window(let previewID, _, _)? = previewDrop, previewID == id else { return nil }
            return previewDrop
        }
        return .window(id: id, groupID: destination.groupID,
                       beforeWindowID: destination.beforeWindowID)
    }

    private func windowDestination(at coordinate: CGFloat) -> (groupID: String, beforeWindowID: String?)? {
        let rows = groupRows
        var currentGroup: String?
        for (index, row) in rows.enumerated() {
            let nextID = rows.dropFirst(index + 1).first.flatMap { row -> String? in
                if case .window(let id, _) = row.style { return id }
                return nil
            }
            switch row.style {
            case .appHeader, .app: continue
            case .group(let id):
                currentGroup = id
                if coordinate <= primaryMax(row.frame) { return (id, nextID) }
            case .window(let id, _):
                guard let currentGroup else { continue }
                if coordinate <= primaryMid(row.frame) { return (currentGroup, id) }
                if coordinate <= primaryMax(row.frame) {
                    return (currentGroup, nextID)
                }
            }
        }
        return currentGroup.map { ($0, nil) }
    }

    private func groupDestination(at coordinate: CGFloat) -> String? {
        for row in groupRows {
            if case .group(let id) = row.style, coordinate <= primaryMid(row.frame) { return id }
        }
        return nil
    }

    private func primaryMid(_ frame: NSRect) -> CGFloat {
        position == .bottom ? frame.midX : frame.midY
    }

    private func primaryMax(_ frame: NSRect) -> CGFloat {
        position == .bottom ? frame.maxX : frame.maxY
    }

    private var sidebarRows: [SidebarItemView] {
        stack.arrangedSubviews.compactMap { $0 as? SidebarItemView }
    }

    private var windowRows: [SidebarItemView] {
        sidebarRows.filter {
            if case .window = $0.style { return true }
            return false
        }
    }

    private var groupRows: [SidebarItemView] {
        sidebarRows.filter { $0.style.belongsToGroup }
    }

    private func applyPreview(_ drop: SidebarDrop) {
        var rows = groupRows
        switch drop {
        case let .window(id, groupID, beforeWindowID):
            guard beforeWindowID != id else { return }
            guard let source = rows.first(where: {
                if case .window(let rowID, _) = $0.style { return rowID == id }
                return false
            }) else { return }
            rows.removeAll { $0 === source }
            guard let groupIndex = rows.firstIndex(where: {
                if case .group(let rowID) = $0.style { return rowID == groupID }
                return false
            }) else { return }
            let insertionIndex: Int
            if let beforeWindowID,
               let index = rows.firstIndex(where: {
                   if case .window(let rowID, _) = $0.style { return rowID == beforeWindowID }
                   return false
               }) {
                insertionIndex = index
            } else {
                insertionIndex = rows[(groupIndex + 1)...].firstIndex(where: {
                    if case .group = $0.style { return true }
                    return false
                }) ?? rows.endIndex
            }
            rows.insert(source, at: insertionIndex)
        case let .group(id, beforeGroupID):
            guard id != GroupStore.ungroupedID, beforeGroupID != GroupStore.ungroupedID,
                  id != beforeGroupID else { return }
            guard let start = rows.firstIndex(where: {
                if case .group(let rowID) = $0.style { return rowID == id }
                return false
            }) else { return }
            let end = rows[(start + 1)...].firstIndex(where: {
                if case .group = $0.style { return true }
                return false
            }) ?? rows.endIndex
            let block = Array(rows[start..<end])
            rows.removeSubrange(start..<end)
            let insertionIndex = beforeGroupID.flatMap { target in
                rows.firstIndex(where: {
                    if case .group(let rowID) = $0.style { return rowID == target }
                    return false
                })
            } ?? rows.endIndex
            rows.insert(contentsOf: block, at: insertionIndex)
        }
        groupRows.forEach { stack.removeArrangedSubview($0) }
        for (index, row) in rows.enumerated() { stack.insertArrangedSubview(row, at: index) }
        stack.needsLayout = true
        layoutDocumentView()
    }

    private func configurePosition() {
        NSLayoutConstraint.deactivate(positionConstraints)
        stackCrossAxisConstraint?.isActive = false
        let bottom = position == .bottom
        stack.orientation = bottom ? .horizontal : .vertical
        stack.alignment = bottom ? .centerY : .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        switch position {
        case .left:
            effect.layer?.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .right:
            effect.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .bottom:
            effect.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
        scroll.hasVerticalScroller = !bottom
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = bottom ? .none : .automatic
        stackCrossAxisConstraint = bottom
            ? stack.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor)
            : stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        if bottom {
            positionConstraints = [
                effect.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
                effect.topAnchor.constraint(equalTo: rootView.topAnchor),
                effect.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
            ]
        } else {
            positionConstraints = [
                effect.widthAnchor.constraint(equalToConstant: itemDisplayMode == .icon ? 44 : sidebarWidth),
                effect.topAnchor.constraint(equalTo: rootView.topAnchor),
                effect.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
                position == .left
                    ? effect.leadingAnchor.constraint(equalTo: rootView.leadingAnchor)
                    : effect.trailingAnchor.constraint(equalTo: rootView.trailingAnchor)
            ]
        }
        NSLayoutConstraint.activate(positionConstraints)
        stackCrossAxisConstraint?.isActive = true
    }

    private func constrainSidebarItem(_ view: NSView) {
        if position != .bottom {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -8).isActive = true
        }
    }

    private func constrainAuxiliaryItem(_ view: NSView) {
        if position != .bottom {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
        }
    }

    private func configureBottomItemWidths() {
        guard position == .bottom else { return }
        NSLayoutConstraint.deactivate(bottomItemWidthConstraints)
        let area = fullscreen ? displayScreen.frame : displayScreen.visibleFrame
        let contentWidth = max(0, area.width - stack.edgeInsets.left - stack.edgeInsets.right)
        let windows = sidebarRows.filter { $0.style.isItem }
        let fixedViews = stack.arrangedSubviews.filter { view in
            guard let row = view as? SidebarItemView else { return true }
            return !row.style.isItem
        }
        let desiredFixedWidths = fixedViews.map {
            $0 is GroupEndDropView ? 12 : min(CGFloat(AppSettings.defaultSidebarWidth), max(0, $0.fittingSize.width))
        }
        let desiredFixedTotal = desiredFixedWidths.reduce(0, +)
        let itemCount = fixedViews.count + windows.count
        let fixedBudget = windows.isEmpty || itemCount == 0 ? contentWidth
            : contentWidth * CGFloat(fixedViews.count) / CGFloat(itemCount)
        let fixedScale = desiredFixedTotal > fixedBudget && desiredFixedTotal > 0
            ? fixedBudget / desiredFixedTotal : 1
        let fixedWidths = desiredFixedWidths.map { $0 * fixedScale }
        let fixedTotal = fixedWidths.reduce(0, +)
        let maximumWindowWidth: CGFloat = itemDisplayMode == .icon ? 32 : CGFloat(AppSettings.defaultSidebarWidth)
        let windowWidth = windows.isEmpty ? 0
            : min(maximumWindowWidth, max(0, contentWidth - fixedTotal) / CGFloat(windows.count))
        bottomItemWidthConstraints = zip(fixedViews, fixedWidths).map {
            $0.0.widthAnchor.constraint(equalToConstant: $0.1)
        } + windows.map { $0.widthAnchor.constraint(equalToConstant: windowWidth) }
        NSLayoutConstraint.activate(bottomItemWidthConstraints)
        naturalContentWidth = min(area.width, stack.edgeInsets.left + stack.edgeInsets.right
                                  + fixedTotal + windowWidth * CGFloat(windows.count))
    }

    private func layoutDocumentView() {
        rootView.layoutSubtreeIfNeeded()
        scroll.layoutSubtreeIfNeeded()
        if position == .bottom {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            stack.setFrameSize(NSSize(width: naturalContentWidth,
                                      height: max(scroll.contentSize.height, 1)))
        } else {
            stack.setFrameSize(NSSize(width: max(scroll.contentSize.width, 1),
                                      height: max(naturalContentHeight, scroll.contentSize.height)))
        }
        stack.layoutSubtreeIfNeeded()
    }

    private static func contentHeight(groupCount: Int, windowCount: Int, showCreateGroup: Bool) -> CGFloat {
        12 + CGFloat(groupCount * 32 + windowCount * 25 + (showCreateGroup ? 30 : 0) + 12)
    }

    private func createGroup() {
        requestName(title: L10n.text("New Group", language: language), value: "") { [weak self] name in self?.onCreateGroup(name) }
    }

    @objc private func renameGroup(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let name = renderedGroups.first(where: { $0.id == id })?.name ?? ""
        requestName(title: L10n.text("Rename Group", language: language), value: name) { [weak self] name in self?.onRenameGroup(id, name) }
    }

    @objc private func deleteGroup(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onDeleteGroup(id)
    }

    private func requestName(title: String, value: String, completion: (String) -> Void) {
        let field = NSTextField(string: value)
        field.frame.size = NSSize(width: 240, height: 24)
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.text("OK", language: language))
        alert.addButton(withTitle: L10n.text("Cancel", language: language))
        alert.window.initialFirstResponder = field
        field.selectText(nil)
        // The sidebar never activates the app, so the alert would otherwise not receive typing.
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        completion(field.stringValue)
    }

    var smokeRowsAreCompact: Bool {
        let rows = sidebarRows
        return !rows.isEmpty && rows.allSatisfy(\.smokeHeightIsValid)
    }

    func smokeWindowMenusAreValid(windowIDs: [String]) -> Bool {
        let rows = windowRows
        return rows.count == windowIDs.count && rows.allSatisfy { row in
            guard let menu = row.menu, row.subviews.allSatisfy({ $0.menu === menu }) else { return false }
            menuNeedsUpdate(menu)
            return menu.items.first?.title == L10n.text("Pin", language: language)
                && menu.items.first?.representedObject as? String == menu.title
                && menu.items.first?.state == (windowPinPosition(menu.title) != nil ? .on : .off)
                && !menu.autoenablesItems
                && menu.items[1].title == L10n.text("Close Window", language: language)
                && menu.items[1].action == #selector(closeMenuWindow(_:))
                && menu.items[1].representedObject as? String == menu.title
                && menu.items[1].isEnabled == canCloseWindow(menu.title)
                && Array(menu.items.dropFirst(3).prefix(windowIDs.count))
                    .compactMap { $0.representedObject as? String } == windowIDs
                && menu.items.suffix(2).map(\.title) == [L10n.text("Hide App", language: language),
                                                        L10n.text("Quit App", language: language)]
        }
    }

    func smokeCloseMenuWindow(_ id: String) {
        guard let menu = sidebarRows.first(where: {
            if case .window(let rowID, _) = $0.style { return rowID == id }
            return false
        })?.menu else { return }
        menuNeedsUpdate(menu)
        closeMenuWindow(menu.items[1])
    }

    func smokeContextMenuKeepsExpanded(group: Bool) -> Bool {
        guard let rowIndex = sidebarRows.lastIndex(where: {
            if case .group = $0.style { return group }
            return !group
        }) else { return false }
        let row = sidebarRows[rowIndex]
        guard let menu = row.menu, menu.delegate === self else { return false }
        let frames = sidebarFrames()
        updateHover(pointer: CGPoint(x: frames.edge.midX, y: frames.edge.midY), now: 0)
        let outside = CGPoint(x: frames.expanded.midX, y: frames.expanded.maxY + 40)
        var stayedVisible = false
        let timer = Timer(timeInterval: 0.25, repeats: false) { _ in
            MainActor.assumeIsolated {
                self.updateHover(pointer: outside, now: 1)
                self.updateHover(pointer: outside, now: 1.25)
                stayedVisible = self.isVisible
                self.sidebarRows[rowIndex].menu?.cancelTrackingWithoutAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menu.popUp(positioning: nil, at: CGPoint(x: row.bounds.midX, y: row.bounds.midY), in: row)
        timer.invalidate()
        updateHover(pointer: outside, now: 2)
        updateHover(pointer: outside, now: 2.25)
        return stayedVisible && !isVisible && menu.items.count >= 2
    }

    var smokeRowHoverAppearanceIsValid: Bool {
        sidebarRows
            .allSatisfy(\.smokeHoverAppearanceIsValid)
    }

    var smokeSelectedWindowIDs: [String] {
        sidebarRows.compactMap { row in
            guard case let .window(id, _) = row.style, row.isAccessibilitySelected() else { return nil }
            return id
        }
    }

    var smokePositionLayoutIsValid: Bool {
        positionConstraints.count == 4 && positionConstraints.allSatisfy(\.isActive)
            && stackCrossAxisConstraint?.isActive == true
            && stack.orientation == (position == .bottom ? .horizontal : .vertical)
            && stack.spacing == 0
    }

    var smokeTitleVisibilityIsValid: Bool {
        let windows = windowRows
        return !windows.isEmpty && windows.allSatisfy(\.smokeTitleVisibilityIsValid)
    }

    func smokeWindowItemsAreValid(showsTitle: Bool, maximumWidth: CGFloat) -> Bool {
        let windows = windowRows
        return !windows.isEmpty && windows.allSatisfy {
            $0.smokeShowsTitle == showsTitle && $0.frame.width <= maximumWidth + 0.5
        }
    }

    func smokeWindowWidthIs(_ expected: CGFloat) -> Bool {
        let windows = windowRows
        return !windows.isEmpty && windows.allSatisfy { abs($0.frame.width - expected) <= 0.5 }
    }

    func smokeBottomItemsFit(windowCount: Int, maximumWindowWidth: CGFloat) -> Bool {
        guard position == .bottom else { return false }
        let windows = sidebarRows.filter { $0.style.isItem }
        guard windows.count == windowCount, let firstWidth = windows.first?.frame.width,
              firstWidth > 0, windows.allSatisfy({ abs($0.frame.width - firstWidth) <= 0.5
                  && $0.frame.width <= maximumWindowWidth + 0.5 }) else { return false }
        let viewport = scroll.contentView.bounds
        return !scroll.hasHorizontalScroller && !scroll.hasVerticalScroller
            && abs(viewport.minX) < 0.5
            && stack.frame.width <= scroll.contentSize.width + 0.5
            && stack.arrangedSubviews.allSatisfy {
                $0.frame.minX >= -0.5 && $0.frame.maxX <= stack.bounds.maxX + 0.5
            }
    }

    var smokeNaturalContentHeight: CGFloat { naturalContentHeight }
    var smokeHasCreateGroupButton: Bool {
        stack.arrangedSubviews.contains { $0 is CallbackButton }
    }
    var smokeRowOrder: [String] {
        sidebarRows.map {
            switch $0.style {
            case .appHeader: "apps"
            case .app(let pid): "app:\(pid)"
            case .group(let id): "g:\(id)"
            case .window(let id, _): "w:\(id)"
            }
        }
    }
    func smokePressApplication() -> Bool {
        guard let row = sidebarRows.first(where: {
            if case .app = $0.style { return true }
            return false
        }) else { return false }
        return row.menu == nil && row.accessibilityPerformPress()
    }

    func smokeWindowIdentity(_ id: String) -> ObjectIdentifier? {
        sidebarRows.first {
            if case .window(let rowID, _) = $0.style { return rowID == id }
            return false
        }.map(ObjectIdentifier.init)
    }
    func smokeBeginDrag() { sourceDraggingChanged(true) }
    func smokePreviewWindow(_ id: String, groupID: String, beforeWindowID: String?) {
        preview(.window(id: id, groupID: groupID, beforeWindowID: beforeWindowID))
    }
    var smokeRowCoordinates: [CGFloat] {
        sidebarRows.flatMap { row in
            [primaryMid(row.frame) - 1, primaryMid(row.frame) + 1, primaryMax(row.frame) - 1]
        }
    }
    func smokePreviewWindow(_ id: String, at coordinate: CGFloat) {
        guard let destination = windowDestination(at: coordinate),
              let drop = normalizedWindowDrop(id: id, destination: destination) else { return }
        preview(drop)
    }
    func smokeWindowSelfHitKeepsPreview(_ id: String, groupID: String) -> Bool {
        let before = smokeRowOrder
        guard let drop = normalizedWindowDrop(
            id: id, destination: (groupID: groupID, beforeWindowID: id)
        ) else { return false }
        preview(drop)
        return smokeRowOrder == before
    }
    func smokePreviewGroup(_ id: String, beforeGroupID: String?) {
        preview(.group(id: id, beforeGroupID: beforeGroupID))
    }
    func smokeDestinationExited() {
        destinationDraggingChanged(false, restorePreview: true)
    }
    func smokeDestinationEntered() {
        destinationDraggingChanged(true, restorePreview: false)
    }
    var smokeIsDragging: Bool { dragging }
    func smokeCommitPreview() {
        if let previewDrop { commit(previewDrop) }
    }
    func smokeEndDrag() { sourceDraggingChanged(false) }
    var smokeHasOverflow: Bool {
        position == .bottom
            ? naturalContentWidth > scroll.contentSize.width && stack.frame.width > scroll.contentSize.width
            : naturalContentHeight > scroll.contentSize.height && stack.frame.height > scroll.contentSize.height
    }
    var smokeVerticalScrollerIsEnabled: Bool {
        position != .bottom && scroll.hasVerticalScroller
    }

    func smokeScrollLastWindowIntoView() -> Bool {
        guard let row = sidebarRows.last else { return false }
        row.scrollToVisible(row.bounds)
        scroll.reflectScrolledClipView(scroll.contentView)
        return scroll.contentView.bounds.intersects(row.convert(row.bounds, to: scroll.contentView))
    }

    func smokeStopHoverPolling() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    func smokeBadgesAreValid(text: String, diameter: CGFloat) -> Bool {
        let rows = windowRows
        return !rows.isEmpty && rows.allSatisfy { $0.smokeBadgeIsValid(text: text, diameter: diameter) }
    }
    var smokeDotBadgesAreValid: Bool {
        let rows = windowRows
        return !rows.isEmpty && rows.allSatisfy(\.smokeDotBadgeIsValid)
    }

    var smokeBadgesAreHidden: Bool {
        let rows = windowRows
        return !rows.isEmpty && rows.allSatisfy(\.smokeBadgeIsHidden)
    }

    var smokeBadgeLayoutDescription: String {
        sidebarRows.compactMap { $0.smokeBadgeLayoutDescription }.joined(separator: ", ")
    }

    var smokeSidebarFrames: (edge: NSRect, expanded: NSRect) { sidebarFrames() }
    var smokeRoundedCornersAreValid: Bool {
        let expected: CACornerMask = switch position {
        case .left: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .right: [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .bottom: [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
        return effect.layer?.maskedCorners == expected
    }

    func smokeUpdateHover(pointer: CGPoint, now: TimeInterval, dragging: Bool? = nil) {
        if let dragging { self.dragging = dragging }
        updateHover(pointer: pointer, now: now)
        layoutDocumentView()
    }

    var smokeLayoutDescription: String {
        let heights = sidebarRows.map { $0.frame.height }
        let windowWidths = sidebarRows.compactMap { row -> CGFloat? in
            if case .window = row.style { return row.frame.width }
            return nil
        }
        let itemBounds = stack.arrangedSubviews.reduce(CGRect.null) { $0.union($1.frame) }
        return "position=\(position.rawValue) frame=\(frame) natural=\(naturalContentWidth)x\(naturalContentHeight) clip=\(scroll.contentView.bounds) stack=\(stack.frame) items=\(itemBounds) windows=\(windowWidths.min() ?? -1)...\(windowWidths.max() ?? -1) scrollers=\(scroll.hasHorizontalScroller)/\(scroll.hasVerticalScroller) rows=\(heights) constraints=\(positionConstraints.map(\.isActive)) cross=\(stackCrossAxisConstraint?.isActive == true)"
    }
}

@MainActor
private final class BadgeLabel: NSTextField {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
}

@MainActor
private final class SidebarItemView: NSView, NSDraggingSource {
    enum Style {
        case group(id: String)
        case window(id: String, groupID: String)
        case appHeader
        case app(Int32)

        var belongsToGroup: Bool {
            switch self {
            case .group, .window: true
            case .appHeader, .app: false
            }
        }

        var isItem: Bool {
            switch self {
            case .window, .app: true
            case .group, .appHeader: false
            }
        }
    }

    fileprivate let style: Style
    fileprivate let iconKey: String?
    fileprivate let badgeKey: String?
    private let titleLabel: NSTextField
    private weak var iconView: NSImageView?
    private weak var badgeLabel: NSTextField?
    private let showsTitle: Bool
    private var badgeWidthConstraint: NSLayoutConstraint?
    private var badgeHeightConstraint: NSLayoutConstraint?
    private var badgeTrailingConstraint: NSLayoutConstraint?
    private var badgeTopConstraint: NSLayoutConstraint?
    private let onClick: (() -> Void)?
    private let onDraggingChanged: (Bool) -> Void
    private var mouseDownPoint: NSPoint?
    private var dragging = false
    private var trackingArea: NSTrackingArea?
    private var selected = false
    private var hovered = false

    init(title: String, icon: NSImage? = nil, iconKey: String? = nil,
         badgeKey: String? = nil, badge: String? = nil,
         showsTitle: Bool = true,
         style: Style, onClick: (() -> Void)?,
         onDraggingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.style = style
        self.iconKey = iconKey
        self.badgeKey = badgeKey
        self.showsTitle = showsTitle
        self.onClick = onClick
        self.onDraggingChanged = onDraggingChanged
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        setAccessibilityRole(onClick == nil ? .group : .button)
        setAccessibilityLabel(title)
        toolTip = title

        titleLabel.font = switch style {
        case .group, .appHeader: .systemFont(ofSize: 12, weight: .semibold)
        case .window, .app: .systemFont(ofSize: 13, weight: .regular)
        }
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        if showsTitle { addSubview(titleLabel) }

        let leading: CGFloat = 4
        var constraints: [NSLayoutConstraint] = []
        if showsTitle {
            let trailing = titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
            trailing.priority = .defaultHigh
            constraints += [
                trailing,
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
        }
        if let icon {
            let imageView = NSImageView(image: icon)
            iconView = imageView
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            let badgeLabel = BadgeLabel(labelWithString: "")
            self.badgeLabel = badgeLabel
            badgeLabel.alignment = .center
            badgeLabel.font = .systemFont(ofSize: 8, weight: .semibold)
            badgeLabel.textColor = .white
            badgeLabel.wantsLayer = true
            badgeLabel.layer?.backgroundColor = NSColor.systemRed.cgColor
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(badgeLabel)
            let width = badgeLabel.widthAnchor.constraint(equalToConstant: 7)
            let height = badgeLabel.heightAnchor.constraint(equalToConstant: 7)
            let trailing = badgeLabel.trailingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 3)
            let top = badgeLabel.topAnchor.constraint(equalTo: imageView.topAnchor, constant: -3)
            badgeWidthConstraint = width
            badgeHeightConstraint = height
            badgeTrailingConstraint = trailing
            badgeTopConstraint = top
            constraints += [
                imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 18),
                imageView.heightAnchor.constraint(equalToConstant: 18),
                trailing,
                top,
                width,
                height,
            ]
            if showsTitle {
                let imageLeading = imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
                imageLeading.priority = .defaultHigh
                constraints += [
                    imageLeading,
                    titleLabel.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 7)
                ]
            } else {
                constraints.append(imageView.centerXAnchor.constraint(equalTo: centerXAnchor))
            }
        } else {
            if showsTitle {
                constraints.append(titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading))
            }
        }
        let height: CGFloat = switch style {
        case .group, .appHeader: 32
        case .window, .app: 25
        }
        constraints.append(heightAnchor.constraint(equalToConstant: height))
        NSLayoutConstraint.activate(constraints)
        setBadge(badge)
        updateAppearance()
    }

    func setSelected(_ selected: Bool) {
        guard self.selected != selected else { return }
        self.selected = selected
        updateAppearance()
    }

    func setIcon(_ icon: NSImage) {
        iconView?.image = icon
    }

    func setContextMenu(_ menu: NSMenu) {
        self.menu = menu
        subviews.forEach { $0.menu = menu }
    }

    func setBadge(_ value: String?) {
        guard let badgeLabel else { return }
        guard let value else {
            badgeLabel.isHidden = true
            return
        }
        let isDot = value == "•"
        badgeLabel.stringValue = isDot ? "" : value
        let diameter: CGFloat = isDot ? 7 : max(12, min(20, CGFloat(value.count * 5 + 5)))
        badgeWidthConstraint?.constant = diameter
        badgeHeightConstraint?.constant = diameter
        badgeTrailingConstraint?.constant = isDot ? 1 : 3
        badgeTopConstraint?.constant = isDot ? -1 : -3
        badgeLabel.layer?.cornerRadius = diameter / 2
        badgeLabel.isHidden = false
        layoutSubtreeIfNeeded()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let trackingArea = NSTrackingArea(rect: .zero,
                                          options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                          owner: self)
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
        let pointer = window.map { convert($0.mouseLocationOutsideOfEventStream, from: nil) }
        setHovered(pointer.map { visibleRect.contains($0) } ?? false)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    fileprivate var smokeHeightIsValid: Bool {
        let expected: CGFloat = switch style {
        case .group, .appHeader: 32
        case .window, .app: 25
        }
        return abs(frame.height - expected) < 0.5
    }

    fileprivate var smokeTitleVisibilityIsValid: Bool {
        showsTitle == (titleLabel.superview != nil) && toolTip?.isEmpty == false
    }
    fileprivate var smokeShowsTitle: Bool { showsTitle }

    fileprivate var smokeHoverAppearanceIsValid: Bool {
        switch style {
        case .group, .appHeader:
            setHovered(true)
            return (layer?.backgroundColor == nil || layer?.backgroundColor == NSColor.clear.cgColor)
                && titleLabel.textColor == .labelColor
        case .window, .app:
            setHovered(true)
            let entered = layer?.backgroundColor == appAccentColor.cgColor
                && titleLabel.textColor == .white
            setHovered(false)
            return entered && layer?.backgroundColor == (selected ? appAccentColor : NSColor.clear).cgColor
                && titleLabel.textColor == (selected ? .white : .labelColor)
                && titleLabel.font == .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
                && layer?.cornerRadius == (selected ? 6 : 7)
                && isAccessibilitySelected() == selected
        }
    }

    fileprivate func smokeBadgeIsValid(text: String, diameter: CGFloat) -> Bool {
        guard let badgeLabel, !badgeLabel.isHidden else { return false }
        layoutSubtreeIfNeeded()
        return badgeLabel.stringValue == text
            && badgeLabel.layer?.backgroundColor == NSColor.systemRed.cgColor
            && badgeWidthConstraint?.constant == diameter
            && badgeHeightConstraint?.constant == diameter
            && badgeTrailingConstraint?.constant == 3
            && badgeTopConstraint?.constant == -3
            && abs(badgeLabel.frame.width - diameter) < 0.01
            && abs(badgeLabel.frame.height - diameter) < 0.01
            && abs((badgeLabel.layer?.bounds.width ?? 0) - diameter) < 0.01
            && abs((badgeLabel.layer?.bounds.height ?? 0) - diameter) < 0.01
            && badgeLabel.layer?.cornerRadius == diameter / 2
            && iconView?.image != nil
    }

    fileprivate var smokeDotBadgeIsValid: Bool {
        guard let badgeLabel, !badgeLabel.isHidden else { return false }
        layoutSubtreeIfNeeded()
        return badgeLabel.stringValue.isEmpty
            && badgeWidthConstraint?.constant == 7
            && badgeHeightConstraint?.constant == 7
            && badgeTrailingConstraint?.constant == 1
            && badgeTopConstraint?.constant == -1
            && abs(badgeLabel.frame.width - 7) < 0.01
            && abs(badgeLabel.frame.height - 7) < 0.01
            && abs((badgeLabel.layer?.bounds.width ?? 0) - 7) < 0.01
            && abs((badgeLabel.layer?.bounds.height ?? 0) - 7) < 0.01
            && badgeLabel.layer?.cornerRadius == 3.5
            && iconView?.image != nil
    }

    fileprivate var smokeBadgeIsHidden: Bool { badgeLabel?.isHidden == true }

    fileprivate var smokeBadgeLayoutDescription: String? {
        badgeLabel.map { "frame=\($0.frame) bounds=\($0.layer?.bounds ?? .zero) constraints=\(badgeWidthConstraint?.constant ?? -1)x\(badgeHeightConstraint?.constant ?? -1)" }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let origin = mouseDownPoint else { return }
        if case .group(let id) = style, id == GroupStore.ungroupedID { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - origin.x, point.y - origin.y) > 3 else { return }
        let item = NSPasteboardItem()
        switch style {
        case .app, .appHeader:
            mouseDownPoint = nil
            return
        case .group(let id): item.setString(id, forType: .openContextsGroup)
        case .window(let id, _): item.setString(id, forType: .openContextsWindow)
        }
        dragging = true
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        draggingItem.setDraggingFrame(bounds, contents: draggingImage())
        onDraggingChanged(true)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging, mouseDownPoint != nil { onClick?() }
        mouseDownPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        onDraggingChanged(false)
    }

    private func draggingImage() -> NSImage {
        guard let representation = bitmapImageRepForCachingDisplay(in: bounds) else {
            return NSImage(size: bounds.size)
        }
        cacheDisplay(in: bounds, to: representation)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(representation)
        return image
    }

    private func setHovered(_ hovered: Bool) {
        self.hovered = hovered
        updateAppearance()
    }

    private func updateAppearance() {
        guard style.isItem else { return }
        let highlighted = selected || hovered
        layer?.backgroundColor = highlighted ? appAccentColor.cgColor : NSColor.clear.cgColor
        layer?.cornerRadius = selected ? 6 : 7
        titleLabel.textColor = highlighted ? .white : .labelColor
        titleLabel.font = .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
        setAccessibilitySelected(selected)
    }
}

@MainActor
private final class SidebarStackView: NSStackView {
    var onDraggingUpdated: ((NSDraggingInfo) -> NSDragOperation)?
    var onPerformDrag: ((NSDraggingInfo) -> Bool)?
    var onDraggingChanged: ((_ active: Bool, _ restorePreview: Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.openContextsWindow, .openContextsGroup])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.openContextsWindow, .openContextsGroup])
    }

    override var isFlipped: Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDraggingChanged?(true, false)
        return onDraggingUpdated?(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDraggingUpdated?(sender) ?? []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onPerformDrag?(sender) ?? false
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDraggingChanged?(false, true)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        onDraggingChanged?(false, false)
    }
}

@MainActor
private final class GroupEndDropView: NSView {
    init(language: AppLanguage) {
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 12).isActive = true
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.text("Move group to end", language: language))
    }

    required init?(coder: NSCoder) { nil }

}

private extension NSPasteboard.PasteboardType {
    static let openContextsWindow = Self("com.opencontexts.window")
    static let openContextsGroup = Self("com.opencontexts.group")
}

private func applicationIconKey(for window: WindowInfo) -> String {
    "\(window.processID):\(window.appID)"
}
