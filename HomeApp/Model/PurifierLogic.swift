import Foundation

// 17 - Air Purifier Popover (option A, the light row in teal, keeping the
// sticky 10% stops). A purifier's extra state in plain values,
// and the rules for its popover and its automation step, so they're tested without HomeKit.

/// `TargetAirPurifierState`: 0 manual, 1 auto.
nonisolated enum PurifierMode: Int, Equatable, Codable, Sendable, CaseIterable {
    case manual = 0, auto = 1
}

/// What a purifier reports besides power and speed. Each part is nil when the purifier doesn't
/// have the characteristic, so its row isn't shown.
nonisolated struct PurifierState: Equatable, Sendable {
    /// `CurrentAirPurifierState`: 0 inactive, 1 idle, 2 purifying.
    enum Activity: Int, Equatable, Sendable {
        case inactive = 0, idle = 1, purifying = 2
    }

    /// `TargetAirPurifierState`.
    var mode: PurifierMode?
    /// `CurrentAirPurifierState`.
    var activity: Activity?
    /// The purifier's Air Quality Sensor: `AirQuality`, 0 (unknown) to 5 (poor).
    var airQuality: Int?
    /// `PM2_5Density`, µg/m³.
    var pm25: Double?
    /// `FilterLifeLevel`, 0–100% left.
    var filterLife: Int?
    /// `FilterChangeIndication`: true when the filter needs changing.
    var filterChange: Bool?
    /// It has a writable `FilterResetChangeIndication`.
    var canResetFilter = false
    /// `LockPhysicalControls`: true while the buttons on the purifier are locked.
    var childLock: Bool?

    var hasFilter: Bool { filterLife != nil || filterChange != nil }
}

/// Speed on the light row (A2): the purifier's own step when it has one coarser than 1% (a
/// 3-speed purifier's 33, 67, 100), otherwise the light row's sticky 10% stops, so the stops
/// never fight the device's step.
nonisolated enum PurifierSpeed {
    /// A step in percent of the range; nil or 1% (or finer) means free speeds.
    static func usesDeviceStep(_ step: Double?) -> Bool {
        guard let step, step.isFinite else { return false }
        return step > 1.0001 && step <= 100
    }

    /// A raw drag position (0…100) as a speed: the nearest of the purifier's steps (never below
    /// its first, since 0 is off), else `LightLevels.snap`.
    static func snap(_ raw: Double, step: Double?) -> Int {
        guard usesDeviceStep(step), let step else { return LightLevels.snap(raw) }
        let clamped = min(max(raw, 0), 100)
        let count = max(1, (clamped / step).rounded())
        let highest = (100 / step + 0.0001).rounded(.down)
        let value = min(count, highest) * step
        return min(100, max(1, Int(value.rounded())))
    }

    /// Whether a speed sits on a stop, for the drag's haptic: every one of the purifier's steps,
    /// else every 10%.
    static func isStop(_ level: Int, step: Double?) -> Bool {
        usesDeviceStep(step) ? true : LightLevels.isStop(level)
    }

    /// VoiceOver's increment and decrement: one of the purifier's steps, else to the next 10%.
    static func adjusted(_ level: Int, up: Bool, step: Double?) -> Int {
        guard usesDeviceStep(step), let step else {
            return up ? min(100, (level / 10 + 1) * 10) : max(1, level % 10 == 0 ? level - 10 : level / 10 * 10)
        }
        return snap(Double(level) + (up ? step : -step), step: step)
    }

    /// The step, in percent of the range, from a characteristic's metadata; nil without one.
    static func percentStep(step: Double?, minimum: Double?, maximum: Double?) -> Double? {
        guard let step, step > 0 else { return nil }
        let low = minimum ?? 0, high = maximum ?? 100
        guard high > low else { return nil }
        return step / (high - low) * 100
    }
}

/// The purifier's popover (A1–A4) as rules: its status line, its writes, and which rows show.
nonisolated enum PurifierLogic {
    /// The header's status: "Auto · Purifying", "Auto · Idle", "On · 40%", "Off".
    static func status(isOn: Bool, reachable: Bool, level: Int?, state: PurifierState?) -> String {
        guard reachable else { return String(localized: "No Response") }
        guard isOn else { return String(localized: "Off") }
        if state?.mode == .auto {
            switch state?.activity {
            case .purifying: return String(localized: "Auto · Purifying")
            case .idle: return String(localized: "Auto · Idle")
            case .inactive, nil: return String(localized: "Auto")
            }
        }
        if let level { return String(localized: "On · \(level)%") }
        return String(localized: "On")
    }

    /// A speed set on the row: on, at that speed, and Manual first when it was in
    /// Auto, since a purifier ignores a speed in Auto. "On"
    /// writes `Active` only when it's off (`writeOrder`, 17b).
    static func speedWrite(channelID: String, level: Int, mode: PurifierMode?) -> ChannelWrite {
        ChannelWrite(channelID: channelID, on: true, level: level, purifierMode: mode == .auto ? .manual : nil)
    }

    /// One value a purifier write sets, in plain terms, so the order is tested without HomeKit (17b).
    enum Field: Equatable, Sendable {
        /// `Active`.
        case active(Bool)
        /// `TargetAirPurifierState`.
        case mode(PurifierMode)
        /// `LockPhysicalControls`.
        case childLock(Bool)
        /// `FilterResetChangeIndication`.
        case resetFilter
        /// `RotationSpeed`, 0–100 before it's fitted to the characteristic.
        case speed(Int)
    }

    /// The values a write sets on a purifier, in the order they go, each awaited before the next
    /// (17b - Purifier Speed Writes). `isActive` is the purifier's `Active` as last read, nil when
    /// unknown. A Matter purifier (such as an AiDot) takes `Active` = 1 as "fan on, high", so `Active`
    /// never goes after the speed: when it's already on only the speed is written (Manual first
    /// if it was in Auto), as Apple Home does; when it's off (or unknown) `Active` goes first.
    static func writeOrder(_ write: ChannelWrite, isActive: Bool?) -> [Field] {
        var fields: [Field] = []
        if write.on == true, isActive != true { fields.append(.active(true)) }
        if let mode = write.purifierMode { fields.append(.mode(mode)) }
        if let lock = write.childLock { fields.append(.childLock(lock)) }
        if write.resetFilter { fields.append(.resetFilter) }
        if let level = write.level, write.on != false { fields.append(.speed(level)) }
        if write.on == false { fields.append(.active(false)) }
        return fields
    }

    /// Auto / Manual (A3): only the mode.
    static func modeWrite(channelID: String, mode: PurifierMode) -> ChannelWrite {
        ChannelWrite(channelID: channelID, purifierMode: mode)
    }

    /// The rows the room popover shows under the speed row (A3, A4), in order.
    enum Row: Equatable, Sendable {
        case mode, airQuality, filter, resetFilter, childLock, changeIcon
    }

    /// Only what the purifier has; Reset Filter and Child Lock for the Setup role only. Auto /
    /// Manual shows only while it's on.
    static func rows(_ state: PurifierState?, isOn: Bool, role: AppRole) -> [Row] {
        var rows: [Row] = []
        if isOn, state?.mode != nil { rows.append(.mode) }
        if state?.airQuality != nil || state?.pm25 != nil { rows.append(.airQuality) }
        if state?.hasFilter == true {
            rows.append(.filter)
            if role == .setup, state?.canResetFilter == true { rows.append(.resetFilter) }
        }
        if role == .setup, state?.childLock != nil { rows.append(.childLock) }
        rows.append(.changeIcon)
        return rows
    }

    /// The Filter row's value: "Change Filter" when the purifier says so, else "72% left".
    static func filterText(_ state: PurifierState) -> String? {
        if state.filterChange == true { return String(localized: "Change Filter") }
        return state.filterLife.map { String(localized: "\($0)% left") }
    }

    /// HomeKit's air quality as a word (`HMCharacteristicValueAirQuality`).
    static func airQualityName(_ value: Int) -> String? {
        switch value {
        case 1: String(localized: "Excellent")
        case 2: String(localized: "Good")
        case 3: String(localized: "Fair")
        case 4: String(localized: "Inferior")
        case 5: String(localized: "Poor")
        default: nil
        }
    }
}
