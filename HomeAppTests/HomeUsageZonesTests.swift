import Foundation
import Testing
@testable import HomeApp

/// Zones, and all rooms as one card, on the Air page (F36, Z1 to Z5 and A1 to A6), with made-up
/// devices and times.
struct HomeUsageZonesTests {
    private typealias Home = HomeUsageTests.Home

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    /// The week shown is Monday, Mar 1 to Sunday, Mar 7, 2027, and it's noon on Monday.
    private var all: [Range<Date>] { [date(2, 22)..<date(3, 8, 12)] }
    private var shown: Range<Date> { date(3, 1)..<date(3, 8) }
    private let us = Locale(identifier: "en_US")

    private func every(_ from: Int, _ to: Int, _ days: ClosedRange<Int> = 1...7) -> [Range<Date>] { days.map { date(3, $0, from)..<date(3, $0, to) } }

    private func add(_ home: inout Home, _ id: String, _ kind: String, of accessory: String?) {
        if !home.identities.contains(where: { $0.service == id }) {
            home.identities.append(UsageServiceIdentity(service: id, accessory: accessory ?? id, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
        }
    }

    /// A rating held for these times; `accessory` is what it's part of.
    private func rate(_ home: inout Home, _ id: String, _ zone: Double, of accessory: String? = nil, room: String = "Den", during when: [Range<Date>]) {
        add(&home, id, "airQualitySensor", of: accessory)
        for range in when {
            let from = home.second(range.lowerBound), to = home.second(range.upperBound)
            home.blocks.append(UsageID.home(id), "airQuality", from: from, to: to, value: zone, changed: true, app: nil)
            for block in UsageBlock.index(at: from)...UsageBlock.index(at: to - 1) { home.blocks.setRoom(UsageID.home(room), of: UsageID.home(id), at: block * UsageBlock.seconds) }
        }
    }

    /// 5-minute averages, by day and hour; nil has none.
    private func measure(_ home: inout Home, _ id: String, _ what: String, kind: String, of accessory: String? = nil, room: String, _ value: (_ day: Int, _ hour: Int) -> Double?) {
        add(&home, id, kind, of: accessory)
        for at in stride(from: home.second(shown.lowerBound), to: home.second(shown.upperBound), by: 300) {
            let parts = home.calendar.dateComponents([.day, .hour], from: Date(timeIntervalSince1970: TimeInterval(at)))
            guard let value = value(parts.day!, parts.hour!) else { continue }
            home.blocks.setAverage(UsageID.home(id), what, at: at, value)
            home.blocks.setRoom(UsageID.home(room), of: UsageID.home(id), at: at)
        }
    }

    private func damp(_ home: inout Home, _ room: String, _ value: (_ day: Int, _ hour: Int) -> Double?) {
        measure(&home, "damp \(room)", "humidity", kind: "humiditySensor", room: room, value)
    }

    private func purifier(_ home: inout Home, _ id: String = "purifier", on: [Range<Date>], running: [Range<Date>]? = nil, room: String = "Den") {
        home.record(id, room: room, what: "active", kind: "purifier", on, recorded: all)
        home.device(id, .air, subject: .purifier, room: room)
        let identities = home.identities
        if let running { home.record(id, room: room, what: "purifierActivity", kind: "purifier", values: (2, 1), running, recorded: all) }
        home.identities = identities
    }

    private func isNear(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
    private func amount(_ square: HomeUsage.Square) -> Double? { if case .amount(let value) = square { value } else { nil } }
    private func hours(_ line: [Double?]) -> [Int] { line.enumerated().filter { $0.element != nil }.map(\.offset) }
    private func shares(_ column: HomeUsageReadingChart.Column) -> HomeUsageZoneShares? { if case .shares(let shares) = column { shares } else { nil } }
    private func zones(_ usage: HomeUsage, _ states: HomeUsageReadingStates = [:]) throws -> HomeUsageReadingChart { try #require(usage.chart(.zones, states)) }
    private func combined(_ usage: HomeUsage, _ reading: HomeUsageReading = .humidity, _ states: HomeUsageReadingStates = [:]) throws -> HomeUsageReadingChart {
        try #require(usage.chart(reading, states, isCombined: true))
    }

    // MARK: Zones (Z1 to Z5)

    @Test func quickFlipsAddUpByHowLongEachLasted() throws {
        var home = Home()
        purifier(&home, on: all)
        // Good for 40 seconds and Poor for 20, over and over from 9 to 10, and Good all of the next hour.
        for minute in 0..<60 {
            let start = date(3, 2, 9, minute)
            rate(&home, "air", 2, of: "purifier", during: [start..<start.addingTimeInterval(40)])
            rate(&home, "air", 5, of: "purifier", during: [start.addingTimeInterval(40)..<start.addingTimeInterval(60)])
        }
        rate(&home, "air", 2, of: "purifier", during: [date(3, 2, 10)..<date(3, 2, 11)])
        let usage = home.usage(room: "Den"), chart = try zones(usage), nine = try #require(shares(chart.columns[9]))
        #expect(isNear(nine[.good], 2 / 3.0) && isNear(nine[.poor], 1 / 3.0) && nine[.excellent] == 0)
        #expect(isNear(chart.line[9], 200 / 3.0) && isNear(chart.line[10], 100) && isNear(chart.average, 250 / 3.0))
        #expect(chart.zones == [.good, .poor])
        #expect(HomeUsageText.shares(try #require(chart.shares), of: chart.zones, us).map(\.share) == ["83%", "17%"])
        #expect(HomeUsageText.value(try #require(chart.average), .zones, us) == "83%\u{00A0}good" && HomeUsageText.spokenAverage(chart, us) == "83% good or better")
        // Only 9 and 10 have a reading; the rest is hatched, never 0.
        #expect(hours(chart.line) == [9, 10] && chart.columns[8] == .none(.notRecorded))
        #expect(HomeUsageText.value(usage.moment(8, in: chart), us) == "Not recorded")
    }

    @Test func onlyTimeOnLessItsFirstFiveMinutesCounts() throws {
        var home = Home()
        // On from 9:02 to 9:33. Off and just started it says Poor.
        purifier(&home, on: [date(3, 2, 9, 2)..<date(3, 2, 9, 33)], running: [])
        rate(&home, "air", 5, of: "purifier", during: [date(3, 1)..<date(3, 2, 9, 7)])
        rate(&home, "air", 2, of: "purifier", during: [date(3, 2, 9, 7)..<date(3, 2, 9, 33)])
        rate(&home, "air", 5, of: "purifier", during: [date(3, 2, 9, 33)..<date(3, 8)])
        let usage = home.usage(room: "Den"), chart = try zones(usage), known = try #require(usage.readings?.rooms.first?.zones?.known)
        // Its fan never ran, and it counts all the same (Q0).
        #expect(known.reduce(0, +) == 26 * 60 && hours(chart.line) == [9] && isNear(chart.average, 100) && chart.zones == [.good])
        let off = usage.moment(3, in: chart)
        #expect(chart.columns[3] == .none(.notRecorded) && HomeUsageText.value(off, us) == "Purifier off" && off.zones == nil)
        #expect(HomeUsageText.off(usage.moment(9, in: chart)) == "Purifier off on 6 of 7 days")
        // On for five minutes only is nothing.
        var short = Home()
        purifier(&short, on: [date(3, 2, 9)..<date(3, 2, 9, 5)])
        rate(&short, "air", 2, of: "purifier", during: [shown])
        #expect(short.usage(room: "Den").readings == nil)
    }

    @Test func anUnknownRatingIsntAZone() throws {
        var home = Home()
        purifier(&home, on: all)
        rate(&home, "air", 0, of: "purifier", during: every(0, 6) + every(8, 24))
        rate(&home, "air", 3, of: "purifier", during: every(6, 7))
        rate(&home, "air", 1, of: "purifier", during: every(7, 8))
        let chart = try zones(home.usage(room: "Den"))
        #expect(chart.zones == [.excellent, .fair] && isNear(chart.average, 50) && hours(chart.line) == [6, 7] && chart.columns[12] == .none(.notRecorded))
        // Only unknown is no reading at all.
        var never = Home()
        purifier(&never, on: all)
        rate(&never, "air", 0, of: "purifier", during: [shown])
        #expect(never.usage(room: "Den").readings == nil)
    }

    @Test func aSensorThatIsntAPurifiersAlwaysCounts() throws {
        var home = Home()
        purifier(&home, on: every(6, 18), running: every(6, 18))
        rate(&home, "own", 4, during: [shown])
        let usage = home.usage(room: "Den"), chart = try zones(usage)
        #expect(hours(chart.line).count == 24 && chart.average == 0 && chart.zones == [.inferior] && HomeUsageText.off(usage.moment(3, in: chart)) == nil)
        // Fan Off has the hours it's off, though it's never idle.
        #expect(chart.lanes[0].row.choices(.zones) == [true, false] && chart.lanes[0].row.choices(.airQuality) == [true])
        #expect(try hours(zones(usage, [.purifier: false]).line) == Array(0..<6) + Array(18..<24))
    }

    @Test func twoDevicesInARoomDontCountTimeTwice() throws {
        var home = Home()
        purifier(&home, "one", on: all)
        purifier(&home, "two", on: all)
        rate(&home, "air one", 2, of: "one", during: [shown])
        // The other disagrees from 6 to 12 only, 20 seconds of each minute.
        for range in every(6, 12) {
            for minute in 0..<360 {
                let start = range.lowerBound.addingTimeInterval(Double(minute) * 60)
                rate(&home, "air two", 5, of: "two", during: [start..<start.addingTimeInterval(20)])
            }
        }
        let usage = home.usage(room: "Den"), chart = try zones(usage), known = try #require(usage.readings?.rooms.first?.zones?.known)
        #expect(known.allSatisfy { $0 == 0 || $0 == 3600 } && known.count { $0 == 3600 } == 7 * 24)
        // Half of a third of the hour is the other's.
        #expect(isNear(chart.line[3], 100) && isNear(chart.line[8], 500 / 6.0))
        #expect(isNear(shares(chart.columns[8])?[.poor], 1 / 6.0))
    }

    @Test func aRoomWithOnlyARatingIsListedAndOpensOnZones() throws {
        var home = Home()
        for (room, poor) in [("Attic", 6), ("Den", 0), ("Study", 12)] {
            purifier(&home, "purifier \(room)", on: all, room: room)
            rate(&home, "air \(room)", 2, of: "purifier \(room)", room: room, during: every(poor, 24))
            if poor > 0 { rate(&home, "air \(room)", 5, of: "purifier \(room)", room: room, during: every(0, poor)) }
        }
        damp(&home, "Den") { _, _ in 40 }
        let usage = home.usage(), rooms = usage.rooms(.zones)
        // The least good first.
        #expect(rooms.map(\.room.name) == ["Study", "Attic", "Den"] && isNear(rooms[0].average, 50) && isNear(rooms[1].average, 75) && isNear(rooms[2].average, 100))
        #expect(HomeUsageText.worst(rooms[0], usage.calendar)?.replacingOccurrences(of: "\u{202F}", with: " ") == "worst at 12 AM" && HomeUsageText.worst(rooms[2], usage.calendar) == nil)
        #expect(usage.readings?.available == [.zones, .humidity])
        // Its own page has the same number and columns, and nothing else to show.
        var study = home
        study.devices = home.devices.filter { $0.room == "Study" }
        let own = study.usage(room: "Study"), chart = try zones(own)
        #expect(own.readings?.available == [.zones] && chart.average == rooms[0].average && chart.columns == rooms[0].columns && chart.line == rooms[0].hours)
    }

    @Test func anIconKeepsItsHoursOverGoodOrBetterForAll() throws {
        var home = Home()
        purifier(&home, on: all, running: every(8, 12, 1...3))
        // Good while the fan runs, Poor in the same hours of the other days.
        rate(&home, "air", 2, of: "purifier", during: every(8, 12, 1...3))
        rate(&home, "air", 5, of: "purifier", during: every(8, 12, 4...7))
        let usage = home.usage(room: "Den"), chart = try zones(usage, [.purifier: true])
        #expect(isNear(chart.average, 100) && isNear(chart.line[9], 100) && isNear(chart.all[9], 300 / 7.0) && chart.shares?[.good] == 1)
        // Poor is still named, at none, and an hour that never matches is blank, not hatched.
        #expect(chart.zones == [.good, .poor] && chart.columns[14] == .none(.unmatched))
        let moment = usage.moment(9, in: chart)
        #expect(moment.when.averaged == 3 && moment.value == chart.line[9] && moment.zones == shares(chart.columns[9]))
    }

    @Test func theKeyAddsUpToTheNumberBesideIt() throws {
        for (good, others) in [([100, 100], [100]), ([333, 333], [167, 167]), ([414, 414], [172]), ([1, 996], [3]), ([5, 0], [995])] {
            var home = Home(), at = date(3, 2)
            purifier(&home, on: all)
            for (zone, tenths) in zip([1.0, 2, 3, 4], good + others) where tenths > 0 {
                let end = at.addingTimeInterval(Double(tenths) * 60)
                rate(&home, "air", zone, of: "purifier", during: [at..<end])
                at = end
            }
            let shares = try #require(try zones(home.usage(room: "Den")).shares), percents = shares.percents
            #expect(percents.reduce(0, +) == 100 && "\(percents[0] + percents[1])%" == HomeUsageText.number(shares.good, .zones, us))
        }
    }

    @Test func aLittleIsntNone() throws {
        var home = Home()
        purifier(&home, on: all)
        rate(&home, "air", 2, of: "purifier", during: [date(3, 2)..<date(3, 3)])
        rate(&home, "air", 5, of: "purifier", during: [date(3, 3)..<date(3, 3, 0, 5)])
        let chart = try zones(home.usage(room: "Den"))
        #expect(HomeUsageText.shares(try #require(chart.shares), of: chart.zones, us).map(\.share) == ["100%", "<1%"])
    }

    // MARK: All rooms as one (A2 to A5)

    @Test func everyRoomCountsTheSameHoweverManyHoursItHas() throws {
        var home = Home()
        purifier(&home, on: all)
        damp(&home, "Den") { _, _ in 60 }
        damp(&home, "Attic") { day, hour in day == 1 && hour < 3 ? 30 : nil }
        home.device("lamp", room: "Attic")
        home.record("lamp", room: "Attic", [], recorded: all)
        let sensors = [HomeUsageSensors(room: HomeUsageRoom(id: "Attic", name: "Attic"), accessories: ["damp Attic"])]
        let usage = home.usage(sensors: sensors), chart = try combined(usage)
        #expect(isNear(chart.average, 45) && isNear(chart.line[1], 45) && isNear(chart.line[9], 60) && chart.matching == nil)
        #expect(HomeUsageText.rooms(chart.rooms) == "Average of 2 rooms")
        // The same number as the list's own, averaged.
        let rooms = usage.rooms(.humidity)
        #expect(chart.average == rooms.reduce(0) { $0 + $1.average } / 2)
        // An hour with fewer rooms says so.
        #expect(HomeUsageText.off(usage.moment(9, in: chart)) == "Average of 1 of 2 rooms" && HomeUsageText.off(usage.moment(1, in: chart)) == nil)
        // It's all rooms' only, and one room's own card isn't it.
        #expect(usage.chart(.humidity) == nil && home.usage(room: "Den").chart(.humidity, isCombined: true) == nil)
    }

    @Test func zonesAreAveragedByRoomToo() throws {
        var home = Home()
        for (room, zone, to) in [("Attic", 1.0, 24), ("Den", 5, 6)] {
            purifier(&home, "purifier \(room)", on: all, room: room)
            rate(&home, "air \(room)", zone, of: "purifier \(room)", room: room, during: every(0, to))
        }
        let usage = home.usage(), chart = try combined(usage, .zones)
        #expect(isNear(chart.average, 50) && isNear(shares(chart.columns[3])?[.poor], 0.5) && isNear(shares(chart.columns[9])?[.excellent], 1) && chart.zones == [.excellent, .poor])
        for hour in 0..<24 {
            let moment = usage.moment(hour, in: chart)
            #expect(moment.value == chart.line[hour] && moment.zones == shares(chart.columns[hour]))
        }
    }

    /// Two rooms whose fans run at some hours, one whose fan always runs, and one without a purifier.
    private var several: Home {
        var home = Home()
        // The Den's fan runs from 8 to 12, the Attic's from 10 to 14 on two days.
        purifier(&home, "purifier Den", on: all, running: every(8, 12), room: "Den")
        purifier(&home, "purifier Attic", on: all, running: every(10, 14, 1...2), room: "Attic")
        purifier(&home, "purifier Study", on: all, running: all, room: "Study")
        damp(&home, "Den") { _, hour in 8..<12 ~= hour ? 30 : 60 }
        damp(&home, "Attic") { day, hour in 10..<14 ~= hour && day < 3 ? 50 : 40 }
        damp(&home, "Study") { _, _ in 90 }
        damp(&home, "Hall") { _, _ in 10 }
        home.record("lamp", room: "Hall", [], recorded: all)
        home.device("lamp", room: "Hall")
        return home
    }
    private var sensors: [HomeUsageSensors] { [HomeUsageSensors(room: HomeUsageRoom(id: "Hall", name: "Hall"), accessories: ["damp Hall"])] }

    @Test func anIconLeavesOutRoomsWithNothingToCompare() throws {
        let usage = several.usage(sensors: sensors), whole = try combined(usage), on = try combined(usage, .humidity, [.purifier: true])
        #expect(whole.rooms == .init(used: 4, of: 4))
        // The Study's fan never stops and the Hall has none, so neither says what a fan does.
        #expect(on.rooms == .init(used: 2, of: 4) && HomeUsageText.rooms(on.rooms) == "Average of 2 of 4 rooms" && isNear(on.average, 40))
        // At each hour both lines are about the rooms with a match there.
        #expect(hours(on.line) == Array(8..<14) && hours(on.all) == hours(on.line))
        #expect(isNear(on.line[8], 30) && isNear(on.all[8], 30) && isNear(on.line[10], 40) && isNear(on.all[10], (30 + 300 / 7.0) / 2))
        #expect(isNear(on.line[13], 50) && isNear(on.all[13], 300 / 7.0))
        // Off is the other hours of the same rooms.
        let off = try combined(usage, .humidity, [.purifier: false])
        #expect(off.rooms == on.rooms && isNear(off.line[3], 50) && isNear(off.line[9], 40))
        // No room matches at 3, which isn't a missing recording.
        let three = usage.moment(3, in: on)
        #expect(three.value == nil && three.lines.isEmpty && HomeUsageText.when(three, usage.calendar) == "No days match at this hour" && on.lanes[0].strip.squares[3] == .unmatched)
    }

    @Test func anHourTheDeviceWasntRecordedIsntAnother() throws {
        // The Den's fan runs from 8 to 12 and is recorded all day. The Study's always runs, and the
        // Loft always has someone, but nothing says so from 0 to 6, while the air is still measured.
        var home = Home()
        for room in ["Den", "Study"] { damp(&home, room) { _, _ in 50 } }
        let known = every(6, 24)
        home.record("purifier Den", room: "Den", what: "purifierActivity", kind: "purifier", values: (2, 1), every(8, 12), recorded: all)
        home.record("purifier Study", room: "Study", what: "purifierActivity", kind: "purifier", values: (2, 1), known, recorded: known)
        home.record("someone Den", room: "Den", what: "occupancy", kind: "occupancySensor", every(10, 14), recorded: all)
        home.record("someone Study", room: "Study", what: "occupancy", kind: "occupancySensor", known, recorded: known)
        for room in ["Den", "Study"] { home.device("purifier \(room)", .air, subject: .purifier, room: room) }
        let usage = home.usage()
        #expect(try combined(usage).rooms == .init(used: 2, of: 2))
        for states in [[.purifier: true], [.inUse: true], [.purifier: true, .inUse: true]] as [HomeUsageReadingStates] {
            let chart = try combined(usage, .humidity, states)
            #expect(chart.lanes.count { $0.state == true } == states.count && chart.rooms == .init(used: 1, of: 2), "\(states)")
        }
        // Known not to run in one of those hours, the Study has something to compare.
        var more = home
        more.record("purifier Study", room: "Study", what: "purifierActivity", kind: "purifier", values: (2, 1), [], recorded: [date(3, 2, 2)..<date(3, 2, 3)])
        more.identities = home.identities
        #expect(try combined(more.usage(), .humidity, [.purifier: true]).rooms == .init(used: 2, of: 2))
        // But not with both icons, since nobody knows whether someone was there.
        #expect(try combined(more.usage(), .humidity, [.purifier: true, .inUse: true]).rooms == .init(used: 1, of: 2))
    }

    @Test func noRoomLeftSaysSo() throws {
        var home = Home()
        for room in ["Den", "Study"] {
            purifier(&home, "purifier \(room)", on: all, running: all, room: room)
            damp(&home, room) { _, _ in 50 }
        }
        let usage = home.usage(), on = try combined(usage, .humidity, [.purifier: true]), off = try combined(usage, .humidity, [.purifier: false])
        // The fans always run: hours match, and there are none to compare them with.
        #expect(on.average == nil && on.rooms == .init(used: 0, of: 2) && HomeUsageText.none(on) == "No rooms to compare" && HomeUsageText.rooms(on.rooms) == nil)
        #expect(HomeUsageText.none(off) == "No hours match" && off.line.allSatisfy { $0 == nil } && off.all.allSatisfy { $0 == nil })
        #expect(HomeUsageText.when(usage.moment(3, in: on), usage.calendar) == "No rooms to compare")
        // The icon is still there to clear, with nothing in its row.
        #expect(on.lanes.map(\.row.kind) == [.purifier] && on.lanes[0].state == true && on.lanes[0].strip.squares.allSatisfy { $0 == .unmatched })
    }

    @Test func aRowIsTheAverageOfTheRoomsWithTheDevice() throws {
        let usage = several.usage(sensors: sensors), chart = try combined(usage), lane = try #require(chart.lanes.first)
        // At 11 three fans run: all week, two days of seven, and all week. The Hall has none.
        #expect(chart.lanes.map(\.row.kind) == [.purifier] && isNear(amount(lane.strip.squares[11]), (3600 + 3600 * 2 / 7.0 + 3600) / 3))
        let line = try #require(usage.moment(11, in: chart).lines.first)
        #expect(line.amount == amount(lane.strip.squares[11]) && HomeUsageText.value(line) == "Fan on 46 min")
        // A room with the device and not the reading isn't in it.
        var more = several
        purifier(&more, "purifier Loft", on: all, running: [], room: "Loft")
        #expect(try combined(more.usage(sensors: sensors)).lanes == chart.lanes)
    }

    @Test func heatingIsTheHomesInEveryRoom() throws {
        var home = several
        home.record("stat", room: "Den", what: "heatingCooling", kind: "thermostat", every(5, 6), recorded: all)
        home.device("stat", .heating, subject: .thermostat, room: "Den")
        let usage = home.usage(sensors: sensors), chart = try combined(usage), lane = try #require(chart.lanes.first { $0.row.kind == .heating })
        #expect(lane.row.isHome && amount(lane.strip.squares[5]) == 3600 && lane.strip.squares[6] == .nothing)
        // So its icon has every room, also those without a thermostat.
        let on = try combined(usage, .humidity, [.heating: true])
        #expect(on.rooms == .init(used: 4, of: 4) && hours(on.line) == [5])
        let line = try #require(usage.moment(5, in: on).lines.first { $0.row.kind == .heating })
        #expect(HomeUsageText.name(line) == "Home heating" && HomeUsageText.value(line) == "On 60 min")
    }

    @Test func purifiersThatAreOffAreAGapInTheAverage() throws {
        var home = Home()
        for (room, from) in [("Den", 6), ("Study", 12)] {
            purifier(&home, "purifier \(room)", on: every(from, 24), running: [], room: room)
            measure(&home, "air \(room)", "pm25", kind: "airQualitySensor", of: "purifier \(room)", room: room) { _, _ in from == 6 ? 4 : 8 }
        }
        let usage = home.usage(), chart = try combined(usage, .airQuality)
        #expect(chart.line[3] == nil && isNear(chart.line[8], 4) && isNear(chart.line[15], 6) && isNear(chart.average, 6))
        #expect(HomeUsageText.value(usage.moment(3, in: chart), us) == "Purifier off")
        #expect(usage.moment(3, in: chart).lines.map(HomeUsageText.value) == ["Off"] && usage.moment(15, in: chart).lines.map(HomeUsageText.value) == ["Fan off"])
    }

    // MARK: The page

    /// The icons are for the rooms they were set for, whichever way another is picked.
    @Test @MainActor func anotherRoomHasItsOwnIcons() {
        let model = HomeUsageModel(), choice = model.readings, devices = HomeUsageTests.sampleDevices()
        let rooms = HomeUsageRoom.list(devices.filter { $0.kind == .air }, picked: nil)
        model.found(devices)
        model.openKind = .air
        for next in [rooms[0], rooms[1], nil] as [HomeUsageRoom?] {
            (choice.states, choice.hour, choice.reading) = ([.purifier: true], 7, .zones)
            model.pick(next)
            #expect(model.selection.room == next && choice.states.isEmpty && choice.hour == nil && choice.reading == .zones)
        }
    }

    @Test @MainActor func aLaunchArgumentsRoomKeepsItsIconsUntilAnotherIsPicked() {
        let devices = HomeUsageTests.sampleDevices(), rooms = HomeUsageRoom.list(devices.filter { $0.kind == .air }, picked: nil)
        var opening = HomeUsageOpening()
        (opening.room, opening.kind, opening.readingStates, opening.readingHour) = (rooms[0].name, .air, [.purifier: true], 7)
        let model = HomeUsageModel(opening: opening)
        model.readings.hour = opening.readingHour
        model.found(devices)
        #expect(model.selection.room == rooms[0] && model.readings.states == [.purifier: true] && model.readings.hour == 7)
        model.pick(rooms[1])
        #expect(model.readings.states.isEmpty && model.readings.hour == nil)
    }

    @Test @MainActor func theSampleHomeHasZonesAndAnAverage() async throws {
        let rooms = [SampleHomeStore.bedroom()] + SampleHomeStore.otherRooms() + [SampleHomeStore.nursery]
        let devices = HomeUsageDevice.make(rooms, choices: { _ in RoomChoices() }, saved: { _ in SavedState() }), library = SampleUsage.library()
        let nursery = try #require(HomeUsagePatterns.Room.make(rooms) { _ in RoomChoices() }.first { $0.id == SampleHomeStore.nursery.id })
        guard case .report(let own) = await library.homeUsage(devices.filter { $0.roomID == nursery.id }, range: .week, room: nursery),
              case .report(let home) = await library.homeUsage(devices, range: .week) else { Issue.record("no report"); return }
        #expect(own.usage.readings?.available == [.zones])
        let chart = try zones(own.usage)
        // Off until 7 and from 10 PM, when it says Poor.
        #expect(chart.zones == [.good, .poor] && chart.line[3] == nil && isNear(chart.line[9], 100) && chart.line[23] == nil && (chart.line[18] ?? 100) < 60)
        #expect(Set(home.usage.rooms(.zones).map(\.room.name)) == ["Bedroom", "Living Room", "Nursery", "Office"])
        #expect(try combined(home.usage, .zones).zones == HomeUsageZone.allCases)
        #expect(try combined(home.usage, .airQuality, [.purifier: true]).rooms == .init(used: 2, of: 3))
    }
}
