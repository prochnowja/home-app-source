import Foundation
import Testing
@testable import HomeApp

/// 17b - Purifier Speed Writes: a Matter purifier takes `Active` = 1 as "on, high", so a speed
/// never has `Active` after it, from the room view or from an automation. Made-up sample IDs only.
@MainActor
struct PurifierSpeedWriteTests {
    private typealias S = SampleHomeStore
    private let purifiers: Set<String> = [S.purifierID]
    private func draft(_ steps: [AutomationDraft.Step]) -> AutomationDraft {
        AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)), steps: steps)
    }

    // MARK: The room view's writes

    @Test func aSpeedWhenItsOnInManualWritesOnlyTheSpeed() {
        let write = PurifierLogic.speedWrite(channelID: "p", level: 10, mode: .manual)
        #expect(PurifierLogic.writeOrder(write, isActive: true) == [.speed(10)])
    }

    @Test func aSpeedWhenItsOnInAutoWritesManualThenTheSpeedWithoutActive() {
        let write = PurifierLogic.speedWrite(channelID: "p", level: 10, mode: .auto)
        #expect(PurifierLogic.writeOrder(write, isActive: true) == [.mode(.manual), .speed(10)])
    }

    @Test func aSpeedWhenItsOffWritesActiveFirstThenTheSpeed() {
        let manual = PurifierLogic.speedWrite(channelID: "p", level: 50, mode: .manual)
        #expect(PurifierLogic.writeOrder(manual, isActive: false) == [.active(true), .speed(50)])
        let auto = PurifierLogic.speedWrite(channelID: "p", level: 50, mode: .auto)
        #expect(PurifierLogic.writeOrder(auto, isActive: false) == [.active(true), .mode(.manual), .speed(50)])
        // Not read yet: as if off, so Active still goes before the speed.
        #expect(PurifierLogic.writeOrder(manual, isActive: nil) == [.active(true), .speed(50)])
    }

    @Test func activeNeverGoesAfterTheSpeed() {
        for mode in [PurifierMode.auto, .manual, nil] as [PurifierMode?] {
            for isActive in [true, false, nil] as [Bool?] {
                let order = PurifierLogic.writeOrder(PurifierLogic.speedWrite(channelID: "p", level: 30, mode: mode),
                                                     isActive: isActive)
                #expect(order.last == .speed(30))
            }
        }
    }

    @Test func powerModeLockAndFilterWritesKeepTheirOwnValues() {
        #expect(PurifierLogic.writeOrder(ChannelWrite(channelID: "p", on: false), isActive: true) == [.active(false)])
        #expect(PurifierLogic.writeOrder(ChannelWrite(channelID: "p", on: true), isActive: false) == [.active(true)])
        #expect(PurifierLogic.writeOrder(ChannelWrite(channelID: "p", on: true), isActive: true).isEmpty, "already on")
        #expect(PurifierLogic.writeOrder(PurifierLogic.modeWrite(channelID: "p", mode: .auto), isActive: true) == [.mode(.auto)])
        #expect(PurifierLogic.writeOrder(ChannelWrite(channelID: "p", childLock: true), isActive: true) == [.childLock(true)])
        #expect(PurifierLogic.writeOrder(ChannelWrite(channelID: "p", resetFilter: true), isActive: true) == [.resetFilter])
    }

    @Test func thePurifierIsReadAgainAfterItSettles() {
        #expect(HomeKitStore.settleDelay == .seconds(2))
    }

    // MARK: Automations

    @Test func anOnStepWithASpeedSavesNoPowerForAPurifier() {
        let manual = draft([.init(channelID: S.purifierID, on: true, level: 10, mode: .manual)])
        // 17c: nor Manual beside the speed, which HomeKit could run after it.
        #expect(AutomationMapping.plan(for: manual, purifiers: purifiers).writes
                == [.init(channelID: S.purifierID, field: .level, value: 10)])
        // No mode on the step: the speed alone.
        let speedOnly = draft([.init(channelID: S.purifierID, on: true, level: 40)])
        #expect(AutomationMapping.plan(for: speedOnly, purifiers: purifiers).writes
                == [.init(channelID: S.purifierID, field: .level, value: 40)])
        // Auto has no speed, so it still turns it on.
        let auto = draft([.init(channelID: S.purifierID, on: true, mode: .auto)])
        #expect(AutomationMapping.plan(for: auto, purifiers: purifiers).writes
                == [.init(channelID: S.purifierID, field: .mode, value: 1), .init(channelID: S.purifierID, field: .power, value: 1)])
    }

    @Test func anOffStepStillSavesPowerOff() {
        let off = draft([.init(channelID: S.purifierID, on: false)])
        #expect(AutomationMapping.plan(for: off, purifiers: purifiers).writes == [.init(channelID: S.purifierID, field: .power, value: 0)])
    }

    @Test func aSpeedOnlyActionSetReadsBackAsOnAtThatSpeed() {
        let step = AutomationDraft.Step(channelID: S.purifierID, on: true, level: 10, mode: .manual)
        let plan = AutomationMapping.plan(for: draft([step]), purifiers: purifiers)
        let read = AutomationMapping.draft(from: plan, triggerID: "t", purifiers: purifiers, purifierModes: purifiers)
        #expect(read.steps == [step], "a speed with no mode reads as Manual on a purifier with Auto / Manual")
        // As HomeKit returns it: the speed alone, in any order.
        var bare = TriggerPlan(name: "Air")
        bare.events = [.calendar(TimeOfDay(hour: 9, minute: 0))]
        bare.writes = [.init(channelID: S.purifierID, field: .level, value: 40)]
        #expect(AutomationMapping.draft(from: bare, triggerID: "t", purifiers: purifiers).steps
                == [.init(channelID: S.purifierID, on: true, level: 40)])
    }

    @Test func anAutomationSavedBeforeStillReadsTheSameAndIsntChangedByASaveThatChangesNothing() {
        // Saved before 17b: mode, speed, then Active = 1.
        var old = TriggerPlan(name: "Air")
        old.events = [.calendar(TimeOfDay(hour: 9, minute: 0))]
        old.writes = [.init(channelID: S.purifierID, field: .mode, value: 0), .init(channelID: S.purifierID, field: .level, value: 75),
                      .init(channelID: S.purifierID, field: .power, value: 1)]
        let read = AutomationMapping.draft(from: old, triggerID: "t", purifiers: purifiers)
        #expect(read.steps == [.init(channelID: S.purifierID, on: true, level: 75, mode: .manual)])
        #expect(read == AutomationMapping.draft(from: old, triggerID: "t"), "the same as before 17b")
        // Saved again unchanged: not a change of actions, so its Active stays and a locked scene isn't refused.
        let again = AutomationMapping.plan(for: read, purifiers: purifiers)
        #expect(AutomationMapping.comparableWrites(again, purifiers: purifiers) == AutomationMapping.comparableWrites(old, purifiers: purifiers))
        #expect(ActionSetOwnership.unappliedChange(from: old, to: again, isTimer: false, ownsActions: false, hasActionSet: true,
                                                   purifiers: purifiers) == nil)
        // A real change is still one.
        var faster = read
        faster.steps[0].level = 100
        let changed = AutomationMapping.plan(for: faster, purifiers: purifiers)
        #expect(ActionSetOwnership.unappliedChange(from: old, to: changed, isTimer: false, ownsActions: false, hasActionSet: true,
                                                   purifiers: purifiers) != nil)
    }

    @Test func lightsKeepLevelThenPower() {
        let lamp = draft([.init(channelID: S.leftLampID, on: true, level: 10)])
        #expect(AutomationMapping.plan(for: lamp, purifiers: purifiers).writes
                == [.init(channelID: S.leftLampID, field: .level, value: 10), .init(channelID: S.leftLampID, field: .power, value: 1)])
        // A lamp's level without power still reads as a level alone.
        var bare = TriggerPlan(name: "Lamp")
        bare.events = [.calendar(TimeOfDay(hour: 9, minute: 0))]
        bare.writes = [.init(channelID: S.leftLampID, field: .level, value: 40)]
        #expect(AutomationMapping.draft(from: bare, triggerID: "t", purifiers: purifiers).steps
                == [.init(channelID: S.leftLampID, level: 40)])
        // And its power beside a level still counts when comparing.
        var lit = bare
        lit.writes.append(.init(channelID: S.leftLampID, field: .power, value: 1))
        #expect(AutomationMapping.comparableWrites(lit, purifiers: purifiers) != AutomationMapping.comparableWrites(bare, purifiers: purifiers))
    }
}
