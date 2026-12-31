import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import HomeApp

/// W3 - Fans Off When Empty (K1 to K23, T1), against a made-up home only.
@MainActor
struct FansOffTests {
    private typealias Sample = SampleStandardSet

    private static let occupied = "standard-occupied", vacant = "standard-vacant", lampOff = "standard-lamp", evening = "standard-evening"

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func hours(_ from: TimeOfDay, _ to: TimeOfDay) -> SuggestionHours { SuggestionHours(from: from, to: to) }
    nonisolated private static func left(_ hour: Int, _ minute: Int = 0, for minutes: Int = 60, day: Int = 3) -> FanUse.Time {
        .init(second: (hour * 60 + minute) * 60, weekday: day, seconds: minutes * 60)
    }
    nonisolated private static func use(_ times: FanUse.Time..., recorded: Int = 6 * 86_400) -> FanUse { FanUse(recorded: recorded, times: times) }

    /// The sample Living Room, with a second fan, its choices and its bedtime.
    @MainActor private final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        var pauses: [AutomationPauses] = []
        var bedtimes: UsageBedtimes? = UsageBedtimes()
        /// A room with a known bedtime has its template's rows in the app (F3a), and these are W3's.
        var usesTemplate = false
        /// More of the home than this room's own.
        var others: [HomeAutomations.Automation] = []
        var scenes: [HomeAutomations.Scene] = []
        let lamp: String, fan: String
        let tower = Sample.tower
        var roomID: String { home.room?.id ?? "" }

        init(_ change: (inout [AutomationDraft]) -> Void = { _ in }) throws {
            var room = try #require(SampleHomeStore.otherRooms().first { $0.name == Sample.roomName })
            room = Sample.room(room)
            room.air.append(Sample.device(Sample.tower, "Tower Fan", .fan, level: 40))
            room.scenes = [RoomScene(id: "bed", name: "Lights Out", kind: .sleep), RoomScene(id: "read", name: "Reading", kind: .other)]
            lamp = try #require(room.lights.first?.channels.first?.id)
            fan = try #require(room.air.first?.channels.first?.id)
            var drafts = Sample.drafts(lamp: lamp, fan: fan)
            change(&drafts)
            home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: room)
            scenes = [.init(id: "bed", name: "Lights Out", steps: [.init(channelID: lamp, on: false), .init(channelID: fan, on: true, level: 30)])]
        }

        func read() -> StandardRoom? {
            guard let room = home.room, var now = home.homeAutomations() else { return nil }
            now.automations += others
            now.scenes += scenes
            now = now.marking(pauses)
            var read = StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: RoomChoices()), vocabulary: AutomationVocabulary(room: room),
                                alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID),
                                fans: SuggestionFan.all(in: room, choices: RoomChoices()), night: RoomNight.of(room, in: now, bedtimes))
            read.usesTemplate = usesTemplate
            return read
        }

        func found(_ uses: [String: FanUse]) { standard.keepFans(uses, of: read()?.fans.map(\.id) ?? [], in: roomID) }
        func tag(_ scene: String = "Lights Out", byHand time: TimeOfDay? = nil) {
            bedtimes?.set(UsageID.scene(scene), in: UsageID.room(Sample.roomName), at: .now)
            if let time { bedtimes?.setTime(time, in: UsageID.room(Sample.roomName), at: .now) }
        }
        /// An automation that runs the bedtime scene, as the home names it.
        func runs(_ id: String = "night", _ starts: AutomationDraft.Start..., on: Bool = true, days: Set<Int>? = nil) {
            var automation = SuggestionDen.automation(.init(triggerID: id, name: "Night \(id)", start: starts.count == 1 ? starts[0] : .unknown("several"),
                                                            conditions: days.map { [.days($0)] } ?? [], steps: scenes[0].steps), on: on)
            if starts.count > 1 { automation.starts = starts }
            others.append(automation)
            scenes[0].runBy.append(id)
        }

        func plan(_ row: StandardRow = .fansOff, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak)) }
        func hasPlan(_ row: StandardRow = .fansOff) -> Bool { read()?.plan(row) != nil }
        var rows: [StandardPlan] { read()?.rows() ?? [] }
        var foundRows: [StandardPlan] { rows.filter { $0.isFound } }
        func finding(_ fan: String? = nil, missing: [String: String] = [:]) -> StandardRoom.FanFinding? {
            read()?.fanFindings(missing: missing).first { $0.id == fan ?? self.fan }
        }
        func make(_ plan: StandardPlan, role: AppRole = .setup) async {
            await standard.make(plan, in: home, role: role, suggestions: suggestions, read: read, record: { _, _ in })
        }
        func add(_ plan: StandardPlan, role: AppRole = .setup) async {
            await standard.add(plan, in: home, role: role, suggestions: suggestions, read: read, record: { _, _ in })
        }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        var result: StandardResult? { standard.results[roomID]?.last }
        var readings: [String: SuggestionReading] { Dictionary(uniqueKeysWithValues: home.automations.map { ($0.id, SuggestionReading($0)) }) }
        var made: HomeAutomations.Automation? { home.automations.first { $0.id.hasPrefix("made-") } }

        /// Room Vacant doesn't turn the Ceiling Fan off, so there's nothing to take a fan from.
        func takesFromNothing() { home.edit(FansOffTests.vacant) { $0.draft.steps.removeAll { $0.channelID == self.fan } } }

        /// Turn Off Fans there already, for the Ceiling Fan, in these hours.
        func hasFansOff(_ hours: SuggestionHours?, on: Bool = true, _ also: [AutomationDraft.Condition] = []) {
            let draft = AutomationDraft(triggerID: "fans", name: "\(Sample.roomName) - Turn Off Fans When Empty", start: .presence(sensorID: Sample.sensor, detected: false),
                                        conditions: (hours.map { [.between($0.from, $0.to)] } ?? []) + also, steps: [.init(channelID: fan, on: false)])
            home.set(home.automations.map { automation in
                var automation = automation
                automation.draft.steps.removeAll { $0.channelID == fan && $0.on == false }
                return automation
            } + [SuggestionDen.automation(draft, on: on)])
        }
    }

    nonisolated private static func index(_ drafts: [AutomationDraft], _ id: String) -> Int { drafts.firstIndex { $0.triggerID == id }! }

    /// F3a, T10: a bedroom has one Vacant, and none of the fans' own rows.
    @Test func aBedroomHasNoFanRows() throws {
        let den = try Den()
        den.takesFromNothing()
        den.found([den.tower: Self.use(Self.left(9), Self.left(14))])
        den.usesTemplate = true
        #expect(den.hasPlan())
        den.tag(byHand: Self.time(20))
        #expect(den.rows.filter { $0.isFound || $0.row == .fansOff }.isEmpty)
        #expect(den.finding(den.tower)?.why == "Add it to the automation that runs when the room is empty.")
    }

    // MARK: Which fans, and which times (K1, K4 to K6)

    @Test func onlyFansCount() throws {
        let den = try Den()
        #expect(den.read()?.fans.map(\.name) == ["Ceiling Fan", "Tower Fan"])
        // A wall switch shown as a fan is one of them, with its relay (31); shown as a light it isn't.
        let bedroom = try #require(SampleHomeStore().room), side = SampleHomeStore.ceilingFanID, relay = SampleHomeStore.ceilingFanRelayID
        #expect(SuggestionFan.all(in: bedroom, choices: RoomChoices()).isEmpty)
        var choices = RoomChoices()
        (choices.fanChannelIDs, choices.relays) = ([side], [side: relay])
        let shown = SuggestionFan.all(in: bedroom, choices: choices)
        #expect(shown.map(\.id) == [side] && shown.first?.services == [side] && Set(shown.first?.channelIDs ?? []) == [side, relay])
    }

    @Test func twoTimesOfTenMinutesAddingToThirty() {
        func isEnough(_ minutes: Int...) -> Bool { FanUse(recorded: 86_400, times: minutes.map { Self.left(12, for: $0) }).leftOn(before: 960).isEnough }
        #expect(isEnough(10, 20) && isEnough(15, 15) && isEnough(10, 10, 10))
        #expect(!isEnough(9, 60) && !isEnough(60) && !isEnough(10, 19) && !isEnough(9, 9, 9, 9))
        let mixed = FanUse(recorded: 86_400, times: [Self.left(12, for: 10), Self.left(13, for: 9), Self.left(14, for: 40)]).leftOn(before: 960)
        #expect(mixed.starts.count == 2 && mixed.seconds == 50 * 60 && mixed.shorter == [13 * 60 - 360])
        // One second short of a full day recorded.
        #expect(Self.use(recorded: 86_400).isLongEnough && !Self.use(recorded: 86_399).isLongEnough)
    }

    @Test func nightNeverCounts() {
        func starts(_ times: FanUse.Time...) -> [Int] { FanUse(recorded: 86_400, times: times).leftOn(before: 960).starts }
        // 6 AM is day, 5:59 isn't; 9:59 PM is, 10 PM isn't; nor is midnight.
        #expect(starts(Self.left(6), Self.left(5, 59)) == [0])
        #expect(starts(Self.left(21, 50), Self.left(22), Self.left(0), Self.left(23, 59)) == [15 * 60 + 50])
        // What runs on into the night only counts until then: 9:50 to 11 PM is 10 minutes, 9:51 is 9.
        #expect(FanUse(recorded: 86_400, times: [Self.left(21, 50, for: 70)]).leftOn(before: 960).seconds == 600)
        #expect(starts(Self.left(21, 51, for: 70)) == [])
        // Cut short by the night, it wasn't a short trip out.
        #expect(FanUse(recorded: 86_400, times: [Self.left(21, 51, for: 70)]).leftOn(before: 960).shorter.isEmpty)
    }

    @Test func theTimesComeFromTheUsage() throws {
        let days = [SuggestionDen.at(4, 0)..<SuggestionDen.at(6, 0)]
        let history = SuggestionDen.history(on: ["fan": [SuggestionDen.at(4, 9)..<SuggestionDen.at(4, 12), SuggestionDen.at(4, 14)..<SuggestionDen.at(4, 15), SuggestionDen.at(5, 9)..<SuggestionDen.at(5, 10, 30)]],
                                            occupied: [SuggestionDen.at(4, 8)..<SuggestionDen.at(4, 11), SuggestionDen.at(5, 8)..<SuggestionDen.at(5, 10)], recorded: days)
        let use = FanUse(try #require(SuggestionDen.use("fan", history, now: SuggestionDen.at(6, 0))))
        // Turned on in the empty room at 2 PM isn't left on. 4 May 2026 is a Monday.
        #expect(use.recorded == 2 * 86_400 && use.times == [Self.left(11, for: 60, day: 2), Self.left(10, for: 30, day: 3)])
    }

    @Test func aTimeAnAutomationTakesCareOfDoesntCount() throws {
        let den = try Den()
        // Room Vacant turns it off from 8:30 AM to 8:10 PM.
        den.found([den.fan: Self.use(Self.left(9), Self.left(14), Self.left(20, 9))])
        #expect(!den.hasPlan() && den.finding()?.isQuiet == true)
        den.found([den.fan: Self.use(Self.left(9), Self.left(20, 10), Self.left(20, 40))])
        #expect(try den.plan().say.first == "The Ceiling Fan was left on 2 times in the last week, 2 h in all.")
        // On one weekday only, the others count.
        den.home.edit(Self.vacant) { $0.draft.conditions.append(.days([3])) }
        den.found([den.fan: Self.use(Self.left(9, day: 3), Self.left(10, day: 4), Self.left(11, day: 5))])
        #expect(den.read().map { $0.fanLook($0.items).left[den.fan]?.starts } == [4 * 60, 5 * 60])
        // One that's off counts for nothing; one this app paused still does (K4).
        den.home.edit(Self.vacant) { $0.draft.conditions = []; $0.isEnabled = false }
        #expect(den.hasPlan())
        var until = AutomationPauses()
        until.triggers[Self.vacant] = .now.addingTimeInterval(3600)
        den.pauses = [until]
        #expect(!den.hasPlan())
    }

    @Test func oneThatCantBeCountedHasNoRowAndSaysWhy() throws {
        for (condition, word) in [(AutomationDraft.Condition.dark(true), "by the sun"), (.anyoneHome(true), "other conditions"), (.setInHome(index: 0, fingerprint: "x"), "other conditions")] {
            let den = try Den { $0[Self.index($0, Self.vacant)].conditions = [condition] }
            den.found([den.fan: Self.use(Self.left(9), Self.left(14)), den.tower: Self.use(Self.left(9), Self.left(14))])
            // The other fan still has its row, without this one in it.
            #expect(try den.plan().lights.map(\.name) == ["Tower Fan"])
            #expect(den.finding()?.why?.contains(word) == true && den.finding()?.isQuiet == false)
        }
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        #expect(den.hasPlan())
        den.home.edit(Self.vacant) { $0.hasStart = false }
        #expect(!den.hasPlan() && den.finding()?.why?.contains("can’t be read") == true)
    }

    // MARK: The row (K7 to K12)

    @Test func theMixedOneKeepsThePurifier() throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20, for: 50), Self.left(21, 10, for: 40), Self.left(20, 40, for: 4))])
        let plan = try den.plan(), new = try #require(plan.new)
        #expect(plan.title == "Turn Off Fans When Empty" && plan.isNew && plan.isReady && plan.isFound && plan.under == nil && plan.group == .empty)
        #expect(new.name == "Living Room - Turn Off Fans When Empty" && new.start == .presence(sensorID: Sample.sensor, detected: false))
        // Room Vacant's 8:30 AM to 8:10 PM, to the end of the last hour missed (K10).
        #expect(plan.hours == Self.hours(Self.time(8, 30), Self.time(22)) && new.conditions == [.between(Self.time(8, 30), Self.time(22))])
        #expect(new.steps == [.init(channelID: den.fan, on: false)])
        // The Tower Fan starts out of it (K9).
        #expect(plan.lights.map(\.name) == ["Ceiling Fan", "Tower Fan"] && plan.lights.map(\.isIncluded) == [true, false])
        #expect(plan.changes.map(\.id) == [Self.vacant] && plan.changes[0].kind == .takeOut(count: 1) && plan.changes[0].isOn)
        #expect(plan.changes[0].draft.steps.map(\.channelID) == [den.lamp, Sample.strip, Sample.glow, Sample.humidifier, Sample.purifier])
        #expect(plan.changes[0].draft.conditions == den.home[Self.vacant]?.draft.conditions)
        // Room Occupied turns it back on, so that isn't said (K8).
        #expect(plan.say == ["The Ceiling Fan was left on 2 times in the last week, 1 h 30 min in all.", "1 shorter trip out of the room would have turned it off too."])
        #expect(plan.subtitle.plain == "Ceiling Fan, 8:30 AM to 10 PM")
        den.home.edit(Self.occupied) { $0.draft.steps.removeAll { $0.channelID == den.fan } }
        #expect(try den.plan().say.contains("Nothing turns it back on when someone returns."))
        // Never one that turns it on (K12).
        #expect(den.rows.allSatisfy { $0.row != .fansOff || $0.new?.steps.allSatisfy { $0.on == false } == true })
    }

    @Test func includingAndLeavingOut() throws {
        let den = try Den { $0[Self.index($0, Self.vacant)].steps.append(.init(channelID: Sample.tower, on: false)) }
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        // The Tower Fan is turned off by the one it takes from, so it starts in (K9).
        #expect(try den.plan().lights.map(\.isIncluded) == [true, true] && den.plan().changes[0].kind == .takeOut(count: 2))
        let one = try den.plan(.fansOff, StandardTweak(lights: [den.tower: false]))
        #expect(one.new?.steps.map(\.channelID) == [den.fan] && one.changes[0].draft.steps.contains { $0.channelID == den.tower })
        let none = try den.plan(.fansOff, StandardTweak(lights: [den.tower: false, den.fan: false]))
        #expect(!none.isReady && !none.addsAsShown && none.changes.isEmpty)
    }

    @Test func theHoursWithNothingToTakeFrom() throws {
        func plan(_ times: FanUse.Time...) throws -> StandardPlan {
            let den = try Den()
            den.takesFromNothing()
            den.found([den.tower: FanUse(recorded: 86_400, times: times)])
            return try den.plan()
        }
        #expect(try plan(Self.left(9, 20), Self.left(14, 5)).hours == Self.hours(Self.time(9), Self.time(15)))
        // The earliest and latest there can be.
        #expect(try plan(Self.left(6), Self.left(21, 45)).hours == Self.hours(Self.time(6), Self.time(22)))
        #expect(try plan(Self.left(17), Self.left(17, 59)).hours == Self.hours(Self.time(17), Self.time(18)))
        #expect(try plan(Self.left(9), Self.left(10)).changes.isEmpty)
    }

    @Test func anOldOneThatRanAtNightStillDoes() throws {
        /// Room Vacant, which turns the Ceiling Fan off, in these hours; the Tower Fan is what's left on.
        func hours(_ old: SuggestionHours?, bedtime: TimeOfDay? = nil) throws -> SuggestionHours? {
            let den = try Den { $0[Self.index($0, Self.vacant)].conditions = old.map { [.between($0.from, $0.to)] } ?? [] }
            if let bedtime { den.tag(byHand: bedtime) }
            den.found([den.tower: Self.use(Self.left(9), Self.left(10))])
            return try den.plan().hours
        }
        let late = Self.hours(Self.time(12), Self.time(23, 30)), over = Self.hours(Self.time(20), Self.time(7)), early = Self.hours(Self.time(5), Self.time(9))
        #expect(try hours(late) == Self.hours(Self.time(9), Self.time(23, 30)))
        // Past 6 AM: the shortest that holds both.
        #expect(try hours(over) == Self.hours(Self.time(20), Self.time(11)))
        #expect(try hours(early) == Self.hours(Self.time(5), Self.time(11)))
        #expect(try hours(nil) == nil)
        // With a bedtime nothing runs from then to 6 AM, whatever ran before (K20).
        let bedtime = Self.time(20, 10)
        #expect(try hours(late, bedtime: bedtime) == Self.hours(Self.time(9), bedtime))
        #expect(try hours(nil, bedtime: bedtime) == Self.hours(Self.time(6), bedtime))
        #expect(try hours(over, bedtime: bedtime) == Self.hours(Self.time(6), bedtime))
        #expect(try hours(early, bedtime: bedtime) == Self.hours(Self.time(6), Self.time(11)))
    }

    @Test func theyEndWhenAnAutomationTurnsAFanOn() throws {
        func hours(_ at: TimeOfDay, _ times: FanUse.Time...) throws -> SuggestionHours? {
            let den = try Den { $0.append(.init(triggerID: "on", name: "Breeze", start: .time(at), steps: [.init(channelID: Sample.tower, on: true, level: 30)])) }
            den.takesFromNothing()
            den.found([den.tower: FanUse(recorded: 86_400, times: times)])
            return den.read()?.plan(.fansOff)?.hours
        }
        #expect(try hours(Self.time(17, 30), Self.left(9), Self.left(17, 10)) == Self.hours(Self.time(9), Self.time(17, 30)))
        #expect(try hours(Self.time(17), Self.left(9), Self.left(16, 10)) == Self.hours(Self.time(9), Self.time(17)))
        // Before 5 PM it says nothing about the evening.
        #expect(try hours(Self.time(16, 59), Self.left(9), Self.left(17, 10)) == Self.hours(Self.time(9), Self.time(18)))
        // On from then on purpose: what's after it isn't left on.
        #expect(try hours(Self.time(17, 30), Self.left(9), Self.left(18)) == nil)
    }

    @Test func lockedPausedHomeMadeAndConditionedOnesAreLeft() throws {
        func plan(_ change: (Den) -> Void) throws -> StandardPlan {
            let den = try Den()
            den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
            change(den)
            return try den.plan()
        }
        let locked = try plan { $0.standard.setLocked(true, Self.vacant, in: $0.roomID) }
        #expect(locked.changes.isEmpty && locked.kept.map(\.id) == [Self.vacant] && locked.kept[0].why.contains("fans"))
        // Its own hours then, since it takes over nothing.
        #expect(locked.hours == Self.hours(Self.time(20), Self.time(22)))
        let paused = try plan { den in
            den.home.edit(Self.vacant) { $0.isEnabled = false }
            var pauses = AutomationPauses()
            pauses.triggers[Self.vacant] = .now.addingTimeInterval(3600)
            den.pauses = [pauses]
        }
        #expect(paused.changes.isEmpty && paused.kept.first?.why.contains("Paused") == true)
        let limited = try plan { $0.home.edit(Self.vacant) { $0.draft.conditions.append(.days([3])) } }
        #expect(limited.changes.isEmpty && limited.kept.first?.why.contains("other conditions") == true)
        // One made in the Home app is converted first (H8), and says so.
        let den = try Den()
        den.home.homeMade = [Self.vacant]
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        #expect(!den.hasPlan() && den.hasPlan(.convert(Self.vacant)))
        #expect(den.finding()?.why?.contains("Room Vacant has to be converted") == true)
    }

    // MARK: Making it (K11, K13, K16)

    @Test func makingItAndUndo() async throws {
        let den = try Den { $0[Self.index($0, Self.vacant)].steps.removeAll { $0.channelID != SampleHomeStore.livingFanID } }
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        let before = den.readings, plan = try den.plan()
        // Nothing left to do: off, never deleted, its actions as they were (K11).
        #expect(plan.changes.map(\.kind) == [.turnOff])
        await den.make(plan)
        #expect(den.result?.state == .done && den.result?.done == "Set up" && den.home[Self.vacant]?.isEnabled == false && den.home[Self.vacant]?.draft.steps.count == 1)
        let made = try #require(den.made)
        #expect(made.isEnabled && den.standard.choices(in: den.roomID).standard[made.id] == .fansOff)
        // Shown by its short name with its hours, and never a second one (K13).
        let listed = try #require(den.home.room?.automations.first { $0.id == made.id })
        #expect(StandardKind.shownName(listed, in: Sample.roomName, known: [:]) == "Turn Off Fans")
        #expect(try StandardKind.shownHours(listed, in: Sample.roomName, known: [:], AutomationVocabulary(room: #require(den.home.room)))?.plain == "8:30 AM to 10 PM")
        #expect(!den.hasPlan() && den.foundRows.isEmpty)
        #expect(den.read().flatMap { room in room.items.first { $0.id == Self.vacant }.flatMap { room.replacement(for: $0, room.items) } } == .fansOff)
        await den.undo()
        #expect(den.result?.state == .undone && den.readings == before && den.home.removals == 1 && den.hasPlan())
    }

    @Test func refusedPartwayEverythingGoesBack() async throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        let before = den.readings
        (den.home.refuses, den.home.refusesOn) = ("change its actions", 2)
        await den.make(try den.plan())
        #expect(den.result?.state == .unchanged && den.readings == before && den.made == nil && den.hasPlan())
        (den.home.refuses, den.home.refusesOn) = (nil, nil)
        // Changed by someone else since it was shown: nothing is written (G24).
        let shown = try den.plan(), saves = den.home.saves.count
        den.home.edit(Self.vacant) { $0.draft.conditions = [.between(Self.time(9), Self.time(20, 10))] }
        await den.make(shown)
        #expect(den.home.saves.count == saves && den.result?.state == .unchanged)
        // Nor for anyone but Setup.
        await den.make(try den.plan(), role: .everyday)
        #expect(den.home.saves.count == saves)
    }

    @Test func aFanLeftOutIsntAskedAboutRightAway() async throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21)), den.tower: Self.use(Self.left(9), Self.left(10))])
        await den.make(try den.plan(.fansOff, StandardTweak(lights: [den.tower: false])))
        #expect(den.result?.state == .done)
        let id = try #require(den.made?.id)
        #expect(!den.hasPlan(.add(id)) && den.read()?.dismissedRows().contains { $0.row == .add(id) } == true)
        await den.undo()
        #expect(try den.plan().lights.map(\.isIncluded) == [true, true])
    }

    @Test func dismissedAndBroughtBack() throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        den.standard.dismiss(try den.plan())
        #expect(!den.hasPlan() && den.finding()?.why?.contains("dismissed") == true)
        let row = try #require(den.read()?.dismissedRows().first { $0.row == .fansOff })
        den.standard.bringBack(row)
        #expect(den.hasPlan())
        // A later run that no longer finds it takes it away (K16).
        den.found([den.fan: Self.use(Self.left(20, 20))])
        #expect(!den.hasPlan())
        // One without usage this time keeps what was found.
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        den.found([den.tower: Self.use()])
        #expect(den.hasPlan())
    }

    // MARK: Once there is one (K13 to K15)

    @Test func foundByNameOnTheOtherDevice() throws {
        let den = try Den()
        den.hasFansOff(Self.hours(Self.time(8, 30), Self.time(22)))
        den.found([den.fan: Self.use(Self.left(9), Self.left(14))])
        #expect(den.standard.choices(in: den.roomID).standard.isEmpty && !den.hasPlan() && den.read()?.items.first { $0.id == "fans" }?.kind == .fansOff)
        // Stopped, there's still no second one (K13), and it says why.
        den.home.edit("fans") { $0.isEnabled = false }
        #expect(den.foundRows.isEmpty && den.finding()?.why?.contains("off or paused") == true)
        // Lights never go into it, and it's theirs to leave alone.
        let home = try #require(den.home.homeAutomations()), room = try #require(den.home.room)
        #expect(home.locking(in: room, StandardRoomChoices()).automations.first { $0.id == "fans" }?.isLocked == true)
    }

    @Test func addingAFanThenLongerHours() async throws {
        let den = try Den()
        den.hasFansOff(Self.hours(Self.time(8, 30), Self.time(20, 10)))
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21)), den.tower: Self.use(Self.left(9), Self.left(14))])
        // One of the two at a time: the fan first (K14).
        let add = try den.plan(.add("fans"))
        #expect(add.title == "Add Tower Fan" && add.isFound && add.say.first?.contains("left on 2 times") == true && !den.hasPlan(.fansLonger("fans")))
        await den.make(add)
        #expect(den.home["fans"]?.draft.steps.map(\.channelID) == [den.fan, den.tower])
        let longer = try den.plan(.fansLonger("fans"))
        #expect(longer.hours == Self.hours(Self.time(8, 30), Self.time(22)) && longer.changes.map(\.kind) == [.hours] && longer.isReady && longer.under == "fans")
        await den.add(longer)
        #expect(den.result?.state == .done && den.result?.done == "Hours changed")
        #expect(den.home["fans"]?.draft.conditions == [.between(Self.time(8, 30), Self.time(22))] && den.home["fans"]?.draft.steps.count == 2)
        #expect(den.foundRows.isEmpty)
        await den.undo()
        #expect(den.home["fans"]?.draft.conditions == [.between(Self.time(8, 30), Self.time(20, 10))])
        den.standard.dismiss(try den.plan(.fansLonger("fans")))
        #expect(!den.hasPlan(.fansLonger("fans")))
        let row = try #require(den.read()?.dismissedRows().first { $0.row == .fansLonger("fans") })
        den.standard.bringBack(row)
        #expect(den.hasPlan(.fansLonger("fans")))
        // Locked, it's left alone.
        den.standard.setLocked(true, "fans", in: den.roomID)
        #expect(den.foundRows.isEmpty && den.finding()?.why?.contains("locked") == true)
    }

    @Test func whatElseHasToHoldStaysWithNewHours() async throws {
        let den = try Den()
        den.hasFansOff(Self.hours(Self.time(8, 30), Self.time(20, 10)), [.days([2, 3, 4])])
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        await den.make(try den.plan(.fansLonger("fans")))
        #expect(den.result?.state == .done && Set(den.home["fans"]?.draft.conditions.map { "\($0)" } ?? []).count == 2)
        #expect(den.home["fans"]?.draft.conditions.contains(.days([2, 3, 4])) == true)
    }

    @Test func aNewFanGoesToTurnOffFans() throws {
        func known(_ den: Den) {
            let devices = den.home.room.map(StandardRoom.deviceIDs) ?? []
            den.standard.change(den.roomID) { choices in
                (choices.known, choices.knownSince) = (devices.filter { !$0.hasPrefix(Sample.tower) }, .distantPast)
            }
        }
        // Without one it goes where it does today, with the purifier.
        let den = try Den()
        known(den)
        #expect(try den.plan(.add(Self.vacant)).lights.map(\.name) == ["Tower Fan"])
        // New and left on: one row, not two (K15), dismissed or not.
        den.found([den.tower: Self.use(Self.left(9), Self.left(14))])
        #expect(den.rows.filter { $0.group == .empty && $0.lights.contains { $0.id == den.tower } }.map(\.row) == [.fansOff])
        den.standard.dismiss(try den.plan())
        #expect(!den.hasPlan(.add(Self.vacant)))
        // With one, that's where it goes, left on or only new.
        let other = try Den()
        other.hasFansOff(Self.hours(Self.time(8), Self.time(21)))
        known(other)
        #expect(try !other.hasPlan(.add(Self.vacant)) && !other.plan(.add("fans")).isFound)
        other.found([other.tower: Self.use(Self.left(9), Self.left(14))])
        #expect(try other.plan(.add("fans")).lights.map(\.name) == ["Tower Fan"] && other.plan(.add("fans")).isFound)
        #expect(other.rows.filter { $0.group == .empty && $0.lights.contains { $0.id == other.tower } }.count == 1)
    }

    // MARK: Bedtime (K18 to K22)

    @Test func theBedtimeIsItsAutomationsTime() throws {
        let den = try Den()
        #expect(den.read()?.night == .usual)
        den.bedtimes = nil
        #expect(den.read()?.night == .unknown)
        den.bedtimes = UsageBedtimes()
        den.tag()
        #expect(den.read()?.night == .unset(scene: "Lights Out"))
        den.runs("a", .time(Self.time(20, 10)))
        #expect(den.read()?.night == .bedtime(.init(time: Self.time(20, 10), source: .automation("Night a"))))
        // The earliest from 5 PM on, whatever days it's for: 12:30 AM is after 8:10 PM, and 4:59 PM is no bedtime.
        den.runs("b", .time(Self.time(0, 30)))
        den.runs("c", .time(Self.time(16, 59)))
        den.runs("d", .time(Self.time(6)))
        #expect(den.read()?.night.bedtime?.time == Self.time(20, 10))
        den.runs("e", .time(Self.time(19, 30)), days: [1, 7])
        #expect(den.read()?.night.bedtime?.time == Self.time(19, 30))
        den.runs("f", .sun(.sunset, offsetMinutes: 0), .time(Self.time(17)))
        #expect(den.read()?.night.bedtime?.time == Self.time(17))
        // Moved, the bedtime moves with it; off, it's no bedtime; paused by this app, it still is.
        den.others = den.others.filter { $0.id == "a" }
        den.others[0].draft.start = .time(Self.time(21))
        #expect(den.read()?.night.bedtime?.time == Self.time(21))
        den.others[0].isEnabled = false
        #expect(den.read()?.night == .unset(scene: "Lights Out"))
        (den.others[0].isEnabled, den.others[0].limits) = (true, [HomeAutomations.once])
        #expect(den.read()?.night == .unset(scene: "Lights Out"))
        (den.others[0].isEnabled, den.others[0].limits) = (false, [])
        var pauses = AutomationPauses()
        pauses.triggers["a"] = .now.addingTimeInterval(3600)
        den.pauses = [pauses]
        #expect(den.read()?.night.bedtime?.time == Self.time(21))
    }

    @Test func oneAtSunsetHasNoTime() throws {
        for start in [AutomationDraft.Start.sun(.sunset, offsetMinutes: 0), .unknown("The Lamp turns off"), .presence(sensorID: Sample.sensor, detected: false)] {
            let den = try Den()
            den.tag()
            den.runs("a", start)
            #expect(den.read()?.night == .unset(scene: "Lights Out"))
            den.tag(byHand: Self.time(20, 30))
            #expect(den.read()?.night == .bedtime(.init(time: Self.time(20, 30), source: .byHand)))
        }
    }

    @Test func oneThatCertainlyHoldsTheSameActionsCounts() throws {
        func night(_ change: (Den, inout HomeAutomations.Automation) -> Void) throws -> RoomNight? {
            let den = try Den()
            den.tag()
            var copy = SuggestionDen.automation(.init(triggerID: "copy", name: "At Night", start: .time(Self.time(20, 10)), steps: den.scenes[0].steps.reversed()))
            change(den, &copy)
            den.others = [copy]
            return den.read()?.night
        }
        let isBedtime = RoomNight.bedtime(.init(time: Self.time(20, 10), source: .automation("At Night"))), none = RoomNight.unset(scene: "Lights Out")
        #expect(try night { _, _ in } == isBedtime)
        #expect(try night { _, copy in copy.draft.steps[0].level = 31 } == none)
        #expect(try night { _, copy in copy.draft.steps.removeLast() } == none)
        #expect(try night { _, copy in copy.hasUnread = true } == none)
        #expect(try night { den, _ in den.scenes[0].hasUnread = true } == none)
        #expect(try night { _, copy in copy.draft.turnOffAfterMinutes = 5 } == none)
        #expect(try night { _, copy in copy.alsoSets = [.init(serviceID: "t", text: "Thermostat: 19")] } == none)
        // Two scenes with nothing in them aren't the same scene.
        #expect(try night { den, copy in (den.scenes[0].steps, copy.draft.steps) = ([], []) } == none)
        // It names the scene, whatever can be read of it.
        #expect(try night { _, copy in (copy.draft.sceneName, copy.draft.steps, copy.hasUnread) = ("Lights Out", [], true) } == isBedtime)
    }

    @Test func anAutomationsTimeGoesBeforeOneSetByHand() throws {
        let den = try Den()
        den.tag(byHand: Self.time(21))
        #expect(den.read()?.night.bedtime?.text.plain == "Bedtime 9 PM, set by hand")
        den.runs("a", .time(Self.time(20, 10)))
        #expect(den.read()?.night.bedtime?.text.plain == "Bedtime 8:10 PM, from its automation")
        // Only from 5 PM to 5:59 AM.
        for (time, isPossible) in [(Self.time(16, 59), false), (Self.time(17), true), (Self.time(0), true), (Self.time(5, 59), true), (Self.time(6), false)] {
            #expect(RoomBedtime.isPossible(time.minutes) == isPossible)
        }
        // The tagged scene was renamed or deleted.
        den.home.room?.scenes = []
        #expect(den.read()?.night == .unset(scene: nil))
    }

    @Test func nightStartsAtBedtime() throws {
        let den = try Den()
        den.takesFromNothing()
        den.tag()
        den.runs("a", .time(Self.time(20, 10)))
        // After bedtime it never counts, and up to it only what's before (K20).
        den.found([den.tower: Self.use(Self.left(20, 10), Self.left(21), Self.left(20, 1))])
        #expect(!den.hasPlan())
        den.found([den.tower: Self.use(Self.left(19), Self.left(20, 0), Self.left(21))])
        let plan = try den.plan()
        #expect(plan.hours == Self.hours(Self.time(19), Self.time(20, 10)))
        #expect(plan.say.map(\.plain).contains("Ends at 8:10 PM, the bedtime from its automation.") && plan.say[0].contains("2 times in the last week, 1 h 10 min"))
        // Later than 10 PM, or past midnight, it's the bedtime that counts too.
        den.others[0].draft.start = .time(Self.time(0, 30))
        den.found([den.tower: Self.use(Self.left(22, 30), Self.left(0), Self.left(1))])
        #expect(try den.plan().hours == Self.hours(Self.time(22), Self.time(0, 30)))
    }

    @Test func noBedtimeNoRow() throws {
        let den = try Den()
        den.found([den.tower: Self.use(Self.left(9), Self.left(14))])
        #expect(den.hasPlan())
        den.tag()
        #expect(!den.hasPlan() && den.finding(den.tower)?.why?.contains("Lights Out has no bedtime yet") == true)
        den.hasFansOff(Self.hours(Self.time(8), Self.time(21)))
        #expect(den.foundRows.isEmpty)
        den.tag(byHand: Self.time(20))
        #expect(den.hasPlan(.fansBedtime("fans")))
    }

    /// K20: whoever changes the hours, on every row, one that could run after bedtime can't be made.
    @Test func noHoursPastBedtimeCanBeMade() async throws {
        for bedtime in [Self.time(17), Self.time(20, 10), Self.time(23, 59), Self.time(0), Self.time(5, 59)] {
            let den = try Den()
            den.tag(byHand: bedtime)
            den.found([den.tower: Self.use(Self.left(9), Self.left(14)), den.fan: Self.use(Self.left(6), Self.left(7))])
            let before = Self.time((bedtime.minutes + 1439) % 1440 / 60, (bedtime.minutes + 1439) % 60), after = Self.time((bedtime.minutes + 1) % 1440 / 60, (bedtime.minutes + 1) % 60)
            let tries = [(Self.hours(Self.time(6), bedtime), true), (Self.hours(Self.time(9), before), true), (Self.hours(Self.time(9), after), false),
                         (Self.hours(Self.time(5, 59), Self.time(12)), false), (Self.hours(bedtime, Self.time(12)), false), (Self.hours(Self.time(9), Self.time(9)), false)]
            for (hours, isReady) in tries {
                let plan = try den.plan(.fansOff, StandardTweak(hours: hours))
                #expect(plan.isReady == isReady && plan.addsAsShown == isReady, "\(bedtime.fixed): \(hours.from.fixed) to \(hours.to.fixed)")
                if !isReady { #expect((plan.problem != nil) == hours.isValid) }
            }
            // Its button and its Add write nothing; Add opens it to say why (A3).
            let bad = try den.plan(.fansOff, StandardTweak(hours: Self.hours(Self.time(9), after)))
            await den.make(bad)
            await den.add(bad)
            #expect(den.home.saves.isEmpty && den.standard.opened[den.roomID] == .fansOff)
            #expect(den.rows.filter { [.fansOff].contains($0.row) }.allSatisfy { plan in FanDay.minutes(plan.hours).allSatisfy { $0 < FanDay.since(bedtime) } })
        }
    }

    @Test func aBedtimeMovedWhileTheRowIsShownWritesNothing() async throws {
        let den = try Den()
        den.takesFromNothing()
        den.tag()
        den.runs("a", .time(Self.time(21)))
        den.found([den.tower: Self.use(Self.left(9), Self.left(20, 30))])
        let shown = try den.plan()
        #expect(shown.hours == Self.hours(Self.time(9), Self.time(21)))
        den.others[0].draft.start = .time(Self.time(20, 45))
        await den.make(shown)
        #expect(den.home.saves.isEmpty && den.result?.state == .unchanged)
    }

    @Test func aBedtimeMovedEarlierGivesOneRowToEndThere() async throws {
        let den = try Den()
        den.tag()
        den.runs("a", .time(Self.time(21)))
        den.hasFansOff(Self.hours(Self.time(8), Self.time(21)))
        #expect(den.foundRows.isEmpty)
        den.others[0].draft.start = .time(Self.time(20, 10))
        // Before anything goes into it (K22 before K14).
        den.found([den.tower: Self.use(Self.left(9), Self.left(14)), den.fan: Self.use(Self.left(6), Self.left(7))])
        #expect(den.rows.filter(\.isFound).map(\.row) == [.fansBedtime("fans")])
        let row = try den.plan(.fansBedtime("fans"))
        #expect(row.hours == Self.hours(Self.time(8), Self.time(20, 10)) && row.say.last?.plain == "Ends at 8:10 PM, the bedtime from its automation.")
        #expect(try !den.plan(.fansBedtime("fans"), StandardTweak(hours: Self.hours(Self.time(8), Self.time(20, 11)))).isReady)
        #expect(den.home.saves.isEmpty)
        // Dismissed for this bedtime; another one asks again, and nothing goes into it meanwhile.
        den.standard.dismiss(row)
        #expect(den.foundRows.isEmpty)
        den.others[0].draft.start = .time(Self.time(20))
        await den.make(try den.plan(.fansBedtime("fans")))
        #expect(den.home["fans"]?.draft.conditions == [.between(Self.time(8), Self.time(20))])
        #expect(den.rows.filter(\.isFound).map(\.row) == [.add("fans")])
    }

    @Test func endingAtBedtimeFromAnyHours() throws {
        func hours(_ now: SuggestionHours?) throws -> SuggestionHours? {
            let den = try Den()
            den.tag(byHand: Self.time(20, 10))
            den.hasFansOff(now)
            return den.read()?.plan(.fansBedtime("fans"))?.hours
        }
        #expect(try hours(nil) == Self.hours(Self.time(6), Self.time(20, 10)))
        #expect(try hours(Self.hours(Self.time(5), Self.time(19))) == Self.hours(Self.time(6), Self.time(19)))
        // All of it after bedtime: the day is all that's left.
        #expect(try hours(Self.hours(Self.time(21), Self.time(23))) == Self.hours(Self.time(6), Self.time(20, 10)))
        #expect(try hours(Self.hours(Self.time(6), Self.time(20, 10))) == nil)
        // Longer hours never go past it either (K14).
        let den = try Den()
        den.tag(byHand: Self.time(20, 10))
        den.hasFansOff(Self.hours(Self.time(9), Self.time(19)))
        den.found([den.fan: Self.use(Self.left(19, 30, for: 30), Self.left(20, for: 60))])
        #expect(den.read()?.plan(.fansLonger("fans"))?.hours == Self.hours(Self.time(9), Self.time(20, 10)))
        #expect(try !den.plan(.fansLonger("fans"), StandardTweak(hours: Self.hours(Self.time(9), Self.time(20, 11)))).isReady)
    }

    // MARK: Never more of the night, and no longer than an evening automation (K10, K14)

    @Test func itNeverRunsInMoreOfTheNight() throws {
        func hours(_ old: SuggestionHours, _ times: FanUse.Time...) throws -> (SuggestionHours?, SuggestionHours?) {
            let new = try Den { $0[Self.index($0, Self.vacant)].conditions = [.between(old.from, old.to)] }, longer = try Den()
            new.found([new.tower: FanUse(recorded: 86_400, times: times)])
            longer.hasFansOff(old)
            longer.found([longer.fan: FanUse(recorded: 86_400, times: times)])
            return (try new.plan().hours, longer.read()?.plan(.fansLonger("fans"))?.hours)
        }
        let early = try hours(Self.hours(Self.time(5), Self.time(9)), Self.left(19), Self.left(20, 20))
        #expect(early.0 == Self.hours(Self.time(6), Self.time(21)) && early.1 == early.0)
        let night = try hours(Self.hours(Self.time(1), Self.time(5)), Self.left(14), Self.left(15))
        #expect(night.0 == Self.hours(Self.time(14), Self.time(16)) && night.1 == night.0)
    }

    /// Whatever ran before and whatever was missed: no minute of the night is new, and with a bedtime
    /// none at all runs after it. For the new automation, from one or two old ones, and for longer hours.
    @Test func noNightMinuteIsEverNew() throws {
        var random = Seeded(state: 76), rows = 0, longer = 0
        func clock() -> TimeOfDay { Self.time(Int.random(in: 0..<24, using: &random), [0, 0, 10, 30, 59].randomElement(using: &random)!) }
        func old() -> SuggestionHours? {
            if Int.random(in: 0..<12, using: &random) == 0 { return nil }
            let from = clock()
            var to = clock()
            while to == from { to = clock() }
            return Self.hours(from, to)
        }
        func conditions(_ hours: SuggestionHours?) -> [AutomationDraft.Condition] { hours.map { [.between($0.from, $0.to)] } ?? [] }
        for round in 0..<2400 {
            let bedtime = [nil, nil, nil, Self.time(20, 10), Self.time(23, 30), Self.time(0, 30)][round % 6], isLonger = round % 4 == 3
            let first = old(), second = round % 4 == 2 ? old() : first
            let den = try Den { drafts in
                drafts[Self.index(drafts, Self.vacant)].conditions = conditions(first)
                if round % 4 == 2 {
                    drafts.append(.init(triggerID: "second", name: "Second", start: .presence(sensorID: Sample.sensor, detected: false), conditions: conditions(second),
                                        steps: [.init(channelID: SampleHomeStore.livingFanID, on: false)]))
                }
            }
            if isLonger { den.hasFansOff(first) }
            if let bedtime { den.tag(byHand: bedtime) }
            let times = (0..<Int.random(in: 2...4, using: &random)).map { _ in Self.left(Int.random(in: 6..<22, using: &random), [0, 20, 45].randomElement(using: &random)!) }
            den.found([isLonger ? den.fan : den.tower: FanUse(recorded: 86_400, times: times)])
            for plan in den.rows where plan.isFound && plan.row != .fansBedtime("fans") {
                let new = FanDay.minutes(plan.hours)
                if let bedtime {
                    #expect(new.allSatisfy { $0 < FanDay.since(bedtime) }, "round \(round)")
                } else {
                    // Only what it takes from counts: the other is left as it is.
                    let from = isLonger ? [first] : [first, second].enumerated().filter { index, _ in plan.changes.contains { $0.id == [Self.vacant, "second"][index] } }.map(\.element)
                    let ran = from.reduce(into: Set<Int>()) { $0.formUnion(FanDay.minutes($1)) }
                    #expect(new.filter { $0 >= 960 }.allSatisfy(ran.contains), "round \(round): \(String(describing: first)) \(String(describing: second)) to \(String(describing: plan.hours))")
                }
                if plan.row == .fansOff { rows += 1 } else { longer += 1 }
            }
        }
        #expect(rows > 200 && longer > 50, "\(rows) rows, \(longer) longer")
        print("noNightMinuteIsEverNew: \(rows) rows, \(longer) longer")
    }

    /// Turn Off Fans for both fans, and an automation that turns the Tower Fan on at 8 PM.
    private func both(_ hours: SuggestionHours, on time: TimeOfDay = TimeOfDay(hour: 20, minute: 0)) throws -> Den {
        let den = try Den { $0.append(.init(triggerID: "on", name: "Breeze", start: .time(time), steps: [.init(channelID: Sample.tower, on: true, level: 30)])) }
        den.hasFansOff(hours)
        den.home.edit("fans") { $0.draft.steps.append(.init(channelID: Sample.tower, on: false)) }
        return den
    }

    @Test func longerHoursEndWhenAnyOfItsFansIsTurnedOn() throws {
        let den = try both(Self.hours(Self.time(8, 30), Self.time(19, 30)))
        // It's the Ceiling Fan that was left on; the Tower Fan comes on at 8 PM.
        den.found([den.fan: Self.use(Self.left(19, 40), Self.left(20, 20))])
        #expect(den.read()?.plan(.fansLonger("fans"))?.hours == Self.hours(Self.time(8, 30), Self.time(20)))
        // Only left on after it: there's nothing to gain, so no row.
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        #expect(den.foundRows.isEmpty && den.finding()?.why?.contains("Breeze turns") == true)
    }

    @Test func whileAnotherFanComesFirstThatIsntTheReason() throws {
        let den = try Den { $0.append(.init(triggerID: "on", name: "Breeze", start: .time(Self.time(20)), steps: [.init(channelID: SampleHomeStore.livingFanID, on: true, level: 30)])) }
        den.hasFansOff(Self.hours(Self.time(8, 30), Self.time(19, 30)))
        den.found([den.fan: Self.use(Self.left(19, 35), Self.left(19, 40)), den.tower: Self.use(Self.left(9), Self.left(14))])
        #expect(den.foundRows.map(\.row) == [.add("fans")] && den.finding()?.why?.contains("another one comes first") == true)
    }

    @Test func aFanTurnedOnWithinItsHoursIsntOffered() throws {
        func den(until end: TimeOfDay) throws -> Den {
            let den = try Den { $0.append(.init(triggerID: "on", name: "Breeze", start: .time(Self.time(20)), steps: [.init(channelID: Sample.tower, on: true, level: 30)])) }
            den.hasFansOff(Self.hours(Self.time(8, 30), end))
            den.found([den.tower: Self.use(Self.left(9), Self.left(14))])
            return den
        }
        let late = try den(until: Self.time(22)), early = try den(until: Self.time(20))
        #expect(late.foundRows.isEmpty && late.finding(late.tower)?.why?.contains("Breeze turns it on") == true)
        #expect(early.hasPlan(.add("fans")))
        // Nor as a new fan.
        let devices = late.home.room.map(StandardRoom.deviceIDs) ?? []
        late.standard.change(late.roomID) { ($0.known, $0.knownSince) = (devices.filter { !$0.hasPrefix(Sample.tower) }, .distantPast) }
        #expect(!late.hasPlan(.add("fans")))
    }

    @Test func onDaysItDoesntRunItSaysSo() throws {
        let den = try Den()
        den.hasFansOff(Self.hours(Self.time(8), Self.time(21)), [.days([2])])
        den.found([den.fan: Self.use(Self.left(9, day: 3), Self.left(14, day: 4))])
        #expect(den.foundRows.isEmpty && den.finding()?.why == "It was left on only on days Turn Off Fans doesn’t run.")
    }

    // MARK: The same actions (K18)

    /// HomeKit's writes read as an automation's and as a scene's: a purifier's speed on its own is on
    /// at that speed, and Manual where it has a mode, only in the automation.
    @Test func aPurifiersSpeedReadsTheSameInTheScene() throws {
        func night(_ mine: [TriggerPlan.Write], _ theirs: [TriggerPlan.Write], modes: Set<String> = [Sample.purifier]) throws -> RoomNight? {
            let den = try Den()
            den.tag()
            func steps(_ writes: [TriggerPlan.Write], _ purifiers: Set<String>, _ modes: Set<String>) -> [AutomationDraft.Step] {
                AutomationMapping.draft(from: TriggerPlan(name: "", writes: writes), triggerID: nil, purifiers: purifiers, purifierModes: modes).steps
            }
            den.scenes[0].steps = steps(theirs, [], [])
            den.others = [SuggestionDen.automation(.init(triggerID: "copy", name: "At Night", start: .time(Self.time(20, 10)), steps: steps(mine, [Sample.purifier], modes)))]
            return den.read()?.night
        }
        let isBedtime = RoomNight.bedtime(.init(time: Self.time(20, 10), source: .automation("At Night"))), none = RoomNight.unset(scene: "Lights Out")
        func speed(_ value: Int, of id: String = Sample.purifier) -> TriggerPlan.Write { .init(channelID: id, field: .level, value: value) }
        let lampOff = TriggerPlan.Write(channelID: SampleHomeStore.livingFanID, field: .power, value: 0), on = TriggerPlan.Write(channelID: Sample.purifier, field: .power, value: 1)
        #expect(try night([speed(50), lampOff], [lampOff, speed(50)]) == isBedtime)
        #expect(try night([speed(50)], [speed(50)], modes: []) == isBedtime)
        #expect(try night([on, speed(50)], [on, speed(50)]) == isBedtime)
        #expect(try night([on], [on]) == isBedtime)
        // Another speed, off, or Auto isn't the same.
        #expect(try night([speed(50)], [speed(40)]) == none)
        #expect(try night([speed(50)], [speed(50), .init(channelID: Sample.purifier, field: .power, value: 0)]) == none)
        #expect(try night([speed(50)], [speed(50), .init(channelID: Sample.purifier, field: .mode, value: PurifierMode.auto.rawValue)]) == none)
        // Only a purifier's speed says it's on.
        #expect(try night([.init(channelID: Sample.strip, field: .power, value: 1), speed(50, of: Sample.strip)], [speed(50, of: Sample.strip)]) == none)
    }

    @Test func alarmsAndOpenDoorsAreNeverCertainlyTheSame() throws {
        func night(_ securing: HomeAutomations.Securing) throws -> RoomNight? {
            let den = try Den()
            den.tag()
            den.scenes[0].securing = [securing]
            var copy = SuggestionDen.automation(.init(triggerID: "copy", name: "At Night", start: .time(Self.time(20, 10)), steps: den.scenes[0].steps))
            copy.securing = [securing]
            den.others = [copy]
            return den.read()?.night
        }
        let none = RoomNight.unset(scene: "Lights Out")
        // Armed at home or away, and half open or all the way, read alike.
        #expect(try night(.init(name: "Alarm", kind: .alarm, isSecured: true)) == none && night(.init(name: "Alarm", kind: .alarm, isSecured: false)) == none)
        #expect(try night(.init(name: "Patio Door", kind: .door, isSecured: false)) == none)
        #expect(try night(.init(name: "Patio Door", kind: .door, isSecured: true)) != none && night(.init(name: "Hall Lock", kind: .lock, isSecured: true)) != none)
    }

    // MARK: Whether the bedtimes are known (K18)

    /// A record a later version wrote can't be read here, which isn't the same as no tagged scene.
    @Test func tagsThatCantBeReadArentNoTags() async throws {
        let container = HomeData.container(inMemory: true), library = UsageLibrary(container: container)
        let store = try #require(await library.openStore())
        var newer = UsageBedtimes()
        newer.version = 2
        try await store.received([.init(name: UsageStore.bedtimesName, payload: UsagePayload.encode(newer), systemFields: Data([1]))], deleted: [])
        library.startReading()
        for _ in 0..<200 where library.status != .notSetUp { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(library.status == .notSetUp && library.knownBedtimes == nil)
    }

    /// Without iCloud there's nothing to wait for: no tagged scenes, and the fans go by 10 PM.
    @Test func withoutICloudTheresAnAnswer() async throws {
        let library = UsageLibrary(container: HomeData.container(inMemory: true))
        #expect(library.knownBedtimes == nil)
        library.startReading()
        for _ in 0..<200 where library.knownBedtimes == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(library.status == .notSetUp && library.knownBedtimes == UsageBedtimes())
    }

    @Test func theBedtimesAreKnownOnceICloudAnswered() async throws {
        typealias Stored = UsageStore.StoredBedtimes
        let waiting: [UsageSyncStatus] = [.waiting, .failed, .storageFull], over: [UsageSyncStatus] = [.notSetUp, .noAccount, .deletedByUser]
        #expect(waiting.allSatisfy { !Stored.none(hasAsked: false).isKnown($0) && Stored.none(hasAsked: true).isKnown($0) && Stored.tags(UsageBedtimes()).isKnown($0) })
        #expect(over.allSatisfy { Stored.none(hasAsked: false).isKnown($0) && !Stored.unreadable.isKnown($0) })
        // It's kept, so opening the app without a connection doesn't take the rows away.
        let container = HomeData.container(inMemory: true), store = await Task.detached { UsageStore(modelContainer: container) }.value
        #expect(await store.storedBedtimes() == .none(hasAsked: false))
        try await store.askedForShared()
        #expect(await store.storedBedtimes() == .none(hasAsked: true))
        _ = try await store.setBedtime(Self.scene, in: Self.den, now: Date(timeIntervalSince1970: 100))
        #expect(await store.storedBedtimes() == .tags(store.bedtimes()))
        // Another account may have some.
        let pad = UsageSync(store: store, role: .reader) { _, _ in }
        try await pad.happened(.switchedAccounts)
        #expect(await store.storedBedtimes() == .none(hasAsked: false))
    }

    // MARK: Those about fans, for Home Usage and Suggest Changes (K16, K17)

    @Test func onlyRowsAboutFansAreFound() throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        den.standard.setRows(den.rows, in: den.roomID)
        #expect(den.standard.waiting(in: den.roomID, role: .setup).map(\.row) == [.fansOff])
        #expect(den.standard.count(in: den.roomID, role: .setup) == den.rows.count)
        // A later run found nothing that matters, and nothing stays.
        den.found([den.fan: Self.use(Self.left(20, 20))])
        den.standard.setRows(den.rows, in: den.roomID)
        #expect(den.standard.waiting(role: .setup).isEmpty)
    }

    // MARK: Turn Off Lights as it was

    /// The lights' plans, word for word those of the code before fans (`LightsBeforeFans`), with a
    /// fan left on or not, a bedtime or not, and automations of many kinds.
    @Test func theLightsPlansAreWhatTheyWere() throws {
        var random = Seeded(state: 20_261_225), made = 0
        for round in 0..<400 {
            let den = try Den { drafts in
                guard round > 0 else { return }
                let lights = [SampleHomeStore.livingFanID, Sample.strip, Sample.glow, Sample.purifier, Sample.tower, Sample.humidifier] + drafts[2].steps.prefix(1).map(\.channelID)
                drafts = (0..<Int.random(in: 1...6, using: &random)).map { n in
                    let start: AutomationDraft.Start = switch Int.random(in: 0..<8, using: &random) {
                    case 0..<4: .presence(sensorID: Sample.sensor, detected: false)
                    case 4, 5: .presence(sensorID: Sample.sensor, detected: true)
                    case 6: .time(Self.time(Int.random(in: 0..<24, using: &random), 10))
                    default: .unknown("Something")
                    }
                    var conditions: [AutomationDraft.Condition] = []
                    if Bool.random(using: &random) {
                        let from = Int.random(in: 0..<24, using: &random)
                        conditions.append(.between(Self.time(from), Self.time((from + Int.random(in: 1..<24, using: &random)) % 24)))
                    }
                    if Int.random(in: 0..<6, using: &random) == 0 { conditions.append([.dark(true), .days([2]), .anyoneHome(true)].randomElement(using: &random)!) }
                    let steps = lights.filter { _ in Bool.random(using: &random) }.map { AutomationDraft.Step(channelID: $0, on: Bool.random(using: &random), level: nil) }
                    return AutomationDraft(triggerID: "r\(n)", name: "Routine \(n)", start: start, conditions: conditions, steps: steps)
                }
            }
            if round % 3 == 0 { den.found([den.fan: Self.use(Self.left(9), Self.left(20, 30)), den.tower: Self.use(Self.left(6), Self.left(21))]) }
            if round % 5 == 0 { den.tag(byHand: Self.time(19)) }
            if round % 7 == 0 { den.hasFansOff(Self.hours(Self.time(8), Self.time(21))) }
            for id in ["r0", "r1"] where Bool.random(using: &random) { den.standard.setLocked(Bool.random(using: &random), id, in: den.roomID) }
            var bare = try #require(den.read())
            let room = bare, items = room.items
            (bare.fans, bare.night, bare.choices.fans) = ([], .unknown, [:])
            for on in [true, false] {
                for tweak in [StandardTweak(), StandardTweak(lights: [den.lamp: false, Sample.glow: true], hours: Self.hours(Self.time(7), Self.time(23)))] {
                    let before = room.lightsBefore(on: on, tweak, items)
                    #expect(room.lights(on: on, tweak, items) == before)
                    #expect(bare.lights(on: on, tweak, bare.items) == before)
                    made += before?.changes.isEmpty == false ? 1 : 0
                    // And the row itself, whatever the fans' rows beside it are.
                    let row: StandardRow = on ? .lightsOn : .lightsOff
                    #expect(room.plan(row, tweak) == bare.plan(row, tweak))
                }
            }
        }
        // Enough of them took lights out of something.
        #expect(made > 200)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: Quick Add with the new rows (A1 to A6)

    @Test func addOnTheFoldedRow() async throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        await den.add(try den.plan(), role: .kid)
        #expect(den.home.saves.isEmpty)
        // With what was tweaked there, and twice only writes once.
        den.standard.tweak(.fansOff, in: den.roomID) { $0.hours = Self.hours(Self.time(9), Self.time(21)) }
        let plan = try den.plan(.fansOff, den.standard.tweaks[den.roomID]?[.fansOff] ?? StandardTweak())
        async let first: Void = den.add(plan)
        async let second: Void = den.add(plan)
        _ = await (first, second)
        #expect(den.home.saves.count == 2 && den.made?.draft.conditions == [.between(Self.time(9), Self.time(21))])
        #expect(den.standard.opened[den.roomID] == nil && den.result?.isPlain == true && den.result?.under == den.made?.id)
        // Nothing included: it opens instead.
        await den.undo()
        let saves = den.home.saves.count
        await den.add(try den.plan(.fansOff, StandardTweak(lights: [den.fan: false])))
        #expect(den.home.saves.count == saves && den.standard.opened[den.roomID] == .fansOff)
    }

    @Test func theRowsFitAPhoneAtEveryTextSize() throws {
        let den = try Den()
        den.found([den.fan: Self.use(Self.left(20, 20), Self.left(21))])
        let plan = try den.plan()
        for size in DynamicTypeSize.allCases {
            do {
                let row = PurpleRow(title: plan.title, addsNow: true, open: {}, add: {}, dismiss: {})
                let card = StandardRowCard(plan: plan, vocabulary: try #require(den.read()?.vocabulary), isWriting: false, canWrite: true, tweak: { _ in }, make: {}, fold: {}, dismiss: {}, editScene: { _ in }, showsChanges: true)
                for view in [AnyView(row), AnyView(card)] {
                    let host = UIHostingController(rootView: view.dynamicTypeSize(size))
                    #expect(host.sizeThatFits(in: CGSize(width: 335, height: CGFloat.greatestFiniteMagnitude)).width <= 335.5, "\(size)")
                }
            }
        }
    }

    // MARK: Kept on this device

    @Test func whatWasFoundIsKeptAndALaterKindIsLeftOut() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "fans-\(UUID().uuidString)/rooms.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = StandardSetStore(file: file)
        store.keepFans(["f": Self.use(Self.left(9))], of: ["f"], in: "den")
        store.change("den") { choices in
            choices.standard = ["a": .fansOff]
            choices.dismissedHours = ["longer/a"]
            choices.locks = ["b": true]
        }
        #expect(StandardSetStore(file: file).choices(in: "den") == store.choices(in: "den"))
        // A later version's kind leaves the rest as it is.
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"fansOff\"", with: "\"blindsShut\"")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let later = StandardSetStore(file: file).choices(in: "den")
        #expect(later.standard.isEmpty && later.locks == ["b": true] && later.fans["f"] != nil)
        // And one from before fans reads as it did.
        try Data(#"{"den":{"locks":{"b":true},"dismissed":["lightsOff"],"standard":{"a":"lightsOn"}}}"#.utf8).write(to: file)
        let old = StandardSetStore(file: file).choices(in: "den")
        #expect(old.standard == ["a": .lightsOn] && old.dismissed == [.lightsOff] && old.fans.isEmpty)
    }

    @Test func theSampleStatesShowIt() async throws {
        let store = try #require(SampleHomeStore.otherRooms().first { $0.name == Sample.roomName })
        let room = Sample.room(store), fan = try #require(room.air.first?.channels.first?.id)
        let den = try Den()
        den.found([fan: Sample.fanUse])
        let plan = try den.plan()
        #expect(plan.hours == Self.hours(Self.time(8, 30), Self.time(22)) && plan.say[0] == "The Ceiling Fan was left on 4 times in the last week, 3 h in all.")
    }

    // MARK: A run (K2, K3, K17)

    private let now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(6, 0)))

    private static var fanRoom: RoomSnapshot {
        var room = SuggestionDen.room()
        room.air += [Sample.device("fan", "Den Fan", .fan, level: 50), Sample.device("loft", "Quiet Fan", .fan, level: 50)]
        return room
    }

    /// Left on from 9 AM in the empty room on both days, or only on the first. The lights were hardly on.
    private static func library(isOften: Bool = true, lightsLeftOn: Bool = false) -> UsageLibrary {
        let on = [SuggestionDen.at(4, 8)..<SuggestionDen.at(4, 9, 40)] + (isOften ? [SuggestionDen.at(5, 8)..<SuggestionDen.at(5, 9, 30)] : [])
        let lights = lightsLeftOn ? [SuggestionDen.at(4, 8)..<SuggestionDen.at(4, 14)] : []
        let ids = [SuggestionDen.shelf, SuggestionDen.lamp, "spot", "fan", "loft"]
        let history = SuggestionDen.history(on: ["fan": on, "loft": [], SuggestionDen.shelf: lights, SuggestionDen.lamp: [], "spot": []],
                                            occupied: [SuggestionDen.at(4, 7)..<SuggestionDen.at(4, 9), SuggestionDen.at(5, 7)..<SuggestionDen.at(5, 9)], recorded: SuggestionDen.recorded)
        let services = Dictionary(uniqueKeysWithValues: (ids + [SuggestionDen.sensor]).map { ($0, UsageKeys.Service(key: $0, accessory: $0, kind: "light")) })
        let directory = UsageDirectory(devices: services.map { .init(id: UsageID.home($0.key), key: $0.value.key, accessory: $0.value.accessory, kind: $0.value.kind) })
        return UsageLibrary(keys: UsageKeys(services: services)) { _, _ in UsageSnapshot(directory: directory, history: history) }
    }

    private func request(_ standard: StandardSetStore, home: HomeAutomations = SuggestionDen.home([]), tagged: UsageBedtimes? = nil) -> SuggestionRequest {
        let room = Self.fanRoom, lights = SuggestionLight.all(in: room, choices: RoomChoices()), fans = SuggestionFan.all(in: room, choices: RoomChoices())
        return SuggestionRequest(room: room, lights: lights, isRoom: true, home: { home }, fans: fans) { uses, bedtimes in
            standard.keepFans(uses, of: fans.map(\.id), in: room.id)
            var read = StandardRoom(room: room, home: home, lights: lights, vocabulary: AutomationVocabulary(room: room), choices: standard.choices(in: room.id), fans: fans,
                                    night: RoomNight.of(room, in: home, tagged ?? bedtimes))
            // W3's own rows: a shared room has its template's instead (F3g).
            read.usesTemplate = false
            standard.setRows(read.rows(), in: room.id)
            return read
        }
    }

    @Test func aRunChecksTheFansWithoutTheModel() async throws {
        let standard = StandardSetStore(file: nil), runner = SuggestionRunner(), kept = SuggestionStore(file: nil)
        let writer = FakeSuggestionWriter { _, _ in Issue.record("asked the model"); return "" }
        await runner.run(request(standard), library: Self.library(), suggestions: kept, writer: writer, choice: .onDevice, now: now)
        #expect(runner.phase == .finished && writer.asked.isEmpty && runner.skipped.count == 3 && kept.suggestions.isEmpty)
        #expect(standard.choices(in: "den").fans["fan"]?.times == [Self.left(9, for: 40, day: 2), Self.left(9, for: 30, day: 3)])
        #expect(runner.rows.map(\.row) == [.fansOff] && standard.waiting(in: "den", role: .setup).map(\.row) == [.fansOff] && standard.waiting(role: .everyday).isEmpty)
        #expect(runner.fans.map(\.why) == [nil, "Not left on often or long enough to suggest anything."] && runner.fans.map(\.isQuiet) == [false, true])
        let text = try #require(runner.copyText)
        #expect(text.contains("Den Fan: Left on 2 times in the last week, 1 h 10 min in all.") && text.contains("Quiet Fan: Not left on") && text.contains("Turn Off Fans When Empty"))
        #expect(runner.fullText.contains("Nothing to change") == false)
        #expect(SuggestionHouse.waitingRows(runner, standard).count == 1)
        // Once it's dismissed, it's gone from the page too.
        standard.dismiss(runner.rows[0])
        standard.setRows([], in: "den")
        #expect(SuggestionHouse.waitingRows(runner, standard).isEmpty)
        // The same usage, the same row (K3).
        let again = SuggestionRunner(), other = StandardSetStore(file: nil)
        await again.run(request(other), library: Self.library(), suggestions: kept, writer: writer, choice: .onDevice, now: now)
        #expect(again.rows == runner.rows)
    }

    @Test func aRunSaysWhyAFanHasNoRow() async throws {
        let standard = StandardSetStore(file: nil), writer = FakeSuggestionWriter { _, _ in "" }
        var tags = UsageBedtimes()
        tags.set(UsageID.scene("Gone"), in: UsageID.room("Den"), at: now)
        let runner = SuggestionRunner()
        await runner.run(request(standard, tagged: tags), library: Self.library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
        #expect(runner.rows.isEmpty && runner.fans.first?.why?.contains("bedtime scene isn’t there") == true && runner.copyText?.contains("bedtime scene") == true)
        // A later run that finds it less often takes the row away (K16).
        let first = SuggestionRunner(), later = SuggestionRunner()
        await first.run(request(standard), library: Self.library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
        #expect(standard.found["den"]?.count == 1)
        await later.run(request(standard), library: Self.library(isOften: false), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
        #expect(standard.found["den"]?.isEmpty == true && later.rows.isEmpty)
    }

    @Test func cancelledItKeepsNothing() async throws {
        let standard = StandardSetStore(file: nil), runner = SuggestionRunner()
        let writer = FakeSuggestionWriter { _, _ in try await Task.sleep(for: .seconds(30)); return "" }
        let request = request(standard), task = Task { await runner.run(request, library: Self.library(lightsLeftOn: true), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now) }
        for _ in 0..<400 where writer.asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // Counted with the lights (K2).
        #expect(runner.phase == .asking(light: "Shelf Light", number: 1, of: 5))
        task.cancel()
        await task.value
        #expect(runner.phase == .stopped && standard.rooms.isEmpty && runner.fans.isEmpty && runner.rows.isEmpty)
    }

    @Test func aRoomWithAFanLeftOnIsCheckedInTheHouse() {
        func use(_ day: Int, recorded: Int = 48 * 3600, times: Int = 0) -> SuggestionLightUse {
            var use = SuggestionUse(window: 0..<(7 * 86_400), calendar: SuggestionDen.calendar())
            (use.recorded, use.empty.day) = (recorded, day)
            use.stretches = (0..<times).map { .init(range: SuggestionDen.at(4, 9 + $0 * 2)..<SuggestionDen.at(4, 10 + $0 * 2), began: .leftOn) }
            return .use(use)
        }
        let uses = ["off": use(0), "on": use(3600), "left": use(7200, times: 2), "once": use(3600, times: 1), "some": use(3000), "short": use(7200, recorded: 3600, times: 2)]
        let made = SuggestionHouseOrder.make([
            .init(id: "lights", lights: ["on"]), .init(id: "fan", lights: ["off"], fans: ["left"]), .init(id: "both", lights: ["on"], fans: ["some"]),
            .init(id: "once", lights: ["off"], fans: ["once"]), .init(id: "short", lights: ["off"], fans: ["short"]), .init(id: "sensorless", hasSensor: false, lights: ["on"], fans: ["left"]),
        ], uses: uses)
        // Its fans' time counts for its place too.
        #expect(made.check == ["fan", "both", "lights"])
        #expect(made.skip == [.init(id: "once", why: .nothingLeftOn), .init(id: "short", why: .nothingLeftOn), .init(id: "sensorless", why: .noSensor)])
    }

    // MARK: The bedtime set by hand, in the record that syncs (K19)

    private static let den = "den", scene = "scene"

    @Test func theTimeIsAnOptionalFieldOfTheSameVersion() throws {
        // As a version from before writes it.
        let old = Data(#"{"version":1,"rooms":{"den":{"scene":"scene","at":100}}}"#.utf8)
        var tags = try JSONDecoder().decode(UsageBedtimes.self, from: old)
        #expect(tags.scene(in: Self.den) == Self.scene && tags.time(in: Self.den) == nil && tags.version == 1)
        // One without a tag has nothing to set a time for.
        tags.setTime(Self.time(21), in: "loft", at: .now)
        #expect(tags.rooms["loft"] == nil)
        tags.setTime(Self.time(20, 30), in: Self.den, at: .now)
        #expect(tags.time(in: Self.den) == Self.time(20, 30) && tags.scene(in: Self.den) == Self.scene && tags.version == 1)
        // And as that version reads it: its own fields, whatever else is there.
        struct Before: Codable { struct Choice: Codable { var scene: String?; var at: Int }; var version: Int; var rooms: [String: Choice] }
        let read = try JSONDecoder().decode(Before.self, from: JSONEncoder().encode(tags))
        #expect(read.version == 1 && read.rooms[Self.den]?.scene == Self.scene && read.rooms[Self.den]?.at == 100)
        // Moving the tag keeps the room's time; one outside the evening is none.
        tags.set("other", in: Self.den, at: .now)
        #expect(tags.time(in: Self.den) == Self.time(20, 30))
        tags.setTime(Self.time(12), in: Self.den, at: .now)
        #expect(tags.time(in: Self.den) == nil)
    }

    @Test func mergingIsTheSameWhicheverSideAsks() {
        func date(_ second: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(second)) }
        var base = UsageBedtimes()
        base.set(Self.scene, in: Self.den, at: date(100))
        var timed = base, moved = base, later = base, removed = base
        timed.setTime(Self.time(20), in: Self.den, at: date(200))
        moved.set("other", in: Self.den, at: date(300))
        later.setTime(Self.time(21), in: Self.den, at: date(200))
        removed.setTime(Self.time(20), in: Self.den, at: date(150))
        removed.setTime(nil, in: Self.den, at: date(400))
        let all = [base, timed, moved, later, removed]
        for a in all {
            for b in all {
                #expect(a.merged(with: b) == b.merged(with: a) && a.merged(with: a) == a)
                for c in all { #expect(a.merged(with: b).merged(with: c) == a.merged(with: b.merged(with: c))) }
            }
        }
        // The time and the tag each stand, whichever came last.
        let both = timed.merged(with: moved)
        #expect(both.scene(in: Self.den) == "other" && both.time(in: Self.den) == Self.time(20))
        #expect(timed.merged(with: later).time(in: Self.den) == Self.time(21))
        #expect(timed.merged(with: removed).time(in: Self.den) == nil)
    }

    /// An older version that writes the record drops the time. A device that has it puts it back, and sends it.
    @Test func aTimeAnOlderVersionDroppedComesBack() async throws {
        let container = HomeData.container(inMemory: true), pad = await Task.detached { UsageStore(modelContainer: container) }.value
        _ = try await pad.setBedtime(Self.scene, in: Self.den, now: Date(timeIntervalSince1970: 100))
        #expect(try await pad.setBedtimeTime(Self.time(20, 30), in: Self.den, now: Date(timeIntervalSince1970: 200)))
        let stripped = try JSONDecoder().decode(UsageBedtimes.self, from: Data(#"{"version":1,"rooms":{"den":{"scene":"scene","at":100},"loft":{"scene":"x","at":300}}}"#.utf8))
        try await pad.received([.init(name: UsageStore.bedtimesName, payload: UsagePayload.encode(stripped), systemFields: Data([1]))], deleted: [])
        let now = await pad.bedtimes()
        #expect(now.time(in: Self.den) == Self.time(20, 30) && now.scene(in: "loft") == "x")
        #expect(await pad.pending().saves == [UsageStore.bedtimesName])
    }
}
