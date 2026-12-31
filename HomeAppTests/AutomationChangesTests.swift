import Foundation
import HomeKit
import SwiftData
import Testing
@testable import HomeApp

/// F31 - Light Trends: when an automation counts as added or changed on the Mac that records (M1 to
/// M3), with made-up automations.
struct AutomationChangesTests {
    private let calendar = HomeUsageTests.calendar()
    private let keep: TimeInterval = 182 * 24 * 3600
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { HomeUsageTests.date(3, day, hour, minute) }

    private func item(_ id: String, _ name: String? = nil, start: [String] = ["empty"], hours: [String] = [], conditions: [String] = [],
                      days: [String] = [], sets: [String] = ["lamp=0"], window: AutomationHours? = .allDay) -> AutomationLook.Item {
        .init(id: id, name: name ?? id, start: start, hours: hours, conditions: conditions, days: days, sets: sets, window: window)
    }

    /// A home that's looked at now and then.
    private struct Looks {
        var changes: AutomationChanges
        var calendar: Calendar
        var keep: TimeInterval

        mutating func look(_ items: [AutomationLook.Item], _ now: Date, home: String = "H") {
            changes.update(AutomationLook(home: home, items: items), now: now, calendar: calendar, keep: keep)
        }

        func marks(_ name: String) -> [AutomationMark] { changes.shared.marks(UsageID.automation(name)) }
    }

    private func first(_ items: [AutomationLook.Item]) -> Looks {
        Looks(changes: AutomationChanges(AutomationLook(home: "H", items: items), now: date(1, 9), calendar: calendar), calendar: calendar, keep: keep)
    }

    @Test func theFirstLookMarksNothingAndANewOneIsAdded() {
        var looks = first([item("A")])
        #expect(looks.marks("A").isEmpty && looks.changes.shared.entries.count == 1)
        looks.look([item("A")], date(2, 9))
        #expect(looks.marks("A").isEmpty)
        looks.look([item("A"), item("B")], date(2, 10))
        #expect(looks.marks("A").isEmpty)
        #expect(looks.marks("B") == [AutomationMark(at: Int(date(2, 10).timeIntervalSince1970))])
        // Finished off the same day, it's still only added.
        looks.look([item("A"), item("B", sets: ["lamp=0", "desk=0"])], date(2, 11))
        #expect(looks.marks("B").map(\.changed) == [nil])
        looks.look([item("A"), item("B", sets: ["desk=0"])], date(3, 11))
        #expect(looks.marks("B").map(\.changed) == [nil, [.sets]])
    }

    @Test func eachPartThatChangesIsSaid() {
        let whole = item("A", hours: ["a", "b"], conditions: ["dark"], days: ["mon"])
        for (part, new) in [(AutomationPart.start, item("A", start: ["here"], hours: ["a", "b"], conditions: ["dark"], days: ["mon"])),
                            (.hours, item("A", hours: ["a"], conditions: ["dark"], days: ["mon"])),
                            (.conditions, item("A", hours: ["a", "b"], days: ["mon"])),
                            (.days, item("A", hours: ["a", "b"], conditions: ["dark"])),
                            (.sets, item("A", hours: ["a", "b"], conditions: ["dark"], days: ["mon"], sets: ["lamp=1"]))] {
            var looks = first([whole])
            looks.look([new], date(2, 9))
            #expect(looks.marks("A").map(\.changed) == [[part]], "\(part)")
        }
    }

    @Test func aRelaunchAnotherOrderAndARenameArentChanges() throws {
        let one = item("A", start: ["x", "y"], hours: ["a", "b"], conditions: ["c", "d"], days: ["mon", "tue"], sets: ["1", "2"])
        let other = item("A", "New Name", start: ["y", "x"], hours: ["b", "a"], conditions: ["d", "c"], days: ["tue", "mon"], sets: ["2", "1", "1"])
        var looks = first([one, item("B")])
        // What's saved is read back, as after a relaunch.
        looks.changes = try UsagePayload.decode(AutomationChanges.self, from: UsagePayload.encode(looks.changes))
        looks.look([item("B"), other], date(2, 9))
        #expect(looks.marks("New Name").isEmpty && looks.marks("A").isEmpty)
        // The new name is what it's matched by from now on.
        #expect(Set(looks.changes.shared.entries.map(\.key)) == [UsageID.automation("New Name"), UsageID.automation("B")])
    }

    @Test func oneReplacedByTheSameNameIsChanged() {
        var looks = first([item("A", "Evening"), item("B")])
        // The edit takes the old one away before the new one is there.
        looks.look([item("B")], date(2, 9))
        #expect(looks.changes.shared.entries.count == 1)
        looks.look([item("B"), item("C", "evening ", sets: ["lamp=1"])], date(2, 9, 5))
        #expect(looks.marks("Evening").map(\.changed) == [[.sets]])
        // At once, and saying the same: nothing changed.
        looks.look([item("B"), item("D", "Evening", sets: ["lamp=1"])], date(4, 9))
        #expect(looks.marks("Evening").count == 1)
        // Made again long after it was deleted, it's new.
        looks.look([item("B")], date(5, 9))
        looks.look([item("B"), item("E", "Evening")], date(8, 9))
        #expect(looks.marks("Evening").map(\.changed) == [nil])
    }

    @Test func oneReplacedWhileBothAreThereIsChanged() {
        var looks = first([item("A", "Evening"), item("B")])
        looks.look([item("A", "Evening"), item("B"), item("C", "Evening", sets: ["lamp=1"])], date(2, 9))
        looks.look([item("B"), item("C", "Evening", sets: ["lamp=1"])], date(2, 9, 5))
        #expect(looks.marks("Evening").map(\.changed) == [[.sets]] && looks.changes.shared.entries.count == 2)
        // A copy that's been there for days is its own.
        looks.look([item("B"), item("C", "Evening", sets: ["lamp=1"]), item("D", "Evening")], date(4, 9))
        looks.look([item("B"), item("D", "Evening")], date(8, 9))
        #expect(looks.marks("Evening").map(\.changed) == [nil])
    }

    @Test func aHomeThatsBackIsStillKnown() async throws {
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        try await store.look(at: AutomationLook(home: "H", items: [item("A")]), calendar: calendar, now: date(1, 9))
        try await store.look(at: AutomationLook(home: "H", items: [item("A"), item("B")]), calendar: calendar, now: date(2, 9))
        try await store.look(at: AutomationLook(home: "Other", items: [item("C")]), calendar: calendar, now: date(2, 10))
        try await store.look(at: AutomationLook(home: "H", items: [item("A"), item("B")]), calendar: calendar, now: date(2, 11))
        let shared = try UsagePayload.decode(UsageAutomations.self, from: #require(await store.payload(UsageStore.automationsName)))
        #expect(shared.entries.count == 2 && shared.marks(UsageID.automation("B")).count == 1)
    }

    @Test func oneThatsMissingForAWhileIsntAdded() {
        var looks = first([item("A"), item("B")])
        looks.look([item("B")], date(2, 9))
        looks.look([], date(5, 9))
        looks.look([item("A"), item("B")], date(9, 9))
        #expect(looks.marks("A").isEmpty && looks.marks("B").isEmpty)
    }

    @Test func aDaysChangesAreOneMarkOrNone() throws {
        let night = AutomationHours(from: 18 * 60, to: 23 * 60), late = AutomationHours(from: 20 * 60, to: 23 * 60)
        var looks = first([item("A", hours: ["18", "23"], window: night)])
        looks.look([item("A", hours: ["20", "23"], window: late)], date(2, 9))
        looks.look([item("A", conditions: ["dark"])], date(2, 21))
        // Against how the day began, at the time of the first.
        #expect(looks.marks("A") == [AutomationMark(at: Int(date(2, 9).timeIntervalSince1970), changed: [.hours, .conditions], before: night, after: .allDay)])
        // Put back the next day and changed again: nothing in the end.
        looks.look([item("A")], date(3, 9))
        #expect(looks.marks("A").count == 2)
        looks.look([item("A", conditions: ["dark"])], date(3, 23, 59))
        #expect(looks.marks("A").count == 1)
        // Just after midnight is another day.
        looks.look([item("A")], date(4, 0, 1))
        #expect(looks.marks("A").map(\.changed) == [[.hours, .conditions], [.conditions]])
    }

    @Test func hoursThatCantBeSaidAreOnlyChanged() {
        var looks = first([item("A", hours: ["sunset", "sunrise"], window: nil)])
        looks.look([item("A")], date(2, 9))
        #expect(looks.marks("A") == [AutomationMark(at: Int(date(2, 9).timeIntervalSince1970), changed: [.hours])])
    }

    @Test func anotherHomeStartsOverAndOldMarksGo() {
        var looks = first([item("A")])
        looks.look([item("A"), item("B")], date(2, 9))
        looks.look([item("C"), item("D")], date(3, 9), home: "Other")
        #expect(looks.changes.shared.entries.count == 2 && looks.changes.shared.entries.allSatisfy(\.marks.isEmpty))
        looks.look([item("C"), item("D"), item("E")], date(4, 9), home: "Other")
        #expect(looks.marks("E").count == 1)
        looks.look([item("C"), item("D"), item("E")], date(4, 10).addingTimeInterval(keep), home: "Other")
        #expect(looks.marks("E").isEmpty)
    }

    @Test func aSharedNameMatchesNeither() {
        var looks = first([item("A")])
        looks.look([item("A"), item("B", "Twin"), item("C", "twin")], date(2, 9))
        #expect(looks.changes.shared.entries.count == 3 && looks.marks("Twin").isEmpty)
    }

    // MARK: What's stored and sent (M1)

    @Test func namesAreNeverStored() async throws {
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        let calendar = calendar
        func look(_ names: [String]) -> AutomationLook { AutomationLook(home: "Example House", items: names.map { item("id-" + $0, $0) }) }
        try await store.look(at: look([]), calendar: calendar, now: date(1, 8))
        #expect(await store.names.isEmpty)
        try await store.look(at: look(["Quiet Corner"]), calendar: calendar, now: date(1, 9))
        #expect(await store.pending().saves == [UsageStore.automationsName])
        let sent = try #require(await store.payload(UsageStore.automationsName))
        try await store.sent(UsageStore.automationsName, payload: sent, systemFields: Data([1]))
        // The same again isn't sent again.
        try await store.look(at: look(["Quiet Corner"]), calendar: calendar, now: date(2, 9))
        #expect(await store.pending().saves.isEmpty)
        try await store.look(at: look(["Quiet Corner", "Blue Door"]), calendar: calendar, now: date(2, 10))
        #expect(await store.pending().saves == [UsageStore.automationsName])

        let record = try #require(await store.payload(UsageStore.automationsName)), kept = try #require(await store.value(UsageStore.automationsState("Example House")))
        for data in [record, kept] {
            let text = String(decoding: try (data as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
            for word in ["Quiet", "Corner", "Blue", "Door", "Example", "lamp", "empty", "id-"] { #expect(!text.localizedCaseInsensitiveContains(word), "\(word)") }
        }
        // Only the times are sent, not the hashes of what each says.
        let shared = try UsagePayload.decode(UsageAutomations.self, from: record)
        #expect(shared.marks(UsageID.automation("Blue Door")).count == 1)
        #expect(record.count < kept.count)
        // Signed out of iCloud and back in: the Mac still knows what it saw.
        try await store.clear()
        try await store.look(at: look(["Quiet Corner", "Blue Door"]), calendar: calendar, now: date(3, 9))
        let again = try UsagePayload.decode(UsageAutomations.self, from: #require(await store.payload(UsageStore.automationsName)))
        #expect(again == shared)
    }

    // MARK: HomeKit's own (M2, M3)

    private func between(_ from: Int, _ to: Int) -> NSPredicate {
        HMEventTrigger.predicateForEvaluatingTriggerOccurringBetweenDate(with: DateComponents(hour: from, minute: 0), secondDateWith: DateComponents(hour: to, minute: 0))
    }

    private func and(_ parts: [NSPredicate]) -> NSPredicate { NSCompoundPredicate(andPredicateWithSubpredicates: parts) }

    @Test func theSameConditionsReadTheSameInAnyOrder() {
        let home = HMEventTrigger.predicateForEvaluatingTrigger(withPresence: HMPresenceEvent(presenceEventType: .atHome, presenceUserType: .homeUsers))
        let one = HomeKitStore.comparisons(and([between(18, 23), home])), other = HomeKitStore.comparisons(and([home, and([between(18, 23)])]))
        #expect(one.count == 3 && Set(one) == Set(other))
        #expect(Set(HomeKitStore.comparisons(between(18, 23))) != Set(HomeKitStore.comparisons(between(18, 22))))
        // Nothing in it is only true until the next launch.
        #expect(!one.contains { $0.contains("0x") })
    }

    @Test func hoursAreSaidOnlyWhenTheyreOneStretch() {
        func window(_ predicate: NSPredicate?, _ events: [HMEvent] = []) -> AutomationHours? {
            HomeKitStore.window(predicate, hours: (predicate.map(HomeKitStore.comparisons) ?? []).filter(HomeKitStore.isTimeOfDay), events: events)
        }
        let home = HMEventTrigger.predicateForEvaluatingTrigger(withPresence: HMPresenceEvent(presenceEventType: .atHome, presenceUserType: .homeUsers))
        #expect(window(nil) == .allDay && window(home) == .allDay)
        #expect(window(between(18, 23)) == AutomationHours(from: 1080, to: 1380))
        #expect(window(between(22, 6)) == AutomationHours(from: 1320, to: 360))
        #expect(window(and([home, between(18, 23)])) == AutomationHours(from: 1080, to: 1380))
        #expect(window(and([between(6, 9), between(18, 23)])) == nil)
        let sunset = HMSignificantTimeEvent(significantEvent: .sunset, offset: nil), sunrise = HMSignificantTimeEvent(significantEvent: .sunrise, offset: nil)
        #expect(window(HMEventTrigger.predicate(forEvaluatingTriggerOccurringBetweenSignificantEvent: sunset, secondSignificantEvent: sunrise)) == nil)
        // One that starts at a time doesn't run all day.
        #expect(window(nil, [HMCalendarEvent(fire: DateComponents(hour: 22))]) == nil)
    }

    @Test func aTriggerReadsAsWhatStartsItItsHoursItsDaysAndItsEnd() {
        let time = HMCalendarEvent(fire: DateComponents(hour: 22, minute: 30))
        let trigger = HMEventTrigger(name: "Example", events: [time], end: [HMDurationEvent(duration: 600)], recurrences: [DateComponents(weekday: 2), DateComponents(weekday: 3)],
                                     predicate: between(18, 23))
        let look = HomeKitStore.look(trigger)
        #expect(look.start == ["time(h22 min30)"] && look.hours.count == 2 && look.conditions.isEmpty && look.window == nil)
        #expect(look.days == ["wd2", "wd3"] && look.sets == ["end after(600)"])
        let daily = HMEventTrigger(name: "Example", events: [time], end: nil, recurrences: (1...7).map { DateComponents(weekday: $0) }, predicate: nil)
        #expect(HomeKitStore.look(daily).days.isEmpty)
    }
}
