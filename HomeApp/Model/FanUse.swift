import Foundation

// W3 - Fans Off When Empty: a room's fans, and the times each was left on in the empty room. Kept
// for the room on this device, so its row is worked out again from the automations each time (K16).

/// A fan the room's card shows, a wall switch shown as one included (K1). Not a purifier or a
/// humidifier; a fan's own light is one of the lights.
nonisolated struct SuggestionFan: Identifiable, Equatable, Sendable {
    /// Its first service.
    var id: String
    var name: String
    /// Its own services, which turning it off sets.
    var services: [String]
    /// Those and a wall switch's relay.
    var channelIDs: [String]
    /// For its usage.
    var subject: UsageSubject

    static func all(in room: RoomSnapshot, choices: RoomChoices) -> [SuggestionFan] {
        var seen: Set<String> = []
        return RoomArrangement.arrange(room, choices).air.compactMap { device in
            guard device.kind == .fan, let first = device.channels.first, seen.insert(first.id).inserted,
                  let subject = UsageSubject.make(device, in: room, choices: choices) else { return nil }
            return SuggestionFan(id: first.id, name: device.name, services: device.channels.map(\.id), channelIDs: subject.services, subject: subject)
        }
    }
}

/// What a run found for one fan.
nonisolated struct FanUse: Codable, Equatable, Sendable {
    /// Once it was already on when the room emptied, day or night: which count is worked out later,
    /// since a bedtime can change.
    struct Time: Codable, Equatable, Sendable {
        /// Seconds since midnight, by the home's clock.
        var second: Int
        /// 1 (Sunday) to 7.
        var weekday: Int
        var seconds: Int

        /// Seconds since 6 AM.
        var sinceDay: Int { (second - FanDay.start * 60 + 86_400) % 86_400 }
        /// The day it runs on, which a condition on days goes by.
        var minute: Int { second / 60 }
    }

    /// Seconds in the last 7 days.
    var recorded = 0
    var times: [Time] = []

    /// Whether it could ever lead to a row, whatever the room's night is.
    var mayMatter: Bool { isLongEnough && leftOn(before: 1440).isEnough }

    var isLongEnough: Bool { recorded >= SuggestionUse.leastRecorded }

    init(recorded: Int = 0, times: [Time] = []) {
        self.recorded = recorded
        self.times = times
    }

    init(_ use: SuggestionUse) {
        recorded = use.recorded
        times = use.stretches.filter { $0.began == .leftOn }.map { stretch in
            let parts = use.calendar.dateComponents([.hour, .minute, .second, .weekday], from: Date(timeIntervalSince1970: TimeInterval(stretch.range.lowerBound)))
            return Time(second: (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0), weekday: parts.weekday ?? 1, seconds: stretch.range.count)
        }
    }

    /// Those that began by day, before `end` in minutes after 6 AM, but for those `isCovered` takes
    /// care of. What's past `end` is night and doesn't count (K4, K20).
    func leftOn(before end: Int, except isCovered: (Time) -> Bool = { _ in false }) -> FanLeftOn {
        var left = FanLeftOn()
        for time in times where time.sinceDay < end * 60 && !isCovered(time) {
            let seconds = min(time.seconds, end * 60 - time.sinceDay)
            if seconds >= LeftOnBar.leastTime {
                left.starts.append(time.sinceDay / 60)
                left.seconds += seconds
            } else if time.seconds < LeftOnBar.leastTime {
                left.shorter.append(time.sinceDay / 60)
            }
        }
        return left
    }
}

/// The times a fan was left on that nothing takes care of.
nonisolated struct FanLeftOn: Equatable, Sendable {
    /// When each that counts began, in minutes after 6 AM.
    var starts: [Int] = []
    var seconds = 0
    /// The same for trips out of the room too short to count.
    var shorter: [Int] = []

    /// Often and long enough to suggest something (K5), as a light's has to be (F3b, R10).
    var isEnough: Bool { LeftOnBar.isMet(times: starts.count, seconds: seconds) }

    /// The full hours that take them in, in minutes after 6 AM (K10).
    var hours: Range<Int>? {
        guard let first = starts.min(), let last = starts.max() else { return nil }
        return (first / 60 * 60)..<((last / 60 + 1) * 60)
    }

    static func + (a: Self, b: Self) -> Self { .init(starts: a.starts + b.starts, seconds: a.seconds + b.seconds, shorter: a.shorter + b.shorter) }

    /// "4 times in the last week, 3 h in all".
    var text: String { String(localized: "\(UsageText.times(starts.count)) in the last week, \(UsageText.duration(seconds)) in all") }
}
