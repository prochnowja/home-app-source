import Foundation

/// Only When (R6): narrows a room's card to the hours of days when something else was true too.
nonisolated struct HomeUsageWhen: Equatable, Sendable {
    enum Topic: String, CaseIterable, Identifiable, Sendable {
        case inUse, shade, daylight, lights, doors, locks, sun
        var id: String { rawValue }
    }

    /// Each topic has two.
    enum Choice: Int, Sendable { case first, second }

    private(set) var choices: [Topic: Choice] = [:]

    subscript(topic: Topic) -> Choice? {
        get { choices[topic] }
        set { choices[topic] = newValue }
    }

    var isActive: Bool { !choices.isEmpty }

    /// What a tap goes to: any, one, the other, and any again.
    func next(_ topic: Topic) -> Choice? {
        switch choices[topic] {
        case nil: .first
        case .first: .second
        case .second: nil
        }
    }

    /// Without what there's nothing to go by for, such as daylight at a range where it isn't learned.
    func only(_ topics: [Topic]) -> HomeUsageWhen {
        var when = self
        when.choices = choices.filter { topics.contains($0.key) }
        return when
    }

    static func title(_ topic: Topic, _ choice: Choice?) -> String {
        switch (topic, choice) {
        case (.inUse, nil): String(localized: "In Use: Any")
        case (.inUse, .first): String(localized: "Occupied")
        case (.inUse, .second): String(localized: "Vacant")
        case (.shade, nil): String(localized: "Shade: Any")
        case (.shade, .first): String(localized: "Shade Shut")
        case (.shade, .second): String(localized: "Shade Open")
        case (.daylight, nil): String(localized: "Daylight: Any")
        case (.daylight, .first): String(localized: "Bright Room")
        case (.daylight, .second): String(localized: "Dim Room")
        case (.lights, nil): String(localized: "Lights: Any")
        case (.lights, .first): String(localized: "Lights On")
        case (.lights, .second): String(localized: "Lights Off")
        case (.doors, nil): String(localized: "Doors: Any")
        case (.doors, .first): String(localized: "Door Open")
        case (.doors, .second): String(localized: "Door Closed")
        case (.locks, nil): String(localized: "Locks: Any")
        case (.locks, .first): String(localized: "Unlocked")
        case (.locks, .second): String(localized: "Locked")
        case (.sun, nil): String(localized: "Time: Any")
        case (.sun, .first): String(localized: "Daytime")
        case (.sun, .second): String(localized: "After Dark")
        }
    }
}

nonisolated extension HomeUsage {
    /// Only When is for a room with a shade, a light sensor, a door or a lock (R6, D7).
    var hasWhen: Bool { patterns != nil || isRoom && (doors != nil || locks != nil) }

    /// What Only When can go by in this room.
    func topics(_ sun: HomeUsageSun?) -> [HomeUsageWhen.Topic] {
        !hasWhen ? [] : HomeUsageWhen.Topic.allCases.filter { $0 == .sun ? sun != nil : tally($0)?.recorded.contains { $0 >= HomeUsageTally.least } == true }
    }

    /// How long a topic's first choice was true, or for a shade its second, and how long that's known.
    private func tally(_ topic: HomeUsageWhen.Topic) -> HomeUsageTally? {
        switch topic {
        case .inUse: inUse.first?.tally
        case .shade: patterns?.open
        case .daylight: patterns?.split?.bright
        case .lights: lit?.tally
        case .doors: doors?.tally
        case .locks: locks.map { HomeUsageTally(amount: $0.tally.amount, recorded: $0.sure, spans: []) }
        case .sun: nil
        }
    }

    /// For each clock hour, the days shown when every choice was true for most of what was recorded.
    /// Half of it is neither. A door is open in an hour it was open at all, since most openings are
    /// short, and closed in one it's known not to have been (D7).
    func matching(_ when: HomeUsageWhen, _ sun: HomeUsageSun?) -> [[Int]] {
        let when = when.only(topics(sun))
        let seen: [HomeUsageWhen.Topic: [Int32]] = [.shade: patterns?.openSeen ?? [], .lights: lit?.seen ?? [], .locks: locks?.tally.recorded ?? []]
        // The sun is always known; the room has to have been seen then too.
        let recorded = topics(nil).compactMap { seen[$0] ?? tally($0)?.recorded } + [patterns?.brightness?.known].compactMap(\.self)
        let tallies = Dictionary(uniqueKeysWithValues: when.choices.keys.compactMap { topic in tally(topic).map { (topic, $0) } })
        return (0..<24).map { hour in
            shown.filter { day in
                when.choices.allSatisfy { topic, choice in
                    let cell = day * 24 + hour
                    if topic == .sun, let sun {
                        guard recorded.contains(where: { $0[cell] >= HomeUsageTally.least }) else { return false }
                        let range = clock.range(day: day, hour: hour)
                        guard !range.isEmpty else { return false }
                        let time = 2 * sun.seconds(day, range)
                        return choice == .first ? time > range.count : time < range.count
                    }
                    if topic == .doors, let doors { return doors.isOpen(choice == .first, cell) }
                    // A shade is timed open, and its first choice is Shut.
                    return tallies[topic]?.isMostly(topic == .shade ? choice == .second : choice == .first, cell, seen: seen[topic]) == true
                }
            }
        }
    }
}

nonisolated extension HomeUsageTally {
    /// On, or off, for most of what was recorded of one day's hour (R6). On needs most of the time any
    /// of them was `seen`; off, of the time all were, which is what `recorded` is.
    func isMostly(_ isOn: Bool, _ cell: Int, seen: [Int32]? = nil) -> Bool {
        guard recorded[cell] >= Self.least else { return false }
        return isOn ? 2 * amount[cell] > max(seen?[cell] ?? 0, recorded[cell]) : 2 * amount[cell] < recorded[cell]
    }
}
