import Foundation

// P4 - Suggest Changes: why a light was on in the empty room, worked out by code and said first
// (R4), to the model and on the page when no change passed the checks (R12).

nonisolated struct SuggestionCause: Equatable, Codable, Sendable {
    /// Times the light was left on when the room emptied that no automation was there for.
    struct Missed: Equatable, Codable, Sendable {
        var count: Int
        var seconds: Int
        /// The earliest and latest of them, in minutes since midnight.
        var first: Int
        var last: Int
    }

    /// Those in use that turn it off when the room empties.
    var offs: [SuggestionFacts.Automation] = []
    /// By name: those that would, but are off.
    var idleOffs: [String] = []
    /// By name: those that turn it off, but whose start couldn't be read.
    var unreadOffs: [String] = []
    /// By name: what turns it on now, by what starts it.
    var onWhenHere: [String] = []
    var onByButton: [String] = []
    var onOtherwise: [String] = []
    /// Outside the hours of all of `offs`, or any time when there are none. Those that began
    /// overnight are apart: someone may have been asleep.
    var day: Missed?
    var night: Missed?
    /// False when their hours follow the sun, which can't be worked out from the clock.
    var isCounted = true

    /// There's something to say even when no change passed the checks.
    var isFound: Bool { day != nil || night != nil }
    /// Anything in use that turns the light on now, a button included.
    var turnsOn: [String] { onWhenHere + onByButton + onOtherwise }

    init() {}

    init(_ facts: SuggestionFacts) {
        let sensors = facts.roomSensorIDs
        for automation in facts.automations {
            guard let on = facts.step(automation.draft.steps)?.turnsOn else { continue }
            if on {
                guard automation.isInUse else { continue }
                if automation.isReadable, automation.starts.contains(where: { $0.isSomeoneHere(sensors) }) {
                    onWhenHere.append(automation.name)
                } else if automation.isReadable, automation.starts.contains(where: \.isButton) {
                    onByButton.append(automation.name)
                } else {
                    onOtherwise.append(automation.name)
                }
            } else if !automation.isReadable {
                if automation.isInUse { unreadOffs.append(automation.name) }
            } else if automation.starts.contains(where: { $0.isEmpty(sensors) }) {
                if automation.isInUse { offs.append(automation) } else { idleOffs.append(automation.name) }
            }
        }
        isCounted = !offs.contains(where: \.followsSun)
        guard isCounted else { return }
        let covered = offs.reduce(into: Set<Int>()) { $0.formUnion(SuggestionHours.minutes($1.draft.conditions)) }
        let missed = facts.missed(outside: covered)
        func sum(_ stretches: [SuggestionUse.Stretch]) -> Missed? {
            let starts = stretches.map { facts.use.minute($0.range.lowerBound) }
            guard let first = starts.min(), let last = starts.max() else { return nil }
            return Missed(count: stretches.count, seconds: stretches.reduce(0) { $0 + $1.range.count }, first: first, last: last)
        }
        func isNight(_ stretch: SuggestionUse.Stretch) -> Bool { SuggestionNight.minutes.contains(facts.use.minute(stretch.range.lowerBound)) }
        day = sum(missed.filter { !isNight($0) })
        night = sum(missed.filter(isNight))
    }

    // MARK: For the model

    func lines(for facts: SuggestionFacts) -> [String] {
        let light = facts.light.name, total = UsageText.duration(facts.use.empty.total)
        func names(_ names: [String]) -> String { names.map { "\"\($0)\"" }.joined(separator: ", ") }
        func clock(_ minute: Int) -> String { TimeOfDay(hour: minute / 60, minute: minute % 60).fixed }
        var lines: [String] = []
        if offs.isEmpty {
            lines.append("Nothing this app can read turns \(light) off when the room empties.")
        }
        for off in offs {
            let hours = off.hours.map { "from \($0.from.fixed) to \($0.to.fixed)" } ?? "at any hour"
            let others = off.draft.conditions.contains { !$0.isHours && !$0.isBreak } || !off.limits.isEmpty
            lines.append("\"\(off.name)\" turns \(light) off when the room empties, \(hours)\(others ? ", and only when its other conditions hold" : "").")
        }
        if !idleOffs.isEmpty { lines.append("Turned off, so not doing that now: \(names(idleOffs)).") }
        if !unreadOffs.isEmpty { lines.append("Also turning it off, but what starts them couldn't be read: \(names(unreadOffs)).") }
        if !isCounted {
            lines.append("Those hours follow the sun, so how often it was left on outside them isn't known.")
        } else if let day {
            let time = "\(UsageText.duration(day.seconds)) of its \(total) on in the empty room"
            let span = day.count == 1 ? "at \(clock(day.first))" : "the earliest from \(clock(day.first)), the latest from \(clock(day.last))"
            lines.append("By day it was left on \(UsageText.times(day.count))\(offs.isEmpty ? "" : " outside those hours") when the room emptied, \(time): \(span).")
        } else {
            lines.append("By day it was never left on\(offs.isEmpty ? "" : " outside those hours") when the room emptied.")
        }
        if let night {
            lines.append("Overnight, 22:00 to 06:00, it was left on \(UsageText.times(night.count))\(offs.isEmpty ? "" : " outside those hours"), "
                + "\(UsageText.duration(night.seconds)) in all. That's uncertain: someone may be asleep there.")
        }
        lines.append(onWhenHere.isEmpty ? "Nothing this app can read turns it on when someone comes in." : "Turning it on when someone comes in: \(names(onWhenHere)).")
        lines.append(onByButton.isEmpty ? "No button this app can read turns it on." : "Turning it on by a button: \(names(onByButton)).")
        if !onOtherwise.isEmpty { lines.append("Turning it on in another way: \(names(onOtherwise)).") }
        return lines
    }

    // MARK: For the page

    func text(_ light: String) -> String {
        func clock(_ minute: Int) -> String { SuggestionText.time(TimeOfDay(hour: minute / 60, minute: minute % 60)) }
        var parts: [String] = []
        if offs.isEmpty {
            parts.append(String(localized: "Nothing this app can read turns \(light) off when the room empties."))
            if let day {
                parts.append(String(localized: "It was left on \(UsageText.times(day.count)) by day, \(UsageText.duration(day.seconds)) in all."))
            }
        } else {
            let names = SuggestionText.list(offs.map(\.name))
            parts.append(offs.count == 1 ? String(localized: "\(names) turns \(light) off when the room empties, but only in its hours.")
                : String(localized: "\(names) turn \(light) off when the room empties, but only in their hours."))
            if let day {
                parts.append(day.count == 1 ? String(localized: "It was left on once outside them, from \(clock(day.first)), for \(UsageText.duration(day.seconds)).")
                    : String(localized: "It was left on \(UsageText.times(day.count)) outside them, \(UsageText.duration(day.seconds)) in all, starting between \(clock(day.first)) and \(clock(day.last))."))
            }
        }
        if let night {
            parts.append(String(localized: "Between \(SuggestionText.nightHours) it was left on \(UsageText.times(night.count)), \(UsageText.duration(night.seconds)) in all, but someone may have been asleep there."))
        }
        return parts.joined(separator: " ")
    }
}

nonisolated extension SuggestionFacts {
    /// The times it was left on when the room emptied at none of these minutes of the day. One
    /// that came on in the empty room isn't there: nothing that runs as the room empties would
    /// have caught it.
    func missed(outside minutes: Set<Int>) -> [SuggestionUse.Stretch] {
        use.stretches.filter { $0.began == .leftOn && $0.range.count >= Self.leastStretch && !minutes.contains(use.minute($0.range.lowerBound)) }
    }
}

nonisolated extension SuggestionFacts {
    /// The trips it was left on for that no automation takes care of (F3b, R13).
    var leftOnUncovered: LeftOnTrips {
        LeftOnTrips(missed(outside: []).filter { !isCovered($0) }.map(\.range))
    }
}

nonisolated extension SuggestionFacts.Automation {
    var followsSun: Bool { draft.conditions.contains { if case .dark = $0 { true } else { false } } }
}

nonisolated extension AutomationDraft.Start {
    /// By this room's own sensors: someone in the hall isn't someone here.
    func isSomeoneHere(_ sensors: Set<String>) -> Bool { if case .presence(let id, true, _) = self { sensors.contains(id) } else { false } }
    func isEmpty(_ sensors: Set<String>) -> Bool { if case .presence(let id, false, _) = self { sensors.contains(id) } else { false } }
    var isButton: Bool { if case .button = self { true } else { false } }
    /// It starts whether or not someone's in the room.
    func ignoresPeople(_ sensors: Set<String>) -> Bool {
        switch self {
        case .time, .sun, .reading, .power, .lastPersonLeaves, .unknown: true
        case .presence(let id, _, _): !sensors.contains(id)
        case .button: false
        }
    }
}
