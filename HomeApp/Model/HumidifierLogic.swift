import Foundation

// 22 - Humidifier Popover (option A, the target bar).
// A humidifier's extra state in plain values, and the rules for its popover, its toggles and its
// automation step, so they're tested without HomeKit. Modeled on the purifier's (17) and fan's (18).

/// What a humidifier reports besides power and mist. Each part is nil when the humidifier doesn't
/// have the characteristic, so its control isn't shown.
nonisolated struct HumidifierState: Equatable, Codable, Sendable {
    /// `CurrentHumidifierDehumidifierState`: 0 inactive, 1 idle, 2 humidifying, 3 dehumidifying.
    enum Activity: Int, Equatable, Codable, Sendable {
        case inactive = 0, idle = 1, humidifying = 2, dehumidifying = 3
    }

    /// `RelativeHumidityHumidifierThreshold`, in percent; nil without one.
    var target: Int?
    /// The threshold's metadata range (some report none, so it's read live; 0–100 without).
    var targetRange: ClosedRange<Int> = 0...100
    /// The threshold's metadata step in percent; 1 without one.
    var targetStep: Int = 1
    /// `CurrentRelativeHumidity` on the humidifier's own service, in percent.
    var current: Int?
    /// That characteristic's UUID, so an automation can start on it or check it (A7).
    var currentID: String?
    /// `CurrentHumidifierDehumidifierState`.
    var activity: Activity?
    /// `LockPhysicalControls`.
    var childLock: Bool?
    /// `Mute` (the Sleekpoint's beeps).
    var mute: Bool?
}

/// The humidifier's popover (A1–A4) and its step (A6) as rules.
nonisolated enum HumidifierLogic {
    /// The target bar's stops (A2): every 5%.
    static let stop = 5

    /// A raw position on the bar (0…100) as a target: the nearest 5% stop (or the device's own
    /// step when it's coarser), inside the device's range and never below one stop (22b: a drag
    /// to the far left doesn't set 0%).
    static func snapTarget(_ raw: Double, range: ClosedRange<Int> = 0...100, step: Int = 1) -> Int {
        let unit = Double(max(stop, step))
        let clamped = min(max(raw.isFinite ? raw : 0, 0), 100)
        let snapped = Int((clamped / unit).rounded() * unit)
        return clampTarget(snapped, range: range, step: step)
    }

    /// The lowest target the bar sets: the device's minimum, and at least one stop (22b).
    static func clampTarget(_ target: Int, range: ClosedRange<Int>, step: Int) -> Int {
        let low = min(max(range.lowerBound, max(stop, step)), range.upperBound)
        return min(max(target, low), range.upperBound)
    }

    /// VoiceOver's increment and decrement: one stop up or down, inside the range.
    static func adjustedTarget(_ target: Int, up: Bool, range: ClosedRange<Int> = 0...100, step: Int = 1) -> Int {
        let unit = max(stop, step)
        // From between two stops, to the next stop that way.
        let base = up ? (target / unit + 1) * unit : (target % unit == 0 ? target - unit : target / unit * unit)
        return clampTarget(base, range: range, step: step)
    }

    /// A target as text (A2): 100% reads "Continuous", the rest their percent.
    static func targetText(_ target: Int) -> String {
        target >= 100 ? String(localized: "Continuous") : "\(target)%"
    }

    /// The header's status: "Humidifying · 47% → 50%", "Idle · 52% → 50%", "Off · Now 47%", or
    /// "No Response".
    static func status(isOn: Bool, reachable: Bool, state: HumidifierState?, target: Int? = nil) -> String {
        guard reachable else { return String(localized: "No Response") }
        let current = state?.current
        guard isOn else {
            return current.map { String(localized: "Off · Now \($0)%") } ?? String(localized: "Off")
        }
        let activity: String = switch state?.activity {
        case .humidifying: String(localized: "Humidifying")
        case .idle: String(localized: "Idle")
        case .dehumidifying: String(localized: "Dehumidifying")
        case .inactive, nil: String(localized: "On")
        }
        guard let goal = target ?? state?.target else {
            return current.map { "\(activity) · \($0)%" } ?? activity
        }
        if let current { return "\(activity) · \(current)% → \(targetText(goal))" }
        return "\(activity) · " + String(localized: "Target \(targetText(goal))")
    }

    /// The toggles a humidifier's row shows (A3): Child Lock only in the room and only for the
    /// Setup role; Mute where it has one. Never a fan's toggles.
    static func toggles(_ state: HumidifierState?, role: AppRole, inRoom: Bool) -> [FanToggle] {
        var toggles: [FanToggle] = []
        if inRoom, role == .setup, state?.childLock != nil { toggles.append(.childLock) }
        if state?.mute != nil { toggles.append(.mute) }
        return toggles
    }

    /// Whether the Mist row shows (A3): a humidifier with a speed, while it's on.
    static func showsMist(level: Int?, isOn: Bool) -> Bool { isOn && level != nil }

    /// The temperature and humidity chips (A3): the room's readings from the humidifier's own
    /// sensors (the Sleekpoint's), never another sensor's; empty without them.
    static func chips(_ readings: [SensorReading], accessoryID: String) -> [SensorReading] {
        let own = readings.filter { $0.accessoryID == accessoryID && $0.value != nil && $0.accessoryReachable }
        return [SensorReading.Kind.temperature, .humidity].compactMap { kind in own.first { $0.kind == kind } }
    }

    /// The target set on the bar: that target, and on when it was off.
    static func targetWrite(channelID: String, target: Int, isOn: Bool) -> ChannelWrite {
        ChannelWrite(channelID: channelID, on: isOn ? nil : true, level: nil, target: target)
    }

    /// One toggle's write: `LockPhysicalControls` or `Mute` alone.
    static func toggleWrite(channelID: String, _ toggle: FanToggle, _ on: Bool) -> ChannelWrite? {
        switch toggle {
        case .childLock: ChannelWrite(channelID: channelID, childLock: on)
        case .mute: ChannelWrite(channelID: channelID, mute: on)
        case .oscillate, .direction, .light: nil
        }
    }

    /// One value a humidifier write sets, in plain terms, so the order is tested without HomeKit.
    enum Field: Equatable, Sendable {
        /// `Active`.
        case active(Bool)
        /// `LockPhysicalControls`.
        case childLock(Bool)
        /// `Mute`.
        case mute(Bool)
        /// `RelativeHumidityHumidifierThreshold`, in percent.
        case target(Int)
        /// `RotationSpeed` (Mist), 0–100 before it's fitted to the characteristic.
        case speed(Int)
    }

    /// The values a write sets on a humidifier, in order, each awaited before the next (as 17b):
    /// when it's on, only what changed (no extra `Active` with a target); when it's off (or
    /// unknown), `Active` first, so the target lands on a running humidifier.
    static func writeOrder(_ write: ChannelWrite, isActive: Bool?) -> [Field] {
        var fields: [Field] = []
        if write.on == true, isActive != true { fields.append(.active(true)) }
        if let lock = write.childLock { fields.append(.childLock(lock)) }
        if let mute = write.mute { fields.append(.mute(mute)) }
        if let target = write.target, write.on != false { fields.append(.target(target)) }
        if let level = write.level, write.on != false { fields.append(.speed(level)) }
        if write.on == false { fields.append(.active(false)) }
        return fields
    }

    /// A target fitted to the characteristic's range and step, as written.
    static func fittedTarget(_ target: Int, range: ClosedRange<Int>, step: Int) -> Int {
        let unit = max(step, 1)
        let low = range.lowerBound
        let stepped = low + Int((Double(target - low) / Double(unit)).rounded()) * unit
        return min(max(stepped, low), range.upperBound)
    }
}
