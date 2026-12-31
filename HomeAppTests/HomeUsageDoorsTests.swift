import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F54 - the Doors page: doors with and without locks, a bar for each day and the numbers over them,
/// with made-up devices and times.
struct HomeUsageDoorsTests {
    private typealias Home = HomeUsageTests.Home

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    /// The week shown is Monday, Mar 1 to Sunday, Mar 7, 2027, and it's noon on Monday.
    private var all: [Range<Date>] { [date(2, 22)..<date(3, 8, 12)] }
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ") }
    /// The same times on each day of the week shown.
    private func every(_ hour: Int, _ minute: Int = 0, minutes: Int) -> [Range<Date>] {
        (1...7).map { date(3, $0, hour, minute)..<date(3, $0, hour, minute).addingTimeInterval(Double(minutes) * 60) }
    }

    private func door(_ home: inout Home, _ id: String, _ open: [Range<Date>], lock: String? = nil, recorded: [Range<Date>]? = nil, room: String = "Den") {
        home.record(id, room: room, what: "contact", kind: "contactSensor", open, recorded: recorded ?? all)
        home.device(id, .doors, subject: .contact, room: room)
        home.devices[home.devices.count - 1].subject.lock = lock
    }

    private func lock(_ home: inout Home, _ id: String, _ unlocked: [Range<Date>], recorded: [Range<Date>]? = nil, room: String = "Den", hasDoor: Bool = false) {
        home.record(id, room: room, what: "lock", kind: "lock", values: (0, 1), unlocked, recorded: recorded ?? all)
        home.device(id, .locks, subject: .lock, room: room)
        home.devices[home.devices.count - 1].hasDoor = hasDoor
    }

    private func report(_ usage: HomeUsage) -> HomeUsageReport { HomeUsageReport(usage, kinds: [.doors, .locks], heartbeat: UsageHeartbeat(), firstDay: nil) }

    private func page(_ usage: HomeUsage, _ choice: HomeUsageDoorChoice = .all) throws -> HomeUsageDoorPage { try #require(HomeUsageDoorPage.make(usage)[choice]) }

    /// An entry with its bolt, a side door's lock alone, a patio door and a garage.
    private func made() -> Home {
        var home = Home()
        door(&home, "entry", every(8, minutes: 4) + every(18, minutes: 2), lock: "bolt")
        lock(&home, "bolt", every(18, minutes: 120))
        lock(&home, "side", every(19, minutes: 120))
        door(&home, "patio", every(12, minutes: 30))
        home.record("garage", what: "door", kind: "garage", values: (0, 1), every(12, 20, minutes: 20), recorded: all)
        home.device("garage", .doors, subject: .garage)
        return home
    }

    // MARK: Which doors (R1 to R3)

    @Test func doorsGoByWhetherTheyHaveALock() throws {
        let report = report(made().usage())
        #expect(HomeUsageDoorChoice.allCases.map(\.name) == ["All", "With Locks", "Without Locks"])
        func names(_ choice: HomeUsageDoorChoice) -> [String]? { report.doors[choice]?.rows.map(\.door.device.name) }
        // The bolt is with its door, not beside it.
        #expect(names(.all) == ["entry", "side", "patio", "garage"])
        #expect(names(.withLocks) == ["entry", "side"])
        #expect(names(.withoutLocks) == ["patio", "garage"])
    }

    @Test func thereAreNoChoicesWithOneKindOfDoor() throws {
        var home = Home()
        door(&home, "patio", every(12, minutes: 30))
        let report = report(home.usage())
        #expect(Set(report.doors.keys) == [.all])
        // Another room's choice goes back to All.
        var selection = HomeUsageSelection(doors: .withLocks)
        _ = selection.pick(HomeUsageRoom(id: "Den", name: "Den"), of: home.devices, open: .doors)
        selection.settle(report)
        #expect(selection.doors == .all)
    }

    @Test func aLockWithoutADoorSensorIsNeverOpen() throws {
        let usage = made().usage(), page = try page(usage, .withLocks), side = try #require(page.rows.last)
        #expect(!side.door.hasSensor && side.door.hasLock)
        #expect(side.days.allSatisfy { $0.open.isEmpty && $0.openTime == nil && $0.openings == 0 && $0.unlocked == [19..<21] })
        #expect(plain(HomeUsageText.lead(side.numbers)) == "Unlocked 2 h" && HomeUsageText.openings(side.numbers) == "No door sensor")
        // Its time isn't an opening either.
        #expect(page.numbers.openings == 2)
        let line = try #require(usage.moment(page, day: 7, hour: 19).lines.last)
        #expect(line.states == .init(open: nil, unlocked: .on(3600)))
        #expect(usage.moment(page, day: 7, hour: 9).lines.last?.states == .init(open: nil, unlocked: .off))
    }

    /// A door's lock in another room comes along with the door, and isn't a door of its own there.
    @Test func aLockInAnotherRoomIsWithItsDoor() throws {
        var home = Home()
        door(&home, "entry", every(8, minutes: 4), lock: "bolt", room: "Hall")
        lock(&home, "bolt", every(18, minutes: 60), room: "Porch", hasDoor: true)
        door(&home, "patio", [], room: "Porch")
        let devices = home.devices
        func usage(_ room: String) -> HomeUsage {
            home.devices = HomeUsageSelection(room: .init(id: room, name: room)).devices(devices)
            return home.usage()
        }
        let hall = try page(usage("Hall")), porch = try page(usage("Porch"))
        #expect(hall.rows.map(\.door.device.name) == ["entry"] && hall.numbers.unlocked == 3600)
        #expect(porch.rows.map(\.door.device.name) == ["patio"] && !porch.numbers.hasLocks)
        // All Together's Locks have the same one, under its door's name, and only there.
        func locks(_ usage: HomeUsage) -> HomeUsageTogether.Lane? {
            HomeUsageReport(usage, kinds: Set(home.devices.map(\.kind)), heartbeat: UsageHeartbeat(), firstDay: nil).together.lanes.first { $0.type == .locks }
        }
        let own = usage("Hall")
        #expect(locks(own)?.devices.map(\.name) == ["entry"] && own.locks?.perDay(own.shown) == 3600)
        // The home has it once.
        home.devices = devices
        let whole = home.usage()
        #expect(try page(whole).rows.map(\.door.device.name) == ["entry", "patio"])
        #expect(locks(whole)?.devices.map(\.name) == ["bolt"] && whole.locks?.perDay(whole.shown) == 3600)
        // Hidden in its own room, it's still its door's, once.
        home.devices = devices.filter { $0.kind != .locks }
        let hidden = home.usage()
        #expect(locks(hidden)?.devices.map(\.name) == ["entry"] && hidden.locks?.perDay(hidden.shown) == 3600)
    }

    @Test @MainActor func aCombinedLockKnowsItHasADoor() throws {
        let hall = try #require(SampleHomeStore.otherRooms().first { $0.id == SampleHomeStore.hallRoomID })
        func lock(_ choices: RoomChoices) -> HomeUsageDevice? {
            HomeUsageDevice.make([hall], choices: { _ in choices }, saved: { _ in SavedState() }).first { $0.kind == .locks }
        }
        var choices = RoomChoices()
        #expect(lock(choices)?.hasDoor == false)
        choices.doorLocks = [SampleHomeStore.entryDoorID: SampleHomeStore.entryLockID]
        #expect(lock(choices)?.hasDoor == true)
    }

    // MARK: No freezers (R6)

    @Test @MainActor func aFreezerIsntADoor() throws {
        let kitchen = try #require(SampleHomeStore.otherRooms().first { $0.id == SampleHomeStore.kitchenRoomID })
        func doors(_ kind: ContactKind?) -> Int {
            var choices = RoomChoices()
            if let kind { choices.contactKinds = [SampleHomeStore.freezerID: kind] }
            return HomeUsageDevice.make([kitchen], choices: { _ in choices }, saved: { _ in SavedState() }).count { $0.kind == .doors }
        }
        #expect(doors(.freezer) == 0)
        #expect(doors(nil) == 1 && doors(.door) == 1 && doors(.window) == 1)
    }

    // MARK: Numbers (R7)

    @Test func theNumbersAgree() throws {
        let usage = made().usage(), report = report(usage), all = try page(usage), without = try page(usage, .withoutLocks)
        // 6 to 8 PM and 7 to 9 PM are 3 hours together.
        #expect(all.numbers.unlocked == 3 * 3600 && plain(HomeUsageText.lead(all.numbers)) == "Unlocked 3 h")
        // Without locks it leads with open time: 12:00 to 12:30 and 12:20 to 12:40.
        #expect(without.numbers.open == 40 * 60 && plain(HomeUsageText.lead(without.numbers)) == "Open 40 min")
        #expect(HomeUsageText.openings(all.numbers, perDay: true) == "4 openings per day")
        // By Kind counts the same openings, and By Door's add up to them.
        #expect(all.numbers.openings == report.kinds.first?.perDay)
        #expect(all.rows.compactMap(\.numbers.openings).reduce(0, +) == all.numbers.openings)
        #expect(all.rows.allSatisfy { $0.days.count == 7 })
        // The bars have the same time.
        #expect(all.days.allSatisfy { $0.unlockedTime == 3 * 3600 && $0.unlocked == [18..<21] && $0.openings == 4 })
        let entry = try #require(all.rows.first)
        #expect(plain(HomeUsageText.lead(entry.numbers)) == "Unlocked 2 h" && HomeUsageText.openings(entry.numbers) == "2 openings")
        let moment = usage.moment(all, day: 10, hour: 18), line = try #require(moment.lines.first)
        #expect(line.states == .init(open: .on(120), unlocked: .on(3600)))
        #expect(plain(HomeUsageText.title(moment, usage.calendar)) == "Thursday, 6 to 7 PM" && HomeUsageText.hour(moment) == "Open 2 min, Unlocked 60 min")
        #expect(HomeUsageText.openings(1.04) == "1 opening" && HomeUsageText.openings(2.3) == "2.3 openings")
    }

    @Test func theMainNumberIsComparedWithTheWeekBefore() throws {
        var home = Home()
        let before = (22...28).map { date(2, $0, 18)..<date(2, $0, 19) }
        // An hour a day before and two now, with a door open for 10 minutes less.
        lock(&home, "bolt", before + every(18, minutes: 120))
        door(&home, "patio", (22...28).map { date(2, $0, 12)..<date(2, $0, 12, 30) } + every(12, minutes: 20))
        let usage = home.usage()
        #expect(try page(usage).trend == 3600 && page(usage, .withLocks).trend == 3600 && page(usage, .withoutLocks).trend == -600)
        // Not when recording only began in the week before, or when one of them wasn't recorded then.
        #expect(try #require(HomeUsageDoorPage.make(usage, firstDay: date(2, 24))[.all]).trend == nil)
        lock(&home, "side", every(19, minutes: 120), recorded: [date(3, 1)..<date(3, 8, 12)])
        #expect(try page(home.usage(), .withLocks).trend == nil)
    }

    // MARK: Not known (R8)

    @Test func unknownTimeIsNeverClosedOrLocked() throws {
        let gap = [date(2, 22)..<date(3, 3, 2), date(3, 3, 4)..<date(3, 8, 12)]
        var home = Home()
        door(&home, "entry", every(8, minutes: 5), lock: "bolt")
        lock(&home, "bolt", every(18, minutes: 60), recorded: gap)
        door(&home, "patio", [])
        let usage = home.usage(), page = try page(usage), wednesday = page.days[2]
        #expect(wednesday.unknown == [2..<4] && wednesday.unknownTime == 7200 && page.days[1].unknown.isEmpty)
        #expect(plain(HomeUsageText.day(wednesday, usage.calendar)) == "Unlocked 1 hour, from 6:00 PM to 7:00 PM. Open 5 minutes, 1 opening. 2 hours not recorded")
        let moment = usage.moment(page, day: 9, hour: 2)
        #expect(moment.lines.first?.states.open == .off && moment.lines.first?.states.unlocked == .unknown(.notRecorded))
        #expect(HomeUsageText.hour(moment) == "Closed, Lock not recorded")
        #expect(HomeUsageText.hour(usage.moment(page, day: 8, hour: 2)) == "Closed, Locked")
        // The patio's own row knows all of that day.
        #expect(try #require(page.rows.last).days[2].unknown.isEmpty)
    }

    @Test func someDoorsKnownIsntAll() throws {
        var home = Home()
        door(&home, "patio", [date(3, 1, 9)..<date(3, 1, 11)], recorded: [date(2, 22)..<date(3, 2)])
        door(&home, "back", [date(3, 3, 9)..<date(3, 3, 10)])
        let page = try page(home.usage())
        // Tuesday only the back door was recorded; on Wednesday it was open for an hour, which is enough to say so.
        #expect(page.days[0].unknown.isEmpty && page.days[1].unknown == [0..<24] && page.days[2].unknown == [0..<9, 10..<24])
        #expect(page.days[2].open == [9..<10])
        // The patio may have been open then too, which the number can't have.
        #expect(page.numbers.open.map { abs($0 - 3 * 3600.0 / 7) < 0.01 } == true && page.notes == [HomeUsageText.missesHours])
    }

    @Test func aLockNobodyRecordedIsUnknownAllDay() throws {
        var home = Home()
        door(&home, "entry", every(8, minutes: 5), lock: "bolt")
        home.device("bolt", .locks, subject: .lock)
        let usage = home.usage(), page = try page(usage), row = try #require(page.rows.first)
        #expect(page.rows.count == 1 && row.days.allSatisfy { $0.unknown == [0..<24] && $0.open.count == 1 })
        #expect(plain(HomeUsageText.lead(row.numbers)) == "Lock not recorded" && !page.notes.isEmpty)
        #expect(!HomeUsageText.day(row.days[0], usage.calendar).contains("Locked"))
    }

    @Test func aLockNobodyRecordedLeavesTheOthersUnknown() throws {
        var home = Home()
        door(&home, "entry", every(8, minutes: 5), lock: "bolt")
        home.device("bolt", .locks, subject: .lock)
        lock(&home, "side", every(18, minutes: 60))
        let usage = home.usage(), page = try page(usage, .all)
        // Known only while the side lock was unlocked; that and the opening are still drawn.
        #expect(page.days.allSatisfy { $0.unknown == [0..<18, 19..<24] && $0.unlocked == [18..<19] && $0.open.count == 1 })
        #expect(plain(HomeUsageText.day(page.days[0], usage.calendar)) == "Unlocked 1 hour, from 6:00 PM to 7:00 PM. Open 5 minutes, 1 opening. 23 hours not recorded")
        #expect(HomeUsageText.hour(usage.moment(page, day: 7, hour: 3)) == "Closed, Lock not recorded")
        // The number is still of the one that's recorded, and says one isn't.
        #expect(page.numbers.unlocked == 3600 && !page.notes.isEmpty)
        #expect(try #require(page.rows.first { $0.door.device.name == "side" }).days.allSatisfy(\.unknown.isEmpty))
    }

    @Test func aDoorNobodyRecordedLeavesTheOthersUnknown() throws {
        var home = Home()
        door(&home, "patio", every(12, minutes: 60))
        home.device("back", .doors, subject: .contact)
        lock(&home, "side", [])
        for choice in [HomeUsageDoorChoice.all, .withoutLocks] {
            let usage = home.usage(), page = try page(usage, choice)
            #expect(page.days.allSatisfy { $0.unknown == [0..<12, 13..<24] && $0.open == [12..<13] })
            #expect(!HomeUsageText.day(page.days[0], usage.calendar).contains("Closed"))
            #expect(HomeUsageText.hour(usage.moment(page, day: 7, hour: 3)) == (choice == .all ? "Door not recorded, Locked" : "Not recorded"))
            #expect(page.numbers.open == 3600 && !page.notes.isEmpty)
        }
        // The locks are all recorded.
        #expect(try page(home.usage(), .withLocks).days.allSatisfy(\.unknown.isEmpty))
    }

    @Test func whatHasntArrivedIsNeitherUnknownNorLocked() throws {
        var home = Home()
        let seen = date(3, 7, 6)
        lock(&home, "bolt", [], recorded: [date(2, 22)..<seen])
        let usage = home.usage(seen: seen, fetch: UsageFetch()), page = try page(usage), sunday = try #require(page.days.last)
        #expect(sunday.through == 6 && sunday.unknown.isEmpty && page.days[5].through == 24)
        #expect(usage.moment(page, day: 13, hour: 9).empty == .pending)
        #expect(HomeUsageText.day(sunday, usage.calendar) == "Nothing recorded open or unlocked. The rest isn’t on this device yet")
    }

    // MARK: The bars (R4, R5, R9)

    @Test func overMidnightIsOnBothDays() throws {
        var home = Home()
        lock(&home, "bolt", [date(3, 2, 22)..<date(3, 3, 7, 30)])
        door(&home, "patio", [date(2, 28, 23)..<date(3, 1, 1)])
        let days = try page(home.usage()).days
        #expect(days[1].unlocked == [22..<24] && days[2].unlocked == [0..<7.5] && days[3].unlocked.isEmpty)
        // Before the days shown only its part in them counts, and nobody opened it then.
        #expect(days[0].open == [0..<1] && days[0].openings == 0)
    }

    @Test func daysTheClocksChangeKeepTheirOwnClock() throws {
        // Forward from 2 to 3 AM on March 14, 2027.
        var spring = Home()
        spring.now = date(3, 15, 12)
        let recorded = [date(3, 1)..<date(3, 15, 12)]
        lock(&spring, "bolt", [date(3, 14, 1)..<date(3, 14, 4)], recorded: recorded)
        let sunday = try #require(try page(spring.usage()).days.last)
        // Unbroken over the hour that wasn't, which isn't unknown either.
        #expect(sunday.unlocked == [1..<4] && sunday.skipped == [2..<3] && sunday.unlockedTime == 7200 && sunday.unknown.isEmpty)
        // Back from 2 to 1 AM on November 7: 1 to 2 AM has two hours in it.
        var fall = Home()
        fall.now = date(11, 8, 12)
        let one = date(11, 7, 1)
        lock(&fall, "bolt", [one..<one.addingTimeInterval(5400), date(11, 7, 18)..<date(11, 7, 19)], recorded: [date(10, 25)..<date(11, 8, 12)])
        let long = try #require(try page(fall.usage()).days.last)
        #expect(long.unlocked == [1..<1.75, 18..<19] && long.unlockedTime == 9000 && long.skipped.isEmpty)
    }

    private func day(open: [Range<Double>] = [], unlocked: [Range<Double>] = [], through: Double = 24) -> HomeUsageDoorDay {
        HomeUsageDoorDay(day: 0, open: open, unlocked: unlocked, unknown: [], skipped: [], through: through, openTime: 0, unlockedTime: 0, unknownTime: 0, openings: 0, isRecorded: true)
    }

    @Test func aShortOpeningIsStillTwoPointsWide() {
        // 10 points an hour.
        let bar = HomeUsageDoorBar(day(open: [8..<8.02, 12..<13, 23.99..<24], through: 23), width: 240)
        #expect(bar.openings == [80..<82, 120..<130, 238..<240] && bar.symbols.isEmpty)
        #expect(bar.blank == [230..<240])
    }

    @Test func theLockIsAtTheFirstSpotNoOpeningCovers() {
        // Openings at the start and shortly after leave no room until 60.
        #expect(HomeUsageDoorBar.spot(in: 40..<100, clear: [], width: 9) == 41)
        #expect(HomeUsageDoorBar.spot(in: 40..<100, clear: [10..<20, 40..<45, 50..<59, 90..<95], width: 9) == 60)
        // No room before it ends: only the bar.
        #expect(HomeUsageDoorBar.spot(in: 40..<48, clear: [], width: 9) == nil)
        #expect(HomeUsageDoorBar.spot(in: 40..<60, clear: [45..<55], width: 9) == nil)
        let bar = HomeUsageDoorBar(day(open: [8..<8.5], unlocked: [8..<12, 14..<14.5, 20..<24]), width: 240, symbol: 9)
        #expect(bar.unlocked == [80..<120, 140..<145, 200..<240] && bar.symbols == [86, 201])
    }

    @Test func theLockBarLeavesRoomAboveIt() {
        for height in [1.5, 3, 7, 9, 18, 30] { #expect(HomeUsageDoorBar.lockHeight(height) <= height / 2) }
        #expect(HomeUsageDoorBar.lockHeight(18) == 4)
    }

    @Test func aWeekGoesFromMondayAndMoreDaysByDate() throws {
        var home = made()
        // On a Thursday the week shown is Thursday to Wednesday.
        home.now = date(3, 4, 12)
        let week = home.usage(), page = try page(week)
        #expect(page.days.map { week.weekday($0.day) } == Array(0..<7) && page.days.map(\.day) == [11, 12, 13, 7, 8, 9, 10])
        #expect(page.rows.allSatisfy { $0.days.map(\.day) == page.days.map(\.day) })
        let month = home.usage(.month)
        #expect(try self.page(month).days.map(\.day) == Array(month.shown))
    }

    @Test func aBarForEachDayOfTheRange() throws {
        for range in HomeUsageRange.allCases {
            #expect(try page(made().usage(range)).days.count == range.days)
        }
    }

    // MARK: Colors and layout (R10, R11)

    @Test @MainActor func aColorMeansOneThing() {
        #expect(HomeUsageType.doors.color == Theme.door && HomeUsageKind.doors.color == Theme.door)
        #expect(HomeUsageType.locks.color == Theme.unlocked && HomeUsageKind.locks.color == Theme.unlocked)
        #expect(HomeUsageType.doors.color != HomeUsageType.locks.color)
        for symbol in HomeUsageDoorChoice.allCases.map(\.symbol) + ["lock.open.fill"] { #expect(UIImage(systemName: symbol) != nil, "\(symbol)") }
    }

    /// The cards and the popover stay inside their width at the smallest and largest text.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .accessibility5])
    @MainActor func theCardsFitAtEveryTextSize(_ size: DynamicTypeSize) throws {
        for range in HomeUsageRange.allCases {
            let usage = made().usage(range), report = report(usage), model = HomeUsageModel()
            for page in report.doors.values {
                let cards = VStack {
                    HomeUsageDoorChoices(model: model, report: report)
                    HomeUsageDoorsCards(report: report, page: page) { _ in }
                }
                for width in [343.0, 288] {
                    let fitted = UIHostingController(rootView: cards.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: 5_000))
                    #expect(fitted.width < width + 1 && fitted.height > 200, "\(range) \(page.choice) \(fitted)")
                }
            }
            let moment = usage.moment(try page(usage), day: usage.shown.upperBound - 1, hour: 18)
            let popover = HomeUsageDoorPopover(moment: moment, calendar: usage.calendar) { _ in }
            let fitted = UIHostingController(rootView: popover.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 300, height: 2_000))
            #expect(fitted.width <= 300 && fitted.height > 100, "\(fitted)")
        }
    }

    @Test func aShortUnlockHasItsOwnMinutes() {
        let calendar = HomeUsageTests.calendar()
        func words(_ unlocked: Range<Double>, _ seconds: Int) -> String? {
            var day = self.day(unlocked: [unlocked])
            day.unlockedTime = seconds
            return plain(HomeUsageText.day(day, calendar))
        }
        #expect(words(16..<16 + 2 / 60.0, 120) == "Unlocked 2 minutes, from 4:00 PM to 4:02 PM. Closed")
        #expect(words(16..<16 + 20 / 3600.0, 20) == "Unlocked 20 seconds, at 4:00 PM. Closed")
    }

    @Test func manyDaysAreSaidInShort() throws {
        var home = Home()
        home.record("entry", what: "contact", kind: "contactSensor", every(8, minutes: 5), recorded: all)
        home.device("entry", .doors, subject: .contact)
        lock(&home, "bolt", [date(3, 2, 18)..<date(3, 2, 20)], recorded: [date(2, 22)..<date(3, 3, 2), date(3, 3, 4)..<date(3, 8, 12)])
        let rows = try page(home.usage(.month)).rows
        // Recorded from February 22: 14 days of the 30, one of them in part for the lock.
        #expect(rows.map(HomeUsageText.days) == ["Unlocked on 1 of 30 days. 16 days not recorded. 1 day recorded in part", "Open on 7 of 30 days. 16 days not recorded"])
        // One that never was isn't said to have been locked.
        var none = Home()
        door(&none, "entry", every(8, minutes: 5), lock: "bolt")
        none.device("bolt", .locks, subject: .lock)
        #expect(try #require(page(none.usage(.month)).rows.first.map(HomeUsageText.days)) == "Open on 7 of 30 days. 23 days not recorded. 7 days recorded in part")
    }

    @Test func everyDayAndHourHasWords() throws {
        let usage = made().usage(), page = try page(usage)
        #expect(plain(HomeUsageText.day(page.days[0], usage.calendar)) == "Unlocked 3 hours, from 6:00 PM to 9:00 PM. Open 46 minutes, 4 openings")
        #expect(HomeUsageText.spoken(page.numbers) == "Unlocked 3 hours per day, 4 openings per day")
        for day in page.days {
            for hour in 0..<24 { #expect(!HomeUsageText.hour(usage.moment(page, day: day.day, hour: hour)).isEmpty) }
        }
        #expect(HomeUsageText.day(day(through: 0), usage.calendar) == "Not on this device yet")
        #expect(HomeUsageText.day(day(), usage.calendar) == "Locked. Closed")
    }
}
