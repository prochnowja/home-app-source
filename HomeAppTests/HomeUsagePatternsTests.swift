import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// Room Patterns (F16, F17; R1 to R12): the shade and brightness rows, daylight and lights told
/// apart, Only When, and sunrise and sunset, with a made-up room.
struct HomeUsagePatternsTests {
    nonisolated private static func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { Self.date(month, day, hour, minute) }

    // MARK: Daylight and lights (R5)

    /// Two weeks of 5 minutes for some lights and a light sensor.
    nonisolated private struct Slots {
        static let clock = HomeUsageClock(days: HomeUsage.days(.week, now: HomeUsagePatternsTests.date(3, 8, 12), calendar: HomeUsageTests.calendar()),
                                          calendar: HomeUsageTests.calendar())
        var levels: [[Int]]
        var daylight = [Double](repeating: 1, count: 14 * 288)
        /// Lux for each percent.
        var gains: [Double]

        init(gains: [Double]) {
            self.gains = gains
            levels = gains.map { _ in .init(repeating: 0, count: 14 * 288) }
        }

        mutating func on(_ light: Int, _ day: Int, _ from: Double, _ to: Double, _ level: Int = 50) {
            for slot in Int(from * 12)..<Int(to * 12) { levels[light][day * 288 + slot] = level }
        }

        var lux: [Double] { daylight.indices.map { slot in daylight[slot] + zip(levels, gains).reduce(0.0) { sum, light in sum + Double(light.0[slot]) * light.1 } } }
        var room: RoomLux { RoomLux(start: Self.clock.days[0].range.lowerBound, lux: lux) }
        var split: HomeUsageLightSplit? { HomeUsageLightSplit(room, lights: levels.map { HomeUsageLightSplit.Light(steady: $0) }, clock: Self.clock) }

        /// The lights' part of the reading on these days.
        func added(_ days: [Int], _ hour: Int) -> Double? {
            let brightness = Self.clock.level(room.levels)
            guard let split, let lux = brightness.average(days, hour) else { return nil }
            return split.added(to: lux, days, hour, of: brightness)
        }
    }

    @Test func aLightThatChangesAloneAfterDarkIsLearned() throws {
        var slots = Slots(gains: [1])
        for day in 7..<14 { slots.on(0, day, 20, 22) }
        let added = try #require(slots.added(Array(7..<14), 20))
        #expect(abs(added - 50) < 0.5)
        #expect(slots.added(Array(7..<14), 3) == 0)
        // Another level is by the percent, and never more than the reading.
        slots.on(0, 13, 23, 24, 100)
        let full = try #require(slots.added([13], 23))
        #expect(full > 95)
        for slot in 13 * 288 + 23 * 12..<14 * 288 { slots.daylight[slot] = -90 }
        let capped = try #require(slots.added([13], 23))
        #expect(capped <= 20.01)
    }

    @Test func fewerThanFiveChangesLearnNothing() {
        var slots = Slots(gains: [1])
        for day in 7..<9 { slots.on(0, day, 20, 22) }
        #expect(slots.split == nil)
        slots.on(0, 9, 20, 24)
        slots.on(0, 10, 0, 1)
        #expect(slots.split != nil)
    }

    @Test func changesThatDontAgreeLearnNothing() {
        var slots = Slots(gains: [1])
        for day in 5..<14 { slots.on(0, day, 20, 22) }
        // Someone's other lamp comes on with it some days, and nobody records that one.
        for day in 5..<14 where day % 3 > 0 {
            for slot in day * 288 + 240..<day * 288 + 264 { slots.daylight[slot] = Double(day % 3) * 60 }
        }
        #expect(slots.split == nil)
    }

    @Test func changesWhileDaylightMovesArentUsed() {
        var slots = Slots(gains: [1])
        for day in 5..<14 {
            slots.on(0, day, 12, 14)
            // Clouds.
            for slot in day * 288 + 120..<day * 288 + 190 { slots.daylight[slot] = slot % 2 == 0 ? 200 : 260 }
        }
        #expect(slots.split == nil)
    }

    @Test func oneLightNeverChangingAloneKeepsTheRoomOneColor() {
        var slots = Slots(gains: [1, 0.5])
        for day in 5..<14 {
            slots.on(0, day, 20, 23)
            // With the first, at a level of its own each day.
            slots.on(1, day, 20, 23, 10 + day * 5)
        }
        #expect(slots.split == nil)
    }

    @Test func lightsThatChangeTogetherAreLearnedAsOneSet() throws {
        var slots = Slots(gains: [1, 0.5])
        for day in 5..<14 { for light in 0...1 { slots.on(light, day, 20, 22) } }
        // One of them by itself, and both at a level that wasn't learned.
        slots.on(1, 13, 5, 6)
        for light in 0...1 { slots.on(light, 12, 5, 6, 90) }
        let both = try #require(slots.added(Array(7..<14), 20))
        #expect(abs(both - 75) < 0.5)
        #expect(slots.added([13], 5) == nil && slots.added([12], 5) == nil)
        // The other days' hour is still told apart.
        #expect(slots.added([11], 5) == 0)
    }

    @Test func aLightNeverMakesTheRoomBright() throws {
        var slots = Slots(gains: [1])
        for day in 5..<14 {
            slots.on(0, day, 20, 22)
            // On in the daytime too: dim outside in the morning, bright at 2 PM.
            slots.on(0, day, 9, 11, 100)
            for slot in day * 288 + 96..<day * 288 + 144 { slots.daylight[slot] = 10 }
            for slot in day * 288 + 144..<day * 288 + 192 { slots.daylight[slot] = 200 }
        }
        let bright = try #require(slots.split?.bright)
        #expect(bright.amount[13 * 24 + 10] == 0 && bright.amount[13 * 24 + 14] == 3600 && bright.amount[13 * 24 + 20] == 0)
    }

    /// A scene that turns a lamp on and shuts the shade at once would teach the shade as the lamp.
    @Test func aShadeMovingWithALightIsntLearned() {
        var slots = Slots(gains: [1]), moves = [Bool](repeating: false, count: 14 * 288)
        for day in 5..<14 {
            slots.on(0, day, 16, 22)
            for slot in day * 288 + 120..<day * 288 + 192 { slots.daylight[slot] = 30 }
            moves[day * 288 + 192] = true
        }
        let lights = slots.levels.map { HomeUsageLightSplit.Light(steady: $0) }
        // Turning off at 10 PM is clean, nine times, and says what the lamp adds: 50, not 20.
        let split = HomeUsageLightSplit(slots.room, lights: lights, shadeMoves: moves, clock: Slots.clock), brightness = Slots.clock.level(slots.room.levels)
        #expect(split?.added(to: 51, [13], 20, of: brightness).map { abs($0 - 50) < 0.5 } == true)
        for day in 5..<14 { moves[day * 288 + 263] = true }
        #expect(HomeUsageLightSplit(slots.room, lights: lights, shadeMoves: moves, clock: Slots.clock) == nil)
    }

    /// A light can't take light away: something else changed.
    @Test func aJumpDownIsntALightThatAddsNothing() {
        var slots = Slots(gains: [-0.8])
        slots.daylight = .init(repeating: 100, count: 14 * 288)
        for day in 5..<14 { slots.on(0, day, 16, 22) }
        #expect(slots.split == nil)
    }

    @Test func theHourTheClocksRepeatIsWithinItsLevel() throws {
        // 1 to 2 AM comes twice on Sunday, November 7, 2027.
        var room = Room()
        room.now = date(11, 8, 12)
        room.from = date(10, 25)
        room.lamp()
        room.shade("shade", [(date(11, 7, 0), 60), (date(11, 7, 3), 0)])
        room.lux { _ in 20 }
        let patterns = try #require(room.usage().patterns)
        #expect(patterns.position([13], 1) == 60 && patterns.position([13], 3) == 0 && patterns.brightness?.average([13], 1) == 20)
    }

    /// Hidden or left out of the room's lights, it still lights the room.
    @Test func aLightThatIsntListedStillCounts() throws {
        var room = Room()
        let evenings = (1...7).flatMap { [(date(3, $0, 20), 1.0), (date(3, $0, 22), 0.0)] }
        room.lamp(evenings)
        let calendar = HomeUsageTests.calendar()
        room.lux { 5 + (20..<22 ~= calendar.component(.hour, from: $0) && $0 >= date(3, 1) ? 50 : 0) }
        #expect(room.usage().patterns?.split != nil)
        room.lights = ["hidden"]
        #expect(room.usage().patterns?.split == nil)
        // Recorded, but always changing right after or before the lamp: not learned.
        room.record("hidden", "power", kind: "light", (1...7).flatMap { [(date(3, $0, 20, 5), 1), (date(3, $0, 21, 55), 0)] })
        #expect(room.usage().patterns?.split == nil)
    }

    @Test func oneLightNotRecordedDoesntMakeAnyOnEasier() {
        var room = Room()
        // On 10 minutes from 8 PM; the other's log has a gap then.
        room.lamp([(date(3, 5, 20), 1), (date(3, 5, 20, 10), 0)])
        room.record("other", "power", kind: "light", [], gaps: [date(3, 5, 0)..<date(3, 6, 0)])
        room.devices.append(HomeUsageDevice(id: "other", name: "Other", room: "Den", roomID: "Den", kind: .lights, subject: UsageSubject(kind: .light, services: ["other"])))
        room.lux { _ in 20 }
        var when = HomeUsageWhen()
        when[.lights] = .first
        #expect(room.usage().matching(when, nil)[20].isEmpty)
    }

    @Test func thePlaceIsLeftOutOfBackups() throws {
        let folder = URL.temporaryDirectory.appending(path: "HomeUsagePlace-\(UUID())", directoryHint: .isDirectory), store = HomeUsagePlaceStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(store.place == nil)
        store.save(HomeUsagePlace(latitude: 40.123, longitude: -75.678))
        #expect(store.place == HomeUsagePlace(latitude: 40.1, longitude: -75.7))
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    // MARK: A room (R1 to R4, R6, R8)

    /// Everything not given is off or shut, while it's recorded.
    nonisolated private struct Room {
        var now = HomeUsagePatternsTests.date(3, 8, 12)
        var from = HomeUsagePatternsTests.date(2, 22)
        var blocks = UsageBlocks()
        var identities: [UsageServiceIdentity] = []
        var devices: [HomeUsageDevice] = []
        var shades: [HomeUsageShade] = []
        var lights: [String] = []

        private mutating func add(_ id: String, _ kind: String) {
            identities.append(UsageServiceIdentity(service: id, accessory: id, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
        }

        /// Values from each moment on; `gaps` weren't recorded.
        mutating func record(_ id: String, _ what: String, kind: String, _ values: [(Date, Double)], gaps: [Range<Date>] = []) {
            if !identities.contains(where: { $0.service == id }) { add(id, kind) }
            let device = UsageID.home(id), all = [(from, 0.0)] + values
            let recorded = UsageRanges.subtract(gaps.map { Int($0.lowerBound.timeIntervalSince1970)..<Int($0.upperBound.timeIntervalSince1970) },
                                                from: Int(from.timeIntervalSince1970)..<Int(now.timeIntervalSince1970))
            for (index, value) in all.enumerated() {
                let range = Int(value.0.timeIntervalSince1970)..<Int((index + 1 < all.count ? all[index + 1].0 : now).timeIntervalSince1970)
                for part in UsageRanges.intersection([range], recorded) where !part.isEmpty {
                    blocks.append(device, what, from: part.lowerBound, to: part.upperBound, value: value.1, changed: index > 0 && part.lowerBound == range.lowerBound, app: nil)
                    for block in UsageBlock.index(at: part.lowerBound)...UsageBlock.index(at: part.upperBound - 1) {
                        blocks.setRoom(UsageID.home("Den"), of: device, at: block * UsageBlock.seconds)
                    }
                }
            }
        }

        mutating func lux(_ id: String = "sensor", _ value: (Date) -> Double?) {
            add(id, "lightSensor")
            for at in stride(from: Int(from.timeIntervalSince1970), to: Int(now.timeIntervalSince1970), by: 300) {
                guard let lux = value(Date(timeIntervalSince1970: TimeInterval(at))) else { continue }
                blocks.setAverage(UsageID.home(id), "lightLevel", at: at, lux)
                blocks.setRoom(UsageID.home("Den"), of: UsageID.home(id), at: at)
            }
        }

        mutating func lamp(_ values: [(Date, Double)] = []) {
            record("lamp", "power", kind: "light", values)
            devices.append(HomeUsageDevice(id: "lamp", name: "Lamp", room: "Den", roomID: "Den", kind: .lights, subject: UsageSubject(kind: .light, services: ["lamp"])))
        }

        mutating func shade(_ id: String, _ values: [(Date, Double)], gaps: [Range<Date>] = []) {
            record(id, "position", kind: "shade", values, gaps: gaps)
            shades.append(HomeUsageShade(id: id, name: id, roomID: "Den"))
        }

        func usage(_ range: HomeUsageRange = .week, isRoom: Bool = true) -> HomeUsage {
            var directory = UsageDirectory()
            directory.update(with: identities)
            let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(blocks.loaded.values)), heartbeat: UsageHeartbeat(home: now, media: now))
            return HomeUsage(devices, range: range, room: isRoom ? .init(id: "Den", shades: shades, lights: lights) : nil, keys: UsageKeys(identities), snapshot: snapshot,
                             fetch: nil, now: now, calendar: HomeUsageTests.calendar())
        }
    }

    private func amount(_ square: HomeUsage.Square?) -> Double? { if case .amount(let value) = square { value } else { nil } }

    private func lane(_ together: HomeUsageTogether, _ type: HomeUsageType) throws -> HomeUsageTogether.Lane {
        try #require(together.lanes.first { $0.type == type })
    }

    /// Two shades, a light sensor, an occupancy sensor and a lamp.
    private func den() -> Room {
        var room = Room()
        room.lamp((1...7).flatMap { [(date(3, $0, 20), 1), (date(3, $0, 22), 0)] })
        room.shade("one", (1...7).flatMap { [(date(3, $0, 8), 80), (date(3, $0, 9, 30), 0)] })
        room.shade("two", (1...7).map { (date(3, $0, $0 < 4 ? 8 : 9), 40) })
        room.record("use", "occupancy", kind: "occupancySensor", [(date(3, 1, 8), 1), (date(3, 1, 9), 0), (date(3, 2, 8), 1), (date(3, 2, 8, 30), 0), (date(3, 3, 8), 1), (date(3, 3, 8, 40), 0)])
        room.lux { date in Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: date).hour == 17 ? 300 : 20 }
        return room
    }

    @Test func aRoomHasOnlyTheRowsItsSensorsGive() {
        func types(_ room: Room, isRoom: Bool = true) -> [HomeUsageType] { HomeUsageTogether(room.usage(isRoom: isRoom), kinds: [.lights]).lanes.map(\.type) }
        #expect(types(den()) == [.inUse, .shade, .brightness, .lights])
        // All rooms' card stays as it is.
        #expect(types(den(), isRoom: false) == [.inUse, .lights])
        var plain = Room()
        plain.lamp()
        #expect(types(plain) == [.lights] && plain.usage().patterns == nil && plain.usage().topics(nil).isEmpty)
        var shade = plain
        shade.shade("shade", [])
        #expect(types(shade) == [.shade, .lights] && shade.usage().topics(nil) == [.shade, .lights])
        var lux = plain
        lux.lux { _ in 20 }
        #expect(types(lux) == [.brightness, .lights] && lux.usage().topics(nil) == [.lights])
    }

    @Test func aShadeIsHowFarOpenOverTheHour() throws {
        var room = Room()
        room.lamp()
        // Never recorded: it's left out of the average, and hatched in its own row.
        room.shades.append(HomeUsageShade(id: "lost", name: "Lost", roomID: "Den"))
        room.shade("one", (1...7).flatMap { [(date(3, $0, 8), 80), (date(3, $0, 8, 30), 0)] })
        room.shade("two", (1...7).map { (date(3, $0, 7), 100) })
        let lane = try lane(HomeUsageTogether(room.usage(), kinds: [.lights]), .shade)
        #expect(lane.strip.most == 100 && amount(lane.strip.squares[8]) == 70)
        #expect(lane.devices.map { amount($0.strip.squares[8]) } == [nil, 40, 100])
        #expect(lane.devices[0].strip.squares[8] == .notRecorded && lane.devices[1].strip.squares[10] == .nothing)
    }

    @Test func severalLightSensorsAreAveraged() throws {
        var room = Room()
        room.lux("a") { _ in 20 }
        room.lux("b") { _ in 60 }
        room.lamp()
        let lane = try lane(HomeUsageTogether(room.usage(), kinds: [.lights]), .brightness)
        #expect(amount(lane.strip.squares[12]) == 40 && lane.lights == nil)
    }

    @Test func onlyWhenTakesDaysWhenEachChoiceWasTrueForMostOfTheHour() throws {
        let usage = den().usage()
        var when = HomeUsageWhen()
        when[.inUse] = .first
        // Half of the hour on Mar 2 is neither.
        #expect(usage.matching(when, nil)[8].map { $0 - 7 } == [0, 2])
        when[.inUse] = .second
        #expect(usage.matching(when, nil)[8].map { $0 - 7 } == [3, 4, 5, 6])
        // Any shade open makes it open; from 9:30 it's only the second.
        when = HomeUsageWhen()
        when[.shade] = .first
        #expect(usage.matching(when, nil)[7].isEmpty == false && usage.matching(when, nil)[8].isEmpty)
        when[.shade] = .second
        when[.lights] = .first
        #expect(usage.matching(when, nil)[20].count == 7 && usage.matching(when, nil)[19].isEmpty)
        let together = HomeUsageTogether(usage, kinds: [.lights], when: when)
        #expect(together.match == .init(hours: 14, days: 7, of: 7))
        #expect(together.match.map(HomeUsageText.match) == "14 hours match, on 7 of 7 days")
        #expect(together.lanes.allSatisfy { $0.strip.squares[19] == .unmatched })
        let lit = try lane(together, .lights)
        #expect(amount(lit.strip.squares[20]) == 3600)
    }

    @Test func hoursNotRecordedMatchNeither() {
        var room = Room()
        room.lamp()
        room.shade("shade", (1...7).map { (date(3, $0, 6), 50) }, gaps: [date(3, 3, 0)..<date(3, 4, 0)])
        let usage = room.usage()
        for choice in [HomeUsageWhen.Choice.first, .second] {
            var when = HomeUsageWhen()
            when[.shade] = choice
            #expect(!usage.matching(when, nil)[12].contains(9))
        }
        // What it can't go by isn't in the way.
        var when = HomeUsageWhen()
        when[.daylight] = .first
        #expect(!when.only(usage.topics(nil)).isActive && HomeUsageTogether(usage, kinds: [.lights], when: when).match == nil)
    }

    @Test func aChoiceGoesRoundToAny() {
        var when = HomeUsageWhen()
        #expect(when.next(.shade) == .first)
        when[.shade] = .first
        #expect(when.next(.shade) == .second && when.isActive)
        when[.shade] = .second
        #expect(when.next(.shade) == nil)
    }

    @Test func daysTheClocksChangeStillLineUp() throws {
        var room = Room()
        room.now = date(3, 15, 12)
        room.from = date(3, 1)
        room.lamp()
        // Open 1 AM to 4 AM on Sunday, March 14, 2027, when 2 AM doesn't come.
        room.shade("shade", [(date(3, 14, 1), 100), (date(3, 14, 4), 0)])
        room.lux { _ in 20 }
        let usage = room.usage(), patterns = try #require(usage.patterns), sunday = 13
        #expect(patterns.position([sunday], 1) == 100 && patterns.position([sunday], 2) == nil && patterns.position([sunday], 3) == 100 && patterns.position([sunday], 4) == 0)
        var when = HomeUsageWhen()
        when[.shade] = .second
        #expect(usage.matching(when, nil)[1] == [sunday] && usage.matching(when, nil)[2].isEmpty)
    }

    @Test func theHoursPopoverSaysHowTheRoomWas() throws {
        let usage = den().usage(), calendar = HomeUsageTests.calendar()
        let together = HomeUsageTogether(usage, kinds: [.lights])
        func values(_ moment: HomeUsageTogether.Moment) -> [String] {
            moment.lines.map { ([HomeUsageText.value($0)] + [HomeUsageText.detail($0)].compactMap(\.self)).joined(separator: " ") }
        }
        // They're in it though their rows are hidden.
        let night = together.moment(3, of: [], in: usage, isRoom: true)
        #expect(night.lines.map(\.type) == [.inUse, .shade, .shade, .brightness])
        #expect(values(night)[0] == "Vacant" && values(night)[3] == "20 lux")
        #expect(HomeUsageText.when(night, calendar) == "Average of 7 days")
        let morning = values(together.moment(8, of: [], in: usage, isRoom: true))
        #expect(morning[1] == "Open 60 min at 80%")
        var when = HomeUsageWhen()
        when[.inUse] = .first
        let narrowed = HomeUsageTogether(usage, kinds: [.lights], when: when)
        #expect(HomeUsageText.when(narrowed.moment(8, of: [], in: usage, isRoom: true), calendar) == "Average of 2 days that match")
        let none = narrowed.moment(9, of: [], in: usage, isRoom: true)
        #expect(none.lines.isEmpty && HomeUsageText.when(none, calendar) == "No days match at this hour")
    }

    @Test func rowsReadAsWords() {
        let calendar = HomeUsageTests.calendar()
        var squares = [HomeUsage.Square](repeating: .nothing, count: 24)
        func row(_ type: HomeUsageType, _ lights: [Double?]? = nil) -> String {
            HomeUsageText.wholeRow(squares, type, calendar, lights: lights).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(row(.shade) == "Shut" && row(.brightness) == "Dark")
        squares[12] = .amount(80)
        squares[13] = .unmatched
        #expect(row(.shade) == "Most open 12 to 1 PM, 80%. No days match at 1 hour")
        #expect(row(.brightness, .init(repeating: 5, count: 24)) == "Brightest 12 to 1 PM, 80 lux, about 5 from lights. No days match at 1 hour")
    }

    // MARK: What starts hidden (R2)

    @Test func aRoomStartsWithItsFourAndKeepsAChoice() throws {
        let name = "HomeUsagePatternsTests.hidden", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let starts = HomeUsageHidden.patterns
        #expect(starts == [.media, .air, .heating, .doors, .locks])
        var hidden = HomeUsageHidden(defaults)
        #expect(hidden["Den", initial: starts] == starts && hidden["Hall"].isEmpty)
        for type in starts { hidden.toggle(type, in: "Den", initial: starts) }
        // Everything shown is a choice, and stays one.
        #expect(HomeUsageHidden(defaults)["Den", initial: starts].isEmpty)
        hidden.toggle(.air, in: "Den", initial: starts)
        #expect(HomeUsageHidden(defaults)["Den", initial: starts] == [.air])
    }

    // MARK: Sunrise and sunset (R9)

    /// Published times, to within 2 minutes.
    @Test(arguments: [
        ("America/New_York", 40.7, -74.0, 6, 21, "05:25", "20:31"), ("America/Chicago", 41.9, -87.6, 12, 21, "07:15", "16:23"),
        ("Europe/London", 51.5, -0.1, 6, 21, "04:43", "21:21"), ("Australia/Sydney", -33.9, 151.2, 12, 21, "05:41", "20:05"),
    ])
    func sunTimesMatchPublishedOnes(_ zone: String, _ latitude: Double, _ longitude: Double, _ month: Int, _ day: Int, _ rise: String, _ set: String) throws {
        let calendar = HomeUsageTests.calendar(zone)
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
        guard case .light(let light) = HomeUsageSun.day(UsageDate(containing: date, calendar: calendar), HomeUsagePlace(latitude: latitude, longitude: longitude), calendar) else {
            Issue.record("No sunrise")
            return
        }
        func minutes(_ second: Int) -> Int {
            let time = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(second)))
            return time.hour! * 60 + time.minute!
        }
        func minutes(_ text: String) -> Int { let parts = text.split(separator: ":").compactMap { Int($0) }; return parts[0] * 60 + parts[1] }
        #expect(abs(minutes(light.lowerBound) - minutes(rise)) <= 2 && abs(minutes(light.upperBound) - minutes(set)) <= 2)
    }

    @Test func farNorthTheSunStaysUpOrDown() {
        let calendar = HomeUsageTests.calendar("Europe/Oslo"), place = HomeUsagePlace(latitude: 69.65, longitude: 18.96)
        #expect(place.latitude == 69.7 && place.longitude == 19)
        #expect(HomeUsageSun.day(UsageDate(containing: date(6, 21, 12), calendar: calendar), place, calendar) == .always)
        #expect(HomeUsageSun.day(UsageDate(containing: date(12, 21, 12), calendar: calendar), place, calendar) == .never)
    }

    @Test func daytimeGoesByEachDaysOwnSun() throws {
        let usage = den().usage(), place = HomeUsagePlace(latitude: 40.7, longitude: -74)
        let sun = HomeUsageSun(place, days: usage.clock.days, shown: usage.shown, calendar: usage.calendar)
        // Early March: about 6:25 AM to 5:50 PM.
        let sunrise = try #require(sun.sunrise), sunset = try #require(sun.sunset)
        #expect(abs(sunrise - 6.4) < 0.15 && abs(sunset - 17.8) < 0.15)
        #expect(usage.topics(sun).last == .sun)
        var when = HomeUsageWhen()
        when[.sun] = .first
        let daytime = usage.matching(when, sun)
        #expect(daytime[12].count == 7 && daytime[17].count == 7 && daytime[20].isEmpty && daytime[5].isEmpty)
        when[.sun] = .second
        #expect(usage.matching(when, sun)[20].count == 7)
        // Days nothing was recorded don't match, dark or not.
        var late = Room()
        late.from = date(3, 6)
        late.lamp()
        late.lux { _ in 20 }
        #expect(late.usage().matching(when, sun)[20].count == 2)
        #expect(HomeUsageText.clock(time: 7.32, HomeUsageTests.calendar()).replacingOccurrences(of: "\u{202F}", with: " ") == "7:20 AM")
    }

    // MARK: The sample home and the card (R11)

    @MainActor private static func sample(_ range: HomeUsageRange) async throws -> HomeUsageReport {
        let devices = HomeUsageTests.sampleDevices(), room = try #require(devices.first { $0.room == "Living Room" }).roomID
        let pattern = try #require(HomeUsagePatterns.Room.make(SampleHomeStore.otherRooms()) { _ in RoomChoices() }.first { $0.id == room })
        #expect(pattern.shades.count == 1 && pattern.lights.count == 2)
        guard case .report(let report) = await SampleUsage.library().homeUsage(devices.filter { $0.roomID == room }, range: range, room: pattern)
        else { throw CancellationError() }
        return report
    }

    @Test(arguments: HomeUsageRange.allCases)
    @MainActor func theSampleLivingRoomHasAllFour(_ range: HomeUsageRange) async throws {
        let report = try await Self.sample(range), usage = report.usage
        // Its lights are a row, or one for each kind (F41).
        let types = Set(report.together.lanes.map(\.type))
        #expect(types.isSuperset(of: HomeUsageType.patterns.subtracting(HomeUsageType.lightKinds).subtracting([.lights])))
        #expect(types.contains(.lights) != types.isSuperset(of: HomeUsageType.lightKinds))
        #expect(usage.topics(nil) == [.inUse, .shade, .daylight, .lights])
        let lights = try #require(try lane(report.together, .brightness).lights)
        let evening = try #require(lights[20])
        #expect(abs(evening - 105) < 12)
        // Someone's in it, behind a shut shade, with a light on.
        var when = HomeUsageWhen()
        when[.inUse] = .first
        when[.shade] = .first
        #expect((HomeUsageTogether(usage, kinds: [.lights], when: when).match?.hours ?? 0) > 5)
    }

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5])
    @MainActor func theCardFitsAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let report = try await Self.sample(.week), name = "HomeUsagePatternsTests.fits"
        let model = HomeUsageModel(hidden: HomeUsageHidden(try #require(UserDefaults(suiteName: name))))
        for (width, isWide) in [(343.0, false), (760.0, true)] where !(isWide && size.isAccessibilitySize) {
            let card = HomeUsageTogetherCard(report: report, room: "room", labels: 84, isWide: isWide, model: model)
            let fitted = UIHostingController(rootView: card.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: 5_000))
            #expect(fitted.width < width + 1 && fitted.height > 200, "\(fitted)")
        }
        let moment = report.together.moment(20, of: [], in: report.usage, isRoom: true)
        let popover = HomeUsageTogetherPopover(moment: moment, usage: report.usage, isRoom: true)
        #expect(UIHostingController(rootView: popover.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 300, height: 2_000)).width <= 300)
        let sun = HomeUsageSun(HomeUsagePlace(latitude: 40, longitude: -75), days: report.usage.clock.days, shown: report.usage.shown, calendar: report.usage.calendar)
        let times = HomeUsageSunTimes(sun: sun, calendar: report.usage.calendar, isLarge: size.isAccessibilitySize)
        #expect(UIHostingController(rootView: times.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 230, height: 500)).width <= 230)
    }

    /// Sunrise and sunset aren't only for a room with a shade or a light sensor (R9).
    @Test(arguments: ["Bedroom", "Hall", nil])
    @MainActor func everyRoomAndTheWholeHomeGetTheSun(_ name: String?) async throws {
        let devices = HomeUsageTests.sampleDevices().filter { name == nil || $0.room == name }
        try #require(!devices.isEmpty)
        guard case .report(let report) = await SampleUsage.library().homeUsage(devices, range: .week) else { throw CancellationError() }
        #expect(report.usage.patterns == nil)
        let narrowed = HomeUsageNarrowed(), when = HomeUsageWhen()
        let without = narrowed.reading(report, when, nil), with = narrowed.reading(report, when, HomeUsagePlace(latitude: 40, longitude: -75))
        #expect(without.sun == nil && with.sun?.sunrise != nil && with.sun?.sunset != nil)
        // The rows' numbers are the report's own either way.
        #expect(with.together.lanes == report.together.lanes && without.together.lanes == report.together.lanes)
        // No Only When where there was none; Daytime joins the others where there was.
        #expect(with.topics == (without.topics.isEmpty ? [] : without.topics + [.sun]))
        if name == nil { #expect(with.topics.isEmpty) }
    }

    @Test func theLayoutPutsButtonsBesideTheRowsOnlyWhereTheyFit() {
        #expect(!HomeUsageLayout(width: 402).isCardWide && !HomeUsageLayout(width: 834).isCardWide)
        #expect(HomeUsageLayout(width: 1194).isCardWide && !HomeUsageLayout(width: 1194, isLargeText: true).isCardWide)
    }

    /// Other rooms' reports aren't taken for one with its shades.
    @Test @MainActor func aRoomsReportIsKeptApartFromOneWithout() async throws {
        let library = SampleUsage.library(), devices = HomeUsageTests.sampleDevices().filter { $0.room == "Living Room" }
        guard case .report(let plain) = await library.homeUsage(devices, range: .week),
              case .report(let room) = await library.homeUsage(devices, range: .week, room: .init(id: devices[0].roomID, shades: [])) else {
            Issue.record("No report")
            return
        }
        #expect(plain.usage.patterns == nil && room.usage.patterns != nil)
    }
}
