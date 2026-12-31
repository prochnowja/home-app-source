import Foundation
import Testing
@testable import HomeApp

/// 15, also: a device added to Do starts from its current state (as in Apple Home), Use Current
/// Settings captures it again, and a light's color or white is saved and read back.
@MainActor
struct AutomationCurrentStateTests {
    private func room(_ lights: [Device]) -> RoomSnapshot {
        RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: lights, air: [], media: [])
    }

    private func light(_ id: String, on: Bool, level: Int?, color: LightColor?, reachable: Bool = true) -> Device {
        Device(id: "d-\(id)", name: id, kind: .light, reachable: reachable, unreachableSince: nil,
               channels: [Channel(id: id, name: id, isOn: on, level: level, color: color)])
    }

    @Test func aNewStepTakesTheDevicesCurrentState() {
        let vocabulary = AutomationVocabulary(room: room([
            light("white", on: true, level: 40, color: LightColor(supportsColor: false, whiteRange: 2200...6500, kelvin: 3000, mode: .white)),
            light("color", on: true, level: 80, color: LightColor(supportsColor: true, whiteRange: nil, hue: 280, saturation: 60, mode: .color)),
            light("adaptive", on: true, level: 55, color: LightColor(supportsColor: false, whiteRange: 2700...6500, kelvin: 3400, mode: .adaptive)),
            light("off", on: false, level: 30, color: LightColor(supportsColor: true, whiteRange: nil, hue: 10, saturation: 90, mode: .color)),
            light("plain", on: true, level: nil, color: nil),
            light("gone", on: true, level: 70, color: nil, reachable: false),
        ]))
        func step(_ id: String) -> AutomationDraft.Step { AutomationOptions.currentStep(vocabulary.target(id)!) }
        #expect(step("white") == .init(channelID: "white", on: true, level: 40, color: .white(kelvin: 3000)))
        #expect(step("color") == .init(channelID: "color", on: true, level: 80, color: .color(hue: 280, saturation: 60)))
        // Adaptive can't be set by an automation from here: the level only.
        #expect(step("adaptive") == .init(channelID: "adaptive", on: true, level: 55, color: nil))
        #expect(step("off") == .init(channelID: "off", on: false))
        #expect(step("plain") == .init(channelID: "plain", on: true))
        // Not responding: its state isn't known, so it turns on as before.
        #expect(step("gone") == .init(channelID: "gone", on: true))
    }

    @Test func colorAndWhiteAreSavedAndReadBack() {
        var draft = AutomationDraft(name: "Evening", start: .time(TimeOfDay(hour: 19, minute: 0)))
        draft.steps = [
            .init(channelID: "a", on: true, level: 60, color: .color(hue: 280, saturation: 60)),
            .init(channelID: "b", on: true, level: 40, color: .white(kelvin: 2700)),
            .init(channelID: "c", on: false, color: .white(kelvin: 2700)),
        ]
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.writes.contains(.init(channelID: "a", field: .hue, value: 280)))
        #expect(plan.writes.contains(.init(channelID: "a", field: .saturation, value: 60)))
        #expect(plan.writes.contains(.init(channelID: "b", field: .kelvin, value: 2700)))
        // Off sets only the power.
        #expect(plan.writes.filter { $0.channelID == "c" } == [.init(channelID: "c", field: .power, value: 0)])
        let back = AutomationMapping.draft(from: plan, triggerID: nil)
        #expect(back.steps.first { $0.channelID == "a" }?.color == .color(hue: 280, saturation: 60))
        #expect(back.steps.first { $0.channelID == "b" }?.color == .white(kelvin: 2700))
        #expect(back.steps.first { $0.channelID == "c" }?.color == nil)
        #expect(AutomationLabels.stepStatus(draft.steps[1]) == "Turns On at 40% · Warm White")
    }

    /// 15f: a white picked on a step read as a color (Book Shelf Left's hue 186, saturation 16)
    /// is saved as Color Temperature only, with the same brightness, and the row loses the tint.
    @Test func aWhitePickedOnAStepReplacesItsHueAndSaturation() {
        var draft = AutomationDraft(name: "Occupied", start: .time(TimeOfDay(hour: 19, minute: 0)))
        draft.steps = [.init(channelID: "shelf", on: true, level: 20, color: .color(hue: 186, saturation: 16))]
        #expect(StepRow.tint(draft.steps[0].color) != nil)
        draft.steps[0].color = .white(kelvin: 2700)
        let writes = AutomationMapping.plan(for: draft).writes.filter { $0.channelID == "shelf" }
        #expect(writes.contains(.init(channelID: "shelf", field: .kelvin, value: 2700)))
        #expect(writes.contains(.init(channelID: "shelf", field: .level, value: 20)))
        #expect(!writes.contains { $0.field == .hue || $0.field == .saturation })
        #expect(StepRow.tint(draft.steps[0].color) == nil)
    }

    /// The step's swatches are the light's whites and colors, without Adaptive.
    @Test func stepSwatchesLeaveOutAdaptive() {
        let target = AutomationVocabulary.Target(id: "a", name: "A", kind: .light, reachable: true, hasLevel: true,
                                                 color: LightColor(supportsColor: true, whiteRange: 2000...6500, supportsAdaptive: true,
                                                                   kelvin: 3400, mode: .adaptive))
        let capability = StepPopover.capability(target)
        #expect(capability?.supportsAdaptive == false)
        #expect(capability?.mode == .color)
        #expect(StepPopover.capability(nil) == nil)
    }
}

/// 15b: saving an automation read from HomeKit doesn't change colors it can't show, and a
/// refused step takes back what was already changed.
@MainActor
struct AutomationSaveSafetyTests {
    private func plan(_ writes: [TriggerPlan.Write]) -> TriggerPlan {
        var plan = TriggerPlan(name: "Living Room - Occupied")
        plan.events = [.presence(characteristicID: "occ", detected: true)]
        plan.writes = writes
        return plan
    }

    @Test func readingAndSavingAgainChangesNothing() {
        let before = AutomationMapping.keepingUnpairedColor(plan([
            .init(channelID: "purifier", field: .power, value: 1), .init(channelID: "purifier", field: .level, value: 10),
            .init(channelID: "left", field: .level, value: 20), .init(channelID: "left", field: .hue, value: 34),
            .init(channelID: "left", field: .saturation, value: 60), .init(channelID: "left", field: .power, value: 1),
            .init(channelID: "right", field: .level, value: 50), .init(channelID: "right", field: .kelvin, value: 2703),
            .init(channelID: "right", field: .power, value: 1),
            // Set in Home: a hue alone, and a color on a light it turns off.
            .init(channelID: "tv", field: .hue, value: 300), .init(channelID: "tv", field: .power, value: 1),
            .init(channelID: "lamp", field: .kelvin, value: 2700), .init(channelID: "lamp", field: .power, value: 0),
        ]))
        #expect(before.keptColor == ["tv", "lamp"])
        #expect(before.otherWrites["tv"] == "Hue 300")
        let draft = AutomationMapping.draft(from: before, triggerID: "t")
        let again = AutomationMapping.plan(for: draft)
        #expect(Set(again.writes) == Set(before.writes))
        #expect(again.otherWrites == before.otherWrites)
        #expect(ActionSetOwnership.unappliedChange(from: before, to: again, isTimer: false, ownsActions: false, hasActionSet: true) == nil)
    }

    @Test func aRefusedStepTakesBackWhatWasChanged() async {
        var log: [String] = []
        let journal = SaveJournal()
        struct Refused: Error {}
        do {
            try await journal.run("rename it") { log.append("rename") } undo: { log.append("undo rename") }
            try await journal.run("set Book Shelf Left's Hue") { log.append("hue") } undo: { log.append("undo hue") }
            try await journal.run("set TV Light Strip's Saturation") { throw Refused() } undo: { log.append("never") }
        } catch {}
        #expect(journal.failedStep == "set TV Light Strip's Saturation")
        #expect(await journal.rollBack())
        #expect(log == ["rename", "hue", "undo hue", "undo rename"])
        #expect(AutomationSaveText.refused(step: "set TV Light Strip's Saturation", error: "Missing entitlement for API.", rolledBack: true)
            == .refused("HomeKit wouldn't set TV Light Strip's Saturation (Missing entitlement for API.)."))
    }
}

/// 15c: a changed value replaces its action (HomeKit refuses an in-place update from this app).
struct ActionChangesTests {
    @Test func aChangedBrightnessIsReplacedNotUpdated() {
        let existing: [ActionChanges.Existing] = [
            .init(id: "left-level", value: 20, managed: true, serviceSet: true),
            .init(id: "tv-level", value: 90, managed: true, serviceSet: true),
            .init(id: "tv-hue", value: 33.5, managed: true, serviceSet: true),
            .init(id: "purifier-mode", value: 1, managed: false, serviceSet: true),
            .init(id: "gone-power", value: 1, managed: true, serviceSet: false),
        ]
        let ops = ActionChanges.ops(existing: existing,
                                    wanted: ["left-level": 20, "tv-level": 66, "tv-hue": 34, "right-level": 50])
        #expect(ops == [.replace("tv-level"), .remove("gone-power"), .add("right-level")])
    }
}

/// 15f: an automation made in Home moves to a set of the app's own, carrying every action it keeps.
struct HomeMadeAutomationTests {
    @Test func movingCarriesWhatTheStepsKeep() {
        let existing: [ActionChanges.Existing] = [
            .init(id: "tv-level", value: 90, managed: true, serviceSet: true),
            .init(id: "tv-hue", value: 52, managed: true, serviceSet: true),
            .init(id: "purifier-active", value: 1, managed: true, serviceSet: true),
            .init(id: "purifier-target", value: 0, managed: false, serviceSet: true),
            .init(id: "left-hue-kept", value: 186, managed: false, serviceSet: true),
            .init(id: "gone-mode", value: 1, managed: false, serviceSet: false),
        ]
        let carried = ActionChanges.carried(existing: existing, wanted: ["tv-level", "tv-hue", "purifier-active"])
        #expect(carried == ["purifier-target", "left-hue-kept"])
    }

    @Test func aRefusedSwapPutsHomesSetBack() async {
        var log: [String] = []
        let journal = SaveJournal()
        struct Refused: Error {}
        do {
            try await journal.run("make a scene for its actions") { log.append("make") } undo: { log.append("delete scene") }
            try await journal.run("set TV Light Strip's Brightness") { log.append("add") } undo: {}
            try await journal.run("give it the new actions") { log.append("attach") } undo: { log.append("detach") }
            try await journal.run("take off the actions set in Home") { throw Refused() } undo: { log.append("never") }
        } catch {}
        #expect(journal.failedStep == "take off the actions set in Home")
        #expect(await journal.rollBack())
        #expect(log == ["make", "add", "attach", "detach", "delete scene"])
    }
}

/// 15g: the scene for an automation's actions never takes a name HomeKit calls similar.
struct SceneNameTests {
    @Test func skipsTheAutomationAndSimilarNames() {
        let names = SceneNames.candidates(for: "Living Room - Occupied W",
                                          taken: ["Living Room - Occupied W", "living room occupied w actions", "Living Room"])
        #expect(names.first == "Living Room - Occupied W Actions 2")
        #expect(names.count == SceneNames.tries)
        #expect(!names.contains { SceneNames.key($0) == SceneNames.key("Living Room - Occupied W") })
    }
}
