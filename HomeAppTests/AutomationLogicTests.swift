import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// Serialized: `AutomationPause` runs one pause or resume at a time, so its tests can't overlap.
@MainActor @Suite(.serialized)
struct AutomationLogicTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func automation(_ id: String, on: Bool = true, shared: Bool = false) -> RoomAutomation {
        RoomAutomation(id: id, name: id, isEnabled: on, group: .time, whenText: nil, actions: [], alsoElsewhere: shared)
    }

    // MARK: A5 Lights header

    @Test func dotsCountAGroupOnceAndUnreachableLightsUnlit() {
        let group = Device(id: "g", name: "Lamps", kind: .light, reachable: true, unreachableSince: nil,
                           channels: [Channel(id: "l", name: "L", isOn: true, level: 70),
                                      Channel(id: "r", name: "R", isOn: true, level: 70)], memberCount: 2)
        let off = Device(id: "c", name: "Ceiling", kind: .light, reachable: true, unreachableSince: nil,
                         channels: [Channel(id: "c.c", name: "Ceiling", isOn: false, level: nil)])
        let lost = Device(id: "n", name: "Night", kind: .light, reachable: false, unreachableSince: nil,
                          channels: [Channel(id: "n.c", name: "Night", isOn: true, level: 30)])
        #expect(RoomLightsLogic.dots([group, off, lost], SavedState()) == [true, false, false])
        #expect(RoomLightsLogic.isOn([group, off, lost], SavedState()))
        // Only the unreachable light is on: the button is On, not All Off.
        #expect(!RoomLightsLogic.isOn([off, lost], SavedState()))
    }

    // MARK: A12 Pause

    @Test func pauseEnds() {
        let afternoon = date(6, 14)
        #expect(AutomationLogic.pauseEnd(.oneHour, now: afternoon, calendar: calendar) == date(6, 15))
        #expect(AutomationLogic.pauseEnd(.threeHours, now: afternoon, calendar: calendar) == date(6, 17))
        #expect(AutomationLogic.pauseEnd(.tomorrowMorning, now: afternoon, calendar: calendar) == date(7, 7))
        // After midnight, the coming 7 AM is the morning.
        #expect(AutomationLogic.pauseEnd(.tomorrowMorning, now: date(7, 2), calendar: calendar) == date(7, 7))
        #expect(AutomationLogic.pauseEnd(.tomorrowMorning, now: date(7, 7), calendar: calendar) == date(8, 7))
    }

    @Test func pauseTurnsOffOnlyWhatIsOn() {
        let automations = [automation("a"), automation("b", on: false), automation("c")]
        #expect(AutomationLogic.toPause(automations) == ["a", "c"])
    }

    @Test func pausingAgainKeepsEachOnce() {
        #expect(AutomationLogic.paused(existing: ["a", "b"], adding: ["b", "c"]) == ["a", "b", "c"])
    }

    @Test func resumesOnlyOnceThePauseIsOver() {
        #expect(!AutomationLogic.shouldResume(pausedUntil: nil, now: date(6, 14)))
        #expect(!AutomationLogic.shouldResume(pausedUntil: date(6, 15), now: date(6, 14, 59)))
        #expect(AutomationLogic.shouldResume(pausedUntil: date(6, 15), now: date(6, 15)))
        #expect(AutomationLogic.shouldResume(pausedUntil: date(6, 15), now: date(7, 9)))
    }

    @Test func resumeDropsOnlyWhatWasTurnedBackOn() {
        let results: [String: TriggerUpdate] = ["a": .done, "b": .failed, "c": .missing]
        #expect(AutomationLogic.stillPaused(["a", "b", "c", "d"], results: results) == ["b", "c", "d"])
    }

    /// Fix round 1: what's stored is saved before the first automation is turned off, so the app
    /// stopping partway can't leave one off with nothing to turn it back on.
    @Test func thePauseIsSavedBeforeAnythingIsTurnedOff() async throws {
        let store = FakeHomeStore(automations: [automation("a"), automation("b"), automation("c", on: false)])
        store.answers = ["b": .failed]
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        var seen: [(trigger: String, saved: [String], until: Date?)] = []
        store.willSetEnabled = { _, id in
            // A separate context sees only what was saved, not what's pending in the app's.
            let saved = try? ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first
            seen.append((id, saved?.pausedTriggerIDs ?? [], saved?.pausedUntil))
        }

        await AutomationPause.pause(.oneHour, store: store, existing: nil, context: context)

        #expect(seen.map(\.trigger) == ["a", "b"])
        #expect(seen.first?.saved == ["a", "b"])
        #expect(seen.first?.until != nil)
        // Trimmed to what HomeKit turned off, and saved again.
        let saved = try #require(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first)
        #expect(saved.pausedTriggerIDs == ["a"])
        #expect(saved.pausedUntil != nil)
    }

    /// Fix round 1: an automation HomeKit can't find on resume (the home not loaded yet) stays
    /// stored, so a later resume turns it back on.
    @Test func aMissingAutomationStaysPaused() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false), automation("b", on: false)])
        store.answers = ["b": .missing]
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setPause(["a", "b"], until: date(6, 15), roomID: "room", existing: nil, in: context)

        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["b"])
        #expect(saved.pausedUntil == date(6, 15))
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.pausedTriggerIDs == ["b"])

        store.answers = [:]
        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs.isEmpty && saved.pausedUntil == nil)
        #expect(store.room?.automations.allSatisfy(\.isEnabled) == true)
    }

    @Test func pauseAndResumeWithTheSampleHome() async throws {
        let store = SampleHomeStore()
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let roomID = SampleHomeStore.sampleRoomID

        await AutomationPause.pause(.oneHour, store: store, existing: nil, context: context)
        var saved = try #require(RoomLightsEditing.find(roomID, in: try context.fetch(FetchDescriptor<RoomLights>())))
        let id = { (n: Int) in String(format: "00000000-0000-0000-0000-%012d", n) }
        let wasOn = [601, 602, 603, 605, 611, 612, 613, 614, 615].map(id)
        let shared = id(606)
        #expect(Set(saved.pausedTriggerIDs) == Set(wasOn))
        #expect(saved.pausedUntil != nil)
        // Only the shared automation is still on (C4).
        #expect(store.room?.automations.filter(\.isEnabled).map(\.id) == [shared])

        await AutomationPause.resume(store: store, existing: saved, context: context)
        saved = try #require(RoomLightsEditing.find(roomID, in: try context.fetch(FetchDescriptor<RoomLights>())))
        #expect(saved.pausedTriggerIDs.isEmpty)
        #expect(saved.pausedUntil == nil)
        let on = Set(store.room?.automations.filter(\.isEnabled).map(\.id) ?? [])
        // The one that was off before the pause stays off.
        #expect(on == Set(wasOn + [shared]))
    }

    // MARK: C4 Room-only pause

    @Test func anAutomationIsTheRoomsOnlyWhenEveryTargetIsInTheRoom() {
        let room: Set<String> = ["lamp", "fan"]
        #expect(AutomationLogic.isRoomOnly(targets: ["lamp", "fan", "lamp"], room: room))
        // "Leave Home" turning off the lights here and in the kitchen.
        #expect(!AutomationLogic.isRoomOnly(targets: ["lamp", "kitchen"], room: room))
        // An action with no accessory to place (a shortcut) could act anywhere.
        #expect(!AutomationLogic.isRoomOnly(targets: ["lamp", nil], room: room))
    }

    @Test func pauseLeavesSharedAutomationsAlone() {
        let automations = [automation("own"), automation("shared", shared: true), automation("off", on: false),
                           automation("sharedOff", on: false, shared: true)]
        #expect(AutomationLogic.toPause(automations) == ["own"])
        #expect(AutomationLogic.toPause([automation("shared", shared: true)]).isEmpty)
    }

    @Test func pauseAndResumeNeverTouchASharedAutomation() async throws {
        let store = FakeHomeStore(automations: [automation("own"), automation("shared", shared: true),
                                                automation("sharedOff", on: false, shared: true)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext

        await AutomationPause.pause(.oneHour, store: store, existing: nil, context: context)
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(saved.pausedTriggerIDs == ["own"])
        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(store.asked == ["own", "own"])
        #expect(store.room?.automations.map(\.isEnabled) == [true, true, false])
    }

    // MARK: C5 Deleted while paused

    @Test func aDeletedAutomationIsDroppedOnlyOnceTheHomeHasLoaded() {
        #expect(AutomationLogic.existing(["a", "gone"], triggerIDs: nil) == ["a", "gone"])
        #expect(AutomationLogic.existing(["a", "gone"], triggerIDs: ["a", "other"]) == ["a"])
        #expect(AutomationLogic.existing(["gone"], triggerIDs: []).isEmpty)
    }

    @Test func thePausedLineClearsOnceNothingIsLeftToResume() throws {
        let store = FakeHomeStore(automations: [automation("a", on: false)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setPause(["a", "gone"], until: date(6, 15), roomID: "room", existing: nil, in: context)

        // Not loaded yet: missing and not yet loaded look the same, so nothing is dropped.
        AutomationPause.dropDeleted(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["a", "gone"])

        store.triggerIDs = ["a"]
        AutomationPause.dropDeleted(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["a"] && saved.pausedUntil == date(6, 15))
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.pausedTriggerIDs == ["a"])

        // "a" deleted too: nothing left, so the pause ends and the paused line goes.
        store.triggerIDs = []
        AutomationPause.dropDeleted(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs.isEmpty && saved.pausedUntil == nil)
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.pausedUntil == nil)
    }

    @Test func resumeDropsADeletedAutomationOnceTheHomeHasLoaded() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false)])
        store.answers = ["gone": .missing]
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setPause(["a", "gone"], until: date(6, 15), roomID: "room", existing: nil, in: context)

        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["gone"])

        store.triggerIDs = ["a"]
        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs.isEmpty && saved.pausedUntil == nil)
    }

    @Test func savedPauseEditing() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setPause(["a", "b"], until: date(6, 15), roomID: "room", existing: nil, in: context)
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(saved.pausedTriggerIDs == ["a", "b"] && saved.pausedUntil == date(6, 15))

        // Switched by hand in the sheet: the pause no longer turns it back on.
        RoomLightsEditing.forgetPaused("a", existing: saved, in: context)
        #expect(saved.pausedTriggerIDs == ["b"] && saved.pausedUntil == date(6, 15))
        // Saved at once, not at the next autosave.
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.pausedTriggerIDs == ["b"])
        RoomLightsEditing.forgetPaused("b", existing: saved, in: context)
        #expect(saved.pausedTriggerIDs.isEmpty && saved.pausedUntil == nil)

        RoomLightsEditing.setPause([], until: date(6, 15), roomID: "room", existing: saved, in: context)
        #expect(saved.pausedUntil == nil)
    }

    // MARK: A11 Sheet

    @Test func sectionsFollowTheMockupsOrder() {
        func make(_ id: String, _ group: RoomAutomation.Group) -> RoomAutomation {
            RoomAutomation(id: id, name: id, isEnabled: true, group: group, whenText: nil, actions: [])
        }
        let sections = AutomationLogic.sections([make("Z", .time), make("B", .buttons), make("A", .time), make("E", .empty)])
        #expect(sections.map(\.group) == [.empty, .time, .buttons])
        #expect(sections[1].automations.map(\.id) == ["A", "Z"])
    }
}

@MainActor
struct RoomChoicesEditingTests {
    private let container = HomeData.container(inMemory: true)
    private var context: ModelContext { container.mainContext }

    @Test func hideAndUnhide() throws {
        RoomLightsEditing.setHidden(["a", "b"], true, roomID: "room", existing: nil, in: context)
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(RoomLightsEditing.choices(of: saved).hiddenChannelIDs == ["a", "b"])
        RoomLightsEditing.setHidden(["a"], false, roomID: "room", existing: saved, in: context)
        #expect(saved.hiddenChannelIDs == ["b"])
        RoomLightsEditing.setHidden(["b"], true, roomID: "room", existing: saved, in: context)
        #expect(saved.hiddenChannelIDs == ["b"])
    }

    @Test func fanAndPinnedChoices() throws {
        RoomLightsEditing.setFan("plug", true, roomID: "room", existing: nil, in: context)
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        RoomLightsEditing.setPinned("vacuum", true, roomID: "room", existing: saved, in: context)
        #expect(RoomLightsEditing.choices(of: saved) == RoomChoices(fanChannelIDs: ["plug"], pinnedSceneIDs: ["vacuum"]))
        RoomLightsEditing.setFan("plug", false, roomID: "room", existing: saved, in: context)
        RoomLightsEditing.setPinned("vacuum", false, roomID: "room", existing: saved, in: context)
        #expect(RoomLightsEditing.choices(of: saved) == RoomChoices())
        #expect(try context.fetch(FetchDescriptor<RoomLights>()).count == 1)
    }

    /// C3: "Use Vacuum Symbol" marks only a pinned scene, and unpinning clears it.
    @Test func vacuumSymbolByHand() throws {
        RoomLightsEditing.setVacuum("vacuum", true, roomID: "room", existing: nil, in: context)
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        // Not pinned: never marked.
        #expect(saved.vacuumSceneIDs.isEmpty)

        RoomLightsEditing.setPinned("vacuum", true, roomID: "room", existing: saved, in: context)
        RoomLightsEditing.setPinned("reading", true, roomID: "room", existing: saved, in: context)
        RoomLightsEditing.setVacuum("vacuum", true, roomID: "room", existing: saved, in: context)
        RoomLightsEditing.setVacuum("vacuum", true, roomID: "room", existing: saved, in: context)
        var choices = RoomLightsEditing.choices(of: saved)
        #expect(saved.vacuumSceneIDs == ["vacuum"])
        #expect(choices.isVacuum("vacuum") && !choices.isVacuum("reading"))
        #expect(RoomScene(id: "vacuum", name: "Vacuum", kind: .other).systemImage(isVacuum: choices.isVacuum("vacuum"))
                    == "robotic.vacuum.fill")
        #expect(RoomScene(id: "reading", name: "Reading", kind: .other).systemImage(isVacuum: choices.isVacuum("reading"))
                    == "house.fill")

        RoomLightsEditing.setVacuum("vacuum", false, roomID: "room", existing: saved, in: context)
        #expect(saved.vacuumSceneIDs.isEmpty)
        RoomLightsEditing.setVacuum("vacuum", true, roomID: "room", existing: saved, in: context)
        RoomLightsEditing.setPinned("vacuum", false, roomID: "room", existing: saved, in: context)
        choices = RoomLightsEditing.choices(of: saved)
        #expect(saved.vacuumSceneIDs.isEmpty && !choices.isVacuum("vacuum"))
        // Pinned again, it starts unmarked.
        RoomLightsEditing.setPinned("vacuum", true, roomID: "room", existing: saved, in: context)
        #expect(!RoomLightsEditing.choices(of: saved).isVacuum("vacuum"))
    }

    /// C3: a scene's name never makes it a vacuum's.
    @Test func noNameRules() {
        let marked = RoomChoices(pinnedSceneIDs: ["s"], vacuumSceneIDs: ["s"])
        #expect(!RoomChoices().isVacuum("Vacuum"))
        #expect(RoomScene(id: "v", name: "Vacuum", kind: .other).systemImage(isVacuum: RoomChoices().isVacuum("v")) == "house.fill")
        #expect(marked.isVacuum("s"))
        // A stored mark without the pin (from outside the menus) doesn't count.
        #expect(!RoomChoices(vacuumSceneIDs: ["s"]).isVacuum("s"))
    }

    /// C1: the marker's old UserDefaults key is removed on launch.
    @Test func theMarkersStoredWritesAreRemoved() throws {
        let suite = "StaleDefaultsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["x": 1.0], forKey: "lastWrites")
        defaults.set("Office", forKey: "room")
        StaleDefaults.remove(from: defaults)
        #expect(defaults.object(forKey: "lastWrites") == nil)
        #expect(defaults.string(forKey: "room") == "Office")
    }
}
