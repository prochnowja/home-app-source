import Foundation
import SwiftData
import Testing
import UIKit
@testable import HomeApp

/// 34 - Automation Icons and Play, Pause, Stop. Serialized: `AutomationPause` runs one operation
/// per room and per automation at a time, so its tests can't overlap.
@MainActor @Suite(.serialized)
struct AutomationControlsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func automation(_ id: String, on: Bool = true, shared: Bool = false, group: RoomAutomation.Group = .time) -> RoomAutomation {
        RoomAutomation(id: id, name: id, isEnabled: on, group: group, whenText: nil, actions: [], alsoElsewhere: shared)
    }

    private func state(_ id: String, _ store: FakeHomeStore, _ saved: RoomLights?) -> AutomationState? {
        store.room?.automations.first { $0.id == id }.map {
            AutomationLogic.state(of: $0, pauses: RoomLightsEditing.pauses(of: saved))
        }
    }

    // MARK: A2 Play, Pause, Stop

    @Test func theStateIsOnOrAStoredPauseOrStopped() {
        let pauses = AutomationPauses(roomTriggerIDs: ["room"], roomUntil: date(19, 15), triggers: ["own": date(20, 7)])
        #expect(AutomationLogic.state(of: automation("on"), pauses: pauses) == .running)
        #expect(AutomationLogic.state(of: automation("own", on: false), pauses: pauses) == .paused(until: date(20, 7)))
        #expect(AutomationLogic.state(of: automation("room", on: false), pauses: pauses) == .paused(until: date(19, 15)))
        // Off in Apple Home, nothing stored: Stop.
        #expect(AutomationLogic.state(of: automation("off", on: false), pauses: pauses) == .stopped)
        // On again in Apple Home while paused: Play.
        #expect(AutomationLogic.state(of: automation("own"), pauses: pauses) == .running)
    }

    @Test func pauseStoresItsEndAndTurnsItOffOnce() async throws {
        let store = FakeHomeStore(automations: [automation("a"), automation("b")])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let now = date(19, 14)
        var savedFirst: [String] = []
        store.willSetEnabled = { _, _ in
            // Stored and saved before HomeKit is asked.
            savedFirst = (try? ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.triggerPauses) ?? []
        }

        let result = await AutomationPause.pause(try #require(store.room?.automations[0]), .oneHour, now: now, store: store,
                                                 existing: nil, context: context)
        #expect(result == .done)
        #expect(store.asked == ["a"])
        #expect(savedFirst == [AutomationLogic.encodePause("a", until: date(19, 15))])
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        #expect(state("a", store, saved) == .paused(until: date(19, 15)))
        #expect(state("b", store, saved) == .running)
    }

    @Test func stopTurnsItOffWithNothingStored() async throws {
        let store = FakeHomeStore(automations: [automation("a")])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        await AutomationPause.stop(try #require(store.room?.automations[0]), store: store, existing: nil, context: context)
        #expect(store.asked == ["a"])
        #expect(try context.fetch(FetchDescriptor<RoomLights>()).isEmpty)
        #expect(state("a", store, nil) == .stopped)
    }

    @Test func playOrStopOnAPausedOneClearsItsPause() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false), automation("b", on: false)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setTriggerPause("a", until: date(19, 15), roomID: "room", existing: nil, in: context)
        RoomLightsEditing.setTriggerPause("b", until: date(19, 17), roomID: "room", existing: saved, in: context)

        await AutomationPause.play(try #require(store.room?.automations[0]), store: store, existing: saved, context: context)
        #expect(state("a", store, saved) == .running)
        #expect(AutomationLogic.decodePauses(saved.triggerPauses) == ["b": date(19, 17)])

        await AutomationPause.stop(try #require(store.room?.automations[1]), store: store, existing: saved, context: context)
        #expect(state("b", store, saved) == .stopped)
        #expect(saved.triggerPauses.isEmpty)
        #expect(store.asked == ["a", "b"])
    }

    /// A row paused by Pause All: Play or Stop takes it out of the room's pause.
    @Test func playOrStopOnARoomPausedOneTakesItOutOfThePause() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false), automation("b", on: false), automation("c", on: false)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setPause(["a", "b", "c"], until: date(19, 15), roomID: "room", existing: nil, in: context)
        #expect(state("a", store, saved) == .paused(until: date(19, 15)))

        await AutomationPause.play(try #require(store.room?.automations[0]), store: store, existing: saved, context: context)
        await AutomationPause.stop(try #require(store.room?.automations[1]), store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["c"] && saved.pausedUntil == date(19, 15))
        #expect(state("a", store, saved) == .running)
        #expect(state("b", store, saved) == .stopped)
        #expect(state("c", store, saved) == .paused(until: date(19, 15)))
    }

    /// HomeKit refuses: nothing stored changes, so the row shows what it was.
    @Test func aRefusedWriteLeavesItAsItWas() async throws {
        let store = FakeHomeStore(automations: [automation("on"), automation("paused", on: false)])
        store.answers = ["on": .failed, "paused": .failed]
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setTriggerPause("paused", until: date(19, 15), roomID: "room", existing: nil, in: context)
        let running = try #require(store.room?.automations[0])
        let paused = try #require(store.room?.automations[1])

        #expect(await AutomationPause.pause(running, .threeHours, store: store, existing: saved, context: context) == .failed)
        #expect(state("on", store, saved) == .running)
        #expect(await AutomationPause.stop(running, store: store, existing: saved, context: context) == .failed)
        #expect(state("on", store, saved) == .running)
        #expect(await AutomationPause.play(paused, store: store, existing: saved, context: context) == .failed)
        #expect(await AutomationPause.stop(paused, store: store, existing: saved, context: context) == .failed)
        #expect(state("paused", store, saved) == .paused(until: date(19, 15)))
        #expect(AutomationLogic.decodePauses(saved.triggerPauses) == ["paused": date(19, 15)])
        // One write each.
        #expect(store.asked == ["on", "on", "paused", "paused"])
    }

    @Test func storedPausesReadBackAndSkipWhatCantBeRead() {
        let entries = [AutomationLogic.encodePause("A-1", until: date(19, 15)), "broken", " 12", "B-2 soon",
                       AutomationLogic.encodePause("C-3", until: date(20, 7))]
        #expect(AutomationLogic.decodePauses(entries) == ["A-1": date(19, 15), "C-3": date(20, 7)])
        let again = AutomationLogic.settingPause(entries, triggerID: "A-1", until: date(19, 17))
        #expect(AutomationLogic.decodePauses(again) == ["A-1": date(19, 17), "C-3": date(20, 7)])
        #expect(AutomationLogic.decodePauses(AutomationLogic.settingPause(again, triggerID: "C-3", until: nil)) == ["A-1": date(19, 17)])
    }

    // MARK: A4 Resume at each end

    @Test func eachPauseResumesAtItsOwnEnd() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false), automation("b", on: false), automation("c", on: false)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setTriggerPause("a", until: date(19, 15), roomID: "room", existing: nil, in: context)
        RoomLightsEditing.setTriggerPause("b", until: date(19, 17), roomID: "room", existing: saved, in: context)
        #expect(AutomationLogic.resumeTimes(RoomLightsEditing.pauses(of: saved)).sorted() == [date(19, 15), date(19, 17)])

        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 14, 59))
        #expect(store.asked.isEmpty)

        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 16))
        #expect(store.asked == ["a"])
        #expect(state("a", store, saved) == .running)
        #expect(state("b", store, saved) == .paused(until: date(19, 17)))
        #expect(state("c", store, saved) == .stopped)

        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 17))
        #expect(store.asked == ["a", "b"])
        #expect(state("b", store, saved) == .running)
        #expect(saved.triggerPauses.isEmpty)
        #expect(state("c", store, saved) == .stopped)
    }

    @Test func theRoomsPauseAndOneAutomationsResumeTogetherWhenBothAreDue() async throws {
        let store = FakeHomeStore(automations: [automation("room", on: false), automation("own", on: false)], roomID: "both-due")
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setPause(["room"], until: date(19, 15), roomID: "both-due", existing: nil, in: context)
        RoomLightsEditing.setTriggerPause("own", until: date(19, 16), roomID: "both-due", existing: saved, in: context)

        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 15, 30))
        #expect(store.asked == ["room"])
        #expect(saved.pausedTriggerIDs.isEmpty && saved.pausedUntil == nil)
        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 16))
        #expect(store.room?.automations.allSatisfy(\.isEnabled) == true)
        #expect(RoomLightsEditing.pauses(of: saved).isEmpty)
    }

    @Test func oneHomeKitDidntTurnOnStaysToTryAgain() async throws {
        let store = FakeHomeStore(automations: [automation("a", on: false), automation("b", on: false)])
        store.answers = ["b": .failed]
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setTriggerPause("a", until: date(19, 15), roomID: "room", existing: nil, in: context)
        RoomLightsEditing.setTriggerPause("b", until: date(19, 15), roomID: "room", existing: saved, in: context)

        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 15))
        #expect(AutomationLogic.decodePauses(saved.triggerPauses) == ["b": date(19, 15)])
        store.answers = [:]
        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 20))
        #expect(saved.triggerPauses.isEmpty)
    }

    @Test func aPauseSurvivesRelaunch() async throws {
        let folder = URL.temporaryDirectory.appending(path: "pauses-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "home.store")
        let store = FakeHomeStore(automations: [automation("a"), automation("b")])
        do {
            let container = HomeData.container(url: url)
            let context = container.mainContext
            await AutomationPause.pause(try #require(store.room?.automations[0]), .oneHour, now: date(19, 14), store: store,
                                        existing: nil, context: context)
            let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
            await AutomationPause.pause(try #require(store.room?.automations[1]), .tomorrowMorning, now: date(19, 14), store: store,
                                        existing: saved, context: context)
        }
        let container = HomeData.container(url: url)
        let context = container.mainContext
        let saved = try #require(try context.fetch(FetchDescriptor<RoomLights>()).first)
        let ends = AutomationLogic.decodePauses(saved.triggerPauses)
        #expect(ends["a"] == date(19, 15))
        #expect(ends["b"] == AutomationLogic.pauseEnd(.tomorrowMorning, now: date(19, 14)))
        await AutomationPause.resumeDue(store: store, existing: saved, context: context, now: date(19, 15))
        #expect(state("a", store, saved) == .running)
    }

    @Test func aDeletedAutomationsPauseIsDroppedOnceTheHomeHasLoaded() throws {
        let store = FakeHomeStore(automations: [automation("a", on: false)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let saved = RoomLightsEditing.setTriggerPause("a", until: date(19, 15), roomID: "room", existing: nil, in: context)
        RoomLightsEditing.setTriggerPause("gone", until: date(19, 16), roomID: "room", existing: saved, in: context)

        AutomationPause.dropDeleted(store: store, existing: saved, context: context)
        #expect(AutomationLogic.decodePauses(saved.triggerPauses).count == 2)
        store.triggerIDs = ["a"]
        AutomationPause.dropDeleted(store: store, existing: saved, context: context)
        #expect(AutomationLogic.decodePauses(saved.triggerPauses) == ["a": date(19, 15)])
        #expect(try ModelContext(container).fetch(FetchDescriptor<RoomLights>()).first?.triggerPauses.count == 1)
    }

    // MARK: A shared automation, listed in several rooms (fix round 1)

    /// Paused in room A: room B shows it paused until the same time. Stop in B clears A's entry,
    /// so nothing turns it back on at the end.
    @Test func aSharedAutomationsPauseShowsInEveryRoomAndStopInAnyClearsIt() async throws {
        let store = FakeHomeStore(automations: [automation("shared", shared: true)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let roomB = RoomLightsEditing.setPause([], until: nil, roomID: "B", existing: nil, in: context)

        store.room?.id = "A"
        await AutomationPause.pause(try #require(store.room?.automations.first), .oneHour, now: date(19, 14), store: store,
                                    existing: nil, context: context)
        let all = RoomLightsEditing.all(in: context)
        let roomA = try #require(RoomLightsEditing.find("A", in: all))
        let shared = try #require(store.room?.automations.first)
        #expect(AutomationLogic.state(of: shared, pauses: RoomLightsEditing.pauses(of: roomB, all: all)) == .paused(until: date(19, 15)))
        #expect(AutomationLogic.state(of: shared, pauses: RoomLightsEditing.pauses(of: roomA, all: all)) == .paused(until: date(19, 15)))
        #expect(roomB.triggerPauses.isEmpty)

        store.room?.id = "B"
        await AutomationPause.stop(shared, store: store, existing: roomB, context: context)
        #expect(roomA.triggerPauses.isEmpty && roomB.triggerPauses.isEmpty)
        let after = RoomLightsEditing.all(in: context)
        let stopped = try #require(store.room?.automations.first)
        #expect(AutomationLogic.state(of: stopped, pauses: RoomLightsEditing.pauses(of: roomA, all: after)) == .stopped)
        #expect(AutomationLogic.state(of: stopped, pauses: RoomLightsEditing.pauses(of: roomB, all: after)) == .stopped)

        // Past the end time, nothing turns it back on.
        await AutomationPause.resumeDue(store: store, existing: roomA, context: context, now: date(19, 16))
        await AutomationPause.resumeDue(store: store, existing: roomB, context: context, now: date(19, 16))
        #expect(store.asked == ["shared", "shared"])
        #expect(store.room?.automations.first?.isEnabled == false)
    }

    /// Paused again from another room (turned on in Apple Home meanwhile): stored once, in the
    /// room it was paused from; Play from the first room clears it there too.
    @Test func aSharedAutomationsPauseIsStoredOnceAndPlayAnywhereClearsIt() async throws {
        let store = FakeHomeStore(automations: [automation("shared", shared: true)])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        store.room?.id = "A"
        await AutomationPause.pause(try #require(store.room?.automations.first), .oneHour, now: date(19, 14), store: store,
                                    existing: nil, context: context)
        let roomA = try #require(RoomLightsEditing.find("A", in: RoomLightsEditing.all(in: context)))
        store.room?.automations[0].isEnabled = true

        store.room?.id = "B"
        await AutomationPause.pause(try #require(store.room?.automations.first), .threeHours, now: date(19, 14), store: store,
                                    existing: nil, context: context)
        let roomB = try #require(RoomLightsEditing.find("B", in: RoomLightsEditing.all(in: context)))
        #expect(roomA.triggerPauses.isEmpty)
        #expect(AutomationLogic.decodePauses(roomB.triggerPauses) == ["shared": date(19, 17)])

        store.room?.id = "A"
        await AutomationPause.play(try #require(store.room?.automations.first), store: store, existing: roomA, context: context)
        #expect(roomA.triggerPauses.isEmpty && roomB.triggerPauses.isEmpty)
        #expect(store.room?.automations.first?.isEnabled == true)
    }

    // MARK: A5 Pause All

    @Test func pauseAllIsOffWhileNothingOfTheRoomsOwnRuns() {
        #expect(AutomationLogic.toPause([automation("a", on: false), automation("shared", shared: true)]).isEmpty)
        #expect(AutomationLogic.toPause([automation("a"), automation("shared", shared: true)]) == ["a"])
    }

    @Test func pauseAllLeavesSharedAndStoppedOnesAndTakesOverOwnPauses() async throws {
        let store = FakeHomeStore(automations: [automation("own"), automation("shared", shared: true),
                                                automation("stopped", on: false), automation("again")])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        // Paused on its own, then turned on again in Apple Home.
        let saved = RoomLightsEditing.setTriggerPause("again", until: date(19, 15), roomID: "room", existing: nil, in: context)

        await AutomationPause.pause(.threeHours, store: store, existing: saved, context: context)
        #expect(saved.pausedTriggerIDs == ["own", "again"])
        #expect(saved.triggerPauses.isEmpty)
        #expect(store.asked == ["own", "again"])
        #expect(state("shared", store, saved) == .running)
        #expect(state("stopped", store, saved) == .stopped)

        await AutomationPause.resume(store: store, existing: saved, context: context)
        #expect(state("own", store, saved) == .running && state("again", store, saved) == .running)
        #expect(state("stopped", store, saved) == .stopped)
    }

    // MARK: A6 Icons

    @Test func everyOfferedIconIsInTheSDK() {
        for symbol in AutomationIcons.options + RoomAutomation.Group.allCases.map(\.systemImage) {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
        }
        for kind in AutomationState.Kind.allCases {
            #expect(UIImage(systemName: kind.symbol) != nil, "\(kind.symbol) isn't in the SDK")
        }
        #expect(AutomationIcons.groups.map(\.title) == ["People and Time", "Devices", "Other"])
        #expect(Set(AutomationIcons.options).count == AutomationIcons.options.count)
        // Every offered icon and every kind's default has a VoiceOver name, not its symbol's.
        for symbol in AutomationIcons.options + RoomAutomation.Group.allCases.map(\.systemImage) {
            #expect(AutomationIcons.label(symbol) != symbol, "\(symbol) has no VoiceOver name")
        }
        #expect(AutomationIcons.label("figure.walk.departure") == "Leaving")
    }

    @Test func anIconIsChosenKeptAndPutBackToDefault() throws {
        let name = "automation-icons-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let sunset = automation("sunset", group: .time)

        let icons = AutomationIcons(defaults: defaults)
        #expect(icons.symbol(for: sunset) == "clock")
        icons.set("sunset", for: "sunset")
        #expect(icons.symbol(for: sunset) == "sunset")
        // Kept across launches.
        #expect(AutomationIcons(defaults: defaults).symbol(for: sunset) == "sunset")
        #expect(defaults.dictionary(forKey: AutomationIcons.choicesKey) as? [String: String] == ["sunset": "sunset"])

        // Use Default.
        icons.set(nil, for: "sunset")
        #expect(icons.chosen(for: "sunset") == nil)
        #expect(AutomationIcons(defaults: defaults).symbol(for: sunset) == "clock")
    }

    @Test func aDeletedAutomationsIconIsDropped() throws {
        let name = "automation-icons-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let icons = AutomationIcons(defaults: defaults)
        icons.set("bell", for: "kept")
        icons.set("car", for: "gone")
        icons.dropDeleted(keeping: nil)
        #expect(icons.choices.count == 2)
        icons.dropDeleted(keeping: ["kept", "other"])
        #expect(icons.choices == ["kept": "bell"])
        #expect(AutomationIcons(defaults: defaults).choices == ["kept": "bell"])
    }
}
