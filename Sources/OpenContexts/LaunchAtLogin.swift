import Combine
import Foundation
import OpenContextsCore
import ServiceManagement

final class MainAppLoginItem: LoginItemRegistry {
    var status: LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .disabled
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Mirrors the system login item for the Settings toggle. Nothing is stored in UserDefaults because users can
/// also change the login item in System Settings.
@MainActor
final class LaunchAtLoginController: ObservableObject {
    @Published private(set) var state: LaunchAtLoginState
    private let registry: LoginItemRegistry

    init(registry: LoginItemRegistry = MainAppLoginItem()) {
        self.registry = registry
        state = LaunchAtLoginState(status: registry.status)
    }

    func refresh() {
        let next = LaunchAtLoginState(status: registry.status)
        guard next != state else { return }
        state = next
    }

    func setEnabled(_ enabled: Bool) {
        state = LaunchAtLoginState.set(enabled, using: registry)
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    final class SelfCheckRegistry: LoginItemRegistry {
        var status = LaunchAtLoginStatus.disabled
        var failRegistration = false
        func register() throws {
            if failRegistration { throw CocoaError(.fileWriteNoPermission) }
            status = .requiresApproval
        }
        func unregister() throws { status = .disabled }
    }

    static func selfCheck() -> Bool {
        let registry = SelfCheckRegistry()
        let controller = LaunchAtLoginController(registry: registry)
        guard !controller.state.isOn else { return false }
        controller.setEnabled(true)
        guard controller.state.isOn, controller.state.needsApproval else { return false }
        // Approving or removing the login item in System Settings shows up on the next refresh.
        registry.status = .enabled
        controller.refresh()
        guard controller.state == LaunchAtLoginState(status: .enabled) else { return false }
        registry.status = .disabled
        controller.refresh()
        guard !controller.state.isOn else { return false }
        registry.failRegistration = true
        controller.setEnabled(true)
        guard controller.state.errorDescription != nil else { return false }
        controller.refresh()
        return controller.state == LaunchAtLoginState(status: .disabled)
    }
}
