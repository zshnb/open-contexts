import AppKit
import OpenContextsCore
import QuartzCore

let appAccentColor = NSColor(srgbRed: 80 / 255, green: 151 / 255,
                            blue: 247 / 255, alpha: 1)

@MainActor
final class CallbackButton: NSButton {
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

@MainActor
func resolvedApplicationIcon(for window: WindowInfo) -> NSImage? {
    let source = NSRunningApplication(processIdentifier: window.processID)?.icon
        ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.appID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    guard let source else { return nil }
    let icon = (source.copy() as? NSImage) ?? source
    icon.size = NSSize(width: 24, height: 24)
    return icon
}

@MainActor
func fallbackApplicationIcon(for window: WindowInfo) -> NSImage {
    let source = NSImage(systemSymbolName: "macwindow", accessibilityDescription: window.displayTitle)
        ?? NSImage(size: NSSize(width: 24, height: 24))
    let icon = (source.copy() as? NSImage) ?? source
    icon.size = NSSize(width: 24, height: 24)
    return icon
}

extension CGRect {
    func approximatelyEquals(_ other: CGRect) -> Bool {
        abs(minX - other.minX) < 0.5 && abs(minY - other.minY) < 0.5
            && abs(width - other.width) < 0.5 && abs(height - other.height) < 0.5
    }
}
