@preconcurrency import ApplicationServices
import AppKit
import Combine

struct KeyboardShortcut: Codable, Equatable {
    static let modifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
    static let allWindows = KeyboardShortcut(keyCode: 48, modifiers: .maskCommand, keyLabel: "Tab")
    static let currentApp = KeyboardShortcut(keyCode: 50, modifiers: .maskCommand, keyLabel: "`")
    static let sidebar = KeyboardShortcut(keyCode: 11, modifiers: [.maskControl, .maskCommand], keyLabel: "B")
    static let search = KeyboardShortcut(keyCode: 49, modifiers: .maskAlternate, keyLabel: "Space")

    let keyCode: UInt16
    let modifierRawValue: UInt64
    let keyLabel: String

    init(keyCode: UInt16, modifiers: CGEventFlags, keyLabel: String) {
        self.keyCode = keyCode
        modifierRawValue = modifiers.rawValue
        self.keyLabel = keyLabel
    }

    var modifiers: CGEventFlags { CGEventFlags(rawValue: modifierRawValue) }
    private var hasValidKey: Bool {
        keyCode < 128 && keyCode != 53 && !(54...63).contains(keyCode)
            && modifiers.subtracting(Self.modifierMask).isEmpty
            && !keyLabel.isEmpty && keyLabel.count <= 20
    }
    var isValid: Bool { hasValidKey && !modifiers.isEmpty }
    var isValidGroupMode: Bool {
        hasValidKey && ![48, 50, 51, 123, 124, 125, 126].contains(keyCode)
    }
    var display: String {
        (modifiers.contains(.maskControl) ? "⌃" : "")
            + (modifiers.contains(.maskAlternate) ? "⌥" : "")
            + (modifiers.contains(.maskCommand) ? "⌘" : "") + keyLabel
    }

    func matches(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        self.keyCode == keyCode && flags.intersection(Self.modifierMask) == modifiers
    }

    func conflicts(with other: KeyboardShortcut) -> Bool {
        keyCode == other.keyCode && modifierRawValue == other.modifierRawValue
    }

    init?(event: NSEvent, groupMode: Bool = false) {
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        guard !flags.contains(.maskShift) else { return nil }
        let names: [UInt16: String] = [
            36: "↩", 48: "Tab", 49: "Space", 51: "⌫", 76: "⌤", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟"
        ]
        let functionKeys: [UInt16: Int] = [
            122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9,
            109: 10, 103: 11, 111: 12, 105: 13, 107: 14, 113: 15, 106: 16, 64: 17, 79: 18, 80: 19, 90: 20
        ]
        let label = names[event.keyCode] ?? functionKeys[event.keyCode].map { "F\($0)" }
            ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        self.init(keyCode: event.keyCode, modifiers: flags.intersection(Self.modifierMask), keyLabel: label)
        guard groupMode ? isValidGroupMode : isValid else { return nil }
    }
}

enum ShortcutTarget: String, CaseIterable {
    case allWindows, currentApp, sidebar, search, groupMode

    var title: String {
        switch self {
        case .allWindows: "All windows"
        case .currentApp: "Current app windows"
        case .sidebar: "Show or hide sidebar"
        case .search: "Search windows"
        case .groupMode: "Toggle switcher groups"
        }
    }
}

enum SwitcherAction: Equatable {
    case toggleSidebar
    case dismissSidebar
    case begin(currentAppOnly: Bool, reverse: Bool)
    case beginSearch
    case step(Int)
    case groupArrow(Int, shifted: Bool)
    case toggleGroups
    case search(String)
    /// A character typed in a number session; AppController decides between number input and search.
    case numberCharacter(String)
    case numberBackspace
    /// The switcher's own shortcut key pressed in a number session; AppController decides ignore, type or step.
    case numberSessionShortcut(String, step: Int)
    case commit
    case cancel
}

private struct ShortcutState {
    private(set) var isSwitching = false
    private(set) var isSearchSession = false
    private(set) var heldModifiers: CGEventFlags = []
    private(set) var searchQuery = ""
    mutating func beginSearch(allowed: Bool) -> SwitcherAction? {
        guard !isSwitching, allowed else { return nil }
        isSwitching = true
        isSearchSession = true
        heldModifiers = []
        searchQuery = ""
        return .beginSearch
    }

    mutating func begin(currentAppOnly: Bool, reverse: Bool, allowed: Bool,
                        modifiers: CGEventFlags = .maskCommand) -> SwitcherAction? {
        guard !isSwitching, allowed else { return nil }
        isSwitching = true
        isSearchSession = false
        heldModifiers = modifiers
        searchQuery = ""
        return .begin(currentAppOnly: currentAppOnly, reverse: reverse)
    }

    mutating func step(_ amount: Int) -> SwitcherAction? {
        isSwitching ? .step(amount) : nil
    }

    mutating func appendToSearch(_ characters: String) -> SwitcherAction? {
        guard isSwitching, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else { return nil }
        searchQuery += characters
        return .search(searchQuery)
    }

    mutating func typeNumberCharacter(_ characters: String) -> SwitcherAction? {
        guard isSwitching, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else { return nil }
        return .numberCharacter(characters)
    }

    mutating func numberBackspace() -> SwitcherAction? {
        guard isSwitching else { return nil }
        return .numberBackspace
    }

    mutating func deleteFromSearch() -> SwitcherAction? {
        guard isSwitching else { return nil }
        if !searchQuery.isEmpty { searchQuery.removeLast() }
        return .search(searchQuery)
    }

    mutating func finish(commit: Bool) -> SwitcherAction? {
        guard isSwitching else { return nil }
        isSwitching = false
        isSearchSession = false
        heldModifiers = []
        searchQuery = ""
        return commit ? .commit : .cancel
    }
}

@MainActor
final class ShortcutController: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var recordingTarget: ShortcutTarget?
    @Published private(set) var recordingErrorKey: String?
    var onAction: ((SwitcherAction) -> Void)?
    var canBegin: ((Bool) -> Bool)?
    var canDismissSidebar: (() -> Bool)?
    private(set) var allWindowsShortcut = KeyboardShortcut.allWindows
    private(set) var currentAppShortcut = KeyboardShortcut.currentApp
    private(set) var sidebarShortcut: KeyboardShortcut? = .sidebar
    private(set) var searchShortcut: KeyboardShortcut?
    private var groupModeShortcut: KeyboardShortcut?
    private var switcherGroupsEnabled = true
    /// When true, characters typed in a held-modifier switcher session go to AppController in order (number input).
    var windowNumbersEnabled = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var state = ShortcutState()
    private var recordingMonitor: Any?
    private var saveRecording: ((KeyboardShortcut) -> Bool)?

    func configure(allWindows: KeyboardShortcut, currentApp: KeyboardShortcut,
                   sidebar: KeyboardShortcut? = .sidebar, search: KeyboardShortcut? = nil,
                   groupMode: KeyboardShortcut? = nil, switcherGroupsEnabled: Bool = true) {
        guard allWindows.isValid, currentApp.isValid, !allWindows.conflicts(with: currentApp),
              sidebar.map({ $0.isValid && !$0.conflicts(with: allWindows) && !$0.conflicts(with: currentApp) }) ?? true,
              search.map({ $0.isValid && !$0.conflicts(with: allWindows) && !$0.conflicts(with: currentApp)
                  && !(sidebar?.conflicts(with: $0) ?? false) && groupMode?.keyCode != $0.keyCode }) ?? true,
              allWindows != allWindowsShortcut || currentApp != currentAppShortcut
                || sidebar != sidebarShortcut || search != searchShortcut || groupMode != groupModeShortcut
                || switcherGroupsEnabled != self.switcherGroupsEnabled else { return }
        if let action = state.finish(commit: false) { onAction?(action) }
        allWindowsShortcut = allWindows
        currentAppShortcut = currentApp
        sidebarShortcut = sidebar
        searchShortcut = search
        groupModeShortcut = groupMode
        self.switcherGroupsEnabled = switcherGroupsEnabled
    }

    func beginRecording(target: ShortcutTarget, onSave: @escaping (KeyboardShortcut) -> Bool) {
        cancelRecording()
        if let action = state.finish(commit: false) { onAction?(action) }
        onAction?(.dismissSidebar)
        recordingTarget = target
        saveRecording = onSave
        // Also records in Settings before Accessibility permission is granted.
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let captured = MainActor.assumeIsolated {
                guard let self, self.recordingTarget != nil else { return false }
                self.record(event)
                return true
            }
            return captured ? nil : event
        }
    }

    func cancelRecording() {
        if let recordingMonitor { NSEvent.removeMonitor(recordingMonitor) }
        recordingMonitor = nil
        saveRecording = nil
        recordingTarget = nil
        recordingErrorKey = nil
    }

    private func record(_ event: NSEvent) {
        guard let recordingTarget, !event.isARepeat else { return }
        if event.keyCode == 53 {
            cancelRecording()
        } else if let shortcut = KeyboardShortcut(event: event, groupMode: recordingTarget == .groupMode) {
            if saveRecording?(shortcut) == true {
                cancelRecording()
            } else {
                recordingErrorKey = "Shortcuts must be different."
            }
        } else {
            recordingErrorKey = recordingTarget == .groupMode
                ? "Choose a key other than Shift or the window navigation keys."
                : "Use Command, Option or Control with a key; Shift is reserved for reverse switching."
        }
    }

    func start() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        if let eventTap {
            // The tap survives transient trust loss or session switches; re-enable it instead of no-op.
            CGEvent.tapEnable(tap: eventTap, enable: true)
            isRunning = true
            return true
        }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: shortcutEventCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        observeSessionChanges()
        return true
    }

    func stop() {
        cancelRecording()
        if let action = state.finish(commit: false) { onAction?(action) }
        onAction?(.dismissSidebar)
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        runLoopSource = nil
        eventTap = nil
        isRunning = false
    }

    func resetState() {
        _ = state.finish(commit: false)
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let action = state.finish(commit: false) { emit(action, deferred: true) }
            emit(.dismissSidebar, deferred: true)
            if AXIsProcessTrusted(), let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard AXIsProcessTrusted() else {
            if let action = state.finish(commit: false) { emit(action, deferred: true) }
            emit(.dismissSidebar, deferred: true)
            isRunning = false
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        if type == .flagsChanged {
            if let action = modifierAction(flags: flags) { emit(action, deferred: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }

        if recordingTarget != nil {
            // Defer AppKit/UI work until after the event tap returns, and swallow even ⌘Tab.
            if let keyEvent = NSEvent(cgEvent: event) {
                DispatchQueue.main.async { [weak self] in self?.record(keyEvent) }
            }
            return nil
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard onAction != nil else { return Unmanaged.passUnretained(event) }
        let characters = state.isSwitching ? NSEvent(cgEvent: event).flatMap(Self.searchCharacters) : nil
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        guard let action = keyAction(keyCode: keyCode, flags: flags, characters: characters, isRepeat: isRepeat) else {
            // No key commands may reach the frontmost app while the switcher owns input.
            let repeatingSearchShortcut = isRepeat && !flags.contains(.maskShift)
                && searchShortcut?.matches(keyCode: keyCode, flags: flags) == true
            return state.isSwitching || repeatingSearchShortcut ? nil : Unmanaged.passUnretained(event)
        }
        if action != .toggleSidebar || !isRepeat {
            emit(action, deferred: true)
        }
        return nil
    }

    private func modifierAction(flags: CGEventFlags) -> SwitcherAction? {
        guard state.isSwitching, !state.isSearchSession, !flags.contains(state.heldModifiers) else { return nil }
        return state.finish(commit: true)
    }

    private static func searchCharacters(_ event: NSEvent) -> String? {
        event.characters(byApplyingModifiers: event.modifierFlags.intersection([.shift, .capsLock]))
    }

    private func keyAction(keyCode: UInt16, flags: CGEventFlags, characters: String? = nil,
                           isRepeat: Bool = false) -> SwitcherAction? {
        let shifted = flags.contains(.maskShift)
        let modifiers = flags.intersection(KeyboardShortcut.modifierMask)
        let isNumberSession = windowNumbersEnabled && state.isSwitching && !state.isSearchSession
        // In a number session a digit beats every shortcut bound to a digit key, including the switcher's own.
        if isNumberSession, modifiers == state.heldModifiers, let characters, characters.count == 1,
           let character = characters.first, character.isASCII, character.isNumber {
            return isRepeat ? nil : state.typeNumberCharacter(characters)
        }
        if switcherGroupsEnabled, state.isSwitching, modifiers == state.heldModifiers, keyCode == 123 || keyCode == 124 {
            return isRepeat ? nil : .groupArrow(keyCode == 123 ? -1 : 1, shifted: shifted)
        }
        if !shifted, sidebarShortcut?.matches(keyCode: keyCode, flags: flags) == true {
            _ = state.finish(commit: false)
            return .toggleSidebar
        }
        if !state.isSwitching, keyCode == 53, canDismissSidebar?() == true {
            return .dismissSidebar
        }
        if state.isSwitching {
            if state.isSearchSession {
                if !shifted, searchShortcut?.matches(keyCode: keyCode, flags: flags) == true {
                    return isRepeat ? nil : state.finish(commit: false)
                }
                if keyCode == 36 || keyCode == 76 { return state.finish(commit: true) }
            }
            if switcherGroupsEnabled, let groupModeShortcut, keyCode == groupModeShortcut.keyCode, !shifted,
               modifiers == state.heldModifiers.union(groupModeShortcut.modifiers) {
                return isRepeat ? nil : .toggleGroups
            }
            if allWindowsShortcut.matches(keyCode: keyCode, flags: flags)
                || currentAppShortcut.matches(keyCode: keyCode, flags: flags) {
                let step = flags.contains(.maskShift) ? -1 : 1
                if isNumberSession, keyCode != 48, keyCode != 50 {
                    return .numberSessionShortcut(characters ?? "", step: step)
                }
                if state.searchQuery.isEmpty { return state.step(step) }
            }
            switch keyCode {
            case 48, 50:
                return state.step(flags.contains(.maskShift) ? -1 : 1)
            case 126:
                return state.step(-1)
            case 125:
                return state.step(1)
            case 51:
                return isNumberSession ? state.numberBackspace() : state.deleteFromSearch()
            case 53:
                return state.finish(commit: false)
            default:
                if state.isSearchSession, !flags.intersection([.maskCommand, .maskControl]).isEmpty { return nil }
                if isNumberSession {
                    // A digit with extra modifiers or from key repeat must not reach number input.
                    if let characters, characters.count == 1, let character = characters.first,
                       character.isASCII, character.isNumber, modifiers != state.heldModifiers || isRepeat {
                        return nil
                    }
                    return characters.flatMap { state.typeNumberCharacter($0) }
                }
                return characters.flatMap { state.appendToSearch($0) }
            }
        }

        if !shifted, searchShortcut?.matches(keyCode: keyCode, flags: flags) == true {
            guard !isRepeat else { return nil }
            return state.beginSearch(allowed: canBegin?(false) ?? true)
        }

        let currentAppOnly: Bool
        let shortcut: KeyboardShortcut
        if allWindowsShortcut.matches(keyCode: keyCode, flags: flags) {
            currentAppOnly = false
            shortcut = allWindowsShortcut
        } else if currentAppShortcut.matches(keyCode: keyCode, flags: flags) {
            currentAppOnly = true
            shortcut = currentAppShortcut
        } else {
            return nil
        }

        return state.begin(
            currentAppOnly: currentAppOnly,
            reverse: flags.contains(.maskShift),
            allowed: canBegin?(currentAppOnly) ?? true,
            modifiers: shortcut.modifiers
        )
    }

    private func emit(_ action: SwitcherAction, deferred: Bool) {
        guard deferred else {
            onAction?(action)
            return
        }
        DispatchQueue.main.async { [weak self] in self?.onAction?(action) }
    }

    private func observeSessionChanges() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.cancelRecording()
                    if let action = self.state.finish(commit: false) { self.onAction?(action) }
                    self.onAction?(.dismissSidebar)
                    if let eventTap = self.eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
                    self.isRunning = false
                }
            },
            center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in
                    guard AXIsProcessTrusted(), let eventTap = self?.eventTap else { return }
                    CGEvent.tapEnable(tap: eventTap, enable: true)
                    self?.isRunning = true
                }
            }
        ]
    }

    static func selfCheck() -> Bool {
        var state = ShortcutState()
        guard KeyboardShortcut.allWindows.display == "⌘Tab",
              KeyboardShortcut.currentApp.display == "⌘`",
              state.begin(currentAppOnly: false, reverse: false, allowed: false) == nil,
              state.begin(currentAppOnly: false, reverse: false, allowed: true) == .begin(currentAppOnly: false, reverse: false),
              state.step(1) == .step(1),
              state.finish(commit: false) == .cancel,
              state.begin(currentAppOnly: true, reverse: true, allowed: true) == .begin(currentAppOnly: true, reverse: true),
              state.finish(commit: true) == .commit,
              state.finish(commit: true) == nil else { return false }

        let controller = ShortcutController()
        guard controller.keyAction(keyCode: 48, flags: []) == nil,
              controller.keyAction(keyCode: 48, flags: [.maskCommand, .maskControl]) == nil,
              controller.keyAction(keyCode: 48, flags: [.maskCommand, .maskShift])
                == .begin(currentAppOnly: false, reverse: true),
              controller.keyAction(keyCode: 48, flags: [.maskCommand, .maskShift]) == .step(-1),
              controller.keyAction(keyCode: 50, flags: .maskCommand) == .step(1),
              controller.modifierAction(flags: [.maskCommand, .maskShift]) == nil,
              controller.modifierAction(flags: .maskShift) == .commit,
              controller.keyAction(keyCode: 50, flags: .maskCommand)
                == .begin(currentAppOnly: true, reverse: false),
              controller.keyAction(keyCode: 53, flags: .maskCommand) == .cancel else { return false }

        let custom = KeyboardShortcut(keyCode: 16, modifiers: [.maskControl, .maskAlternate], keyLabel: "Y")
        let sameKey = KeyboardShortcut(keyCode: 16, modifiers: .maskCommand, keyLabel: "Y")
        guard custom.isValid, custom.display == "⌃⌥Y", !custom.conflicts(with: sameKey),
              !KeyboardShortcut(keyCode: 16, modifiers: [], keyLabel: "Y").isValid,
              !KeyboardShortcut(keyCode: 16, modifiers: [.maskCommand, .maskShift], keyLabel: "Y").isValid,
              !KeyboardShortcut(keyCode: 53, modifiers: .maskCommand, keyLabel: "Esc").isValid else { return false }
        controller.configure(allWindows: custom, currentApp: sameKey)
        guard controller.keyAction(keyCode: 48, flags: .maskCommand) == nil,
              controller.keyAction(keyCode: 50, flags: .maskCommand) == nil,
              controller.keyAction(keyCode: 16, flags: .maskControl) == nil,
              controller.keyAction(keyCode: 16, flags: [.maskControl, .maskAlternate, .maskShift])
                == .begin(currentAppOnly: false, reverse: true),
              controller.keyAction(keyCode: 16, flags: custom.modifiers) == .step(1),
              controller.keyAction(keyCode: 48, flags: [.maskControl, .maskAlternate, .maskShift]) == .step(-1),
              controller.keyAction(keyCode: 126, flags: custom.modifiers) == .step(-1),
              controller.keyAction(keyCode: 125, flags: custom.modifiers) == .step(1),
              controller.keyAction(keyCode: 0, flags: custom.modifiers) == nil,
              controller.modifierAction(flags: [.maskControl, .maskAlternate, .maskShift]) == nil,
              controller.modifierAction(flags: .maskControl) == .commit,
              controller.keyAction(keyCode: 16, flags: .maskCommand)
                == .begin(currentAppOnly: true, reverse: false),
              controller.modifierAction(flags: []) == .commit else { return false }
        controller.canBegin = { _ in false }
        guard controller.keyAction(keyCode: 16, flags: custom.modifiers) == nil else { return false }
        controller.canBegin = nil
        guard controller.keyAction(keyCode: 16, flags: custom.modifiers) != nil else { return false }
        var cancelled = false
        controller.onAction = { cancelled = $0 == .cancel }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp)
        guard cancelled, controller.modifierAction(flags: []) == nil else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .allWindows)
        guard controller.currentAppShortcut == .currentApp else { return false }

        guard KeyboardShortcut.sidebar.display == "⌃⌘B",
              controller.keyAction(keyCode: 11, flags: [.maskControl, .maskCommand]) == .toggleSidebar,
              controller.modifierAction(flags: []) == nil,
              controller.keyAction(keyCode: 11, flags: [.maskControl, .maskCommand, .maskShift]) == nil,
              controller.keyAction(keyCode: 11, flags: .maskCommand) == nil,
              controller.keyAction(keyCode: 53, flags: []) == nil else { return false }
        controller.canDismissSidebar = { true }
        guard controller.keyAction(keyCode: 53, flags: []) == .dismissSidebar,
              controller.keyAction(keyCode: 48, flags: .maskCommand) != nil,
              controller.keyAction(keyCode: 53, flags: .maskCommand) == .cancel,
              controller.keyAction(keyCode: 48, flags: .maskCommand) != nil,
              controller.keyAction(keyCode: 11, flags: [.maskControl, .maskCommand]) == .toggleSidebar,
              controller.modifierAction(flags: []) == nil else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: custom)
        guard controller.sidebarShortcut == custom,
              controller.keyAction(keyCode: 11, flags: [.maskControl, .maskCommand]) == nil,
              controller.keyAction(keyCode: 16, flags: custom.modifiers) == .toggleSidebar else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: .allWindows)
        guard controller.sidebarShortcut == custom else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: nil)
        guard controller.sidebarShortcut == nil,
              controller.keyAction(keyCode: 16, flags: custom.modifiers) == nil else { return false }

        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                          modifierFlags: [.control, .option], timestamp: 0,
                                          windowNumber: 0, context: nil, characters: "y",
                                          charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16),
              let recorded = KeyboardShortcut(event: event),
              recorded.matches(keyCode: 16, flags: custom.modifiers), recorded.keyLabel == "Y",
              Self.searchCharacters(event) == "y" else { return false }

        var acceptRecording = false
        var saved: KeyboardShortcut?
        controller.beginRecording(target: .sidebar) { shortcut in
            guard acceptRecording else { return false }
            saved = shortcut
            return true
        }
        defer { controller.cancelRecording() }
        controller.record(event)
        guard controller.recordingTarget == .sidebar,
              controller.recordingErrorKey == "Shortcuts must be different.", saved == nil else { return false }
        acceptRecording = true
        controller.record(event)
        guard saved == recorded, controller.recordingTarget == nil,
              controller.recordingMonitor == nil, controller.recordingErrorKey == nil else { return false }
        controller.beginRecording(target: .currentApp) { _ in false }
        guard let invalid = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, characters: "y",
                                            charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16),
              let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, characters: "\u{1b}",
                                           charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { return false }
        controller.record(invalid)
        guard controller.recordingTarget == .currentApp, controller.recordingErrorKey != nil else { return false }
        controller.record(escape)
        guard controller.recordingTarget == nil, controller.recordingMonitor == nil,
              controller.recordingErrorKey == nil else { return false }

        let searchController = ShortcutController()
        guard searchController.keyAction(keyCode: 13, flags: .maskCommand, characters: "w") == nil,
              searchController.keyAction(keyCode: 48, flags: .maskCommand)
                == .begin(currentAppOnly: false, reverse: false),
              searchController.keyAction(keyCode: 13, flags: .maskCommand, characters: "w") == .search("w"),
              searchController.keyAction(keyCode: 12, flags: .maskCommand, characters: "q") == .search("wq"),
              searchController.keyAction(keyCode: 8, flags: .maskCommand, characters: "C") == .search("wqC"),
              searchController.keyAction(keyCode: 49, flags: .maskCommand, characters: " ") == .search("wqC "),
              searchController.keyAction(keyCode: 51, flags: .maskCommand) == .search("wqC"),
              searchController.keyAction(keyCode: 48, flags: [.maskCommand, .maskShift]) == .step(-1),
              searchController.keyAction(keyCode: 0, flags: .maskCommand, characters: "中") == nil,
              searchController.keyAction(keyCode: 122, flags: .maskCommand, characters: "\u{f704}") == nil,
              searchController.modifierAction(flags: []) == .commit,
              searchController.state.searchQuery.isEmpty,
              searchController.keyAction(keyCode: 48, flags: .maskCommand)
                == .begin(currentAppOnly: false, reverse: false),
              searchController.keyAction(keyCode: 51, flags: .maskCommand) == .search(""),
              searchController.keyAction(keyCode: 0, flags: .maskCommand, characters: "a") == .search("a"),
              searchController.keyAction(keyCode: 53, flags: .maskCommand) == .cancel,
              searchController.state.searchQuery.isEmpty else { return false }
        searchController.configure(allWindows: custom, currentApp: sameKey)
        guard searchController.keyAction(keyCode: 16, flags: custom.modifiers)
                == .begin(currentAppOnly: false, reverse: false),
              searchController.keyAction(keyCode: 0, flags: custom.modifiers, characters: "a") == .search("a"),
              searchController.keyAction(keyCode: 16, flags: custom.modifiers, characters: "y") == .search("ay"),
              searchController.modifierAction(flags: .maskControl) == .commit,
              searchController.state.searchQuery.isEmpty else { return false }
        let groupKey = KeyboardShortcut(keyCode: 118, modifiers: .maskAlternate, keyLabel: "F4")
        let arrow = KeyboardShortcut(keyCode: 124, modifiers: .maskCommand, keyLabel: "→")
        let grouped = ShortcutController()
        grouped.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: arrow, groupMode: groupKey)
        guard grouped.keyAction(keyCode: 123, flags: .maskCommand) == nil,
              grouped.keyAction(keyCode: 124, flags: .maskCommand) == .toggleSidebar,
              grouped.keyAction(keyCode: 118, flags: [.maskCommand, .maskAlternate]) == nil,
              grouped.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false),
              grouped.keyAction(keyCode: 123, flags: .maskCommand) == .groupArrow(-1, shifted: false),
              grouped.keyAction(keyCode: 124, flags: .maskCommand) == .groupArrow(1, shifted: false),
              grouped.keyAction(keyCode: 124, flags: [.maskCommand, .maskShift]) == .groupArrow(1, shifted: true),
              grouped.keyAction(keyCode: 124, flags: .maskCommand, isRepeat: true) == nil,
              grouped.keyAction(keyCode: 118, flags: .maskCommand) == nil,
              grouped.keyAction(keyCode: 118, flags: [.maskCommand, .maskAlternate]) == .toggleGroups,
              grouped.keyAction(keyCode: 118, flags: [.maskCommand, .maskAlternate], isRepeat: true) == nil,
              grouped.modifierAction(flags: .maskCommand) == nil,
              grouped.modifierAction(flags: []) == .commit else { return false }
        grouped.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: arrow,
                          groupMode: groupKey, switcherGroupsEnabled: false)
        guard grouped.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false),
              grouped.keyAction(keyCode: 123, flags: .maskCommand) == nil,
              grouped.keyAction(keyCode: 118, flags: [.maskCommand, .maskAlternate]) == nil,
              grouped.keyAction(keyCode: 48, flags: .maskCommand) == .step(1),
              grouped.keyAction(keyCode: 124, flags: .maskCommand) == .toggleSidebar else { return false }
        return searchShortcutSelfCheck()
    }

    private static func searchShortcutSelfCheck() -> Bool {
        func check(_ passed: Bool, _ message: String) -> Bool {
            if !passed {
                FileHandle.standardError.write(Data("ShortcutController.selfCheck assertion failed: \(message)\n".utf8))
            }
            return passed
        }
        guard check(KeyboardShortcut.search.display == "⌥Space" && KeyboardShortcut.search.isValid,
                    "search shortcut must be valid ⌥Space") else { return false }
        var searchState = ShortcutState()
        guard check(searchState.beginSearch(allowed: false) == nil && !searchState.isSwitching,
                    "disallowed search must not capture input"),
              check(searchState.beginSearch(allowed: true) == .beginSearch && searchState.isSwitching
                  && searchState.isSearchSession && searchState.heldModifiers.isEmpty,
                    "allowed search must begin without held modifiers"),
              check(searchState.beginSearch(allowed: true) == nil, "search must not begin twice"),
              check(searchState.finish(commit: false) == .cancel && !searchState.isSearchSession,
                    "search cancellation must clear its state"),
              check(searchState.begin(currentAppOnly: false, reverse: false, allowed: true)
                  == .begin(currentAppOnly: false, reverse: false) && !searchState.isSearchSession,
                    "ordinary switching must clear search mode") else { return false }

        let controller = ShortcutController()
        guard check(controller.searchShortcut == nil && controller.keyAction(keyCode: 49, flags: .maskAlternate) == nil,
                    "disabled search shortcut must pass through") else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, search: .search)
        guard check(controller.searchShortcut == .search, "configure must install search shortcut"),
              check(controller.keyAction(keyCode: 49, flags: [.maskAlternate, .maskShift]) == nil,
                    "Shift must not begin search") else { return false }
        controller.canBegin = { _ in false }
        guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate) == nil,
                    "search must respect canBegin") else { return false }
        controller.canBegin = { !$0 }
        guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate) == .beginSearch,
                    "Option-Space must begin all-window search"),
              check(controller.modifierAction(flags: []) == nil && controller.state.isSearchSession,
                    "releasing modifiers must keep search open"),
              check(controller.keyAction(keyCode: 13, flags: [], characters: "w") == .search("w"),
                    "plain characters must filter"),
              check(controller.keyAction(keyCode: 0, flags: .maskAlternate, characters: "a") == .search("wa"),
                    "Option-held characters must filter"),
              check(controller.keyAction(keyCode: 8, flags: .maskCommand, characters: "c") == nil
                  && controller.keyAction(keyCode: 9, flags: .maskControl, characters: "v") == nil
                  && controller.state.searchQuery == "wa", "Command/Control characters must not enter query"),
              check(controller.keyAction(keyCode: 126, flags: []) == .step(-1)
                  && controller.keyAction(keyCode: 125, flags: []) == .step(1)
                  && controller.keyAction(keyCode: 48, flags: []) == .step(1)
                  && controller.keyAction(keyCode: 48, flags: .maskShift) == .step(-1),
                    "search navigation must move selection"),
              check(controller.keyAction(keyCode: 51, flags: []) == .search("w"),
                    "Backspace must delete one character"),
              check(controller.keyAction(keyCode: 49, flags: .maskAlternate, characters: " ", isRepeat: true) == nil
                  && controller.state.isSwitching && controller.state.searchQuery == "w",
                    "shortcut autorepeat must not toggle or insert spaces"),
              check(controller.keyAction(keyCode: 36, flags: []) == .commit && !controller.state.isSearchSession,
                    "Return must commit search") else { return false }
        for keyCode: UInt16 in [76, 53, 49] {
            guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate) == .beginSearch,
                        "search must reopen after finishing") else { return false }
            let flags: CGEventFlags = keyCode == 49 ? .maskAlternate : []
            guard check(controller.keyAction(keyCode: keyCode, flags: flags) == (keyCode == 76 ? .commit : .cancel),
                        "Enter must commit; Esc and shortcut must cancel") else { return false }
        }
        guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate, isRepeat: true) == nil
                  && !controller.state.isSwitching, "autorepeat must not reopen a cancelled search"),
              check(controller.keyAction(keyCode: 48, flags: .maskCommand)
                  == .begin(currentAppOnly: false, reverse: false), "ordinary switching must still begin"),
              check(controller.keyAction(keyCode: 36, flags: .maskCommand) == nil && controller.state.isSwitching,
                    "Return must not commit ordinary switching"),
              check(controller.modifierAction(flags: []) == .commit,
                    "modifier release must still commit ordinary switching") else { return false }
        for conflicting in [KeyboardShortcut.allWindows, .currentApp, .sidebar,
                            KeyboardShortcut(keyCode: 53, modifiers: .maskAlternate, keyLabel: "Esc")] {
            controller.configure(allWindows: .allWindows, currentApp: .currentApp, search: conflicting)
            guard check(controller.searchShortcut == .search, "configure must reject conflicting or invalid search") else { return false }
        }
        guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate) == .beginSearch,
                    "search must still begin after rejected configuration"),
              check(controller.keyAction(keyCode: 11, flags: [.maskControl, .maskCommand]) == .toggleSidebar
                  && !controller.state.isSwitching, "sidebar shortcut must retain priority") else { return false }
        let groupKey = KeyboardShortcut(keyCode: 118, modifiers: [], keyLabel: "F4")
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, search: .search, groupMode: groupKey)
        guard check(controller.keyAction(keyCode: 49, flags: .maskAlternate) == .beginSearch,
                    "search must begin alongside group mode"),
              check(controller.keyAction(keyCode: 124, flags: []) == .groupArrow(1, shifted: false)
                  && controller.keyAction(keyCode: 118, flags: []) == .toggleGroups,
                    "group navigation must work in search"),
              check(controller.keyAction(keyCode: 36, flags: []) == .commit, "Return must still commit grouped search")
        else { return false }
        controller.configure(allWindows: .allWindows, currentApp: .currentApp, search: .search,
                             groupMode: KeyboardShortcut(keyCode: 49, modifiers: [], keyLabel: "Space"))
        guard check(controller.searchShortcut == .search && controller.keyAction(keyCode: 118, flags: []) == nil,
                    "configure must reject search sharing the group mode key") else { return false }
        return numberInputSelfCheck()
    }

    private static func numberInputSelfCheck() -> Bool {
        func check(_ passed: Bool, _ message: String) -> Bool {
            if !passed {
                FileHandle.standardError.write(Data("ShortcutController.selfCheck assertion failed: \(message)\n".utf8))
            }
            return passed
        }
        // Keys in a number session go to AppController in order; Tab and release still work.
        let numbers = ShortcutController()
        numbers.windowNumbersEnabled = true
        guard check(numbers.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false),
                    "number session must begin with Command-Tab"),
              check(numbers.keyAction(keyCode: 19, flags: .maskCommand, characters: "2") == .numberCharacter("2"),
                    "a digit must be number-session input"),
              check(numbers.keyAction(keyCode: 19, flags: .maskCommand, characters: "2", isRepeat: true) == nil,
                    "a repeated digit must be ignored"),
              check(numbers.keyAction(keyCode: 3, flags: .maskCommand, characters: "f") == .numberCharacter("f"),
                    "a letter must go to AppController in order"),
              check(numbers.keyAction(keyCode: 51, flags: .maskCommand) == .numberBackspace,
                    "backspace must go to AppController in order"),
              check(numbers.keyAction(keyCode: 48, flags: .maskCommand) == .step(1), "Tab must still move after typing"),
              check(numbers.modifierAction(flags: []) == .commit, "releasing Command must commit") else { return false }

        // Numbers off: digits stay search text.
        let plain = ShortcutController()
        guard check(plain.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false)
                    && plain.keyAction(keyCode: 19, flags: .maskCommand, characters: "2") == .search("2"),
                    "with numbers off a digit must be search text") else { return false }

        // Search session: no number input.
        let search = ShortcutController()
        search.windowNumbersEnabled = true
        search.configure(allWindows: .allWindows, currentApp: .currentApp, search: .search)
        guard check(search.keyAction(keyCode: 49, flags: .maskAlternate) == .beginSearch
                    && search.keyAction(keyCode: 19, flags: [], characters: "2") == .search("2"),
                    "a search session must keep digits as search text") else { return false }

        // Digit shortcuts give way to number input inside the switcher only.
        let commandTwo = KeyboardShortcut(keyCode: 19, modifiers: .maskCommand, keyLabel: "2")
        let sidebar = ShortcutController()
        sidebar.windowNumbersEnabled = true
        sidebar.configure(allWindows: .allWindows, currentApp: .currentApp, sidebar: commandTwo)
        guard check(sidebar.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false)
                    && sidebar.keyAction(keyCode: 19, flags: .maskCommand, characters: "2") == .numberCharacter("2"),
                    "a digit sidebar shortcut must give way inside the switcher"),
              check(sidebar.modifierAction(flags: []) == .commit
                    && sidebar.keyAction(keyCode: 19, flags: .maskCommand) == .toggleSidebar,
                    "a digit sidebar shortcut must work outside the switcher") else { return false }

        let group = ShortcutController()
        group.windowNumbersEnabled = true
        group.configure(allWindows: .allWindows, currentApp: .currentApp,
                        groupMode: KeyboardShortcut(keyCode: 19, modifiers: [], keyLabel: "2"))
        guard check(group.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false)
                    && group.keyAction(keyCode: 19, flags: .maskCommand, characters: "2") == .numberCharacter("2"),
                    "a digit group-mode key must give way to number input") else { return false }

        let commandOne = ShortcutController()
        commandOne.windowNumbersEnabled = true
        commandOne.configure(allWindows: KeyboardShortcut(keyCode: 18, modifiers: .maskCommand, keyLabel: "1"),
                             currentApp: .currentApp)
        guard check(commandOne.keyAction(keyCode: 18, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false),
                    "a Command-1 switcher shortcut must still open the switcher"),
              check(commandOne.keyAction(keyCode: 18, flags: .maskCommand, characters: "1") == .numberCharacter("1")
                    && commandOne.keyAction(keyCode: 18, flags: .maskCommand, characters: "1") == .numberCharacter("1"),
                    "with a Command-1 switcher shortcut, 1 and 1 must be number input (11)"),
              check(commandOne.keyAction(keyCode: 48, flags: .maskCommand) == .step(1),
                    "Tab must still move with a Command-1 switcher shortcut") else { return false }

        // A letter switcher shortcut goes to AppController in order; it decides ignore, type or step.
        let letterKey = KeyboardShortcut(keyCode: 16, modifiers: [.maskControl, .maskAlternate], keyLabel: "Y")
        let letter = ShortcutController()
        letter.windowNumbersEnabled = true
        letter.configure(allWindows: letterKey, currentApp: .currentApp)
        guard check(letter.keyAction(keyCode: 16, flags: [.maskControl, .maskAlternate])
                    == .begin(currentAppOnly: false, reverse: false), "a letter switcher shortcut must open the switcher"),
              check(letter.keyAction(keyCode: 16, flags: [.maskControl, .maskAlternate], characters: "y")
                    == .numberSessionShortcut("y", step: 1),
                    "a letter switcher shortcut must go to AppController in a number session") else { return false }

        // A digit with extra modifiers or from key repeat never reaches number input.
        let extra = ShortcutController()
        extra.windowNumbersEnabled = true
        guard check(extra.keyAction(keyCode: 48, flags: .maskCommand) == .begin(currentAppOnly: false, reverse: false),
                    "extra-modifier check must begin"),
              check(extra.keyAction(keyCode: 19, flags: [.maskCommand, .maskAlternate], characters: "2") == nil,
                    "a digit with an extra modifier must be ignored"),
              check(extra.keyAction(keyCode: 19, flags: [.maskCommand, .maskAlternate], characters: "2", isRepeat: true) == nil,
                    "a repeated digit with an extra modifier must be ignored"),
              check(extra.state.isSwitching, "ignored digits must keep the session open") else { return false }
        return true
    }
}

private let shortcutEventCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<ShortcutController>.fromOpaque(userInfo).takeUnretainedValue()
    return MainActor.assumeIsolated { controller.handle(type: type, event: event) }
}
