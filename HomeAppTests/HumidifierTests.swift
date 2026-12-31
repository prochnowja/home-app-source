import Foundation
import HomeKit
import Testing
import UIKit
@testable import HomeApp

/// 22 - Humidifier Popover: the target's stops and "Continuous" (A2), which controls show (A3),
/// the night light (A4), the humidifier icons (A5), a humidifier step saved and read back (A6),
/// and humidity as a start and a condition (A7). Everything uses the made-up sample home.
@MainActor
struct HumidifierTests {
    private typealias S = SampleHomeStore

    private var office: RoomSnapshot { S.otherRooms().first { $0.name == "Office" }! }
    private var kitchen: RoomSnapshot { S.otherRooms().first { $0.name == "Kitchen" }! }
    private func humidifier(in room: RoomSnapshot) throws -> Device {
        try #require(room.air.first { $0.kind == .humidifier })
    }
    private func state(in room: RoomSnapshot) throws -> HumidifierState {
        try #require(try humidifier(in: room).channels.first?.humidifier)
    }

    // MARK: A2 Target stops and Continuous

    @Test func theTargetSnapsToFivePercentStops() {
        #expect(HumidifierLogic.snapTarget(47.4) == 45)
        #expect(HumidifierLogic.snapTarget(48) == 50)
        #expect(HumidifierLogic.snapTarget(98) == 100)
        // A drag to the far left sets one stop, never 0% (22b).
        #expect(HumidifierLogic.snapTarget(-12) == 5)
        #expect(HumidifierLogic.snapTarget(.nan) == 5)
        #expect(HumidifierLogic.snapTarget(1) == 5)
        #expect(HumidifierLogic.adjustedTarget(5, up: false) == 5)
        #expect(HumidifierLogic.snapTarget(0, step: 10) == 10)
        // VoiceOver steps one stop, from between two stops to the next one that way.
        #expect(HumidifierLogic.adjustedTarget(50, up: true) == 55)
        #expect(HumidifierLogic.adjustedTarget(47, up: true) == 50)
        #expect(HumidifierLogic.adjustedTarget(47, up: false) == 45)
        #expect(HumidifierLogic.adjustedTarget(100, up: true) == 100)
    }

    @Test func theTargetStaysInsideTheDevicesMetadata() {
        #expect(HumidifierLogic.snapTarget(10, range: 30...80) == 30)
        #expect(HumidifierLogic.snapTarget(95, range: 30...80) == 80)
        // A device step coarser than 5% wins.
        #expect(HumidifierLogic.snapTarget(47, step: 10) == 50)
        #expect(HumidifierLogic.snapTarget(44, step: 10) == 40)
        #expect(HumidifierLogic.adjustedTarget(80, up: true, range: 30...80) == 80)
        #expect(HumidifierLogic.adjustedTarget(30, up: false, range: 30...80) == 30)
        // What's written lands on the device's own step and range.
        #expect(HumidifierLogic.fittedTarget(53, range: 0...100, step: 5) == 55)
        #expect(HumidifierLogic.fittedTarget(53, range: 30...80, step: 1) == 53)
        #expect(HumidifierLogic.fittedTarget(95, range: 30...80, step: 1) == 80)
    }

    @Test func oneHundredPercentReadsContinuous() throws {
        #expect(HumidifierLogic.targetText(100) == "Continuous")
        #expect(HumidifierLogic.targetText(50) == "50%")
        // The room card's squircle: its target, not its mist.
        #expect(try humidifier(in: kitchen).valueText == "Continuous")
        var vocolinc = try humidifier(in: office)
        #expect(vocolinc.valueText == "50%")
        vocolinc.channels[0].isOn = false
        #expect(vocolinc.valueText == "Off")
    }

    @Test func theStatusReadsActivityAndCurrentToTarget() {
        let humidifying = HumidifierState(target: 50, current: 47, activity: .humidifying)
        #expect(HumidifierLogic.status(isOn: true, reachable: true, state: humidifying) == "Humidifying · 47% → 50%")
        let idle = HumidifierState(target: 50, current: 52, activity: .idle)
        #expect(HumidifierLogic.status(isOn: true, reachable: true, state: idle) == "Idle · 52% → 50%")
        #expect(HumidifierLogic.status(isOn: false, reachable: true, state: humidifying) == "Off · Now 47%")
        let continuous = HumidifierState(target: 100, current: 51, activity: .humidifying)
        #expect(HumidifierLogic.status(isOn: true, reachable: true, state: continuous) == "Humidifying · 51% → Continuous")
        #expect(HumidifierLogic.status(isOn: true, reachable: false, state: humidifying) == "No Response")
    }

    // MARK: A3 Only what it has

    @Test func mistMuteChildLockAndChipsShowOnlyWhenPresent() throws {
        let sleekpoint = try state(in: kitchen), vocolinc = try state(in: office)
        #expect(HumidifierLogic.toggles(sleekpoint, role: .setup, inRoom: true) == [.childLock, .mute])
        #expect(HumidifierLogic.toggles(vocolinc, role: .setup, inRoom: true) == [.childLock], "no Mute on the VOCOlinc")
        #expect(HumidifierLogic.toggles(HumidifierState(), role: .setup, inRoom: true).isEmpty)
        #expect(HumidifierLogic.toggles(nil, role: .setup, inRoom: true).isEmpty)

        #expect(HumidifierLogic.showsMist(level: try humidifier(in: kitchen).channels[0].level, isOn: true))
        #expect(!HumidifierLogic.showsMist(level: try humidifier(in: kitchen).channels[0].level, isOn: false))
        #expect(!HumidifierLogic.showsMist(level: try humidifier(in: office).channels[0].level, isOn: true))

        let kitchenChips = HumidifierLogic.chips(kitchen.sensors, accessoryID: FanLight.accessoryID(try humidifier(in: kitchen)))
        #expect(kitchenChips.map(\.kind) == [.temperature, .humidity])
        // The Office's Desk Sensor is another accessory's: no chips for the VOCOlinc.
        #expect(HumidifierLogic.chips(office.sensors, accessoryID: FanLight.accessoryID(try humidifier(in: office))).isEmpty)
    }

    @Test func childLockIsSetupOnlyAndNeverInASteps() throws {
        let sleekpoint = try state(in: kitchen)
        for role in [AppRole.everyday, .kid] {
            #expect(HumidifierLogic.toggles(sleekpoint, role: role, inRoom: true) == [.mute])
        }
        #expect(HumidifierLogic.toggles(sleekpoint, role: .setup, inRoom: false) == [.mute])
    }

    @Test func writesSendOnlyWhatChangedWhileOn() {
        let target = HumidifierLogic.targetWrite(channelID: "h", target: 55, isOn: true)
        #expect(HumidifierLogic.writeOrder(target, isActive: true) == [.target(55)], "no extra Active with the target (17b)")
        let fromOff = HumidifierLogic.targetWrite(channelID: "h", target: 55, isOn: false)
        #expect(HumidifierLogic.writeOrder(fromOff, isActive: false) == [.active(true), .target(55)])
        #expect(HumidifierLogic.writeOrder(ChannelWrite(channelID: "h", on: true, level: 40), isActive: true) == [.speed(40)])
        #expect(HumidifierLogic.writeOrder(ChannelWrite(channelID: "h", on: false), isActive: true) == [.active(false)])
        let mute = HumidifierLogic.toggleWrite(channelID: "h", .mute, true)
        #expect(mute.map { HumidifierLogic.writeOrder($0, isActive: true) } == [.mute(true)])
        let lock = HumidifierLogic.toggleWrite(channelID: "h", .childLock, true)
        #expect(lock.map { HumidifierLogic.writeOrder($0, isActive: true) } == [.childLock(true)])
        #expect(HumidifierLogic.toggleWrite(channelID: "h", .oscillate, true) == nil)
    }

    @Test func theSampleHomeTakesTheTargetMuteAndLock() async throws {
        let store = S(room: kitchen)
        _ = await store.write([HumidifierLogic.targetWrite(channelID: S.kitchenHumidifierID, target: 45, isOn: true)])
        _ = await store.write([try #require(HumidifierLogic.toggleWrite(channelID: S.kitchenHumidifierID, .mute, false))])
        _ = await store.write([try #require(HumidifierLogic.toggleWrite(channelID: S.kitchenHumidifierID, .childLock, true))])
        let state = try #require(store.room?.air.flatMap(\.channels).first { $0.id == S.kitchenHumidifierID }?.humidifier)
        #expect(state.target == 45)
        #expect(state.mute == false)
        #expect(state.childLock == true)
        #expect(state.activity == .idle, "the room's 51% is above the new 45% target")
    }

    // MARK: A4 The night light

    @Test func theNightLightIsFoundAndHasNoSquircleOrRoomLight() throws {
        let arranged = RoomArrangement.arrange(office, RoomChoices())
        let lights = FanLight.lights(fans: arranged.air, lights: arranged.lights, sources: office.lights, choices: RoomChoices())
        let device = try humidifier(in: office)
        let light = try #require(lights[device.id])
        #expect(light.name == "Night Light")
        // No squircle of its own on the card: the card shows air and media only.
        #expect(!DeviceInventory.shortcuts(in: arranged).contains { $0.kind == .light || $0.kind == .outlet })
        // It keeps its row in Lights, but stays out of Room Lights.
        let row = try #require(arranged.lights.first { $0.name == "Night Light" })
        #expect(!RoomLightsLogic.isIncluded(row, SavedState()))
        // The card's VoiceOver value says whether it's on (the gold dot).
        #expect(FanLight.accessibilityValue(status: "50%", light: light) == "50%, light on")
    }

    @Test func theNightLightsRowAndSwatchesWriteTheLight() async throws {
        let light = try #require(office.lights.first { $0.name == "Night Light" })
        let capability = try #require(light.colorCapability)
        #expect(capability.supportsColor)
        let writes = LightColorFanOut.writes(.color(hue: 220, saturation: 80), to: light.channels)
        #expect(writes == [ChannelWrite(channelID: light.channels[0].id, on: true, color: .color(hue: 220, saturation: 80))])
        let store = S(room: office)
        _ = await store.write(writes)
        _ = await store.write([ChannelWrite(channelID: light.channels[0].id, on: true, level: 60)])
        let written = try #require(store.room?.lights.flatMap(\.channels).first { $0.id == light.channels[0].id })
        #expect(written.color?.hue == 220 && written.color?.mode == .color)
        #expect(written.level == 60)
        // The humidifier itself is untouched.
        #expect(store.room?.air.first { $0.kind == .humidifier }?.channels[0].humidifier == (try state(in: office)))
    }

    // MARK: A5 Icons

    @Test func changeIconOffersHumidifierSymbolsThatExistAndKeepsTheChoice() throws {
        #expect(LightIcons.canChoose(.humidifier))
        #expect(LightIcons.options(for: .humidifier) == LightIcons.humidifierOptions)
        #expect(LightIcons.humidifierOptions.contains("humidifier.and.droplets.fill"))
        for symbol in LightIcons.humidifierOptions {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
            #expect(LightIcons.label(symbol) != symbol, "\(symbol) has no VoiceOver name")
        }
        let name = "HumidifierTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let device = try humidifier(in: office)
        LightIcons(defaults: defaults).set("cloud.fog.fill", for: device)
        let relaunched = LightIcons(defaults: defaults)
        #expect(relaunched.symbol(for: device) == "cloud.fog.fill")
        // The builder knows it by its channel.
        #expect(relaunched.symbol(channelID: S.officeHumidifierID, kind: .humidifier, default: "humidifier.fill") == "cloud.fog.fill")
        defaults.removePersistentDomain(forName: name)
    }

    // MARK: A6 The step

    @Test func aHumidifierStepSavesItsTargetMistAndMuteAndReadsThemBack() {
        let draft = AutomationDraft(name: "Humid", start: .sun(.sunset, offsetMinutes: 0),
                                    steps: [.init(channelID: S.kitchenHumidifierID, on: true, level: 40, target: 55, mute: true)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(Set(plan.writes) == [
            .init(channelID: S.kitchenHumidifierID, field: .power, value: 1),
            .init(channelID: S.kitchenHumidifierID, field: .level, value: 40),
            .init(channelID: S.kitchenHumidifierID, field: .target, value: 55),
            .init(channelID: S.kitchenHumidifierID, field: .mute, value: 1),
        ])
        #expect(AutomationMapping.draft(from: plan, triggerID: nil).steps == draft.steps)
        // Keep Current Target: no target written.
        let keep = AutomationDraft(name: "Keep", start: .sun(.sunset, offsetMinutes: 0),
                                   steps: [.init(channelID: S.kitchenHumidifierID, on: true)])
        #expect(!AutomationMapping.plan(for: keep).writes.contains { $0.field == .target })
        // Off sets only the power.
        let off = AutomationDraft(name: "Off", start: .sun(.sunset, offsetMinutes: 0),
                                  steps: [.init(channelID: S.kitchenHumidifierID, on: false, target: 55, mute: true)])
        #expect(AutomationMapping.plan(for: off).writes == [.init(channelID: S.kitchenHumidifierID, field: .power, value: 0)])
    }

    @Test func aHomeMadeHumidifierStepReadsTargetSpeedAndMuteIn() {
        #expect(AutomationMapping.humidifierField(.target, onHumidifier: true, value: 45) == .target)
        #expect(AutomationMapping.humidifierField(.target, onHumidifier: true, value: 140) == nil)
        #expect(AutomationMapping.humidifierField(.target, onHumidifier: false, value: 45) == nil, "elsewhere, Also Sets")
        #expect(AutomationMapping.humidifierField(.mute, onHumidifier: true, value: 1) == .mute)
        #expect(AutomationMapping.humidifierField(.mute, onHumidifier: true, value: 2) == nil)
        var plan = TriggerPlan(name: "Made in Home", events: [.significant(.sunset, offsetMinutes: 0)])
        plan.writes = [.init(channelID: "h", field: .power, value: 1), .init(channelID: "h", field: .level, value: 30),
                       .init(channelID: "h", field: .target, value: 60), .init(channelID: "h", field: .mute, value: 0)]
        plan.otherWrites["h"] = "Target Humidifier-Dehumidifier State 1"
        let read = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(read.steps == [.init(channelID: "h", on: true, level: 30, other: "Target Humidifier-Dehumidifier State 1",
                                     target: 60, mute: false)])
        #expect(read.unsupported.isEmpty)
        // Saved again, it writes the same.
        #expect(Set(AutomationMapping.plan(for: read).writes) == Set(plan.writes))
    }

    @Test func aNewStepStartsFromTheHumidifierNowAndUseCurrentSettingsMatches() throws {
        let vocabulary = AutomationVocabulary(room: kitchen)
        let target = try #require(vocabulary.target(S.kitchenHumidifierID))
        #expect(target.kind == .humidifier)
        let step = AutomationOptions.currentStep(target)
        #expect(step == .init(channelID: S.kitchenHumidifierID, on: true, level: 60, target: 100, mute: true))
        // Mute flipped in the step popover sets only Mute.
        let flipped = AutomationOptions.settingFanToggle(.init(channelID: S.kitchenHumidifierID, on: true), .mute, false)
        #expect(flipped == .init(channelID: S.kitchenHumidifierID, on: true, mute: false))
        #expect(StepPopover.humidifierMute(.init(channelID: S.kitchenHumidifierID, on: true), try state(in: kitchen)))
        // Moved to the VOCOlinc, the target goes along but Mute doesn't (it has none).
        let other = try #require(AutomationVocabulary(room: office).target(S.officeHumidifierID))
        let moved = AutomationOptions.step(step, movedTo: other)
        #expect(moved.target == 100 && moved.mute == nil && moved.level == nil)
    }

    @Test func aStepTheHumidifierCantTakeIsAProblem() {
        let vocabulary = AutomationVocabulary(room: office)
        let mute = AutomationDraft(name: "Quiet", start: .sun(.sunset, offsetMinutes: 0),
                                   steps: [.init(channelID: S.officeHumidifierID, on: true, mute: true)])
        #expect(AutomationChecks.problems(mute, vocabulary).contains("Humidifier has no Mute to set."))
        let fine = AutomationDraft(name: "Humid", start: .sun(.sunset, offsetMinutes: 0),
                                   steps: [.init(channelID: S.officeHumidifierID, on: true, target: 45)])
        #expect(AutomationChecks.problems(fine, vocabulary).isEmpty)
    }

    @Test func theStepReadsInWordsAndLabels() {
        let vocabulary = AutomationVocabulary(room: kitchen)
        let step = AutomationDraft.Step(channelID: S.kitchenHumidifierID, on: true, level: 40, target: 55, mute: true)
        #expect(AutomationText.step(step, vocabulary) == "Tower Humidifier on, target humidity 55%, mist 40%, muted")
        #expect(AutomationLabels.step(step, kind: .humidifier) == "On · 55%")
        #expect(AutomationLabels.stepStatus(step, kind: .humidifier) == "Turns On · Target 55% · Mist 40% · Muted")
        let continuous = AutomationDraft.Step(channelID: S.kitchenHumidifierID, on: true, target: 100)
        #expect(AutomationLabels.step(continuous, kind: .humidifier) == "On · Continuous")
        #expect(AutomationText.step(continuous, vocabulary) == "Tower Humidifier on, running continuously")
    }

    // MARK: A7 Humidity When and Only If

    @Test func theHumidifiersOwnHumidityIsAReadingWhenItsAccessoryHasNoSensor() throws {
        let office = AutomationVocabulary(room: office)
        let currentID = try #require(try state(in: self.office).currentID)
        #expect(office.readings.contains { $0.id == currentID && $0.kind == .humidity && $0.name == "Humidifier" })
        // The Sleekpoint's own humidity sensor stands for it: listed once.
        let kitchen = AutomationVocabulary(room: kitchen)
        let sleekpointID = try #require(try state(in: self.kitchen).currentID)
        #expect(!kitchen.readings.contains { $0.id == sleekpointID })
        #expect(kitchen.readings.filter { $0.kind == .humidity }.count == 1)
    }

    @Test func humidityStartsAndConditionsSaveAndReadBack() throws {
        let currentID = try #require(try state(in: office).currentID)
        let draft = AutomationDraft(name: "Dry", start: .reading(sensorID: currentID, above: false, value: 40),
                                    conditions: [.reading(sensorID: currentID, above: true, value: 30)],
                                    steps: [.init(channelID: S.officeHumidifierID, on: true, target: 50)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.events == [.threshold(characteristicID: currentID, minimum: nil, maximum: 40)])
        #expect(plan.predicates == [.characteristic(id: currentID, above: true, value: 30)])
        let read = AutomationMapping.draft(from: plan, triggerID: nil)
        #expect(read.start == draft.start && read.conditions == draft.conditions && read.steps == draft.steps)
        let vocabulary = AutomationVocabulary(room: office)
        #expect(AutomationText.describe(draft, in: vocabulary)
                == "When Humidifier reads below 40%. Only if Humidifier reads above 30%. Do: Humidifier on, target humidity 50%.")
        #expect(AutomationLabels.whenState(draft.start, vocabulary) == "Falls Below 40%")
    }

    @Test func thePromptCanProduceHumidityAndHumidifierParts() throws {
        let vocabulary = AutomationVocabulary(room: office)
        let summary = AutomationPrompt.roomSummary(vocabulary, automations: [])
        #expect(summary.contains("Humidifier (humidifier: on, off, target humidity 0–100%, 100 is continuous)"))
        #expect(summary.contains("Humidifier (%)"))
        #expect(AutomationPrompt.buildInstructions.contains("humidifier"))
        let json = """
            {"name": "Dry Office", "when": {"kind": "reading", "sensor": "Humidifier", "direction": "below", "value": 40},
             "onlyIf": [{"kind": "reading", "sensor": "Humidifier", "direction": "above", "value": 20}],
             "do": [{"device": "Humidifier", "power": "on", "target": 55}]}
            """
        let draft = try AutomationPrompt.draft(fromJSON: json, vocabulary: vocabulary)
        let currentID = try #require(try state(in: office).currentID)
        #expect(draft.start == .reading(sensorID: currentID, above: false, value: 40))
        #expect(draft.conditions == [.reading(sensorID: currentID, above: true, value: 20)])
        #expect(draft.steps == [.init(channelID: S.officeHumidifierID, on: true, target: 55)])
        // A target outside the range comes back inside it; an off step has none.
        let wild = try AutomationPrompt.draft(fromJSON: """
            {"name": "W", "when": {"kind": "time", "hour": 9, "minute": 0},
             "do": [{"device": "Humidifier", "power": "on", "target": 140}]}
            """, vocabulary: vocabulary)
        #expect(wild.steps.first?.target == 100)
        // The schema builds with the humidifier's target.
        #expect(throws: Never.self) { try AutomationSchema.make(for: vocabulary) }
    }
}

/// 22b - Humidifier follow-ups: mist rises from a humidifier that's on, where it animates, and stops
/// under Reduce Motion; each wisp rises and fades, in turn; humidifiers wear their own blue.
@MainActor
struct HumidifierMistTests {
    @Test func onlyAHumidifierThatsOnMists() {
        #expect(DeviceSymbol.mists(mist: true, active: true, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.mists(mist: false, active: true, animates: true, reduceMotion: false), "not a humidifier")
        #expect(!DeviceSymbol.mists(mist: true, active: false, animates: true, reduceMotion: false), "still when off")
        #expect(!DeviceSymbol.mists(mist: true, active: true, animates: false, reduceMotion: false), "still in Do rows")
        #expect(!DeviceSymbol.mists(mist: true, active: true, animates: true, reduceMotion: true), "still under Reduce Motion")
    }

    @Test func eachWispRisesAndFades() {
        let period = HumidifierMist.period
        for lane in HumidifierMist.lanes.indices {
            let begin = Double(lane) * HumidifierMist.stagger + 0.0001
            let start = HumidifierMist.wisp(lane: lane, at: begin)
            let middle = HumidifierMist.wisp(lane: lane, at: begin + period * 0.3)
            let end = HumidifierMist.wisp(lane: lane, at: begin + period * 0.999)
            #expect(start.offset < 0.01 && start.opacity < 0.01, "starts at the top, unseen")
            #expect(middle.opacity > 0.5)
            #expect(end.offset > middle.offset && end.offset <= HumidifierMist.rise && end.opacity < 0.01, "rises and fades")
        }
        #expect(HumidifierMist.wisp(lane: 0, at: 1).offset != HumidifierMist.wisp(lane: 1, at: 1).offset)
    }

    @Test func theCurrentMarkStaysInsideTheBar() {
        // Centered on the reading, kept inside the bar's ends.
        #expect(CurrentHumidityMark.leading(centeredOn: 150, size: 60, in: 300) == 120)
        #expect(CurrentHumidityMark.leading(centeredOn: 10, size: 60, in: 300) == 0)
        #expect(CurrentHumidityMark.leading(centeredOn: 295, size: 60, in: 300) == 240)
    }

    @Test func humidifiersWearTheirOwnBlue() {
        #expect(AutomationLabels.color(.humidifier) == Theme.water)
        #expect(AutomationLabels.color(.purifier) == Theme.air)
        #expect(AutomationLabels.tint(.humidifier) == Theme.waterTint)
    }
}
