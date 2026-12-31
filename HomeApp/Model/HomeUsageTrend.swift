import Foundation

// F31 - Light Trends: a kind's time over the range shown, split into Vacant and Occupied, how its
// last 7 days compare with the rest (F50, E6), and when the automations that set its devices were added or changed.
// It's read from the same table as everything else in Home Usage, so they agree. Only the lights
// have one so far; nothing here is about lights alone but `make`.

/// One of the home's automations, for its marks. Its name is only matched here, never sent.
nonisolated struct HomeUsageAutomation: Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    /// The room it opens in.
    var room: HomeUsageRoom
    /// Its kind's icon, for one nobody chose an icon for (34).
    var symbol: String
    /// Its part's in the room (F3g, S11); nil for the accent.
    var color: SceneColor?
    /// The services it sets, in any room.
    var services: Set<String>
    /// Its name without its room's, for where the room is beside it (F50, C5a).
    var short: String?
    var shortName: String { short ?? AccentNames.shown(name) }

    /// Each once, however many rooms list it.
    static func make(_ rooms: [RoomSnapshot], look: (RoomSnapshot) -> (RoomAutomation) -> (symbol: String, color: SceneColor?, short: String?)) -> [HomeUsageAutomation] {
        var found: [HomeUsageAutomation] = [], places: [String: Int] = [:]
        for room in rooms {
            let look = look(room)
            for automation in room.automations {
                let services = Set(automation.actions.map(\.channelID))
                if let place = places[automation.id] {
                    // It opens where it sets something.
                    if found[place].services.isEmpty, !services.isEmpty { found[place].room = HomeUsageRoom(id: room.id, name: room.name) }
                    found[place].services.formUnion(services)
                } else {
                    places[automation.id] = found.count
                    let look = look(automation)
                    found.append(HomeUsageAutomation(id: automation.id, name: automation.name, room: HomeUsageRoom(id: room.id, name: room.name),
                                                     symbol: look.symbol, color: look.color, services: services, short: look.short))
                }
            }
        }
        return found
    }
}

nonisolated struct HomeUsageTrend: Equatable, Sendable {
    /// Vacant or Occupied; All when no room has an occupancy sensor.
    struct Part: Equatable, Sendable {
        var part: HomeUsagePart
        /// The average device's day over the range.
        var perDay: Double?
        /// How its last 7 days differ (`HomeUsage.trend`); nil when that isn't known, or says nothing.
        var trend: Double?
    }

    struct Bar: Equatable, Sendable {
        var days: Range<Int>
        var start: Date
        /// The last day in it.
        var end: Date
        /// The same average as the numbers on top, for each part; nil when less than half was recorded.
        var values: [Double]?
        var isPending: Bool
    }

    /// An automation added or changed on one of the days shown (M4).
    struct Mark: Equatable, Sendable, Identifiable {
        var automation: HomeUsageAutomation
        var mark: AutomationMark
        /// Its day in the clock.
        var day: Int
        var date: Date
        /// The changes it's part of (F50): one for each room where it sets a light.
        var changes: [HomeUsageChange]
        var id: String { "\(automation.id)|\(mark.at)" }
    }

    var kind: HomeUsageKind
    var parts: [Part]
    /// The same for all of its parts together.
    var trend: Double?
    var bars: [Bar]
    /// Oldest first.
    var marks: [Mark]

    /// The lights', or the main or secondary ones' (F41, U2); nil for a kind that has none yet, or with none recorded.
    static func make(_ kind: HomeUsageKind, _ usage: HomeUsage, _ lights: HomeUsageLights = .all, changes: HomeUsageChanges = .none, firstDay: Date? = nil) -> HomeUsageTrend? {
        kind == .lights ? make(usage, usage.entries(kind, lights), changes: changes, firstDay: firstDay) : nil
    }

    /// A room's lights' or one light's own (F50, E5a, E7).
    static func make(_ lights: [HomeUsageEntry], _ usage: HomeUsage, changes: HomeUsageChanges = .none, firstDay: Date? = nil) -> HomeUsageTrend? {
        make(usage, lights, changes: changes, firstDay: firstDay)
    }

    private static func make(_ usage: HomeUsage, _ entries: [HomeUsageEntry], changes: HomeUsageChanges, firstDay: Date?) -> HomeUsageTrend? {
        guard !entries.isEmpty else { return nil }
        let kind = HomeUsageKind.lights
        // Lights in rooms without an occupancy sensor can't be split, so they're left out of one that is.
        let split = entries.filter { $0.tally(.vacant) != nil }
        let shown = split.isEmpty ? entries : split, parts: [HomeUsagePart] = split.isEmpty ? [.all] : [.vacant, .occupied]
        let numbers = parts.map { part in
            Part(part: part, perDay: usage.perDay(shown, part, usage.shown, counted: false), trend: usage.trend(shown, part, firstDay: firstDay))
        }
        let bars = usage.barSpans.map { days -> Bar in
            let length = usage.length(days), known = shown.compactMap { $0.tally(parts[0])?.recordedSeconds(days) }.max() ?? 0
            let values = parts.compactMap { usage.perDay(shown, $0, days, counted: false) }
            return Bar(days: days, start: usage.clock.days[days.lowerBound].start, end: usage.clock.days[days.upperBound - 1].start,
                       values: 2 * known >= length && values.count == parts.count ? values : nil,
                       isPending: known == 0 && usage.isPending(kind, usage.clock.days[days.lowerBound].range.lowerBound))
        }
        return HomeUsageTrend(kind: kind, parts: numbers, trend: parts.count == 1 ? numbers[0].trend : usage.trend(shown, .all, firstDay: firstDay), bars: bars,
                              marks: marks(usage, entries, changes))
    }

    // MARK: Automations (M4; F50, C7)

    /// Those that set one of these lights in a room with a sensor. A change's result is about all of its
    /// lights, so it says the same for the main ones, the accents and all of them (F50, C16).
    private static func marks(_ usage: HomeUsage, _ entries: [HomeUsageEntry], _ changes: HomeUsageChanges) -> [Mark] {
        let services = entries.filter { $0.tally(.vacant) != nil }.reduce(into: Set<String>()) { $0.formUnion($1.device.subject.services) }
        var marks: [String: Mark] = [:]
        for change in changes.rows {
            for own in change.marks where !own.automation.services.isDisjoint(with: services) {
                let day = own.day - changes.offset
                guard usage.shown.contains(day) else { continue }
                let mark = Mark(automation: own.automation, mark: own.mark, day: day, date: own.date, changes: [change])
                marks[mark.id, default: mark].changes = (marks[mark.id]?.changes ?? []) + [change]
            }
        }
        return marks.values.sorted { ($0.mark.at, $0.automation.name) < ($1.mark.at, $1.automation.name) }
    }

    /// The bar with this day in it.
    func bar(_ start: Date?) -> Int? { start.flatMap { start in bars.firstIndex { $0.start == start && $0.values != nil } } }

    // MARK: Drawing

    /// Which marks are drawn as one (M5): each closer than `least` to the one before it, going by
    /// where a group already is. `positions` are the marks', in order.
    static func groups(_ positions: [CGFloat], least: CGFloat) -> [(position: CGFloat, marks: Range<Int>)] {
        var groups: [(position: CGFloat, marks: Range<Int>)] = []
        for (index, position) in positions.enumerated() {
            // Joining only moves a group on, away from the one before.
            if let last = groups.last, position - last.position < least {
                let marks = last.marks.lowerBound..<index + 1
                groups[groups.count - 1] = (positions[marks].reduce(0, +) / CGFloat(marks.count), marks)
            } else {
                groups.append((position, index..<index + 1))
            }
        }
        return groups
    }

    /// Where a day is, from 0 to 1 across the bars, each as wide as the others.
    func position(_ day: Int) -> CGFloat { Self.position(day, in: bars) }

    static func position(_ day: Int, in bars: [Bar]) -> CGFloat {
        guard let index = bars.firstIndex(where: { $0.days.contains(day) }) else { return 0 }
        let bar = bars[index]
        return (CGFloat(index) + (CGFloat(day - bar.days.lowerBound) + 0.5) / CGFloat(bar.days.count)) / CGFloat(bars.count)
    }
}
