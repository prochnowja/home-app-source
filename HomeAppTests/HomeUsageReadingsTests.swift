import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// Air Quality on the Air page (F34, Q0 to Q12): a room's readings by clock hour, when a purifier's
/// own PM2.5 counts, the rows and their icons, and all rooms, with made-up devices and times.
struct HomeUsageReadingsTests {
    private typealias Home = HomeUsageTests.Home

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    /// The week shown is Monday, Mar 1 to Sunday, Mar 7, 2027, and it's noon on Monday.
    private var all: [Range<Date>] { [date(2, 22)..<date(3, 8, 12)] }
    private var shown: Range<Date> { date(3, 1)..<date(3, 8) }
    private let us = Locale(identifier: "en_US")

    /// The same hours on every day shown.
    private func every(_ from: Int, _ to: Int, _ days: ClosedRange<Int> = 1...7) -> [Range<Date>] { days.map { date(3, $0, from)..<date(3, $0, to) } }

    /// A sensor's 5-minute averages while `when`; `accessory` is what it's part of.
    private func sensor(_ home: inout Home, _ id: String, _ what: String = "pm25", kind: String = "airQualitySensor", of accessory: String? = nil, room: String = "Den",
                        during when: [Range<Date>]? = nil, _ value: (_ day: Int, _ hour: Int, _ minute: Int) -> Double) {
        if !home.identities.contains(where: { $0.service == id }) {
            home.identities.append(UsageServiceIdentity(service: id, accessory: accessory ?? id, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
        }
        for range in when ?? [shown] {
            for at in stride(from: home.second(range.lowerBound), to: home.second(range.upperBound), by: 300) {
                let parts = home.calendar.dateComponents([.day, .hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(at)))
                home.blocks.setAverage(UsageID.home(id), what, at: at, value(parts.day!, parts.hour!, parts.minute!))
                home.blocks.setRoom(UsageID.home(room), of: UsageID.home(id), at: at)
            }
        }
    }

    /// A purifier that's on, purifying (2) or idle (1), at a speed. What isn't given isn't reported.
    private func purifier(_ home: inout Home, _ id: String = "purifier", on: [Range<Date>], running: [Range<Date>]? = nil, speed: [Range<Date>]? = nil,
                          recorded: [Range<Date>]? = nil, room: String = "Den") {
        home.record(id, room: room, what: "active", kind: "purifier", on, recorded: recorded ?? all)
        home.device(id, .air, subject: .purifier, room: room)
        // Its other values are the same service's, which is in the home once.
        let identities = home.identities
        if let running { home.record(id, room: room, what: "purifierActivity", kind: "purifier", values: (2, 1), running, recorded: recorded ?? all) }
        if let speed { home.record(id, room: room, what: "speed", kind: "purifier", values: (50, 0), speed, recorded: recorded ?? all) }
        home.identities = identities
    }

    private func chart(_ usage: HomeUsage, _ reading: HomeUsageReading = .airQuality, _ states: HomeUsageReadingStates = [:]) throws -> HomeUsageReadingChart {
        try #require(usage.chart(reading, states))
    }

    private func row(_ usage: HomeUsage, _ kind: HomeUsageReadingRow.Kind) throws -> HomeUsageReadingRow { try #require(usage.readings?.rows.first { $0.kind == kind }) }
    private func amount(_ square: HomeUsage.Square) -> Double? { if case .amount(let value) = square { value } else { nil } }
    private func isNear(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }

    // MARK: The line (Q1, Q1a)

    @Test func eachHourIsTheAverageOverTheDaysShown() throws {
        var home = Home()
        purifier(&home, on: all)
        sensor(&home, "air", of: "purifier") { day, hour, minute in Double(hour) + Double(day) + (minute < 30 ? 1 : 3) }
        let usage = home.usage(room: "Den"), chart = try chart(usage)
        // Days 1 to 7 average 4, and the two halves of an hour 2.
        #expect(isNear(chart.all[0], 6) && isNear(chart.all[23], 29) && isNear(chart.average, 17.5))
        #expect(chart.matching == nil && chart.line == chart.all)
        #expect(usage.readings?.available == [.airQuality])
        #expect(HomeUsageText.line(chart.all, .airQuality, usage.calendar, us).replacingOccurrences(of: "\u{202F}", with: " ")
            == "Highest 11 PM to 12 AM, 29.0 micrograms per cubic meter. Lowest 12 to 1 AM, 6.0 micrograms per cubic meter")
    }

    @Test func hoursWithoutReadingsAreGapsNotZero() throws {
        var home = Home()
        purifier(&home, on: all)
        sensor(&home, "air", of: "purifier", during: every(8, 20)) { _, _, _ in 6 }
        let chart = try chart(home.usage(room: "Den"))
        #expect(chart.all[7] == nil && isNear(chart.all[8], 6) && isNear(chart.all[19], 6) && chart.all[20] == nil && isNear(chart.average, 6))
        #expect(HomeUsageText.line(chart.all, .airQuality, home.calendar, us).hasSuffix("12 hours without a reading"))
        // A day without that hour isn't in its average.
        var some = Home()
        sensor(&some, "air", during: every(8, 9, 1...3)) { day, _, _ in Double(day) }
        purifier(&some, on: all)
        #expect(try isNear(self.chart(some.usage(room: "Den")).all[8], 2))
    }

    @Test func severalSensorsInARoomAreAveraged() throws {
        var home = Home()
        purifier(&home, on: all)
        sensor(&home, "one", "temperature", kind: "temperatureSensor") { _, _, _ in 20 }
        sensor(&home, "two", "temperature", kind: "thermostat", during: every(12, 24)) { _, _, _ in 24 }
        sensor(&home, "attic", "temperature", kind: "temperatureSensor", room: "Attic") { _, _, _ in 40 }
        let chart = try chart(home.usage(room: "Den"), .temperature)
        #expect(isNear(chart.all[3], 20) && isNear(chart.all[13], 22) && isNear(chart.average, 21))
    }

    @Test func onlyWhatsRecordedIsOffered() throws {
        // With a rating alone the card is about its zones (F36, Z1); it's also the first there is (F63, V4).
        var home = Home()
        purifier(&home, on: all)
        home.blocks.append(UsageID.home("purifier"), "airQuality", from: home.second(shown.lowerBound), to: home.second(shown.upperBound), value: 2, changed: false, app: nil)
        #expect(home.usage(room: "Den").readings?.available == [.zones] && home.usage().readings?.available == [.zones])
        sensor(&home, "damp", "humidity", kind: "humiditySensor") { _, _, _ in 45 }
        let usage = home.usage(room: "Den")
        #expect(usage.readings?.available == [.zones, .humidity] && usage.chart(.airQuality) == nil && usage.chart(.humidity) != nil)
        // Only before the days shown is nothing to draw, and a home without the Air page has no card.
        var before = Home()
        purifier(&before, on: all)
        sensor(&before, "damp", "humidity", during: [date(2, 22)..<date(3, 1)]) { _, _, _ in 45 }
        #expect(before.usage(room: "Den").readings == nil)
        home.devices = []
        home.record("lamp", [], recorded: all)
        home.device("lamp")
        // A room without an air device still has its own, for the Air page's list to open (Q4).
        #expect(home.usage().readings == nil && home.usage(room: "Den").readings?.available == [.zones, .humidity])
    }

    // MARK: A purifier's own PM2.5 (Q0)

    @Test func aPurifierThatsOffHasNoAirQuality() throws {
        var home = Home()
        purifier(&home, on: every(8, 18), running: every(8, 12))
        sensor(&home, "air", of: "purifier") { _, hour, minute in hour < 8 || hour >= 18 ? 2.5 : hour == 8 && minute < 5 ? 136 : 10 }
        let usage = home.usage(room: "Den"), chart = try chart(usage)
        // Off is a gap, idle with the fan stopped still counts, and the jump at 8 is left out.
        #expect(chart.all[7] == nil && chart.all[18] == nil && isNear(chart.all[8], 10) && isNear(chart.all[15], 10) && isNear(chart.average, 10))
        let off = usage.moment(3, in: chart), on = usage.moment(15, in: chart)
        #expect(HomeUsageText.value(off, us) == "Purifier off" && off.offDays == 7 && off.when.averaged == 7 && HomeUsageText.off(off) == nil)
        #expect(off.lines.first.map(HomeUsageText.value) == "Off" && on.lines.first.map(HomeUsageText.value) == "Fan off")
        #expect(HomeUsageText.value(on, us) == "10.0\u{00A0}µg/m³")
    }

    @Test func aSlotCountsOnlyAfterFiveMinutesOnAndWhileAllOn() throws {
        var home = Home()
        // On from 9:02 to 9:33 on one day.
        purifier(&home, on: [date(3, 2, 9, 2)..<date(3, 2, 9, 33)])
        sensor(&home, "air", of: "purifier") { _, _, minute in Double(minute) }
        let usage = home.usage(room: "Den"), level = try #require(usage.readings?.rooms.first?.levels[.airQuality])
        // 9:10 is the first with the 5 minutes before it on too; 9:30 is only partly on.
        #expect(try level.known.reduce(0, +) == 4 * 300 && isNear(chart(usage).all[9], (10 + 15 + 20 + 25) / 4))
        // Exactly on the mark: the one 5 minutes later is the first.
        var exact = Home()
        purifier(&exact, on: [date(3, 2, 9)..<date(3, 2, 9, 15)])
        sensor(&exact, "air", of: "purifier") { _, _, minute in Double(minute) }
        #expect(try isNear(chart(exact.usage(room: "Den")).all[9], 7.5))
    }

    @Test func onAcrossMidnightAndIntoTheDaysShownCounts() throws {
        var home = Home()
        purifier(&home, on: [date(2, 28, 20)..<date(3, 2, 1)])
        sensor(&home, "air", of: "purifier") { _, _, _ in 7 }
        let level = try #require(home.usage(room: "Den").readings?.rooms.first?.levels[.airQuality])
        #expect(level.known[7 * 24] == 3600 && level.known[8 * 24] == 3600 && level.known[8 * 24 + 1] == 0)
    }

    @Test func withoutItsPowerAPurifiersReadingIsLeftOut() throws {
        var home = Home()
        // Nothing says whether it was on before noon.
        purifier(&home, on: all, recorded: (1...7).map { date(3, $0, 12)..<date(3, $0 + 1) })
        sensor(&home, "air", of: "purifier") { _, _, _ in 9 }
        let usage = home.usage(room: "Den"), chart = try chart(usage)
        #expect(chart.all[11] == nil && isNear(chart.all[12], 9))
        #expect(HomeUsageText.value(usage.moment(11, in: chart), us) == "Not recorded")
        // One that has left the home is still a purifier's.
        var gone = Home()
        purifier(&gone, "other", on: all)
        sensor(&gone, "air", of: "purifier") { _, _, _ in 2.5 }
        var directory = UsageDirectory()
        directory.update(with: gone.identities + [UsageServiceIdentity(service: "purifier", accessory: "purifier", roomName: "R", accessoryName: "p", serviceName: "p", type: "purifier", kind: "purifier")])
        directory.update(with: gone.identities)
        let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(gone.blocks.loaded.values)), heartbeat: UsageHeartbeat(home: gone.now, media: gone.now))
        #expect(HomeUsage(gone.devices, range: .week, room: .init(id: "Den", shades: []), keys: UsageKeys(gone.identities), snapshot: snapshot, fetch: nil, now: gone.now,
                          calendar: gone.calendar).readings == nil)
    }

    @Test func aSeparateSensorAlwaysCounts() throws {
        var home = Home()
        purifier(&home, on: [])
        sensor(&home, "own") { _, _, _ in 8 }
        sensor(&home, "air", of: "purifier") { _, _, _ in 2.5 }
        let usage = home.usage(room: "Den"), chart = try chart(usage)
        #expect(chart.all.allSatisfy { isNear($0, 8) })
        // There's a reading, so nothing is left out by the purifier being off.
        #expect(usage.moment(3, in: chart).offDays == 0)
    }

    @Test func twoPurifiersCountWhileEachIsOn() throws {
        var home = Home()
        purifier(&home, "one", on: every(0, 12), running: every(0, 6))
        purifier(&home, "two", on: every(6, 18), running: every(9, 15))
        sensor(&home, "air one", of: "one") { _, hour, _ in hour < 12 ? 4 : 99 }
        sensor(&home, "air two", of: "two") { _, hour, _ in (6..<18).contains(hour) ? 10 : 99 }
        let usage = home.usage(room: "Den"), chart = try chart(usage)
        #expect(isNear(chart.all[3], 4) && isNear(chart.all[8], 7) && isNear(chart.all[14], 10) && chart.all[20] == nil)
        // One row: a fan running in either.
        let lane = try #require(chart.lanes.first { $0.row.kind == .purifier })
        #expect(amount(lane.strip.squares[3]) == 3600 && lane.strip.squares[7] == .nothing && amount(lane.strip.squares[12]) == 3600 && lane.strip.squares[20] == .nothing)
        // Fan Off is 6 to 9 and 15 to 18: one on, and no fan running.
        let off = try self.chart(usage, .airQuality, [.purifier: false])
        #expect(off.line.enumerated().filter { $0.element != nil }.map(\.offset) == [6, 7, 8, 15, 16, 17])
    }

    @Test func aDayItWasOffIsSaidBesideTheAverage() throws {
        var home = Home()
        purifier(&home, on: [date(3, 1)..<date(3, 6)])
        sensor(&home, "air", of: "purifier") { day, _, _ in day < 6 ? 6 : 2.5 }
        let usage = home.usage(room: "Den"), moment = usage.moment(12, in: try chart(usage))
        #expect(isNear(moment.value, 6) && HomeUsageText.off(moment) == "Purifier off on 2 of 7 days")
    }

    // MARK: The purifier's icon (Q5a)

    @Test func fanOffIsOnlyWhileItsOnForAirQuality() throws {
        var home = Home()
        purifier(&home, on: every(6, 18), running: every(6, 12))
        sensor(&home, "air", of: "purifier") { _, hour, _ in hour < 12 ? 4 : 8 }
        sensor(&home, "damp", "humidity", kind: "humiditySensor") { _, hour, _ in Double(hour) }
        let usage = home.usage(room: "Den"), row = try row(usage, .purifier)
        #expect(row.choices(.airQuality) == [true, false] && row.choices(.humidity) == [true, false])
        let on = try chart(usage, .airQuality, [.purifier: true]), off = try chart(usage, .airQuality, [.purifier: false])
        #expect(isNear(on.average, 4) && isNear(off.average, 8) && isNear(on.all[13], 8) && on.line[13] == nil)
        #expect(off.line.enumerated().filter { $0.element != nil }.map(\.offset) == Array(12..<18))
        // Humidity's covers the unit being off too.
        let humid = try chart(usage, .humidity, [.purifier: false])
        #expect(humid.line.enumerated().filter { $0.element != nil }.map(\.offset) == Array(0..<6) + Array(12..<24))
    }

    @Test func fanOffStaysSetWhereAirQualityDoesntHaveIt() throws {
        var home = Home()
        // Its fan runs whenever it's on.
        purifier(&home, on: every(6, 18), running: every(6, 18))
        sensor(&home, "air", of: "purifier") { _, _, _ in 5 }
        sensor(&home, "damp", "humidity", kind: "humiditySensor") { _, hour, _ in hour < 6 || hour >= 18 ? 40 : 50 }
        let usage = home.usage(room: "Den"), states: HomeUsageReadingStates = [.purifier: false]
        #expect(try row(usage, .purifier).choices(.airQuality) == [true])
        #expect(try isNear(chart(usage, .humidity, states).average, 40))
        // All hours for air quality, and the icon says so; back on humidity it's still set.
        let air = try chart(usage, .airQuality, states)
        #expect(air.matching == nil && air.lanes.first?.state == nil && isNear(air.average, 5))
        #expect(try chart(usage, .humidity, states).lanes.first?.state == false)
    }

    @Test func fanStoppedBeforeTheDaysShownIsntOffered() throws {
        var home = Home()
        purifier(&home, on: all, running: [date(3, 1)..<date(3, 8, 12)])
        sensor(&home, "air", of: "purifier") { _, _, _ in 5 }
        #expect(try row(home.usage(room: "Den"), .purifier).choices(.airQuality) == [true])
    }

    @Test func withoutActivityTheFanGoesBySpeed() throws {
        var home = Home()
        // The speed stays at 50 after it's turned off at 18.
        purifier(&home, on: every(6, 18), speed: every(10, 24))
        sensor(&home, "air", of: "purifier") { _, _, _ in 5 }
        let usage = home.usage(room: "Den"), lane = try #require(try chart(usage).lanes.first)
        #expect(lane.strip.squares[8] == .nothing && amount(lane.strip.squares[12]) == 3600 && lane.strip.squares[20] == .nothing)
        #expect(HomeUsageText.state(true, lane.row) == "Fan On" && lane.row.choices(.airQuality) == [true, false])
        // Idle at a speed isn't running: what it says it's doing goes first.
        var idle = Home()
        purifier(&idle, on: all, running: every(10, 12), speed: all)
        sensor(&idle, "air", of: "purifier") { _, _, _ in 5 }
        #expect(try chart(idle.usage(room: "Den")).lanes[0].strip.squares.enumerated().filter { amount($0.element) != nil }.map(\.offset) == [10, 11])
        // One that says neither is only on or off.
        var plain = Home()
        purifier(&plain, on: every(6, 18))
        sensor(&plain, "air", of: "purifier") { _, _, _ in 5 }
        let only = try row(plain.usage(room: "Den"), .purifier)
        #expect(only.isPower && only.choices(.airQuality) == [true] && HomeUsageText.state(true, only) == "On")
    }

    // MARK: The other rows and icons (Q2, Q3, Q5, Q6)

    /// Everything the card can have, with temperature by the hour.
    private var full: Home {
        var home = Home()
        // Under half of 2 PM, which isn't on for any but a door (R6, D7).
        let brief = every(14, 15).map { $0.lowerBound..<$0.lowerBound.addingTimeInterval(1200) }
        purifier(&home, on: all, running: every(8, 10) + brief)
        home.record("mister", what: "humidifierActivity", kind: "humidifier", values: (2, 1), every(22, 23) + brief, recorded: all)
        home.device("mister", .air, subject: .humidifier)
        home.record("motion", what: "occupancy", kind: "occupancySensor", every(20, 24) + brief, recorded: all)
        home.record("door", what: "contact", kind: "contactSensor", every(7, 8).map { $0.lowerBound..<$0.lowerBound.addingTimeInterval(240) }, recorded: all)
        home.device("door", .doors, subject: .contact)
        home.record("stat", room: "Hall", what: "heatingCooling", kind: "thermostat", every(5, 6).map { $0.lowerBound..<$0.lowerBound.addingTimeInterval(2400) } + brief, recorded: all)
        sensor(&home, "warm", "temperature", kind: "temperatureSensor") { _, hour, _ in Double(hour) }
        return home
    }

    @Test func eachRowGoesByItsOwnBusiestHour() throws {
        let usage = full.usage(room: "Den", heating: ["stat"]), chart = try chart(usage, .temperature)
        #expect(chart.lanes.map(\.row.kind) == [.purifier, .humidifier, .heating, .inUse, .door])
        #expect(chart.lanes.map(\.strip.most) == [3600, 3600, 2400, 3600, 240])
        #expect(chart.lanes.map { HomeUsageText.state(true, $0.row) } == ["Fan On", "Misting", "On", "Occupied", "Open"])
        #expect(chart.lanes.map { HomeUsageText.state(false, $0.row) } == ["Fan Off", "Not Misting", "Off", "Vacant", "Closed"])
        #expect(HomeUsageText.row(chart.lanes[4], usage.calendar).replacingOccurrences(of: "\u{202F}", with: " ") == "Open most 7 to 8 AM, 4 min of the hour")
    }

    @Test func aRoomHasOnlyItsOwnRows() throws {
        var home = Home()
        purifier(&home, on: all)
        sensor(&home, "warm", "temperature") { _, _, _ in 20 }
        #expect(try chart(home.usage(room: "Den"), .temperature).lanes.map(\.row.kind) == [.purifier])
    }

    @Test func heatingIsTheHomesUnlessTheRoomHasItsOwn() throws {
        let away = full.usage(room: "Den", heating: ["stat"]), lane = try #require(try chart(away, .temperature).lanes.first { $0.row.kind == .heating })
        #expect(lane.row.isHome && amount(lane.strip.squares[5]) == 2400)
        let line = try #require(away.moment(5, in: try chart(away, .temperature)).lines.first { $0.row.kind == .heating })
        #expect(HomeUsageText.name(line) == "Home heating" && HomeUsageText.value(line) == "On 40 min")
        // Its own thermostat goes first, whatever the others do.
        var home = full
        home.record("own", what: "heatingCooling", kind: "thermostat", every(9, 10), recorded: all)
        home.device("own", .heating, subject: .thermostat)
        let own = home.usage(room: "Den", heating: ["stat", "own"]), mine = try #require(try chart(own, .temperature).lanes.first { $0.row.kind == .heating })
        #expect(!mine.row.isHome && mine.strip.squares[5] == .nothing && amount(mine.strip.squares[9]) == 3600)
        // One the Mac never recorded has a row that says nothing.
        #expect(try chart(full.usage(room: "Den", heating: ["gone"]), .temperature).lanes.first { $0.row.kind == .heating }?.strip.squares.allSatisfy { $0 == .notRecorded } == true)
    }

    @Test(arguments: [(HomeUsageReadingRow.Kind.purifier, [8, 9]), (.humidifier, [22]), (.heating, [5]), (.inUse, [20, 21, 22, 23]), (.door, [7])])
    func anIconIsOnOrOffForMostOfTheHour(_ kind: HomeUsageReadingRow.Kind, _ hours: [Int]) throws {
        let usage = full.usage(room: "Den", heating: ["stat"])
        let on = try chart(usage, .temperature, [kind: true]), off = try chart(usage, .temperature, [kind: false])
        // A door's 4 minutes at 7 are enough; 20 minutes of the others at 2 PM aren't, and count as off.
        let brief = try #require(chart(usage, .temperature).lanes.first { $0.row.kind == kind }).strip.squares[kind == .door ? 7 : 14]
        #expect(amount(brief) == (kind == .door ? 240 : 1200))
        #expect(on.line.enumerated().filter { $0.element != nil }.map(\.offset) == hours)
        #expect(off.line.enumerated().filter { $0.element == nil }.map(\.offset) == hours)
        #expect(isNear(on.average, Double(hours.reduce(0, +)) / Double(hours.count)))
        // The dashed line and what the top number was are every hour's.
        #expect(try on.all == chart(usage, .temperature).all && on.lanes.first { $0.row.kind == kind }?.state == true)
        #expect(on.lanes.allSatisfy { lane in (0..<24).allSatisfy { hours.contains($0) || lane.strip.squares[$0] == .unmatched } })
    }

    @Test func severalIconsNarrowTogetherAndNoneCanMatch() throws {
        let usage = full.usage(room: "Den", heating: ["stat"])
        #expect(try chart(usage, .temperature, [.inUse: true, .humidifier: false]).line.enumerated().filter { $0.element != nil }.map(\.offset) == [20, 21, 23])
        let none = try chart(usage, .temperature, [.inUse: true, .door: true])
        #expect(none.average == nil && !none.hasMatch && HomeUsageText.none(none) == "No hours match" && none.line.allSatisfy { $0 == nil })
        #expect(HomeUsageText.when(usage.moment(7, in: none).when, usage.calendar) == "No days match at this hour" && usage.moment(7, in: none).lines.isEmpty)
        #expect(none.all.allSatisfy { $0 != nil })
        #expect(try HomeUsageText.spokenAverage(chart(usage, .temperature), us) == "Average 52.7 degrees")
    }

    @Test func theHoursPopoverSaysEachRow() throws {
        let usage = full.usage(room: "Den", heating: ["stat"]), chart = try chart(usage, .temperature)
        let seven = usage.moment(7, in: chart), night = usage.moment(22, in: chart)
        #expect(seven.lines.map(HomeUsageText.value) == ["Fan off", "Not misting", "Off", "Vacant", "Open 4 min"])
        #expect(night.lines.map(HomeUsageText.value) == ["Fan off", "Misting 60 min", "Off", "Occupied 60 min", "Closed"])
        #expect(HomeUsageText.when(night.when, usage.calendar) == "Average of 7 days" && isNear(night.value, 22))
    }

    // MARK: The number and the scale (Q1b, Q8)

    @Test func numbersAreInTheDevicesOwnUnit() {
        let metric = Locale(identifier: "de_DE")
        #expect(HomeUsageText.value(5.24, .airQuality, us) == "5.2\u{00A0}µg/m³" && HomeUsageText.value(45.4, .humidity, us) == "45%")
        #expect(HomeUsageText.value(20.6, .temperature, us) == "69.1°" && HomeUsageText.value(20.6, .temperature, metric) == "20,6°")
        #expect(HomeUsageText.label(.temperature, us).detail == "°F" && HomeUsageText.label(.temperature, metric).detail == "°C")
        #expect(HomeUsageText.label(.airQuality).detail == "PM2.5")
    }

    @Test func airQualityStartsAtZeroAndTheOthersBelowTheLowest() {
        func scale(_ values: [Double], _ reading: HomeUsageReading) -> [Double] { let scale = HomeUsageReadingScale(values, reading); return [scale.low, scale.high] }
        #expect(scale([5, 10.2], .airQuality) == [0, 12] && scale([0.5], .airQuality) == [0, 4] && scale([3, 8], .airQuality) == [0, 8])
        #expect(scale([36, 47], .humidity) == [30, 50] && scale([40, 40], .humidity) == [30, 40] && scale([4, 12], .humidity) == [0, 20])
        #expect(scale([66.2, 69.9], .temperature) == [66, 70] && scale([66, 67], .temperature) == [64, 68] && scale([-3, -1], .temperature) == [-4, 0])
    }

    /// By Hour of a marked change leaves its top label free (F47); more only where there isn't enough.
    @Test func aScaleCanLeaveRoomOverTheHighest() {
        func high(_ most: Double, _ part: Double) -> Double { HomeUsageReadingScale([most], .airQuality).leaving(part, over: most).high }
        #expect(high(51.5, 0.16) == 64 && high(9, 0.16) == 12 && high(8, 0.16) == 12 && high(4, 0) == 4)
        #expect((1...80).allSatisfy { Double($0) / high(Double($0), 0.16) <= 0.84 })
    }

    // MARK: All rooms (Q4)

    @Test func roomsAreListedByTheirAverage() throws {
        var home = Home()
        for (room, value) in [("Attic", 4.0), ("Den", 9.0), ("Study", 6.0)] {
            purifier(&home, "purifier \(room)", on: all, room: room)
            sensor(&home, "air \(room)", of: "purifier \(room)", room: room) { _, hour, _ in value + (hour == 18 ? 12 : 0) }
        }
        purifier(&home, "purifier Loft", on: all, room: "Loft")
        sensor(&home, "damp", "humidity", room: "Loft") { _, _, _ in 45 }
        let usage = home.usage(), rooms = usage.rooms(.airQuality)
        #expect(rooms.map(\.room.name) == ["Den", "Study", "Attic"] && isNear(rooms.first?.average, 9.5))
        #expect(HomeUsageText.highest(try #require(rooms.first), usage.calendar)?.replacingOccurrences(of: "\u{202F}", with: " ") == "highest at 6 PM")
        #expect(usage.rooms(.humidity).map(\.room.name) == ["Loft"] && usage.readings?.available == [.airQuality, .humidity])
        // It's a list, not a line, and each room's number is its own page's.
        #expect(usage.chart(.airQuality) == nil)
        var den = home
        den.devices = home.devices.filter { $0.room == "Den" }
        #expect(den.usage(room: "Den").chart(.airQuality)?.average == rooms.first?.average)
    }

    // MARK: The page

    @Test @MainActor func theHomesThermostatsComeWithEachRoom() throws {
        let rooms = [SampleHomeStore.bedroom()] + SampleHomeStore.otherRooms()
        let made = HomeUsagePatterns.Room.make(rooms) { _ in RoomChoices() }
        let thermostats = rooms.flatMap { $0.thermostats.map(\.id) }
        #expect(!thermostats.isEmpty && made.allSatisfy { $0.heating == thermostats })
    }

    /// iPhone's page closing, and on iPad another kind or none beside the overview.
    @Test @MainActor func leavingThePageClearsIt() {
        let model = HomeUsageModel(), choice = model.readings
        func set() { (choice.reading, choice.states, choice.hour) = (.humidity, [.purifier: true], 7) }
        var isClear: Bool { choice.reading == nil && choice.states.isEmpty && choice.hour == nil }
        model.found(HomeUsageTests.sampleDevices())
        model.openKind = .air
        set()
        // Another reading keeps the icons and the hour, and so does going beside the overview.
        choice.reading = .temperature
        #expect(choice.states == [.purifier: true] && choice.hour == 7)
        model.selection.kind = .air
        model.moveBeside()
        #expect(model.openKind == nil && choice.reading == .temperature && choice.hour == 7)
        model.selection.kind = .lights
        #expect(isClear)
        model.openKind = .air
        set()
        model.openKind = nil
        #expect(isClear)
    }

    @Test @MainActor func anotherRoomClearsTheIconsAndTheHour() throws {
        let model = HomeUsageModel(), choice = model.readings, devices = HomeUsageTests.sampleDevices()
        model.found(devices)
        model.openKind = .air
        let rooms = HomeUsageRoom.list(devices.filter { $0.kind == .air }, picked: nil)
        model.pick(rooms[0])
        (choice.reading, choice.states, choice.hour) = (.humidity, [.purifier: true], 7)
        model.pick(rooms[1])
        #expect(model.openKind == .air && choice.reading == .humidity && choice.states.isEmpty && choice.hour == nil)
    }

    // MARK: A room without a purifier, fan or humidifier (Q4)

    private static let attic = HomeUsageSensors(room: HomeUsageRoom(id: "00000000-0000-0000-0000-000000020000", name: "Attic"), accessories: ["00000000-0000-0000-0000-000000020031"])

    @Test func everyRoomWithTheReadingIsListed() throws {
        var home = Home()
        purifier(&home, on: all)
        sensor(&home, "air", of: "purifier") { _, _, _ in 5 }
        sensor(&home, "den damp", "humidity", kind: "humiditySensor") { _, _, _ in 40 }
        // One with only a sensor, and one with a lamp too.
        sensor(&home, "damp", "humidity", kind: "humiditySensor", room: "Attic") { _, _, _ in 60 }
        sensor(&home, "own", room: "Study") { _, _, _ in 9 }
        home.record("lamp", room: "Study", [], recorded: all)
        home.device("lamp", room: "Study")
        let sensors = [("Attic", "damp"), ("Study", "own")].map { HomeUsageSensors(room: HomeUsageRoom(id: $0, name: $0), accessories: [$1]) }
        let usage = home.usage(sensors: sensors)
        #expect(usage.rooms(.humidity).map(\.room.name) == ["Attic", "Den"] && usage.rooms(.airQuality).map(\.room.name) == ["Study", "Den"])
        // The rest of the overview has no more rooms than without them.
        #expect(usage.inUse == home.usage().inUse)
        // The room's own page has the same number, with no grid.
        var attic = home
        attic.devices = []
        let alone = attic.usage(room: "Attic", sensors: [sensors[0]])
        let report = HomeUsageReport(alone, kinds: [], heartbeat: UsageHeartbeat(), firstDay: nil)
        #expect(alone.chart(.humidity)?.average == usage.rooms(.humidity).first?.average)
        #expect(report.empty(.air) == nil && report.empty() == .noDevices && report.pages[.air] == nil && report.kinds.isEmpty)
        // Without the Air page there's nothing to work out for all rooms.
        var lamps = home
        lamps.devices = home.devices.filter { $0.kind == .lights }
        #expect(lamps.usage(sensors: sensors).readings == nil)
    }

    @Test func aRoomWithOnlySensorsHasItsOwnRows() throws {
        var home = Home()
        sensor(&home, "damp", "humidity", kind: "humiditySensor") { _, hour, _ in hour < 12 ? 40 : 60 }
        home.record("motion", what: "occupancy", kind: "occupancySensor", every(12, 24), recorded: all)
        let usage = home.usage(room: "Den", sensors: [HomeUsageSensors(room: HomeUsageRoom(id: "Den", name: "Den"), accessories: ["damp"])])
        #expect(try chart(usage, .humidity).lanes.map(\.row.kind) == [.inUse])
        #expect(try isNear(chart(usage, .humidity, [.inUse: true]).average, 60))
    }

    @Test @MainActor func theRoomsInTheHomeSayWhatMeasures() {
        var room = SampleHomeStore.bedroom()
        room.sensors = [SensorReading(id: "a", kind: .temperature, value: 20, sensorName: "", accessoryID: "one"),
                        SensorReading(id: "b", kind: .humidity, value: 20, sensorName: "", accessoryID: "one"),
                        SensorReading(id: "c", kind: .temperature, value: 20, sensorName: "", accessoryID: "media-bridge-climate:Den"),
                        SensorReading(id: "d", kind: .occupancy, value: 1, sensorName: "", accessoryID: "two")]
        #expect(HomeUsageSensors.make([room]).map(\.accessories) == [["one"]])
        room.sensors.removeFirst(2)
        #expect(HomeUsageSensors.make([room]).isEmpty)
    }

    @Test @MainActor func tappingARoomWithOnlyASensorStaysOnTheAirPage() async throws {
        let library = SampleUsage.library(), model = HomeUsageModel()
        model.sensors = [Self.attic]
        model.found(HomeUsageTests.sampleDevices())
        // iPhone: the page is over the overview.
        model.openKind = .air
        await model.load(library)
        guard case .report(let home) = model.answer else { Issue.record("no report"); return }
        #expect(home.usage.rooms(.humidity).contains { $0.room.name == "Attic" })
        model.pick(Self.attic.room)
        await model.load(library)
        guard case .report(let report) = model.answer else { Issue.record("no report"); return }
        #expect(model.openKind == .air && report.usage.chart(.humidity) != nil && report.empty(.air) == nil && report.pages[.air] == nil)
        // Back on the overview, which can't show it.
        model.openKind = nil
        #expect(model.selection.room == nil)
        // iPad: the kind beside the overview stays, and goes to All Rooms when it's alone again.
        model.selection.kind = .air
        model.pick(Self.attic.room)
        #expect(model.selection.shownKind(report) == .air && model.selection.room == Self.attic.room)
        model.leaveBeside()
        #expect(model.selection.room == nil)
        // Another kind's page closes, as it did.
        model.openKind = .lights
        model.pick(Self.attic.room)
        #expect(model.openKind == nil && model.selection.room == Self.attic.room)
    }

    @Test @MainActor func aRoomTheOverviewHasStaysPicked() async throws {
        let library = SampleUsage.library(), model = HomeUsageModel(), devices = HomeUsageTests.sampleDevices()
        model.found(devices)
        let withAir = Set(devices.filter { $0.kind == .air }.map(\.roomID)), device = try #require(devices.first { !withAir.contains($0.roomID) })
        let room = HomeUsageRoom(id: device.roomID, name: device.room)
        // It has a sensor that was never recorded: the page closes once that's known.
        model.sensors = [HomeUsageSensors(room: room, accessories: ["gone"])]
        model.openKind = .air
        model.pick(room)
        #expect(model.openKind == .air)
        await model.load(library)
        #expect(model.openKind == nil && model.selection.room == room)
    }

    // MARK: Fan Off with other sensors and purifiers (Q0, Q5a)

    @Test func aSeparateSensorsHoursCountAsFanOffWhileThePurifierIsOff() throws {
        var home = Home()
        purifier(&home, on: every(6, 18), running: every(6, 12))
        sensor(&home, "own") { _, hour, _ in hour < 6 || hour >= 18 ? 20 : 10 }
        let alone = home.usage(room: "Den"), off = try chart(alone, .airQuality, [.purifier: false])
        #expect(off.line.enumerated().filter { $0.element == nil }.map(\.offset) == Array(6..<12) && isNear(off.average, (12 * 20 + 6 * 10) / 18.0))
        // With the purifier's own too, each hour is only what counts: the off hours are the sensor's alone.
        sensor(&home, "air", of: "purifier") { _, _, _ in 4 }
        let both = try chart(home.usage(room: "Den"), .airQuality, [.purifier: false])
        #expect(isNear(both.line[3], 20) && isNear(both.line[15], 7) && both.line[8] == nil && isNear(both.line[20], 20))
        // Offered with no idle at all, since the hours it's off can match.
        var never = Home()
        purifier(&never, on: every(6, 18), running: every(6, 18))
        sensor(&never, "own") { _, _, _ in 10 }
        #expect(try row(never.usage(room: "Den"), .purifier).choices(.airQuality) == [true, false])
        // Where the sensor has nothing, off is still a gap.
        var part = Home()
        purifier(&part, on: every(6, 18), running: every(6, 12))
        sensor(&part, "air", of: "purifier") { _, _, _ in 4 }
        sensor(&part, "own", during: every(20, 22)) { _, _, _ in 10 }
        #expect(try chart(part.usage(room: "Den"), .airQuality, [.purifier: false]).line.enumerated().filter { $0.element != nil }.map(\.offset) == Array(12..<18) + [20, 21])
    }

    @Test func aPurifierWithoutAHistoryDoesntStopFanOff() throws {
        var home = Home()
        purifier(&home, "one", on: all, running: every(6, 12))
        purifier(&home, "two", on: [], recorded: [])
        sensor(&home, "air", of: "one") { _, _, _ in 5 }
        sensor(&home, "damp", "humidity", kind: "humiditySensor") { _, _, _ in 40 }
        let usage = home.usage(room: "Den")
        #expect(try row(usage, .purifier).choices(.airQuality) == [true, false])
        for reading in [HomeUsageReading.airQuality, .humidity] {
            #expect(try chart(usage, reading, [.purifier: false]).line.enumerated().filter { $0.element == nil }.map(\.offset) == Array(6..<12))
        }
    }

    @Test func fanOffIsOfferedOnlyWhereAnHourCanMatch() throws {
        var home = Home()
        // Idle for 20 minutes of an hour, never most of one.
        purifier(&home, on: all, running: [date(2, 22)..<date(3, 3, 9)] + [date(3, 3, 9, 20)..<date(3, 8, 12)])
        sensor(&home, "air", of: "purifier") { _, _, _ in 5 }
        #expect(try row(home.usage(room: "Den"), .purifier).choices(.airQuality) == [true])
    }

    @Test func aRoomsOwnThermostatWithoutAHistoryIsntTheHomes() throws {
        var home = full
        home.device("own", .heating, subject: .thermostat)
        let usage = home.usage(room: "Den", heating: ["stat", "own"]), lane = try #require(try chart(usage, .temperature).lanes.first { $0.row.kind == .heating })
        #expect(!lane.row.isHome && lane.strip.squares.allSatisfy { $0 == .notRecorded })
        let line = try #require(usage.moment(5, in: try chart(usage, .temperature)).lines.first { $0.row.kind == .heating })
        #expect(HomeUsageText.name(line) == "Heating" && HomeUsageText.value(line) == "Not recorded")
    }

    @Test func theLineIsTallerAtTheLargestText() {
        #expect(HomeUsageLayout(width: 402, isLargeText: true).lineHeight > HomeUsageLayout(width: 402).lineHeight)
    }

    @Test func theLargeSampleHomesDevicesAreApart() {
        #expect(Set(SampleUsage.largeHomeIDs).count == SampleUsage.largeHomeIDs.count)
    }

    @Test @MainActor func theSampleBedroomHasAllThree() async throws {
        let devices = HomeUsageTests.sampleDevices(), rooms = [SampleHomeStore.bedroom()] + SampleHomeStore.otherRooms()
        let bedroom = try #require(HomeUsagePatterns.Room.make(rooms) { _ in RoomChoices() }.first { $0.id == SampleHomeStore.sampleRoomID })
        guard case .report(let report) = await SampleUsage.library().homeUsage(devices.filter { $0.roomID == bedroom.id }, range: .week, room: bedroom) else {
            Issue.record("no report")
            return
        }
        #expect(report.usage.readings?.available == HomeUsageReading.allCases)
        let chart = try #require(report.usage.chart(.airQuality))
        #expect(chart.lanes.map(\.row.kind) == [.purifier, .humidifier, .heating, .inUse] && chart.lanes[0].row.choices(.airQuality) == [true, false] && chart.lanes[2].row.isHome)
        guard case .report(let home) = await SampleUsage.library().homeUsage(devices, range: .week) else {
            Issue.record("no report")
            return
        }
        #expect(home.usage.rooms(.airQuality).count == 3)
        // Off outside 8 AM to 6 PM.
        let office = try #require(home.usage.rooms(.airQuality).first { $0.room.name == "Office" })
        #expect(office.hours[3] == nil && office.hours[12] != nil && office.hours[21] == nil)
    }
}
