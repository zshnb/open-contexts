import AppKit
import ApplicationServices

@MainActor
enum AccessibilitySettings {
    static func instructions(language: AppLanguage) -> String {
        if #available(macOS 27, *) {
            return L10n.text("To list other apps’ windows, enable OpenContexts under Privacy & Security → System & App Protection Override.", language: language)
        }
        return L10n.text("Enable OpenContexts in Privacy & Security → Accessibility to list other apps’ windows.", language: language)
    }

    static func open(language: AppLanguage) {
        // Register the requesting app even on a fresh install. The prompt alone
        // may be suppressed after macOS has already recorded a decision.
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }

        let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        guard !NSWorkspace.shared.open(pane) else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.text("Couldn’t open System Settings.", language: language)
        alert.informativeText = instructions(language: language)
        alert.runModal()
    }
}
