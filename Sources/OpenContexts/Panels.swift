import AppKit
import OpenContextsCore
import QuartzCore

let appAccentColor = NSColor(srgbRed: 80 / 255, green: 151 / 255,
                            blue: 247 / 255, alpha: 1)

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
    private let stack = FlippedStackView()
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
         canCloseWindow: @escaping (String) -> Bool, onCloseWindow: @escaping (String) -> Void,
         windowPinPosition: @escaping (String) -> Int?,
         onTogglePin: @escaping (String) -> Void,
         onMoveWindow: @escaping WindowMove, onMoveGroup: @escaping GroupMove,
         onCreateGroup: @escaping (String) -> Void,
         onRenameGroup: @escaping (String, String) -> Void,
         onDeleteGroup: @escaping (String) -> Void) {
        self.displayScreen = screen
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
            pendingUpdate = PendingSidebarUpdate(groups: groups, windowsByGroup: windowsByGroup,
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
        guard groups != renderedGroups || windowsByGroup != renderedWindows
                || positionChanged || displayModeChanged || languageChanged || groupVisibilityChanged else {
            if presentationChanged {
                if position == .bottom { configureBottomItemWidths() }
                layoutPanel()
                layoutDocumentView()
            }
            return
        }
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
        hasVisibleContent = !visibleGroups.isEmpty || showCreateGroup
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
            naturalContentHeight = Self.contentHeight(groupCount: visibleGroups.count,
                                                      windowCount: visibleGroups.reduce(0) {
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
                    self.stack.arrangedSubviews.compactMap { $0 as? SidebarItemView }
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
            originalRowOrder = sidebarRows
            previewDrop = nil
            return
        }
        let next = pendingUpdate ?? PendingSidebarUpdate(
            groups: renderedGroups, windowsByGroup: renderedWindows,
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
        update(groups: next.groups, windowsByGroup: next.windowsByGroup,
               alwaysVisible: next.alwaysVisible, fullscreen: next.fullscreen,
               enabled: next.enabled, showUngrouped: next.showUngrouped,
               showCreateGroup: next.showCreateGroup, verticalAlignment: next.verticalAlignment,
               sidebarWidth: next.sidebarWidth,
               position: next.position, itemDisplayMode: next.itemDisplayMode,
               language: next.language)
    }

    private func restorePreviewOrder() {
        guard previewDrop != nil, let originalRowOrder,
              Set(originalRowOrder.map(ObjectIdentifier.init)) == Set(sidebarRows.map(ObjectIdentifier.init)) else {
            previewDrop = nil
            return
        }
        sidebarRows.forEach { stack.removeArrangedSubview($0) }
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
        guard let header = sidebarRows.firstIndex(where: {
            if case .group(let id) = $0.style { return id == groupID }
            return false
        }) else { return [] }
        return sidebarRows.dropFirst(header + 1).prefix {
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
        let rows = sidebarRows
        var currentGroup: String?
        for (index, row) in rows.enumerated() {
            let nextID = rows.dropFirst(index + 1).first.flatMap { row -> String? in
                if case .window(let id, _) = row.style { return id }
                return nil
            }
            switch row.style {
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
        for row in sidebarRows {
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

    private func applyPreview(_ drop: SidebarDrop) {
        var rows = sidebarRows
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
        sidebarRows.forEach { stack.removeArrangedSubview($0) }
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
        let windows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        let fixedViews = stack.arrangedSubviews.filter { view in
            guard let row = view as? SidebarItemView else { return true }
            if case .window = row.style { return false }
            return true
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

    fileprivate var smokeRowsAreCompact: Bool {
        let rows = stack.arrangedSubviews.compactMap { $0 as? SidebarItemView }
        return !rows.isEmpty && rows.allSatisfy(\.smokeHeightIsValid)
    }

    fileprivate func smokeWindowMenusAreValid(windowIDs: [String]) -> Bool {
        let rows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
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

    fileprivate func smokeCloseMenuWindow(_ id: String) {
        guard let menu = sidebarRows.first(where: {
            if case .window(let rowID, _) = $0.style { return rowID == id }
            return false
        })?.menu else { return }
        menuNeedsUpdate(menu)
        closeMenuWindow(menu.items[1])
    }

    fileprivate func smokeContextMenuKeepsExpanded(group: Bool) -> Bool {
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

    fileprivate var smokeRowHoverAppearanceIsValid: Bool {
        stack.arrangedSubviews.compactMap { $0 as? SidebarItemView }
            .allSatisfy(\.smokeHoverAppearanceIsValid)
    }

    fileprivate var smokeSelectedWindowIDs: [String] {
        sidebarRows.compactMap { row in
            guard case let .window(id, _) = row.style, row.isAccessibilitySelected() else { return nil }
            return id
        }
    }

    fileprivate var smokePositionLayoutIsValid: Bool {
        positionConstraints.count == 4 && positionConstraints.allSatisfy(\.isActive)
            && stackCrossAxisConstraint?.isActive == true
            && stack.orientation == (position == .bottom ? .horizontal : .vertical)
            && stack.spacing == 0
    }

    fileprivate var smokeTitleVisibilityIsValid: Bool {
        let windows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !windows.isEmpty && windows.allSatisfy(\.smokeTitleVisibilityIsValid)
    }

    fileprivate func smokeWindowItemsAreValid(showsTitle: Bool, maximumWidth: CGFloat) -> Bool {
        let windows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !windows.isEmpty && windows.allSatisfy {
            $0.smokeShowsTitle == showsTitle && $0.frame.width <= maximumWidth + 0.5
        }
    }

    fileprivate func smokeWindowWidthIs(_ expected: CGFloat) -> Bool {
        let windows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !windows.isEmpty && windows.allSatisfy { abs($0.frame.width - expected) <= 0.5 }
    }

    fileprivate func smokeBottomItemsFit(windowCount: Int, maximumWindowWidth: CGFloat) -> Bool {
        guard position == .bottom else { return false }
        let windows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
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

    fileprivate var smokeNaturalContentHeight: CGFloat { naturalContentHeight }
    fileprivate var smokeHasCreateGroupButton: Bool {
        stack.arrangedSubviews.contains { $0 is CallbackButton }
    }
    fileprivate var smokeRowOrder: [String] {
        sidebarRows.map {
            switch $0.style {
            case .group(let id): "g:\(id)"
            case .window(let id, _): "w:\(id)"
            }
        }
    }
    fileprivate func smokeWindowIdentity(_ id: String) -> ObjectIdentifier? {
        sidebarRows.first {
            if case .window(let rowID, _) = $0.style { return rowID == id }
            return false
        }.map(ObjectIdentifier.init)
    }
    fileprivate func smokeBeginDrag() { sourceDraggingChanged(true) }
    fileprivate func smokePreviewWindow(_ id: String, groupID: String, beforeWindowID: String?) {
        preview(.window(id: id, groupID: groupID, beforeWindowID: beforeWindowID))
    }
    fileprivate var smokeRowCoordinates: [CGFloat] {
        sidebarRows.flatMap { row in
            [primaryMid(row.frame) - 1, primaryMid(row.frame) + 1, primaryMax(row.frame) - 1]
        }
    }
    fileprivate func smokePreviewWindow(_ id: String, at coordinate: CGFloat) {
        guard let destination = windowDestination(at: coordinate),
              let drop = normalizedWindowDrop(id: id, destination: destination) else { return }
        preview(drop)
    }
    fileprivate func smokeWindowSelfHitKeepsPreview(_ id: String, groupID: String) -> Bool {
        let before = smokeRowOrder
        guard let drop = normalizedWindowDrop(
            id: id, destination: (groupID: groupID, beforeWindowID: id)
        ) else { return false }
        preview(drop)
        return smokeRowOrder == before
    }
    fileprivate func smokePreviewGroup(_ id: String, beforeGroupID: String?) {
        preview(.group(id: id, beforeGroupID: beforeGroupID))
    }
    fileprivate func smokeDestinationExited() {
        destinationDraggingChanged(false, restorePreview: true)
    }
    fileprivate func smokeDestinationEntered() {
        destinationDraggingChanged(true, restorePreview: false)
    }
    fileprivate var smokeIsDragging: Bool { dragging }
    fileprivate func smokeCommitPreview() {
        if let previewDrop { commit(previewDrop) }
    }
    fileprivate func smokeEndDrag() { sourceDraggingChanged(false) }
    fileprivate var smokeHasOverflow: Bool {
        position == .bottom
            ? naturalContentWidth > scroll.contentSize.width && stack.frame.width > scroll.contentSize.width
            : naturalContentHeight > scroll.contentSize.height && stack.frame.height > scroll.contentSize.height
    }
    fileprivate var smokeVerticalScrollerIsEnabled: Bool {
        position != .bottom && scroll.hasVerticalScroller
    }

    fileprivate func smokeScrollLastWindowIntoView() -> Bool {
        guard let row = stack.arrangedSubviews.compactMap({ $0 as? SidebarItemView }).last else { return false }
        row.scrollToVisible(row.bounds)
        scroll.reflectScrolledClipView(scroll.contentView)
        return scroll.contentView.bounds.intersects(row.convert(row.bounds, to: scroll.contentView))
    }

    fileprivate func smokeStopHoverPolling() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    fileprivate func smokeApplyBadges(_ badges: [String: String]) { updateBadges(badges) }
    fileprivate func smokeBadgesAreValid(text: String, diameter: CGFloat) -> Bool {
        let rows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !rows.isEmpty && rows.allSatisfy { $0.smokeBadgeIsValid(text: text, diameter: diameter) }
    }
    fileprivate var smokeDotBadgesAreValid: Bool {
        let rows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !rows.isEmpty && rows.allSatisfy(\.smokeDotBadgeIsValid)
    }

    fileprivate var smokeBadgesAreHidden: Bool {
        let rows = sidebarRows.filter { if case .window = $0.style { return true }; return false }
        return !rows.isEmpty && rows.allSatisfy(\.smokeBadgeIsHidden)
    }

    fileprivate var smokeBadgeLayoutDescription: String {
        sidebarRows.compactMap { $0.smokeBadgeLayoutDescription }.joined(separator: ", ")
    }

    fileprivate var smokeSidebarFrames: (edge: NSRect, expanded: NSRect) { sidebarFrames() }
    fileprivate var smokeIsHidden: Bool { !isVisible }
    fileprivate var smokeRoundedCornersAreValid: Bool {
        let expected: CACornerMask = switch position {
        case .left: [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .right: [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .bottom: [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        }
        return effect.layer?.maskedCorners == expected
    }

    fileprivate func smokeUpdateHover(pointer: CGPoint, now: TimeInterval, dragging: Bool? = nil) {
        if let dragging { self.dragging = dragging }
        updateHover(pointer: pointer, now: now)
        layoutDocumentView()
    }

    fileprivate var smokeLayoutDescription: String {
        let heights = stack.arrangedSubviews.compactMap { ($0 as? SidebarItemView)?.frame.height }
        let windowWidths = sidebarRows.compactMap { row -> CGFloat? in
            if case .window = row.style { return row.frame.width }
            return nil
        }
        let itemBounds = stack.arrangedSubviews.reduce(CGRect.null) { $0.union($1.frame) }
        return "position=\(position.rawValue) frame=\(frame) natural=\(naturalContentWidth)x\(naturalContentHeight) clip=\(scroll.contentView.bounds) stack=\(stack.frame) items=\(itemBounds) windows=\(windowWidths.min() ?? -1)...\(windowWidths.max() ?? -1) scrollers=\(scroll.hasHorizontalScroller)/\(scroll.hasVerticalScroller) rows=\(heights) constraints=\(positionConstraints.map(\.isActive)) cross=\(stackCrossAxisConstraint?.isActive == true)"
    }
}

@MainActor
final class SwitcherPanel: NSPanel {
    struct GroupTab: Equatable {
        let group: WindowGroup
        let count: Int
    }

    struct GroupScope {
        let selectedID: String?
        let tabs: [GroupTab]
        let windowGroupNames: [String: String]
        let shortcut: String?
    }

    private let stack = FlippedStackView()
    private let scroll = NSScrollView()
    private let groupStack = NSStackView()
    private let groupScroll = NSScrollView()
    private var groupBarHeight: NSLayoutConstraint!
    private var displayedGroupTabs: [GroupTab] = []
    private var displayedGroupID: String?
    private var groupLanguage: AppLanguage?
    private weak var selectedGroupTab: NSButton?
    private let groupModeButton: CallbackButton
    private let queryLabel = NSTextField(labelWithString: "")
    private let searchCaret = NSView()
    private var searchCaretLeading: NSLayoutConstraint?
    private var searchCaretTrailing: NSLayoutConstraint?
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyHint = NSTextField(labelWithString: "")
    private let emptyState = NSStackView()
    private let onActivate: (String) -> Void
    private let onSelect: (String) -> Void
    private let onSelectGroup: (String) -> Void
    private let displayScreen: NSScreen
    private weak var selectedRow: SwitcherRow?
    private var hoverOrigin = NSEvent.mouseLocation

    init(screen: NSScreen, onActivate: @escaping (String) -> Void,
         onSelect: @escaping (String) -> Void,
         onSelectGroup: @escaping (String) -> Void = { _ in },
         onToggleGroups: @escaping () -> Void = {}) {
        self.displayScreen = screen
        self.onActivate = onActivate
        self.onSelect = onSelect
        self.onSelectGroup = onSelectGroup
        groupModeButton = CallbackButton(title: "", height: SwitcherRow.height, horizontalPadding: 16,
                                         callback: onToggleGroups)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)

        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .aqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true

        let header = NSView()
        let searchIcon = NSImageView()
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        searchIcon.contentTintColor = .secondaryLabelColor
        queryLabel.font = .systemFont(ofSize: 13)
        queryLabel.lineBreakMode = .byTruncatingTail
        queryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchCaret.isHidden = true
        searchCaret.wantsLayer = true
        searchCaret.layer?.backgroundColor = appAccentColor.cgColor
        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        groupModeButton.isHidden = true
        let controls = NSStackView(views: [countLabel, groupModeButton])
        controls.alignment = .centerY
        controls.spacing = 8
        for view in [searchIcon, queryLabel, controls, searchCaret] {
            view.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(view)
        }
        header.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(header)
        searchCaretLeading = searchCaret.leadingAnchor.constraint(equalTo: queryLabel.leadingAnchor)
        searchCaretTrailing = searchCaret.leadingAnchor.constraint(equalTo: queryLabel.trailingAnchor)
        searchCaretLeading?.isActive = true

        let emptyIcon = NSImageView()
        emptyIcon.image = searchIcon.image
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.widthAnchor.constraint(equalToConstant: 28).isActive = true
        emptyIcon.heightAnchor.constraint(equalToConstant: 28).isActive = true
        emptyTitle.font = .systemFont(ofSize: 13)
        emptyTitle.textColor = .secondaryLabelColor
        emptyHint.font = .systemFont(ofSize: 12)
        emptyHint.textColor = .secondaryLabelColor
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 8
        [emptyIcon, emptyTitle, emptyHint].forEach { emptyState.addArrangedSubview($0) }
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(emptyState)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        groupScroll.drawsBackground = false
        groupScroll.hasHorizontalScroller = true
        groupScroll.scrollerStyle = .overlay
        groupScroll.autohidesScrollers = true
        groupScroll.translatesAutoresizingMaskIntoConstraints = false
        groupScroll.isHidden = true
        groupStack.orientation = .horizontal
        groupStack.alignment = .centerY
        groupStack.spacing = 4
        groupStack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        groupScroll.documentView = groupStack
        background.addSubview(groupScroll)
        groupBarHeight = groupScroll.heightAnchor.constraint(equalToConstant: 0)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        background.addSubview(scroll)
        background.addSubview(divider)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            header.topAnchor.constraint(equalTo: background.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 40),
            searchIcon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            searchIcon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),
            queryLabel.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 10),
            queryLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            queryLabel.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -12),
            searchCaret.widthAnchor.constraint(equalToConstant: 2),
            searchCaret.heightAnchor.constraint(equalToConstant: 16),
            searchCaret.centerYAnchor.constraint(equalTo: queryLabel.centerYAnchor),
            controls.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            controls.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            divider.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: groupScroll.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            groupScroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            groupScroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            groupScroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            groupBarHeight,
            scroll.topAnchor.constraint(equalTo: groupScroll.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        contentView = background
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(results: [WindowSearch.Match], selectedIndex: Int, query: String = "",
              groupBySpace: Bool = false,
              totalWindowCount: Int? = nil, language: AppLanguage = .system, searchFocused: Bool = false) {
        update(results: results, selectedIndex: selectedIndex, resetHover: true,
               groupBySpace: groupBySpace, query: query, totalWindowCount: totalWindowCount,
               language: language, searchFocused: searchFocused)
        present()
    }

    func present() {
        orderFrontRegardless()
        layoutDocumentView()
        revealSelectedRow()
    }

    func update(results: [WindowSearch.Match], selectedIndex: Int, resetHover: Bool = false,
                groupBySpace: Bool = false,
                query: String = "", totalWindowCount: Int? = nil, language: AppLanguage = .system,
                searchFocused: Bool = false, scope: GroupScope? = nil,
                numberLabels: [String: String]? = nil, numberPrefix: String = "") {
        if resetHover {
            hoverOrigin = NSEvent.mouseLocation
        }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupChanged = updateGroupBar(scope, language: language)
        queryLabel.stringValue = query.isEmpty ? L10n.text("Type an app name or window title", language: language) : query
        queryLabel.textColor = query.isEmpty ? .secondaryLabelColor : .labelColor
        queryLabel.setAccessibilityLabel(L10n.text("Window search", language: language))
        updateSearchCaret(focused: searchFocused, empty: query.isEmpty)
        countLabel.stringValue = L10n.format(query.isEmpty ? "%@ windows" : "%@ results",
                                            String(results.count), language: language)
        let emptyGroup = scope?.selectedID != nil && totalWindowCount == 0
        emptyTitle.stringValue = L10n.text(emptyGroup ? "No windows in this group" : "No matching windows", language: language)
        emptyHint.stringValue = L10n.text("Try an app name or window title", language: language)
        emptyHint.isHidden = emptyGroup
        emptyState.isHidden = !results.isEmpty
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        var selectedRow: SwitcherRow?
        var sectionCount = 0
        var previousSpaceID: UInt64?
        for (index, match) in results.enumerated() {
            let window = match.window
            if groupBySpace, index == 0 || previousSpaceID != window.space?.id {
                let title: String
                if let space = window.space {
                    title = L10n.format(space.isFullscreen ? "Full screen %@" : "Desktop %@", String(space.index), language: language)
                        + (space.isCurrent ? " · " + L10n.text("Current", language: language) : "")
                } else {
                    title = L10n.text("Current desktop", language: language)
                }
                let label = NSTextField(labelWithString: title)
                label.font = .systemFont(ofSize: 12, weight: .semibold)
                label.textColor = .secondaryLabelColor
                label.setContentHuggingPriority(.required, for: .horizontal)
                let line = NSBox()
                line.boxType = .separator
                let header = NSStackView(views: [label, line])
                header.identifier = NSUserInterfaceItemIdentifier("space-header")
                header.orientation = .horizontal
                header.alignment = .centerY
                header.spacing = 8
                stack.addArrangedSubview(header)
                header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
                header.heightAnchor.constraint(equalToConstant: 26).isActive = true
                sectionCount += 1
            }
            previousSpaceID = window.space?.id
            let row = SwitcherRow(
                match: match, selected: index == selectedIndex,
                groupName: scope?.selectedID == nil ? scope?.windowGroupNames[window.id] : nil,
                number: numberLabels?[window.id], showsNumbers: numberLabels != nil, numberPrefix: numberPrefix,
                onPointerMove: { [weak self] pointer in
                    guard self?.canHover(at: pointer) == true else { return }
                    self?.onSelect(window.id)
                },
                action: { [weak self] in self?.onActivate(window.id) }
            )
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
            if index == selectedIndex { selectedRow = row }
        }

        let area = displayScreen.visibleFrame
        let width = max(320, min(600, area.width - 48))
        let minimumListHeight: CGFloat = scope?.selectedID == nil ? 100 : 76
        let height = min(max(CGFloat(totalWindowCount ?? results.count) * SwitcherRow.height
                             + CGFloat(sectionCount) * 26 + 16, minimumListHeight)
                         + 40 + groupBarHeight.constant,
                         max(140, area.height - 80))
        setFrame(NSRect(x: area.midX - width / 2, y: area.midY - height / 2,
                        width: width, height: height), display: true)
        layoutDocumentView()
        if groupChanged, let selectedGroupTab {
            selectedGroupTab.scrollToVisible(selectedGroupTab.bounds)
        }
        self.selectedRow = selectedRow
        revealSelectedRow()
    }

    func hideSwitcher() {
        updateSearchCaret(focused: false, empty: true)
        orderOut(nil)
    }

    private func updateSearchCaret(focused: Bool, empty: Bool) {
        searchCaretLeading?.isActive = false
        searchCaretTrailing?.isActive = false
        (empty ? searchCaretLeading : searchCaretTrailing)?.isActive = true
        searchCaret.isHidden = !focused
        guard focused else {
            searchCaret.layer?.removeAnimation(forKey: "searchCaretBlink")
            return
        }
        if searchCaret.layer?.animation(forKey: "searchCaretBlink") == nil {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = 0
            animation.duration = 0.5
            animation.repeatCount = .infinity
            animation.autoreverses = true
            searchCaret.layer?.add(animation, forKey: "searchCaretBlink")
        }
    }

    private func canHover(at pointer: NSPoint) -> Bool {
        guard pointer != hoverOrigin else { return false }
        hoverOrigin = pointer
        return true
    }

    private func layoutDocumentView() {
        contentView?.layoutSubtreeIfNeeded()
        if !groupScroll.isHidden {
            groupStack.setFrameSize(groupStack.fittingSize)
            groupStack.layoutSubtreeIfNeeded()
        }
        scroll.layoutSubtreeIfNeeded()
        let fitting = stack.fittingSize
        stack.setFrameSize(NSSize(width: max(scroll.contentSize.width, 1),
                                  height: max(fitting.height, scroll.contentSize.height)))
        stack.layoutSubtreeIfNeeded()
    }

    private func updateGroupBar(_ scope: GroupScope?, language: AppLanguage) -> Bool {
        let selectedID = scope?.selectedID
        groupModeButton.isHidden = scope == nil
        let mode = L10n.text(selectedID == nil ? "Groups" : "All windows", language: language)
        let keys = scope?.shortcut ?? (selectedID == nil ? "← / →" : "⇧← / ⇧→")
        styleGroupButton(groupModeButton, name: mode, detail: keys)
        groupScroll.isHidden = selectedID == nil
        groupBarHeight.constant = selectedID == nil ? 0 : SwitcherRow.height + 8
        let tabs = selectedID == nil ? [] : scope?.tabs ?? []
        guard tabs != displayedGroupTabs || selectedID != displayedGroupID || language != groupLanguage else { return false }
        displayedGroupTabs = tabs
        displayedGroupID = selectedID
        groupLanguage = language
        selectedGroupTab = nil
        for tab in groupStack.arrangedSubviews {
            groupStack.removeArrangedSubview(tab)
            tab.removeFromSuperview()
        }
        for tab in tabs {
            let groupID = tab.group.id
            let name = groupID == GroupStore.ungroupedID ? L10n.text("Ungrouped", language: language) : tab.group.name
            let button = CallbackButton(title: name, height: SwitcherRow.height, horizontalPadding: 16) { [weak self] in
                self?.onSelectGroup(groupID)
            }
            let selected = groupID == selectedID
            button.isEnabled = tab.count > 0
            button.toolTip = name
            styleGroupButton(button, name: name, detail: String(tab.count), selected: selected)
            button.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
            button.setAccessibilitySelected(selected)
            if selected { selectedGroupTab = button }
            groupStack.addArrangedSubview(button)
        }
        return true
    }

    private func styleGroupButton(_ button: NSButton, name: String, detail: String, selected: Bool = false) {
        button.alignment = .center
        button.cell?.lineBreakMode = .byTruncatingTail
        button.wantsLayer = true
        button.layer?.cornerRadius = SwitcherRow.cornerRadius
        button.layer?.backgroundColor = selected ? appAccentColor.cgColor : nil
        let title = NSMutableAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: selected ? .medium : .regular),
            .foregroundColor: selected ? NSColor.white : .labelColor
        ])
        title.append(NSAttributedString(string: "  \(detail)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: selected ? NSColor.white : .secondaryLabelColor
        ]))
        button.attributedTitle = title
        button.setAccessibilityLabel("\(name), \(detail)")
    }

    private func revealSelectedRow() {
        guard let selectedRow else { return }
        selectedRow.scrollToVisible(selectedRow.bounds)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    fileprivate var smokeLayoutIsValid: Bool {
        guard stack.arrangedSubviews.count >= 12,
              stack.arrangedSubviews.allSatisfy({ $0.frame.height <= 28.5 }),
              stack.arrangedSubviews.compactMap({ $0 as? SwitcherRow }).allSatisfy({
                  $0.smokeColumnsAreValid && $0.smokeHitRegionsRouteToRow
                      && $0.smokeSelectionAppearanceIsValid
              }),
              let selectedRow else { return false }
        return frame.width <= 600.5
            && frame.height <= displayScreen.visibleFrame.height - 79
            && stack.frame.height > scroll.contentSize.height
            && scroll.contentView.bounds.intersects(selectedRow.convert(selectedRow.bounds, to: scroll.contentView))
    }

    fileprivate var smokeLayoutDescription: String {
        let selectedRect = selectedRow.map { $0.convert($0.bounds, to: scroll.contentView) } ?? .zero
        let rows = stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }
        return "frame=\(frame) stack=\(stack.frame) clip=\(scroll.contentView.bounds) selected=\(selectedRect) columns=\(rows.filter { !$0.smokeColumnsAreValid }.count) hits=\(rows.filter { !$0.smokeHitRegionsRouteToRow }.count) rows=\(stack.arrangedSubviews.map { $0.frame.height })"
    }

    fileprivate func smokeMove(to index: Int, pointer: NSPoint) {
        let rows = stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }
        guard rows.indices.contains(index) else { return }
        rows[index].smokePointerMove(pointer)
    }

    fileprivate var smokeHighlightedIndices: [Int] {
        stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }.enumerated().compactMap {
            $0.element.smokeHighlighted ? $0.offset : nil
        }
    }

    fileprivate var smokeHoverOrigin: NSPoint { hoverOrigin }

    fileprivate var smokeSearchHeader: (query: String, count: String, empty: Bool, hasSelection: Bool) {
        (queryLabel.stringValue, countLabel.stringValue, !emptyState.isHidden, selectedRow != nil)
    }

    fileprivate var smokeSearchCaret: (visible: Bool, blinking: Bool, frame: NSRect, queryAlignmentRect: NSRect) {
        (!searchCaret.isHidden, searchCaret.layer?.animation(forKey: "searchCaretBlink") != nil,
         searchCaret.frame, queryLabel.alignmentRect(forFrame: queryLabel.frame))
    }

    fileprivate var smokeSearchHighlightsAreValid: Bool {
        stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }.allSatisfy { $0.smokeSearchHighlightsAreValid }
    }

    fileprivate var smokeSpaceHeaders: [String] {
        stack.arrangedSubviews.filter { $0.identifier?.rawValue == "space-header" }.compactMap {
            $0.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
        }
    }

    fileprivate var smokeTextLayouts: [[NSRect]] {
        stack.arrangedSubviews.compactMap { ($0 as? SwitcherRow)?.smokeTextLayout }
    }

    fileprivate var smokeNumberFrames: [NSRect?] {
        stack.arrangedSubviews.compactMap { ($0 as? SwitcherRow).map(\.smokeNumberFrame) }
    }

    fileprivate var smokeGroupButtons: [NSButton] {
        groupScroll.isHidden ? [] : groupStack.arrangedSubviews.compactMap { $0 as? NSButton }
    }

    fileprivate var smokeSelectedGroupIsVisible: Bool {
        guard let selectedGroupTab else { return false }
        return groupScroll.contentView.bounds.intersects(
            selectedGroupTab.convert(selectedGroupTab.bounds, to: groupScroll.contentView)
        )
    }

    fileprivate var smokeModeControlIsVisible: Bool {
        !groupModeButton.isHidden && groupModeButton.frame.width >= groupModeButton.attributedTitle.size().width
    }

    fileprivate var smokeSelectedWindowLabel: String? { selectedRow?.accessibilityLabel() }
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
         onDraggingChanged: @escaping (Bool) -> Void) {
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
        case .group: .systemFont(ofSize: 12, weight: .semibold)
        case .window: .systemFont(ofSize: 13, weight: .regular)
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
        case .group: 32
        case .window: 25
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
        case .group: 32
        case .window: 25
        }
        return abs(frame.height - expected) < 0.5
    }

    fileprivate var smokeTitleVisibilityIsValid: Bool {
        showsTitle == (titleLabel.superview != nil) && toolTip?.isEmpty == false
    }
    fileprivate var smokeShowsTitle: Bool { showsTitle }

    fileprivate var smokeHoverAppearanceIsValid: Bool {
        switch style {
        case .group:
            setHovered(true)
            return (layer?.backgroundColor == nil || layer?.backgroundColor == NSColor.clear.cgColor)
                && titleLabel.textColor == .labelColor
        case .window:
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

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let origin = mouseDownPoint else { return }
        if case .group(let id) = style, id == GroupStore.ungroupedID { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - origin.x, point.y - origin.y) > 3 else { return }
        dragging = true
        let item = NSPasteboardItem()
        switch style {
        case .group(let id): item.setString(id, forType: .openContextsGroup)
        case .window(let id, _): item.setString(id, forType: .openContextsWindow)
        }
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        draggingItem.setDraggingFrame(bounds, contents: draggingImage())
        onDraggingChanged(true)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging { onClick?() }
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
        guard case .window = style else { return }
        let highlighted = selected || hovered
        layer?.backgroundColor = highlighted ? appAccentColor.cgColor : NSColor.clear.cgColor
        layer?.cornerRadius = selected ? 6 : 7
        titleLabel.textColor = highlighted ? .white : .labelColor
        titleLabel.font = .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
        setAccessibilitySelected(selected)
    }
}

@MainActor
private final class SwitcherRow: NSButton {
    static let height: CGFloat = 28
    static let cornerRadius: CGFloat = 6

    private let callback: () -> Void
    private let appLabel: NSTextField
    private let numberLabel: NSTextField?
    private let iconView: NSImageView
    private let titleLabel: NSTextField
    private let selected: Bool
    private let onPointerMove: (NSPoint) -> Void
    private var trackingArea: NSTrackingArea?

    /// Width of the number column: two monospaced digits at 13 pt.
    static let numberWidth: CGFloat = 18

    /// - Parameters:
    ///   - number: the row's number, or nil when it has none.
    ///   - showsNumbers: whether the switcher shows a number column at all; rows without a number keep it blank.
    ///   - numberPrefix: the typed digits, marked like search matches.
    init(match: WindowSearch.Match, selected: Bool, groupName: String? = nil,
         number: String? = nil, showsNumbers: Bool = false, numberPrefix: String = "",
         onPointerMove: @escaping (NSPoint) -> Void,
         action: @escaping () -> Void) {
        let window = match.window
        callback = action
        self.onPointerMove = onPointerMove
        appLabel = NSTextField(labelWithString: window.appName)
        numberLabel = showsNumbers ? NSTextField(labelWithString: number ?? "") : nil
        iconView = NSImageView(image: applicationIcon(for: window))
        titleLabel = NSTextField(labelWithString: window.displayTitle)
        self.selected = selected
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.backgroundColor = selected ? appAccentColor.cgColor : NSColor.clear.cgColor
        let textColor = selected ? NSColor.white : NSColor.labelColor
        appLabel.alignment = .right
        appLabel.font = .systemFont(ofSize: 13)
        appLabel.textColor = textColor
        appLabel.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: 13, weight: selected ? .medium : .regular)
        titleLabel.textColor = textColor
        titleLabel.lineBreakMode = .byTruncatingTail
        for (label, ranges) in [(appLabel, match.appRanges), (titleLabel, match.titleRanges)] where !ranges.isEmpty {
            let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
            for range in ranges {
                text.addAttributes([.backgroundColor: NSColor(srgbRed: 1, green: 229 / 255,
                                                              blue: 138 / 255, alpha: 1),
                                    .foregroundColor: NSColor.black], range: range)
            }
            label.attributedStringValue = text
        }
        if let numberLabel {
            numberLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            numberLabel.textColor = selected ? NSColor.white.withAlphaComponent(0.9) : .secondaryLabelColor
            numberLabel.alignment = .left
            if let number, !numberPrefix.isEmpty, number.hasPrefix(numberPrefix) {
                let text = NSMutableAttributedString(attributedString: numberLabel.attributedStringValue)
                text.addAttributes([.backgroundColor: NSColor(srgbRed: 1, green: 229 / 255, blue: 138 / 255, alpha: 1),
                                    .foregroundColor: NSColor.black],
                                   range: NSRange(location: 0, length: (numberPrefix as NSString).length))
                numberLabel.attributedStringValue = text
            }
            numberLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(numberLabel)
            NSLayoutConstraint.activate([
                numberLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                numberLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                numberLabel.widthAnchor.constraint(equalToConstant: Self.numberWidth)
            ])
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        iconView.imageScaling = .scaleProportionallyDown
        [appLabel, iconView, titleLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        let trailingView: NSLayoutXAxisAnchor
        if let groupName {
            let groupLabel = NSTextField(labelWithString: groupName)
            groupLabel.font = .systemFont(ofSize: 11, weight: .medium)
            groupLabel.textColor = selected ? .white : .secondaryLabelColor
            groupLabel.lineBreakMode = .byTruncatingTail
            groupLabel.setContentHuggingPriority(.required, for: .horizontal)
            groupLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(groupLabel)
            NSLayoutConstraint.activate([
                groupLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                groupLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                groupLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 86),
                titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32)
            ])
            trailingView = groupLabel.leadingAnchor
        } else {
            trailingView = trailingAnchor
        }
        NSLayoutConstraint.activate([
            appLabel.leadingAnchor.constraint(equalTo: numberLabel?.trailingAnchor ?? leadingAnchor,
                                              constant: numberLabel == nil ? 12 : 8),
            appLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            appLabel.widthAnchor.constraint(equalToConstant: 150),
            iconView.leadingAnchor.constraint(equalTo: appLabel.trailingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: trailingView, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        target = self
        self.action = #selector(invoke)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setAccessibilityLabel([number, window.appName, window.displayTitle, groupName].compactMap { $0 }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let trackingArea = NSTrackingArea(rect: .zero,
                                          options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                          owner: self)
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) { selectUnderPointer(event) }
    override func mouseMoved(with event: NSEvent) { selectUnderPointer(event) }

    fileprivate var smokeHighlighted: Bool { layer?.backgroundColor == appAccentColor.cgColor }
    fileprivate func smokePointerMove(_ pointer: NSPoint) { onPointerMove(pointer) }

    private func selectUnderPointer(_ event: NSEvent) {
        guard let window, visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        onPointerMove(window.convertPoint(toScreen: event.locationInWindow))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    fileprivate var smokeColumnsAreValid: Bool {
        appLabel.alignment == .right && appLabel.frame.maxX < iconView.frame.minX
            && iconView.frame.maxX < titleLabel.frame.minX
    }

    fileprivate var smokeHitRegionsRouteToRow: Bool {
        let appPoint = appLabel.convert(NSPoint(x: appLabel.bounds.midX, y: appLabel.bounds.midY), to: superview)
        let iconPoint = iconView.convert(NSPoint(x: iconView.bounds.midX, y: iconView.bounds.midY), to: superview)
        let titlePoint = titleLabel.convert(NSPoint(x: titleLabel.bounds.midX, y: titleLabel.bounds.midY), to: superview)
        return hitTest(appPoint) === self && hitTest(iconPoint) === self && hitTest(titlePoint) === self
    }

    fileprivate var smokeSelectionAppearanceIsValid: Bool {
        selected
            ? layer?.backgroundColor == appAccentColor.cgColor
                && appLabel.textColor == .white && titleLabel.textColor == .white
            : layer?.backgroundColor == NSColor.clear.cgColor
                && appLabel.textColor == .labelColor && titleLabel.textColor == .labelColor
    }

    fileprivate var smokeSearchHighlightsAreValid: Bool {
        var highlighted = false
        var valid = true
        let yellow = NSColor(srgbRed: 1, green: 229 / 255, blue: 138 / 255, alpha: 1)
        for label in [appLabel, titleLabel] {
            let text = label.attributedStringValue
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
                if let background = attributes[.backgroundColor] as? NSColor {
                    highlighted = true
                    valid = valid && background == yellow && attributes[.foregroundColor] as? NSColor == .black
                        && attributes[.underlineStyle] == nil
                } else {
                    valid = valid && attributes[.foregroundColor] as? NSColor == (selected ? .white : .labelColor)
                }
            }
        }
        return highlighted && valid && (selected ? smokeHighlighted : !smokeHighlighted)
    }

    fileprivate var smokeNumberFrame: NSRect? { numberLabel?.frame }

    fileprivate var smokeTextLayout: [NSRect] {
        [appLabel, titleLabel].flatMap { label in
            [label.frame, label.attributedStringValue.boundingRect(
                with: NSSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin])]
        }
    }

    @objc private func invoke() { callback() }
}

@MainActor
private final class FlippedStackView: NSStackView {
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

@MainActor
private final class CallbackButton: NSButton {
    private let callback: () -> Void
    private let horizontalPadding: CGFloat

    init(title: String, height: CGFloat = 30, horizontalPadding: CGFloat = 0, callback: @escaping () -> Void) {
        self.callback = callback
        self.horizontalPadding = horizontalPadding
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .recessed
        isBordered = false
        alignment = .left
        target = self
        action = #selector(invoke)
        heightAnchor.constraint(equalToConstant: height).isActive = true
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += horizontalPadding
        return size
    }

    @objc private func invoke() { callback() }
}

private extension NSPasteboard.PasteboardType {
    static let openContextsWindow = Self("com.opencontexts.window")
    static let openContextsGroup = Self("com.opencontexts.group")
}

private extension CGRect {
    func approximatelyEquals(_ other: CGRect) -> Bool {
        abs(minX - other.minX) < 0.5 && abs(minY - other.minY) < 0.5
            && abs(width - other.width) < 0.5 && abs(height - other.height) < 0.5
    }
}

@MainActor
private func applicationIcon(for window: WindowInfo) -> NSImage {
    resolvedApplicationIcon(for: window) ?? fallbackApplicationIcon(for: window)
}

private func applicationIconKey(for window: WindowInfo) -> String {
    "\(window.processID):\(window.appID)"
}

@MainActor
private func resolvedApplicationIcon(for window: WindowInfo) -> NSImage? {
    let source = NSRunningApplication(processIdentifier: window.processID)?.icon
        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.appID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    guard let source else { return nil }
    let icon = (source.copy() as? NSImage) ?? source
    icon.size = NSSize(width: 24, height: 24)
    return icon
}

@MainActor
private func fallbackApplicationIcon(for window: WindowInfo) -> NSImage {
    let source = NSImage(systemSymbolName: "macwindow", accessibilityDescription: window.displayTitle)
        ?? NSImage(size: NSSize(width: 24, height: 24))
    let icon = (source.copy() as? NSImage) ?? source
    icon.size = NSSize(width: 24, height: 24)
    return icon
}

@MainActor
enum PanelSmokeCheck {
    static func run() -> Bool {
        _ = NSApplication.shared
        guard WindowService.focusSelfCheck() else { return fail("focused window changes were not published") }
        guard WindowService.closingSelfCheck() else { return fail("window close affected another window") }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return false }
        guard SidebarWidthSlider.selfCheck() else { return fail("sidebar width slider mismatch") }
        guard SettingsView.selfCheck() else { return fail("settings page layout mismatch") }

        var windowMoves: [(String, String, String?)] = []
        var groupMoves: [(String, String?)] = []
        var closedWindowIDs: [String] = []
        let sidebar = SidebarPanel(
            screen: screen,
            onActivate: { _ in },
            canCloseWindow: { $0 != "smoke-2" },
            onCloseWindow: { closedWindowIDs.append($0) },
            windowPinPosition: { $0 == "smoke-1" ? 1 : nil },
            onTogglePin: { _ in },
            onMoveWindow: { id, groupID, beforeID, _ in windowMoves.append((id, groupID, beforeID)) },
            onMoveGroup: { groupMoves.append(($0, $1)) },
            onCreateGroup: { _ in },
            onRenameGroup: { _, _ in },
            onDeleteGroup: { _ in }
        )
        sidebar.smokeStopHoverPolling()
        let windows = (0..<200).map {
            WindowInfo(id: "smoke-\($0)", appID: "smoke", appName: "Smoke",
                       title: "Window \($0) " + String(repeating: "Long title ", count: 40),
                       processID: ProcessInfo.processInfo.processIdentifier)
        }
        let groups = [WindowGroup(id: GroupStore.ungroupedID, name: "未分组")]
        let area = screen.visibleFrame
        var measuredHeights: [Int: CGFloat] = [:]
        for count in [0, 1, 3] {
            sidebar.update(groups: groups,
                           windowsByGroup: [GroupStore.ungroupedID: Array(windows.prefix(count))],
                           alwaysVisible: true, fullscreen: false, position: .right)
            sidebar.contentView?.layoutSubtreeIfNeeded()
            measuredHeights[count] = sidebar.frame.height
            guard naturalHeightIsValid(sidebar, in: area), (count == 0 || sidebar.smokeRowsAreCompact),
                  sidebar.smokeRowHoverAppearanceIsValid, sidebar.smokePositionLayoutIsValid else {
                sidebar.close()
                return fail("sidebar natural height mismatch count=\(count): \(sidebar.smokeLayoutDescription)")
            }
        }
        guard let zeroHeight = measuredHeights[0], let oneHeight = measuredHeights[1],
              let threeHeight = measuredHeights[3], zeroHeight < oneHeight, oneHeight < threeHeight else {
            sidebar.close()
            return fail("sidebar natural heights did not grow: \(measuredHeights)")
        }
        for position in SidebarPosition.allCases {
            for displayMode in SidebarItemDisplayMode.allCases {
                sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: Array(windows.prefix(3))],
                               alwaysVisible: true, fullscreen: false, position: position,
                               itemDisplayMode: displayMode)
                sidebar.updateFocusedWindow(windows[0].id)
                let identity = sidebar.smokeWindowIdentity(windows[0].id)
                guard sidebar.smokeSelectedWindowIDs == [windows[0].id], sidebar.smokeRowHoverAppearanceIsValid else {
                    sidebar.close()
                    return fail("active sidebar window did not retain switcher styling after mouse exit")
                }
                sidebar.updateFocusedWindow(windows[1].id)
                guard sidebar.smokeSelectedWindowIDs == [windows[1].id], sidebar.smokeRowHoverAppearanceIsValid,
                      sidebar.smokeWindowIdentity(windows[0].id) == identity else {
                    sidebar.close()
                    return fail("sidebar focus change rebuilt rows or left stale highlighting")
                }
                sidebar.smokeBeginDrag()
                sidebar.updateFocusedWindow(windows[2].id)
                sidebar.smokeEndDrag()
                guard sidebar.smokeSelectedWindowIDs == [windows[2].id], sidebar.smokeRowHoverAppearanceIsValid else {
                    sidebar.close()
                    return fail("sidebar row rebuild lost active highlighting")
                }
                for focus in ["missing", nil] {
                    sidebar.updateFocusedWindow(focus)
                    guard sidebar.smokeSelectedWindowIDs.isEmpty, sidebar.smokeRowHoverAppearanceIsValid else {
                        sidebar.close()
                        return fail("sidebar retained an inactive window highlight")
                    }
                }
            }
        }
        let visibilityGroups = groups + [WindowGroup(id: "empty-group", name: "Empty")]
        sidebar.update(groups: visibilityGroups, windowsByGroup: [:],
                       alwaysVisible: true, fullscreen: false)
        guard sidebar.smokeRowOrder == ["g:empty-group"], sidebar.smokeHasCreateGroupButton else {
            sidebar.close()
            return fail("empty Ungrouped was not hidden or custom empty group was lost")
        }
        sidebar.update(groups: visibilityGroups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false, showUngrouped: false, showCreateGroup: false)
        guard sidebar.smokeRowOrder == ["g:empty-group"], !sidebar.smokeHasCreateGroupButton,
              abs(sidebar.smokeNaturalContentHeight - 56) < 1 else {
            sidebar.close()
            return fail("group visibility settings did not update rows and height")
        }
        sidebar.smokeBeginDrag()
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false)
        sidebar.smokeEndDrag()
        guard sidebar.smokeRowOrder == ["g:\(GroupStore.ungroupedID)", "w:\(windows[0].id)"],
              sidebar.smokeHasCreateGroupButton else {
            sidebar.close()
            return fail("group visibility update during drag was not applied")
        }
        sidebar.update(groups: groups, windowsByGroup: [:], alwaysVisible: true, fullscreen: false,
                       showCreateGroup: false)
        var visibilityFrames = sidebar.smokeSidebarFrames
        sidebar.smokeUpdateHover(pointer: CGPoint(x: visibilityFrames.edge.midX, y: visibilityFrames.edge.midY), now: 0)
        sidebar.setShortcutExpanded(true)
        guard sidebar.smokeIsHidden, sidebar.smokeRowOrder.isEmpty, !sidebar.isShortcutExpanded else {
            sidebar.close()
            return fail("empty sidebar retained a visible or hoverable panel")
        }
        for position in SidebarPosition.allCases {
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: false, position: position)
            guard !sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar did not reappear when windows returned")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: true, enabled: false, position: position)
            visibilityFrames = sidebar.smokeSidebarFrames
            sidebar.smokeUpdateHover(pointer: CGPoint(x: visibilityFrames.edge.midX, y: visibilityFrames.edge.midY), now: 0)
            guard sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("disabled sidebar reappeared on hover")
            }
            for mode in SidebarVisibilityMode.allCases {
                for fullscreen in [false, true] {
                    sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                                   alwaysVisible: mode == .always, fullscreen: fullscreen,
                                   enabled: mode != .hidden, position: position)
                    sidebar.setShortcutExpanded(true)
                    sidebar.smokeStopHoverPolling()
                    let outside = CGPoint(x: screen.frame.maxX + 40, y: screen.frame.maxY + 40)
                    sidebar.smokeUpdateHover(pointer: outside, now: 1)
                    sidebar.smokeUpdateHover(pointer: outside, now: 5)
                    guard sidebar.isShortcutExpanded, sidebar.canDismissShortcut, !sidebar.smokeIsHidden else {
                        sidebar.close()
                        return fail("shortcut sidebar did not stay visible: \(mode) \(position) \(fullscreen)")
                    }
                    sidebar.setShortcutExpanded(false)
                    guard !sidebar.isShortcutExpanded,
                          sidebar.isVisible == (mode == .always && !fullscreen) else {
                        sidebar.close()
                        return fail("shortcut sidebar did not restore its visibility setting")
                    }
                    sidebar.setShortcutExpanded(true)
                    sidebar.smokeStopHoverPolling()
                    let frames = sidebar.smokeSidebarFrames
                    sidebar.smokeUpdateHover(pointer: CGPoint(x: frames.expanded.midX, y: frames.expanded.midY), now: 6)
                    sidebar.smokeUpdateHover(pointer: outside, now: 7)
                    sidebar.smokeUpdateHover(pointer: outside, now: 7.13)
                    guard !sidebar.isShortcutExpanded,
                          sidebar.isVisible == (mode == .always && !fullscreen) else {
                        sidebar.close()
                        return fail("shortcut sidebar did not restore visibility after pointer exit")
                    }
                }
            }
        }
        for position in [SidebarPosition.left, .right] {
            for fullscreen in [false, true] {
                let alignmentArea = fullscreen ? screen.frame : area
                for count in [1, 200] {
                    for alignment in SidebarVerticalAlignment.allCases {
                        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: Array(windows.prefix(count))],
                                       alwaysVisible: !fullscreen, fullscreen: fullscreen,
                                       verticalAlignment: alignment, position: position)
                        let frames = sidebar.smokeSidebarFrames
                        let expectedY: CGFloat = switch alignment {
                        case .top: alignmentArea.maxY - frames.expanded.height
                        case .center: alignmentArea.midY - frames.expanded.height / 2
                        case .bottom: alignmentArea.minY
                        }
                        guard abs(frames.expanded.minY - expectedY) < 1,
                              abs(frames.edge.minY - expectedY) < 1,
                              frames.expanded.minY >= alignmentArea.minY - 1,
                              frames.expanded.maxY <= alignmentArea.maxY + 1 else {
                            sidebar.close()
                            return fail("sidebar vertical alignment mismatch")
                        }
                        sidebar.smokeUpdateHover(pointer: CGPoint(x: frames.edge.midX, y: frames.edge.midY), now: 0)
                        guard !sidebar.smokeIsHidden, abs(sidebar.frame.minY - expectedY) < 1 else {
                            sidebar.close()
                            return fail("aligned sidebar did not expand at its edge")
                        }
                        let outside = CGPoint(x: frames.expanded.midX, y: alignmentArea.maxY + 40)
                        sidebar.smokeUpdateHover(pointer: outside, now: 0.1)
                        sidebar.smokeUpdateHover(pointer: outside, now: 0.23)
                    }
                }
            }
        }
        sidebar.smokeStopHoverPolling()
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: Array(windows.prefix(3))],
                       alwaysVisible: true, fullscreen: false, position: .right)
        guard sidebar.smokeWindowMenusAreValid(windowIDs: Array(windows.prefix(3)).map(\.id)) else {
            sidebar.close()
            return fail("sidebar window menus mismatch")
        }
        sidebar.smokeCloseMenuWindow(windows[1].id)
        sidebar.smokeCloseMenuWindow(windows[2].id)
        sidebar.smokeCloseMenuWindow("missing")
        guard closedWindowIDs == [windows[1].id] else {
            sidebar.close()
            return fail("sidebar close did not target the selected closable window")
        }

        let menuGroup = WindowGroup(id: "menu-group", name: "Menu Group")
        for position in SidebarPosition.allCases {
            sidebar.update(groups: [menuGroup], windowsByGroup: [menuGroup.id: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            for group in [false, true] {
                guard sidebar.smokeContextMenuKeepsExpanded(group: group) else {
                    sidebar.close()
                    return fail("sidebar context menu lifecycle mismatch: position=\(position.rawValue) group=\(group)")
                }
            }
        }

        for (value, text, diameter) in [
            ("1" as String?, "1", CGFloat(12)),
            ("•", "", CGFloat(7)),
            ("12", "12", CGFloat(15)),
            (nil, "", CGFloat(0)),
            ("•", "", CGFloat(7))
        ] {
            sidebar.smokeApplyBadges(value.map { ["smoke": $0] } ?? [:])
            sidebar.contentView?.layoutSubtreeIfNeeded()
            let valid = value == nil
                ? sidebar.smokeBadgesAreHidden
                : diameter == 7
                    ? sidebar.smokeDotBadgesAreValid
                    : sidebar.smokeBadgesAreValid(text: text, diameter: diameter)
            guard valid else {
                sidebar.close()
                return fail("sidebar badge renderer mismatch value=\(value ?? "nil") \(sidebar.smokeBadgeLayoutDescription)")
            }
        }

        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: windows],
                       alwaysVisible: true, fullscreen: false, position: .right)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        guard abs(sidebar.frame.height - area.height) < 1, sidebar.smokeHasOverflow,
              sidebar.smokeVerticalScrollerIsEnabled,
              sidebar.smokeScrollLastWindowIntoView() else {
            sidebar.close()
            return fail("sidebar overflow mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(area)")
        }

        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false, position: .right)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        guard abs(sidebar.frame.height - oneHeight) < 1 else {
            sidebar.close()
            return fail("sidebar did not shrink after overflow: one=\(oneHeight) \(sidebar.smokeLayoutDescription)")
        }

        for position in SidebarPosition.allCases {
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            var frames = sidebar.smokeSidebarFrames
            guard edgeFrame(sidebar.frame, in: area, position: position, width: 8),
                  (position == .bottom || abs(sidebar.frame.height - oneHeight) < 1), sidebar.smokeIsHidden,
                  sidebar.smokeRoundedCornersAreValid else {
                sidebar.close()
                return fail("sidebar collapsed mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(area)")
            }
            let edgePoint = CGPoint(x: frames.edge.midX, y: frames.edge.midY)
            let insidePoint = CGPoint(x: frames.expanded.midX, y: frames.expanded.midY)
            let outsidePoint = CGPoint(x: frames.expanded.midX, y: frames.expanded.maxY + 40)
            sidebar.smokeUpdateHover(pointer: edgePoint, now: 0)
            let expandedCrossSize: CGFloat = position == .bottom ? 44 : 188
            guard edgeFrame(sidebar.frame, in: area, position: position, width: expandedCrossSize),
                  (position == .bottom || abs(sidebar.frame.height - oneHeight) < 1), !sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar hover mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(area)")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            sidebar.smokeUpdateHover(pointer: insidePoint, now: 0.05)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.1)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: expandedCrossSize),
                  !sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar collapsed before delay: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.23)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: 8),
                  sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar did not collapse after leave: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            guard sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar refresh exposed collapsed panel: \(sidebar.smokeLayoutDescription)")
            }

            sidebar.smokeUpdateHover(pointer: edgePoint, now: 0.3)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.4, dragging: true)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: expandedCrossSize),
                  !sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar collapsed during drag: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.5, dragging: false)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.63)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: 8),
                  sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar did not collapse after drag: \(sidebar.smokeLayoutDescription)")
            }

            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: true, position: position)
            frames = sidebar.smokeSidebarFrames
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: 8),
                  sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar fullscreen collapse mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(screen.frame)")
            }
            sidebar.smokeUpdateHover(pointer: CGPoint(x: frames.edge.midX, y: frames.edge.midY), now: 1)
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: expandedCrossSize),
                  !sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar fullscreen hover mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(screen.frame)")
            }
            let fullscreenOutside = CGPoint(x: frames.expanded.midX, y: frames.expanded.maxY + 40)
            sidebar.smokeUpdateHover(pointer: fullscreenOutside, now: 1.1)
            sidebar.smokeUpdateHover(pointer: fullscreenOutside, now: 1.23)
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: 8),
                  sidebar.smokeIsHidden else {
                sidebar.close()
                return fail("sidebar fullscreen did not collapse after leave: \(sidebar.smokeLayoutDescription)")
            }
        }

        for position in [SidebarPosition.left, .right] {
            for width in [CGFloat(AppSettings.sidebarWidthRange.lowerBound), 188,
                          CGFloat(AppSettings.sidebarWidthRange.upperBound)] {
                sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                               alwaysVisible: true, fullscreen: false, sidebarWidth: width, position: position)
                let rowIdentity = sidebar.smokeWindowIdentity(windows[0].id)
                let narrower = max(CGFloat(AppSettings.sidebarWidthRange.lowerBound), width - 10)
                sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                               alwaysVisible: true, fullscreen: false, sidebarWidth: narrower, position: position)
                guard edgeFrame(sidebar.frame, in: area, position: position, width: narrower),
                      sidebar.smokePositionLayoutIsValid,
                      sidebar.smokeWindowWidthIs(narrower - 8),
                      sidebar.smokeWindowIdentity(windows[0].id) == rowIdentity else {
                    sidebar.close()
                    return fail("sidebar live resize mismatch: \(sidebar.smokeLayoutDescription)")
                }
                sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                               alwaysVisible: false, fullscreen: true, sidebarWidth: width, position: position)
                let frames = sidebar.smokeSidebarFrames
                sidebar.smokeUpdateHover(pointer: CGPoint(x: frames.edge.midX, y: frames.edge.midY), now: 2)
                guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: width) else {
                    sidebar.close()
                    return fail("custom sidebar width was lost on fullscreen hover")
                }
                sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                               alwaysVisible: true, fullscreen: false, sidebarWidth: width, position: position,
                               itemDisplayMode: .icon)
                guard abs(sidebar.frame.width - 44) < 1 else {
                    sidebar.close()
                    return fail("sidebar width affected icons-only layout")
                }
            }
        }
        sidebar.smokeBeginDrag()
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false,
                       sidebarWidth: CGFloat(AppSettings.sidebarWidthRange.upperBound))
        sidebar.smokeEndDrag()
        guard abs(sidebar.frame.width - CGFloat(AppSettings.sidebarWidthRange.upperBound)) < 1 else {
            sidebar.close()
            return fail("sidebar width update during drag was lost")
        }

        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false, position: .bottom,
                       itemDisplayMode: .icon)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        guard sidebar.smokePositionLayoutIsValid, sidebar.smokeTitleVisibilityIsValid,
              sidebar.smokeWindowMenusAreValid(windowIDs: [windows[0].id]),
              sidebar.smokeWindowItemsAreValid(showsTitle: false, maximumWidth: 32),
              sidebar.smokeBottomItemsFit(windowCount: 1, maximumWindowWidth: 32),
              sidebar.smokeWindowWidthIs(32),
              sidebar.frame.width < area.width,
              abs(sidebar.frame.midX - area.midX) < 1,
              sidebar.frame.minX >= area.minX, sidebar.frame.maxX <= area.maxX,
              sidebar.frame.minY >= area.minY, sidebar.frame.maxY <= area.maxY else {
            sidebar.close()
            return fail("sidebar bottom icon layout mismatch: \(sidebar.smokeLayoutDescription)")
        }
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false, position: .bottom,
                       itemDisplayMode: .iconAndTitle)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        guard sidebar.smokeBottomItemsFit(windowCount: 1, maximumWindowWidth: 188),
              sidebar.smokeWindowMenusAreValid(windowIDs: [windows[0].id]),
              sidebar.smokeWindowWidthIs(188), sidebar.frame.width < area.width,
              abs(sidebar.frame.midX - area.midX) < 1 else {
            sidebar.close()
            return fail("sidebar bottom compact title layout mismatch: \(sidebar.smokeLayoutDescription)")
        }
        let originalBottomFrame = sidebar.frame
        for width in [CGFloat(AppSettings.sidebarWidthRange.lowerBound),
                      CGFloat(AppSettings.sidebarWidthRange.upperBound)] {
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: false, sidebarWidth: width, position: .bottom)
            guard sidebar.frame.approximatelyEquals(originalBottomFrame), sidebar.smokeWindowWidthIs(188) else {
                sidebar.close()
                return fail("sidebar width affected bottom layout")
            }
        }
        let bottomGroups = [WindowGroup(id: GroupStore.ungroupedID, name: "未分组")] + (1...11).map {
            WindowGroup(id: "bottom-group-\($0)", name: "Bottom Group \($0)")
        }
        var bottomWindows: [String: [WindowInfo]] = [:]
        for (index, window) in windows.enumerated() {
            bottomWindows[bottomGroups[index % 3].id, default: []].append(window)
        }
        for mode in SidebarItemDisplayMode.allCases {
            sidebar.update(groups: bottomGroups, windowsByGroup: bottomWindows,
                           alwaysVisible: true, fullscreen: false, position: .bottom,
                           itemDisplayMode: mode)
            sidebar.contentView?.layoutSubtreeIfNeeded()
            let showsTitle = mode == .iconAndTitle
            let maximumWidth: CGFloat = showsTitle ? 188 : 32
            guard sidebar.smokePositionLayoutIsValid, sidebar.smokeTitleVisibilityIsValid,
                  sidebar.smokeWindowItemsAreValid(showsTitle: showsTitle,
                                                   maximumWidth: maximumWidth),
                  sidebar.smokeBottomItemsFit(windowCount: windows.count,
                                              maximumWindowWidth: maximumWidth),
                  !sidebar.smokeHasOverflow,
                  abs(sidebar.frame.width - area.width) < 1,
                  abs(sidebar.frame.midX - area.midX) < 1,
                  sidebar.frame.minX >= area.minX, sidebar.frame.maxX <= area.maxX,
                  sidebar.frame.minY >= area.minY, sidebar.frame.maxY <= area.maxY else {
                sidebar.close()
                return fail("sidebar bottom \(mode.rawValue) layout mismatch: \(sidebar.smokeLayoutDescription)")
            }
        }

        let firstGroupID = "smoke-group-1"
        let secondGroupID = "smoke-group-2"
        let dragGroups = [
            WindowGroup(id: GroupStore.ungroupedID, name: "未分组"),
            WindowGroup(id: firstGroupID, name: "Group 1"),
            WindowGroup(id: secondGroupID, name: "Group 2")
        ]
        let originalWindows = [
            GroupStore.ungroupedID: [windows[0]],
            firstGroupID: [windows[1], windows[2]],
            secondGroupID: [windows[3]]
        ]
        sidebar.update(groups: dragGroups, windowsByGroup: originalWindows,
                       alwaysVisible: true, fullscreen: false, position: .right)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        let originalOrder = sidebar.smokeRowOrder
        let sourceIdentity = sidebar.smokeWindowIdentity(windows[1].id)
        sidebar.smokeBeginDrag()
        sidebar.smokePreviewWindow(windows[1].id, groupID: secondGroupID,
                                   beforeWindowID: windows[3].id)
        let previewOrder = sidebar.smokeRowOrder
        let selfHitWasStable = sidebar.smokeWindowSelfHitKeepsPreview(
            windows[1].id, groupID: secondGroupID
        )
        sidebar.smokePreviewWindow(windows[1].id, groupID: secondGroupID,
                                   beforeWindowID: windows[3].id)
        guard previewOrder != originalOrder, sidebar.smokeRowOrder == previewOrder,
              selfHitWasStable,
              sidebar.smokeWindowIdentity(windows[1].id) == sourceIdentity,
              windowMoves.isEmpty, groupMoves.isEmpty else {
            sidebar.close()
            return fail("sidebar live preview changed identity or invoked callbacks")
        }
        sidebar.smokeDestinationExited()
        guard sidebar.smokeRowOrder == originalOrder, sidebar.smokeIsDragging,
              sidebar.smokeWindowIdentity(windows[1].id) == sourceIdentity else {
            sidebar.close()
            return fail("sidebar destination exit ended source drag or replaced its view")
        }
        sidebar.smokePreviewWindow(windows[1].id, groupID: secondGroupID,
                                   beforeWindowID: windows[3].id)
        sidebar.smokeCommitPreview()
        guard windowMoves.count == 1,
              windowMoves[0].0 == windows[1].id,
              windowMoves[0].1 == secondGroupID,
              windowMoves[0].2 == windows[3].id else {
            sidebar.close()
            return fail("sidebar window drop callback mismatch: \(windowMoves)")
        }
        let refreshedWindows = [
            GroupStore.ungroupedID: [windows[0]],
            firstGroupID: [windows[2]],
            secondGroupID: [windows[1], windows[3]]
        ]
        sidebar.update(groups: dragGroups, windowsByGroup: refreshedWindows,
                       alwaysVisible: true, fullscreen: false, position: .right)
        sidebar.smokeEndDrag()
        guard sidebar.smokeRowOrder == [
            "g:\(GroupStore.ungroupedID)", "w:\(windows[0].id)",
            "g:\(firstGroupID)", "w:\(windows[2].id)",
            "g:\(secondGroupID)", "w:\(windows[1].id)", "w:\(windows[3].id)"
        ] else {
            sidebar.close()
            return fail("sidebar pending refresh was not applied after drop")
        }
        sidebar.smokeBeginDrag()
        sidebar.smokePreviewGroup(secondGroupID, beforeGroupID: firstGroupID)
        let groupPreviewOrder = sidebar.smokeRowOrder
        sidebar.smokeCommitPreview()
        sidebar.smokeEndDrag()
        let secondIndex = groupPreviewOrder.firstIndex(of: "g:\(secondGroupID)") ?? .max
        let firstIndex = groupPreviewOrder.firstIndex(of: "g:\(firstGroupID)") ?? -1
        guard groupPreviewOrder.first == "g:\(GroupStore.ungroupedID)",
              secondIndex < firstIndex,
              groupMoves.count == 1, groupMoves[0].0 == secondGroupID,
              groupMoves[0].1 == firstGroupID else {
            sidebar.close()
            return fail("sidebar group preview or callback mismatch")
        }
        sidebar.smokeBeginDrag()
        sidebar.smokeDestinationEntered()
        sidebar.smokeEndDrag()
        guard !sidebar.smokeIsDragging else {
            sidebar.close()
            return fail("sidebar remained in dragging state after source cancellation")
        }

        let coordinateWindows = [
            GroupStore.ungroupedID: [windows[4], windows[5]],
            firstGroupID: [windows[6], windows[7]],
            secondGroupID: [windows[8], windows[9]]
        ]
        for position in SidebarPosition.allCases {
            sidebar.update(groups: dragGroups, windowsByGroup: coordinateWindows,
                           alwaysVisible: true, fullscreen: false, position: position)
            let coordinates = sidebar.smokeRowCoordinates
            sidebar.smokeBeginDrag()
            sidebar.smokePreviewWindow(windows[4].id, at: coordinates[9])
            guard sidebar.smokeRowOrder == [
                "g:\(GroupStore.ungroupedID)", "w:\(windows[5].id)",
                "g:\(firstGroupID)", "w:\(windows[4].id)", "w:\(windows[6].id)", "w:\(windows[7].id)",
                "g:\(secondGroupID)", "w:\(windows[8].id)", "w:\(windows[9].id)"
            ] else {
                sidebar.close()
                return fail("sidebar group header did not insert at the start: \(sidebar.smokeRowOrder)")
            }
            sidebar.smokeEndDrag()
            for source in windows[4...9] {
                sidebar.smokeBeginDrag()
                for coordinate in coordinates + coordinates.reversed() {
                    sidebar.smokePreviewWindow(source.id, at: coordinate)
                    let order = sidebar.smokeRowOrder
                    for _ in 0..<4 {
                        sidebar.smokePreviewWindow(source.id, at: coordinate)
                        guard sidebar.smokeRowOrder == order else {
                            sidebar.close()
                            return fail("sidebar stationary drop moved at \(position) \(coordinate): \(order) -> \(sidebar.smokeRowOrder)")
                        }
                    }
                }
                sidebar.smokeEndDrag()
            }
        }

        let pinStore = GroupStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("groups.json"))
        let pinWindows = Array(windows.prefix(4))
        pinStore.reconcile(pinWindows)
        pinStore.togglePin(id: windows[0].id)
        pinStore.togglePin(id: windows[1].id)
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: pinWindows],
                       alwaysVisible: true, fullscreen: false, position: .right)
        sidebar.smokeBeginDrag()
        sidebar.smokePreviewWindow(windows[3].id, at: sidebar.smokeRowCoordinates[5])
        let pinnedPreviewIDs = sidebar.smokeRowOrder.compactMap { $0.hasPrefix("w:") ? String($0.dropFirst(2)) : nil }
        pinStore.moveWindow(id: windows[3].id, to: GroupStore.ungroupedID, before: windows[1].id,
                            visibleOrderByGroup: [GroupStore.ungroupedID: pinnedPreviewIDs])
        guard pinnedPreviewIDs == pinStore.windows(in: GroupStore.ungroupedID).map(\.id),
              pinnedPreviewIDs == [windows[0].id, windows[3].id, windows[1].id, windows[2].id],
              pinStore.pinPosition(id: windows[0].id) == 0,
              pinStore.pinPosition(id: windows[1].id) == 2 else {
            sidebar.close()
            return fail("sidebar pinned preview differs from committed order: \(pinnedPreviewIDs)")
        }
        sidebar.smokeEndDrag()

        let switcherWindows = windows
        let switcherResults = WindowSearch.filter(switcherWindows, query: "")
        var selectedIDs: [String] = []
        var selectedGroup: String?
        let switcher = SwitcherPanel(screen: screen, onActivate: { _ in },
                                      onSelect: { selectedIDs.append($0) },
                                      onSelectGroup: { selectedGroup = $0 })
        let initialIndex = switcherWindows.count - 1
        switcher.show(results: switcherResults, selectedIndex: initialIndex)
        switcher.contentView?.layoutSubtreeIfNeeded()
        guard !switcher.smokeSearchCaret.visible, !switcher.smokeSearchCaret.blinking else {
            switcher.close()
            sidebar.close()
            return fail("search caret must default to hidden")
        }
        switcher.show(results: switcherResults, selectedIndex: initialIndex, searchFocused: true)
        switcher.contentView?.layoutSubtreeIfNeeded()
        let emptyCaret = switcher.smokeSearchCaret
        guard emptyCaret.visible, emptyCaret.blinking,
              abs(emptyCaret.frame.width - 2) < 0.5, abs(emptyCaret.frame.height - 16) < 0.5,
              abs(emptyCaret.frame.minX - emptyCaret.queryAlignmentRect.minX) < 0.5 else {
            switcher.close()
            sidebar.close()
            return fail("empty search caret visibility or leading position mismatch: \(emptyCaret)")
        }
        switcher.update(results: switcherResults, selectedIndex: initialIndex, query: "smoke", searchFocused: true)
        switcher.contentView?.layoutSubtreeIfNeeded()
        let typedCaret = switcher.smokeSearchCaret
        guard typedCaret.visible, typedCaret.blinking,
              abs(typedCaret.frame.minX - typedCaret.queryAlignmentRect.maxX) < 0.5 else {
            switcher.close()
            sidebar.close()
            return fail("typed search caret trailing position mismatch: \(typedCaret)")
        }
        switcher.update(results: switcherResults, selectedIndex: initialIndex)
        guard !switcher.smokeSearchCaret.visible, !switcher.smokeSearchCaret.blinking else {
            switcher.close()
            sidebar.close()
            return fail("search caret must hide and stop blinking after ordinary update")
        }
        let origin = switcher.smokeHoverOrigin
        let initial = switcher.smokeLayoutIsValid && switcher.smokeHighlightedIndices == [initialIndex]
        switcher.smokeMove(to: 0, pointer: origin)
        let still = selectedIDs.isEmpty && switcher.smokeHighlightedIndices == [initialIndex]
        switcher.smokeMove(to: 0, pointer: NSPoint(x: origin.x + 1, y: origin.y))
        let moved = selectedIDs == [switcherWindows[0].id]
        switcher.update(results: switcherResults, selectedIndex: 0)
        let mouseSelected = switcher.smokeHighlightedIndices == [0]
        switcher.update(results: switcherResults, selectedIndex: 1, resetHover: true)
        let keyboardSelected = switcher.smokeHighlightedIndices == [1]
        switcher.smokeMove(to: 0, pointer: switcher.smokeHoverOrigin)
        let keyboardHeld = selectedIDs.count == 1 && switcher.smokeHighlightedIndices == [1]
        switcher.smokeMove(to: 2, pointer: NSPoint(x: switcher.smokeHoverOrigin.x + 1,
                                                   y: switcher.smokeHoverOrigin.y))
        let movedAgain = selectedIDs == [switcherWindows[0].id, switcherWindows[2].id]
        switcher.update(results: switcherResults, selectedIndex: 2)
        let mouseSelectedAgain = switcher.smokeHighlightedIndices == [2]
        switcher.show(results: switcherResults, selectedIndex: initialIndex)
        switcher.smokeMove(to: 0, pointer: switcher.smokeHoverOrigin)
        let reset = selectedIDs.count == 2 && switcher.smokeHighlightedIndices == [initialIndex]
        let originalFrame = switcher.frame
        let searchQuery = "smoke 199"
        let searchWindows = WindowSearch.filter(switcherWindows, query: searchQuery)
        switcher.update(results: searchWindows, selectedIndex: 0, resetHover: true, query: "  " + searchQuery + "  ",
                        totalWindowCount: switcherWindows.count, language: .zh)
        let searched = searchWindows.count == 1 && switcher.frame == originalFrame
            && switcher.smokeSearchHeader.query == searchQuery && switcher.smokeSearchHeader.count == "1 个结果"
            && !switcher.smokeSearchHeader.empty && switcher.smokeHighlightedIndices == [0]
            && switcher.smokeSearchHighlightsAreValid
        switcher.smokeMove(to: 0, pointer: switcher.smokeHoverOrigin)
        let searchKeptSelection = selectedIDs.count == 2
        switcher.update(results: [], selectedIndex: 0, query: "zzzz",
                        totalWindowCount: switcherWindows.count, language: .zh)
        let noResults = switcher.frame == originalFrame && switcher.smokeSearchHeader.empty
            && switcher.smokeSearchHeader.count == "0 个结果" && switcher.smokeHighlightedIndices.isEmpty
            && !switcher.smokeSearchHeader.hasSelection
        switcher.update(results: switcherResults, selectedIndex: initialIndex, language: .en)
        switcher.update(results: switcherResults, selectedIndex: initialIndex, query: " \t ", language: .en)
        let cleared = switcher.smokeSearchHeader.query == "Type an app name or window title"
            && switcher.smokeSearchHeader.count == "200 windows" && !switcher.smokeSearchHeader.empty
            && switcher.smokeLayoutIsValid && switcher.smokeHighlightedIndices == [initialIndex]
        let valid = initial && still && moved && mouseSelected && keyboardSelected
            && keyboardHeld && movedAgain && mouseSelectedAgain && reset
            && searched && searchKeptSelection && noResults && cleared
        let longTitleWindows = [
            WindowInfo(id: "long-title", appID: "chrome", appName: "Google Chrome",
                       title: String(repeating: "OpenContexts window search and a long browser title — ", count: 20),
                       processID: 0),
            WindowInfo(id: "long-app", appID: "long-app",
                       appName: String(repeating: "OpenContexts ", count: 20), title: "Open a document", processID: 0)
        ]
        let longTitleResults = WindowSearch.filter(longTitleWindows, query: "")
        let longTitleSearchResults = WindowSearch.filter(longTitleWindows, query: "open")
        for selected in longTitleWindows.indices {
            switcher.update(results: longTitleResults, selectedIndex: selected)
            let normalTextLayouts = switcher.smokeTextLayouts
            switcher.update(results: longTitleSearchResults, selectedIndex: selected, query: "open")
            guard switcher.smokeTextLayouts == normalTextLayouts else {
                let searchedLayouts = switcher.smokeTextLayouts
                switcher.hideSwitcher()
                switcher.close()
                sidebar.close()
                return fail("search changed long text layout: normal=\(normalTextLayouts) search=\(searchedLayouts)")
            }
        }
        // Window numbers: one aligned column, a blank cell for a row without a number, none when off.
        var numberLabels: [String: String] = [:]
        for (index, match) in switcherResults.enumerated() where index != 1 { numberLabels[match.window.id] = "\(index + 1)1" }
        switcher.update(results: switcherResults, selectedIndex: 0, numberLabels: numberLabels, numberPrefix: "1")
        let numberFrames = switcher.smokeNumberFrames
        let numberedAppFrames = switcher.smokeTextLayouts.map { $0[0] }
        guard numberFrames.count == switcherResults.count, numberFrames.allSatisfy({ $0 != nil }),
              Set(numberFrames.compactMap { $0?.minX }).count == 1,
              Set(numberedAppFrames.map(\.minX)).count == 1,
              numberFrames.compactMap({ $0 }).allSatisfy({ $0.maxX <= numberedAppFrames[0].minX }) else {
            switcher.hideSwitcher()
            switcher.close()
            sidebar.close()
            return fail("window numbers misaligned: numbers=\(numberFrames) apps=\(numberedAppFrames)")
        }
        switcher.update(results: switcherResults, selectedIndex: 0)
        guard switcher.smokeNumberFrames.allSatisfy({ $0 == nil }) else {
            switcher.hideSwitcher()
            switcher.close()
            sidebar.close()
            return fail("window numbers shown while numbers are off")
        }
        let desktopWindows = [
            WindowInfo(id: "current-space", appID: "Editor", appName: "Editor", title: "Project", processID: 0,
                       space: WindowSpace(id: 2, index: 2, isCurrent: true)),
            WindowInfo(id: "other-space", appID: "Browser", appName: "Browser", title: "Project", processID: 0,
                       space: WindowSpace(id: 1, index: 1, isCurrent: false))
        ]
        let grouped = WindowSwitcher.filter(desktopWindows, query: "", allSpaces: true)
        switcher.show(results: grouped, selectedIndex: 1, groupBySpace: true, language: .zh)
        switcher.contentView?.layoutSubtreeIfNeeded()
        guard switcher.smokeSpaceHeaders == ["桌面 2 · 当前", "桌面 1"],
              switcher.smokeHighlightedIndices == [1] else {
            switcher.close()
            sidebar.close()
            return fail("desktop headers or window selection indices mismatch")
        }
        switcher.smokeMove(to: 0, pointer: NSPoint(x: switcher.smokeHoverOrigin.x + 1, y: switcher.smokeHoverOrigin.y))
        guard selectedIDs.last == "current-space" else {
            switcher.close()
            sidebar.close()
            return fail("desktop header intercepted window hover selection")
        }
        switcher.update(results: WindowSwitcher.filter(desktopWindows, query: "browser", allSpaces: true),
                        selectedIndex: 0, groupBySpace: true, query: "browser", language: .zh)
        guard switcher.smokeSpaceHeaders == ["桌面 1"], switcher.smokeHighlightedIndices == [0] else {
            switcher.close()
            sidebar.close()
            return fail("desktop search retained empty groups")
        }
        switcher.update(results: grouped, selectedIndex: 0, groupBySpace: false)
        guard switcher.smokeSpaceHeaders.isEmpty else {
            switcher.close()
            sidebar.close()
            return fail("desktop labels remained after disabling grouping")
        }
        let tabs = (0..<15).map {
            let name = $0 == 0 ? String(repeating: "Long group name ", count: 10) : "Group \($0)"
            return SwitcherPanel.GroupTab(group: WindowGroup(id: "group-\($0)", name: name), count: $0 == 2 ? 0 : 2)
        }
        let scope = SwitcherPanel.GroupScope(selectedID: tabs.last?.group.id, tabs: tabs,
                                              windowGroupNames: [:], shortcut: nil)
        switcher.update(results: grouped, selectedIndex: 1, scope: scope)
        let groupButtons = switcher.smokeGroupButtons
        guard groupButtons.count == tabs.count, !groupButtons[2].isEnabled, groupButtons[0].frame.width <= 200.5,
              switcher.smokeSelectedGroupIsVisible, switcher.smokeModeControlIsVisible,
              groupButtons.last?.layer?.backgroundColor == appAccentColor.cgColor,
              switcher.smokeHighlightedIndices == [1] else {
            switcher.close()
            sidebar.close()
            return fail("switcher group strip did not show the selected and empty groups")
        }
        groupButtons.first?.performClick(nil)
        guard selectedGroup == tabs.first?.group.id else {
            switcher.close()
            sidebar.close()
            return fail("switcher group selection did not reach the controller callback")
        }
        let groupName = "Smoke group"
        switcher.update(results: grouped, selectedIndex: 1, language: .zh,
                        scope: SwitcherPanel.GroupScope(selectedID: nil, tabs: tabs,
                                                       windowGroupNames: [grouped[1].window.id: groupName], shortcut: nil))
        guard switcher.smokeGroupButtons.isEmpty, switcher.smokeModeControlIsVisible,
              switcher.smokeSelectedWindowLabel?.hasSuffix(groupName) == true else {
            switcher.close()
            sidebar.close()
            return fail("all-windows view did not show the group control and window label")
        }
        switcher.update(results: grouped, selectedIndex: 1, language: .zh)
        guard switcher.smokeGroupButtons.isEmpty, !switcher.smokeModeControlIsVisible,
              switcher.smokeSelectedWindowLabel?.hasSuffix(groupName) == false else {
            switcher.close()
            sidebar.close()
            return fail("switcher showed group controls or labels with groups disabled")
        }
        switcher.hideSwitcher()
        switcher.close()
        sidebar.close()
        return valid ? true : fail("switcher layout mismatch: \(switcher.smokeLayoutDescription)")
    }

    private static func edgeFrame(_ frame: NSRect, in area: NSRect,
                                  position: SidebarPosition, width: CGFloat) -> Bool {
        let centered = abs(frame.midY - area.midY) < 1
        switch position {
        case .left: return centered && abs(frame.minX - area.minX) < 1 && abs(frame.width - width) < 1
        case .right: return centered && abs(frame.maxX - area.maxX) < 1 && abs(frame.width - width) < 1
        case .bottom:
            return abs(frame.midX - area.midX) < 1 && abs(frame.minY - area.minY) < 1
                && abs(frame.height - width) < 1
        }
    }

    private static func naturalHeightIsValid(_ sidebar: SidebarPanel, in area: NSRect) -> Bool {
        abs(sidebar.frame.height - min(sidebar.smokeNaturalContentHeight, area.height)) < 1
            && abs(sidebar.frame.midY - area.midY) < 1
    }

    private static func fail(_ message: String) -> Bool {
        FileHandle.standardError.write(Data("PanelSmokeCheck failed: \(message)\n".utf8))
        return false
    }
}
