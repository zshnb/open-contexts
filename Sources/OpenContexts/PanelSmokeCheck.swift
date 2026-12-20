import AppKit
import OpenContextsCore
import QuartzCore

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
        var reopened: [RunningApp] = []
        var closedWindowIDs: [String] = []
        let sidebar = SidebarPanel(
            screen: screen,
            onActivate: { _ in },
            onReopen: { reopened.append($0) },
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
        let app = RunningApp(processID: 12345, appID: "test.editor", name: "Editor")
        sidebar.update(groups: groups, windowsByGroup: [:], windowlessApps: [app],
                       alwaysVisible: true, fullscreen: false, showUngrouped: false, showCreateGroup: false)
        guard sidebar.isVisible, sidebar.smokeRowOrder == ["apps", "app:12345"],
              sidebar.smokePressApplication(), reopened == [app] else {
            return fail("windowless app could not be reopened from its own section")
        }
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       windowlessApps: [app], alwaysVisible: true, fullscreen: false,
                       position: .bottom, itemDisplayMode: .icon)
        sidebar.contentView?.layoutSubtreeIfNeeded()
        guard sidebar.smokeBottomItemsFit(windowCount: 2, maximumWindowWidth: 32) else {
            return fail("windowless app did not fit the bottom icon bar")
        }
        sidebar.smokeBeginDrag()
        sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                       alwaysVisible: true, fullscreen: false)
        sidebar.smokeEndDrag()
        guard sidebar.smokeRowOrder == ["g:\(GroupStore.ungroupedID)", "w:smoke-0"] else {
            return fail("obsolete app row remained after drag")
        }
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
        guard !sidebar.isVisible, sidebar.smokeRowOrder.isEmpty, !sidebar.isShortcutExpanded else {
            sidebar.close()
            return fail("empty sidebar retained a visible or hoverable panel")
        }
        for position in SidebarPosition.allCases {
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: false, position: position)
            guard sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar did not reappear when windows returned")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: true, enabled: false, position: position)
            visibilityFrames = sidebar.smokeSidebarFrames
            sidebar.smokeUpdateHover(pointer: CGPoint(x: visibilityFrames.edge.midX, y: visibilityFrames.edge.midY), now: 0)
            guard !sidebar.isVisible else {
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
                    guard sidebar.isShortcutExpanded, sidebar.canDismissShortcut, sidebar.isVisible else {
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
                        guard sidebar.isVisible, abs(sidebar.frame.minY - expectedY) < 1 else {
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
            sidebar.updateBadges(value.map { ["smoke": $0] } ?? [:])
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
                  (position == .bottom || abs(sidebar.frame.height - oneHeight) < 1), !sidebar.isVisible,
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
                  (position == .bottom || abs(sidebar.frame.height - oneHeight) < 1), sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar hover mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(area)")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            sidebar.smokeUpdateHover(pointer: insidePoint, now: 0.05)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.1)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: expandedCrossSize),
                  sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar collapsed before delay: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.23)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: 8),
                  !sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar did not collapse after leave: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: false, fullscreen: false, position: position)
            guard !sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar refresh exposed collapsed panel: \(sidebar.smokeLayoutDescription)")
            }

            sidebar.smokeUpdateHover(pointer: edgePoint, now: 0.3)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.4, dragging: true)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: expandedCrossSize),
                  sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar collapsed during drag: \(sidebar.smokeLayoutDescription)")
            }
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.5, dragging: false)
            sidebar.smokeUpdateHover(pointer: outsidePoint, now: 0.63)
            guard edgeFrame(sidebar.frame, in: area, position: position, width: 8),
                  !sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar did not collapse after drag: \(sidebar.smokeLayoutDescription)")
            }

            sidebar.update(groups: groups, windowsByGroup: [GroupStore.ungroupedID: [windows[0]]],
                           alwaysVisible: true, fullscreen: true, position: position)
            frames = sidebar.smokeSidebarFrames
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: 8),
                  !sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar fullscreen collapse mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(screen.frame)")
            }
            sidebar.smokeUpdateHover(pointer: CGPoint(x: frames.edge.midX, y: frames.edge.midY), now: 1)
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: expandedCrossSize),
                  sidebar.isVisible else {
                sidebar.close()
                return fail("sidebar fullscreen hover mismatch: \(sidebar.smokeLayoutDescription) expectedArea=\(screen.frame)")
            }
            let fullscreenOutside = CGPoint(x: frames.expanded.midX, y: frames.expanded.maxY + 40)
            sidebar.smokeUpdateHover(pointer: fullscreenOutside, now: 1.1)
            sidebar.smokeUpdateHover(pointer: fullscreenOutside, now: 1.23)
            guard edgeFrame(sidebar.frame, in: screen.frame, position: position, width: 8),
                  !sidebar.isVisible else {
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
