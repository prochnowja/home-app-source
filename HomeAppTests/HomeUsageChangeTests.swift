import Foundation
import Testing
@testable import HomeApp

/// F50 - what changed: before against after, with made-up lights.
struct HomeUsageChangeTests {
    private typealias Home = HomeUsageTests.Home

    /// This many days before noon on Mar 8, whose last full day is Sunday, Mar 7.
    private func day(_ back: Int, _ hour: Double) -> Date {
        let calendar = HomeUsageTests.calendar(), today = calendar.startOfDay(for: HomeUsageTests.date(3, 8, 12))
        return calendar.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: calendar.date(byAdding: .day, value: -back, to: today)!)!
    }

    private func full(_ back: Int) -> Range<Date> { day(back, 0)..<day(back - 1, 0) }

    /// A room in use from 6 to 8 PM, with a light on from 6 until `until`, by how many days ago.
    private func add(_ room: String = "Den", _ lamp: String = "lamp", to home: inout Home, recorded: [Int], sensor: Bool = true, _ until: (Int) -> Double) {
        let days = recorded.sorted(by: >)
        home.record(lamp, room: room, days.map { day($0, 18)..<day($0, until($0)) }, recorded: days.map(full))
        home.device(lamp, room: room)
        if sensor { home.record("\(room) sensor", room: room, what: "occupancy", kind: "occupancySensor", days.map { day($0, 18)..<day($0, 20) }, recorded: days.map(full)) }
    }

    private func home(_ recorded: Int = 60, gaps: Set<Int> = [], _ until: (Int) -> Double) -> Home {
        var home = Home()
        add(to: &home, recorded: (1...recorded).filter { !gaps.contains($0) }, until)
        return home
    }

    /// Named automations, what they set, and when they were added.
    private func changes(_ home: Home, range: HomeUsageRange = .month, sleeps: [String: HomeUsageSleep] = [:], _ marks: [(name: String, back: Int)], sets: [String: Set<String>] = [:]) -> HomeUsageChanges {
        let names = marks.map(\.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let automations = names.map { HomeUsageAutomation(id: $0, name: $0, room: .init(id: "Den", name: "Den"), symbol: "clock", services: sets[$0] ?? ["lamp"]) }
        let record = UsageAutomations(entries: names.enumerated().map { index, name in
            .init(id: "\(index)", key: UsageID.automation(name), marks: marks.filter { $0.name == name }.map { AutomationMark(at: Int(day($0.back, 12).timeIntervalSince1970)) })
        })
        return HomeUsageChanges(home.usage(range), sleeps: sleeps, automations: automations, marks: record)
    }

    private func only(_ changes: HomeUsageChanges) throws -> HomeUsageChange {
        #expect(changes.rows.count == 1)
        return try #require(changes.rows.first)
    }

    private func isAbout(_ value: Double?, _ hours: Double) -> Bool { value.map { abs($0 - hours * 3600) < 1 } ?? false }

    // MARK: Rows (C6, C7, C9)

    @Test func thoseLessThanAWeekApartShareARow() throws {
        // On until 11 before, all night on the days between, and until 9 after.
        let home = home { $0 > 16 ? 23 : $0 >= 10 ? 23.9 : 21 }
        let change = try only(changes(home, [("A", 16), ("B", 10)]))
        #expect(change.automations.map(\.name) == ["A", "B"])
        // The days from the first to the last are on neither side.
        #expect(isAbout(change.from, 3) && isAbout(change.to, 1) && isAbout(change.result.change, -2))
        #expect(change.before.count == 14 && change.after.count == 9 && change.bars.count == 14 + 7 + 9)
        #expect(change.changedBars == 14..<21 && change.bars[14..<21].allSatisfy { $0.side == .during })
        // Seven days apart they don't.
        #expect(changes(home, [("A", 17), ("B", 10)]).rows.count == 2)
    }

    @Test func twoRowsInARoomEndWhereTheOtherBegins() throws {
        let home = home { $0 > 20 ? 23 : $0 > 10 ? 22 : 21 }
        let rows = changes(home, [("A", 20), ("B", 10)]).rows
        let first = try #require(rows.first { $0.automations[0].name == "A" }), second = try #require(rows.first { $0.automations[0].name == "B" })
        #expect(first.before.count == 14 && first.after.count == 9 && isAbout(first.from, 3) && isAbout(first.to, 2) && isAbout(first.result.change, -1))
        // And the next one's days before begin after it.
        #expect(second.before == first.after && second.after.count == 9 && isAbout(second.from, 2) && isAbout(second.to, 1))
    }

    @Test func anotherRoomsChangeDoesNotEndIt() throws {
        var home = home { $0 > 20 ? 23 : 21 }
        add("Attic", "bulb", to: &home, recorded: Array(1...60)) { $0 > 14 ? 21 : 23 }
        let changes = changes(home, [("A", 20), ("B", 14)], sets: ["B": ["bulb"]])
        #expect(changes.rows.map(\.room.name).sorted() == ["Attic", "Den"] && changes.rows.allSatisfy { $0.after.count >= 13 })
        // One that sets both is in both, as it would be with either picked.
        let both = self.changes(home, [("A", 20)], sets: ["A": ["lamp", "bulb"]])
        #expect(both.rows.count == 2 && Set(both.rows.map(\.id)).count == 2)
        let usage = home.usage(.month)
        let trend = try #require(HomeUsageTrend.make(.lights, usage, changes: both))
        #expect(trend.marks.count == 1 && trend.marks[0].changes.count == 2)
    }

    @Test func withoutLightsOrASensorThereIsNoRow() {
        let den = home { _ in 21 }
        #expect(changes(den, [("A", 10)], sets: ["A": ["fan"]]).rows.isEmpty)
        #expect(changes(den, [("A", 10)], sets: ["A": []]).rows.isEmpty)
        var hall = Home()
        add("Hall", to: &hall, recorded: Array(1...60), sensor: false) { _ in 21 }
        #expect(changes(hall, [("A", 10)]).rows.isEmpty)
        // Before the days shown, or today.
        #expect(changes(den, [("A", 31)]).rows.isEmpty && changes(den, [("A", 0)]).rows.isEmpty && changes(den, [("A", 30)]).rows.count == 1)
    }

    // MARK: What counts (C8, C9)

    @Test func hoursAsleepAreLeftOut() throws {
        #expect(HomeUsageSleep(from: 22 * 60 + 30).hours == [22, 23, 0, 1, 2, 3, 4, 5, 6])
        #expect(HomeUsageSleep(from: 20 * 60, to: 6 * 60).hours.count == 10 && HomeUsageSleep(from: 21 * 60, to: 6 * 60 + 15).hours.contains(6))
        #expect(HomeUsageSleep(from: 30, to: 6 * 60).hours == [0, 1, 2, 3, 4, 5])
        // Until midnight before, and until 9 after: 3 hours less, of which 1 is before bedtime.
        let home = home { $0 > 15 ? 24 : 21 }, marks = [(name: "A", back: 15)]
        #expect(isAbout(try only(changes(home, marks)).result.change, -3))
        let changes = changes(home, sleeps: ["Den": .init(from: 22 * 60)], marks), change = try only(changes)
        #expect(isAbout(change.from, 2) && isAbout(change.to, 1) && isAbout(change.result.change, -1))
        #expect(change.bars.first?.value.map { abs($0 - 7200) < 1 } == true)
        let sides = try #require(changes.byHour(change))
        #expect(sides.hours[23] == nil && sides.hours[21] != nil && changes.isAsleep(23, in: "Den") && !changes.isAsleep(23, in: "Attic"))
        // Another room's bedtime isn't this one's.
        #expect(isAbout(try only(self.changes(home, sleeps: ["Attic": .init(from: 22 * 60)], marks)).result.change, -3))
    }

    @Test func partlyRecordedDaysAreLeftOut() throws {
        var home = Home()
        // Five days after it were recorded only until 6 PM, before the light comes on.
        let days = Array((1...60).reversed()), cut = Set(3...7)
        func known(_ back: Int) -> Range<Date> { cut.contains(back) ? day(back, 0)..<day(back, 14) : full(back) }
        home.record("lamp", days.map { day($0, 18)..<day($0, $0 > 15 ? 23 : 21) }, recorded: days.map(known))
        home.device("lamp")
        home.record("sensor", what: "occupancy", kind: "occupancySensor", days.map { day($0, 18)..<day($0, 20) }, recorded: days.map(known))
        let change = try only(changes(home, [("A", 15)]))
        #expect(change.after.count == 9 && change.before.count == 14 && isAbout(change.to, 1) && isAbout(change.result.change, -2))
        #expect(change.bars.count { $0.side == .after && $0.value == nil && !$0.isPending } == 5)
    }

    @Test func onlyHoursRecordedOnBothSidesCount() throws {
        var home = Home()
        // The recorder misses 10 to 11 PM every night after it, so that hour is on neither side.
        let days = Array((1...60).reversed())
        let known = days.flatMap { $0 > 15 ? [full($0)] : [day($0, 0)..<day($0, 22), day($0, 23)..<day($0 - 1, 0)] }
        home.record("lamp", days.map { day($0, 18)..<day($0, 23) }, recorded: known)
        home.device("lamp")
        home.record("sensor", what: "occupancy", kind: "occupancySensor", days.map { day($0, 18)..<day($0, 20) }, recorded: known)
        let change = try only(changes(home, [("A", 15)]))
        #expect(change.result == .full(nil) && isAbout(change.from, 2) && isAbout(change.to, 2))
    }

    @Test func atMostTwoWeeksOnEachSide() throws {
        let change = try only(changes(home { $0 > 34 ? 23.9 : $0 > 20 ? 23 : $0 > 5 ? 21 : 23.9 }, [("A", 20)]))
        #expect(change.before.count == 14 && change.after.count == 14 && isAbout(change.from, 3) && isAbout(change.to, 1))
    }

    // MARK: Results (C10, C11)

    @Test func lessAndMoreAndNoClearChange() throws {
        #expect(isAbout(try only(changes(home { $0 > 15 ? 23 : 21 }, [("A", 15)])).result.change, -2))
        #expect(isAbout(try only(changes(home { $0 > 15 ? 21 : 23 }, [("A", 15)])).result.change, 2))
        #expect(try only(changes(home { $0 > 15 ? 21.05 : 21 }, [("A", 15)])).result == .full(nil))
    }

    @Test func itIsEarlyUntilThereIsAWeek() throws {
        func result(_ back: Int, recorded: Int = 60, _ until: (Int) -> Double) throws -> HomeUsageChange.Result { try only(changes(home(recorded, until), [("A", back)])).result }
        #expect(try result(8) { $0 > 8 ? 23 : 21 } == .full(-7200))
        #expect(try result(7) { $0 > 7 ? 23 : 21 } == .early(-7200))
        #expect(try result(3) { $0 > 3 ? 23 : 21 } == .early(-7200))
        // One day says nothing yet.
        #expect(try result(2) { $0 > 2 ? 23 : 21 } == .waiting(1))
        #expect(try result(1) { _ in 21 } == .waiting(0))
        // One day before was as short as one after.
        #expect(try result(6) { $0 == 9 ? 21 : $0 > 6 ? 23 : 21 } == .waiting(5))
        #expect(try result(6) { _ in 21 } == .waiting(5))
        // With few days before, it stays early.
        #expect(try result(20, recorded: 24) { $0 > 20 ? 23 : 21 } == .early(-7200))
        #expect(try result(20, recorded: 24) { _ in 21 } == .early(nil))
        #expect(try result(20, recorded: 21) { _ in 21 } == .notEnough)
    }

    /// The next change ended its days, so it isn't said to be waiting for more.
    @Test func nothingWaitsForDaysThatWontCome() throws {
        let rows = changes(home { _ in 21 }, [("A", 20), ("B", 13)]).rows
        #expect(rows.first { $0.automations[0].name == "A" }?.result == .early(nil))
    }

    @Test func theLargestIsFirstAndThoseWaitingLast() {
        var home = home { $0 > 15 ? 22 : 21 }
        add("Attic", "bulb", to: &home, recorded: Array(1...60)) { $0 > 15 ? 21 : 23 }
        add("Hall", "strip", to: &home, recorded: Array(1...60)) { _ in 21 }
        add("Porch", "spot", to: &home, recorded: Array(1...60)) { _ in 21 }
        let rows = changes(home, [("A", 15), ("B", 15), ("C", 15), ("D", 3)], sets: ["B": ["bulb"], "C": ["strip"], "D": ["spot"]]).rows
        #expect(rows.map(\.room.name) == ["Attic", "Den", "Hall", "Porch"])
    }

    @Test func onlyNotableLightsAreListed() throws {
        var home = home { $0 > 15 ? 23 : 21 }
        for (name, until) in [("same", 21.0), ("little", 21.1), ("more", 21.5)] {
            let days = Array((1...60).reversed())
            home.record(name, days.map { day($0, 18)..<day($0, $0 > 15 ? 21 : until) }, recorded: days.map(full))
            home.device(name)
        }
        let change = try only(changes(home, [("A", 15)], sets: ["A": ["lamp", "same", "little", "more"]]))
        #expect(change.lights.map(\.device.id) == ["lamp", "more"] && isAbout(change.lights[0].after, 1))
        // One it doesn't set isn't in it.
        #expect(try only(changes(home, [("A", 15)], sets: ["A": ["same"]])).result == .full(nil))
    }

    // MARK: By Hour (C14)

    @Test func withoutAFilterByHourAddsUpToTheChange() throws {
        let changes = changes(home { $0 > 15 ? 22.6 : 21.2 }, [("A", 15)]), change = try only(changes), sides = try #require(changes.byHour(change))
        #expect(sides.before == change.from && sides.after == change.to)
        #expect(isAbout(sides.hours[20]?.after, 1) && isAbout(sides.hours[21]?.after, 0.2) && isAbout(sides.hours[21]?.before, 1) && sides.hours[19]?.before == 0)
    }

    @Test func weekdaysAndWeekendsNarrowBothSides() throws {
        // Mar 7 is a Sunday. Until 11 on weekends before it, and until 9 otherwise.
        let calendar = HomeUsageTests.calendar()
        let changes = changes(home { calendar.isDateInWeekend(day($0, 12)) && $0 > 15 ? 23 : 21 }, [("A", 15)]), change = try only(changes)
        let weekdays = try #require(changes.byHour(change, .init(days: .weekdays))), weekends = try #require(changes.byHour(change, .init(days: .weekends)))
        #expect(isAbout(weekdays.before, 1) && isAbout(weekdays.after, 1) && isAbout(weekends.before, 3) && isAbout(weekends.after, 1))
    }

    @Test func afterDarkAndDaytimeAddUp() throws {
        var home = Home()
        let days = Array((1...60).reversed())
        // On from 5 to 9 PM in an empty room.
        home.record("lamp", days.map { day($0, 17)..<day($0, 21) }, recorded: days.map(full))
        home.device("lamp")
        home.record("sensor", what: "occupancy", kind: "occupancySensor", [], recorded: days.map(full))
        let changes = changes(home, [("A", 15)]), change = try only(changes)
        let dark = try #require(changes.byHour(change, .init(hours: .dark))), light = try #require(changes.byHour(change, .init(hours: .daytime)))
        #expect(isAbout(dark.before, 3) && isAbout(light.before, 1) && dark.hours[17] == nil && light.hours[18] == nil)
        // In winter the sun never rises near the North Pole and never sets near the South Pole.
        func by(_ latitude: Double, _ hours: HomeUsageChangeFilter.Hours) -> Double? {
            let sun = HomeUsageSun(HomeUsagePlace(latitude: latitude, longitude: 0), days: changes.clock.days, shown: 30..<60, calendar: changes.calendar)
            return changes.byHour(change, .init(hours: hours), sun: sun)?.before
        }
        #expect(isAbout(by(88, .dark), 4) && by(88, .daytime) == nil)
        #expect(isAbout(by(-88, .daytime), 4) && by(-88, .dark) == nil)
        // Not dark then, which isn't the same as not recorded.
        #expect(changes.isLeftOut(17, change, .init(hours: .dark)) && !changes.isLeftOut(17, change, .init(days: .weekends)))
    }

    @Test func anHourNotRecordedIsntLeftOut() throws {
        var home = Home()
        let days = Array((1...60).reversed()), known = days.flatMap { [day($0, 0)..<day($0, 22), day($0, 23)..<day($0 - 1, 0)] }
        home.record("lamp", days.map { day($0, 18)..<day($0, 21) }, recorded: known)
        home.device("lamp")
        home.record("sensor", what: "occupancy", kind: "occupancySensor", [], recorded: known)
        let changes = changes(home, [("A", 15)]), change = try only(changes), dark = HomeUsageChangeFilter(hours: .dark)
        #expect(changes.byHour(change, dark)?.hours[22] == nil)
        #expect(!changes.isLeftOut(22, change, dark) && changes.isLeftOut(12, change, dark))
        #expect(HomeUsageText.spoken(change.bars, HomeUsageTests.calendar()).hasPrefix("February 7: 3 hours. "))
    }

    // MARK: A week with more days behind it

    @Test func theSameChangeOnEveryRange() throws {
        let home = home { $0 > 6 ? 23 : 21 }, marks = [(name: "A", back: 6)]
        let month = try only(changes(home, range: .month, marks))
        #expect(changes(home, range: .quarter, marks).rows.first?.result == month.result && month.before.count == 14)
        let start = Int(day(6, 12).timeIntervalSince1970), record = UsageAutomations(entries: [.init(id: "1", key: "k", marks: [AutomationMark(at: start)])])
        #expect(HomeUsage.longerDays(.week, record, now: home.now, calendar: home.calendar)?.count == HomeUsage.changeDays)
        #expect(HomeUsage.longerDays(.month, record, now: home.now, calendar: home.calendar) == nil)
        #expect(HomeUsage.longerDays(.week, .init(), now: home.now, calendar: home.calendar) == nil)
    }

    /// From the Mac's own records: 7 Days reads the days before too, only for the changes.
    @Test func sevenDaysReadsFurtherBack() async throws {
        let home = home { $0 > 6 ? 23 : 21 }
        var directory = UsageDirectory()
        directory.update(with: home.identities)
        let marks = UsageAutomations(entries: [.init(id: "1", key: UsageID.automation("A"), marks: [AutomationMark(at: Int(day(6, 12).timeIntervalSince1970))])])
        var records = try home.blocks.loaded.values.map { (UsageStore.blockName($0.index), try UsagePayload.encode($0)) }
        records.append((UsageStore.directoryName, try UsagePayload.encode(directory)))
        records.append((UsageStore.heartbeatName, try UsagePayload.encode(UsageHeartbeat(home: home.now, media: home.now))))
        records.append((UsageStore.automationsName, try UsagePayload.encode(marks)))
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        try await store.received(records.map { .init(name: $0.0, payload: $0.1, systemFields: Data([1])) }, deleted: [])
        let automation = HomeUsageAutomation(id: "A", name: "A", room: .init(id: "Den", name: "Den"), symbol: "clock", services: ["lamp"])
        var all: [HomeUsageReport] = []
        for range in [HomeUsageRange.week, .month] {
            let loaded = await HomeUsageLoader.load(store, range: range, now: home.now, current: home.calendar)
            #expect((loaded.snapshot.longer != nil) == (range == .week))
            all.append(await HomeUsageLoader.report(home.devices, loaded, range: range, automations: [automation], keys: UsageKeys(home.identities), fetch: nil, now: home.now))
        }
        let week = try only(all[0].changes), month = try only(all[1].changes)
        #expect(week.before.count == 14 && week.result == .early(-7200) && week.result == month.result && week.bars == month.bars)
        // The report itself is as it was without them.
        #expect(all[0].kinds == HomeUsageReport(home.usage(), kinds: [.lights], heartbeat: UsageHeartbeat(), firstDay: nil).kinds)
    }

    // MARK: Words (C12)

    @Test func theWordsSayWhatWasLeftOn() throws {
        let calendar = HomeUsageTests.calendar()
        var change = try only(changes(home { $0 > 15 ? 23 : 21 }, [("A", 16), ("B", 15)]))
        #expect(HomeUsageText.result(change) == "▼ 2 h" && HomeUsageText.resultNote(change) == "Left On")
        #expect(HomeUsageText.name(change, calendar) == "A and B" && HomeUsageText.when(change, calendar) == "Added Feb 20 to Feb 21")
        change.result = .early(-7200)
        #expect(HomeUsageText.resultNote(change) == "Left On · Early" && HomeUsageText.spokenResult(change) == "Left on down 2 hours per day, early")
        change.result = .waiting(3)
        #expect(HomeUsageText.result(change) == "3 of 7 days" && HomeUsageText.resultNote(change) == nil)
        change.result = .full(nil)
        #expect(HomeUsageText.result(change) == "No Clear Change")
    }

    // MARK: What's beside the report (C5a, C13)

    @Test @MainActor func aSecondTapOnTheChartShowsAllTogether() async throws {
        let home = home { $0 > 20 ? 23 : $0 > 10 ? 22 : 21 }, usage = home.usage(.month)
        func report(_ changes: HomeUsageChanges) -> HomeUsageReport { HomeUsageReport(usage, kinds: [.lights], heartbeat: UsageHeartbeat(), firstDay: nil, changes: changes) }
        let two = report(changes(home, [("A", 20), ("B", 10)])), one = report(changes(home, [("A", 20)])), none = report(.none), model = HomeUsageModel()
        model.tapChart(two, isWide: true)
        #expect(model.shownChanges(two) == .list)
        let first = two.changes.rows[0].id
        model.beside = .change(first)
        #expect(model.shownChanges(two) == .change(first))
        // From one of several back to the list, then away.
        model.tapChart(two, isWide: true)
        #expect(model.shownChanges(two) == .list)
        model.tapChart(two, isWide: true)
        #expect(model.beside == nil)
        // The only one opens itself.
        model.tapChart(one, isWide: true)
        #expect(model.shownChanges(one) == .change(one.changes.rows[0].id))
        model.selection.kind = .doors
        #expect(model.beside == nil)
        // Without any it's the Lights page.
        model.tapChart(none, isWide: true)
        #expect(model.selection.kind == .lights && model.shownChanges(none) == nil)
        model.tapChart(two, isWide: false)
        #expect(model.openChanges == .list)
        model.tapChart(one, isWide: false)
        #expect(model.openChanges == .change(one.changes.rows[0].id))
    }

    @Test @MainActor func usageWaitsUntilItsTabIsShown() {
        let tabs = HomeTabs()
        #expect(tabs.selected == .rooms && !tabs.hasOpenedUsage)
        tabs.selected = .usage
        tabs.selected = .rooms
        #expect(tabs.hasOpenedUsage)
    }
}
