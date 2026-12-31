import Foundation
import Testing
@testable import HomeApp

/// F31 - Light Trends: the bars, the change and the automations on them, with made-up lights.
struct HomeUsageTrendTests {
    private typealias Home = HomeUsageTests.Home
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }

    /// This many days before noon on Mar 8, whose last full day is Mar 7.
    private func day(_ back: Int, _ hour: Double, now: Date? = nil) -> Date {
        let calendar = HomeUsageTests.calendar(), start = calendar.startOfDay(for: now ?? date(3, 8, 12))
        let day = calendar.date(byAdding: .day, value: -back, to: start)!
        return calendar.date(byAdding: .minute, value: Int(hour * 60), to: day)!
    }

    /// A lamp in a room that's in use from 6 to 8 PM. `on` says until when it's on from 6, by how
    /// many days ago.
    private func home(recorded: Int, now: Date? = nil, sensor: Bool = true, gaps: Set<Int> = [], _ on: (Int) -> Double) -> Home {
        var home = Home()
        if let now { home.now = now }
        let days = (1...recorded).filter { !gaps.contains($0) }
        let known = days.reversed().map { day($0, 0, now: now)..<day($0 - 1, 0, now: now) }
        home.record("lamp", days.reversed().map { day($0, 18, now: now)..<day($0, on($0), now: now) }, recorded: known)
        home.device("lamp")
        if sensor {
            home.record("sensor", what: "occupancy", kind: "occupancySensor", days.reversed().map { day($0, 18, now: now)..<day($0, 20, now: now) }, recorded: known)
        }
        return home
    }

    private func trend(_ home: Home, _ range: HomeUsageRange, _ automations: [HomeUsageAutomation] = [], _ changes: UsageAutomations = .init(), firstDay: Date? = nil) throws -> HomeUsageTrend {
        let usage = home.usage(range)
        return try #require(HomeUsageTrend.make(.lights, usage, changes: HomeUsageChanges(usage, sleeps: [:], automations: automations, marks: changes), firstDay: firstDay))
    }

    private func automation(_ name: String, id: String? = nil, _ services: Set<String> = ["lamp"]) -> HomeUsageAutomation {
        .init(id: id ?? name, name: name, room: .init(id: "Den", name: "Den"), symbol: "clock", services: services)
    }

    private func changes(_ marks: [(name: String, mark: AutomationMark)]) -> UsageAutomations {
        UsageAutomations(entries: marks.enumerated().map { .init(id: "\($0.offset)", key: UsageID.automation($0.element.name), marks: [$0.element.mark]) })
    }

    private func at(_ back: Int, _ hour: Double = 12, now: Date? = nil) -> Int { Int(day(back, hour, now: now).timeIntervalSince1970) }

    // MARK: Bars (L3, L4, L7)

    @Test(arguments: HomeUsageRange.allCases)
    func vacantAndOccupiedAddUpToAll(_ range: HomeUsageRange) throws {
        let home = home(recorded: 2 * range.days) { 21 + Double($0 % 5) / 2 }
        let trend = try trend(home, range), usage = home.usage(range)
        #expect(trend.parts.map(\.part) == [.vacant, .occupied])
        #expect(trend.bars.map(\.days) == usage.barSpans && trend.bars.count == (range == .quarter ? 13 : range.days))
        for bar in trend.bars {
            let all = try #require(usage.perDay(usage.entries, .all, bar.days, counted: false)), values = try #require(bar.values)
            #expect(abs(values[0] + values[1] - all) < 0.01)
            #expect(abs(values[1] - 2 * 3600) < 0.01)
        }
        // The overview's bars are the same days and add up to the same.
        let report = HomeUsageReport(usage, kinds: [.lights], heartbeat: UsageHeartbeat(), firstDay: nil)
        #expect(zip(report.kinds[0].bars, trend.bars).allSatisfy { abs(($0.value ?? 0) - ($1.values?.reduce(0, +) ?? 0)) < 0.01 && $0.days == $1.days })
        #expect(report.trends[.lights] == trend)
    }

    @Test func withoutASensorItsAllInOne() throws {
        let trend = try trend(home(recorded: 60, sensor: false) { _ in 21 }, .month)
        #expect(trend.parts == [.init(part: .all, perDay: 3 * 3600, trend: nil)] && trend.trend == nil)
        #expect(trend.bars.allSatisfy { $0.values == [3 * 3600] })
    }

    @Test func aLightWithoutASensorIsLeftOut() throws {
        var home = home(recorded: 60) { _ in 21 }
        home.record("porch", room: "Porch", (1...60).reversed().map { day($0, 0)..<day($0, 12) }, recorded: [day(60, 0)..<day(0, 0)])
        home.device("porch", room: "Porch")
        let trend = try trend(home, .month)
        #expect(trend.parts.map(\.perDay) == [3600, 2 * 3600])
        // With that room picked there's nothing to split.
        home.devices.removeFirst()
        #expect(try self.trend(home, .month).parts.map(\.part) == [.all])
    }

    @Test func daysNotRecordedAreHatchedAndNotCounted() throws {
        let trend = try trend(home(recorded: 60, gaps: [3, 10]) { _ in 21 }, .month)
        #expect(trend.bars.indices.filter { trend.bars[$0].values == nil } == [20, 27] && trend.bars.allSatisfy { !$0.isPending })
        #expect(trend.parts.map(\.perDay) == [3600, 2 * 3600])
        let bar = trend.bars[27]
        #expect(HomeUsageText.spoken(bar, [.vacant, .occupied], [0, 1], .lights) == "Not recorded")
    }

    @Test func aDayTheClocksChangeIsLikeAnyOther() throws {
        // They go forward on Mar 14 and back on Nov 7.
        for now in [date(3, 20, 12), date(11, 15, 12)] {
            let home = home(recorded: 60, now: now) { _ in 21 }
            let trend = try trend(home, .month, [automation("A")], changes([("A", AutomationMark(at: at(9, 23.5, now: now)))]))
            #expect(trend.bars.allSatisfy { bar in bar.values.map { abs($0[0] - 3600) < 0.01 && abs($0[1] - 7200) < 0.01 } == true })
            #expect(trend.parts.allSatisfy { $0.trend == nil })
            // Late in its day, it's still that day.
            #expect(trend.marks.map(\.date) == [day(9, 0, now: now)])
        }
    }

    // MARK: The last 7 days (F50, E6)

    @Test func theLastWeekIsComparedWithTheAverage() throws {
        // Vacant for 3 hours until 10 days ago, then 1.
        let home = home(recorded: 180) { $0 > 10 ? 23 : 21 }
        for (range, perDay, by) in [(HomeUsageRange.week, 3600.0, 3600 - 15.0 / 7 * 3600), (.month, 8400, -4800), (.quarter, 10_000, -6400)] {
            let trend = try trend(home, range)
            #expect(abs((trend.parts[0].perDay ?? 0) - perDay) < 0.01 && abs((trend.parts[0].trend ?? 0) - by) < 0.01, "\(range)")
            // Occupied is as it was, so all of it changed by as much.
            #expect(trend.parts[1].trend == nil && abs((trend.trend ?? 0) - by) < 0.01)
        }
    }

    @Test func aFewMinutesSayNothing() throws {
        #expect(try trend(home(recorded: 60) { $0 > 10 ? 21.06 : 21 }, .month).parts.allSatisfy { $0.trend == nil })
        #expect(HomeUsageText.change(-3360, .lights) == "▼ 56 min")
        #expect(HomeUsageText.spokenTrend(-3360, .month, .lights) == "Last 7 days 56 minutes less than average")
        #expect(HomeUsageText.spokenTrend(3600, .week, .lights) == "1 hour more than the 7 days before")
    }

    @Test func beforeTwoWeeksThereIsNothingToCompare() throws {
        let early = home(recorded: 13) { $0 > 7 ? 23 : 21 }
        for range in HomeUsageRange.allCases { #expect(try trend(early, range, firstDay: day(13, 0)).parts.allSatisfy { $0.trend == nil }, "\(range)") }
        #expect(try abs((trend(early, .month).parts[0].perDay ?? 0) - (6.0 * 3 + 7) / 13 * 3600) < 0.01)
        let ready = home(recorded: 14) { $0 > 7 ? 23 : 21 }
        #expect(try trend(ready, .month, firstDay: day(14, 0)).parts[0].trend == -3600)
        #expect(try trend(ready, .week, firstDay: day(14, 0)).parts[0].trend == -7200)
    }

    @Test func daysNotRecordedArePassedOver() throws {
        let trend = try trend(home(recorded: 60, gaps: [1, 2, 3]) { $0 > 10 ? 23 : 21 }, .month), average = (20.0 * 3 + 7) / 27 * 3600
        #expect(abs((trend.parts[0].perDay ?? 0) - average) < 0.01 && abs((trend.parts[0].trend ?? 0) - (3600 - average)) < 0.01)
    }

    // MARK: Left On and a day picked (F50, E4, E5)

    /// Two rooms: the Den's lamp and strip, and a lamp in the Attic that was left on once, 5 days ago.
    private func twoRooms() -> Home {
        var home = home(recorded: 60) { _ in 21 }
        let known = (1...60).reversed().map { day($0, 0)..<day($0 - 1, 0) }
        home.record("strip", (1...60).reversed().map { day($0, 18)..<day($0, 22) }, recorded: known)
        home.device("strip")
        home.record("attic", room: "Attic", [day(5, 9)..<day(5, 12)], recorded: known)
        home.device("attic", room: "Attic")
        home.record("atticSensor", room: "Attic", what: "occupancy", kind: "occupancySensor", [day(5, 9)..<day(5, 10)], recorded: known)
        return home
    }

    @Test(arguments: HomeUsageRange.allCases)
    func theRoomsMakeUpTheNumber(_ range: HomeUsageRange) throws {
        let usage = twoRooms().usage(range), trend = try #require(HomeUsageTrend.make(.lights, usage)), list = HomeUsageLightList(usage, .all, .vacant)
        #expect(list.rooms.map(\.room.name) == ["Den", "Attic"] && list.rooms[0].lights.map(\.device.name) == ["strip", "lamp"])
        #expect(list.rooms[0].perDay == 1.5 * 3600)
        // The average light over every room is the number on top.
        #expect(abs((list.rooms[0].perDay * 2 + list.rooms[1].perDay) / 3 - (trend.parts[0].perDay ?? 0)) < 0.01)
        for (hours, perDay) in list.rooms.map({ ($0.hours, $0.perDay) }) + list.lights.map({ ($0.hours, $0.perDay) }) {
            #expect(abs(hours.compactMap(\.self).reduce(0, +) - perDay) < 0.01)
        }
        #expect(list.rooms[0].hours[20] == 3600 && list.rooms[0].hours[21] == 1800 && list.most == 3600)
    }

    /// A room's own page has the numbers of its row, over its days too.
    @Test func aRoomsPageIsItsRow() throws {
        let usage = twoRooms().usage(.month), all = HomeUsageLightList(usage, .all, .vacant), den = try #require(all.rooms.first)
        let entries = usage.entries(.lights).filter { $0.device.roomID == den.id }, trend = try #require(HomeUsageTrend.make(entries, usage))
        #expect(HomeUsageLightList(usage, .all, .vacant, room: den.id).rooms == [den] && entries.count == 2)
        #expect(abs((trend.parts[0].perDay ?? 0) - den.perDay) < 0.01)
        #expect(try #require(HomeUsageTrend.make(.lights, usage)).bars.map(\.start) == trend.bars.map(\.start))
    }

    /// One light listed has nothing to open: the row is that light's, also beside one that was never on.
    @Test func aRoomWithOneLightListedIsThatLight() throws {
        var home = twoRooms()
        home.record("spare", room: "Attic", [], recorded: (1...60).reversed().map { day($0, 0)..<day($0 - 1, 0) })
        home.device("spare", room: "Attic")
        let list = HomeUsageLightList(home.usage(.month), .all, .vacant), den = try #require(list.rooms.first), attic = try #require(list.rooms.last)
        #expect(den.only == nil && attic.only?.device.name == "attic")
        #expect(attic.perDay == attic.only?.perDay && attic.trend == attic.only?.trend && attic.hours == attic.only?.hours)
        #expect(abs(attic.perDay - 2.0 / 30 * 3600) < 0.01)
    }

    @Test func aPickedDayListsOnlyItsOwn() throws {
        let usage = twoRooms().usage(.month), trend = try #require(HomeUsageTrend.make(.lights, usage))
        for index in [25, 26] {
            let bar = trend.bars[index], list = HomeUsageLightList(usage, .all, .vacant, days: bar.days)
            #expect(trend.bar(bar.start) == index)
            // Five days ago is the 26th of 30.
            #expect(list.rooms.map(\.room.name) == (index == 25 ? ["Attic", "Den"] : ["Den"]))
            #expect(list.rooms.allSatisfy { $0.trend == nil && $0.lights.allSatisfy { $0.trend == nil } })
            let all = usage.entries.compactMap { usage.perDay([$0], .vacant, bar.days, counted: false) }
            #expect(abs(all.reduce(0, +) / 3 - (bar.values?[0] ?? 0)) < 0.01)
        }
        #expect(trend.bar(nil) == nil && trend.bar(day(200, 0)) == nil)
        #expect(HomeUsageText.picked(trend.bars[25], HomeUsageTests.calendar()) == "Wed, Mar 3")
        // One that wasn't recorded can't be picked.
        let gap = try self.trend(home(recorded: 60, gaps: [3]) { _ in 21 }, .month)
        #expect(gap.bar(gap.bars[27].start) == nil)
    }

    @Test func aLightHasATrendOfItsOwn() throws {
        let usage = twoRooms().usage(.month), entry = try #require(usage.entries.first { $0.device.name == "strip" })
        let trend = try #require(HomeUsageTrend.make([entry], usage))
        #expect(trend.parts.map(\.perDay) == [2 * 3600, 2 * 3600] && trend.bars.allSatisfy { $0.values == [2 * 3600, 2 * 3600] })
        #expect(usage.hours([entry], .occupied, usage.shown)[18] == 3600 && usage.hours([entry], .vacant, usage.shown)[18] == 0)
    }

    // MARK: Automations (M4, M7, M8)

    @Test func aMarkIsForAnAutomationThatSetsALightHere() throws {
        let home = home(recorded: 60) { _ in 21 }
        let marks = changes([("A", AutomationMark(at: at(10))), ("B", AutomationMark(at: at(5))), ("Old", AutomationMark(at: at(40))), ("Today", AutomationMark(at: at(0))),
                             ("Gone", AutomationMark(at: at(8)))])
        let trend = try trend(home, .month, [automation("a "), automation("B", ["fan"]), automation("Old"), automation("Today")], marks)
        #expect(trend.marks.map(\.automation.name) == ["a "])
        #expect(trend.marks.first?.date == day(10, 0) && HomeUsageText.when(trend.marks[0], HomeUsageTests.calendar()) == "Added February 26")
    }

    @Test func aNameTwoShareMatchesNeither() throws {
        let home = home(recorded: 60) { _ in 21 }, mark = AutomationMark(at: at(10))
        #expect(try trend(home, .month, [automation("A", id: "1"), automation("a", id: "2")], changes([("A", mark)])).marks.isEmpty)
        #expect(try trend(home, .month, [automation("A")], changes([("A", mark), ("A", mark)])).marks.isEmpty)
        // One automation listed by two rooms is one.
        var den = RoomSnapshot(id: "Den", name: "Den", sensors: [], scenes: [], lights: [], air: [], media: []), attic = den
        attic.id = "Attic"
        den.automations = [RoomAutomation(id: "1", name: "A", isEnabled: true, group: .time, actions: [])]
        attic.automations = [RoomAutomation(id: "1", name: "A", isEnabled: true, group: .time, actions: [.init(channelID: "lamp", targetName: "Lamp")])]
        let made = HomeUsageAutomation.make([den, attic]) { _ in { _ in ("clock", nil, nil) } }
        #expect(made.count == 1 && made[0].room.id == "Attic" && made[0].services == ["lamp"])
    }

    // MARK: Drawing (M5)

    @Test func marksTooCloseToTapApartAreOne() {
        func groups(_ positions: [CGFloat]) -> [Range<Int>] { HomeUsageTrend.groups(positions, least: 44).map(\.marks) }
        #expect(groups([]) == [])
        #expect(groups([50, 94, 200]) == [0..<1, 1..<2, 2..<3])
        #expect(groups([50, 93, 200]) == [0..<2, 2..<3])
        // Joined, two are drawn between them, so they stay clear of the one before.
        #expect(groups([50, 100, 110]) == [0..<1, 1..<3])
        #expect(groups([50, 98, 100, 130]) == [0..<1, 1..<4])
        let all = HomeUsageTrend.groups([10, 60, 100, 130, 180, 260, 300], least: 44)
        #expect(zip(all, all.dropFirst()).allSatisfy { $1.position - $0.position >= 44 })
    }

    @Test func aDaysPlaceIsWithinItsBar() throws {
        let trend = try trend(home(recorded: 180) { _ in 21 }, .quarter)
        // The first week is a day short, and as wide as the others.
        #expect(trend.bars[0].days.count == 6)
        #expect(trend.position(90) == 0.5 / 6 / 13 && abs(trend.position(179) - (12 + 6.5 / 7) / 13) < 1e-9)
    }

    // MARK: Words (M6)

    @Test func whatChangedIsSaid() {
        let calendar = HomeUsageTests.calendar(), evening = AutomationHours(from: 1080, to: 1380), half = AutomationHours(from: 1110, to: 1380)
        func text(_ changed: [AutomationPart]?, _ before: AutomationHours? = nil, _ after: AutomationHours? = nil) -> String? {
            HomeUsageText.changed(AutomationMark(at: 0, changed: changed, before: before, after: after), calendar)?.replacing("\u{202F}", with: " ")
        }
        #expect(text(nil) == nil)
        #expect(text([.hours], evening, .allDay) == "Now runs all day. Before, 6 PM to 11 PM.")
        #expect(text([.hours], .allDay, half) == "Now runs 6:30 PM to 11 PM. Before, all day.")
        #expect(text([.hours]) == "Hours changed")
        #expect(text([.start]) == "What starts it changed")
        #expect(text([.conditions, .sets]) == "Conditions and what it sets changed")
        #expect(text([.hours, .days], evening, .allDay) == "Now runs all day. Before, 6 PM to 11 PM. Days also changed.")
    }

    @Test func theAmountsInAPopoverAddUp() {
        // 1 h 53.6 min and 20.6 min read as 1 h 54 and 21, so the change is between those.
        #expect(HomeUsageText.change(from: 6816, to: 1236, .lights) == "▼ 1 h 33 min")
        #expect(HomeUsageText.spokenChange(from: 6816, to: 1236, .lights) == "down 1 hour, 33 minutes")
    }

    // MARK: The report

    @Test func aNewMarkIsAnotherReport() {
        let usage = home(recorded: 60) { _ in 21 }.usage(.month)
        func report(_ marks: UsageAutomations) -> HomeUsageReport {
            HomeUsageReport(usage, kinds: [.lights], heartbeat: UsageHeartbeat(), firstDay: nil,
                            changes: HomeUsageChanges(usage, sleeps: [:], automations: [automation("A")], marks: marks))
        }
        let first = report(.init())
        #expect(first.updated(to: report(.init())).id == first.id)
        #expect(first.updated(to: report(changes([("A", AutomationMark(at: at(10)))]))).id != first.id)
    }

    @Test @MainActor func theSampleHomeHasEachResult() async throws {
        let stores = [SampleHomeStore()] + SampleHomeStore.otherRooms().map { SampleHomeStore(room: $0) }
        let automations = HomeUsageAutomation.make(stores.compactMap(\.room)) { _ in { ($0.group.systemImage, nil, nil) } }
        guard case .report(let report) = await SampleUsage.library().homeUsage(HomeUsageTests.sampleDevices(), range: .quarter, automations: automations) else {
            throw CocoaError(.coderValueNotFound)
        }
        let trend = try #require(report.trends[.lights])
        #expect(trend.marks.map(\.automation.name) == ["Room Empty", "Office Off When Vacant", "Kitchen Off When Vacant", "Office On When Occupied", "Kitchen On When Occupied"])
        let results = Dictionary(uniqueKeysWithValues: report.changes.rows.map { ($0.marks[0].automation.name, $0.result) })
        #expect(results["Room Empty"].map { if case .full(let by?) = $0 { by < 0 } else { false } } == true)
        #expect(results["Kitchen Off When Vacant"].map { if case .full(let by?) = $0 { by < 0 } else { false } } == true)
        #expect(results["Office Off When Vacant"] == .full(nil))
        #expect(results["Office On When Occupied"].map { if case .early(let by?) = $0 { by > 0 } else { false } } == true)
        #expect(results["Kitchen On When Occupied"] == .waiting(2))
        // A change says the same on every range it's in.
        for range in [HomeUsageRange.week, .month] {
            guard case .report(let other) = await SampleUsage.library().homeUsage(HomeUsageTests.sampleDevices(), range: range, automations: automations) else { throw CocoaError(.coderValueNotFound) }
            #expect(other.changes.rows.count == (range == .week ? 2 : 3))
            for change in other.changes.rows {
                let same = try #require(report.changes[change.id])
                #expect(change.result == same.result && change.bars == same.bars && change.lights == same.lights && change.from == same.from)
            }
        }
        #expect(trend.parts[0].trend.map { $0 < 0 } == true)
    }
}
