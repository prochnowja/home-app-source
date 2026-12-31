import Foundation

// P4 - Suggest Changes: what one light did over the last 7
// days (S4), worked out from the usage blocks. Pure, so every number a card shows is tested. Time
// counts only while both the light and the room's occupancy were recorded; the rest is said as
// not recorded, never taken for off or for empty.

nonisolated struct SuggestionUse: Equatable, Codable, Sendable {
    /// Seconds, split at 6 AM and 10 PM.
    struct Split: Equatable, Codable, Sendable {
        var day = 0
        var night = 0
        var total: Int { day + night }

        /// From seconds for each hour of the day.
        init(_ hours: [Int] = []) {
            for (hour, seconds) in hours.enumerated() {
                if SuggestionNight.contains(hour: hour) { night += seconds } else { day += seconds }
            }
        }
    }

    /// One stretch the light was on in the empty room.
    struct Stretch: Equatable, Codable, Sendable {
        enum Began: Equatable, Codable, Sendable {
            /// Left on: the light was already on when the room emptied.
            case leftOn
            /// It came on while the room was empty.
            case turnedOn
            /// It was already so when recording began, or began again.
            case unknown
        }

        var range: Range<Int>
        var began: Began
    }

    /// Runs that take at least a day of recording (S3).
    static let leastRecorded = 24 * 3600
    /// On for less than this in the empty room, a room's run leaves the light out (S1a).
    static let leastEmpty = 15 * 60
    static let days = 7

    /// The 7 days, up to now or to when the recorder was last seen.
    var window: Range<Int>
    var recorded = 0
    var on = Split()
    var empty = Split()
    var stretches: [Stretch] = []
    /// Each time the room was seen to empty.
    var emptied: [Int] = []
    /// The brightness it was at the longest; nil for a light without one.
    var level: Int?
    /// Seconds on in the empty room for each hour of the day.
    var hours = [Int](repeating: 0, count: 24)
    /// The home's, for the clock times.
    var calendar: Calendar

    var missing: Int { window.count - recorded }
    var isLongEnough: Bool { recorded >= Self.leastRecorded }

    /// `devices`: the Mac's IDs for the light. Nil when no occupancy sensor was recorded in its room.
    static func make(_ devices: [String], history: UsageHistory, now: Date, lastSeen: Date?, calendar: Calendar) -> SuggestionUse? {
        var rooms = UsageHistory.RoomUse()
        return make(devices, history: history, &rooms, now: now, lastSeen: lastSeen, calendar: calendar)
    }

    /// The same for several lights, with each room's occupancy worked out once.
    static func make(_ devices: [String], history: UsageHistory, _ rooms: inout UsageHistory.RoomUse, now: Date, lastSeen: Date?, calendar: Calendar) -> SuggestionUse? {
        var found: UsageHistory.Occupancy?
        for device in devices where found == nil { found = history.occupancy(around: device, &rooms) }
        guard let room = found,
              let first = UsageDate.last(days, endingWith: now, calendar: calendar).first else { return nil }
        let start = first.range.lowerBound
        let end = max(start, Int(min(now, lastSeen ?? now).timeIntervalSince1970))
        let window = start..<end
        let light = history.activity(.on, of: devices)
        let known = UsageRanges.intersection(light.recorded, UsageRanges.union(room.empty + room.occupied))
        let on = UsageRanges.intersection(light.runs.map { $0.start..<$0.end }, known)
        let emptyOn = UsageRanges.intersection(on, room.empty)
        // The room emptied where an empty stretch follows one in use, with nothing missing between.
        let ends = Set(room.occupied.map(\.upperBound))
        let emptied = Set(room.empty.map(\.lowerBound).filter(ends.contains))

        var use = SuggestionUse(window: window, calendar: calendar)
        use.recorded = UsageRanges.seconds(UsageRanges.intersection(known, [window]))
        use.on = Split(byHour(UsageRanges.intersection(on, [window]), calendar))
        use.hours = byHour(UsageRanges.intersection(emptyOn, [window]), calendar)
        use.empty = Split(use.hours)
        use.emptied = emptied.filter(window.contains).sorted()
        use.stretches = emptyOn.compactMap { stretch in
            let range = stretch.clamped(to: window)
            guard !range.isEmpty else { return nil }
            let run = light.runs.first { $0.start <= stretch.lowerBound && stretch.lowerBound < $0.end }
            let began: Stretch.Began = if range.lowerBound != stretch.lowerBound {
                .unknown
            } else if let run, run.start < stretch.lowerBound, emptied.contains(stretch.lowerBound) {
                .leftOn
            } else if let run, run.start == stretch.lowerBound, run.changed {
                .turnedOn
            } else {
                .unknown
            }
            return Stretch(range: range, began: began)
        }
        use.level = history.levels(of: devices, during: .on).isEmpty ? nil
            : UsageHistory.seconds(at: history.levels(of: devices, during: .on), in: window).first?.level
        return use
    }

    /// Seconds for each hour the clock showed: a day has 23 or 25 of them when the clocks change.
    static func byHour(_ ranges: [Range<Int>], _ calendar: Calendar) -> [Int] {
        // Every time zone is a whole number of quarter hours from UTC, so none has an hour begin
        // inside one.
        let quarter = 900
        var hours = [Int](repeating: 0, count: 24)
        for range in ranges {
            var at = range.lowerBound
            while at < range.upperBound {
                let next = min(range.upperBound, (at / quarter + 1) * quarter)
                hours[calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(at)))] += next - at
                at = next
            }
        }
        return hours
    }

    /// The minute of the day the clock showed.
    func minute(_ second: Int) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(second)))
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    func weekday(_ second: Int) -> Int { calendar.component(.weekday, from: Date(timeIntervalSince1970: TimeInterval(second))) }
}

/// 10 PM to 6 AM, when an empty room can mean someone asleep.
nonisolated enum SuggestionNight {
    static let from = TimeOfDay(hour: 22, minute: 0), to = TimeOfDay(hour: 6, minute: 0)
    static let minutes = AutomationChecks.minutes(from, to)

    static func contains(hour: Int) -> Bool { minutes.contains(hour * 60) }
}
