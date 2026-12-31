import Foundation
import Testing
@testable import HomeApp

/// F3.37 - Keep Lights On When the Door Is Shut (K1 to K15), against made-up homes only.
@MainActor
struct ShutDoorTests {
    typealias Bed = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Condition = AutomationDraft.Condition

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let isOpen = Condition.contact(sensorID: "bedroom-door", open: true)
    private static let door = AutomationVocabulary.Contact(id: Sample.door, name: "Bedroom Door", reachable: true)
    private static let nap = Sample.nap.condition

    /// The Bedroom with its rows added and a door sensor.
    private static func bed(doors: Int = 1, _ change: (inout AutomationDraft) -> Void = { _ in }) -> Bed {
        var room = Sample.room()
        Sample.split(&room)
        let den = Bed { drafts in
            drafts = room.automations.compactMap(\.draft)
            for index in drafts.indices where drafts[index].triggerID == Sample.vacant {
                // Everything there is, so Use One Vacant has nothing to add.
                drafts[index].steps.append(.init(channelID: Sample.humidifier, on: false))
                change(&drafts[index])
            }
        }
        if doors > 0, var room = den.home.room {
            Sample.addDoor(&room)
            den.home.room = room
        }
        den.doors = Array([door, .init(id: "closet", name: "Closet Door", reachable: true)].prefix(doors))
        return den
    }

    private func vacant(_ den: Bed) throws -> AutomationDraft { try #require(den.home[Sample.vacant]).draft }

    // MARK: The row (K1, K3, K6 to K8)

    @Test func oneTapAddsTheDoor() async throws {
        let den = Self.bed(), before = den.home.automations, was = try vacant(den), plan = try den.plan(.vacantDoor)
        #expect(plan.title == "Keep Lights On When the Door Is Shut" && plan.group == .empty && plan.under == Sample.vacant)
        #expect(plan.isReady && plan.changes.map(\.id) == [Sample.vacant] && plan.door?.text == "Bedroom Door Open")
        // Nothing is read yet, so it says nothing about it.
        #expect(plan.closed == "Only if Bedroom Door is open" && plan.seen == nil && plan.say.count == 1)
        // Its fan and purifier wait too.
        #expect(plan.notes.first == "Everything else it does waits for the door too: Ceiling Fan, Purifier, and Humidifier.", "\(plan.notes)")
        #expect(plan.notes.last == "If you leave and shut the door behind you, the lights stay on.")
        await den.make(plan)
        #expect(den.result?.state == .done && !den.has(.vacantDoor), "\(den.result?.lines ?? [])")
        let now = try vacant(den)
        #expect(now.conditions == was.conditions + [Self.isOpen] && now.steps == was.steps)
        await den.undo()
        #expect(den.home.automations == before && den.has(.vacantDoor))
    }

    /// Removed from the Bedrooms template and put back (F3.38, E9).
    @Test func aRemovedRuleAsksNothing() throws {
        let den = Self.bed(), today = try #require(den.read()).rows(), before = den.home.automations
        #expect(TemplatePage.bedroom.rules(in: .vacant).contains(.vacantDoor) && TemplatePage.bedroom.starts(with: .vacantDoor) == BedroomTemplate.vacantWaitsForDoor)
        #expect(TemplatePage.common.starts(with: .vacantDoor) == nil && TemplatePage.interior.starts(with: .vacantDoor) == nil)
        var read = try #require(den.read())
        read.templates.set(.bedroom, .vacantDoor, isOn: false, at: Date(timeIntervalSince1970: 1))
        #expect(!read.rows().contains { $0.row == .vacantDoor } && !read.dismissedRows().contains { $0.row == .vacantDoor })
        #expect(read.look?.devices.contains(.door) == true)
        read.templates.set(.bedroom, .vacantDoor, isOn: true, at: Date(timeIntervalSince1970: 2))
        #expect(read.rows() == today)
        // One that was dismissed isn't brought back by it.
        den.standard.dismiss(try den.plan(.vacantDoor))
        read = try #require(den.read())
        read.templates.set(.bedroom, .vacantDoor, isOn: false, at: Date(timeIntervalSince1970: 1))
        #expect(!read.dismissedRows().contains { $0.row == .vacantDoor })
        read.templates.set(.bedroom, .vacantDoor, isOn: true, at: Date(timeIntervalSince1970: 2))
        #expect(!read.rows().contains { $0.row == .vacantDoor } && read.dismissedRows().contains { $0.row == .vacantDoor })
        #expect(den.home.automations == before)
    }

    @Test func onlyWithOneDoor() {
        #expect(!Self.bed(doors: 0).has(.vacantDoor) && Self.bed().has(.vacantDoor) && !Self.bed(doors: 2).has(.vacantDoor))
    }

    @Test func notWhereItGoesByTheDoorAlready() {
        for open in [true, false] { #expect(!Self.bed { $0.conditions.append(.contact(sensorID: Sample.door, open: open)) }.has(.vacantDoor)) }
    }

    @Test func onlyWhereItTurnsALightOff() throws {
        #expect(!Self.bed { $0.steps.removeAll { ![Sample.fan, Sample.purifier, Sample.humidifier].contains($0.channelID) } }.has(.vacantDoor))
        let lightsOnly = Self.bed { $0.steps.removeAll { [Sample.fan, Sample.purifier, Sample.humidifier].contains($0.channelID) } }
        // Use One Vacant would add the rest first.
        lightsOnly.standard.dismiss(try lightsOnly.plan(.oneVacant))
        #expect(try lightsOnly.plan(.vacantDoor).notes == ["If you leave and shut the door behind you, the lights stay on."])
    }

    /// Both parts wait for the door, and the break stays.
    @Test func itsBreakStays() async throws {
        let den = Self.bed { $0.conditions.append(Self.nap) }
        den.standard.change(den.roomID) { $0.breaks = [Sample.nap] }
        await den.make(try den.plan(.vacantDoor))
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        #expect(try vacant(den).conditions.contains(Self.nap) && vacant(den).conditions.contains(Self.isOpen))
    }

    @Test func dismissedItStaysAwayUntilReset() throws {
        let den = Self.bed()
        den.standard.dismiss(try den.plan(.vacantDoor))
        #expect(!den.has(.vacantDoor) && den.standard.choices(in: den.roomID).hasAnswers)
        let plan = try #require(den.read()?.dismissedRows().first { $0.row == .vacantDoor })
        den.standard.bringBack(plan)
        #expect(den.has(.vacantDoor))
        den.standard.dismiss(try den.plan(.vacantDoor))
        den.standard.reset(den.roomID)
        #expect(den.has(.vacantDoor))
    }

    @Test func aRefusedOneLeavesVacant() async throws {
        let den = Self.bed(), before = den.home.automations
        den.home.refuses = "change its conditions"
        await den.make(try den.plan(.vacantDoor))
        #expect(den.home.automations == before && den.result?.state == .unchanged && den.has(.vacantDoor))
    }

    // MARK: It waits (K4)

    @Test func itWaits() throws {
        func has(_ change: (Bed) -> Void) -> Bool { let den = Self.bed(); change(den); return den.has(.vacantDoor) }
        #expect(has { _ in })
        #expect(!has { $0.standard.change($0.roomID) { $0.locks[Sample.vacant] = true } }, "locked by hand")
        #expect(!has { den in den.home.set(den.home.automations.map { var one = $0; if one.id == Sample.vacant { one.isEnabled = false }; return one }) }, "off")
        #expect(!has { den in den.home.set(den.home.automations.map { var one = $0; if one.id == Sample.vacant { (one.isEnabled, one.pausedUntil) = (false, .now.addingTimeInterval(3600)) }; return one }) }, "paused")
        #expect(!has { $0.home.edit(Sample.vacant) { $0.draft.conditions.append(.setInHome(index: 0, fingerprint: "sample")) } }, "a condition this app can't read")
        #expect(!has { $0.home.edit(Sample.vacant) { $0.hasUnread = true } }, "an action this app can't read")
        // A silent sensor says nothing about who's there (F46).
        #expect(!has { $0.use = RoomDayUse(); $0.use?.silentDays = 5 })
    }

    /// Only its conditions change, so what Home keeps stays as it is, unless any save would move it (as for `doorShut`).
    @Test func homesOwnActionsStay() async throws {
        let den = Self.bed()
        den.home.homeMade = [Sample.vacant]
        let steps = try vacant(den).steps
        await den.make(try den.plan(.vacantDoor))
        #expect(den.result?.state == .done && den.home.sets.isEmpty, "\(den.result?.lines ?? [])")
        #expect(try vacant(den).steps == steps && vacant(den).conditions.contains(Self.isOpen))
        var read = try #require(Self.bed().read())
        read.alwaysMoves = [Sample.vacant]
        // With Vacant at Day Start waiting too, its move doesn't show beside this row, and comes once that's gone.
        let both = Self.withScene()
        both.home.edit(Sample.vacant) { $0.hasHomeActions = true }
        both.home.homeMade = [Sample.vacant]
        #expect(both.has(.vacantDoor) && !both.has(.convert(Sample.vacant)) && !both.has(.vacantAtStart))
        both.standard.dismiss(try both.plan(.vacantDoor))
        #expect(both.has(.convert(Sample.vacant)))
        let rows = read.rows().map(\.row)
        #expect(!rows.contains(.vacantDoor) && rows.contains(.convert(Sample.vacant)))
    }

    /// Another row about the same automation comes first, and dismissed it doesn't stand in the way.
    @Test func anotherRowAboutVacantComesFirst() throws {
        let den = Self.bed { $0.steps.removeAll { $0.channelID == Sample.lamp } }
        #expect(den.has(.oneVacant) && !den.has(.vacantDoor))
        den.standard.dismiss(try den.plan(.oneVacant))
        #expect(den.has(.vacantDoor))
    }

    @Test func aRoomWithOnlyMotionHasNone() {
        let den = Self.bed()
        for index in den.home.room?.sensors.indices ?? 0..<0 where den.home.room?.sensors[index].kind == .occupancy { den.home.room?.sensors[index].kind = .motion }
        #expect(!den.has(.vacantDoor))
    }

    // MARK: Beside the others (K2, K8, K14)

    private static func withScene() -> Bed { bed { $0.sceneName = "Bedroom Vacant" } }

    @Test(arguments: [true, false]) func eitherOneCanComeFirst(_ isDoorFirst: Bool) async throws {
        let den = Self.withScene(), rows: [StandardRow] = isDoorFirst ? [.vacantDoor, .vacantAtStart] : [.vacantAtStart, .vacantDoor]
        #expect(den.has(.vacantDoor) && den.has(.vacantAtStart))
        for row in rows {
            await den.make(try den.plan(row))
            #expect(den.result?.state == .done, "\(row) \(den.result?.lines ?? [])")
        }
        #expect(!den.has(.vacantDoor) && !den.has(.vacantAtStart) && !den.has(.oneVacant))
        #expect(try vacant(den).conditions.contains(Self.isOpen) && den.made.flatMap { den.home.partner(of: $0.id) } == Sample.vacant)
        #expect(den.isWhole())
    }

    @Test(arguments: [true, false]) func besideTheOneForTheDoorOnLights(_ isVacantFirst: Bool) async throws {
        let den = Self.bed()
        for row in isVacantFirst ? [StandardRow.vacantDoor, .doorShut] : [.doorShut, .vacantDoor] where den.has(row) { await den.make(try den.plan(row)) }
        #expect(!den.has(.vacantDoor) && !den.has(.doorShut) && den.has(.vacantDoor) == den.has(.doorShut))
        #expect(try vacant(den).conditions.contains(Self.isOpen))
    }

    /// With the door it's still the room's Vacant.
    @Test func itIsStillVacant() async throws {
        let den = Self.withScene(), rows = Set(den.rows.map(\.row))
        await den.make(try den.plan(.vacantDoor))
        let read = try #require(den.read()), item = try #require(read.items.first { $0.id == Sample.vacant })
        #expect(item.kind == .vacant && Set(den.rows.map(\.row)) == rows.subtracting([.vacantDoor]))
        // A new light still goes into it, and its door stays.
        den.home.room?.lights.append(Device(id: "new-device", name: "Desk Lamp", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: "new", name: "Desk Lamp", isOn: true, level: 40)]))
        let plan = try den.plan(.oneVacant)
        #expect(plan.changes.map(\.id) == [Sample.vacant] && plan.changes.first?.draft.conditions.contains(Self.isOpen) == true)
        await den.make(plan)
        let now = try vacant(den)
        #expect(now.steps.map(\.channelID).contains("new") && now.conditions.contains(Self.isOpen))
    }

    /// The lights a hand leaves on: only the trips with the door open.
    @Test func leftOnGoesByTheDoor() throws {
        let den = Self.bed()
        func left(_ open: [Range<Int>]?) throws -> [Int] {
            var read = try #require(den.read()), use = RoomDayUse(), shut = ShutDoorUse()
            use.leftOn = [Sample.glow: SampleLivingRoom.tableTrips([(daysAgo: 1, hour: 9, minutes: 60), (daysAgo: 2, hour: 10, minutes: 60), (daysAgo: 3, hour: 11, minutes: 60)])]
            shut.open = open
            use.shutDoor = shut
            read.use = use
            read.home.automations = read.home.automations.map { var one = $0; one.draft.steps.removeAll { $0.channelID == Sample.glow }; return one }
            return read.lightsLeftOn([Self.isOpen], read.items).flatMap(\.trips).map(\.lowerBound)
        }
        let starts = SampleLivingRoom.tableTrips([(daysAgo: 1, hour: 9, minutes: 60), (daysAgo: 2, hour: 10, minutes: 60), (daysAgo: 3, hour: 11, minutes: 60)]).trips.map(\.start)
        #expect(try left(nil).isEmpty && left([]).isEmpty)
        #expect(try left(starts.map { $0 - 60..<$0 + 60 }).sorted() == starts.sorted())
        #expect(try left(starts.prefix(2).map { $0 - 60..<$0 + 60 }).sorted() == starts.prefix(2).sorted())
    }

    /// Suggest Changes knows it, and no other automation with a contact sensor.
    @Test func suggestChangesKnowsIt() throws {
        func marked(_ den: Bed) throws -> [String] {
            let room = try #require(den.home.room), home = try #require(den.home.homeAutomations())
            return home.locking(in: room, den.standard.choices(in: den.roomID), bedtimes: den.bedtimes, shown: den.shown).automations.filter(\.waitsForDoor).map(\.id)
        }
        #expect(try marked(Self.bed()).isEmpty && marked(Self.bed { $0.conditions.append(Self.isOpen) }) == [Sample.vacant])
        let window = Self.bed { $0.conditions.append(Self.isOpen) }
        window.shown.contactKinds[Sample.door] = .window
        #expect(try marked(window).isEmpty)
    }

    // MARK: What was recorded (K9 to K11)

    nonisolated private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    /// Noon on a made-up day, whose last full day is `day(1)`.
    nonisolated private static let now = Date(timeIntervalSince1970: 1_800_014_400 - 1_800_014_400.0.truncatingRemainder(dividingBy: 86400) + 43200)
    nonisolated private static let today = Int(now.timeIntervalSince1970) - 43200
    /// So many days ago, at this time.
    nonisolated private static func at(_ ago: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Int { today - ago * 86400 + hour * 3600 + minute * 60 + second }

    /// One time the room read vacant: from 2 PM so many days ago, for so long, with the light going off after so many
    /// seconds (nil: it stays on), and the door opening after so many (nil: it stays shut).
    private struct Event {
        var ago = 1
        var vacant = 300
        var off: Int? = 5
        var opens: Int?
        var wasOn = true
        var doorOpen = false
    }

    private static func use(_ events: [Event], gap: (record: Int, range: Range<Int>)? = nil, marks: [AutomationMark] = [], days: Int = 28, door hasDoor: Bool = true, lights hasLights: Bool = true) -> ShutDoorUse {
        let whole = at(days, 0)..<today + 43200
        var empty: [Range<Int>] = [], on: [Range<Int>] = [], open: [Range<Int>] = []
        for event in events {
            let start = at(event.ago, 14)
            empty.append(start..<start + event.vacant)
            if event.wasOn { on.append(start - 1800..<start + (event.off ?? event.vacant + 600)) }
            if event.doorOpen { open.append(start - 60..<start + 60) }
            if let opens = event.opens { open.append(start + opens..<start + opens + 20) }
        }
        empty.sort { $0.lowerBound < $1.lowerBound }
        on.sort { $0.lowerBound < $1.lowerBound }
        open.sort { $0.lowerBound < $1.lowerBound }
        func cut(_ ranges: [Range<Int>], _ record: Int) -> [Range<Int>] {
            guard let gap, gap.record == record else { return ranges }
            return ranges.flatMap { UsageRanges.subtract([gap.range], from: $0) }
        }
        let occupied = UsageRanges.subtract(empty, from: whole)
        return ShutDoorUse(occupancy: (empty: cut(empty, 0), occupied: cut(occupied, 0)), door: hasDoor ? .init(on: cut(open, 1), recorded: cut([whole], 1)) : nil,
                           lights: hasLights ? [.init(on: cut(on, 2), recorded: cut([whole], 2))] : nil, marks: marks, now: now, calendar: calendar)
    }

    @Test func outOnSomeone() {
        let use = Self.use([Event()])
        #expect(use.outs == [.init(at: Self.at(1, 14), after: 300)] && use.left.isEmpty && use.recent == .init(out: 1, left: 0))
        #expect(use.days.count == 28 && use.week == Self.at(7, 0)..<Self.today)
        // It opened only after they were seen again.
        #expect(Self.use([Event(opens: 400)]).recent?.out == 1)
    }

    @Test func nearMissesArentOnes() {
        for (event, why) in [(Event(opens: 100), "the door opened first"), (Event(doorOpen: true), "it was open"), (Event(off: 61), "the light went off too late"),
                             (Event(off: -60), "it was off already"), (Event(wasOn: false), "it was never on"), (Event(vacant: 30, off: 45), "it went off after they were seen")] {
            #expect(Self.use([event]).outs.isEmpty, "\(why)")
        }
        #expect(Self.use([Event(off: 60)]).outs.count == 1)
    }

    @Test func leftOnBehindAShutDoor() {
        #expect(Self.use([Event(vacant: 3600, off: nil, opens: 3000)]).left == [Self.at(1, 14)])
        for (event, why) in [(Event(vacant: 3600, off: nil), "it never opened"), (Event(vacant: 3600, off: 599, opens: 3000), "it went off sooner"), (Event(vacant: 500, off: nil, opens: 400), "not for long enough"),
                             (Event(vacant: 3600, off: nil, opens: 3000, doorOpen: true), "it was open"), (Event(vacant: 3600, off: nil, opens: 3000, wasOn: false), "it was never on")] {
            #expect(Self.use([event]).left.isEmpty, "\(why)")
        }
        #expect(Self.use([Event(vacant: 3600, off: 600, opens: 3000)]).left.count == 1)
    }

    /// A gap in any one of the three leaves the event out, and a long one its whole day (K11).
    @Test(arguments: 0..<3) func aGapLeavesItOut(_ record: Int) {
        let start = Self.at(1, 14)
        #expect(Self.use([Event()], gap: (record, start - 1..<start + 2)).outs.isEmpty)
        // And after the light went off, before they were seen again or the door opened.
        #expect(Self.use([Event()], gap: (record, start + 60..<start + 120)).outs.isEmpty)
        #expect(Self.use([Event(vacant: 3600, off: nil, opens: 3000)], gap: (record, start + 2000..<start + 2060)).left.isEmpty)
        let elsewhere = Self.use([Event()], gap: (record, Self.at(1, 3)..<Self.at(1, 3, 2)))
        #expect(elsewhere.outs.count == 1 && elsewhere.days.count == 28)
        let day = Self.use([Event(), Event(ago: 2)], gap: (record, Self.at(1, 3)..<Self.at(1, 4)))
        #expect(day.outs.map(\.at) == [Self.at(2, 14)] && day.days.count == 27)
    }

    @Test func todayDoesntCount() {
        let start = Self.at(0, 9), whole = Self.at(28, 0)..<Self.today + 43200
        let use = ShutDoorUse(occupancy: (empty: [start..<start + 300], occupied: UsageRanges.subtract([start..<start + 300], from: whole)), door: .init(on: [], recorded: [whole]),
                              lights: [.init(on: [start - 600..<start + 5], recorded: [whole])], marks: [], now: Self.now, calendar: Self.calendar)
        #expect(use.outs.isEmpty && use.recent == .init())
    }

    @Test func tooLittleSaysNothing() {
        #expect(Self.use([Event()], days: 4).recent == nil && Self.use([Event()], days: 5).recent?.out == 1)
        #expect(Self.use([Event()], door: false).missing == .door && Self.use([Event()], door: false).recent == nil)
        #expect(Self.use([Event()], lights: false).missing == .others && Self.use([Event()], lights: false).recent == nil)
    }

    @Test func onlyTheLastSevenDays() {
        let use = Self.use((1...9).map { Event(ago: $0) })
        #expect(use.recent?.out == 7 && use.latest.map(\.at) == [1, 2, 3].map { Self.at($0, 14) } && use.outs.count == 9)
    }

    @Test func whatTheRowSays() throws {
        let den = Self.bed()
        func plan(_ shut: ShutDoorUse?) throws -> StandardPlan {
            den.use = RoomDayUse()
            den.use?.shutDoor = shut
            return try den.plan(.vacantDoor)
        }
        let seen = try plan(Self.use([Event(ago: 1), Event(ago: 3), Event(ago: 4, vacant: 3600, off: nil, opens: 3000)]))
        #expect(seen.closed == "Lights went out on someone 2 times in the last 7 days" && seen.seen?.count == 2 && seen.say.isEmpty)
        #expect(seen.seen?.latest.count == 2 && seen.seen?.latest.first?.after == "Occupied again after 5 min")
        #expect(seen.notes.last == "If you leave and shut the door behind you, the lights stay on. That happened 1 time in the last 7 days.")
        for (shut, line) in [(Self.use([]), "No lights went out on someone in the last 7 days."), (Self.use([Event()], door: false), "Bedroom Door isn’t recorded, so how often that happens isn’t known."),
                             (Self.use([Event()], lights: false), "The room’s sensor or lights aren’t all recorded, so how often that happens isn’t known."),
                             (Self.use([], days: 5), "No lights went out on someone in the 5 recorded days of the last 7."),
                             (Self.use([Event()], days: 3), "Too little is recorded to say how often that happens.")] {
            let none = try plan(shut)
            #expect(none.closed == "Only if Bedroom Door is open" && none.seen == nil && none.say.last == line && none.isReady)
        }
    }

    /// More was recorded between the look and the tap: still the same change.
    @Test func newCountsArentAnotherRow() async throws {
        let den = Self.bed()
        den.use = RoomDayUse()
        den.use?.shutDoor = Self.use([Event()])
        let shown = try den.plan(.vacantDoor)
        den.use?.shutDoor = Self.use([Event(), Event(ago: 2)])
        await den.make(shown)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
    }

    // MARK: Before and since (K12)

    private static func mark(_ ago: Int, _ parts: [AutomationPart]? = [.conditions]) -> AutomationMark { AutomationMark(at: at(ago, 12), changed: parts) }

    @Test func beforeAndSince() {
        let events = [Event(ago: 9), Event(ago: 10), Event(ago: 16), Event(ago: 3, vacant: 3600, off: nil, opens: 3000), Event(ago: 8)]
        #expect(Self.use(events, marks: [Self.mark(8)]).comparison == .known(before: .init(out: 2, left: 0), since: .init(out: 0, left: 1)))
        // Another part changed since, which isn't about the door.
        #expect(Self.use(events, marks: [Self.mark(8), Self.mark(4, [.hours])]).comparison.isKnown)
    }

    @Test func withoutOneMarkThatFits() {
        #expect(Self.use([]).comparison == .none && Self.use([], marks: [Self.mark(8), Self.mark(12)]).comparison == .none)
        #expect(Self.use([], marks: [Self.mark(8, [.hours])]).comparison == .none, "another part")
        #expect(Self.use([], marks: [Self.mark(10, nil), Self.mark(8)]).comparison == .none, "made only then")
        #expect(Self.use([], marks: [Self.mark(25)]).comparison == .none, "before what's recorded here")
        #expect(Self.use([], marks: [Self.mark(8)], days: 12).comparison == .none, "too little before it")
    }

    @Test func beforeSevenDaysItSaysWhen() {
        func day(_ ago: Int) -> ShutDoorUse.Comparison { .waiting(Date(timeIntervalSince1970: TimeInterval(Self.at(ago, 0)))) }
        #expect(Self.use([], marks: [Self.mark(1)]).comparison == day(-7))
        #expect(Self.use([], marks: [Self.mark(7)]).comparison == day(-1))
        #expect(Self.use([], marks: [Self.mark(0, [.conditions])], days: 20).comparison == day(-8))
    }

    @Test func whatTheOpenedVacantSays() throws {
        let den = Self.bed { $0.conditions.append(Self.isOpen) }
        func story(_ shut: ShutDoorUse?) -> ShutDoorStory? {
            den.use = RoomDayUse()
            den.use?.shutDoor = shut
            return den.read()?.shutDoorStory(Sample.vacant)
        }
        #expect(den.read()?.shutDoorStory(Sample.vacant) == nil, "nothing is read yet")
        #expect(story(Self.use([Event(ago: 10)], marks: [Self.mark(8)])) == .init(before: .init(out: 1), since: .init()))
        #expect(story(Self.use([Event(ago: 2)])) == .init(since: .init(out: 1)))
        let waiting = story(Self.use([Event(ago: 10)], marks: [Self.mark(2)]))
        #expect(waiting?.before == nil && waiting?.since == .init() && waiting?.note?.hasPrefix("From ") == true)
        #expect(story(Self.use([], door: false)) == .init(note: "Bedroom Door isn’t recorded, so how often that happens isn’t known."))
        #expect(den.read()?.shutDoorStory(Sample.lights) == nil)
        // One that doesn't wait for the door has none.
        let other = Self.bed()
        other.use = den.use
        #expect(other.read()?.shutDoorStory(Sample.vacant) == nil)
    }

    // MARK: The load (K13)

    @Test func whatItAsksFor() throws {
        let den = Self.bed(), room = try #require(den.home.room), asked = try #require(RoomUseRequest(room, den.read()).shutDoor)
        #expect(asked.door.id == Sample.door && asked.automation == den.home[Sample.vacant]?.name && !asked.lights.isEmpty)
        // Only the lights it turns off.
        let fewer = Self.bed { $0.steps.removeAll { [Sample.lamp, Sample.strip].contains($0.channelID) } }
        let some = try #require(RoomUseRequest(room, fewer.read()).shutDoor).lights.map(\.id)
        #expect(!some.contains(Sample.lamp) && some.contains(Sample.ceiling) && some.count < asked.lights.count, "\(some)")
        // Once it waits for the door it's still asked, for before and since.
        #expect(RoomUseRequest(room, Self.bed { $0.conditions.append(Self.isOpen) }.read()).shutDoor == asked)
        #expect(RoomUseRequest(room, Self.bed(doors: 2).read()).shutDoor == nil && RoomUseRequest(room, nil).shutDoor == nil)
    }

    /// From the recording itself: the room, its door, a light and the mark, in one load.
    private func load(hasDoor: Bool = true, shares: Bool = false) async -> ShutDoorUse? {
        let now = Date(timeIntervalSince1970: 1_790_000_000), today = Int(now.timeIntervalSince1970) / UsageBlock.seconds
        func service(_ id: String, _ kind: String) -> UsageServiceIdentity { UsageServiceIdentity(service: id, accessory: "\(id)-accessory", roomName: "Den", accessoryName: id, serviceName: id, type: kind, kind: kind) }
        let sensor = service("sensor", "occupancySensor"), door = service("door", "contactSensor"), light = service("light", "lightbulb"), services = [sensor, door, light]
        var directory = UsageDirectory()
        directory.update(with: hasDoor ? services : [sensor, light])
        let blocks = (today - 200..<today).map { index in
            var block = UsageBlock(index: index)
            // Occupied, vacant for 5 minutes in the middle, and occupied again. The light goes off 5 seconds in.
            let out = block.start + 600, back = out + 300
            func add(_ service: UsageServiceIdentity, _ what: String, _ pieces: [(Int, Int, Double)]) {
                block.rooms[UsageID.home(service.service)] = "den"
                block.pieces[UsageID.home(service.service)] = [what: pieces.map { UsagePiece(start: $0.0, end: $0.1, value: $0.2, changed: true) }]
            }
            add(sensor, "occupancy", [(block.start, out, 1), (out, back, 0), (back, block.end, 1)])
            if hasDoor { add(door, "contact", [(block.start, block.end, 0)]) }
            add(light, "power", [(block.start, out + 5, 1), (out + 5, back, 0), (back, block.end, 1)])
            return block
        }
        var snapshot = UsageSnapshot(directory: directory, history: UsageHistory(blocks))
        let key = UsageID.automation("Vacant"), mark = AutomationMark(at: Int(now.timeIntervalSince1970) - 3 * 86400, changed: [.conditions])
        snapshot.automations = UsageAutomations(entries: [.init(id: "a", key: key, marks: [mark])] + (shares ? [.init(id: "b", key: key, marks: [])] : []))
        let library = UsageLibrary(keys: UsageKeys(services)) { [snapshot] _, _ in snapshot }
        var request = RoomUseRequest(sensors: ["sensor-accessory"], lights: [], hasLightSensor: false, limit: 20)
        request.shutDoor = ShutDoorRequest(door: SuggestionDevice(id: "door", subject: .contact("door", lock: nil)), lights: [SuggestionDevice(id: "light", subject: UsageSubject(kind: .light, services: ["light"]))], automation: "Vacant")
        return await library.roomUse(request, place: nil, now: now).shutDoor
    }

    @Test func itIsReadFromTheRecording() async throws {
        let use = try #require(await load()), perDay = 86400 / UsageBlock.seconds
        #expect(use.missing == nil && use.outs.allSatisfy { $0.after == 300 } && use.left.isEmpty && use.open == [])
        #expect(use.recent?.out == 7 * perDay, "\(String(describing: use.recent)) \(use.days.count)")
        #expect(use.changed != nil && use.latest.count == 3)
        // Another automation has the same name, so nothing says which one changed.
        #expect(await load(shares: true)?.changed == nil)
        #expect(await load(hasDoor: false)?.missing == .door)
    }
}
