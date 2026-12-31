import Foundation
import Testing
@testable import HomeApp

/// 17c - Purifier Actions: an automation's purifier speed goes to HomeKit with no Active = 1 and
/// no Manual beside it, any save takes out ones left from before, and the launch cleanup finds
/// the same ones. Made-up sample IDs only.
@MainActor
struct PurifierActionsTests {
    private typealias S = SampleHomeStore
    private let purifiers: Set<String> = [S.purifierID]
    private func draft(_ steps: [AutomationDraft.Step]) -> AutomationDraft {
        AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)), steps: steps)
    }

    // MARK: What a save writes

    @Test func aNewSpeedStepWritesTheSpeedAlone() {
        for mode in [PurifierMode.manual, nil] as [PurifierMode?] {
            let plan = AutomationMapping.plan(for: draft([.init(channelID: S.purifierID, on: true, level: 10, mode: mode)]),
                                              purifiers: purifiers)
            #expect(plan.writes == [.init(channelID: S.purifierID, field: .level, value: 10)])
        }
    }

    @Test func autoAndKeepCurrentSpeedStillSetTheirMode() {
        let auto = AutomationMapping.plan(for: draft([.init(channelID: S.purifierID, on: true, mode: .auto)]), purifiers: purifiers)
        #expect(auto.writes == [.init(channelID: S.purifierID, field: .mode, value: 1), .init(channelID: S.purifierID, field: .power, value: 1)])
        // Manual with no speed (Keep Current Speed): nothing else says Manual, so it stays.
        let keep = AutomationMapping.plan(for: draft([.init(channelID: S.purifierID, on: true, mode: .manual)]), purifiers: purifiers)
        #expect(keep.writes == [.init(channelID: S.purifierID, field: .mode, value: 0), .init(channelID: S.purifierID, field: .power, value: 1)])
    }

    @Test func aStepMadeHereReadsBackTheSame() {
        let step = AutomationDraft.Step(channelID: S.purifierID, on: true, level: 30, mode: .manual)
        let plan = AutomationMapping.plan(for: draft([step]), purifiers: purifiers)
        #expect(AutomationMapping.draft(from: plan, triggerID: "t", purifiers: purifiers, purifierModes: purifiers).steps == [step])
        // A speed-only purifier has no mode to read.
        let bare = AutomationDraft.Step(channelID: S.purifierID, on: true, level: 30)
        #expect(AutomationMapping.draft(from: plan, triggerID: "t", purifiers: purifiers).steps == [bare])
    }

    @Test func anyOwnedSaveTakesOutStaleActiveAndManualEvenWithNoOtherChange() {
        // As HomeKit holds one saved before 17b: Manual, speed and Active = 1.
        var old = TriggerPlan(name: "Air")
        old.events = [.calendar(TimeOfDay(hour: 9, minute: 0))]
        old.writes = [.init(channelID: S.purifierID, field: .mode, value: 0), .init(channelID: S.purifierID, field: .level, value: 10),
                      .init(channelID: S.purifierID, field: .power, value: 1)]
        let read = AutomationMapping.draft(from: old, triggerID: "t", purifiers: purifiers, purifierModes: purifiers)
        #expect(read.steps == [.init(channelID: S.purifierID, on: true, level: 10, mode: .manual)])
        let again = AutomationMapping.plan(for: read, purifiers: purifiers)
        // The update compares writes exactly for a set it may change, so this counts as a change...
        #expect(Set(again.writes) != Set(old.writes))
        #expect(again.writes == [.init(channelID: S.purifierID, field: .level, value: 10)])
        // ...and the stale ones are exactly what goes.
        #expect(AutomationMapping.stalePurifierWrites(old, purifiers: purifiers) == Set(old.writes).subtracting(again.writes))
        // A locked scene isn't refused for it.
        #expect(ActionSetOwnership.unappliedChange(from: old, to: again, isTimer: false, ownsActions: false, hasActionSet: true,
                                                   purifiers: purifiers) == nil)
        // Saved once more, nothing changes.
        let after = AutomationMapping.draft(from: again, triggerID: "t", purifiers: purifiers, purifierModes: purifiers)
        #expect(Set(AutomationMapping.plan(for: after, purifiers: purifiers).writes) == Set(again.writes))
    }

    @Test func aLightsLevelAndPowerAreNeverStale() {
        var plan = TriggerPlan(name: "Lamp")
        plan.writes = [.init(channelID: S.leftLampID, field: .level, value: 10), .init(channelID: S.leftLampID, field: .power, value: 1)]
        #expect(AutomationMapping.stalePurifierWrites(plan, purifiers: purifiers).isEmpty)
    }

    // MARK: The launch cleanup

    private func action(_ id: String, _ kind: PurifierActionCleanup.Kind, _ value: Double, service: String = "p") -> PurifierActionCleanup.Action {
        .init(id: id, serviceID: service, kind: kind, value: value)
    }

    @Test func cleanupTakesOutActiveAndManualBesideASpeed() {
        let set = [action("a", .active, 1), action("m", .mode, 0), action("s", .speed, 10), action("l", .other, 1)]
        #expect(PurifierActionCleanup.stale(set, purifiers: ["p"]) == ["a", "m"])
    }

    @Test func cleanupLeavesOffAutoNoSpeedAndOtherDevices() {
        #expect(PurifierActionCleanup.stale([action("a", .active, 0), action("s", .speed, 10)], purifiers: ["p"]).isEmpty, "off")
        #expect(PurifierActionCleanup.stale([action("m", .mode, 1), action("s", .speed, 10)], purifiers: ["p"]).isEmpty, "Auto")
        #expect(PurifierActionCleanup.stale([action("a", .active, 1), action("m", .mode, 1), action("s", .speed, 10)],
                                            purifiers: ["p"]).isEmpty, "Auto with a speed keeps its Active")
        #expect(PurifierActionCleanup.stale([action("a", .active, 1), action("m", .mode, 0)], purifiers: ["p"]).isEmpty, "no speed")
        #expect(PurifierActionCleanup.stale([action("a", .active, 1), action("s", .speed, 0)], purifiers: ["p"]).isEmpty, "speed 0")
        #expect(PurifierActionCleanup.stale([action("a", .active, 1), action("s", .speed, 10)], purifiers: ["other"]).isEmpty,
                "not a purifier")
        // Another purifier's speed doesn't make this one's Active stale.
        #expect(PurifierActionCleanup.stale([action("a", .active, 1, service: "q"), action("s", .speed, 10)], purifiers: ["p", "q"]).isEmpty)
    }

    @Test func theUndoLogKeepsWhatWasTakenOut() throws {
        let defaults = try #require(UserDefaults(suiteName: "PurifierActionsTests"))
        defer { defaults.removePersistentDomain(forName: "PurifierActionsTests") }
        #expect(PurifierActionCleanup.loadLog(defaults).isEmpty)
        let removed = PurifierActionCleanup.Removed(setID: "set", setName: "Air Actions", characteristicID: "a",
                                                    serviceName: "Purifier", kind: .active, value: 1)
        PurifierActionCleanup.saveLog([removed], defaults)
        #expect(PurifierActionCleanup.loadLog(defaults) == [removed])
        #expect(PurifierActionCleanup.line(removed) == "Air Actions: took out Purifier's Active = 1")
        PurifierActionCleanup.saveLog([], defaults)
        #expect(defaults.data(forKey: PurifierActionCleanup.logKey) == nil)
    }
}
