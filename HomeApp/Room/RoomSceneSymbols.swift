import SwiftUI

extension RoomScene {
    /// A scene without an icon or a HomeKit kind, and scenes in general. Sparkles are kept for
    /// Apple Intelligence and its suggestions.
    nonisolated static let defaultSymbol = "house.fill"

    /// Its kind's symbol, or the vacuum's for a pinned scene marked "Use Vacuum Symbol" (C3;
    /// HomeKit has no robot vacuum category, and names aren't read).
    func systemImage(isVacuum: Bool) -> String {
        if isVacuum { return "robotic.vacuum.fill" }
        return switch kind {
        case .wakeUp: "sun.horizon.fill"
        case .sleep: "bed.double.fill"
        case .leave: "figure.walk.departure"
        case .arrive: "figure.walk.arrival"
        case .other: Self.defaultSymbol
        }
    }
}
