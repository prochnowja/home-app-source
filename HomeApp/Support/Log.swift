import Foundation
import os

/// Debug logging, off unless Settings' "Debug Logging" is on. It records what happened (a write
/// timed out, how many accessories a room has), never names, rooms or values from the home,
/// except `setupDebug`'s characteristic values.
enum Log {
    nonisolated static let enabledKey = "debugLogging"
    nonisolated private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "HomeApp", category: "home")

    nonisolated static func debug(_ message: @autoclosure () -> String) {
        guard UserDefaults.standard.bool(forKey: enabledKey) else { return }
        let text = message()
        logger.debug("\(text, privacy: .public)")
    }

    /// For the Setup role only, with Debug Logging on (17b - Purifier Speed Writes): what was
    /// written to a purifier and read back, as characteristic types and values with the time,
    /// never a home, room or accessory name.
    nonisolated static func setupDebug(_ message: @autoclosure () -> String) {
        guard AppRole.current == .setup else { return }
        debug(message())
    }
}

/// The time of a purifier write or read in the debug log, to the millisecond (17b).
nonisolated enum PurifierLog {
    static func time(_ date: Date = .now) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).time(includingFractionalSeconds: true))
    }
}
