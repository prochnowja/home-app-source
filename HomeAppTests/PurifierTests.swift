import Foundation
import Testing
@testable import HomeApp

/// 17 - Air Purifier Popover: speed snapping (A2), Auto / Manual (A3), which rows show (A4), the
/// purifier step's mode saved and read back (A5), and air quality as a When (A6). Everything
/// uses the made-up sample home.
@MainActor
struct PurifierTests {
    private typealias S = SampleHomeStore
    private let room = SampleHomeStore.bedroom()
    private var vocabulary: AutomationVocabulary { AutomationVocabulary(room: room) }
    private let full = PurifierState(mode: .auto, activity: .purifying, airQuality: 1, pm25: 6, filterLife: 72,
                                     filterChange: false, canResetFilter: true, childLock: false)

    // MARK: A2 Speed

    @Test func aFineStepKeepsTheStickyTenPercentStops() {
        for step in [nil, 1.0, 0.5] as [Double?] {
            #expect(!PurifierSpeed.usesDeviceStep(step))
            #expect(PurifierSpeed.snap(41.6, step: step) == 40)
            #expect(PurifierSpeed.snap(45.4, step: step) == 45)
            #expect(PurifierSpeed.snap(0, step: step) == 1)
            #expect(PurifierSpeed.snap(130, step: step) == 100)
            #expect(PurifierSpeed.isStop(40, step: step))
            #expect(!PurifierSpeed.isStop(45, step: step))
        }
    }

    @Test func aCoarseStepSnapsToTheDevicesOwnSpeeds() {
        // Four speeds.
        #expect(PurifierSpeed.usesDeviceStep(25))
        #expect(PurifierSpeed.snap(41, step: 25) == 50)
        #expect(PurifierSpeed.snap(30, step: 25) == 25)
        #expect(PurifierSpeed.snap(2, step: 25) == 25, "never below the first speed, since 0 is off")
        #expect(PurifierSpeed.snap(100, step: 25) == 100)
        // A step of 33 in 0–100: its own 33, 66 and 99, never a 100 it doesn't have.
        #expect(PurifierSpeed.snap(41, step: 33) == 33)
        #expect(PurifierSpeed.snap(60, step: 33) == 66)
        #expect(PurifierSpeed.snap(100, step: 33) == 99)
        // Three speeds as 0–3 in steps of 1: a third each.
        let third = PurifierSpeed.percentStep(step: 1, minimum: 0, maximum: 3)
        #expect(third.map { abs($0 - 100.0 / 3) < 0.001 } == true)
        #expect(PurifierSpeed.snap(60, step: third) == 67)
        #expect(PurifierSpeed.snap(95, step: third) == 100)
        // Every speed is a stop for the haptic; the stops don't fight the step (no 40 or 60).
        #expect(PurifierSpeed.isStop(75, step: 25))
        #expect(PurifierSpeed.snap(40, step: 25) == 50)
    }

    @Test func voiceOverMovesOneSpeedOrTenPercent() {
        #expect(PurifierSpeed.adjusted(50, up: true, step: 25) == 75)
        #expect(PurifierSpeed.adjusted(25, up: false, step: 25) == 25)
        #expect(PurifierSpeed.adjusted(45, up: true, step: nil) == 50)
        #expect(PurifierSpeed.adjusted(45, up: false, step: nil) == 40)
        #expect(PurifierSpeed.percentStep(step: 1, minimum: 0, maximum: 100) == 1)
        #expect(PurifierSpeed.percentStep(step: nil, minimum: 0, maximum: 100) == nil)
    }

    @Test func aSpeedSetInAutoSwitchesToManualFirst() {
        let inAuto = PurifierLogic.speedWrite(channelID: "p", level: 40, mode: .auto)
        #expect(inAuto == ChannelWrite(channelID: "p", on: true, level: 40, purifierMode: .manual))
        let inManual = PurifierLogic.speedWrite(channelID: "p", level: 40, mode: .manual)
        #expect(inManual == ChannelWrite(channelID: "p", on: true, level: 40))
        // A purifier without Auto / Manual gets the speed alone.
        #expect(PurifierLogic.speedWrite(channelID: "p", level: 40, mode: nil).purifierMode == nil)
    }

    @Test func theSampleHomeWritesManualAndSpeedFromAuto() async throws {
        let store = SampleHomeStore()
        _ = await store.write([PurifierLogic.speedWrite(channelID: S.purifierID, level: 50, mode: .auto)])
        let channel = try #require(store.room?.air.flatMap(\.channels).first { $0.id == S.purifierID })
        #expect(channel.level == 50)
        #expect(channel.purifier?.mode == .manual)
    }

    // MARK: A1 and A3 Status and Auto / Manual

    @Test func theStatusReadsTheModeAndWhetherItsPurifying() {
        #expect(PurifierLogic.status(isOn: true, reachable: true, level: 25, state: full) == "Auto · Purifying")
        var idle = full
        idle.activity = .idle
        #expect(PurifierLogic.status(isOn: true, reachable: true, level: 25, state: idle) == "Auto · Idle")
        var manual = full
        manual.mode = .manual
        #expect(PurifierLogic.status(isOn: true, reachable: true, level: 40, state: manual) == "On · 40%")
        #expect(PurifierLogic.status(isOn: true, reachable: true, level: 40, state: PurifierState()) == "On · 40%")
        #expect(PurifierLogic.status(isOn: false, reachable: true, level: 40, state: full) == "Off")
        #expect(PurifierLogic.status(isOn: true, reachable: false, level: 40, state: full) == "No Response")
    }

    @Test func autoManualWritesTheModeAndIsHiddenWithoutIt() {
        #expect(PurifierLogic.modeWrite(channelID: "p", mode: .auto) == ChannelWrite(channelID: "p", purifierMode: .auto))
        #expect(PurifierLogic.rows(full, isOn: true, role: .setup).contains(.mode))
        #expect(!PurifierLogic.rows(full, isOn: false, role: .setup).contains(.mode), "only while it's on")
        #expect(!PurifierLogic.rows(PurifierState(), isOn: true, role: .setup).contains(.mode))
        #expect(PurifierMode.manual.rawValue == 0 && PurifierMode.auto.rawValue == 1, "TargetAirPurifierState's values")
    }

    // MARK: A4 Optional rows and the Setup role

    @Test func rowsShowOnlyForWhatThePurifierHasAndSetupOnlyForSetup() {
        #expect(PurifierLogic.rows(full, isOn: true, role: .setup)
                == [.mode, .airQuality, .filter, .resetFilter, .childLock, .changeIcon])
        for role in [AppRole.everyday, .kid] {
            #expect(PurifierLogic.rows(full, isOn: true, role: role) == [.mode, .airQuality, .filter, .changeIcon])
        }
        // A speed-only purifier: power and Speed (the row itself), then Change Icon.
        #expect(PurifierLogic.rows(PurifierState(), isOn: true, role: .setup) == [.changeIcon])
        // A filter it can't reset shows its row, without Reset Filter.
        var noReset = PurifierState(filterLife: 10)
        noReset.canResetFilter = false
        #expect(PurifierLogic.rows(noReset, isOn: true, role: .setup) == [.filter, .changeIcon])
        // PM2.5 alone is enough for the chips.
        #expect(PurifierLogic.rows(PurifierState(pm25: 4), isOn: true, role: .kid) == [.airQuality, .changeIcon])
    }

    @Test func theFilterRowSaysWhenToChangeIt() {
        #expect(PurifierLogic.filterText(full) == "72% left")
        var change = full
        change.filterChange = true
        #expect(PurifierLogic.filterText(change) == "Change Filter")
        #expect(PurifierLogic.filterText(PurifierState(filterChange: false)) == nil)
    }

    @Test func theSampleHomeHasAFullPurifierAndASpeedOnlyOne() throws {
        let purifier = try #require(room.air.first { $0.kind == .purifier }?.channels.first)
        #expect(purifier.purifier == full)
        #expect(purifier.levelStep == 25)
        let office = try #require(SampleHomeStore.otherRooms().first { $0.name == "Office" })
        let desk = try #require(office.air.first { $0.kind == .purifier }?.channels.first)
        #expect(desk.purifier == PurifierState())
        #expect(desk.levelStep == nil)
    }

    // MARK: A5 The purifier step

    @Test func thePurifierStepSavesItsModeBeforeItsSpeedAndReadsItBack() {
        let auto = AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)),
                                   steps: [.init(channelID: S.purifierID, on: true, mode: .auto)])
        let plan = AutomationMapping.plan(for: auto)
        #expect(plan.writes == [.init(channelID: S.purifierID, field: .mode, value: 1),
                                .init(channelID: S.purifierID, field: .power, value: 1)])
        #expect(AutomationMapping.draft(from: plan, triggerID: nil).steps == auto.steps)

        let manual = AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)),
                                     steps: [.init(channelID: S.purifierID, on: true, level: 75, mode: .manual)])
        let manualPlan = AutomationMapping.plan(for: manual)
        #expect(manualPlan.writes == [.init(channelID: S.purifierID, field: .mode, value: 0),
                                      .init(channelID: S.purifierID, field: .level, value: 75),
                                      .init(channelID: S.purifierID, field: .power, value: 1)])
        #expect(AutomationMapping.draft(from: manualPlan, triggerID: nil).steps == manual.steps)

        // Off sends no mode.
        let off = AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)),
                                  steps: [.init(channelID: S.purifierID, on: false, mode: .auto)])
        #expect(AutomationMapping.plan(for: off).writes == [.init(channelID: S.purifierID, field: .power, value: 0)])
    }

    @Test func aStepMadeInHomeReadsItsModeIntoTheStep() {
        // As `HomeKitStore.plan(of:)` reads Home's Target Air Purifier State action: a mode write,
        // not "Also Sets".
        var plan = TriggerPlan(name: "Made in Home")
        plan.events = [.calendar(TimeOfDay(hour: 8, minute: 0))]
        plan.writes = [.init(channelID: S.purifierID, field: .power, value: 1),
                       .init(channelID: S.purifierID, field: .mode, value: 1)]
        let draft = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(draft.steps == [.init(channelID: S.purifierID, on: true, mode: .auto)])
        #expect(draft.steps.first?.other == nil)
        #expect(draft.unsupported.isEmpty)
        // Saved again unchanged, it asks for the same writes.
        #expect(Set(AutomationMapping.plan(for: draft).writes) == Set(plan.writes))
        #expect(AutomationLabels.step(draft.steps[0]) == "On · Auto")
        #expect(AutomationLabels.stepStatus(draft.steps[0]) == "Turns On in Auto")
        #expect(AutomationText.step(draft.steps[0], vocabulary) == "Purifier on in Auto")
    }

    @Test func aModeNeedsAPurifierWithOne() throws {
        let lamp = AutomationDraft(name: "Lamp", start: .time(TimeOfDay(hour: 9, minute: 0)),
                                   steps: [.init(channelID: S.leftLampID, on: true, mode: .auto)])
        #expect(AutomationChecks.problems(lamp, vocabulary).contains("Left Lamp has no Auto or Manual to set."))
        let purifier = AutomationDraft(name: "Air", start: .time(TimeOfDay(hour: 9, minute: 0)),
                                       steps: [.init(channelID: S.purifierID, on: true, mode: .auto)])
        #expect(AutomationChecks.problems(purifier, vocabulary).isEmpty)
        let target = try #require(vocabulary.target(S.purifierID))
        #expect(target.hasMode && target.mode == .auto && target.levelStep == 25)
    }

    @Test func useCurrentSettingsAndChangeDeviceKeepTheMode() throws {
        let target = try #require(vocabulary.target(S.purifierID))
        // In Auto now: the step is Auto, without a speed.
        #expect(AutomationOptions.currentStep(target) == .init(channelID: S.purifierID, on: true, mode: .auto))
        var manual = target
        manual.mode = .manual
        #expect(AutomationOptions.currentStep(manual) == .init(channelID: S.purifierID, on: true, level: 25, mode: .manual))
        // Moved to a lamp, the mode goes; the speed stays as a level.
        let lamp = try #require(vocabulary.target(S.leftLampID))
        let moved = AutomationOptions.step(.init(channelID: S.purifierID, on: true, level: 50, mode: .manual), movedTo: lamp)
        #expect(moved == .init(channelID: S.leftLampID, on: true, level: 50))
    }

    // MARK: A6 Air quality as a When

    @Test func airQualityStartsAnAutomationAndReadsBack() throws {
        let sensor = try #require(vocabulary.airQuality.first)
        #expect(sensor.kind == .airQuality)
        #expect(!vocabulary.readings.contains { $0.kind == .airQuality }, "a start, not a condition")
        #expect(WhenOptions.sources(vocabulary, isTimer: false).contains(.reading(sensor.id)))
        // Picking it starts at Fair or worse.
        let start = WhenOptions.start(for: .reading(sensor.id), from: .time(TimeOfDay(hour: 9, minute: 0)), vocabulary: vocabulary)
        #expect(start == .reading(sensorID: sensor.id, above: true, value: 3))
        #expect(AutomationLabels.whenState(start, vocabulary) == "Fair or Worse")

        let draft = AutomationDraft(name: "Bad Air", start: start, steps: [.init(channelID: S.purifierID, on: true, level: 100, mode: .manual)])
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
        // HomeKit's threshold event at or above 3, and back.
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.events == [.threshold(characteristicID: sensor.id, minimum: 3, maximum: nil)])
        let read = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(read.start == start)
        #expect(read.steps == draft.steps)
        #expect(AutomationText.start(read.start, vocabulary) == "Purifier's air quality is fair or worse")

        // Back to Good or better: 1–2, so an unknown 0 never starts it, and it reads back.
        #expect(AirQualityLevels.label(above: false, value: 2) == "Good or Better")
        var better = draft
        better.start = .reading(sensorID: sensor.id, above: false, value: 2)
        let betterPlan = AutomationMapping.plan(for: better, airQuality: [sensor.id])
        #expect(betterPlan.events == [.threshold(characteristicID: sensor.id, minimum: 1, maximum: 2)])
        #expect(AutomationMapping.draft(from: betterPlan, triggerID: "t", airQuality: [sensor.id]).start == better.start)
        // Another sensor's "below" stays a maximum alone, and a 1–2 range on it isn't read as one.
        let light = try #require(vocabulary.readings.first)
        let below = AutomationDraft.Start.reading(sensorID: light.id, above: false, value: 2)
        #expect(AutomationMapping.plan(for: AutomationDraft(name: "L", start: below, steps: draft.steps), airQuality: [sensor.id]).events
                == [.threshold(characteristicID: light.id, minimum: nil, maximum: 2)])
        var range = TriggerPlan(name: "Range")
        range.events = [.threshold(characteristicID: light.id, minimum: 1, maximum: 2)]
        #expect(AutomationMapping.draft(from: range, triggerID: "t", airQuality: [sensor.id]).unsupported.isEmpty == false)
        #expect(AirQualityLevels.label(above: true, value: 5) == "Poor")
        var wrong = draft
        wrong.start = .reading(sensorID: sensor.id, above: true, value: 9)
        #expect(AutomationChecks.problems(wrong, vocabulary).contains("Its air quality isn't Excellent to Poor."))
    }

    @Test func thePromptKnowsAirQualityAndAuto() throws {
        let summary = AutomationPrompt.roomSummary(vocabulary, automations: [])
        #expect(summary.contains("Air quality (excellent, good, fair, inferior or poor): Purifier."))
        #expect(summary.contains("Purifier (on, off, speed 1–100%, auto or manual)"))
        #expect(AutomationPrompt.airQualityLevels == ["fair or worse", "inferior or worse", "poor", "good or better", "excellent"])

        let json = """
            {"name":"Clean Air","when":{"kind":"airQuality","sensor":"Purifier","level":"fair or worse"},
             "do":[{"device":"Purifier","power":"on","level":60,"mode":"auto"},{"device":"Left Lamp","power":"on","mode":"auto"}]}
            """
        let draft = try AutomationPrompt.draft(fromJSON: json, vocabulary: vocabulary)
        let sensor = try #require(vocabulary.airQuality.first)
        #expect(draft.start == .reading(sensorID: sensor.id, above: true, value: 3))
        // Auto chooses its own speed; a lamp has no mode.
        #expect(draft.steps.first == .init(channelID: S.purifierID, on: true, mode: .auto))
        #expect(draft.steps.last?.mode == nil)
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
    }
}
