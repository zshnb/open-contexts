import AppKit
import OpenContextsCore
import QuartzCore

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
                searchFocused: Bool = false, scope: GroupScope? = nil) {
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

    var smokeLayoutIsValid: Bool {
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

    var smokeLayoutDescription: String {
        let selectedRect = selectedRow.map { $0.convert($0.bounds, to: scroll.contentView) } ?? .zero
        let rows = stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }
        return "frame=\(frame) stack=\(stack.frame) clip=\(scroll.contentView.bounds) selected=\(selectedRect) columns=\(rows.filter { !$0.smokeColumnsAreValid }.count) hits=\(rows.filter { !$0.smokeHitRegionsRouteToRow }.count) rows=\(stack.arrangedSubviews.map { $0.frame.height })"
    }

    func smokeMove(to index: Int, pointer: NSPoint) {
        let rows = stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }
        guard rows.indices.contains(index) else { return }
        rows[index].smokePointerMove(pointer)
    }

    var smokeHighlightedIndices: [Int] {
        stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }.enumerated().compactMap {
            $0.element.smokeHighlighted ? $0.offset : nil
        }
    }

    var smokeHoverOrigin: NSPoint { hoverOrigin }

    var smokeSearchHeader: (query: String, count: String, empty: Bool, hasSelection: Bool) {
        (queryLabel.stringValue, countLabel.stringValue, !emptyState.isHidden, selectedRow != nil)
    }

    var smokeSearchCaret: (visible: Bool, blinking: Bool, frame: NSRect, queryAlignmentRect: NSRect) {
        (!searchCaret.isHidden, searchCaret.layer?.animation(forKey: "searchCaretBlink") != nil,
         searchCaret.frame, queryLabel.alignmentRect(forFrame: queryLabel.frame))
    }

    var smokeSearchHighlightsAreValid: Bool {
        stack.arrangedSubviews.compactMap { $0 as? SwitcherRow }.allSatisfy { $0.smokeSearchHighlightsAreValid }
    }

    var smokeSpaceHeaders: [String] {
        stack.arrangedSubviews.filter { $0.identifier?.rawValue == "space-header" }.compactMap {
            $0.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
        }
    }

    var smokeTextLayouts: [[NSRect]] {
        stack.arrangedSubviews.compactMap { ($0 as? SwitcherRow)?.smokeTextLayout }
    }

    var smokeGroupButtons: [NSButton] {
        groupScroll.isHidden ? [] : groupStack.arrangedSubviews.compactMap { $0 as? NSButton }
    }

    var smokeSelectedGroupIsVisible: Bool {
        guard let selectedGroupTab else { return false }
        return groupScroll.contentView.bounds.intersects(
            selectedGroupTab.convert(selectedGroupTab.bounds, to: groupScroll.contentView)
        )
    }

    var smokeModeControlIsVisible: Bool {
        !groupModeButton.isHidden && groupModeButton.frame.width >= groupModeButton.attributedTitle.size().width
    }

    var smokeSelectedWindowLabel: String? { selectedRow?.accessibilityLabel() }
}

@MainActor
private final class SwitcherRow: NSButton {
    static let height: CGFloat = 28
    static let cornerRadius: CGFloat = 6

    private let callback: () -> Void
    private let appLabel: NSTextField
    private let iconView: NSImageView
    private let titleLabel: NSTextField
    private let selected: Bool
    private let onPointerMove: (NSPoint) -> Void
    private var trackingArea: NSTrackingArea?

    init(match: WindowSearch.Match, selected: Bool, groupName: String? = nil,
         onPointerMove: @escaping (NSPoint) -> Void,
         action: @escaping () -> Void) {
        let window = match.window
        callback = action
        self.onPointerMove = onPointerMove
        appLabel = NSTextField(labelWithString: window.appName)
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
            appLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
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
        setAccessibilityLabel([window.appName, window.displayTitle, groupName].compactMap { $0 }.joined(separator: ", "))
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

    fileprivate var smokeTextLayout: [NSRect] {
        [appLabel, titleLabel].flatMap { label in
            [label.frame, label.attributedStringValue.boundingRect(
                with: NSSize(width: label.bounds.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin])]
        }
    }

    @objc private func invoke() { callback() }
}

private final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

@MainActor
private func applicationIcon(for window: WindowInfo) -> NSImage {
    resolvedApplicationIcon(for: window) ?? fallbackApplicationIcon(for: window)
}
