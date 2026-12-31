import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// F3.32 - Lock Up at Night and F3.33 - Lock Up When Everyone Leaves, against a made-up home only.
@MainActor
struct LockUpTests {
    typealias Step = AutomationDraft.Step

    nonisolated private static let front = "entry-lock", back = "back-lock", door = "garage-door"
    private static let night = StandardRow.lockUp(.lockNight), leaving = StandardRow.lockUp(.lockLeaving)

    private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }

    static func fixture(_ id: String, _ name: String, _ kind: RoomFixture.Kind = .lock, writable: Bool = true) -> RoomFixture {
        RoomFixture(id: id, name: name, kind: kind, reachable: true, state: 1, target: 1, writable: writable)
    }
    private static let entry = fixture(front, "Entry Lock"), garage = fixture(door, "Garage Door", .garageDoor)

    /// A Hall without a light, a sensor or a day.
    static func hall(_ fixtures: [RoomFixture] = [entry]) -> RoomSnapshot {
        var room = RoomSnapshot(id: "hall", name: "Hall", sensors: [], scenes: [], lights: [], air: [], media: [])
        room.fixtures = fixtures
        return room
    }

    private static let bedroom = LockBedtime(id: "bedroom", name: "Bedroom", time: time(21, 30)), guest = LockBedtime(id: "guest", name: "Guest Room", time: time(23))

    @MainActor final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        /// Nil until the bedtime scenes are read.
        var bedtimes: [LockBedtime]? = [LockUpTests.bedroom]

        init(_ fixtures: [RoomFixture] = [LockUpTests.entry], _ drafts: AutomationDraft...) {
            home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: LockUpTests.hall(fixtures))
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations() else { return nil }
            var read = StandardRoom(room: room, home: now, lights: [], vocabulary: AutomationVocabulary(room: room), choices: standard.choices(in: room.id))
            (read.locks, read.lockBedtimes, read.chosenBedroom, read.isOnlyLocks) = (StandardRoom.locks(room), bedtimes, standard.lockBedroom, true)
            return read
        }

        var plans: [StandardPlan] { read()?.rows() ?? [] }
        var rows: [StandardRow] { plans.map(\.row) }
        func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak)) }
        func make(_ plan: StandardPlan) async { await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in }) }
        func undo() async {
            guard let id = standard.results["hall"]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: "hall", in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        var result: StandardResult? { standard.results["hall"]?.last }
        var made: HomeAutomations.Automation? { home.automations.first { $0.id.hasPrefix("made-") } }
    }

    // MARK: L1, L2 Lock and close only

    private var vocabulary: AutomationVocabulary { AutomationVocabulary(room: Self.hall([Self.entry, Self.garage])) }

    @Test func aStepIsSavedAndReadBack() {
        let steps = [Step(channelID: Self.front, secured: .locked), Step(channelID: Self.door, secured: .closed)]
        let draft = AutomationDraft(triggerID: "t", name: "Lock Up", start: .time(Self.time(21, 30)), steps: steps), plan = AutomationMapping.plan(for: draft)
        #expect(plan.writes == [.init(channelID: Self.front, field: .lock, value: 1), .init(channelID: Self.door, field: .door, value: 1)])
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").steps == steps)
        #expect(steps.map { AutomationText.step($0, vocabulary) } == ["Entry Lock locked", "Garage Door closed"])
        #expect(AutomationText.secured(.locked) == "Locked" && AutomationText.secured(.closed) == "Closed")
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
    }

    /// The last word before HomeKit: only 1, secured or closed, whatever built it.
    @Test(arguments: [0.0, 2, 3, 0.5, nil] as [Double?]) func unlockAndOpenAreNeverWritten(_ value: Double?) {
        for target in [LockWrites.Target.lock, .garageDoor] {
            #expect(!LockWrites.allows(target, value: value))
            #expect(throws: LockWrites.Refused.self) { try LockWrites.check(target, value: value) }
            #expect(throws: Never.self) { try LockWrites.check(target, value: 1) }
        }
        // It says nothing about any other device.
        #expect(LockWrites.allows(nil, value: value))
        #expect(AutomationMapping.securedField(isLock: true, value: value) == nil && AutomationMapping.securedField(isLock: false, value: value) == nil, "one that unlocks isn't a step")
    }

    @Test func aPlanThatWouldUnlockIsRefused() {
        #expect(LockWrites.allows([.init(channelID: Self.front, field: .lock, value: 1), .init(channelID: "lamp", field: .power, value: 0)]))
        #expect(!LockWrites.allows([.init(channelID: "lamp", field: .power, value: 1), .init(channelID: Self.front, field: .lock, value: 0)]))
        #expect(!LockWrites.allows([.init(channelID: Self.door, field: .door, value: 0)]))
    }

    @Test func nothingOffersALock() {
        #expect(vocabulary.offered.isEmpty)
        // It's named all the same.
        #expect(vocabulary.target(Self.front)?.name == "Entry Lock")
        // Turned on or off, or the wrong one of the two, isn't something it does.
        for step in [Step(channelID: Self.front, on: false), Step(channelID: Self.front, on: true), Step(channelID: Self.front, secured: .closed), Step(channelID: Self.door, secured: .locked)] {
            #expect(!AutomationChecks.problems(AutomationDraft(name: "One", start: .time(Self.time(21)), steps: [step]), vocabulary).isEmpty)
        }
    }

    // MARK: L3, L5 The row

    @Test func itsTimeIsTheBedtime() throws {
        let plan = try Den().plan(Self.night), at = SuggestionText.time(Self.time(21, 30))
        #expect(plan.title == "Lock Up at Night" && plan.closed == "Entry Lock" && plan.group == .time)
        #expect(plan.say == ["The Entry Lock locks at \(at) every day, whoever is home."])
        #expect(plan.new?.start == .time(Self.time(21, 30)) && plan.new?.conditions == [] && plan.new?.steps == [Step(channelID: Self.front, secured: .locked)])
        #expect(plan.new?.name == "Hall - Lock Up at Night" && plan.bedroom == Self.bedroom && plan.isReady && plan.changes.isEmpty)
        // Its place on a timeline says when.
        #expect(plan.lockDetail(isOnTimeline: true) == "Entry Lock" && plan.lockDetail(isOnTimeline: false) == "Entry Lock, \(at)")
    }

    @Test func eachRoomHasItsOwn() throws {
        #expect(Den([]).rows.isEmpty)
        #expect(Den([Self.fixture(Self.front, "Entry Lock", writable: false)]).rows.isEmpty)
        #expect(Den().rows == [Self.night, Self.leaving])
        #expect(Den([Self.garage]).rows == [.lockUp(.garageNight), .lockUp(.garageLeaving)])
        #expect(Den([Self.entry, Self.garage]).rows == LockUp.allCases.map { .lockUp($0) })
        let shut = try Den([Self.garage]).plan(.lockUp(.garageNight))
        #expect(shut.title == "Close Garage at Night" && shut.new?.steps == [Step(channelID: Self.door, secured: .closed)])
        #expect(shut.say == ["The Garage Door closes at \(SuggestionText.time(Self.time(21, 30))) every day, whoever is home."])
    }

    @Test func twoLocksShareOne() throws {
        let den = Den([Self.entry, Self.fixture(Self.back, "Back Lock")])
        let plan = try den.plan(Self.night)
        #expect(plan.closed == "Entry Lock and Back Lock" && plan.new?.steps.map(\.channelID) == [Self.front, Self.back])
        #expect(plan.say == ["The Entry Lock and Back Lock lock at \(SuggestionText.time(Self.time(21, 30))) every day, whoever is home."])
        #expect(den.rows == [Self.night, Self.leaving])
    }

    @Test func withoutABedtimeItAsksForATime() async throws {
        let den = Den()
        den.bedtimes = nil
        // Nobody knows yet, and the leaving one needs none.
        #expect(den.rows == [Self.leaving])
        den.bedtimes = []
        let plan = try den.plan(Self.night)
        #expect(plan.new == nil && !plan.isReady && !plan.addsAsShown && plan.problem == "Choose a time first." && plan.lockDetail(isOnTimeline: false) == "Entry Lock")
        await den.make(plan)
        #expect(den.home.saves.isEmpty)
        let picked = try den.plan(Self.night, StandardTweak(time: Self.time(22)))
        #expect(picked.isReady && picked.new?.start == .time(Self.time(22)) && picked.link == nil)
    }

    @Test func severalBedtimesWaitForAChoice() async throws {
        let den = Den([Self.entry, Self.garage])
        den.bedtimes = [Self.bedroom, Self.guest]
        for up in [LockUp.lockNight, .garageNight] {
            let plan = try den.plan(.lockUp(up))
            #expect(plan.bedroom == nil && plan.time == nil && !plan.isReady && plan.problem == "Choose a bedroom or a time first." && plan.bedtimes.count == 2)
            await den.make(plan)
        }
        #expect(den.home.saves.isEmpty)
        den.standard.setLockBedroom(Self.guest.id, for: Self.night, in: "hall")
        // For the garage too, and the other rooms.
        for up in [LockUp.lockNight, .garageNight] {
            let plan = try den.plan(.lockUp(up))
            #expect(plan.bedroom == Self.guest && plan.new?.start == .time(Self.time(23)) && plan.isReady)
        }
        // One that has no bedtime any more isn't the choice.
        den.bedtimes = [Self.bedroom, LockBedtime(id: "third", name: "Third", time: Self.time(22))]
        #expect(try !den.plan(Self.night).isReady)
    }

    @Test func theChosenBedroomIsKept() throws {
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString)/rooms.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = StandardSetStore(file: file)
        store.setLockBedroom("guest", for: Self.night, in: "hall")
        store.change("hall") { $0.lockTimes["one"] = LockTime(room: "guest", time: Self.time(23)) }
        let again = StandardSetStore(file: file)
        #expect(again.lockBedroom == "guest" && again.choices(in: "hall").lockTimes == ["one": LockTime(room: "guest", time: Self.time(23))])
        #expect(StandardSetStore(file: nil).lockBedroom == nil)
    }

    // MARK: Adding, Undo and a refusal (W4)

    @Test func addingAndUndoingIt() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night))
        let made = try #require(den.made)
        #expect(made.name == "Hall - Lock Up at Night" && made.isEnabled && made.draft.start == .time(Self.time(21, 30)))
        #expect(den.result?.state == .done && den.result?.under == made.id && den.result?.locks == [Self.front])
        #expect(den.standard.choices(in: "hall").standard[made.id] == .lockNight && den.standard.choices(in: "hall").lockTimes[made.id] == LockTime(room: "bedroom", time: Self.time(21, 30)))
        #expect(den.rows == [Self.leaving])
        await den.undo()
        #expect(den.home.automations.isEmpty && den.result?.state == .undone && den.rows == [Self.night, Self.leaving])
        #expect(den.standard.choices(in: "hall").lockTimes.isEmpty && den.standard.choices(in: "hall").standard.isEmpty)
    }

    @Test func aRefusedSaveChangesNothing() async throws {
        for row in [Self.night, Self.leaving] {
            let den = Den()
            den.home.refuses = "change its actions"
            await den.make(try den.plan(row))
            #expect(den.home.automations.isEmpty && den.rows == [Self.night, Self.leaving])
            #expect(den.result?.state == .unchanged && den.result?.undo == nil && den.result?.locks == [Self.front])
            #expect(den.standard.choices(in: "hall").standard.isEmpty && den.standard.choices(in: "hall").lockTimes.isEmpty)
        }
        // A new time that's refused leaves the old one, and the row that offers it.
        let den = Den()
        await den.make(try den.plan(Self.night))
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        den.home.refuses = "change its start"
        let row = StandardRow.lockTime(try #require(den.made?.id))
        await den.make(try den.plan(row))
        #expect(den.made?.draft.start == .time(Self.time(21, 30)) && den.result?.state == .unchanged && den.rows.contains(row))
        #expect(den.standard.choices(in: "hall").lockTimes.values.map(\.time) == [Self.time(21, 30)])
    }

    @Test func dismissedAndBroughtBack() throws {
        let den = Den(), plan = try den.plan(Self.night)
        den.standard.dismiss(plan)
        #expect(den.rows == [Self.leaving] && den.read()?.dismissedRows().map(\.row) == [Self.night])
        den.standard.bringBack(plan)
        #expect(den.rows == [Self.night, Self.leaving] && den.read()?.dismissedRows().isEmpty == true)
    }

    /// The lock beside its name: on by itself, and it can be taken off.
    @Test func itIsLeftAloneOnceAdded() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night))
        let listed = try #require(den.home.room?.automations.first)
        #expect(den.read()?.lock(listed) == .locked)
        den.standard.setLocked(false, listed.id, in: "hall")
        #expect(den.read()?.lock(listed) == .unlocked)
        // Paused, it's still the one that does it, and so it is once it's stopped.
        den.home.edit(listed.id) { $0.isEnabled = false }
        #expect(!den.rows.contains(Self.night))
    }

    // MARK: L4 A changed bedtime

    @Test func aChangedBedtimeOffersOneRow() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night))
        let id = try #require(den.made?.id), row = StandardRow.lockTime(id)
        #expect(!den.rows.contains(row))
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        let ten = SuggestionText.time(Self.time(22)), plan = try den.plan(row)
        #expect(plan.title == "Lock Up at \(ten)" && plan.closed == "The Bedroom’s new bedtime" && plan.time == Self.time(22) && plan.isReady)
        #expect(den.rows == [Self.leaving, row])
        // Nothing changes without a tap.
        #expect(den.made?.draft.start == .time(Self.time(21, 30)) && den.home.saves.count == 1)
        await den.make(plan)
        #expect(den.made?.draft.start == .time(Self.time(22)) && den.home.automations.count == 1 && !den.rows.contains(row))
        #expect(den.standard.choices(in: "hall").lockTimes[id]?.time == Self.time(22) && den.result?.under == id)
        await den.undo()
        #expect(den.made?.draft.start == .time(Self.time(21, 30)) && den.rows.contains(row))
    }

    @Test func aDismissedTimeIsAskedAboutAgainOnlyForAnother() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night))
        let row = StandardRow.lockTime(try #require(den.made?.id))
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        den.standard.dismiss(try den.plan(row))
        #expect(!den.rows.contains(row) && den.read()?.dismissedRows().map(\.row) == [row])
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22, 15))]
        #expect(den.rows.contains(row))
        // Back where it was, there's nothing to change.
        den.bedtimes = [Self.bedroom]
        #expect(!den.rows.contains(row))
    }

    @Test func aTimePickedByHandIsNeverFollowedUp() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night, StandardTweak(time: Self.time(22, 45))))
        #expect(den.made?.draft.start == .time(Self.time(22, 45)) && den.standard.choices(in: "hall").lockTimes.isEmpty)
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        #expect(den.rows == [Self.leaving])
        // Nor is one whose time was changed since.
        let other = Den()
        await other.make(try other.plan(Self.night))
        other.home.edit(try #require(other.made?.id)) { $0.draft.start = .time(Self.time(20)) }
        other.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        #expect(other.rows == [Self.leaving])
    }

    /// L4: a change would turn a paused one back on, so it's left alone until it's on again.
    @Test func aPausedOneIsLeftAlone() async throws {
        let den = Den()
        await den.make(try den.plan(Self.night))
        let id = try #require(den.made?.id), row = StandardRow.lockTime(id)
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: Self.time(22))]
        let shown = try den.plan(row)
        den.home.edit(id) { ($0.isEnabled, $0.pausedUntil) = (false, .now.addingTimeInterval(3600)) }
        #expect(den.read()?.items.first { $0.id == id }?.isInUse == true)
        #expect(!den.rows.contains(row) && den.read()?.dismissedRows().isEmpty == true)
        // Nor by a row that was still showing as it was paused.
        await den.make(shown)
        #expect(den.made?.isEnabled == false && den.made?.draft.start == .time(Self.time(21, 30)) && den.home.saves.count == 1)
        den.home.edit(id) { ($0.isEnabled, $0.pausedUntil) = (true, nil) }
        #expect(den.rows.contains(row))
    }

    // MARK: L6 Already covered

    private static func own(_ start: AutomationDraft.Start, _ steps: [Step] = [Step(channelID: front, secured: .locked)], _ conditions: [AutomationDraft.Condition] = []) -> AutomationDraft {
        AutomationDraft(triggerID: "own", name: "Doors", start: start, conditions: conditions, steps: steps)
    }

    @Test(arguments: [(17, 0, true), (23, 59, true), (0, 30, true), (4, 0, true), (4, 1, false), (16, 59, false), (12, 0, false)])
    func aSetTimeInTheEveningCovers(_ hour: Int, _ minute: Int, _ isCovered: Bool) {
        #expect(Den([Self.entry], Self.own(.time(Self.time(hour, minute)))).rows.contains(Self.night) == !isCovered)
    }

    @Test func whatDoesNotCover() throws {
        let ten = AutomationDraft.Start.time(Self.time(22))
        // On some days, with a condition, at sunset or by a button.
        for draft in [Self.own(ten, [Step(channelID: Self.front, secured: .locked)], [.days([2, 3])]), Self.own(ten, [Step(channelID: Self.front, secured: .locked)], [.anyoneHome(true)]),
                      Self.own(.sun(.sunset, offsetMinutes: 0)), Self.own(.button(buttonID: "b", press: .single))] {
            #expect(Den([Self.entry], draft).rows.contains(Self.night), "\(draft.start) \(draft.conditions)")
        }
        let off = Den([Self.entry], Self.own(ten))
        off.home.edit("own") { $0.isEnabled = false }
        #expect(off.rows.contains(Self.night))
        // One that runs once, and one that turns itself back.
        let once = Den([Self.entry], Self.own(ten))
        once.home.edit("own") { $0.limits = [HomeAutomations.once] }
        #expect(once.rows.contains(Self.night))
        // Only the lock that nothing locks yet.
        let two = Den([Self.entry, Self.fixture(Self.back, "Back Lock")], Self.own(ten))
        #expect(try two.plan(Self.night).new?.steps.map(\.channelID) == [Self.back])
        // A scene that's run by hand doesn't count.
        let scene = Den()
        scene.home.scenes = [.init(id: "s", name: "Good Night", steps: [Step(channelID: Self.front, secured: .locked)])]
        #expect(scene.rows.contains(Self.night))
        // Another room's automation does.
        #expect(!Den([Self.entry], AutomationDraft(triggerID: "own", name: "Bedtime", start: ten, steps: [Step(channelID: Self.front, secured: .locked), Step(channelID: "bedroom-lamp", on: false)])).rows.contains(Self.night))
    }

    // MARK: E1 to E4 Everyone leaves

    @Test func theLastPersonLeavingIsAStart() {
        let draft = Self.own(.lastPersonLeaves), plan = AutomationMapping.plan(for: draft)
        #expect(plan.events == [.lastPersonLeaves])
        #expect(AutomationMapping.draft(from: plan, triggerID: "own").start == .lastPersonLeaves && draft.group == .other)
        #expect(AutomationText.start(.lastPersonLeaves, vocabulary) == "the last person leaves home")
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
    }

    @Test func theLeavingRow() async throws {
        let den = Den(), plan = try den.plan(Self.leaving)
        #expect(plan.title == "Lock Up When Everyone Leaves" && plan.closed == "Entry Lock" && plan.group == .other && plan.time == nil && plan.isReady)
        #expect(plan.new?.start == .lastPersonLeaves && plan.new?.conditions == [])
        #expect(plan.say.first == "The Entry Lock locks when the last person leaves home.")
        #expect(plan.say.last == "This goes by the people who share their location with your Apple home. Someone else could still be inside.")
        await den.make(plan)
        #expect(den.made?.draft.start == .lastPersonLeaves && den.made?.name == "Hall - Lock Up When Everyone Leaves" && den.rows == [Self.night])
        await den.undo()
        #expect(den.home.automations.isEmpty && den.rows == [Self.night, Self.leaving])
    }

    @Test func leavingIsCoveredOnlyByOneThatLocksIt() throws {
        #expect(Den([Self.entry], Self.own(.lastPersonLeaves)).rows == [Self.night])
        #expect(Den([Self.entry], Self.own(.lastPersonLeaves, [Step(channelID: Self.front, secured: .locked)], [.dark(true)])).rows.contains(Self.leaving))
        // One that's off is named.
        let off = Den([Self.entry], Self.own(.lastPersonLeaves))
        off.home.edit("own") { $0.isEnabled = false }
        #expect(try off.plan(Self.leaving).say.contains("Doors does this too, but it’s turned off."))
        // So is one that unlocks it, and neither is changed.
        let unlocks = Den([Self.entry], Self.own(.lastPersonLeaves, []))
        unlocks.home.edit("own") { $0.securing = [.init(name: "Entry Lock", kind: .lock, target: 0, serviceID: Self.front)] }
        let plan = try unlocks.plan(Self.leaving)
        #expect(plan.say.contains("Doors unlocks it then.") && plan.changes.isEmpty && plan.new != nil)
    }

    // MARK: W1 to W3 Where they go

    @Test func otherTriggers() {
        #expect(RoomAutomation.Group.other.title == "Other Triggers")
    }

    @Test func alongTheDay() throws {
        let den = BedroomTemplateTests.Den()
        den.home.room?.fixtures = [Self.entry]
        den.home.set(den.home.automations + [Self.own(.lastPersonLeaves), AutomationDraft(triggerID: "late", name: "Late", start: .time(Self.time(21, 40)), steps: [Step(channelID: Self.front, secured: .locked)])].map { SuggestionDen.automation($0) })
        let day = try #require(den.day())
        // Leaving goes after the line, never in All Day.
        #expect(day.stops.first { $0.automations.contains { $0.id == "own" } }?.part == .devices)
        #expect(day.stops.first { $0.automations.contains { $0.id == "late" } }?.part == .at(21 * 60 + 40))
        // The row stands at its time, in order.
        let placed = day.placing(locks: [("night", Self.time(21, 30)), ("night", Self.time(21, 30)), ("someday", nil)])
        let line = placed.stops(in: .line)
        #expect(placed.stops.count == day.stops.count + 2 && line.last?.part == .lock("someday"))
        let index = try #require(line.firstIndex { $0.part == .lock("night") }), later = try #require(line.firstIndex { $0.part == .at(21 * 60 + 40) })
        #expect(index < later && line[index].time == Self.time(21, 30))
        // With a bedroom's day around them, the lock rows are there too.
        var room = try #require(den.read())
        (room.locks, room.lockBedtimes) = (StandardRoom.locks(room.room), [Self.bedroom])
        #expect(!room.rows().contains { $0.row == Self.night }, "Late locks it")
        den.home.set(den.home.automations.filter { !["late", "own"].contains($0.id) })
        room = try #require(den.read())
        (room.locks, room.lockBedtimes) = (StandardRoom.locks(room.room), [Self.bedroom])
        #expect(Set(room.rows().map(\.row)).isSuperset(of: [Self.night, Self.leaving]))
    }

    /// Through the reading the app uses, in a room with no lights, no sensor and no automations (W3).
    @Test func aRoomWithOnlyALock() throws {
        let container = HomeData.container(inMemory: true), store = SampleHomeStore(room: Self.hall()), standard = StandardSetStore(file: nil)
        func read(_ role: AppRole = .setup, _ other: SampleHomeStore? = nil) -> StandardRoom? {
            standard.read(other ?? store, bedtimes: UsageBedtimes(), place: nil, in: container.mainContext, role: role)
        }
        #expect(read()?.isOnlyLocks == true && read()?.rows().map(\.row) == [Self.night, Self.leaving])
        #expect(read(.everyday) == nil && read(.kid) == nil)
        #expect(read(.setup, SampleHomeStore(room: Self.hall([]))) == nil)
    }

    /// The bedtimes come from every room of the home (L3).
    @Test func bedtimesOfTheWholeHome() throws {
        let container = HomeData.container(inMemory: true), standard = StandardSetStore(file: nil)
        var bedroom = RoomSnapshot(id: "bedroom", name: "Bedroom", sensors: [], scenes: [RoomScene(id: "bed", name: "Bedtime", kind: .other)], lights: [], air: [], media: [])
        bedroom.fixtures = []
        let store = SampleHomeStore(room: Self.hall())
        store.siblings = [store, SampleHomeStore(room: bedroom)]
        var bedtimes = UsageBedtimes()
        bedtimes.set(UsageID.scene("Bedtime"), in: UsageID.room("Bedroom"), at: .now)
        bedtimes.setTime(Self.time(21, 30), in: UsageID.room("Bedroom"), at: .now)
        let read = try #require(standard.read(store, bedtimes: bedtimes, place: nil, in: container.mainContext, role: .setup))
        #expect(read.lockBedtimes == [Self.bedroom] && read.plan(Self.night)?.time == Self.time(21, 30))
    }

    /// W3: with a bedtime, a lock and nothing that senses people, it has no day, so nothing else goes by its hours.
    @Test func onlyALockGivesNoSleepHours() throws {
        let container = HomeData.container(inMemory: true), standard = StandardSetStore(file: nil)
        var room = Self.hall()
        (room.id, room.scenes) = ("lock-bedtime-hall", [RoomScene(id: "bed", name: "Bedtime", kind: .other)])
        let store = SampleHomeStore(room: room)
        var bedtimes = UsageBedtimes()
        bedtimes.set(UsageID.scene("Bedtime"), in: UsageID.room("Hall"), at: .now)
        bedtimes.setTime(Self.time(21, 30), in: UsageID.room("Hall"), at: .now)
        let read = try #require(standard.read(store, bedtimes: bedtimes, place: nil, in: container.mainContext, role: .setup))
        #expect(read.isOnlyLocks && read.full == nil && read.night.bedtime?.time == Self.time(21, 30))
        #expect(HomeUsageSleep.of(read) == nil)
        let context = DeviceRoomContext.make(room: room, existing: nil, store: store, writes: RoomLightWrites(), context: container.mainContext)
        #expect(context.day(bedtimes) == nil && context.keepFans([:], bedtimes) == nil)
        // The same read as a room with its own day has them.
        var full = read
        full.isOnlyLocks = false
        #expect(HomeUsageSleep.of(full)?.from == 21 * 60 + 30)
    }

    // MARK: W5 How it looks

    @Test func itHasTheBrownLock() {
        for kind in [StandardKind.lockNight, .lockLeaving] { #expect(RoomPart(kind, onlyFans: false) == .lock) }
        for kind in [StandardKind.garageNight, .garageLeaving] { #expect(RoomPart(kind, onlyFans: false) == .garage) }
        #expect(RoomPart.lock.color == .brown && RoomPart.garage.color == .brown)
        // Nobody is offered it for a scene.
        #expect(!SceneColor.choices.contains(.brown))
        let draft = Self.own(.lastPersonLeaves)
        #expect(AutomationBullets.all(draft, said: .start, vocabulary) == ["Entry Lock locked"])
    }
}

/// F53 - Show a Lock in More Than One Room, against a made-up home only.
@MainActor
struct SharedLockTests {
    private static let lock = LockUpTests.fixture("entry-lock", "Entry Lock"), hall = LockUpTests.hall([lock])
    private static let sensor = RoomFixture(id: "entry-door", name: "Entry Door", kind: .contact, reachable: true, state: 0)

    private static func room(_ id: String, _ name: String, _ fixtures: [RoomFixture] = []) -> RoomSnapshot {
        var room = RoomSnapshot(id: id, name: name, sensors: [], scenes: [], lights: [], air: [], media: [])
        room.fixtures = fixtures
        return room
    }
    private static let den = room("den", "Den"), porch = room("porch", "Porch", [sensor])

    private func locks(_ room: RoomSnapshot, _ rooms: [RoomSnapshot], pairs: [String: [String: String]] = [:], _ shared: [String: [String]] = ["den": ["entry-lock"]]) -> RoomDoorLocks {
        DoorLocks.forRoom(room, rooms: rooms, pairs: pairs, shared: shared)
    }

    @Test func itShowsInTheRoomsPicked() {
        let rooms = [Self.hall, Self.den, Self.porch]
        let den = locks(Self.den, rooms)
        #expect(den.shared.map(\.id) == ["entry-lock"] && den.shared.first?.lock.roomID == "hall" && den.shared.first?.door == nil)
        #expect(den.sharing == ["hall": ["entry-lock"]])
        #expect(locks(Self.porch, rooms).shared.isEmpty && locks(Self.hall, rooms).shared.isEmpty)
    }

    /// S7: gone from the home, or moved to a room that showed it, where it's once.
    @Test func movedOrGone() {
        #expect(locks(Self.den, [Self.den]).shared.isEmpty)
        let moved = Self.room("den", "Den", [Self.lock])
        #expect(locks(moved, [Self.room("hall", "Hall"), moved]).shared.isEmpty)
        // A room that's gone isn't asked for, and its own record doesn't matter to the others.
        #expect(locks(Self.den, [Self.hall, Self.den], ["gone": ["entry-lock"]]).shared.isEmpty)
        #expect(RoomLightsEditing.sharedElsewhere(from: Self.hall, rooms: [Self.hall], all: [shown("gone")]).isEmpty)
        #expect(RoomLightsEditing.sharedElsewhere(from: Self.hall, rooms: [Self.hall, Self.den], all: [shown("den")]) == ["entry-lock"])
    }

    private func shown(_ room: String) -> RoomLights {
        let record = RoomLights(roomID: room)
        record.sharedDevices = ["entry-lock"]
        return record
    }

    /// S4: combined with a door sensor it's the door that shows, in every room but the door's own.
    @Test func theCombinedDoorShows() {
        let rooms = [Self.hall, Self.den, Self.porch], pairs = ["porch": ["entry-door": "entry-lock"]]
        let den = locks(Self.den, rooms, pairs: pairs)
        #expect(den.shared.first?.door?.sensor.id == "entry-door" && den.shared.first?.door?.room.id == "porch" && den.shared.first?.door?.combined.lock.id == "entry-lock")
        #expect(locks(Self.porch, rooms, pairs: pairs, ["porch": ["entry-lock"]]).shared.isEmpty)
    }

    /// S4, S5: the lock's own room can show it as the other room's door, and still has its rows and count once.
    @Test func itsOwnRoomIsNotAnotherRoom() {
        let rooms = [Self.hall, Self.den, Self.porch], pairs = ["porch": ["entry-door": "entry-lock"]]
        let hall = locks(Self.hall, rooms, pairs: pairs, ["hall": ["entry-lock"]])
        #expect(hall.shared.first?.door?.sensor.id == "entry-door" && hall.hiddenLockIDs == ["entry-lock"] && hall.sharing.isEmpty)
        let den = LockUpTests.Den()
        den.standard.setRows(den.plans, in: "hall")
        #expect(den.standard.count(in: "hall", sharing: hall.sharing, role: .setup) == 2)
    }

    /// S5: a door with a lock from another room has that lock's rows, once, without Also Show In.
    @Test func aDoorsRoomHasItsLocksRows() {
        let rooms = [Self.hall, Self.den, Self.porch], pairs = ["porch": ["entry-door": "entry-lock"]], own = ["hall": Set(["entry-lock"])]
        let porch = locks(Self.porch, rooms, pairs: pairs, [:])
        #expect(porch.sharing == own && porch.shared.isEmpty && StandardRoom.canHaveAnswers(Self.porch, sharing: porch.sharing))
        #expect(locks(Self.porch, rooms, pairs: pairs, ["porch": ["entry-lock"]]).sharing == own)
        #expect(locks(Self.den, rooms, pairs: pairs).sharing == own && locks(Self.den, rooms, pairs: pairs, [:]).sharing.isEmpty)
        let den = LockUpTests.Den()
        den.standard.setRows(den.plans, in: "hall")
        #expect(den.standard.count(in: "porch", sharing: porch.sharing, role: .setup) == 2 && den.standard.count(in: "hall", role: .setup) == 2)
        // With both in one room there's nothing from elsewhere.
        let both = Self.room("hall", "Hall", [Self.lock, Self.sensor])
        #expect(locks(both, [both, Self.den], pairs: ["hall": ["entry-door": "entry-lock"]], [:]).sharing.isEmpty)
        // Hidden in its own room, it's still that door's.
        let record = RoomLights(roomID: "porch")
        record.doorLocks = [ContactEntries.encode("entry-door", "entry-lock")]
        #expect(RoomLightsEditing.sharedElsewhere(from: Self.hall, rooms: rooms, all: [record]) == ["entry-lock"])
        #expect(RoomLightsEditing.sharedElsewhere(from: Self.hall, rooms: [Self.hall, Self.den], all: [record]).isEmpty)
    }

    /// S1: Setup only, only a lock, and its own room isn't one of the choices.
    @Test func alsoShowIn() throws {
        let container = HomeData.container(inMemory: true), context = container.mainContext
        let store = SampleHomeStore(room: Self.hall)
        store.siblings = [store, SampleHomeStore(room: Self.den), SampleHomeStore(room: Self.porch)]
        func page(_ role: AppRole = .setup, _ kind: RoomFixture.Kind = .lock) -> AlsoShowIn? { AlsoShowIn.make("entry-lock", kind: kind, room: Self.hall, store: store, context: context, role: role) }
        let page = try #require(page())
        #expect(page.own == "Hall" && page.others.map(\.name) == ["Den", "Porch"] && page.value == "None")
        page.set("den", true)
        #expect(self.shared(context) == ["den": ["entry-lock"]])
        #expect(AlsoShowIn.make("entry-lock", kind: .lock, room: Self.hall, store: store, context: context, role: .setup)?.value == "Den")
        page.set("den", false)
        #expect(self.shared(context).isEmpty)
        #expect(AlsoShowIn.make("entry-lock", kind: .lock, room: Self.hall, store: store, context: context, role: .everyday) == nil)
        #expect(AlsoShowIn.make("entry-lock", kind: .garageDoor, room: Self.hall, store: store, context: context, role: .setup) == nil)
    }

    private func shared(_ context: ModelContext) -> [String: [String]] { RoomLightsEditing.shared(RoomLightsEditing.all(in: context)) }

    /// S5, S6: one row, counted in each room that shows it, and dismissing it in one is dismissing it in all.
    @Test func oneRowForAllOfThem() throws {
        let den = LockUpTests.Den(), sharing = ["hall": Set(["entry-lock"])], standard = den.standard
        standard.setRows(den.plans, in: "hall")
        #expect(standard.count(in: "hall", role: .setup) == 2 && standard.count(in: "den", role: .setup) == 0)
        #expect(standard.count(in: "den", sharing: sharing, role: .setup) == 2 && standard.count(in: "den", sharing: sharing, role: .everyday) == 0)
        #expect(standard.count(in: "den", sharing: ["hall": ["other-lock"]], role: .setup) == 0)
        standard.dismiss(try den.plan(.lockUp(.lockNight)))
        standard.setRows(den.plans, in: "hall")
        standard.setDismissed(den.read()?.dismissedRows() ?? [], in: "hall")
        #expect(standard.count(in: "hall", role: .setup) == 1 && standard.count(in: "den", sharing: sharing, role: .setup) == 1)
        #expect(standard.dismissed(in: "den", sharing: sharing).map(\.row) == [.lockUp(.lockNight)] && standard.dismissed(in: "den", sharing: [:]).isEmpty)
        #expect(standard.choices(in: "den") == StandardRoomChoices())
    }

    /// W4: Reset Suggestions is in the menu of a room with only a lock, and of one that only shows another's.
    @Test func resetIsInTheMenu() {
        #expect(StandardRoom.canHaveAnswers(Self.hall) && StandardRoom.canHaveAnswers(Self.den, sharing: ["hall": ["entry-lock"]]))
        #expect(!StandardRoom.canHaveAnswers(Self.den) && !StandardRoom.canHaveAnswers(Self.porch))
    }

    /// As a room's list does after each change.
    private func list(_ den: LockUpTests.Den) {
        den.standard.setRows(den.plans, in: "hall")
        den.standard.setDismissed(den.read()?.dismissedRows() ?? [], in: "hall")
    }

    /// W4, S5: a reset in the lock's own room or in one that shows it brings the same row back in both.
    @Test(arguments: ["hall", "den"]) func aResetBringsItsRowsBack(_ room: String) throws {
        let den = LockUpTests.Den(), standard = den.standard, shown = ["hall": Set(["entry-lock"])], sharing = room == "den" ? shown : [:]
        list(den)
        #expect(!standard.canReset(room, sharing: sharing))
        standard.dismiss(try den.plan(.lockUp(.lockNight)))
        standard.dismiss(try den.plan(.lockUp(.lockLeaving)))
        list(den)
        #expect(standard.count(in: "den", sharing: shown, role: .setup) == 0 && standard.canReset(room, sharing: sharing))
        standard.reset(room, sharing: sharing)
        #expect(standard.dismissed(in: "den", sharing: shown).isEmpty && standard.dismissed(in: "hall", sharing: [:]).isEmpty)
        list(den)
        #expect(den.rows == [.lockUp(.lockNight), .lockUp(.lockLeaving)])
        #expect(standard.count(in: "hall", role: .setup) == 2 && standard.count(in: "den", sharing: shown, role: .setup) == 2)
        #expect(!standard.canReset("hall") && !standard.canReset("den", sharing: shown))
    }

    /// W4: a time picked by hand goes back to the bedtime. The bedroom chosen for every lock in the home stays (L3).
    @Test(arguments: ["hall", "den"]) func aResetForgetsAPickedTime(_ room: String) throws {
        let den = LockUpTests.Den(), standard = den.standard, night = StandardRow.lockUp(.lockNight), sharing = room == "den" ? ["hall": Set(["entry-lock"])] : [:]
        standard.setLockBedroom("bedroom", for: night, in: "hall")
        list(den)
        #expect(!standard.canReset(room, sharing: sharing))
        standard.open(night, in: "hall")
        standard.tweak(night, in: "hall") { $0.time = TimeOfDay(hour: 23, minute: 15) }
        #expect(standard.canReset(room, sharing: sharing))
        standard.reset(room, sharing: sharing)
        #expect(standard.tweaks["hall"]?[night] == nil && standard.opened["hall"] == nil && standard.lockBedroom == "bedroom")
        #expect(!standard.canReset(room, sharing: sharing))
    }

    /// W4, L4: a new bedtime that was dismissed is offered again, and the automation stays as it is.
    @Test(arguments: ["hall", "den"]) func aResetOffersTheNewBedtimeAgain(_ room: String) async throws {
        let den = LockUpTests.Den(), standard = den.standard, sharing = room == "den" ? ["hall": Set(["entry-lock"])] : [:]
        await den.make(try den.plan(.lockUp(.lockNight)))
        let made = try #require(den.made), row = StandardRow.lockTime(made.id), link = standard.choices(in: "hall").lockTimes
        den.bedtimes = [LockBedtime(id: "bedroom", name: "Bedroom", time: TimeOfDay(hour: 22, minute: 0))]
        standard.dismiss(try den.plan(row))
        list(den)
        #expect(!den.rows.contains(row) && standard.canReset(room, sharing: sharing))
        standard.reset(room, sharing: sharing)
        #expect(den.rows.contains(row) && den.made?.draft == made.draft && den.home.saves.count == 1)
        #expect(standard.choices(in: "hall").lockTimes == link && link.count == 1)
    }

    /// S5: only that lock's rows, not the rest of what its own room was told, and not in the middle of a change there.
    @Test func aResetElsewhereLeavesTheRestAlone() throws {
        let den = LockUpTests.Den([Self.lock, LockUpTests.fixture("garage-door", "Garage Door", .garageDoor)]), standard = den.standard, sharing = ["hall": Set(["entry-lock"])]
        for row in [StandardRow.lockUp(.lockNight), .lockUp(.garageNight)] { standard.dismiss(try den.plan(row)) }
        standard.change("hall") { choices in
            choices.dismissed.insert(.dusk)
            choices.leftAlone = ["dark/lamp"]
            choices.locks = ["own": true]
        }
        list(den)
        standard.writing["hall"] = .lockUp(.lockLeaving)
        standard.reset("den", sharing: sharing)
        #expect(!standard.canReset("den", sharing: sharing) && standard.choices(in: "hall").dismissed == [.dusk, .lockNight, .garageNight])
        standard.writing["hall"] = nil
        standard.reset("den", sharing: sharing)
        let kept = standard.choices(in: "hall")
        #expect(kept.dismissed == [.dusk, .garageNight] && kept.leftAlone == ["dark/lamp"] && kept.locks == ["own": true])
        #expect(standard.dismissed["hall"]?.map(\.row) == [.lockUp(.garageNight)])
        // Nothing is left of that lock's to ask about again, though its own room has more.
        #expect(!standard.canReset("den", sharing: sharing) && standard.canReset("hall"))
        #expect(standard.choices(in: "den") == StandardRoomChoices())
    }

    /// S5: on another room's day, once, at its place.
    @Test func anothersAutomationOnTheDay() throws {
        let day = try #require(BedroomTemplateTests.Den().day())
        func listed(_ id: String, _ start: AutomationDraft.Start) -> RoomAutomation {
            SampleHomeStore.automation(AutomationDraft(triggerID: id, name: id, start: start, steps: [.init(channelID: "entry-lock", secured: .locked)]), enabled: true, in: AutomationVocabulary(room: Self.hall))
        }
        let with = day.adding([listed("night", .time(TimeOfDay(hour: 21, minute: 40))), listed("away", .lastPersonLeaves)])
        #expect(with.stops.first { $0.automations.contains { $0.id == "night" } }?.part == .at(21 * 60 + 40) && with.count(of: "night") == 1)
        #expect(with.stops.first { $0.automations.contains { $0.id == "away" } }?.part == .devices && with.count(of: "away") == 1)
        #expect(day.adding([]) == day)
    }
}
