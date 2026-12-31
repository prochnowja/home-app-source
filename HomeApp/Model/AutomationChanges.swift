import Foundation

// F31 - Light Trends: when each automation was added or changed (M1 to M3). The Mac that records
// looks at the home's automations every few minutes and compares them with how the day began. Only
// hashes of what they say are kept, never a name, and only the times, the hashed ID, a key made
// from the name (`UsageID.automation`) and which parts changed are synced. Pure, so every rule is
// tested with made-up automations; `HomeKitStore.automationLook` reads the real ones.

/// The hours an automation is limited to, in minutes since midnight.
nonisolated struct AutomationHours: Codable, Hashable, Sendable {
    /// Both nil: all day.
    var from: Int?
    var to: Int?

    static let allDay = AutomationHours()
}

/// An automation as HomeKit has it now. Only in memory.
nonisolated struct AutomationLook: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        /// The trigger's own ID, and its name; neither is kept.
        var id: String
        var name: String
        var start: [String] = []
        /// The comparisons in its conditions that are about the time of day.
        var hours: [String] = []
        var conditions: [String] = []
        var days: [String] = []
        var sets: [String] = []
        /// The hours in words' terms; nil when they can't be said, such as from sunset.
        var window: AutomationHours?
    }

    /// Another home, or the same one after this app got new IDs for everything, starts over.
    var home: String
    var items: [Item]
}

nonisolated enum AutomationPart: String, Codable, CaseIterable, Sendable {
    case start, hours, conditions, days, sets
}

/// One time an automation was added or changed.
nonisolated struct AutomationMark: Codable, Hashable, Sendable {
    /// Seconds since 1970.
    var at: Int
    /// Which parts changed; nil when it was added.
    var changed: [AutomationPart]?
    /// Its hours before and after, when they changed and can be said.
    var before: AutomationHours?
    var after: AutomationHours?
}

/// What the Mac syncs: one record for the whole home.
nonisolated struct UsageAutomations: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// `UsageID.home` of the Mac's trigger.
        var id: String
        /// `UsageID.automation` of its name.
        var key: String
        /// Oldest first.
        var marks: [AutomationMark]
    }

    var version = 1
    /// Every automation in the home, so a name two of them share is known to be shared.
    var entries: [Entry] = []

    /// The marks of an automation with this key; none when two share it (M8).
    func marks(_ key: String) -> [AutomationMark] {
        let found = entries.filter { $0.key == key }
        return found.count == 1 ? found[0].marks : []
    }
}

/// What the Mac keeps for itself between looks.
nonisolated struct AutomationChanges: Codable, Equatable, Sendable {
    /// Each part's hash. The same parts in another order are the same.
    struct Print: Codable, Equatable, Sendable {
        var parts: [String: String]
        var window: AutomationHours?

        init(_ item: AutomationLook.Item) {
            func print(_ values: [String]) -> String { UsageID.print(Set(values).sorted()) }
            parts = [AutomationPart.start.rawValue: print(item.start), AutomationPart.hours.rawValue: print(item.hours),
                     AutomationPart.conditions.rawValue: print(item.conditions), AutomationPart.days.rawValue: print(item.days),
                     AutomationPart.sets.rawValue: print(item.sets)]
            window = item.window
        }

        func changed(from old: Print) -> [AutomationPart] {
            AutomationPart.allCases.filter { parts[$0.rawValue] != old.parts[$0.rawValue] }
        }
    }

    struct Entry: Codable, Equatable, Sendable {
        var id: String
        var key: String
        var now: Print
        /// The day it was last compared on, by when that began, and how it was then; nil when it
        /// was added that day.
        var day: Int
        var dayBegan: Print?
        var marks: [AutomationMark] = []
        /// When it was first missing from the home.
        var gone: Int?
    }

    static let version = 1
    /// An edit can replace an automation with another of the same name. Later than this after the
    /// old one went, it's a new one.
    static let replaces = 24 * 3600

    var version = Self.version
    var home: String
    private(set) var entries: [Entry]

    /// The first look: what's there is saved, and marks nothing (M2).
    init(_ look: AutomationLook, now: Date, calendar: Calendar) {
        let day = Self.day(now, calendar)
        home = UsageID.home(look.home)
        entries = look.items.map { item in
            let print = Print(item)
            return Entry(id: UsageID.home(item.id), key: UsageID.automation(item.name), now: print, day: day, dayBegan: print)
        }
        .sorted { $0.id < $1.id }
    }

    /// The next one, `kept` for how long marks are.
    mutating func update(_ look: AutomationLook, now: Date, calendar: Calendar, keep: TimeInterval) {
        // None at all is a home that hasn't loaded, not one whose automations were all deleted.
        guard !look.items.isEmpty else { return }
        guard home == UsageID.home(look.home) else {
            self = Self(look, now: now, calendar: calendar)
            return
        }
        let day = Self.day(now, calendar), second = Int(now.timeIntervalSince1970)
        let present = Set(look.items.map { UsageID.home($0.id) })
        for index in entries.indices {
            if present.contains(entries[index].id) { entries[index].gone = nil } else if entries[index].gone == nil { entries[index].gone = second }
        }
        let known = Set(entries.map(\.id))
        let added = look.items.filter { !known.contains(UsageID.home($0.id)) }
        for item in look.items {
            let id = UsageID.home(item.id), key = UsageID.automation(item.name), print = Print(item)
            if let index = entries.firstIndex(where: { $0.id == id }) ?? replaced(key, by: added, second) {
                entries[index].id = id
                entries[index].key = key
                entries[index].gone = nil
                entries[index].compare(print, day: day, second: second)
            } else {
                entries.append(Entry(id: id, key: key, now: print, day: day, dayBegan: nil, marks: [AutomationMark(at: second)]))
            }
        }
        joinReplaced(day: day, second: second)
        let oldest = second - Int(keep)
        entries.removeAll { $0.gone.map { $0 < oldest } ?? false }
        for index in entries.indices { entries[index].marks.removeAll { $0.at < oldest } }
        entries.sort { $0.id < $1.id }
    }

    /// The one that just went, when only it and only one new one have this name.
    private func replaced(_ key: String, by added: [AutomationLook.Item], _ second: Int) -> Int? {
        guard added.count(where: { UsageID.automation($0.name) == key }) == 1 else { return nil }
        let gone = entries.indices.filter { entries[$0].key == key && entries[$0].gone.map { second - $0 < Self.replaces } ?? false }
        return gone.count == 1 ? gone[0] : nil
    }

    /// An edit can also add the new one before it takes the old one away, with a look in between:
    /// one that was just added is what the one that just went became.
    private mutating func joinReplaced(day: Int, second: Int) {
        for old in entries.filter({ $0.gone == second }) {
            let same = entries.filter { $0.key == old.key && $0.id != old.id }
            guard same.count == 1, let new = same.first, new.gone == nil, let added = new.marks.first, added.changed == nil,
                  second - added.at < Self.replaces else { continue }
            var joined = old
            joined.id = new.id
            joined.gone = nil
            joined.compare(new.now, day: day, second: second)
            entries.removeAll { $0.id == old.id || $0.id == new.id }
            entries.append(joined)
        }
    }

    /// The day by the home's calendar.
    private static func day(_ now: Date, _ calendar: Calendar) -> Int { Int(calendar.startOfDay(for: now).timeIntervalSince1970) }

    /// What's synced: no hashes of what they say, and none that were deleted (M4).
    var shared: UsageAutomations {
        UsageAutomations(entries: entries.filter { $0.gone == nil }.map { .init(id: $0.id, key: $0.key, marks: $0.marks) })
    }
}

private nonisolated extension AutomationChanges.Entry {
    /// Against how the day began, so a day has one mark at most, and none when it ends as it began.
    mutating func compare(_ print: AutomationChanges.Print, day: Int, second: Int) {
        if day != self.day {
            self.day = day
            dayBegan = now
        }
        now = print
        // Added today: it's still that.
        guard let dayBegan else { return }
        let changed = print.changed(from: dayBegan)
        let today = marks.firstIndex { $0.at >= day }
        guard !changed.isEmpty else {
            if let today { marks.remove(at: today) }
            return
        }
        var mark = AutomationMark(at: today.map { marks[$0].at } ?? second, changed: changed)
        if changed.contains(.hours), let before = dayBegan.window, let after = print.window, before != after {
            mark.before = before
            mark.after = after
        }
        if let today { marks[today] = mark } else { marks.append(mark) }
    }
}
