import Foundation
import ServiceManagement

/// "Open Låda at login", as `SMAppService.mainApp` reports it.
public enum LoginItemState: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    /// Not running from an app bundle (`swift run`), so there is nothing to register.
    case unavailable
    /// In an app bundle, but macOS can't find it as a login item (e.g. run from a disk image or
    /// a translocated download).
    case notFound

    public init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        case .notRegistered: self = .notRegistered
        case .notFound: self = .notFound
        @unknown default: self = .notRegistered
        }
    }

    /// Whether the toggle shows on: registered, even if macOS still waits for approval.
    public var isOn: Bool { self == .enabled || self == .requiresApproval }

    public var message: String? {
        switch self {
        case .enabled, .notRegistered: return nil
        case .requiresApproval: return "Approve in System Settings › Login Items"
        case .unavailable: return "Only available when Låda runs as an app (not from `swift run`)."
        case .notFound: return "macOS can't find Låda as a login item. Move Låda to Applications, open it from there and try again."
        }
    }
}

public enum LoginItem {
    public static var state: LoginItemState {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unavailable }
        return LoginItemState(SMAppService.mainApp.status)
    }

    /// Registers or unregisters Låda, then returns the state macOS reports afterwards.
    @discardableResult
    public static func set(_ enabled: Bool) throws -> LoginItemState {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unavailable }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        return state
    }

    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
