import Foundation

/// UserDefaults keys an earlier build wrote and nothing reads any more, removed on launch so no
/// stale data stays behind. Removing a key that isn't there does nothing.
nonisolated enum StaleDefaults {
    static let keys = [
        // The automation marker's record of this app's writes (item 2), dropped in 2b (C1).
        "lastWrites",
        // The builder's old Private Cloud switch, off by default (12); Private Cloud is the default since 12b.
        "automationBuilderPrivateCloud",
    ]

    static func remove(from defaults: UserDefaults) {
        for key in keys { defaults.removeObject(forKey: key) }
    }
}
