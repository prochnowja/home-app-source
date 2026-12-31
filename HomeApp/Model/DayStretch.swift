import Foundation

// F3.29 - Timeline Tweaks: which of a room's Occupied and Vacant automations have hours, and where on the
// day's line those start and end (T1 to T4). Pure, like the rest of `BedroomDay`.

/// A time an Occupied or Vacant automation can run without a gap, where that isn't any hour.
nonisolated struct DayStretch: Hashable, Sendable {
    var isOccupied: Bool
    var from: TimeOfDay
    var to: TimeOfDay
    /// It goes on through the night to where the next day starts, which has a stretch of its own.
    var isOvernight = false

    /// How long it is, in minutes.
    var length: Int { (to.minutes - from.minutes + 1440) % 1440 }
    /// "Until 12:30 PM".
    var text: String { isOvernight ? String(localized: "Overnight") : String(localized: "Until \(SuggestionText.time(to))") }

    /// Every minute these conditions let it run, with the breaks out.
    static func minutes(_ conditions: [AutomationDraft.Condition]) -> Set<Int> {
        conditions.reduce(SuggestionHours.minutes(conditions)) { left, condition in
            if case .outside(let from, let to) = condition { left.subtracting(AutomationChecks.minutes(from, to)) } else { left }
        }
    }

    /// The stretches of one with hours or a break, also where they're the room's whole day or more; none for one
    /// that runs at any hour. Hours that leave nothing have none either: it has to be somewhere, and its bullets
    /// say them. `day`: the room's, for where a night ends.
    static func of(_ conditions: [AutomationDraft.Condition], isOccupied: Bool, in day: SuggestionHours) -> [DayStretch] {
        let runs = minutes(conditions), night = day.isValid ? SuggestionHours.allDay.subtracting(day.minutes) : []
        return SuggestionHours.stretches(runs).flatMap { hours -> [DayStretch] in
            let one = DayStretch(isOccupied: isOccupied, from: hours.from, to: hours.to), minutes = hours.minutes
            // Through the night it's the end of one day and the start of the next. One that starts during the
            // night, such as a little before wake-up, is all of that next day's.
            guard !night.isEmpty, night.isSubset(of: minutes), hours.from != day.from, minutes.contains(day.from.minutes),
                  (day.from.minutes - hours.from.minutes + 1440) % 1440 >= night.count else { return [one] }
            return [DayStretch(isOccupied: isOccupied, from: hours.from, to: day.from, isOvernight: true), DayStretch(isOccupied: isOccupied, from: day.from, to: hours.to)]
        }
    }
}

nonisolated extension BedroomDay {
    /// All Day before the day's line, or after it. The one place that says which.
    static let isAllDayFirst = true

    /// All Day, or the day's own line, in the order they're shown. What other devices start is under a header
    /// of its own, after the scenes (T16).
    enum Section: Hashable, Sendable {
        case allDay, line, devices

        static func order(isAllDayFirst: Bool = BedroomDay.isAllDayFirst) -> [Section] { isAllDayFirst ? [.allDay, .line] : [.line, .allDay] }
    }

    func stops(in section: Section) -> [Stop] { stops.filter { $0.section == section } }

    /// Without the empty All Day cards whose automations are on the line (T3). `kept`: those with something else
    /// in them, such as a dashed row.
    func leavingOutEmpty(except kept: Set<Part>) -> BedroomDay {
        let isOccupied = Set(stops.compactMap { if case .stretch(let stretch) = $0.part { stretch.isOccupied } else { nil } })
        var day = self
        day.stops.removeAll { stop in
            guard stop.automations.isEmpty, !kept.contains(stop.part) else { return false }
            return stop.part == .someoneHere && isOccupied.contains(true) || stop.part == .empty && isOccupied.contains(false)
        }
        return day
    }

    /// How often one is on the timeline: once, or for each of its stretches.
    func count(of id: String) -> Int { stops.count { $0.automations.contains { $0.id == id } } }

    // MARK: Along the line

    /// Where a stop goes: by the clock before noon, and after it by the day that ends at 6 AM, so a bedtime past
    /// midnight is still last. At the same minute, wake-up goes first and bedtime last, but for what starts then.
    private func place(_ stop: Stop) -> (half: Int, minutes: Int, rank: Int) {
        let minutes = stop.time?.minutes ?? 0, end = bedtime?.time ?? ends?.last.time
        let rank = switch stop.part {
        case .goodMorning, .firstOccupied: 0
        case .pause: 1
        case .sun: 2
        case .dusk, .shade, .lock, .leftOn, .draft: 4
        case .stretch: stop.time == end ? 7 : 5
        case .bedtime, .lastOccupied: 6
        case .at, .scene, .someoneHere, .empty, .other, .devices: 3
        }
        let isMorning = switch stop.part {
        case .goodMorning, .firstOccupied: true
        // It goes after the last motion, also past midnight (F30, M8).
        case .bedtime, .lastOccupied, .leftOn: false
        default: minutes < Self.noon
        }
        return isMorning ? (0, minutes, rank) : (1, FanDay.since(minutes), rank)
    }

    /// In the order of the day, with those that run all day after them, then what other devices start.
    mutating func sort() {
        let line = stops(in: .line).enumerated().sorted { a, b in
            let (one, two) = (place(a.element), place(b.element))
            return one == two ? a.offset < b.offset : one < two
        }.map(\.element)
        var seen: [String: Int] = [:]
        stops = (line + stops(in: .allDay) + stops(in: .devices)).map { stop in
            var stop = stop
            stop.sides = [:]
            for automation in stop.automations {
                stop.sides[automation.id] = seen[automation.id, default: 0]
                seen[automation.id, default: 0] += 1
            }
            return stop
        }
    }

    /// With one more stop, at its time.
    func inserting(_ stop: Stop) -> BedroomDay {
        var day = self
        let place = place(stop)
        day.stops.insert(stop, at: stops.firstIndex { $0.section != .line || self.place($0) > place } ?? stops.count)
        return day
    }

    // MARK: Pressing on it (T10 to T12)

    /// The least that's quiet, in minutes: with nothing in it for that long, the line gets room to press.
    static let quiet = 120

    /// Whether nothing is on the line for a while after this stop.
    func isQuiet(after id: Part) -> Bool {
        let line = stops(in: .line)
        guard let index = line.firstIndex(where: { $0.id == id }), index + 1 < line.count,
              let time = line[index].pause?.value.to ?? line[index].time, let next = line[index + 1].time else { return false }
        return BedroomRail.after(next.minutes, time.minutes) - time.minutes >= Self.quiet
    }

    /// With the draft that a hold started, or its place while it's built, where its When is. Without a time there,
    /// such as when someone comes in, it's at the end of the line.
    func placing(_ start: AutomationDraft.Start) -> BedroomDay {
        let sun = Dictionary(stops.compactMap { stop -> (AutomationDraft.Sun, TimeOfDay)? in
            if case .sun(let sun) = stop.part, let time = stop.time { (sun, time) } else { nil }
        }) { first, _ in first }
        let time: TimeOfDay? = switch start {
        case .time(let time) where time.isValid: time
        case .sun(let event, let offset): sun[event].map { StandardBreak.time((($0.minutes + offset) % 1440 + 1440) % 1440) }
        default: nil
        }
        if let time { return inserting(Stop(part: .draft, time: time)) }
        var day = self
        day.stops.insert(Stop(part: .draft), at: stops.firstIndex { $0.section != .line } ?? stops.count)
        return day
    }
}
