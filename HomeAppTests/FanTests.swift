import Foundation
import HomeKit
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 18 - Fan Popover: which toggles show (A1), speed names and snapping (A2), the toggles' writes
/// (A3), a fan step's Oscillate and Direction saved and read back (A4), the fan's light (A5), the
/// spin (A6), the fan icons (A7) and "Auto" on the room card (A8). Everything uses the made-up
/// sample home.
@MainActor
struct FanTests {
    private typealias S = SampleHomeStore
    private let full = FanState(swing: true, reversed: false, childLock: false)

    private var livingRoom: RoomSnapshot { S.otherRooms().first { $0.name == "Living Room" }! }
    private var kitchen: RoomSnapshot { S.otherRooms().first { $0.name == "Kitchen" }! }

    // MARK: A1 Toggles only for what the fan has

    @Test func togglesShowOnlyForPresentCharacteristics() {
        #expect(FanLogic.toggles(full, role: .setup, inRoom: true) == [.oscillate, .direction, .childLock])
        #expect(FanLogic.toggles(FanState(swing: false), role: .setup, inRoom: true) == [.oscillate])
        #expect(FanLogic.toggles(FanState(reversed: true), role: .setup, inRoom: true) == [.direction])
        #expect(FanLogic.toggles(FanState(), role: .setup, inRoom: true).isEmpty, "a speed-only fan has none")
        #expect(FanLogic.toggles(nil, role: .setup, inRoom: true).isEmpty, "a switch fan gets power alone")
    }

    @Test func childLockIsSetupOnlyAndRoomOnly() {
        #expect(FanLogic.toggles(full, role: .everyday, inRoom: true) == [.oscillate, .direction])
        #expect(FanLogic.toggles(full, role: .kid, inRoom: true) == [.oscillate, .direction])
        #expect(FanLogic.toggles(full, role: .setup, inRoom: false) == [.oscillate, .direction], "never in a step")
    }

    @Test func autoManualOnlyWithTargetFanState() {
        #expect(!FanLogic.showsMode(full, isOn: true), "fans without Auto")
        #expect(FanLogic.showsMode(FanState(mode: .manual), isOn: true))
        #expect(!FanLogic.showsMode(FanState(mode: .manual), isOn: false))
        #expect(!FanLogic.showsMode(nil, isOn: true))
    }

    // MARK: A2 Speed and status

    @Test func steppedFansReadSpeedNames() {
        let third = 100.0 / 3
        #expect(FanSpeed.name(33, step: third) == "Low")
        #expect(FanSpeed.name(67, step: third) == "Medium")
        #expect(FanSpeed.name(100, step: third) == "High")
        #expect(FanSpeed.name(50, step: 50) == "Low")
        #expect(FanSpeed.name(100, step: 50) == "High")
        #expect(FanSpeed.name(50, step: 25) == nil, "four speeds read their percent")
        #expect(FanSpeed.name(66, step: nil) == nil)
        #expect(FanSpeed.text(66, step: nil) == "66%")
    }

    @Test func speedSnapsToTheStepElseStickyStops() {
        let third = 100.0 / 3
        #expect(PurifierSpeed.snap(55, step: third) == 67)
        #expect(PurifierSpeed.snap(5, step: third) == 33)
        #expect(PurifierSpeed.snap(41.6, step: nil) == 40)
        #expect(PurifierSpeed.snap(45.4, step: nil) == 45)
    }

    @Test func statusReadsSpeedOscillatingAutoAndOff() {
        #expect(FanLogic.status(isOn: true, reachable: true, level: 66, step: nil, state: full) == "On · 66% · Oscillating")
        #expect(FanLogic.status(isOn: true, reachable: true, level: 67, step: 100.0 / 3, state: FanState()) == "On · Medium")
        #expect(FanLogic.status(isOn: true, reachable: true, level: nil, step: nil, state: nil) == "On")
        #expect(FanLogic.status(isOn: false, reachable: true, level: 66, step: nil, state: full) == "Off")
        #expect(FanLogic.status(isOn: true, reachable: true, level: 40, step: nil, state: FanState(mode: .auto)) == "Auto")
        #expect(FanLogic.status(isOn: true, reachable: false, level: 40, step: nil, state: full) == "No Response")
    }

    // MARK: A3 Writes

    @Test func eachToggleWritesItsOwnCharacteristic() {
        #expect(FanLogic.writeOrder(FanLogic.toggleWrite(channelID: "f", .oscillate, true), isActive: true) == [.swing(true)])
        #expect(FanLogic.writeOrder(FanLogic.toggleWrite(channelID: "f", .direction, true), isActive: true) == [.direction(true)])
        #expect(FanLogic.writeOrder(FanLogic.toggleWrite(channelID: "f", .direction, false), isActive: false) == [.direction(false)])
        #expect(FanLogic.writeOrder(FanLogic.toggleWrite(channelID: "f", .childLock, true), isActive: true) == [.childLock(true)])
    }

    @Test func speedWritesOnlyWhatChanged() {
        // On: the speed alone, no extra Active (as 17b).
        #expect(FanLogic.writeOrder(FanLogic.speedWrite(channelID: "f", level: 40, mode: nil), isActive: true) == [.speed(40)])
        // Off, or unknown: Active first.
        #expect(FanLogic.writeOrder(FanLogic.speedWrite(channelID: "f", level: 40, mode: nil), isActive: false)
                == [.active(true), .speed(40)])
        #expect(FanLogic.writeOrder(FanLogic.speedWrite(channelID: "f", level: 40, mode: nil), isActive: nil)
                == [.active(true), .speed(40)])
        // From Auto: Manual first.
        #expect(FanLogic.writeOrder(FanLogic.speedWrite(channelID: "f", level: 40, mode: .auto), isActive: true)
                == [.mode(.manual), .speed(40)])
        #expect(FanLogic.writeOrder(ChannelWrite(channelID: "f", on: false), isActive: true) == [.active(false)])
    }

    @Test func theSampleHomeTakesEachToggle() async throws {
        let store = S(room: livingRoom)
        _ = await store.write([FanLogic.toggleWrite(channelID: S.livingFanID, .oscillate, false)])
        _ = await store.write([FanLogic.toggleWrite(channelID: S.livingFanID, .direction, true)])
        _ = await store.write([FanLogic.toggleWrite(channelID: S.livingFanID, .childLock, true)])
        let fan = try #require(store.room?.air.flatMap(\.channels).first { $0.id == S.livingFanID }?.fan)
        #expect(fan == FanState(swing: false, reversed: true, childLock: true))
    }

    // MARK: A4 Steps save and read back

    @Test func aFanStepSavesOscillateAndDirectionAndReadsThemBack() {
        let draft = AutomationDraft(name: "Fan", start: .sun(.sunset, offsetMinutes: 0),
                                    steps: [.init(channelID: S.livingFanID, on: true, level: 60, swing: true, reversed: true)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.writes.contains(.init(channelID: S.livingFanID, field: .swing, value: 1)))
        // Air Up is clockwise, 0 (18b).
        #expect(plan.writes.contains(.init(channelID: S.livingFanID, field: .direction, value: 0)))
        let read = AutomationMapping.draft(from: plan, triggerID: nil)
        #expect(read.steps == draft.steps)
    }

    // MARK: 18b item 1 Direction the other way round

    /// A real fan blew the other way: counter-clockwise (1) is Air Down, clockwise (0) Air Up.
    @Test func counterClockwiseIsAirDownAndClockwiseAirUp() {
        #expect(FanDirection.clockwise == HMCharacteristicValueRotationDirection.clockwise.rawValue)
        #expect(FanDirection.counterClockwise == HMCharacteristicValueRotationDirection.counterClockwise.rawValue)
        #expect(FanDirection.rawValue(airUp: false) == HMCharacteristicValueRotationDirection.counterClockwise.rawValue)
        #expect(FanDirection.rawValue(airUp: true) == HMCharacteristicValueRotationDirection.clockwise.rawValue)
        #expect(!FanDirection.airUp(rawValue: 1))
        #expect(FanDirection.airUp(rawValue: 0))
        #expect(!FanDirection.airUp(rawValue: 7), "anything else reads as the usual way")
    }

    /// An Air Down step saves counter-clockwise; a step HomeKit already holds keeps its raw value
    /// through a read and a save, so nothing is rewritten: an 18-made "Air Down" step (clockwise,
    /// 0) now reads Air Up, which is the way it has always turned that fan.
    @Test func existingDirectionStepsKeepTheirRawValue() {
        let down = AutomationDraft(name: "Down", start: .sun(.sunset, offsetMinutes: 0),
                                   steps: [.init(channelID: S.livingFanID, on: true, reversed: false)])
        #expect(AutomationMapping.plan(for: down).writes.contains(.init(channelID: S.livingFanID, field: .direction, value: 1)))
        for raw in [0, 1] {
            var plan = TriggerPlan(name: "Home", events: [.significant(.sunset, offsetMinutes: 0)])
            plan.writes = [.init(channelID: S.livingFanID, field: .power, value: 1),
                           .init(channelID: S.livingFanID, field: .direction, value: raw)]
            let read = AutomationMapping.draft(from: plan, triggerID: "t")
            #expect(read.steps.first?.reversed == (raw == 0))
            let again = AutomationMapping.plan(for: read)
            #expect(again.writes.contains(.init(channelID: S.livingFanID, field: .direction, value: raw)), "raw \(raw) rewritten")
            #expect(AutomationLabels.stepStatus(read.steps[0]).hasSuffix(raw == 0 ? "Air Up" : "Air Down"))
        }
    }

    /// The room popover's Direction write: Air Down is counter-clockwise.
    @Test func theDirectionToggleWritesAirDownAsCounterClockwise() {
        #expect(FanLogic.writeOrder(FanLogic.toggleWrite(channelID: "f", .direction, false), isActive: true) == [.direction(false)])
        #expect(FanDirection.rawValue(airUp: false) == 1)
    }

    @Test func anOffStepSetsNoToggles() {
        let draft = AutomationDraft(name: "Fan Off", start: .sun(.sunset, offsetMinutes: 0),
                                    steps: [.init(channelID: S.livingFanID, on: false, swing: true, reversed: false)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.writes == [.init(channelID: S.livingFanID, field: .power, value: 0)])
        // Home-made: off with a swing reads as off alone.
        var home = plan
        home.writes.append(.init(channelID: S.livingFanID, field: .swing, value: 1))
        #expect(AutomationMapping.draft(from: home, triggerID: nil).steps == [.init(channelID: S.livingFanID, on: false)])
    }

    @Test func aNewStepStartsFromTheFansOwnState() throws {
        let vocabulary = AutomationVocabulary(room: livingRoom)
        let target = try #require(vocabulary.target(S.livingFanID))
        #expect(target.kind == .fan && target.swing == true && target.reversed == false)
        let step = AutomationOptions.currentStep(target)
        #expect(step.swing == true && step.reversed == false)
        // A step that sets neither shows the fan's own (no Not Set).
        let shown = StepPopover.fanToggles(.init(channelID: S.livingFanID, on: true), target)
        #expect(shown == FanState(swing: true, reversed: false))
        let stored = StepPopover.fanToggles(.init(channelID: S.livingFanID, on: true, swing: false, reversed: true), target)
        #expect(stored == FanState(swing: false, reversed: true))
        // Its step toggles: Oscillate and Direction, never Child Lock.
        #expect(FanLogic.toggles(shown, role: .setup, inRoom: false) == [.oscillate, .direction])
    }

    /// Review of 18: a Home-made SwingMode on a purifier stays "Also Sets", so the automation
    /// re-saves as it did before 18.
    @Test func aPurifiersSwingModeStaysAlsoSets() throws {
        #expect(AutomationMapping.fanToggleField(.swing, onFan: false, value: 1) == nil)
        #expect(AutomationMapping.fanToggleField(.direction, onFan: false, value: 0) == nil)
        #expect(AutomationMapping.fanToggleField(.swing, onFan: true, value: 1) == .swing)
        #expect(AutomationMapping.fanToggleField(.direction, onFan: true, value: 2) == nil)
        // What the reader makes of it: the speed as a step, the SwingMode kept as text.
        var plan = TriggerPlan(name: "Purifier", events: [.significant(.sunset, offsetMinutes: 0)])
        plan.writes = [.init(channelID: S.purifierID, field: .level, value: 50)]
        plan.otherWrites = [S.purifierID: "Swing Mode 1"]
        let room = S.bedroom()
        let draft = AutomationMapping.draft(from: plan, triggerID: "t", purifiers: [S.purifierID])
        let step = try #require(draft.steps.first)
        #expect(step.swing == nil && step.reversed == nil && step.other == "Swing Mode 1")
        #expect(AutomationChecks.problems(draft, AutomationVocabulary(room: room)).isEmpty)
    }

    /// Review of 18: an existing step that sets no toggle shows the fan's own state but stays
    /// unset, so saving adds nothing; flipping one sets only that one.
    @Test func anExistingStepGainsNoTogglesUntilOneIsFlipped() throws {
        let target = try #require(AutomationVocabulary(room: livingRoom).target(S.livingFanID))
        let existing = AutomationDraft.Step(channelID: S.livingFanID, on: true, level: 60)
        #expect(StepPopover.fanToggles(existing, target) == FanState(swing: true, reversed: false))
        let draft = AutomationDraft(name: "Old", start: .sun(.sunset, offsetMinutes: 0), steps: [existing])
        #expect(!AutomationMapping.plan(for: draft).writes.contains { $0.field == .swing || $0.field == .direction })
        let flipped = AutomationOptions.settingFanToggle(existing, .oscillate, false)
        #expect(flipped.swing == false && flipped.reversed == nil)
        // A new step still starts from the fan.
        let new = AutomationOptions.currentStep(target)
        #expect(new.swing == true && new.reversed == false)
    }

    @Test func theStepStatusNamesItsToggles() {
        let step = AutomationDraft.Step(channelID: S.livingFanID, on: true, level: 60, swing: true, reversed: false)
        #expect(AutomationLabels.stepStatus(step) == "Turns On at 60% · Oscillating · Air Down")
        #expect(AutomationLabels.stepStatus(.init(channelID: S.livingFanID, on: true, level: 60)) == "Turns On at 60%")
    }

    @Test func togglesTheFanLacksAreProblems() throws {
        let vocabulary = AutomationVocabulary(room: kitchen)
        let pedestal = try #require(vocabulary.targets.first { $0.name == "Pedestal Fan" })
        let draft = AutomationDraft(name: "Kitchen Fan", start: .sun(.sunset, offsetMinutes: 0),
                                    steps: [.init(channelID: pedestal.id, on: true, reversed: true)])
        #expect(AutomationChecks.problems(draft, vocabulary).contains("Pedestal Fan has no Direction to set."))
        let fine = AutomationDraft(name: "Kitchen Fan", start: .sun(.sunset, offsetMinutes: 0),
                                   steps: [.init(channelID: pedestal.id, on: true, swing: false)])
        #expect(AutomationChecks.problems(fine, vocabulary).isEmpty)
    }

    @Test func theSampleFanDraftSavesInTheSampleHome() async throws {
        let store = S(room: livingRoom)
        let draft = try #require(S.sampleDraft(.fan))
        let result = await store.saveAutomation(draft, enable: true)
        guard case .saved = result else { Issue.record("not saved: \(result)"); return }
        let saved = try #require(store.room?.automations.last?.draft)
        #expect(saved.steps.first?.swing == true && saved.steps.first?.reversed == false)
        let description = AutomationText.describe(saved, in: AutomationVocabulary(room: livingRoom))
        #expect(description.contains("Ceiling Fan at 60%, oscillating, air down"))
    }

    // MARK: A5 The fan's light

    /// 18b item 2: the fan's light is in Lights only, with no squircle of its own on the card.
    @Test func theFansLightHasNoSquircleOfItsOwn() {
        let arranged = RoomArrangement.arrange(livingRoom, RoomChoices())
        #expect(DeviceInventory.shortcuts(in: arranged).map(\.name) == ["Ceiling Fan"])
        #expect(arranged.lights.map(\.name).contains("Fan Light"), "still in the room's Lights")
        let lights = FanLight.lights(fans: arranged.air, lights: arranged.lights, sources: livingRoom.lights, choices: RoomChoices())
        #expect(lights.values.map(\.name) == ["Fan Light"])
        #expect(DeviceInventory.cardTypes(in: arranged).contains(.accessory(.fan)))
        #expect(!DeviceInventory.cardTypes(in: arranged).contains(.accessory(.light)))
    }

    @Test func aRelaysLightStaysInLightsAndIsFound() throws {
        let bedroom = S.bedroom()
        // The sample's wall switch has its fan side shown as a fan (31).
        let arranged = RoomArrangement.arrange(bedroom, S.sampleChoices)
        let shortcuts = DeviceInventory.shortcuts(in: arranged).map(\.name)
        #expect(!shortcuts.contains("Ceiling Light"))
        #expect(arranged.lights.map(\.name).contains("Ceiling Light"), "the relay's light isn't hidden from Lights")
        let fan = try #require(arranged.air.first { $0.kind == .fan })
        let found = FanLight.light(for: fan, lights: arranged.lights, sources: bedroom.lights, choices: S.sampleChoices)
        #expect(found.light?.name == "Ceiling Light" && found.finding == .relay)
        // A fan whose accessory has no light gets none.
        let kitchenArranged = RoomArrangement.arrange(kitchen, RoomChoices())
        #expect(FanLight.lights(fans: kitchenArranged.air, lights: kitchenArranged.lights, sources: kitchen.lights,
                                choices: RoomChoices()).isEmpty)
    }

    // MARK: 18b item 4 Finding a ceiling fan's light

    private func ceilingFan(lights: [Channel]) -> (fan: Device, light: Device) {
        let fan = Device(id: "acc" + FanLight.airSuffix, name: "Fan", kind: .fan, reachable: true, unreachableSince: nil,
                         channels: [Channel(id: "acc.fan", name: "Fan", isOn: true, level: 50, fan: FanState(reversed: false))])
        let light = Device(id: "acc", name: "Fan", kind: .light, reachable: true, unreachableSince: nil, channels: lights)
        return (fan, light)
    }

    private func found(_ fan: Device, _ sources: [Device], groups: [LightGroup] = [], choices: RoomChoices = RoomChoices())
        -> (light: Device?, finding: FanLight.Finding) {
        let room = RoomSnapshot(id: "r", name: "Room", sensors: [], scenes: [], lights: sources, air: [fan], media: [],
                                thermostats: [], fixtures: [], lightGroups: groups)
        let arranged = RoomArrangement.arrange(room, choices)
        return FanLight.light(for: arranged.air[0], lights: arranged.lights, sources: room.lights, choices: choices)
    }

    @Test func aCeilingFansOneLightIsFound() {
        let (fan, light) = ceilingFan(lights: [Channel(id: "acc.light", name: "Light", isOn: true, level: 40)])
        let result = found(fan, [light])
        #expect(result.light?.channels.map(\.id) == ["acc.light"] && result.finding == .fanService(channels: 1))
    }

    /// 18 missed a fan's light that was in a service group (or one of two lights on the fan).
    @Test func aCeilingFansLightInAGroupIsStillFound() {
        let (fan, light) = ceilingFan(lights: [Channel(id: "acc.light", name: "Light", isOn: false, level: 40)])
        let lamp = Device(id: "lamp", name: "Lamp", kind: .light, reachable: true, unreachableSince: nil,
                          channels: [Channel(id: "lamp.c", name: "Lamp", isOn: true, level: 40)])
        let result = found(fan, [light, lamp], groups: [LightGroup(id: "g", name: "Ceiling", channelIDs: ["acc.light", "lamp.c"])])
        #expect(result.light?.channels.map(\.id) == ["acc.light"])
        #expect(result.light?.memberCount == nil, "the light alone, not its group")
    }

    @Test func aCeilingFanWithTwoLightsGetsBoth() {
        let (fan, light) = ceilingFan(lights: [Channel(id: "acc.up", name: "Uplight", isOn: true, level: 40),
                                               Channel(id: "acc.down", name: "Downlight", isOn: false, level: nil)])
        let result = found(fan, [light])
        #expect(result.light?.channels.map(\.id) == ["acc.up", "acc.down"] && result.finding == .fanService(channels: 2))
    }

    @Test func aHiddenLightOrAPlainSwitchIsNotTheFansLight() {
        let (fan, light) = ceilingFan(lights: [Channel(id: "acc.light", name: "Light", isOn: true, level: 40)])
        #expect(found(fan, [light], choices: RoomChoices(hiddenChannelIDs: ["acc.light"])).light == nil)
        var plain = Channel(id: "acc.switch", name: "Switch", isOn: true, level: nil)
        plain.canBeFan = true
        plain.lightByDefault = false
        let (switchFan, switchLight) = ceilingFan(lights: [plain])
        #expect(found(switchFan, [switchLight]).light == nil)
        #expect(found(switchFan, [switchLight]).finding == .none("only switches not marked as lights"))
    }

    /// The debug log says which light each fan found, by shape and count, never a name.
    @Test func theDebugLogNamesNoDevice() {
        let arranged = RoomArrangement.arrange(livingRoom, RoomChoices())
        let lines = FanLight.debugLines(fans: arranged.air, lights: arranged.lights, sources: livingRoom.lights, choices: RoomChoices())
        #expect(lines == ["fan light: fan 1 (fan service) light: 1 light channel on its accessory"])
        #expect(!lines.joined().contains("Ceiling") && !lines.joined().contains("Fan Light"))
    }

    // MARK: 18b item 4 The popover's Light toggle

    @Test func theLightToggleIsInTheRoomPopoverOnly() {
        #expect(FanLogic.toggles(full, role: .setup, inRoom: true, hasLight: true) == [.oscillate, .direction, .light, .childLock])
        #expect(FanLogic.toggles(full, role: .everyday, inRoom: true, hasLight: true) == [.oscillate, .direction, .light])
        #expect(FanLogic.toggles(full, role: .setup, inRoom: false, hasLight: true) == [.oscillate, .direction])
        #expect(FanLogic.toggles(nil, role: .everyday, inRoom: true, hasLight: true) == [.light], "a switch fan with a light")
        #expect(FanLogic.toggles(full, role: .everyday, inRoom: true) == [.oscillate, .direction])
    }

    @Test func theSampleLightTurnsOffFromTheFan() async throws {
        let store = S(room: livingRoom)
        let arranged = RoomArrangement.arrange(livingRoom, RoomChoices())
        let light = try #require(FanLight.lights(fans: arranged.air, lights: arranged.lights, sources: livingRoom.lights,
                                                 choices: RoomChoices()).values.first)
        _ = await store.write(light.channels.map { ChannelWrite(channelID: $0.id, on: false, level: nil) })
        #expect(store.room?.lights.first { $0.name == "Fan Light" }?.isOn == false)
    }

    // MARK: 18b item 5 The gold light on the fan's icon

    @Test func aFanWithALightDefaultsToTheLightAndFanIcon() {
        #expect(FanLight.icon(chosen: nil, kindDefault: "fan.fill", hasLight: true) == "fan.and.light.ceiling.fill")
        #expect(FanLight.icon(chosen: nil, kindDefault: "fan.fill", hasLight: false) == "fan.fill")
        #expect(FanLight.icon(chosen: "fan.desk.fill", kindDefault: "fan.fill", hasLight: true) == "fan.desk.fill",
                "a chosen icon stays")
        #expect(FanLightOverlay.hasLight("fan.and.light.ceiling.fill") && FanLightOverlay.hasLight("fan.and.light.ceiling"))
        #expect(!FanLightOverlay.hasLight("fan.desk.fill"), "an icon without a light part shows no gold")
    }

    @Test func voiceOverSaysWhetherTheLightIsOn() {
        var light = Device(id: "l", name: "Light", kind: .light, reachable: true, unreachableSince: nil,
                           channels: [Channel(id: "l.c", name: "Light", isOn: true, level: 40)])
        #expect(FanLight.accessibilityValue(status: "60%", light: light) == "60%, light on")
        light.channels[0].isOn = false
        #expect(FanLight.accessibilityValue(status: "60%", light: light) == "60%, light off")
        #expect(FanLight.accessibilityValue(status: "60%", light: nil) == "60%")
    }

    // MARK: A6 Spin

    @Test func onlyAFanThatsOnSpinsAndFasterWhenFaster() {
        #expect(DeviceSymbol.spins(name: "fan.fill", isFan: true, active: true, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.spins(name: "fan.fill", isFan: true, active: false, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.spins(name: "fan.fill", isFan: true, active: true, animates: false, reduceMotion: false))
        #expect(!DeviceSymbol.spins(name: "fan.desk.fill", isFan: false, active: true, animates: true, reduceMotion: false),
                "a light with a fan icon never spins")
        #expect(FanSpeed.spinSpeed(10) < FanSpeed.spinSpeed(50))
        #expect(FanSpeed.spinSpeed(50) < FanSpeed.spinSpeed(100))
        #expect(FanSpeed.spinSpeed(nil) == 1)
    }

    /// 18b item 3, 18c: `.rotate.byLayer` turned the ceiling fans whole (mount and all) in the
    /// iOS 27.2 simulator, and 18b's pulse looked wrong, so the filled ceiling fans turn drawn
    /// blades under their still mount (B) and nothing pulses; only symbols whose blades turn alone
    /// spin; off, a place that doesn't animate, and Reduce Motion keep every one still.
    @Test func ceilingFansTurnDrawnBladesAndNothingPulses() {
        func motion(_ name: String, active: Bool = true, animates: Bool = true, reduceMotion: Bool = false) -> FanMotion {
            DeviceSymbol.motion(name: name, isFan: true, active: active, animates: animates, reduceMotion: reduceMotion)
        }
        for name in ["fan.ceiling.fill", "fan.and.light.ceiling.fill"] {
            #expect(motion(name) == .ceiling, "\(name) should turn its drawn blades")
            #expect(motion(name, active: false) == .none, "\(name) moves while off")
            #expect(motion(name, animates: false) == .none, "\(name) moves in a Do row")
            #expect(motion(name, reduceMotion: true) == .none, "\(name) moves under Reduce Motion")
        }
        // The outline ceiling fans (not offered in Change Icon) and wind stay still, never pulse.
        for name in ["fan.ceiling", "fan.and.light.ceiling", "wind"] {
            #expect(motion(name) == .none, "\(name) would turn whole")
        }
        for name in ["fan", "fan.fill", "fanblades.fill", "fan.circle.fill", "fan.desk.fill", "fan.floor.fill", "fan.oscillation.fill"] {
            #expect(motion(name) == .spin)
            #expect(motion(name, reduceMotion: true) == .none)
        }
        // Every Change Icon option but wind, and the defaults, moves; none in two ways.
        for name in LightIcons.fanOptions + ["fan.fill", FanLight.lightFanSymbol] where name != "wind" {
            #expect(motion(name) != .none, "\(name) doesn't move")
            #expect(motion(name, reduceMotion: true) == .none, "\(name) moves under Reduce Motion")
            #expect(!(DeviceSymbol.spinningFans.contains(name) && DeviceSymbol.ceilingFans.contains(name)))
        }
        #expect(DeviceSymbol.motion(name: "fan.ceiling.fill", isFan: false, active: true, animates: true, reduceMotion: false) == .none,
                "a light with a ceiling fan icon never turns")
    }

    /// 18c: the drawn blades turn faster at a higher speed, stay inside the symbol's frame at every
    /// angle, and never cover the still mount and hub (they're cleared around them).
    @Test func ceilingBladesTurnWithSpeedInsideTheSymbol() {
        typealias C = CeilingFanSymbol
        #expect(C.angle(at: 0.2, speed: FanSpeed.spinSpeed(20)) < C.angle(at: 0.2, speed: FanSpeed.spinSpeed(90)))
        #expect(C.angle(at: 0, speed: 1) == 0)
        let frame = CGRect(origin: .zero, size: C.symbolSize)
        for step in 0..<36 {
            let bounds = C.blades(at: Double(step) * .pi / 18, .identity).boundingRect
            #expect(frame.contains(bounds), "blades leave the symbol at \(step * 10)°")
            #expect(bounds.minY > 100, "blades reach the mount at \(step * 10)°")
        }
        // The still parts sit inside the cleared area, so a gap is left around them.
        let still = C.still(.identity), clearing = C.clearing(.identity)
        #expect(clearing.boundingRect.contains(still.boundingRect.intersection(clearing.boundingRect)))
        #expect(clearing.contains(C.hub) && still.contains(C.hub))
        #expect(clearing.contains(CGPoint(x: C.hub.x + 53, y: C.hub.y)) && !still.contains(CGPoint(x: C.hub.x + 53, y: C.hub.y)))
    }

    /// 18d, 18e: a blade on top (the near side) is drawn whole in front and cuts a gap out of the
    /// stalk and hub; one at the bottom (the far side) stays behind, cleared as before; and blades
    /// change sides edge-on, away from the stalk and hub.
    @Test func ceilingBladesOnTopCrossInFrontOfTheStalk() {
        typealias C = CeilingFanSymbol
        let up = 3 * Double.pi / 2, down = Double.pi / 2
        #expect(C.isFront(up) && !C.isFront(down))
        #expect(!C.isFront(0) && !C.isFront(.pi), "edge-on counts as behind")

        // At `up`, one blade points straight up over the collar and the one opposite points down.
        let front = C.blades(at: up, front: true, .identity), behind = C.blades(at: up, front: false, .identity)
        let onStalk = CGPoint(x: C.hub.x, y: 138), belowHub = CGPoint(x: C.hub.x, y: 226)
        #expect(C.stalk.contains(onStalk) && !C.clearing(.identity).contains(belowHub))
        #expect(front.contains(onStalk) && !behind.contains(onStalk), "the top blade is in front")
        #expect(behind.contains(belowHub) && !front.contains(belowHub), "the bottom blade is behind")
        // The stalk is cut where the blade crosses, with the symbol's gap beside its edge.
        let still = C.still(at: up, .identity)
        #expect(!still.contains(onStalk), "the stalk isn't cut around the blade in front")
        let edge = front.boundingRect.minY
        #expect(!still.contains(CGPoint(x: C.hub.x, y: edge - C.gap * 0.6)), "no gap above the blade")
        #expect(C.still(.identity).contains(CGPoint(x: C.hub.x, y: edge - C.gap * 1.5))
                && still.contains(CGPoint(x: C.hub.x, y: edge - C.gap * 1.5)), "the stalk is cut too far")
        // The hub stays whole.
        #expect(still.contains(C.hub) && still.contains(CGPoint(x: C.hub.x, y: C.hub.y - 30)))

        // A blade within 15° of edge-on stays clear of the stalk (with the symbol's gap), of the
        // hub (with its margin) and of the area blades behind are cleared from, so changing sides
        // there doesn't pop.
        for degrees in stride(from: -15.0, through: 15.0, by: 1) {
            for end in [0.0, Double.pi] {
                let one = C.blade(at: end + degrees * .pi / 180)
                let cover = one.union(one.strokedPath(StrokeStyle(lineWidth: C.gap * 2)))
                #expect(C.stalk.intersection(cover).boundingRect.isEmpty, "a blade \(degrees)° from edge-on reaches the stalk")
                #expect(Self.overlap(one, C.clearing(.identity)) < 10, "a blade \(degrees)° from edge-on is cleared")
            }
        }
    }

    /// How much two paths overlap, in points on a half-unit grid: a shared edge (a blade trimmed to
    /// the hub's margin) counts as a few points at most, where a boolean intersection's bounding box
    /// would be the whole edge.
    static func overlap(_ a: Path, _ b: Path) -> Int {
        let r = a.boundingRect.intersection(b.boundingRect)
        guard !r.isNull else { return 0 }
        var count = 0
        for x in stride(from: r.minX.rounded(.down) + 0.25, through: r.maxX, by: 0.5) {
            for y in stride(from: r.minY.rounded(.down) + 0.25, through: r.maxY, by: 0.5) {
                let point = CGPoint(x: x, y: y)
                if a.contains(point) && b.contains(point) { count += 1 }
            }
        }
        return count
    }

    /// 18e ("Would expect to see most of the top blade here"): a blade pointing
    /// up shows whole above the hub, reaching well past it and as wide as the collar, in front of
    /// the stalk, hub and light; it can't shrink back into the hub.
    @Test func ceilingTopBladeShowsAboveTheHub() {
        typealias C = CeilingFanSymbol
        let up = 3 * Double.pi / 2
        let front = C.blades(at: up, front: true, .identity)
        let hubTop = C.hub.y - C.hubRadii.height
        let bounds = front.boundingRect
        // Whole above the hub, its full squashed length showing: at least 30 units tall and 60 wide.
        #expect(bounds.maxY <= hubTop + 0.5, "the top blade dips into the hub")
        #expect(hubTop - bounds.minY >= 30, "the top blade is only \(hubTop - bounds.minY) units above the hub")
        #expect(bounds.width >= 60, "the top blade is only \(bounds.width) units wide")
        // Nothing still is drawn over it: the still parts (and so the light, masked to them) are cut
        // around the whole blade.
        #expect(Self.overlap(C.still(at: up, .identity), front) == 0, "the stalk or hub covers the top blade")
        // No blade, at any angle, crosses the hub, so the hub and light are never cut.
        for step in 0..<36 {
            #expect(Self.overlap(C.blades(at: Double(step) * .pi / 18, .identity), C.hubOval) == 0,
                    "a blade crosses the hub at \(step * 10)°")
        }
        for y in stride(from: bounds.minY + 2, through: C.hub.y - C.rootRadii.height - 1, by: 2) {
            #expect(front.contains(CGPoint(x: C.hub.x, y: y)))
        }
        // Side blades are as 18d left them: from the hub's margin out to the symbol's reach, and as
        // thick at the tip.
        let side = C.blades(at: 0, front: false, .identity).boundingRect
        #expect(abs(side.maxX - (C.hub.x + 135)) < 0.5 && abs(side.minX - (C.hub.x - 135)) < 0.5)
        let right = C.blade(at: 0).boundingRect
        #expect(right.minX > C.hub.x + 53 && right.minX < C.hub.x + 56.5 && abs(right.height - 74 * C.squash) < 0.5)
    }

    // MARK: A7 Icons

    @Test func changeIconOffersFanSymbolsThatExist() {
        #expect(LightIcons.canChoose(.fan))
        #expect(LightIcons.options(for: .fan) == LightIcons.fanOptions)
        for symbol in LightIcons.fanOptions {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
            #expect(LightIcons.fanLabel(symbol) != symbol, "\(symbol) has no VoiceOver name")
        }
        for symbol in DeviceSymbol.spinningFans.union(DeviceSymbol.ceilingFans).union(DeviceSymbol.stillFans) {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
        }
    }

    // MARK: A8 Auto on the room card

    @Test func aPurifierOrFanInAutoReadsAuto() throws {
        let purifier = try #require(S.bedroom().air.first { $0.kind == .purifier })
        #expect(purifier.valueText == "Auto")
        var manual = purifier
        manual.channels[0].purifier?.mode = .manual
        #expect(manual.valueText == "25%")
        var off = purifier
        off.channels[0].isOn = false
        #expect(off.valueText == "Off")

        var fan = try #require(kitchen.air.first { $0.kind == .fan })
        #expect(fan.valueText == "67%")
        fan.channels[0].fan?.mode = .auto
        #expect(fan.valueText == "Auto")
        #expect(fan.isAuto)
    }
}
