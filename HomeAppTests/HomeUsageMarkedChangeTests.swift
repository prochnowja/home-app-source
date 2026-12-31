import Foundation
import Testing
@testable import HomeApp

/// The air before and after a marked change (F47, M5 to M12), with made-up devices and readings.
struct HomeUsageMarkedChangeTests {
    private typealias Marked = HomeUsageMarkedChange

    nonisolated private static func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { Self.date(month, day, hour, minute) }

    /// A den with a humidifier that mists from 10 to 11 PM and from 2 to 2:30 AM, a purifier on at 30%, and its
    /// PM2.5: 40 while it mists and 6 while it doesn't. From Jan 10 to noon on Mar 8, 2027.
    nonisolated private struct Den {
        var now = HomeUsageMarkedChangeTests.date(3, 8, 12)
        var gaps: [Range<Date>] = []
        /// By the hour's clock time.
        var isMisting: (_ date: Date, _ hour: Double) -> Bool = { _, hour in hour >= 22 && hour < 23 || hour >= 2 && hour < 2.5 }
        var pm25: ((_ date: Date, _ isMisting: Bool) -> Double)? = { $1 ? 40 : 6 }
        var hasPurifier = true
        /// Nil: it says nothing about it.
        var speed: (Date) -> Double? = { _ in 30 }
        var mode: (Date) -> Double = { _ in 1 }
        var isOn: (Date) -> Bool = { _ in true }
        var hasFan: (Date) -> Bool = { _ in true }
        /// The sensor is the purifier's own.
        var isOwn = true

        static let mist = UsageID.home("mist"), purifier = UsageID.home("purifier")

        func home() -> HomeUsageTests.Home {
            var home = HomeUsageTests.Home()
            home.now = now
            let start = home.second(HomeUsageMarkedChangeTests.date(1, 10)), end = home.second(now)
            let recorded = UsageRanges.subtract(gaps.map { home.second($0.lowerBound)..<home.second($0.upperBound) }, from: start..<end)
            func add(_ id: String, _ kind: String, _ accessory: String) {
                home.identities.append(UsageServiceIdentity(service: id, accessory: accessory, roomName: "R", accessoryName: id, serviceName: id, type: kind, kind: kind))
            }
            func each(_ body: (_ second: Int, _ date: Date) -> Void) {
                for range in recorded { for second in stride(from: range.lowerBound, to: range.upperBound, by: 300) { body(second, Date(timeIntervalSince1970: TimeInterval(second))) } }
            }
            func hour(_ date: Date) -> Double {
                let parts = home.calendar.dateComponents([.hour, .minute], from: date)
                return Double(parts.hour!) + Double(parts.minute!) / 60
            }
            func write(_ id: String, _ what: String, _ value: @escaping (Date) -> Double?) {
                var last: Double?
                var blocks = home.blocks
                each { second, date in
                    guard let now = value(date) else { return }
                    blocks.append(UsageID.home(id), what, from: second, to: second + 300, value: now, changed: last != nil && last != now, app: nil)
                    blocks.setRoom(UsageID.home("Den"), of: UsageID.home(id), at: second)
                    last = now
                }
                home.blocks = blocks
            }
            add("mist", "humidifier", "mist")
            write("mist", "active") { _ in 1 }
            write("mist", "humidifierActivity") { isMisting($0, hour($0)) ? 2 : 1 }
            home.device("mist", .air, subject: .humidifier)
            if hasPurifier {
                add("purifier", "purifier", "cleaner")
                write("purifier", "active") { isOn($0) ? 1 : 0 }
                write("purifier", "purifierActivity") { isOn($0) ? hasFan($0) ? 2 : 1 : 0 }
                write("purifier", "speed", speed)
                write("purifier", "purifierMode", mode)
                home.device("purifier", .air, subject: .purifier)
            }
            if let pm25 {
                add("air", "airQualitySensor", isOwn ? "cleaner" : "air")
                var blocks = home.blocks
                each { second, date in
                    blocks.setAverage(UsageID.home("air"), "pm25", at: second, pm25(date, isMisting(date, hour(date))))
                    blocks.setRoom(UsageID.home("Den"), of: UsageID.home("air"), at: second)
                }
                home.blocks = blocks
            }
            return home
        }

        /// The changes on the days shown.
        func all(_ marks: [MarkedChange], _ range: HomeUsageRange = .month) -> [HomeUsageMarkedChange] {
            let home = home()
            var directory = UsageDirectory(), marked = UsageMarkedChanges()
            directory.update(with: home.identities)
            for mark in marks { marked.set(mark, at: Date(timeIntervalSince1970: 0)) }
            let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(home.blocks.loaded.values)), heartbeat: UsageHeartbeat(home: now, media: now))
            return HomeUsageMarkedChange.make(home.usage(range), marked, snapshot: snapshot)
        }

        func comparison(_ marks: [MarkedChange]) throws -> HomeUsageMarkedChange.Comparison { try comparison(.misting, marks) }
        func comparison(_ setting: HomeUsageMarkedChange.Setting, _ marks: [MarkedChange]) throws -> HomeUsageMarkedChange.Comparison {
            let id = marks[0].id
            return try #require(all(marks).first { $0.id == id }?.comparisons[setting])
        }
    }

    private func mark(_ month: Int, _ day: Int, _ kind: MarkedChangeKind = .distilledWater, of device: String = Den.mist) -> MarkedChange {
        MarkedChange(id: "\(device)-\(month)-\(day)-\(kind.rawValue)", device: device, day: 20270000 + month * 100 + day, kind: kind.rawValue, at: 0)
    }

    /// 40 before Feb 20 at noon and `after` since, while it mists.
    nonisolated private static func since(_ after: Double) -> (Date, Bool) -> Double { { !$1 ? 6 : $0 < date(2, 20, 12) ? 40 : after } }

    // MARK: Before and after (M6, M9)

    @Test func theMediansAndEachDayAndHour() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        let change = try #require(den.all([mark(2, 20)]).first), misting = try #require(change.comparisons[.misting])
        #expect(change.settings == [.misting, .notMisting] && change.room.id == "Den" && change.date == date(2, 20))
        #expect(misting.result == .full(-30) && misting.before == 40 && misting.after == 10)
        // Feb 6 to Mar 7, with the change's own day and no more than 14 on each side.
        #expect(misting.bars.count == 30 && misting.bars[14].side == .during && misting.bars[14].value == nil)
        #expect(misting.bars[..<14].allSatisfy { $0.side == .before && $0.value == 40 && !$0.isLeftOut })
        #expect(misting.bars[15...28].allSatisfy { $0.side == .after && $0.value == 10 && !$0.isLeftOut } && misting.bars[29].isLeftOut)
        #expect(misting.hoursBefore.indices.filter { misting.hoursBefore[$0] != nil } == [2, 22])
        #expect(misting.hoursBefore[22] == 40 && misting.hoursAfter[2] == 10)
        #expect(misting.purifier == .init(speed: [30]))
        let dry = try #require(change.comparisons[.notMisting])
        #expect(dry.result == .full(nil) && dry.before == 6 && dry.after == 6 && change.others.isEmpty)
        // Where its icon goes.
        #expect(change.day == 44)
    }

    @Test func onlyTheDaysShownHaveTheirs() {
        let den = Den(), marks = [mark(2, 5), mark(2, 6), mark(3, 7), mark(3, 8)]
        #expect(den.all(marks).map(\.mark.day) == [20270206, 20270307])
        #expect(den.all(marks, .week).map(\.mark.day) == [20270307])
        #expect(Marked.of("Den", den.all(marks)).count == 2 && Marked.of("Attic", den.all(marks)).isEmpty)
        // One of a device the home doesn't have.
        #expect(den.all([mark(2, 20, of: UsageID.home("gone"))]).isEmpty)
    }

    @Test func theDaysPastAnotherChangeOfTheSameDeviceArentCompared() throws {
        var den = Den()
        // 90 up to the change before it and 70 from the one after it.
        den.pm25 = { date, isMisting in !isMisting ? 6 : date < Self.date(2, 16) ? 90 : date < Self.date(2, 20, 12) ? 40 : date < Self.date(2, 25) ? 10 : 70 }
        let marks = [mark(2, 20), mark(2, 15, .tapWater), mark(2, 25, .cleaned)], comparison = try den.comparison(marks)
        #expect(comparison.before == 40 && comparison.after == 10 && comparison.result == .full(-30))
        #expect(comparison.bars.filter { $0.side != .during && !$0.isLeftOut }.map(\.date) == [16, 17, 18, 19, 21, 22, 23, 24].map { date(2, $0) })
        // The purifier's own don't end them.
        #expect(try den.comparison([mark(2, 20), mark(2, 25, .newFilter, of: Den.purifier)]).bars.filter { !$0.isLeftOut && $0.side == .after }.count == 14)
    }

    @Test func timeNotRecordedIsLeftOut() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        den.gaps = [date(2, 17)..<date(2, 18), date(2, 23, 21)..<date(2, 24, 3)]
        let comparison = try den.comparison([mark(2, 20)])
        #expect(comparison.result == .full(-30))
        #expect(comparison.bars[11].value == nil && comparison.bars[11].side == .before)
        // Only half an hour of mist on the first of them, and an hour on the second.
        #expect(comparison.bars[17].value == 10 && comparison.bars[18].value == 10)
        // Right after a gap it isn't known how long it was dry.
        den.gaps = [date(2, 7, 12)..<date(2, 19, 12), date(2, 19, 12, 30)..<date(2, 21)]
        #expect(try den.comparison(.notMisting, [mark(2, 20)]).result == .notEnough)
    }

    // MARK: Which readings count (M7, M8)

    @Test func onlyReadingsAtOneSpeedCount() throws {
        var den = Den()
        // 60% on more of the days before, but hardly after: 30% has the most on the side with fewer.
        den.speed = { date in date < Self.date(2, 14) || date >= Self.date(3, 4) ? 60 : 30 }
        den.pm25 = { date, isMisting in !isMisting ? 6 : date < Self.date(2, 14) || date >= Self.date(3, 4) ? 99 : date < Self.date(2, 20, 12) ? 40 : 10 }
        let comparison = try den.comparison([mark(2, 20)])
        #expect(comparison.purifier?.speed == [30] && comparison.before == 40 && comparison.after == 10)
        #expect(comparison.bars[0].value == nil && comparison.bars[10].value == 40)
    }

    @Test func withoutASharedSpeedThereIsNoResult() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        den.speed = { $0 < Self.date(2, 20, 12) ? 30 : 60 }
        let comparison = try den.comparison([mark(2, 20)])
        #expect(comparison.result == .noSpeed && comparison.before == nil && comparison.after == nil && comparison.bars.isEmpty && comparison.hoursBefore.isEmpty)
        #expect(comparison.purifier == .init(before: [30], after: [60]))
        #expect(try den.comparison(.notMisting, [mark(2, 20)]).result == .noSpeed)
        #expect(HomeUsageText.why(comparison) == "The purifier didn’t run at the same speed for long enough before and after.")
        // One that doesn't say is no better.
        den.speed = { _ in nil }
        let silent = try den.comparison([mark(2, 20)])
        #expect(silent.result == .noSpeed && silent.purifier == .init())
        #expect(HomeUsageText.why(silent) == "The purifier doesn’t report its speed, which the air depends on.")
    }

    @Test func aPurifiersReadingsCountFromFiveMinutesAfterItComesOn() throws {
        var den = Den()
        // Off until 10:10 PM each evening; off and in its first five minutes it says 500.
        den.isMisting = { _, hour in hour >= 22 && hour < 23 }
        den.isOn = { date in HomeUsageTests.calendar().dateComponents([.hour, .minute], from: date).minute! >= 10 || HomeUsageTests.calendar().component(.hour, from: date) != 22 }
        den.pm25 = { date, isMisting in
            let parts = HomeUsageTests.calendar().dateComponents([.hour, .minute], from: date)
            return parts.hour == 22 && parts.minute! < 15 ? 500 : isMisting ? 40 : 6
        }
        let comparison = try den.comparison([mark(2, 20)])
        // The rest of the hour is 9 readings, all 40.
        #expect(comparison.before == 40 && comparison.after == 40 && comparison.hoursBefore[22] == 40)
        den.isOn = { _ in false }
        #expect(try den.comparison([mark(2, 20)]).result == .notEnough)
    }

    @Test func aStoppedFanIsASpeedOfItsOwn() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        den.hasFan = { _ in false }
        let comparison = try den.comparison([mark(2, 20)])
        #expect(comparison.purifier?.speed == [0] && comparison.result == .full(-30))
        #expect(HomeUsageText.speed([0]) == "Fan Off" && HomeUsageText.speed([30]) == "30%")
        // Set to 30% all along, but running only after: that isn't the same.
        den.hasFan = { $0 >= Self.date(2, 20, 12) }
        #expect(try den.comparison([mark(2, 20)]).result == .noSpeed)
    }

    @Test func aSensorOfItsOwnIsHeldToTheRoomsPurifierToo() throws {
        var den = Den()
        den.isOwn = false
        den.pm25 = Self.since(10)
        #expect(try den.comparison([mark(2, 20)]).purifier?.speed == [30])
        den.speed = { $0 < Self.date(2, 20, 12) ? 30 : 60 }
        #expect(try den.comparison([mark(2, 20)]).result == .noSpeed)
        // Without a purifier there's no speed to hold it to.
        den.hasPurifier = false
        let comparison = try den.comparison([mark(2, 20)])
        #expect(comparison.result == .full(-30) && comparison.purifier == nil)
    }

    @Test func mistingIsAnyMistAndNotMistingIsHalfAnHourWithout() throws {
        var den = Den()
        // Five minutes of each hour: never most of one.
        den.isMisting = { _, hour in hour.truncatingRemainder(dividingBy: 1) < 0.01 }
        // It lingers for 25 minutes more.
        den.pm25 = { date, isMisting in
            let minute = HomeUsageTests.calendar().component(.minute, from: date)
            return isMisting ? 40 : minute <= 30 ? 25 : 6
        }
        let marks = [mark(2, 20)]
        #expect(try den.comparison(marks).before == 40)
        let dry = try den.comparison(.notMisting, marks)
        // From :35 on: 5 readings of each hour, and none of those with what lingers.
        #expect(dry.before == 6 && dry.after == 6 && dry.hoursBefore.allSatisfy { $0 == 6 })
        den.pm25 = { date, _ in Double(HomeUsageTests.calendar().component(.minute, from: date)) }
        #expect(try den.comparison(.notMisting, marks).before == 45)
    }

    // MARK: How much it takes (M10)

    @Test func aResultTakesThreeNightsOnEachSide() throws {
        var den = Den()
        den.pm25 = { !$1 ? 6 : $0 < Self.date(3, 6, 12) ? 40 : 10 }
        // Marked yesterday: nothing after it yet, so its speed is only the one before.
        let none = try den.comparison([mark(3, 7)])
        #expect(none.result == .waiting(0) && none.purifier == .init(before: [30], hasAfter: false))
        // On the 6th: its own night isn't after it, though the morning of the 7th is. The 7th's evening is one.
        let one = try den.comparison([mark(3, 6)])
        #expect(one.result == .waiting(1) && one.before == 40 && one.after == nil && one.hoursAfter.isEmpty && !one.hoursBefore.isEmpty)
        #expect(one.bars.last?.value == 10 && one.purifier == .init(speed: [30]))
        #expect(HomeUsageText.result(one.result, .misting) == "1 of 3 nights")
        // On the 5th: the 6th and the 7th are two, and no result yet.
        den.pm25 = { !$1 ? 6 : $0 < Self.date(3, 5, 12) ? 40 : 10 }
        let two = try den.comparison([mark(3, 5)])
        #expect(two.result == .waiting(2) && two.after == nil)
        den.pm25 = { !$1 ? 6 : $0 < Self.date(3, 4, 12) ? 40 : 10 }
        #expect(try den.comparison([mark(3, 4)]).result == .full(-30))
        // Before it too: the first morning since the change before is of that change's own night.
        #expect(try den.comparison([mark(3, 4), mark(2, 28, .cleaned)]).result == .full(-30))
        #expect(try den.comparison([mark(3, 4), mark(3, 1, .cleaned)]).result == .notEnough)
        #expect(try den.comparison([mark(3, 1), mark(3, 4, .cleaned)]).result == .notEnough)
    }

    /// It waits with Misting, and counts days: those with enough of both.
    @Test func notMistingWaitsWithMisting() throws {
        var den = Den()
        let comparison = try den.comparison(.notMisting, [mark(3, 5)])
        #expect(comparison.result == .waiting(2) && HomeUsageText.result(comparison.result, .notMisting) == "2 of 3 days")
        // Mist only after midnight: the 7th's evening has none yet.
        den.isMisting = { _, hour in hour >= 2 && hour < 2.5 }
        #expect(try den.comparison([mark(3, 5)]).result == .waiting(1) && den.comparison(.notMisting, [mark(3, 5)]).result == .waiting(1))
    }

    @Test func aNightNeedsSixReadings() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        // 25 minutes a night, and then 30.
        den.isMisting = { _, hour in hour >= 22 && hour < 22.4 }
        #expect(try den.comparison([mark(2, 20)]).result == .notEnough)
        den.isMisting = { _, hour in hour >= 22 && hour < 22.45 }
        #expect(try den.comparison([mark(2, 20)]).result == .full(-30))
        // Mist by day isn't a night.
        den.isMisting = { _, hour in hour >= 12 && hour < 14 }
        #expect(try den.comparison([mark(2, 20)]).result == .notEnough)
    }

    @Test func aSmallDifferenceIsNoClearChange() throws {
        var den = Den()
        den.pm25 = Self.since(39)
        let none = try den.comparison([mark(2, 20)])
        #expect(none.result == .full(nil) && none.before == 40 && none.after == 39)
        #expect(HomeUsageText.result(none.result, .misting) == "No Clear Change")
        den.pm25 = Self.since(62)
        let more = try den.comparison([mark(2, 20)])
        #expect(more.result == .full(22) && HomeUsageText.result(more.result, .misting) == "▲ 22.0")
        #expect(HomeUsageText.spoken(more, .misting) == "Before, 40.0 micrograms per cubic meter. After, 62.0 micrograms per cubic meter. 22.0 higher")
    }

    /// 8 PM to 8 AM is one night, by the evening it began: past midnight, and when the clocks change.
    @Test(arguments: [false, true]) func aNightIsOneThroughMidnightAndAClockChange(isChange: Bool) throws {
        var den = Den()
        // The clocks skip an hour at 2 AM on Sunday, Mar 14, 2027, in the first night after the 12th.
        den.now = isChange ? date(3, 16, 12) : date(3, 10, 12)
        let day = isChange ? 12 : 6
        den.pm25 = { !$1 ? 6 : $0 < Self.date(3, day, 12) ? 40 : 10 }
        // 15 minutes on each side of midnight: only together enough.
        den.isMisting = { _, hour in hour >= 23.75 || hour < 0.25 }
        // The last of the three has only its first 15 minutes yet.
        #expect(try den.comparison([mark(3, day)]).result == .waiting(2))
        // Half an hour from 7:30, before and after the hour that's skipped. The change's own night isn't one.
        let midnight = den.isMisting, morning = { (_: Date, hour: Double) in hour >= 7.5 && hour < 8 }
        den.isMisting = morning
        #expect(try den.comparison([mark(3, day)]).result == .waiting(2))
        den.isMisting = midnight
        den.now = den.now.addingTimeInterval(24 * 3600)
        #expect(try den.comparison([mark(3, day)]).result == .full(-30))
        den.isMisting = morning
        #expect(try den.comparison([mark(3, day)]).result == .full(-30))
        den.isMisting = { _, hour in hour >= 8 && hour < 8.5 }
        #expect(try den.comparison([mark(3, day)]).result == .notEnough)
    }

    // MARK: What else differed (M11, M12), and a purifier's own

    @Test func theModeAndOtherChangesAreListed() throws {
        var den = Den()
        den.mode = { $0 < Self.date(2, 20, 12) ? 1 : 0 }
        let marks = [mark(2, 20), mark(2, 22, .newFilter, of: Den.purifier), mark(1, 12, .moved, of: Den.purifier)], change = try #require(den.all(marks).first { $0.id == marks[0].id })
        #expect(change.comparisons[.misting]?.purifier == .init(speed: [30], modes: .init(before: 1, after: 0)))
        #expect(HomeUsageText.modes(.init(before: 1, after: 0)) == "Auto, then Manual")
        // The one from before both sides isn't a difference between them.
        #expect(change.others.map(\.mark.title) == ["New Filter"] && change.others.first?.device == "purifier")
    }

    @Test func aRoomWithoutPM25HasNothingToCompare() throws {
        var den = Den()
        den.pm25 = nil
        let change = try #require(den.all([mark(2, 20)]).first)
        #expect(change.comparisons.isEmpty && change.mark.title == "Distilled Water")
    }

    @Test func aPurifiersOwnIsWhileItsFanRuns() throws {
        var den = Den()
        den.pm25 = { date, _ in date < Self.date(2, 20, 12) ? 12 : 5 }
        den.hasFan = { HomeUsageTests.calendar().component(.hour, from: $0) < 12 }
        let own = mark(2, 20, .newFilter, of: Den.purifier), change = try #require(den.all([own]).first), comparison = try #require(change.comparisons[.fanOn])
        #expect(change.settings == [.fanOn] && comparison.result == .full(-7) && comparison.purifier?.speed == [30])
        #expect(comparison.hoursBefore.indices.filter { comparison.hoursBefore[$0] != nil } == Array(0..<12))
        #expect(HomeUsageText.result(.waiting(1), .fanOn) == "1 of 3 days")
    }

    // MARK: What's read for it, and the icons (M5, M14)

    @Test func aWeekReadsTheTwoWeeksBeforeItsChanges() {
        let calendar = HomeUsageTests.calendar(), now = date(3, 8, 12)
        func days(_ range: HomeUsageRange, _ day: Int) -> [UsageDate]? {
            var marked = UsageMarkedChanges()
            marked.set(mark(day / 100, day % 100), at: now)
            return Marked.longerDays(range, marked, now: now, calendar: calendar)
        }
        #expect(days(.week, 301)?.first?.start == date(2, 15) && days(.week, 307)?.last?.start == date(3, 7))
        #expect(days(.week, 228) == nil && days(.week, 308) == nil && days(.month, 301) == nil)
        #expect(Marked.longerDays(.week, .init(), now: now, calendar: calendar) == nil)
    }

    @Test func theWordsNeverSayWhy() throws {
        var den = Den()
        den.pm25 = Self.since(10)
        let results: [Marked.Result] = [.full(-30), .full(nil), .waiting(1), .notEnough, .noSpeed]
        let words = results.map { HomeUsageText.result($0, .misting) } + [HomeUsageText.spoken(try den.comparison([mark(2, 20)]), .misting), HomeUsageText.noReading, HomeUsageText.notShown]
        for word in ["because", "caused", "thanks", "due to", "improved", "helped"] { #expect(words.allSatisfy { !$0.localizedCaseInsensitiveContains(word) }) }
    }
}
