import Foundation
import ServiceManagement

public enum LoginItemState: Equatable, Sendable {
    case enabled
    case disabled
    case requiresApproval
    case unavailable(String)

    public var isToggleOn: Bool {
        switch self {
        case .enabled, .requiresApproval: return true
        case .disabled, .unavailable: return false
        }
    }

    public var statusDescription: String {
        switch self {
        case .enabled:
            return "Orbital will launch automatically at login."
        case .disabled:
            return "Off (Orbital starts only when you open it)."
        case .requiresApproval:
            return "Enabled, pending approval in System Settings → General → Login Items."
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Manages user-initiated Launch at Login via Apple's native SMAppService.mainApp API.
/// Never registers automatically at build, test, or initial startup.
@MainActor
public final class LoginItemService {
    public init() {}

    public func currentState() -> LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable("Install Orbital.app in Applications or sign it consistently to manage Launch at Login.")
        @unknown default:
            return .disabled
        }
    }

    /// Opens System Settings ▸ General ▸ Login Items so the user can approve Orbital.
    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func setEnabled(_ enabled: Bool) -> Result<LoginItemState, Error> {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(currentState())
        } catch {
            return .failure(error)
        }
    }
}
