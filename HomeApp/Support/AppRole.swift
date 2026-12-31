import Foundation

/// Who is using the app: Setup, Everyday, Kid. Choosing a role per family
/// member comes later; until then the role is always Setup. In Debug,
/// `-role everyday` or `-role kid` shows what the others would see.
nonisolated enum AppRole: String, Sendable {
    case setup, everyday, kid

    static var current: AppRole {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "role"), let role = AppRole(rawValue: raw) { return role }
        #endif
        return .setup
    }
}

/// The automation builder's model (12b: "private cloud is much better"):
/// Private Cloud Compute by default, falling back to on device when it can't answer. The Setup
/// role can turn Private Cloud off in Settings to compare with on device; the others can't.
enum AutomationSettings {
    static let privateCloudKey = "automationBuilderUsesPrivateCloud"

    static func usesPrivateCloud(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: privateCloudKey) as? Bool ?? true
    }

    static func choice(role: AppRole = .current, defaults: UserDefaults = .standard) -> AutomationModelChoice {
        role != .setup || usesPrivateCloud(defaults) ? .privateCloud : .onDevice
    }
}

/// Home Usage (P3d) is for the Setup role only, like each device's Usage.
enum HomeUsageAccess {
    static func isShown(role: AppRole = .current) -> Bool { role == .setup }
}

/// Apple TVs and HomePods from the Mac mini's media bridge (item 6, 13). Family builds only
/// (Debug): Release builds, such as one for the App Store, leave the client out. Off until
/// someone turns on "Media from Mac" in Settings, which only the Setup role sees; a device
/// that has it on keeps it whatever its role, and turning it off keeps the setup code.
enum MediaBridgeAccess {
    static let enabledKey = "mediaFromMacEnabled"
    /// Each Apple TV's room by the bridge's id, kept on this device so it's known before the Mac answers, or
    /// while it's away (F3l, O1).
    static let televisionsKey = "mediaFromMacTelevisions"

    static func televisions(_ defaults: UserDefaults = .standard) -> [String: String] { defaults.dictionary(forKey: televisionsKey) as? [String: String] ?? [:] }

    static func keep(televisions: [String: String], _ defaults: UserDefaults = .standard) { defaults.set(televisions, forKey: televisionsKey) }

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }

    static func showsSwitch(role: AppRole = .current) -> Bool {
        role == .setup
    }
}
