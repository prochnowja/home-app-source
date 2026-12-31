import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// P3d - Home Usage: the days-by-hours table and what's asked of it (H3 to H9, H12), with made-up
/// devices and times.
struct HomeUsageTests {
    nonisolated static func calendar(_ zone: String = "America/New_York") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    /// A made-up home's blocks. Everything not given is off, while it's recorded.
    nonisolated struct Home {
        var calendar = HomeUsageTests.calendar()
        /// Noon on a Monday, so the week shown is Monday Mar 1 to Sunday Mar 7, 2027.
        var now = HomeUsageTests.date(3, 8, 12)
        var blocks = UsageBlocks()
        var identities: [UsageServiceIdentity] = []
        var devices: [HomeUsageDevice] = []

        func second(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

        /// On during `on`, recorded during `recorded`.
        mutating func record(_ id: String, room: String = "Den", what: String = "power", kind: String = "light", values: (on: Double, off: Double) = (1, 0),
                             _ on: [Range<Date>], recorded: [Range<Date>]) {
            identities.append(UsageServiceIdentity(service: id, accessory: id, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
            let device = UsageID.home(id)
            let on = on.map { second($0.lowerBound)..<second($0.upperBound) }.sorted { $0.lowerBound < $1.lowerBound }
            for range in recorded.map({ second($0.lowerBound)..<second($0.upperBound) }) {
                let active = UsageRanges.intersection(on, [range])
                let spans = active.map { ($0, values.on) } + UsageRanges.subtract(active, from: range).map { ($0, values.off) }
                for (span, value) in spans.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
                    blocks.append(device, what, from: span.lowerBound, to: span.upperBound, value: value,
                                  changed: value == values.on && on.contains { $0.lowerBound == span.lowerBound }, app: nil)
                }
                for block in UsageBlock.index(at: range.lowerBound)...UsageBlock.index(at: range.upperBound - 1) {
                    blocks.setRoom(UsageID.home(room), of: device, at: block * UsageBlock.seconds)
                }
            }
        }

        mutating func device(_ id: String, _ kind: HomeUsageKind = .lights, subject: UsageSubject.Kind = .light, services: [String]? = nil, room: String = "Den") {
            devices.append(HomeUsageDevice(id: id, name: id, room: room, roomID: room, kind: kind, subject: UsageSubject(kind: subject, services: services ?? [id])))
        }

        func usage(_ range: HomeUsageRange = .week, room: String? = nil, heating: [String] = [], sensors: [HomeUsageSensors] = [], seen: Date? = nil, fetch: UsageFetch? = nil) -> HomeUsage {
            var directory = UsageDirectory()
            directory.update(with: identities)
            let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(blocks.loaded.values)),
                                         heartbeat: UsageHeartbeat(home: seen ?? now, media: seen ?? now))
            return HomeUsage(devices, range: range, room: room.map { .init(id: $0, shades: [], heating: heating) }, sensors: sensors, keys: UsageKeys(identities), snapshot: snapshot, fetch: fetch, now: now, calendar: calendar)
        }
    }

    nonisolated static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ calendar: Calendar = calendar()) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { Self.date(month, day, hour, minute) }

    /// The two weeks before `now`, whole.
    private var all: [Range<Date>] { [date(2, 22, 0)..<date(3, 8, 12)] }

    /// The same hours on each of these days.
    private func every(_ days: ClosedRange<Int>, _ from: Int, _ to: Int, month: Int = 3) -> [Range<Date>] {
        days.map { date(month, $0, from)..<date(month, $0, to) }
    }

    nonisolated private func amount(_ square: HomeUsage.Square) -> Double? { if case .amount(let value) = square { value } else { nil } }

    private func report(_ usage: HomeUsage, _ kinds: Set<HomeUsageKind> = [.lights], firstDay: Date? = nil) -> HomeUsageReport {
        HomeUsageReport(usage, kinds: kinds, heartbeat: UsageHeartbeat(), firstDay: firstDay)
    }

    // MARK: Days and hours (H3, H12)

    @Test func aRangeIsFullDaysEndingYesterdayAndTheSameLengthBefore() {
        for range in HomeUsageRange.allCases {
            let days = HomeUsage.days(range, now: date(3, 8, 0, 1), calendar: Self.calendar())
            #expect(days.count == 2 * range.days)
            #expect(days.last?.start == date(3, 7, 0))
            #expect(zip(days, days.dropFirst()).allSatisfy { $0.range.upperBound == $1.range.lowerBound })
        }
    }

    @Test func onAcrossMidnightIsSplitByHourAndDay() throws {
        var home = Home()
        home.record("lamp", [date(3, 3, 22, 30)..<date(3, 4, 1, 15)], recorded: all)
        home.device("lamp")
        let usage = home.usage()
        // Wednesday and Thursday.
        let wednesday = usage.rows[2], thursday = usage.rows[3]
        func value(_ row: HomeUsage.Row, _ hour: Int) -> Double? { amount(usage.square(usage.entries, .lights, .all, row, hour)) }
        #expect(value(wednesday, 22) == 1800 && value(wednesday, 23) == 3600)
        #expect(value(thursday, 0) == 3600 && value(thursday, 1) == 900)
        #expect(usage.square(usage.entries, .lights, .all, thursday, 2) == .nothing)
        #expect(abs(try #require(usage.total(usage.entries, .all, usage.shown)) * 7 - 2.75 * 3600) < 0.01)
    }

    @Test func theHourTheClocksSkipIsntCountedOrUnrecorded() throws {
        // Clocks go from 2 to 3 AM on Sunday, March 14, 2027.
        var home = Home()
        home.now = date(3, 15, 12)
        home.record("lamp", [date(3, 14, 0)..<date(3, 15, 0)], recorded: [date(3, 1, 0)..<date(3, 15, 12)])
        home.device("lamp")
        let usage = home.usage(), sunday = usage.rows[6]
        #expect(usage.clock.days[sunday.days[0]].range.count == 23 * 3600)
        #expect(usage.square(usage.entries, .lights, .all, sunday, 2) == .skipped)
        #expect(amount(usage.square(usage.entries, .lights, .all, sunday, 1)) == 3600)
        #expect(amount(usage.square(usage.entries, .lights, .all, sunday, 3)) == 3600)
        #expect(usage.moment(.lights, .all, row: sunday, hour: 2).lines.isEmpty)
        // All day on is all of that day, and the hour still counts on the others.
        #expect(usage.total(usage.entries, .all, sunday.days[0]..<sunday.days[0] + 1) == Double(23 * 3600))
        #expect(usage.square(usage.entries, .lights, .all, usage.rows[5], 2) == .nothing)
    }

    @Test func theHourTheClocksRepeatIsStillOneHour() throws {
        // 1 to 2 AM comes twice on Sunday, November 7, 2027.
        var home = Home()
        home.now = date(11, 8, 12)
        let one = date(11, 7, 1)
        // On for all of the first one and half of the second.
        home.record("lamp", [one..<one.addingTimeInterval(5400)], recorded: [date(10, 25, 0)..<date(11, 8, 12)])
        home.device("lamp")
        let usage = home.usage(), sunday = usage.rows[6]
        #expect(usage.clock.lengths[sunday.days[0] * 24 + 1] == 7200)
        // An hour's average, so never more than the hour.
        #expect(amount(usage.square(usage.entries, .lights, .all, sunday, 1)) == 2700)
        // What happened that day, though, is the 90 minutes.
        let moment = usage.moment(.lights, .all, row: sunday, hour: 1)
        #expect(moment.lines.map(\.amount) == [5400] && moment.recorded == nil)
        #expect(usage.square(usage.entries, .lights, .all, sunday, 2) == .nothing)
    }

    @Test func aClockChangeOfHalfAnHourWorks() {
        // Lord Howe Island's clocks go back by half an hour on April 4, 2027.
        let calendar = Self.calendar("Australia/Lord_Howe")
        let day = UsageDate(containing: Self.date(4, 4, 12, 0, calendar), calendar: calendar)
        let clock = HomeUsageClock(days: [day], calendar: calendar)
        #expect(day.range.count == 49 * 1800)
        #expect(clock.lengths.reduce(0) { $0 + Int($1) } == day.range.count)
        #expect(clock.lengths.max() == 5400 && clock.seconds([day.range]) == clock.lengths)
    }

    // MARK: Gaps (H8)

    @Test func timeNotRecordedIsNeverOff() throws {
        var home = Home()
        // Tuesday isn't recorded, nor Wednesday from 8 to 8:58 PM. On 8 to 10 PM every day.
        let recorded = [date(2, 22, 0)..<date(3, 2, 0), date(3, 3, 0)..<date(3, 3, 20), date(3, 3, 20, 58)..<date(3, 8, 12)]
        home.record("lamp", every(1...7, 20, 22), recorded: recorded)
        home.device("lamp")
        let usage = home.usage(), entries = usage.entries
        #expect(usage.square(entries, .lights, .all, usage.rows[1], 20) == .notRecorded)
        #expect(usage.square(entries, .lights, .all, usage.rows[1], 3) == .notRecorded)
        // Two minutes say nothing about an hour.
        #expect(usage.square(entries, .lights, .all, usage.rows[2], 20) == .notRecorded)
        #expect(amount(usage.square(entries, .lights, .all, usage.rows[2], 21)) == 3600)
        // Two hours on an average day, as if the gaps weren't there.
        #expect(usage.total(entries, .all, usage.shown) == Double(2 * 3600))
        let moment = usage.moment(.lights, .all, row: usage.rows[1], hour: 20)
        #expect(moment.square == .notRecorded && moment.lines.isEmpty)
        #expect(usage.moment(.lights, .all, row: usage.rows[0], hour: 3).square == .nothing)
        // Its bar is hatched too.
        let bars = report(usage).kinds[0].bars
        #expect(bars.map { $0.value == nil } == [false, true, false, false, false, false, false])
        #expect(!bars[1].isPending)
    }

    @Test func aPartlyRecordedHourSaysWhatHappenedAndHowMuchIsKnown() {
        var home = Home()
        home.record("lamp", [date(3, 3, 20)..<date(3, 3, 21)], recorded: [date(2, 22, 0)..<date(3, 3, 20, 30), date(3, 3, 21)..<date(3, 8, 12)])
        home.device("lamp")
        let usage = home.usage()
        // On for all of what's known: the square is a full hour's color, the popover what was seen.
        #expect(usage.square(usage.entries, .lights, .all, usage.rows[2], 20) == .amount(3600))
        let moment = usage.moment(.lights, .all, row: usage.rows[2], hour: 20)
        #expect(moment.lines.map(\.amount) == [1800] && moment.recorded == 1800)
    }

    @Test func whatHasntReachedThisDeviceIsntCalledUnrecorded() {
        var home = Home()
        let seen = date(3, 6, 12)
        home.record("lamp", every(1...5, 20, 22), recorded: [date(2, 22, 0)..<seen])
        home.device("lamp")
        // This device can't reach iCloud, so nothing can be said about the recorder.
        let behind = home.usage(seen: seen, fetch: UsageFetch())
        #expect(behind.square(behind.entries, .lights, .all, behind.rows[6], 9) == .pending)
        #expect(behind.square(behind.entries, .lights, .all, behind.rows[5], 9) == .nothing)
        // On the Mac it's the recorder that stopped.
        let mac = home.usage(seen: seen)
        #expect(mac.square(mac.entries, .lights, .all, mac.rows[6], 9) == .notRecorded)
    }

    // MARK: Averages of a weekday (H4, H6)

    @Test func aRowAveragesItsWeekdayOverRecordedTimeOnly() throws {
        var home = Home()
        // 30 days ending Sunday, Mar 7: Saturdays Feb 6 to Mar 6. On 8 to 9 PM on two of them, and
        // one of the others isn't recorded.
        let recorded = [date(1, 7, 0)..<date(2, 20, 0), date(2, 21, 0)..<date(3, 8, 12)]
        home.record("lamp", [date(2, 13, 20)..<date(2, 13, 21), date(3, 6, 20)..<date(3, 6, 21)], recorded: recorded)
        home.device("lamp")
        let usage = home.usage(.month), saturday = usage.rows[5]
        #expect(saturday.days.count == 5)
        #expect(amount(usage.square(usage.entries, .lights, .all, saturday, 20)) == 1800)
        let moment = usage.moment(.lights, .all, row: saturday, hour: 20)
        #expect(moment.lines.map(\.amount) == [1800] && moment.averaged == 4 && moment.day == nil)
        #expect(HomeUsageText.when(moment, home.calendar) == "Average of 4 Saturdays")
        #expect(usage.rows.map(\.days.count).reduce(0, +) == 30)
        #expect(home.usage(.quarter).rows.map(\.days.count).reduce(0, +) == 90)
    }

    // MARK: Everything agrees (H4, H5, H6)

    /// The whole sample home, whatever the squircle shows: the number on top is the list's average
    /// (doors: its sum), and every square's popover adds up to its square.
    @Test(arguments: HomeUsageRange.allCases)
    @concurrent nonisolated func theGridTotalListAndPopoverAgree(_ range: HomeUsageRange) async throws {
        let report = await Self.sample(range)
        let usage = report.usage
        #expect(Set(report.kinds.map(\.kind)) == Set(HomeUsageKind.listed))
        for (kind, pages) in report.pages {
            for page in pages {
                let perDay = try #require(page.perDay, "\(kind) \(page.part)")
                // From the list's own numbers, each for as long as it was recorded. One that isn't
                // listed was on under a minute.
                let recorded = usage.entries(kind).compactMap { entry in entry.averaged(page.part, shown: usage.shown).map { (entry.device.id, Double($0.recordedSeconds(usage.shown))) } }
                let weights = Dictionary(uniqueKeysWithValues: recorded), all = weights.values.reduce(0, +)
                let list = page.lines.reduce(0.0) { sum, line in
                    kind.isCounted ? sum + line.total : sum + line.total * (weights[line.device.id] ?? 0) / all
                }
                #expect(abs(list - perDay) < 61, "\(kind) \(page.part) list")
                if !kind.isCounted { #expect(perDay <= 24 * 3600 + 0.01 && perDay <= (page.lines.first?.total ?? 0) + 0.01) }
                for line in page.lines { #expect(abs((line.hours.knownSum ?? 0) - line.total) < 0.01) }
                for (row, squares) in zip(page.rows, page.squares) {
                    for (hour, square) in squares.enumerated() {
                        let moment = usage.moment(kind, page.part, row: row, hour: hour)
                        #expect(moment.square == square)
                        // A single day's partly recorded hour is what was seen, not scaled up.
                        guard moment.recorded == nil else { continue }
                        let sum = moment.lines.reduce(0) { $0 + $1.amount }
                        // An average under a minute isn't listed, so the square can be a little more.
                        let left = (kind.isCounted ? 0.05 : 60.0) * Double(usage.entries(kind).count)
                        #expect(abs(sum - (amount(square) ?? 0)) <= left, "\(kind) \(page.part) \(row.weekday) \(hour)")
                        #expect(moment.lines.map(\.amount) == moment.lines.map(\.amount).sorted(by: >))
                    }
                }
                #expect(page.lines.map(\.total) == page.lines.map(\.total).sorted(by: >))
            }
            // The kind's row on the overview says what its page does.
            let row = try #require(report.kinds.first { $0.kind == kind })
            // Lights' is about the main ones (F41).
            let own = try #require(report.pages(kind, .main)?.first)
            #expect(row.perDay == own.perDay && row.change == own.change)
        }
    }

    /// The same functions given one room's devices say what the whole home says about that room.
    @Test @concurrent nonisolated func aSingleRoomsDevicesGiveThatRoomsNumbers() async throws {
        let home = await Self.sample(.week), devices = await Self.sampleDevices()
        #expect(Set(devices.map(\.room)).count > 3)
        for room in Set(devices.map(\.room)) {
            let own = devices.filter { $0.room == room }
            let report = await Self.sample(.week, own)
            #expect(Set(report.kinds.map(\.kind)) == Set(own.map(\.kind)).subtracting([.locks]))
            for (kind, pages) in report.pages {
                let page = pages[0], whole = try #require(home.pages[kind]?.first)
                let lines = whole.lines.filter { $0.device.room == room }
                #expect(page.lines == lines, "\(room) \(kind)")
                let entries = home.usage.entries(kind).filter { $0.device.room == room }
                #expect(page.perDay == home.usage.perDay(entries, .all, home.usage.shown, counted: kind.isCounted), "\(room) \(kind)")
                for row in page.rows {
                    let evening = report.usage.moment(kind, .all, row: row, hour: 20)
                    #expect(evening.lines == home.usage.moment(kind, .all, row: row, hour: 20).lines.filter { $0.device.room == room })
                }
            }
        }
    }

    // MARK: One room (H13)

    @Test func aPickedRoomHasItsOwnNumberColorsAndChanges() throws {
        var home = Home()
        // Up an hour a day in the Den, down an hour in the Attic: no change at home.
        let before = every(22...28, 18, 20, month: 2)
        home.record("lamp", before + every(1...7, 18, 21), recorded: all)
        home.record("spots", before + every(1...7, 18, 19), recorded: all)
        home.record("door", what: "contact", kind: "contactSensor", [], recorded: all)
        home.device("lamp")
        home.device("spots", room: "Attic")
        home.device("door", .doors, subject: .contact)
        let devices = home.devices
        #expect(HomeUsageRoom.list(devices, picked: nil).map(\.name) == ["Attic", "Den"])
        #expect(HomeUsageRoom.list(devices, picked: .init(id: "Hall", name: "Hall")).map(\.name) == ["Attic", "Den", "Hall"])

        func page(_ room: String?) throws -> HomeUsageReport.Page {
            let selection = HomeUsageSelection(room: room.map { .init(id: $0, name: $0) })
            home.devices = selection.devices(devices)
            return try #require(report(home.usage()).pages[.lights]?.first)
        }
        let whole = try page(nil), den = try page("Den"), attic = try page("Attic")
        #expect(abs((whole.perDay ?? 0) - 2 * 3600) < 0.01 && whole.change == nil && whole.most == 7200)
        #expect(abs((den.perDay ?? 0) - 3 * 3600) < 0.01 && den.lines.map(\.device.name) == ["lamp"])
        #expect(abs((attic.perDay ?? 0) - 3600) < 0.01 && attic.lines.map(\.device.name) == ["spots"])
        #expect(abs((den.change ?? 0) - 3600) < 0.01 && abs((attic.change ?? 0) + 3600) < 0.01)
        // The strongest color is the most that room had on.
        #expect(den.most == 3600 && attic.most == 3600)
    }

    @Test(arguments: HomeUsageRange.allCases)
    @concurrent nonisolated func theRoomsMakeUpTheHome(_ range: HomeUsageRange) async throws {
        let devices = await Self.sampleDevices(), home = await Self.sample(range)
        var rooms: [HomeUsageReport] = []
        for room in HomeUsageRoom.list(devices, picked: nil) { rooms.append(await Self.sample(range, HomeUsageSelection(room: room).devices(devices))) }
        for kind in home.kinds {
            // Each room counts for as long as its devices were recorded; doors add up.
            let shares = rooms.compactMap { room -> (perDay: Double, recorded: Double)? in
                guard let perDay = room.pages[kind.kind]?.first?.perDay else { return nil }
                let recorded = room.usage.entries(kind.kind).compactMap { $0.tally(.all)?.recordedSeconds(room.usage.shown) }.reduce(0, +)
                return (perDay, Double(recorded))
            }
            let recorded = shares.reduce(0) { $0 + $1.recorded }
            let sum = shares.reduce(0) { $0 + $1.perDay * (kind.kind.isCounted ? 1 : $1.recorded / recorded) }
            let whole = try #require(home.pages[kind.kind]?.first)
            #expect(abs(sum - (whole.perDay ?? 0)) < 0.01, "\(kind.kind)")
            let parts = rooms.compactMap { $0.pages[kind.kind]?.first }
            #expect(parts.flatMap(\.lines).count == whole.lines.count)
            for row in 0..<7 {
                for hour in 0..<24 {
                    let sum = parts.compactMap { amount($0.squares[row][hour]) }.reduce(0, +)
                    // A room's square under a minute is left empty.
                    #expect(abs(sum - (amount(whole.squares[row][hour]) ?? 0)) <= 60 * Double(rooms.count), "\(kind.kind) \(row) \(hour)")
                }
            }
        }
    }

    @Test @MainActor func changingRoomOnAKindsPage() async throws {
        let devices = Self.sampleDevices(), rooms = HomeUsageRoom.list(devices, picked: nil)
        func report(_ selection: HomeUsageSelection) async -> HomeUsageReport { await Self.sample(.week, selection.devices(devices)) }
        func parts(_ room: HomeUsageRoom) async -> [HomeUsagePart] { await report(.init(room: room)).pages[.lights]?.map(\.part) ?? [] }
        let bedroom = try #require(rooms.first { $0.name == "Bedroom" })
        #expect(await parts(bedroom) == [.all, .occupied, .vacant])
        var plain: [HomeUsageRoom] = []
        for room in rooms where await parts(room) == [.all] { plain.append(room) }
        let noSensor = try #require(plain.first)
        #expect(!devices.contains { $0.room == "Bedroom" && $0.kind == .heating })

        var selection = HomeUsageSelection(kind: .lights, parts: [.lights: .vacant])
        /// Whether the page that's open stays.
        func pick(_ room: HomeUsageRoom?, open: HomeUsageKind?) -> Bool { selection.pick(room, of: devices, open: open) }

        // A room with a sensor keeps Vacant and the page.
        #expect(pick(bedroom, open: .lights))
        selection.settle(await report(selection))
        let kept = await report(selection)
        #expect(selection.parts[.lights] == .vacant && selection.shownKind(kept) == .lights)

        // One without goes back to All, and it stays there.
        #expect(pick(noSensor, open: .lights))
        selection.settle(await report(selection))
        #expect(selection.parts[.lights] == nil)
        #expect(pick(nil, open: .lights))
        selection.settle(await report(selection))
        #expect(selection.parts[.lights] == nil && selection.devices(devices) == devices)

        // One without a thermostat: iPhone's page closes, and iPad shows the first kind there is.
        selection.kind = .heating
        let plainHome = await report(selection)
        #expect(selection.shownKind(plainHome) == .heating)
        #expect(!pick(bedroom, open: .heating))
        let left = await report(selection)
        #expect(left.pages[.heating] == nil && !left.kinds.contains { $0.kind == .heating })
        #expect(selection.shownKind(left) == .lights && left.kinds.first?.kind == .lights)
        // The overview has nothing to close.
        #expect(pick(nil, open: nil) && pick(bedroom, open: nil))
    }

    @Test func atSevenDaysTheGridAddsUpToEveryDevicesTime() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 23) + every(1...3, 6, 8), recorded: all)
        home.record("spots", every(2...5, 19, 21), recorded: all)
        home.device("lamp")
        home.device("spots")
        let page = try #require(report(home.usage()).pages[.lights]?.first)
        let grid = page.squares.joined().reduce(0) { $0 + (amount($1) ?? 0) }
        #expect(abs(grid / 7 - page.lines.reduce(0) { $0 + $1.total }) < 0.01)
        #expect(abs(grid - Double(35 + 6 + 8) * 3600) < 0.01)
        // The number on top is the average of the two.
        #expect(abs((page.perDay ?? 0) - grid / 7 / 2) < 0.01)
    }

    // MARK: Occupied and Vacant (H5)

    @Test func occupiedAndVacantCountOnlyRoomsWithASensorWhileItWasRecorded() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 22), recorded: all)
        // In use 7 to 9 PM; the sensor isn't recorded on Sunday.
        home.record("sensor", what: "occupancy", kind: "occupancySensor", every(1...6, 19, 21), recorded: [date(2, 22, 0)..<date(3, 7, 0)])
        // A room without one.
        home.record("porch", room: "Porch", every(1...7, 18, 22), recorded: all)
        home.device("lamp")
        home.device("porch")
        let usage = home.usage(), entries = usage.entries
        let lamp = try #require(entries.first { $0.device.id == "lamp" }), porch = try #require(entries.first { $0.device.id == "porch" })
        #expect(porch.tally(.vacant) == nil && porch.tally(.occupied) == nil)
        #expect(usage.total(entries, .all, usage.shown) == Double(8 * 3600))
        #expect(usage.total(entries, .occupied, usage.shown) == Double(2 * 3600))
        #expect(usage.total(entries, .vacant, usage.shown) == Double(2 * 3600))
        // Sunday says nothing either way, though the light's own time is known.
        #expect(usage.square(entries, .lights, .vacant, usage.rows[6], 18) == .notRecorded)
        #expect(usage.square([lamp], .lights, .all, usage.rows[6], 18) == .amount(3600))
        let vacant = usage.moment(.lights, .vacant, row: usage.rows[0], hour: 18)
        #expect(vacant.lines.map(\.device.id) == ["lamp"])
        #expect(usage.moment(.lights, .vacant, row: usage.rows[0], hour: 19).square == .nothing)
        #expect(report(usage).pages[.lights]?.map(\.part) == [.all, .occupied, .vacant])
    }

    @Test func withoutASensorThereIsNothingToCycle() {
        var home = Home()
        home.record("lamp", every(1...7, 18, 22), recorded: all)
        home.device("lamp")
        let report = report(home.usage(), [.lights, .heating])
        #expect(report.pages[.lights]?.map(\.part) == [.all])
        #expect(report.pages[.heating]?.map(\.part) == [.all])
        #expect(report.kinds.map(\.kind) == [.lights, .heating])
    }

    @Test @MainActor func theSampleHomesPartsAreTheOnesInTheSpec() async throws {
        let pages = await Self.sample(.week).pages
        // Every sample device is recorded, so no total leaves anything out.
        #expect(pages.values.joined().flatMap(\.notes) == [])
        #expect(pages[.lights]?.map(\.part) == [.all, .occupied, .vacant])
        // The Bedroom TV is HomeKit's own, which names no app.
        #expect(pages[.media]?.map(\.part) == [.all, .app("Example TV"), .app("Example Kids"), .speakers, .noApp])
        #expect(pages[.air]?.map(\.part) == [.all, .purifiers, .fans, .humidifiers])
        #expect(pages[.heating]?.map(\.part) == [.all])
        // The Doors page goes through With Locks and Without Locks (F54), in numbers of its own.
        #expect(pages[.doors]?.map(\.part) == [.all])
    }

    // MARK: Shared devices (H8, H12)

    @Test func aSwitchAndItsRelayAndAGroupCountOnce() {
        var home = Home()
        home.record("switch", kind: "switch", every(1...7, 18, 22), recorded: all)
        home.record("relay", kind: "switch", every(1...7, 18, 23), recorded: all)
        home.device("switch", services: ["switch", "relay"])
        home.record("left", every(1...7, 6, 8), recorded: all)
        home.record("right", every(1...7, 7, 9), recorded: all)
        home.device("lamps", services: ["left", "right"])
        let usage = home.usage()
        #expect(usage.total(usage.entries, .all, usage.shown) == Double(8 * 3600))
        #expect(usage.moment(.lights, .all, row: usage.rows[0], hour: 7).lines.map(\.amount) == [3600])
        #expect(usage.square(usage.entries, .lights, .all, usage.rows[0], 19) == .amount(3600))
    }

    /// The devices are the cards' own: Show As decides the kind, relays and hidden ones aren't rows.
    @Test @MainActor func showAsHiddenAndRelaysFollowTheRoomsChoices() throws {
        let room = try #require(SampleHomeStore().room)
        func devices(_ choices: RoomChoices) -> [HomeUsageDevice] {
            HomeUsageDevice.make([room], choices: { _ in choices }, saved: { _ in SavedState() })
        }
        func has(_ devices: [HomeUsageDevice], _ service: String, _ kind: HomeUsageKind) -> Int {
            devices.count { $0.kind == kind && $0.subject.services.contains(service) }
        }
        let fan = SampleHomeStore.sampleFanChannelIDs[0]
        let plain = devices(RoomChoices())
        #expect(has(plain, fan, .lights) == 1 && has(plain, fan, .air) == 0)
        let asFan = devices(RoomChoices(fanChannelIDs: [fan]))
        #expect(has(asFan, fan, .lights) == 0 && has(asFan, fan, .air) == 1)
        // A switch is neither a light nor air.
        let asSwitch = devices(RoomChoices(switchChannelIDs: [fan]))
        #expect(has(asSwitch, fan, .lights) == 0 && has(asSwitch, fan, .air) == 0)
        #expect(has(devices(RoomChoices(hiddenChannelIDs: [fan])), fan, .lights) == 0)
        // Its relay is part of it: one row with both services.
        let relays = RelayPairs.decode(SampleHomeStore.sampleRelayPairs)
        let paired = devices(RoomChoices(relays: relays))
        for (channel, relay) in relays {
            let rows = paired.filter { $0.subject.services.contains(channel) || $0.subject.services.contains(relay) }
            #expect(rows.count == 1 && Set(rows[0].subject.services).isSuperset(of: [channel, relay]))
        }
        #expect(Set(plain.map(\.id)).count == plain.count)
    }

    @Test @MainActor func aHomeWithoutAKindLeavesItOut() throws {
        let room = try #require(SampleHomeStore().room)
        let kinds = Set(HomeUsageDevice.make([room], choices: { _ in RoomChoices() }, saved: { _ in SavedState() }).map(\.kind))
        // The sample Bedroom has no thermostat.
        #expect(!kinds.contains(.heating) && kinds.contains(.lights))
        #expect(HomeUsageDevice.make([], choices: { _ in RoomChoices() }, saved: { _ in SavedState() }).isEmpty)
    }

    // MARK: The average device's day (F28)

    @Test func tenLightsOnForFiveHoursEachShowFive() throws {
        var home = Home()
        for number in 1...10 {
            home.record("lamp \(number)", every(1...7, 18, 23), recorded: all)
            home.device("lamp \(number)")
        }
        let report = report(home.usage()), page = try #require(report.pages[.lights]?.first)
        #expect(HomeUsageText.amount(try #require(page.perDay), .lights) == "5 h")
        #expect(page.lines.allSatisfy { $0.total == 5 * 3600 })
        // The overview's row and each day's bar say the same.
        #expect(report.kinds[0].perDay == page.perDay)
        #expect(report.kinds[0].bars.allSatisfy { abs(($0.value ?? 0) - 5 * 3600) < 0.01 })
        // The grid still has all of them.
        #expect(page.most == 36_000)
    }

    @Test func aDeviceCountsForAsLongAsItWasRecorded() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 20), recorded: all)
        // Since Thursday: four of the seven days, 9 hours on each.
        home.record("new", every(4...7, 9, 18), recorded: [date(3, 4, 0)..<date(3, 8, 12)])
        home.device("lamp")
        home.device("new")
        let page = try #require(report(home.usage()).pages[.lights]?.first)
        let each: [Double] = [32_400, 7200]
        #expect(page.lines.map(\.total) == each)
        let hours = 9.0 * 4 + 2 * 7
        #expect(abs((page.perDay ?? 0) - hours / 11 * 3600) < 0.01)
        // One that was never on counts as 0, though it isn't listed.
        home.record("spare", [], recorded: all)
        home.device("spare")
        let more = try #require(report(home.usage()).pages[.lights]?.first)
        #expect(more.lines.count == 2 && abs((more.perDay ?? 0) - hours / 18 * 3600) < 0.01)
        // Always on is a day, however many there are.
        var always = Home()
        for name in ["left", "right"] {
            always.record(name, all, recorded: all)
            always.device(name)
        }
        #expect(report(always.usage()).kinds[0].perDay == Double(24 * 3600))
    }

    @Test func vacantAveragesTheLightsWithASensorAndATypeItsOwnDevices() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 22), recorded: all)
        home.record("spots", every(1...7, 20, 22), recorded: all)
        home.record("sensor", what: "occupancy", kind: "occupancySensor", every(1...7, 19, 21), recorded: all)
        // No sensor here, so it's in All only.
        home.record("porch", room: "Porch", every(1...7, 12, 24), recorded: all)
        home.device("lamp")
        home.device("spots")
        home.device("porch", room: "Porch")
        home.record("purifier", what: "active", kind: "purifier", every(1...7, 0, 10), recorded: all)
        home.record("fan", what: "active", kind: "fan", every(1...7, 0, 2), recorded: all)
        home.device("purifier", .air, subject: .purifier)
        home.device("fan", .air, subject: .fan)
        let report = report(home.usage(), [.lights, .air])
        func hours(_ kind: HomeUsageKind, _ part: HomeUsagePart) throws -> Double {
            try #require(report.pages[kind]?.first { $0.part == part }?.perDay) / 3600
        }
        let expected: [(HomeUsageKind, HomeUsagePart, Double)] = [
            (.lights, .all, 6), (.lights, .vacant, 1.5), (.lights, .occupied, 1.5), (.air, .all, 6), (.air, .purifiers, 10), (.air, .fans, 2),
        ]
        for (kind, part, value) in expected {
            let shown = try hours(kind, part)
            #expect(abs(shown - value) < 1e-6, "\(kind) \(part)")
        }
    }

    /// Every recorded TV counts, also one that never played the app; a speaker doesn't.
    @Test @concurrent nonisolated func anAppAveragesEveryTV() async throws {
        let report = await Self.sample(.week), usage = report.usage
        let entries = usage.entries(.media), tvs = entries.filter { !$0.device.isSpeaker }
        let page = try #require(report.pages[.media]?.first { $0.part == .app("Example Kids") })
        #expect(entries.count > tvs.count && page.lines.count < tvs.count && page.lines.allSatisfy { !$0.device.isSpeaker })
        let recorded = tvs.reduce(0.0) { $0 + Double($1.tallies[.all]?.recordedSeconds(usage.shown) ?? 0) }
        let played = tvs.reduce(0.0) { sum, tv in
            guard let tally = tv.tally(page.part), let day = tally.hours(usage.shown).knownSum else { return sum }
            return sum + day * Double(tally.recordedSeconds(usage.shown))
        }
        #expect(played > 0 && abs((page.perDay ?? 0) - played / recorded) < 0.01)
    }

    @Test func aSpeakerCountsOnlyForAnAppItPlayedOnTheDaysShown() throws {
        let clock = HomeUsageClock(days: HomeUsage.days(.week, now: date(3, 8, 12), calendar: Self.calendar()), calendar: Self.calendar())
        let shown = 7..<14, part = HomeUsagePart.app("Example Music")
        func entry(speaker: Bool, played day: Int?) -> HomeUsageEntry {
            var amount = [Int32](repeating: 0, count: clock.lengths.count)
            if let day { amount[day * 24 + 20] = 3600 }
            var device = HomeUsageDevice(id: "player", name: "Player", room: "Den", roomID: "Den", kind: .media, subject: UsageSubject(kind: .light, services: ["player"]))
            device.isSpeaker = speaker
            let tally = HomeUsageTally(amount: amount, recorded: clock.lengths, spans: [])
            return HomeUsageEntry(device: device, main: [], activity: .playing, tallies: day == nil ? [.all: tally] : [.all: tally, part: tally], turnedOn: [], scenes: [:])
        }
        #expect(entry(speaker: true, played: 10).averaged(part, shown: shown) != nil)
        #expect(entry(speaker: true, played: 3).averaged(part, shown: shown) == nil)
        #expect(entry(speaker: true, played: nil).averaged(part, shown: shown) == nil)
        #expect(entry(speaker: false, played: 3).averaged(part, shown: shown) != nil)
        #expect(entry(speaker: false, played: nil).averaged(part, shown: shown)?.amount.allSatisfy { $0 == 0 } == true)
        #expect(entry(speaker: false, played: nil).device.isIn(part) && !entry(speaker: true, played: nil).device.isIn(part))
        #expect(HomeUsageText.uncounted(1, of: 2, .doors) == "1 of its 2 devices isn’t recorded, so the average may be too low.")
        #expect(HomeUsageText.uncounted(2, of: 3, .lights) == "2 of its 3 devices aren’t recorded, so the average may be off.")
    }

    @Test func theChangeIsTheAverageDevices() {
        var home = Home()
        // Up two hours, and one that's the same: an hour each.
        home.record("lamp", every(22...28, 18, 19, month: 2) + every(1...7, 18, 21), recorded: all)
        home.record("spots", every(22...28, 18, 20, month: 2) + every(1...7, 18, 20), recorded: all)
        home.device("lamp")
        home.device("spots")
        let both = report(home.usage())
        #expect(both.kinds[0].change.map { abs($0 - 3600) < 0.01 } == true && both.kinds[0].change == both.pages[.lights]?.first?.change)
        // One recorded less this week, with nothing used differently, isn't a change.
        var gap = Home()
        gap.record("long", every(22...28, 8, 20, month: 2) + every(1...7, 8, 20), recorded: [date(2, 22, 0)..<date(3, 6, 6)])
        gap.record("never", [], recorded: all)
        gap.device("long")
        gap.device("never")
        let same = report(gap.usage())
        #expect(same.kinds[0].change == nil)
        // The noise rule is about the average: 8 minutes on one of two is 4.
        var small = Home()
        small.record("lamp", every(22...28, 18, 19, month: 2) + (1...7).map { date(3, $0, 18)..<date(3, $0, 19, 8) }, recorded: all)
        small.record("spots", every(22...28, 18, 19, month: 2) + every(1...7, 18, 19), recorded: all)
        small.device("lamp")
        small.device("spots")
        #expect(report(small.usage()).kinds[0].change == nil)
    }

    @Test func doorsStayAddedUp() throws {
        var home = Home()
        for name in ["front", "back"] {
            home.record(name, what: "contact", kind: "contactSensor", (1...7).map { date(3, $0, 8, 5)..<date(3, $0, 8, 6) }, recorded: all)
            home.device(name, .doors, subject: .contact)
        }
        let report = report(home.usage(), [.doors]), page = try #require(report.pages[.doors]?.first)
        #expect(abs((page.perDay ?? 0) - 2) < 1e-9 && abs((page.change ?? 0) - 2) < 1e-9)
        #expect(report.kinds[0].perDay == page.perDay && HomeUsageText.spokenPerDay(2, .doors) == "2 times per day")
        #expect(HomeUsageText.spokenPerDay(5 * 3600, .lights) == "5 hours per day")
    }

    // MARK: When a change shows (H3)

    /// A lamp on `before` minutes a day the week before and `minutes` a day now, with this many
    /// hours of each day recorded.
    private func change(_ minutes: Double, before: Double = 60, recorded hours: Double = 24, beforeRecorded: Double = 24) -> Double? {
        func spans(_ month: Int, _ days: ClosedRange<Int>, _ length: Double) -> [Range<Date>] {
            days.map { date(month, $0, 0)..<date(month, $0, 0).addingTimeInterval(length) }.filter { !$0.isEmpty }
        }
        var home = Home()
        home.record("lamp", spans(2, 22...28, before * 60) + spans(3, 1...7, minutes * 60),
                    recorded: spans(2, 22...28, beforeRecorded * 3600) + spans(3, 1...7, hours * 3600))
        home.device("lamp")
        let usage = home.usage()
        return usage.change(usage.entries, .all, counted: false)?.rounded()
    }

    @Test func aChangeNeedsFiveMinutesAndFivePercent() {
        #expect(change(65) == 300 && change(55) == -300)
        #expect(change(64) == nil && change(56) == nil && change(60) == nil)
        // 5% of 200 minutes is 10.
        #expect(change(210, before: 200) == 600)
        #expect(change(209, before: 200) == nil)
        // From nothing at all.
        #expect(change(5, before: 0) == 300)
        // Doors: 0.3 times a day.
        #expect(HomeUsageRule.change(from: 4, to: 4.3, counted: true) != nil)
        #expect(HomeUsageRule.change(from: 4, to: 4.29, counted: true) == nil)
        #expect(HomeUsageRule.change(from: 10, to: 10.4, counted: true) == nil)
        #expect(HomeUsageRule.change(from: 10, to: 10.5, counted: true) != nil)
    }

    @Test func aChangeNeedsThreeQuartersOfBothSidesRecorded() {
        #expect(change(120, recorded: 18, beforeRecorded: 18) == 3600)
        #expect(change(120, recorded: 17.9) == nil)
        #expect(change(120, beforeRecorded: 17.9) == nil)
        #expect(HomeUsageRule.isEnough(recorded: 75, of: 100) && !HomeUsageRule.isEnough(recorded: 74, of: 100))
    }

    @Test func aKindsChangeLeavesOutDevicesThatCantBeCompared() {
        var home = Home()
        home.record("old", every(1...7, 18, 20) + every(22...28, 18, 19, month: 2), recorded: all)
        // Added this week: all of its time isn't an increase.
        home.record("new", every(1...7, 18, 23), recorded: [date(3, 1, 0)..<date(3, 8, 12)])
        home.device("old")
        home.device("new")
        let usage = home.usage()
        #expect(usage.total(usage.entries, .all, usage.shown) == Double(7 * 3600))
        #expect(usage.change(usage.entries, .all, counted: false) == 3600)
        #expect(usage.perDay(usage.entries, .all, usage.shown, counted: false) == Double(7 * 3600) / 2)
    }

    /// On overnight all along, but the recorder missed 3 to 5 AM every night this week.
    @Test func onlyHoursRecordedOnBothSidesAreCompared() throws {
        func home(evening: Int) -> Home {
            var home = Home()
            let days = (1...7).map { date(3, $0, 0)..<date(3, $0, 3) } + (1...7).map { date(3, $0, 5)..<date(3, $0, 24) }
            home.record("lamp", every(22...28, 2, 6, month: 2) + every(22...28, 18, 20, month: 2) + every(1...7, 2, 6) + every(1...7, 18, evening),
                        recorded: [date(2, 22, 0)..<date(3, 1, 0)] + days.sorted { $0.lowerBound < $1.lowerBound })
            home.device("lamp")
            return home
        }
        let same = report(home(evening: 20).usage()), longer = report(home(evening: 21).usage())
        // The two missing hours are left out of its length, which says so, but aren't a change.
        #expect(same.kinds[0].perDay == 4 * 3600 && same.kinds[0].change == nil)
        #expect(longer.kinds[0].change == 3600)
        #expect(same.pages[.lights]?.first?.notes == ["Some hours weren’t recorded, so the average may be too low."] && same.missesHours([.lights]) && !same.missesHours([]))
        // All of it recorded says nothing.
        var whole = Home()
        whole.record("lamp", every(1...7, 18, 20), recorded: all)
        whole.device("lamp")
        #expect(report(whole.usage()).pages[.lights]?.first?.notes == [] && !report(whole.usage()).missesHours([.lights]))
    }

    /// Two lights with one name can't be told apart, and one was never recorded: the page says the
    /// average leaves them out.
    @Test func devicesLeftOutOfAnAverageAreCounted() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 20), recorded: all)
        home.record("twin", every(1...7, 18, 20), recorded: all)
        home.device("lamp")
        home.device("twin")
        #expect(report(home.usage()).pages[.lights]?.first?.notes == [])
        var other = try #require(home.identities.last)
        (other.service, other.accessory) = ("twin 2", "twin 2")
        home.identities.append(other)
        home.device("twin 2")
        let two = report(home.usage())
        #expect(two.usage.entries.map(\.device.id) == ["lamp"] && two.kinds[0].perDay == 2 * 3600)
        #expect(two.pages[.lights]?.first?.notes == ["2 of its 3 devices aren’t recorded, so the average may be off."])
        // Added since, with nothing yet. Another kind's page has nothing to say about lights.
        home.device("new")
        home.record("purifier", what: "active", kind: "purifier", every(1...7, 9, 10), recorded: all)
        home.device("purifier", .air, subject: .purifier)
        home.device("fan", .air, subject: .fan)
        let more = report(home.usage(), [.lights, .air])
        #expect(more.pages[.lights]?.first?.notes == ["3 of its 4 devices aren’t recorded, so the average may be off."])
        #expect(more.pages[.air]?.first?.notes == ["1 of its 2 devices isn’t recorded, so the average may be off."])
        // Last recorded the week before: this week's average leaves it out too.
        var stopped = Home()
        stopped.record("lamp", every(1...7, 18, 20), recorded: all)
        stopped.record("old", [], recorded: [date(2, 22, 0)..<date(2, 26, 0)])
        stopped.device("lamp")
        stopped.device("old")
        #expect(report(stopped.usage()).pages[.lights]?.first?.notes == ["1 of its 2 devices isn’t recorded, so the average may be off."])
    }

    /// 90 Days compares with the 90 before from the same blocks as the shorter ranges, so what the
    /// daily totals can't tell has a change there too: lights in use or vacant, and devices made of
    /// several services. Off the main thread: half a year takes long enough to hold up other tests.
    @Test @concurrent nonisolated func ninetyDaysCompareEverything() async throws {
        var home = Home()
        let days = HomeUsage.days(.quarter, now: home.now, calendar: home.calendar)
        #expect(Double(home.second(home.now) - days[0].blocks.lowerBound * UsageBlock.seconds) < UsageStore.keep)
        let whole = [days[0].start..<home.now]
        func evenings(_ days: ArraySlice<UsageDate>, _ from: Int, _ to: Int) -> [Range<Date>] {
            days.map {
                home.calendar.date(bySettingHour: from, minute: 0, second: 0, of: $0.start)!..<home.calendar.date(bySettingHour: to, minute: 0, second: 0, of: $0.start)!
            }
        }
        // 6 to 10 PM before and 6 to 9 PM since, in a room in use from 8 PM.
        home.record("lamp", evenings(days[..<90], 18, 22) + evenings(days[90...], 18, 21), recorded: whole)
        home.record("sensor", what: "occupancy", kind: "occupancySensor", evenings(days[...], 20, 23), recorded: whole)
        // Two that overlap by an hour before, and are off since.
        home.record("left", room: "Hall", evenings(days[..<90], 18, 20), recorded: whole)
        home.record("right", room: "Hall", evenings(days[..<90], 19, 21), recorded: whole)
        home.device("lamp")
        home.device("pair", services: ["left", "right"], room: "Hall")
        let usage = home.usage(.quarter)
        let lamp = try #require(usage.entries.first { $0.device.id == "lamp" }), pair = try #require(usage.entries.first { $0.device.id == "pair" })
        #expect(usage.change([lamp], .all, counted: false) == -3600)
        #expect(usage.change([lamp], .occupied, counted: false) == -3600)
        #expect(usage.change([lamp], .vacant, counted: false) == nil)
        #expect(usage.change([pair], .all, counted: false) == Double(-3 * 3600))
    }

    // MARK: The first days (H9)

    @Test func theFirstDaysHaveNothingToCompare() throws {
        var home = Home()
        home.record("lamp", every(5...7, 18, 22), recorded: [date(3, 5, 0)..<date(3, 8, 12)])
        home.device("lamp")
        let first = report(home.usage(), firstDay: date(3, 5, 0))
        #expect(first.hasUsage)
        #expect(first.kinds[0].perDay == 4 * 3600 && first.kinds[0].change == nil)
        // Only today so far: no full day at all.
        var today = Home()
        today.record("lamp", [], recorded: [date(3, 8, 0)..<date(3, 8, 12)])
        today.device("lamp")
        #expect(!report(today.usage(), firstDay: date(3, 8, 0)).hasUsage)
    }

    /// The overview, a room's and a kind's page all ask this, so none of them is left blank (H9).
    @Test func withNothingToShowEveryPageSaysWhy() throws {
        var home = Home()
        home.record("lamp", every(5...7, 18, 22), recorded: [date(3, 5, 0)..<date(3, 8, 12)])
        home.device("lamp")
        home.device("heater", .heating, subject: .thermostat, room: "Attic")
        let devices = home.devices, began = date(3, 5, 0)
        let whole = report(home.usage(), [.lights, .heating], firstDay: began)
        #expect(whole.empty() == nil && whole.empty(.lights) == nil && whole.empty(.heating) == nil)
        #expect(whole.empty(.doors) == .noDevices)

        // A room with the kind but nothing recorded, in a home that's been recorded for days.
        home.devices = devices.filter { $0.room == "Attic" }
        let attic = report(home.usage(), [.heating], firstDay: began)
        #expect(!attic.hasUsage && attic.pages[.heating] != nil)
        #expect(attic.empty() == .nothingRecorded && attic.empty(.heating) == .nothingRecorded)
        #expect(HomeUsageText.empty(.nothingRecorded) == "Nothing was recorded on these days.")

        // Nothing in the last 7 days, though there is in the last 30.
        var old = Home()
        old.record("lamp", every(10...12, 18, 22, month: 2), recorded: [date(2, 10, 0)..<date(2, 13, 0)])
        old.device("lamp")
        #expect(report(old.usage(.month), firstDay: date(2, 10, 0)).empty(.lights) == nil)
        #expect(report(old.usage(.week), firstDay: date(2, 10, 0)).empty(.lights) == .nothingRecorded)

        // Recording began today, or nobody knows when.
        #expect(report(home.usage(), [.heating], firstDay: date(3, 8, 0)).empty(.heating) == .firstDay)
        #expect(HomeUsageText.empty(.firstDay) == "Home Usage shows full days, so the first one shows tomorrow.")
        #expect(report(home.usage(), [.heating]).empty(.heating) == .nothingRecorded)
        #expect(report(home.usage(), []).empty() == .noDevices && HomeUsageText.empty(.noDevices) == "No devices here have usage.")
    }

    /// The Mac's own records and the sample say the same about when recording began.
    @Test func theFirstDayIsKnownBeforeItsOver() async throws {
        func load(_ home: Home, now: Date) async throws -> HomeUsageLoader.Loaded {
            var directory = UsageDirectory(), records: [(String, Data)] = []
            directory.update(with: home.identities)
            let blocks = Array(home.blocks.loaded.values)
            for block in blocks { records.append((UsageStore.blockName(block.index), try UsagePayload.encode(block))) }
            // Only finished days have totals.
            for day in UsageDate.days(of: blocks.map(\.index), calendar: home.calendar) where day.range.upperBound <= home.second(now) {
                records.append((UsageStore.dayName(day, home.calendar), try UsagePayload.encode(UsageDay.make(day, from: UsageHistory(blocks)))))
            }
            records.append((UsageStore.directoryName, try UsagePayload.encode(directory)))
            records.append((UsageStore.heartbeatName, try UsagePayload.encode(UsageHeartbeat(home: now, media: now))))
            let container = HomeData.container(inMemory: true)
            let store = await Task.detached { UsageStore(modelContainer: container) }.value
            try await store.received(records.map { .init(name: $0.0, payload: $0.1, systemFields: Data([1])) }, deleted: [])
            return await HomeUsageLoader.load(store, range: .week, now: now, current: home.calendar)
        }
        func empty(_ loaded: HomeUsageLoader.Loaded, _ devices: [HomeUsageDevice], _ keys: UsageKeys, now: Date) async -> HomeUsageReport.Empty? {
            await HomeUsageLoader.report(devices, loaded, range: .week, keys: keys, fetch: nil, now: now).empty(.lights)
        }
        var home = Home()
        home.record("lamp", [date(3, 8, 9)..<date(3, 8, 10)], recorded: [date(3, 8, 8, 20)..<date(3, 9, 12)])
        home.device("lamp")
        home.device("spare", room: "Attic")
        let keys = UsageKeys(home.identities), attic = home.devices.filter { $0.room == "Attic" }
        var first = home
        first.blocks = UsageBlocks()
        first.identities = []
        first.record("lamp", [date(3, 8, 9)..<date(3, 8, 10)], recorded: [date(3, 8, 8, 20)..<date(3, 8, 12)])

        // The first day, from only today's blocks.
        let today = try await load(first, now: date(3, 8, 12))
        #expect(today.firstDay == date(3, 8, 0))
        #expect(await empty(today, home.devices, keys, now: date(3, 8, 12)) == .firstDay)
        // The day after: there's a page, and a room with nothing says that, not tomorrow.
        let next = try await load(home, now: date(3, 9, 12))
        #expect(next.firstDay == date(3, 8, 0))
        #expect(await empty(next, home.devices, keys, now: date(3, 9, 12)) == nil)
        #expect(await empty(next, attic, keys, now: date(3, 9, 12)) == .nothingRecorded)

        // The sample home, the same way, on its first day and its third.
        let now = Date.now, midnight = Calendar.current.startOfDay(for: now), noon = midnight.addingTimeInterval(12 * 3600)
        func sample(_ days: Int) async -> HomeUsageLoader.Loaded {
            await HomeUsageLoader.sample({ now, _ in SampleUsage.snapshot(now: now, offline: false, days: days) }, range: .week, now: noon)
        }
        let one = await sample(1), three = await sample(3), devices = Self.sampleDevices()
        #expect(one.firstDay == midnight)
        #expect(await empty(one, devices, SampleUsage.keys, now: noon) == .firstDay)
        #expect(three.firstDay == Calendar.current.date(byAdding: .day, value: -2, to: midnight))
        #expect(await empty(three, devices, SampleUsage.keys, now: noon) == nil)
    }

    // MARK: Who sees it (H1, H13)

    /// Rooms and a room use the same menu item, which is there for the Setup role only.
    @Test @MainActor func onlySetupHasTheMenuItem() {
        for role in [AppRole.setup, .everyday, .kid] {
            let item = UIHostingController(rootView: HomeUsageMenuButton(role: role) {}).sizeThatFits(in: CGSize(width: 300, height: 300))
            #expect(HomeUsageAccess.isShown(role: role) == (role == .setup))
            #expect((item.width > 0 && item.height > 0) == (role == .setup), "\(role) \(item)")
        }
    }

    // MARK: Doors and heating

    @Test func doorsAreTimesOpenedAndHeatingIsOnlyHeating() throws {
        var home = Home()
        let opened = [date(3, 1, 8, 5)..<date(3, 1, 8, 6), date(3, 1, 8, 40)..<date(3, 1, 9, 20), date(3, 2, 8)..<date(3, 2, 8, 1)]
        home.record("door", what: "contact", kind: "contactSensor", opened, recorded: all)
        home.device("door", .doors, subject: .contact)
        home.record("thermostat", what: "heatingCooling", kind: "thermostat", [date(3, 1, 6)..<date(3, 1, 7)], recorded: all)
        home.device("thermostat", .heating, subject: .thermostat)
        let usage = home.usage()
        let doors = usage.entries(.doors)
        // One left open into the next hour was opened once.
        #expect(usage.square(doors, .doors, .all, usage.rows[0], 8) == .amount(2))
        #expect(usage.square(doors, .doors, .all, usage.rows[0], 9) == .nothing)
        #expect(abs(try #require(usage.total(doors, .all, usage.shown)) - 3.0 / 7) < 1e-9)
        #expect(usage.square(usage.entries(.heating), .heating, .all, usage.rows[0], 6) == .amount(3600))
    }

    // MARK: The home's calendar (H3)

    @Test func theHomesTimeZoneComesFromItsDailyTotals() {
        let home = Self.calendar("America/Chicago"), away = Self.calendar("Asia/Tokyo")
        let days = [date(1, 10, 12), date(3, 14, 12), date(7, 1, 12)].map { date in
            let day = UsageDate(containing: date, calendar: home)
            return UsageDay(start: day.range.lowerBound, end: day.range.upperBound, totals: [:])
        }
        let found = HomeUsageLoader.homeCalendar(days, current: away)
        for day in days {
            let start = Date(timeIntervalSince1970: TimeInterval(day.start))
            #expect(found.startOfDay(for: start) == start)
        }
        #expect(HomeUsageLoader.homeCalendar(days, current: home) == home)
        #expect(HomeUsageLoader.homeCalendar([], current: away) == away)
    }

    // MARK: Words

    @Test func theWordsReadAsInTheMockup() {
        let calendar = Self.calendar()
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }
        #expect(plain(HomeUsageText.hours(20, calendar)) == "8 to 9 PM")
        #expect(plain(HomeUsageText.hours(11, calendar)) == "11 AM to 12 PM")
        #expect(plain(HomeUsageText.hours(23, calendar)) == "11 PM to 12 AM")
        #expect(HomeUsageText.weekday(0, calendar) == "Monday" && HomeUsageText.shortWeekday(6, calendar) == "Sun")
        #expect(HomeUsageText.change(3900, .lights) == "▲ 1 h 5 min" && HomeUsageText.change(-0.5, .doors) == "▼ 0.5 times")
        #expect(HomeUsageText.spokenChange(3900, .lights) == "up 1 hour, 5 minutes")
        #expect(HomeUsageText.perHour(8280, .lights) == "2.3 on at once")
        #expect(HomeUsageText.perHour(2520, .heating) == "42 min of the hour")
        #expect(HomeUsageText.perHour(1.2, .doors) == "1.2 times an hour")
        #expect(HomeUsageText.square(.nothing, .doors) == "Nothing opened" && HomeUsageText.square(.notRecorded, .lights) == "Not recorded")
        #expect(HomeUsageText.inHour(3600, .lights) == "60 min" && HomeUsageText.inHour(20, .lights) == "20 sec")
    }

    // MARK: All Together (T1 to T5)

    private func lane(_ report: HomeUsageReport, _ type: HomeUsageType) throws -> HomeUsageTogether.Lane {
        try #require(report.together.lanes.first { $0.type == type })
    }

    /// Each row has all of its kind's devices added up, as the grid does, and what it opens to adds up to it.
    @Test(arguments: HomeUsageRange.allCases)
    @concurrent nonisolated func theCardsRowsMatchTheKindsPages(_ range: HomeUsageRange) async throws {
        let report = await Self.sample(range)
        #expect(report.together.lanes.map(\.type) == HomeUsageType.allCases.filter { $0 != .shade && $0 != .brightness && !HomeUsageType.lightKinds.contains($0) })
        // Doors and locks are apart: time any was open, once (`HomeUsageOpenTests`).
        for lane in report.together.lanes where lane.type != .doors && lane.type != .locks {
            func sum(_ strip: HomeUsageTogether.Strip) -> Double { strip.squares.compactMap(amount).reduce(0, +) }
            // An hour under a minute is drawn as nothing.
            let least = 60.0
            #expect(abs(lane.rooms.reduce(0) { $0 + sum($1.strip) } - sum(lane.strip)) <= least * 24 * Double(lane.rooms.count), "\(lane.type) rooms")
            #expect(lane.strip.most == lane.strip.squares.compactMap(amount).max())
            guard let kind = lane.type.kind else { continue }
            let page = try #require(report.pages[kind]?.first), total = try #require(report.usage.total(report.usage.entries(kind), .all, report.usage.shown))
            #expect(abs(sum(lane.strip) - total) <= least * 24, "\(kind) total")
            for line in page.lines {
                let row = try #require(lane.devices.first { $0.id == line.device.id })
                #expect(abs(sum(row.strip) - line.total) <= least * 24, "\(kind) device")
            }
        }
    }

    @Test func inUseIsTheRoomsSensorAveragedOverRecordedTime() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 19), recorded: all)
        // In use 7 to 9 PM on two of six recorded days.
        home.record("sensor", what: "occupancy", kind: "occupancySensor", every(1...2, 19, 21), recorded: [date(2, 22, 0)..<date(3, 7, 0)])
        home.device("lamp")
        let inUse = try lane(report(home.usage()), .inUse)
        #expect(amount(inUse.strip.squares[19]).map { abs($0 - 1200) < 0.01 } == true)
        #expect(inUse.strip.squares[18] == .nothing && inUse.days[19].count == 6)
        #expect(inUse.devices.isEmpty && inUse.rooms.map(\.name) == ["Den"])
    }

    /// A type the room doesn't have, and In Use without a sensor, have no row.
    @Test func aRoomsRowsAreOnlyWhatItHas() {
        var home = Home()
        home.record("lamp", every(1...7, 18, 19), recorded: all)
        home.record("door", what: "contact", kind: "contactSensor", [], recorded: all)
        home.device("lamp")
        home.device("door", .doors, subject: .contact)
        #expect(report(home.usage(), [.lights, .doors]).together.lanes.map(\.type) == [.lights, .doors])
    }

    @Test func allRoomsOpensToRoomsAndARoomToItsDevices() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 19), recorded: all)
        home.record("spots", every(1...7, 18, 21), recorded: all)
        home.record("porch", every(1...7, 18, 22), recorded: all)
        home.device("lamp")
        home.device("spots")
        home.device("porch", room: "Attic")
        // Never recorded: it has a row, which says so.
        home.device("closet")
        let lights = try lane(report(home.usage()), .lights)
        #expect(lights.rooms.map(\.name) == ["Attic", "Den"] && lights.rooms.map(\.id) == ["Attic", "Den"])
        #expect(lights.devices.map(\.name) == ["porch", "spots", "lamp", "closet"])
        #expect(lights.devices[3].strip.squares.allSatisfy { $0 == .notRecorded })
        // The type goes by its own busiest hour, a device by a full one.
        #expect(lights.strip.most == 3 * 3600 && lights.devices[0].strip.most == 3600)
        #expect(lights.rooms[1].strip.most == 2 * 3600)
    }

    @Test func anHoursPopoverListsWhatsShownAndWasOn() throws {
        var home = Home()
        home.record("lamp", every(1...7, 18, 20), recorded: all)
        home.record("spots", every(1...7, 19, 20) , recorded: all)
        home.record("sensor", what: "occupancy", kind: "occupancySensor", every(1...7, 19, 21), recorded: all)
        home.record("door", what: "contact", kind: "contactSensor", (1...7).map { date(3, $0, 19, 10)..<date(3, $0, 19, 12) }, recorded: all)
        home.device("lamp")
        home.device("spots")
        home.device("door", .doors, subject: .contact)
        let usage = home.usage(), report = report(usage, [.lights, .doors]), every = Set(HomeUsageType.allCases)
        func names(_ hour: Int, _ types: Set<HomeUsageType>, isRoom: Bool = true) -> [String] {
            report.together.moment(hour, of: types, in: usage, isRoom: isRoom).lines.map { HomeUsageText.name($0, isRoom: isRoom) }
        }
        #expect(names(18, every) == ["lamp"])
        #expect(Set(names(19, every)) == ["Room in Use", "lamp", "spots", "door"])
        #expect(names(19, every.subtracting([.lights])) == ["Room in Use", "door"])
        #expect(names(19, every, isRoom: false) == ["In Use", "Lights", "Doors"])
        #expect(names(3, every).isEmpty)
        let moment = report.together.moment(19, of: every, in: usage, isRoom: false)
        #expect(moment.averaged == 7 && moment.day == nil && HomeUsageText.when(moment, home.calendar) == "Average of 7 days")
        #expect(moment.lines.map(HomeUsageText.value) == ["60 min", "2 on at once", "Open 2 min"])
    }

    @Test func unrecordedHoursAreHatchedAndSaidInThePopover() throws {
        var home = Home()
        // Only Wednesday is recorded, but for half of the hour from 8 PM and none from 9 PM.
        let recorded = [date(3, 3, 0)..<date(3, 3, 20, 30), date(3, 3, 22)..<date(3, 4, 0)]
        home.record("lamp", [date(3, 3, 20)..<date(3, 3, 21)], recorded: recorded)
        home.record("door", what: "contact", kind: "contactSensor", [], recorded: [date(3, 3, 0)..<date(3, 3, 12)])
        home.device("lamp")
        home.device("door", .doors, subject: .contact)
        let usage = home.usage(), report = report(usage, [.lights, .doors]), every = Set(HomeUsageType.allCases)
        #expect(try lane(report, .lights).strip.squares[21] == .notRecorded)
        let none = report.together.moment(21, of: every, in: usage, isRoom: true)
        #expect(none.lines.isEmpty && none.averaged == 0 && HomeUsageText.when(none, home.calendar) == "Not recorded")
        // One day is what was seen then, and a type that wasn't recorded isn't taken for off.
        for isRoom in [true, false] {
            let half = report.together.moment(20, of: every, in: usage, isRoom: isRoom)
            #expect(half.recorded == 1800 && HomeUsageText.when(half, home.calendar) == "Mar 3")
            #expect(half.lines.map(\.amount) == [1800, nil] && HomeUsageText.value(half.lines[1]) == "Not recorded")
        }
    }

    /// The card and its popover stay inside their width, in a room and for the whole home.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5])
    @MainActor func theCardFitsAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let report = await Self.sample(.week), usage = report.usage
        let defaults = try #require(UserDefaults(suiteName: "HomeUsageTests.fits"))
        for room in [nil, "room"] {
            let model = HomeUsageModel(hidden: HomeUsageHidden(defaults))
            let card = HomeUsageTogetherCard(report: report, room: room, labels: 84, model: model)
            let fitted = UIHostingController(rootView: card.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 343, height: 5_000))
            #expect(fitted.width < 344 && fitted.height > 200, "\(fitted)")
            let moment = report.together.moment(20, of: Set(HomeUsageType.allCases), in: usage, isRoom: room != nil)
            #expect(!moment.lines.isEmpty)
            let popover = HomeUsageTogetherPopover(moment: moment, usage: usage, isRoom: room != nil)
            let popped = UIHostingController(rootView: popover.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 300, height: 2_000))
            #expect(popped.width <= 300 && popped.height > 100, "\(popped)")
        }
    }

    @Test func aRowReadsAsOneSentence() {
        let calendar = Self.calendar()
        func row(_ value: Double, _ kind: HomeUsageKind?, isOne: Bool = false) -> String {
            var day = [HomeUsage.Square](repeating: .nothing, count: 24)
            day[20] = .amount(value)
            return HomeUsageText.row(day, kind, calendar, isOne: isOne).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(row(1800, nil) == "Most 8 to 9 PM, 30 min of the hour")
        #expect(row(7200, nil) == "Most 8 to 9 PM, 2 rooms in use at once")
        #expect(row(1800, .lights, isOne: true) == "Most 8 to 9 PM, 30 min of the hour")
        #expect(HomeUsageText.row(.init(repeating: .nothing, count: 24), nil, calendar) == "Not in use")
        #expect(row(3700, nil) == "Most 8 to 9 PM, 1 room in use at once")
        // Hours that weren't recorded aren't read as off.
        var gaps = [HomeUsage.Square](repeating: .notRecorded, count: 24)
        #expect(HomeUsageText.wholeRow(gaps, .lights, calendar) == "Not recorded")
        gaps[3] = .nothing
        #expect(HomeUsageText.wholeRow(gaps, .lights, calendar) == "Nothing on. 23 hours not recorded")
    }

    // MARK: The sample home and the screen (H11)

    @MainActor static func sampleDevices() -> [HomeUsageDevice] {
        let stores = [SampleHomeStore()] + SampleHomeStore.otherRooms().map { SampleHomeStore(room: $0) }
        let rooms = MediaBridgeRooms.merging(SampleHomeStore.mediaFeed, into: stores.compactMap(\.room), connected: true)
        return HomeUsageDevice.make(rooms, choices: { _ in RoomChoices() }, saved: { _ in SavedState() })
    }

    /// Each range's made-up usage, made once: 181 days of it take a while.
    private actor Samples {
        private var made: [HomeUsageRange: Task<UsageSnapshot, Never>] = [:]

        func snapshot(_ range: HomeUsageRange) async -> UsageSnapshot {
            let task = made[range] ?? Task.detached {
                SampleUsage.snapshot(now: HomeUsageTests.date(3, 8, 12), offline: false, days: 2 * range.days + 1, calendar: HomeUsageTests.calendar())
            }
            made[range] = task
            return await task.value
        }
    }
    nonisolated private static let samples = Samples()

    static func sample(_ range: HomeUsageRange) async -> HomeUsageReport { await sample(range, sampleDevices()) }

    /// Off the main actor, as the app does it, so it doesn't hold up the tests beside these.
    @concurrent
    nonisolated private static func sample(_ range: HomeUsageRange, _ devices: [HomeUsageDevice]) async -> HomeUsageReport {
        let calendar = calendar(), now = date(3, 8, 12), snapshot = await samples.snapshot(range)
        let usage = HomeUsage(devices, range: range, keys: SampleUsage.keys, snapshot: snapshot, fetch: nil, now: now, calendar: calendar)
        return HomeUsageReport(usage, kinds: Set(devices.map(\.kind)), heartbeat: snapshot.heartbeat, firstDay: nil)
    }

    @Test @MainActor func theSampleHomeHasEverythingToShow() async throws {
        let library = SampleUsage.library()
        for range in HomeUsageRange.allCases {
            guard case .report(let report) = await library.homeUsage(Self.sampleDevices(), range: range) else {
                Issue.record("\(range)")
                continue
            }
            #expect(report.kinds.count == 5, "\(range)")
            #expect(report.kinds.allSatisfy { $0.bars.count == (range == .quarter ? 13 : range.days) })
            // A scene in some square's popover.
            let usage = report.usage
            let scenes = usage.rows.flatMap { row in (0..<24).flatMap { usage.moment(.lights, .all, row: row, hour: $0).lines.compactMap(\.scene) } }
            #expect(!scenes.isEmpty, "\(range)")
        }
    }

    @Test @MainActor func everySymbolExists() {
        for name in HomeUsageKind.allCases.map(\.symbol) + HomeUsageType.allCases.map(\.symbol) + ["sunrise.fill", "sunset.fill", "person.fill", "person.slash", "play.tv.fill", "hifispeaker.fill", "air.purifier.fill", "fan.fill", "humidifier.fill"] {
            #expect(UIImage(systemName: name) != nil, "\(name)")
        }
    }

    /// The cards and the popover stay inside their width at the smallest and largest text.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .accessibility5])
    @MainActor func theCardsFitAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let report = await Self.sample(.month), usage = report.usage
        // The lights and the doors have cards of their own (`HomeUsageLightsTests`, `HomeUsageDoorsTests`).
        for kind in HomeUsageKind.listed where kind != .lights && kind != .doors {
            let pages = try #require(report.pages[kind])
            let cards = VStack { HomeUsageKindCards(report: report, kind: kind, pages: pages, scenes: UsageSceneNames(), part: .all) { _ in } openDevice: { _ in } }
            let fitted = UIHostingController(rootView: cards.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 343, height: 5_000))
            // Within a pixel, from rounding.
            #expect(fitted.width < 344 && fitted.height > 200, "\(kind) \(fitted)")
            let narrow = UIHostingController(rootView: cards.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 288, height: 5_000))
            #expect(narrow.width < 289, "\(kind) \(narrow)")
        }
        let moment = usage.moment(.lights, .all, row: usage.rows[2], hour: 20)
        #expect(!moment.lines.isEmpty)
        let popover = HomeUsageMomentPopover(moment: moment, calendar: usage.calendar, scenes: UsageSceneNames()) { _ in }
        let fitted = UIHostingController(rootView: popover.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 300, height: 2_000))
        #expect(fitted.width <= 300 && fitted.height > 100, "\(fitted)")
    }

    /// VoiceOver's words for every row and square: never empty, and what isn't known is said.
    @Test @MainActor func everyRowAndSquareHasWords() async throws {
        let report = await Self.sample(.week), calendar = Self.calendar()
        for (kind, pages) in report.pages {
            for page in pages {
                for squares in page.squares {
                    #expect(!HomeUsageText.row(squares, kind, calendar).isEmpty)
                    for square in squares { #expect(!HomeUsageText.square(square, kind).isEmpty) }
                }
            }
        }
        var day = [HomeUsage.Square](repeating: .nothing, count: 24)
        #expect(HomeUsageText.row(day, .lights, calendar) == "Nothing on")
        day[20] = .amount(8280)
        #expect(HomeUsageText.row(day, .lights, calendar).replacingOccurrences(of: "\u{202F}", with: " ") == "Most 8 to 9 PM, 2.3 on at once")
        #expect(HomeUsageText.row(.init(repeating: .notRecorded, count: 24), .lights, calendar) == "Not recorded")
    }

    /// A device's Usage page on a screen of its own, as Home Usage opens it: all of it, not a
    /// scrolling part.
    @Test @MainActor func aDevicesUsagePageFillsItsOwnScreen() async throws {
        let library = SampleUsage.library()
        let device = try #require(Self.sampleDevices().first { $0.subject.kind == .purifier })
        let host = UIHostingController(rootView: DeviceUsagePage(subject: device.subject, back: nil).environment(library))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        var fitted = CGSize.zero
        for _ in 0..<100 where fitted.height < 250 {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            fitted = host.sizeThatFits(in: CGSize(width: 343, height: 5_000))
        }
        #expect(fitted.height >= 250 && fitted.width < 344, "\(fitted)")
    }
}
