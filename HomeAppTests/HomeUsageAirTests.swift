import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// Air on the Usage tab and the Air page (F63, V1 to V14), with made-up devices and times.
struct HomeUsageAirTests {
    private typealias Home = HomeUsageTests.Home

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    /// The week shown is Monday, Mar 1 to Sunday, Mar 7, 2027, and it's noon on Monday.
    private var all: [Range<Date>] { [date(2, 22)..<date(3, 8, 12)] }
    private let us = Locale(identifier: "en_US")

    private func every(_ from: Int, _ to: Int, _ days: ClosedRange<Int> = 1...7, month: Int = 3) -> [Range<Date>] { days.map { date(month, $0, from)..<date(month, $0, to) } }
    /// The same hours, counting back from Sunday, Mar 7, which is 0.
    private func back(_ from: Int, _ to: Int, _ days: ClosedRange<Int>) -> [Range<Date>] {
        let calendar = HomeUsageTests.calendar()
        return days.map { day in
            let start = calendar.date(byAdding: .day, value: -day, to: date(3, 7))!
            return calendar.date(byAdding: .hour, value: from, to: start)!..<(to == 24 ? calendar.date(byAdding: .day, value: 1, to: start)! : calendar.date(byAdding: .hour, value: to, to: start)!)
        }
    }

    private func add(_ home: inout Home, _ id: String, _ kind: String, of accessory: String?) {
        if !home.identities.contains(where: { $0.service == id }) {
            home.identities.append(UsageServiceIdentity(service: id, accessory: accessory ?? id, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
        }
    }

    /// A rating held for these times, by a sensor of its own unless it's an accessory's.
    private func rate(_ home: inout Home, _ zone: Double, of accessory: String? = nil, room: String = "Den", _ when: [Range<Date>]) {
        let id = "air \(room)"
        add(&home, id, "airQualitySensor", of: accessory)
        for range in when {
            let from = home.second(range.lowerBound), to = home.second(range.upperBound)
            home.blocks.append(UsageID.home(id), "airQuality", from: from, to: to, value: zone, changed: true, app: nil)
            for block in UsageBlock.index(at: from)...UsageBlock.index(at: to - 1) { home.blocks.setRoom(UsageID.home(room), of: UsageID.home(id), at: block * UsageBlock.seconds) }
        }
    }

    private func measure(_ home: inout Home, _ what: String, _ kind: String, room: String, _ when: [Range<Date>], _ value: (_ hour: Int) -> Double) {
        let id = "\(what) \(room)"
        add(&home, id, kind, of: nil)
        for range in when {
            for at in stride(from: home.second(range.lowerBound), to: home.second(range.upperBound), by: 300) {
                home.blocks.setAverage(UsageID.home(id), what, at: at, value(home.calendar.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(at)))))
                home.blocks.setRoom(UsageID.home(room), of: UsageID.home(id), at: at)
            }
        }
    }

    private func purifier(_ home: inout Home, on: [Range<Date>], recorded: [Range<Date>]? = nil, room: String = "Den") {
        home.record("purifier \(room)", room: room, what: "active", kind: "purifier", on, recorded: recorded ?? all)
        home.device("purifier \(room)", .air, subject: .purifier, room: room)
    }

    private func report(_ usage: HomeUsage, firstDay: Date? = nil) -> HomeUsageReport { HomeUsageReport(usage, kinds: [.air], heartbeat: UsageHeartbeat(), firstDay: firstDay) }
    private func only(_ home: Home, _ room: String) -> Home {
        var own = home
        own.devices = home.devices.filter { $0.room == room }
        return own
    }
    private func isNear(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }
    private func hours(_ line: [Double?]) -> [Int] { line.indices.filter { line[$0] != nil } }
    private func numbers(_ days: HomeUsageAirDays?) -> [Double?] { days?.bars.map { $0.value?.number } ?? [] }

    // MARK: By Day (V1, V6, V11)

    @Test func aDaysBarIsItsShareOfEachZone() throws {
        var home = Home()
        purifier(&home, on: all)
        rate(&home, 2, every(6, 24, 1...2) + every(0, 24, 3...3) + every(0, 11, 4...4) + every(0, 13, 5...5) + every(0, 24, 7...7))
        rate(&home, 5, every(0, 6, 1...2))
        let report = report(home.usage()), card = try #require(report.air.card)
        // Thursday has 11 hours, less than half, and Saturday none. Friday's 13 will do.
        #expect(numbers(card.days) == [75, 75, 100, nil, 100, nil, 100])
        #expect(card.days.columns[3] == .none(.notRecorded) && card.days.columns[5] == .none(.notRecorded))
        let monday = try #require(card.days.bars[0].value?.zones)
        #expect(isNear(monday[.good], 0.75) && isNear(monday[.poor], 0.25) && monday.good == 75)
        #expect(card.days.bars.map(\.span.start) == (1...7).map { date(3, $0) } && card.days.bars.allSatisfy { $0.span.days.count == 1 })
        #expect(card.days.bar(date(3, 1)) == card.days.bars[0].span && card.days.bar(nil) == nil && card.days.bar(date(2, 28)) == nil)
        // The card's number is the page's.
        #expect(card.chart == report.usage.chart(.zones, isCombined: true) && card.chart.average != nil)
    }

    @Test func aPurifierThatsOffIsntMissing() throws {
        // On 10 hours a day: the rest is known to be off, which isn't time not recorded.
        var home = Home()
        purifier(&home, on: every(8, 18))
        rate(&home, 2, of: "purifier Den", every(0, 24))
        #expect(numbers(report(home.usage()).air.days(.zones)) == [100, 100, 100, 100, 100, 100, 100])
        // Off all of Tuesday has no reading, and not recorded on Wednesday is hatched too.
        var gone = Home()
        purifier(&gone, on: every(8, 18, 1...1) + every(8, 18, 3...7), recorded: [date(2, 22)..<date(3, 3), date(3, 4)..<date(3, 8, 12)])
        rate(&gone, 2, of: "purifier Den", every(0, 24, 1...2) + every(0, 24, 4...7))
        #expect(numbers(report(gone.usage()).air.days(.zones)) == [100, nil, nil, 100, 100, 100, 100])
    }

    @Test func whatHasntReachedThisDeviceIsntHatched() throws {
        var home = Home()
        let seen = date(3, 6)
        purifier(&home, on: all, recorded: [date(2, 22)..<seen])
        rate(&home, 2, every(0, 24, 1...5))
        let days = try #require(report(home.usage(seen: seen, fetch: UsageFetch())).air.days(.zones))
        #expect(days.bars.map(\.span.isPending) == [false, false, false, false, false, true, true] && days.columns[6] == .none(.pending))
    }

    @Test func atNinetyDaysABarIsAWeek() throws {
        var home = Home()
        purifier(&home, on: back(0, 24, 0...90), recorded: back(0, 24, 0...90))
        rate(&home, 2, back(0, 24, 7...90) + back(12, 24, 0...6))
        rate(&home, 5, back(0, 12, 0...6))
        let report = report(home.usage(.quarter)), days = try #require(report.air.days(.zones))
        // The first is a day short, as the lights' bars are.
        #expect(days.bars.map(\.span.days.count) == [6] + Array(repeating: 7, count: 12) && days.bars.map(\.span.days) == report.usage.barSpans)
        #expect(isNear(numbers(days)[0], 100) && isNear(numbers(days)[11], 100) && isNear(numbers(days)[12], 50))
        #expect(isNear(report.usage.chart(.zones, isCombined: true, days: days.bars[12].span.days)?.average, 50))
        #expect(days.bars[12].span.start == date(3, 1) && days.bars[12].span.end == date(3, 7))
    }

    @Test func everyRoomCountsTheSame() throws {
        var home = Home()
        for room in ["Den", "Study"] { purifier(&home, on: all, room: room) }
        rate(&home, 1, room: "Den", every(0, 24))
        rate(&home, 5, room: "Study", every(0, 6))
        let air = report(home.usage()).air
        // The Study has a quarter of the Den's hours, and half of the say.
        #expect(numbers(air.days(.zones)).allSatisfy { isNear($0, 50) } && isNear(air.card?.chart.average, 50))
        #expect(numbers(air.days(.zones, room: "Den")) == Array(repeating: 100, count: 7))
        // On its own that's not enough of any day.
        #expect(numbers(air.days(.zones, room: "Study")) == Array(repeating: nil, count: 7))
    }

    // MARK: A day that's picked (V6, V7)

    /// Good in the Den but for Tuesday's mornings, and Poor in the Study until noon; humidity in both.
    private var two: Home {
        var home = Home()
        purifier(&home, on: every(0, 24, 1...1) + every(0, 6, 2...2) + every(0, 24, 3...7))
        purifier(&home, on: all, room: "Study")
        rate(&home, 2, room: "Den", every(0, 24, 1...1) + every(12, 24, 2...2) + every(0, 24, 3...7))
        rate(&home, 5, room: "Den", every(0, 12, 2...2))
        rate(&home, 5, room: "Study", every(0, 12, 1...5))
        rate(&home, 2, room: "Study", every(12, 24, 1...5))
        measure(&home, "humidity", "humiditySensor", room: "Den", every(0, 24)) { $0 < 12 ? 40 : 50 }
        measure(&home, "humidity", "humiditySensor", room: "Study", every(0, 24)) { _ in 60 }
        return home
    }

    @Test(arguments: [HomeUsageReading.zones, .humidity]) func everyCardIsAboutTheDayPicked(_ reading: HomeUsageReading) throws {
        let report = report(two.usage()), usage = report.usage, days = try #require(report.air.days(reading))
        var compared = 0
        for bar in days.bars {
            let picked = bar.span.days, chart = try #require(usage.chart(reading, isCombined: true, days: picked)), rooms = usage.rooms(reading, days: picked)
            #expect(chart.average == bar.value?.number && chart.shares == bar.value?.zones)
            #expect(isNear(chart.average, rooms.map(\.average).reduce(0, +) / Double(rooms.count)))
            for room in rooms {
                let own = try #require(usage.chart(reading, room: room.id, days: picked))
                #expect(own.average == room.average && own.line == room.hours && own.columns == room.columns)
                // Its own bar that day, where it has one, says the same.
                let its = try #require(report.air.days(reading, room: room.id)?.bars.first { $0.span.start == bar.span.start })
                if let value = its.value {
                    #expect(value.number == room.average)
                    compared += 1
                }
            }
        }
        // Two rooms on seven days, less the Study's two without a rating.
        #expect(compared == (reading == .zones ? 12 : 14))
        // Tuesday: half good in both, and Saturday the Study has nothing to say.
        #expect(reading != .zones || isNear(days.bars[1].value?.number, 50) && usage.rooms(.zones, days: days.bars[5].span.days).map(\.room.name) == ["Den"])
    }

    /// The Study has six hours of Wednesday, too few for a bar and enough for By Room, and none of Thursday.
    private var partly: Home {
        var home = Home()
        for room in ["Den", "Study"] { purifier(&home, on: all, room: room) }
        rate(&home, 2, room: "Den", every(0, 24))
        rate(&home, 5, room: "Study", every(0, 24, 1...2) + every(0, 6, 3...3) + every(0, 24, 5...7))
        measure(&home, "humidity", "humiditySensor", room: "Den", every(0, 24, 1...2) + every(0, 24, 5...7)) { _ in 40 }
        return home
    }

    @Test func aDayStaysPickedWhereItsBarIsHatched() throws {
        let report = report(partly.usage()), usage = report.usage, wednesday = date(3, 3), thursday = date(3, 4)
        let study = try #require(report.air.days(.zones, room: "Study"))
        #expect(study.bars[2].value == nil && study.index(wednesday) == 2)
        // Still that day's, with the number its row in By Room has, and not the week's.
        let bar = try #require(study.bar(wednesday)), row = try #require(usage.rooms(.zones, days: bar.days).first { $0.id == "Study" })
        let chart = try #require(usage.chart(.zones, room: "Study", days: bar.days))
        #expect(bar.days.count == 1 && chart.average == row.average && chart.columns == row.columns && hours(chart.line) == Array(0..<6))
        // A room with nothing at all that day says so.
        let none = try #require(study.bar(thursday)), empty = try #require(usage.chart(.zones, room: "Study", days: none.days))
        #expect(empty.average == nil && empty.shares == nil && empty.line.allSatisfy { $0 == nil } && HomeUsageText.none(empty) == "No reading")
        #expect(!usage.rooms(.zones, days: none.days).contains { $0.id == "Study" })
    }

    @Test func aDayStaysPickedInAReadingWithoutIt() throws {
        let report = report(partly.usage()), usage = report.usage, days = try #require(report.air.days(.humidity)), bar = try #require(days.bar(date(3, 3)))
        #expect(report.air.days(.zones)?.bar(date(3, 3)) == .some(try #require(report.air.days(.zones)).bars[2].span) && days.bars[2].value == nil)
        let chart = try #require(usage.chart(.humidity, isCombined: true, days: bar.days))
        #expect(chart.average == nil && HomeUsageText.none(chart) == "No reading" && HomeUsageText.spokenAverage(chart) == "No reading")
        #expect(HomeUsageText.rooms(chart.rooms) == nil && usage.rooms(.humidity, days: bar.days).isEmpty)
    }

    @Test func theAverageIsOfTheRoomsByRoomLists() throws {
        let report = report(partly.usage()), usage = report.usage, days = try #require(report.air.days(.zones))
        for (bar, count) in zip(days.bars, [2, 2, 2, 1, 2, 2, 2]) {
            let chart = try #require(usage.chart(.zones, isCombined: true, days: bar.span.days)), rooms = usage.rooms(.zones, days: bar.span.days)
            #expect(rooms.count == count && chart.rooms == .init(used: count, of: count))
        }
        let thursday = try #require(usage.chart(.zones, isCombined: true, days: days.bars[3].span.days))
        #expect(HomeUsageText.rooms(thursday.rooms) == "Average of 1 room" && isNear(thursday.average, 100))
        // An hour's popover too.
        #expect(usage.moment(9, in: thursday).rooms == .init(used: 1, of: 1))
        // All days have both.
        #expect(HomeUsageText.rooms(report.air.charts[.zones]?.rooms) == "Average of 2 rooms")
    }

    @Test func byDeviceIsAboutTheDayPicked() throws {
        let report = report(two.usage()), days = try #require(report.air.days(.zones)), tuesday = days.bars[1].span.days
        #expect(report.devices(.air) == report.pages[.air]?[0].lines)
        #expect(report.devices(.air, days: tuesday).map(\.total) == [24 * 3600, 6 * 3600] && report.devices(.air, days: tuesday).allSatisfy { $0.change == nil })
        #expect(report.devices(.air, room: "Den", days: tuesday).map(\.device.room) == ["Den"] && report.devices(.air, room: "Den").map(\.device.room) == ["Den"])
    }

    @Test func anEmptyByDeviceSaysWhetherItWasRecorded() throws {
        var home = Home()
        purifier(&home, on: every(0, 24, 1...1), recorded: [date(2, 22)..<date(3, 3), date(3, 4)..<date(3, 8, 12)])
        rate(&home, 2, every(0, 24))
        let report = report(home.usage()), bars = try #require(report.air.days(.zones)).bars.map(\.span.days)
        // Off on Tuesday, and not recorded on Wednesday.
        #expect(report.devices(.air, days: bars[1]).isEmpty && report.isRecorded(.air, days: bars[1]) && report.isRecorded(.air, room: "Den", days: bars[1]))
        #expect(report.devices(.air, days: bars[2]).isEmpty && !report.isRecorded(.air, days: bars[2]))
    }

    // MARK: By Room (V7)

    @Test func roomsAreInOrder() throws {
        let air = report(two.usage()).air
        // The least good first, and otherwise the highest number.
        #expect(air.rooms[.zones]?.map(\.room.name) == ["Study", "Den"] && air.rooms[.humidity]?.map(\.room.name) == ["Study", "Den"])
        var home = Home()
        for (room, level) in [("Attic", 9.0), ("Den", 3), ("Study", 20)] {
            purifier(&home, on: all, room: room)
            measure(&home, "pm25", "airQualitySensor", room: room, every(0, 24)) { _ in level }
            measure(&home, "temperature", "temperatureSensor", room: room, every(0, 24)) { _ in 30 - level }
        }
        let other = report(home.usage()).air
        #expect(other.rooms[.airQuality]?.map(\.room.name) == ["Study", "Attic", "Den"] && other.rooms[.temperature]?.map(\.room.name) == ["Den", "Attic", "Study"])
        // A picked room has no list.
        #expect(report(only(home, "Den").usage(room: "Den")).air.rooms.isEmpty)
    }

    /// From By Room it's the page the room has when it's picked in the menu, also with a thermostat of its own.
    @Test func aRoomsPageIsTheRooms() throws {
        var home = two
        for room in ["Den", "Hall"] {
            home.record("stat \(room)", room: room, what: "heatingCooling", kind: "thermostat", every(5, room == "Den" ? 6 : 9), recorded: all)
            home.device("stat \(room)", .heating, subject: .thermostat, room: room)
        }
        let report = report(home.usage())
        for room in ["Den", "Study"] {
            // As the app asks for it: a room's own thermostat, or else all the home's.
            var own = home
            own.devices = home.devices.filter { $0.room == room }
            let alone = self.report(own.usage(room: room, heating: ["stat Den", "stat Hall"]))
            #expect(report.usage.readings?.available(in: room) == alone.usage.readings?.available)
            for reading in [HomeUsageReading.zones, .humidity] {
                for states in [[:], [.heating: true]] as [HomeUsageReadingStates] {
                    let here = try #require(report.usage.chart(reading, states, room: room)), there = try #require(alone.usage.chart(reading, states))
                    #expect(here.average == there.average && here.line == there.line && here.columns == there.columns && here.shares == there.shares)
                    #expect(here.lanes.map(\.row.kind) == there.lanes.map(\.row.kind) && here.lanes.map(\.strip.squares) == there.lanes.map(\.strip.squares), "\(room) \(reading) \(states)")
                }
                #expect(report.air.days(reading, room: room) == alone.air.days(reading))
            }
        }
    }

    // MARK: The arrow (V1, V7)

    @Test func aChangeNoBiggerThanDaysDifferIsntOne() {
        func change(_ before: Double, _ after: Double, _ reading: HomeUsageReading) -> Bool { HomeUsageRule.change(from: before, to: after, reading) != nil }
        // At least 2 points and 5% of what it was.
        #expect(!change(80, 81.9, .zones) && !change(80, 83.9, .zones) && change(80, 84, .zones) && change(80, 76, .zones) && !change(10, 11, .zones) && change(10, 12, .zones))
        #expect(!change(50, 52, .humidity) && change(50, 52.5, .humidity))
        #expect(!change(5, 5.4, .airQuality) && change(5, 5.5, .airQuality) && !change(20, 20.9, .airQuality) && change(20, 21, .airQuality))
        #expect(!change(20, 20.4, .temperature) && change(20, 20.5, .temperature) && change(0, 0.5, .temperature))
    }

    @Test func theArrowIsTheWeekBesideTheRest() throws {
        /// Good but for the hours before `poor`, by how many days ago.
        func home(_ days: ClosedRange<Int>, poor: (Int) -> Int) -> Home {
            var home = Home()
            purifier(&home, on: back(0, 24, days), recorded: back(0, 24, days))
            for day in days {
                if poor(day) > 0 { rate(&home, 5, back(0, poor(day), day...day)) }
                rate(&home, 2, back(poor(day), 24, day...day))
            }
            return home
        }
        func trend(_ home: Home, _ range: HomeUsageRange, firstDay: Date? = nil) -> Double? { report(home.usage(range), firstDay: firstDay).air.days(.zones)?.trend }
        // 7 Days: against the 7 before.
        let better = home(0...13) { $0 < 7 ? 0 : 6 }
        #expect(isNear(trend(better, .week), 25) && isNear(trend(home(0...13) { $0 < 7 ? 6 : 0 }, .week), -25))
        #expect(trend(home(0...13) { $0 == 0 ? 6 : 0 }, .week) == nil)
        // Not from before recording began.
        #expect(trend(better, .week, firstDay: date(2, 24)) == nil && isNear(trend(better, .week, firstDay: date(2, 22)), 25))
        // 30 Days: the last 7 against all 30, and not from fewer than 14.
        #expect(isNear(trend(home(0...29) { $0 < 7 ? 0 : 6 }, .month), 25 * 23 / 30.0) && trend(home(0...12) { $0 < 7 ? 0 : 6 }, .month) == nil)
        #expect(isNear(trend(home(0...89) { $0 < 7 ? 12 : 0 }, .quarter), -50 * 83 / 90.0))
    }

    @Test func aRoomThatJustStartedIsntAChange() throws {
        var home = Home()
        for room in ["Den", "Study"] { purifier(&home, on: all, room: room) }
        rate(&home, 2, room: "Den", every(0, 24, 22...28, month: 2) + every(0, 24))
        // Nothing the week before.
        rate(&home, 5, room: "Study", every(0, 24))
        let air = report(home.usage()).air
        #expect(isNear(air.card?.chart.average, 50) && air.days(.zones)?.trend == nil && air.days(.zones, room: "Study")?.trend == nil)
        // Hours only one week has don't count either.
        var hours = Home()
        purifier(&hours, on: all)
        rate(&hours, 2, every(0, 24, 22...28, month: 2) + every(0, 19))
        rate(&hours, 5, every(19, 20))
        rate(&hours, 0, every(20, 24))
        #expect(isNear(report(hours.usage()).air.days(.zones)?.trend, -5))
    }

    // MARK: By Weekday (V8)

    @Test func weekdaysAreTheRoomsAverage() throws {
        let air = report(two.usage()).air, zones = try #require(air.weeks[.zones]), humidity = try #require(air.weeks[.humidity])
        #expect(zones.weekdays == Array(0..<7) && zones.numbers(0)[3] == 50 && zones.numbers(1)[3] == 0 && zones.numbers(1)[15] == 100 && zones.range == 0...100)
        // Only the Den on Saturday.
        #expect(zones.numbers(5) == Array(repeating: 100, count: 24))
        #expect(humidity.numbers(2)[3] == 50 && humidity.numbers(2)[15] == 55 && humidity.range == 50...55)
        // An hour without a reading is hatched.
        var home = Home()
        purifier(&home, on: all)
        rate(&home, 2, every(0, 20))
        #expect(report(home.usage()).air.weeks[.zones]?.squares[0][21] == .notRecorded)
    }

    // MARK: Without ratings (V3, V4, V9)

    @Test func withoutRatingsThereIsNoCard() throws {
        var home = Home()
        for room in ["Den", "Study"] { purifier(&home, on: all, room: room) }
        rate(&home, 2, room: "Study", every(0, 24))
        measure(&home, "humidity", "humiditySensor", room: "Den", every(0, 24)) { _ in 40 }
        // One room's ratings are the home's card, and a room without has none, only its row and its page.
        #expect(report(home.usage()).air.card != nil && report(only(home, "Study").usage(room: "Study")).air.card != nil)
        let den = report(only(home, "Den").usage(room: "Den"))
        #expect(den.air.card == nil && den.kinds.map(\.kind) == [.air] && den.air.charts.keys.map(\.self) == [.humidity])
    }

    @Test func aHomeWithOnlyFansHasItsHours() throws {
        var home = Home()
        home.record("fan", kind: "fan", every(12, 18), recorded: all)
        home.device("fan", .air, subject: .fan)
        let report = report(home.usage())
        #expect(report.air == HomeUsageAir(home.usage(), firstDay: nil) && report.air.card == nil && report.air.charts.isEmpty && report.usage.readings == nil)
        #expect(report.kinds.map(\.kind) == [.air] && report.pages[.air]?[0].lines.map(\.total) == [6 * 3600])
        // Beside a purifier it's in By Device, and not a room of the page's.
        var both = home
        purifier(&both, on: all, room: "Study")
        rate(&both, 2, room: "Study", every(0, 24))
        let two = self.report(both.usage())
        #expect(two.air.rooms[.zones]?.map(\.room.name) == ["Study"] && Set(two.devices(.air).map(\.device.id)) == ["fan", "purifier Study"])
    }

    @Test @MainActor func thePageOpensOnZones() {
        let choice = HomeUsageReadingChoice()
        #expect(HomeUsageReading.allCases == [.zones, .airQuality, .humidity, .temperature])
        #expect(choice.shown([.zones, .humidity]) == .zones && choice.shown([.airQuality, .humidity]) == .airQuality && choice.shown([]) == nil)
        choice.reading = .humidity
        // A room without the one picked shows its first, and the pick is kept.
        #expect(choice.shown([.zones, .humidity]) == .humidity && choice.shown([.zones]) == .zones && choice.reading == .humidity)
    }

    // MARK: Text (V13)

    @Test func changesAreInTheNumbersUnit() {
        #expect(HomeUsageText.change(5.2, .zones, us) == "▲ 5%" && HomeUsageText.change(-0.84, .airQuality, us) == "▼ 0.8")
        // A difference of 1 degree Celsius is 1.8 Fahrenheit.
        #expect(HomeUsageText.change(1, .temperature, us) == "▲ 1.8°" && HomeUsageText.change(-1, .temperature, Locale(identifier: "en_CA")) == "▼ 1.0°")
        #expect(HomeUsageText.spokenTrend(5, .month, .zones, us) == "Last 7 days 5% more than average")
        #expect(HomeUsageText.spoken(86, trend: -5, .week, .zones, us) == "86% good or better, 5% less than the 7 days before")
    }

    // MARK: The sample home, and the cards fit (V13)

    @Test(arguments: HomeUsageRange.allCases) func theSampleHomeHasAll(_ range: HomeUsageRange) async throws {
        let report = await HomeUsageTests.sample(range), card = try #require(report.air.card)
        #expect(card.days.bars.count == (range == .quarter ? 13 : range.days) && Set(report.air.charts.keys) == Set(HomeUsageReading.allCases))
        #expect(card.days.trend.map { $0 > 0 } == true && card.chart.zones == HomeUsageZone.allCases)
        // Whichever is picked, the cards agree.
        for (reading, chart) in report.air.charts {
            let rooms = try #require(report.air.rooms[reading])
            #expect(isNear(chart.average, rooms.map(\.average).reduce(0, +) / Double(rooms.count)))
            for bar in report.air.days(reading)?.bars ?? [] where bar.value != nil {
                #expect(report.usage.chart(reading, isCombined: true, days: bar.span.days)?.average == bar.value?.number)
            }
        }
    }

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5])
    @MainActor func theCardsFitAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let report = await HomeUsageTests.sample(.month), card = try #require(report.air.card)
        func fits(_ view: some View, _ width: CGFloat, _ what: String) {
            let fitted = UIHostingController(rootView: view.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: 6_000))
            #expect(fitted.width < width + 1 && fitted.height > 100, "\(what) \(fitted)")
        }
        for width in [343.0, 288] {
            fits(HomeUsageAirCard(chart: card.chart, days: card.days, isSelected: false, range: .month, calendar: report.usage.calendar) {}, width, "card")
            for reading in HomeUsageReading.allCases {
                let day = report.air.days(reading)?.bars.last?.span.start
                for room in [nil, report.air.rooms[reading]?.first?.room] {
                    let place = HomeUsageReadingsPlace(room: room)
                    fits(HomeUsageAirCards(report: report, reading: reading, place: place, day: day) { _ in }, width, "\(reading) \(room == nil)")
                }
            }
        }
    }
}
