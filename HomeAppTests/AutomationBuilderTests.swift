import Foundation
import FoundationModels
import HomeKit
import SwiftData
import Testing
@testable import HomeApp

/// 12 - Room Automations and Builder: draft validation (A6), overlaps (A6), the summary rule
/// (A8), the HomeKit mapping (A7), the room summary and the model's answer (A4), and the model
/// switch (A9). Everything uses the made-up sample home.
@MainActor
struct AutomationBuilderTests {
    private let room = SampleHomeStore.bedroom()
    private var vocabulary: AutomationVocabulary { AutomationVocabulary(room: room) }

    private typealias S = SampleHomeStore

    private func draft(_ start: AutomationDraft.Start = .time(TimeOfDay(hour: 21, minute: 0)),
                       name: String = "Test", conditions: [AutomationDraft.Condition] = [],
                       steps: [AutomationDraft.Step] = [.init(channelID: S.leftLampID, on: true)]) -> AutomationDraft {
        AutomationDraft(name: name, start: start, conditions: conditions, steps: steps)
    }

    private func problems(_ draft: AutomationDraft, otherNames: [String] = []) -> [String] {
        AutomationChecks.problems(draft, vocabulary, otherNames: otherNames)
    }

    // MARK: Save buttons

    @Test func aNewDraftOffersSaveOffAndTurnOnAndAnOpenedOneSaveThatKeepsItsState() throws {
        let automations = S.sampleAutomations()
        #expect(AutomationBuilder.SaveButtons.for(draft(), automations: automations) == .saveOffOrTurnOn)
        let on = try #require(automations.first { $0.isEnabled && $0.draft != nil })
        let off = try #require(automations.first { !$0.isEnabled && $0.draft != nil })
        #expect(AutomationBuilder.SaveButtons.for(on.draft, automations: automations) == .save(keepsOn: true))
        #expect(AutomationBuilder.SaveButtons.for(off.draft, automations: automations) == .save(keepsOn: false))
    }

    // MARK: Device and state chips

    @Test func eachDeviceOffersOnlyItsOwnStates() throws {
        let motion = try #require(vocabulary.presence.first)
        let presence = WhenOptions.states(of: .presence(sensorID: motion.id, detected: true), vocabulary: vocabulary)
        #expect(presence == [.presence(sensorID: motion.id, detected: true), .presence(sensorID: motion.id, detected: false)])
        let button = try #require(vocabulary.buttons.first)
        #expect(WhenOptions.states(of: .button(buttonID: button.id, press: .long), vocabulary: vocabulary).count == button.presses?.count)
        let light = try #require(vocabulary.readings.first)
        #expect(WhenOptions.states(of: .reading(sensorID: light.id, above: false, value: 12), vocabulary: vocabulary)
                == [.reading(sensorID: light.id, above: true, value: 12), .reading(sensorID: light.id, above: false, value: 12)])
        #expect(WhenOptions.states(of: .time(TimeOfDay(hour: 9, minute: 0)), vocabulary: vocabulary).isEmpty)
        #expect(WhenOptions.sources(vocabulary, isTimer: false).last == .sun)
    }

    @Test func changingTheDeviceKeepsAStateItHasOrStartsAtItsFirst() throws {
        let sensor = try #require(vocabulary.presence.first)
        let button = try #require(vocabulary.buttons.first)
        let light = try #require(vocabulary.readings.first)
        let empty = AutomationDraft.Start.presence(sensorID: sensor.id, detected: false, waitMinutes: 10)
        // Another presence sensor keeps "no one" and the wait.
        #expect(WhenOptions.start(for: .presence("other"), from: empty, vocabulary: vocabulary)
                == .presence(sensorID: "other", detected: false, waitMinutes: 10))
        // A different kind of device starts at its first state.
        #expect(WhenOptions.start(for: .button(button.id), from: empty, vocabulary: vocabulary) == .button(buttonID: button.id, press: .single))
        #expect(WhenOptions.start(for: .presence(sensor.id), from: .time(TimeOfDay(hour: 9, minute: 0)), vocabulary: vocabulary)
                == .presence(sensorID: sensor.id, detected: true))
        #expect(WhenOptions.start(for: .reading(light.id), from: empty, vocabulary: vocabulary)
                == .reading(sensorID: light.id, above: true, value: AutomationOptions.defaultValue(light.kind)))
        #expect(WhenOptions.start(for: .sun, from: empty, vocabulary: vocabulary) == .sun(.sunset, offsetMinutes: 0))
        // The same source changes nothing.
        let nine = AutomationDraft.Start.time(TimeOfDay(hour: 9, minute: 0))
        #expect(WhenOptions.start(for: .time, from: nine, vocabulary: vocabulary) == nine)
    }

    @Test func aStepMovedToAnotherDeviceKeepsALevelOnlyIfItHasOne() throws {
        let lamp = try #require(vocabulary.target(S.leftLampID))
        let tv = try #require(vocabulary.target(S.tvID))
        let dim = AutomationDraft.Step(channelID: S.rightLampID, on: true, level: 30)
        #expect(AutomationOptions.step(dim, movedTo: lamp) == AutomationDraft.Step(channelID: lamp.id, on: true, level: lamp.hasLevel ? 30 : nil))
        #expect(AutomationOptions.step(dim, movedTo: tv).level == (tv.hasLevel ? 30 : nil))
        #expect(AutomationOptions.step(.init(channelID: S.rightLampID, on: false), movedTo: lamp) == .init(channelID: lamp.id, on: false))
    }

    // MARK: Summaries and checks (12c)

    @Test func summariesAreOnePlainSentence() {
        #expect(SummaryRule.clean("- **Hue Motion Sensor**: turns on the lamps.") == "Hue Motion Sensor: turns on the lamps.")
        #expect(SummaryRule.clean("When someone comes in, turns on the lamps. It also runs at night.") == "When someone comes in, turns on the lamps.")
        #expect(SummaryRule.clean("  At 9 PM,\n turns off the `TV`.\n") == "At 9 PM, turns off the TV.")
        #expect(SummaryRule.clean("at sunset, turns on the lamps.") == "At sunset, turns on the lamps.")
        // A stored one with markdown is shown clean, without being rewritten.
        #expect(SummaryRule.shown(text: "**Bedtime**: lights off.", storedFingerprint: "d", description: "d") == "Bedtime: lights off.")
    }

    @Test func aConditionSetInHomeIsLeftOutOfTheDescription() {
        var kept = draft()
        kept.conditions = [.setInHome(index: 0, fingerprint: "x"), .anyoneHome(true)]
        let text = AutomationText.describe(kept, in: vocabulary)
        #expect(!text.contains("Home app") && text.contains("someone is home"))
    }

    @Test func theDeviceCheckIsAlwaysLastAndNamesWhatDoesntRespond() throws {
        let ready = AutomationChecks.lines(for: draft(), in: vocabulary, others: [])
        #expect(ready.last?.kind == .ready && ready.last?.text == "")
        let silent = AutomationChecks.lines(for: try #require(S.sampleDraft(.notResponding)), in: vocabulary, others: room.automations)
        #expect(silent.last?.kind == .notResponding && silent.last?.text.hasSuffix("not responding") == true)
        #expect(!AutomationChecks.canSave(silent))
    }

    // MARK: Validation (A6)

    @Test func aValidDraftIsReadyAndCanBeSaved() {
        let lines = AutomationChecks.lines(for: draft(), in: vocabulary, others: [])
        #expect(lines.map(\.kind) == [.ready])
        #expect(AutomationChecks.canSave(lines))
    }

    @Test func eachSampleStateShowsItsCheckLine() throws {
        let others = room.automations
        let overlaps = AutomationChecks.lines(for: try #require(S.sampleDraft(.overlaps)), in: vocabulary, others: others)
        #expect(overlaps.map(\.kind) == [.overlaps, .ready])
        // Just the other automation's title, with its ID for marking it in the list.
        let roomEmpty = try #require(others.first { $0.name == "Room Empty" })
        #expect(overlaps.first?.text == "Room Empty" && overlaps.first?.related == [roomEmpty.id])
        #expect(AutomationChecks.canSave(overlaps))

        let silent = AutomationChecks.lines(for: try #require(S.sampleDraft(.notResponding)), in: vocabulary, others: others)
        #expect(silent.map(\.kind).last == .notResponding)
        #expect(silent.first?.text.contains("Humidifier") == true)
        #expect(!AutomationChecks.canSave(silent))

        let wait = AutomationChecks.lines(for: try #require(S.sampleDraft(.cantSave)), in: vocabulary, others: others)
        #expect(wait.first?.kind == .cantSave)
        #expect(!AutomationChecks.canSave(wait))
    }

    @Test func everySampleAutomationReadsAsValidExceptTheOtherRoomsOne() {
        for automation in room.automations {
            guard let draft = automation.draft else { Issue.record("no draft for \(automation.name)"); continue }
            let found = problems(draft)
            if automation.alsoElsewhere {
                #expect(found.count == 1)
            } else {
                #expect(found.isEmpty, "\(automation.name): \(found)")
            }
        }
    }

    @Test func namesMustBeGivenAndUnique() {
        #expect(problems(draft(name: "  ")).contains("Give it a name."))
        #expect(problems(draft(name: "bedtime"), otherNames: ["Bedtime"]).contains("Another automation is named bedtime."))
        #expect(problems(draft(name: "Bedtime"), otherNames: ["Lamps"]).isEmpty)
    }

    @Test func stepsMustBeInTheRoomAndInRange() {
        // The ceiling light has no level.
        #expect(problems(draft(steps: [.init(channelID: S.ceilingLightID, on: true, level: 50)]))
                == ["Ceiling Light has no level to set."])
        #expect(problems(draft(steps: [.init(channelID: S.leftLampID, on: true, level: 0)])) == ["Left Lamp's level isn't 1–100%."])
        #expect(problems(draft(steps: [.init(channelID: S.leftLampID, on: false, level: 40)])) == ["Left Lamp can't be off at a level."])
        #expect(problems(draft(steps: [.init(channelID: "elsewhere", on: true)])) == ["A device it sets isn't in this room."])
        #expect(problems(draft(steps: [])) == ["Add something for it to do."])
        #expect(problems(draft(steps: [.init(channelID: S.leftLampID, on: true), .init(channelID: S.leftLampID, on: false)]))
                == ["Do sets the same device twice."])
        #expect(problems(draft(steps: [.init(channelID: S.leftLampID)])) == ["Left Lamp has nothing to set."])
    }

    @Test func startsAndConditionsMustBeExpressible() {
        #expect(problems(draft(.sun(.sunset, offsetMinutes: 300))) == ["Its offset from the sun is more than 4 hours."])
        #expect(problems(draft(.presence(sensorID: "nowhere", detected: true))) == ["Its sensor isn't in this room."])
        #expect(problems(draft(.button(buttonID: "nowhere", press: .single))) == ["Its button isn't in this room."])
        #expect(problems(draft(.time(TimeOfDay(hour: 25, minute: 0)))) == ["Its time isn't a time of day."])
        #expect(!problems(draft(.presence(sensorID: S.occupancyID, detected: false, waitMinutes: 10))).isEmpty)
        #expect(problems(draft(conditions: [.dark(true), .dark(false)])) == ["Only If has the same kind of condition twice."])
        #expect(problems(draft(conditions: [.between(TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 9, minute: 0))]))
                == ["Its time window needs two different times."])
        #expect(problems(draft(conditions: [.days([])])) == ["Pick at least one day."])
        var timer = draft(conditions: [.dark(true)])
        timer.isTimer = true
        #expect(problems(timer) == ["A HomeKit time automation can't have conditions or turn off after."])
    }

    @Test func partsTheAppCantChangeBlockSaving() {
        var read = draft()
        read.unsupported = ["runs the scene Movie"]
        #expect(problems(read).count == 1)
        read.unsupported = []
        read.changesOtherRooms = true
        #expect(problems(read) == ["It also changes other rooms. Change it in the Home app."])
    }

    // MARK: Overlaps (A6)

    private func automation(_ id: String, _ draft: AutomationDraft, enabled: Bool = true) -> RoomAutomation {
        var draft = draft
        draft.triggerID = id
        return SampleHomeStore.automation(draft, enabled: enabled, in: vocabulary)
    }

    @Test func overlapsNeedTheSameStartSharedDevicesAndAnOnAutomation() {
        let mine = draft(.time(TimeOfDay(hour: 23, minute: 50)), steps: [.init(channelID: S.leftLampID, on: false)])
        let near = automation("a", draft(.time(TimeOfDay(hour: 0, minute: 10)), name: "Late",
                                         steps: [.init(channelID: S.leftLampID, on: false)]))
        #expect(AutomationChecks.overlaps(mine, others: [near], in: vocabulary).map(\.text) == ["Late also turns off Left Lamp."])
        // Off, or more than half an hour apart, or no shared device: nothing.
        let off = automation("b", draft(.time(TimeOfDay(hour: 23, minute: 50)), steps: [.init(channelID: S.leftLampID, on: false)]),
                             enabled: false)
        let far = automation("c", draft(.time(TimeOfDay(hour: 1, minute: 0)), steps: [.init(channelID: S.leftLampID, on: false)]))
        let other = automation("d", draft(.time(TimeOfDay(hour: 23, minute: 50)), steps: [.init(channelID: S.tvID, on: false)]))
        #expect(AutomationChecks.overlaps(mine, others: [off, far, other], in: vocabulary).isEmpty)
    }

    @Test func overlapsSayWhenTheOtherSetsSomethingElse() {
        let mine = draft(.presence(sensorID: S.occupancyID, detected: true), steps: [.init(channelID: S.purifierID, on: true, level: 60)])
        let theirs = automation("a", draft(.presence(sensorID: S.occupancyID, detected: true), name: "Arrive",
                                           steps: [.init(channelID: S.purifierID, on: true, level: 25)]))
        #expect(AutomationChecks.overlaps(mine, others: [theirs], in: vocabulary).map(\.text) == ["Arrive sets Purifier to 25% instead."])
    }

    @Test func conditionsThatExcludeEachOtherDontOverlap() {
        let night = [AutomationDraft.Condition.between(TimeOfDay(hour: 21, minute: 0), TimeOfDay(hour: 6, minute: 0))]
        let day = [AutomationDraft.Condition.between(TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 17, minute: 0))]
        let late = [AutomationDraft.Condition.between(TimeOfDay(hour: 5, minute: 0), TimeOfDay(hour: 7, minute: 0))]
        #expect(AutomationChecks.excludeEachOther(night, day))
        #expect(!AutomationChecks.excludeEachOther(night, late))
        #expect(AutomationChecks.excludeEachOther([.dark(true)], [.dark(false)]))
        #expect(AutomationChecks.excludeEachOther([.anyoneHome(true)], [.anyoneHome(false)]))
        #expect(AutomationChecks.excludeEachOther([.days([1, 7])], [.days(Set(2...6))]))
        #expect(!AutomationChecks.excludeEachOther([.dark(true)], [.anyoneHome(true)]))
        #expect(AutomationChecks.startsTogether(.button(buttonID: "b", press: .single), .button(buttonID: "b", press: .single)))
        #expect(!AutomationChecks.startsTogether(.button(buttonID: "b", press: .single), .button(buttonID: "b", press: .long)))
        #expect(!AutomationChecks.startsTogether(.presence(sensorID: "s", detected: true), .presence(sensorID: "s", detected: false)))
    }

    // MARK: Summary rule (A8)

    @Test func aSummaryIsShownOnlyWhileItsDescriptionMatches() {
        let original = draft(steps: [.init(channelID: S.leftLampID, on: true, level: 40)])
        let description = AutomationText.describe(original, in: vocabulary)
        #expect(description == "When it's 21:00. Do: Left Lamp at 40%.")
        #expect(SummaryRule.shown(text: "Lamp up at nine.", storedFingerprint: description, description: description) == "Lamp up at nine.")
        #expect(!SummaryRule.needsWriting(storedFingerprint: description, description: description))
        #expect(SummaryRule.needsWriting(storedFingerprint: description, description: description, regenerate: true))
        #expect(SummaryRule.needsWriting(storedFingerprint: nil, description: description))

        // Changing what it does makes a new description: the old sentence isn't shown, and it's written again.
        var changed = original
        changed.steps[0].level = 70
        let newer = AutomationText.describe(changed, in: vocabulary)
        #expect(newer != description)
        #expect(SummaryRule.shown(text: "Lamp up at nine.", storedFingerprint: description, description: newer) == nil)
        #expect(SummaryRule.needsWriting(storedFingerprint: description, description: newer))

        // Renaming it doesn't change what it does.
        var renamed = original
        renamed.name = "Evening"
        #expect(AutomationText.describe(renamed, in: vocabulary) == description)
    }

    @Test func savingStoresTheSummaryOnceAndReusesTheCardsSentence() async throws {
        let container = memoryContainer()
        defer { withExtendedLifetime(container) {} }
        let store = SampleHomeStore()
        let writer = SampleAutomationWriter()
        writer.delay = .zero
        let builder = AutomationBuilder(writer: writer)
        let draft = try #require(S.sampleDraft(.overlaps))
        builder.show(draft, prompt: "", modelLine: nil)
        builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, waits: false)
        try await waitFor { builder.currentSummary(vocabulary: vocabulary) != nil }
        let sentence = try #require(builder.currentSummary(vocabulary: vocabulary))

        await builder.save(enable: true, store: store, vocabulary: vocabulary, choice: .onDevice, context: container.mainContext)
        let saved = try #require(store.room?.automations.first { $0.name == "Empty at Night" })
        #expect(saved.isEnabled)
        let summaries = try container.mainContext.fetch(FetchDescriptor<AutomationSummary>())
        #expect(summaries.count == 1)
        #expect(summaries.first?.triggerID == saved.id && summaries.first?.text == sentence)
        #expect(summaries.first?.fingerprint == AutomationText.describe(draft, in: vocabulary))
        #expect(builder.draft == nil)

        // Nothing to write for it now; the list's refresh leaves it.
        let before = summaries.first?.written
        await AutomationSummaries.refresh(store.room?.automations ?? [], stored: summaries, vocabulary: vocabulary,
                                          writer: writer, choice: .onDevice, context: container.mainContext)
        let after = try container.mainContext.fetch(FetchDescriptor<AutomationSummary>())
        #expect(after.first { $0.triggerID == saved.id }?.written == before)
    }

    @Test func saveOffLeavesItOffAndAnInvalidDraftIsntSaved() async throws {
        let container = memoryContainer()
        defer { withExtendedLifetime(container) {} }
        let store = SampleHomeStore()
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        builder.show(try #require(S.sampleDraft(.cantSave)), prompt: "", modelLine: nil)
        let count = store.room?.automations.count
        await builder.save(enable: false, store: store, vocabulary: vocabulary, choice: .onDevice, context: container.mainContext)
        #expect(store.room?.automations.count == count)
        #expect(builder.saveFailure != nil)

        builder.show(draft(name: "Quiet"), prompt: "", modelLine: nil)
        await builder.save(enable: false, store: store, vocabulary: vocabulary, choice: .onDevice, context: container.mainContext)
        #expect(store.room?.automations.first { $0.name == "Quiet" }?.isEnabled == false)
    }

    // MARK: HomeKit mapping (A7)

    @Test func everySampleAutomationRoundTripsThroughTheTriggerPlan() {
        for (draft, _) in S.sampleDrafts {
            let plan = AutomationMapping.plan(for: draft)
            #expect(AutomationMapping.draft(from: plan, triggerID: draft.triggerID) == draft, "\(draft.name)")
        }
    }

    @Test func thePlanSetsLevelsBeforePowerAndOffOnlyAsPower() {
        let plan = AutomationMapping.plan(for: draft(
            .presence(sensorID: S.occupancyID, detected: true),
            conditions: [.dark(true), .days([6, 2]), .anyoneHome(true)],
            steps: [.init(channelID: S.leftLampID, on: true, level: 40), .init(channelID: S.tvID, on: false)]))
        #expect(plan.events == [.presence(characteristicID: S.occupancyID, detected: true)])
        #expect(plan.predicates == [.dark(true), .presence(atHome: true)])
        #expect(plan.weekdays == [2, 6])
        #expect(plan.writes == [.init(channelID: S.leftLampID, field: .level, value: 40),
                                .init(channelID: S.leftLampID, field: .power, value: 1),
                                .init(channelID: S.tvID, field: .power, value: 0)])
        var timed = draft(.reading(sensorID: S.lightLevelID, above: false, value: 20))
        timed.turnOffAfterMinutes = 10
        let reading = AutomationMapping.plan(for: timed)
        #expect(reading.events == [.threshold(characteristicID: S.lightLevelID, minimum: nil, maximum: 20)])
        #expect(reading.endEvents == [.duration(seconds: 600)])
    }

    @Test func whatTheDraftCantShowIsKeptAsUnsupported() {
        var plan = TriggerPlan(name: "Two Starts")
        plan.events = [.calendar(TimeOfDay(hour: 7, minute: 0)), .significant(.sunrise, offsetMinutes: 0)]
        plan.writes = [.init(channelID: S.leftLampID, field: .power, value: 1)]
        plan.otherWrites = ["elsewhere": "Speaker volume"]
        plan.weekdays = Array(1...7)
        let read = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(read.start == .unknown("one of several things happens"))
        #expect(read.unsupported == ["more than one start", "Speaker volume"])
        // Every day reads as no Days condition.
        #expect(read.conditions.isEmpty)
        #expect(!AutomationChecks.problems(read, vocabulary).isEmpty)

        var ended = TriggerPlan(name: "Ends")
        ended.events = [.calendar(TimeOfDay(hour: 7, minute: 0))]
        ended.endEvents = [.calendar(TimeOfDay(hour: 8, minute: 0))]
        ended.writes = [.init(channelID: S.leftLampID, field: .level, value: 30), .init(channelID: S.leftLampID, field: .power, value: 0)]
        let endRead = AutomationMapping.draft(from: ended, triggerID: "u")
        #expect(endRead.unsupported == ["an end other than Turn Off After"])
        // Off at a level reads as off.
        #expect(endRead.steps == [.init(channelID: S.leftLampID, on: false, level: nil)])
    }

    // MARK: Prompt and answer (A4)

    @Test func theRoomSummaryHasNamesAndAbilitiesButNoReadings() {
        var hidden = AutomationVocabulary(room: room, hidden: [S.closetID])
        let summary = AutomationPrompt.roomSummary(hidden, automations: room.automations)
        #expect(summary.contains("Left Lamp (on, off, brightness 1–100%)"))
        #expect(summary.contains("Presence sensors: "))
        #expect(summary.contains("Buttons: Closet Button; "))
        #expect(summary.contains("Bedtime: When it's 22:30."))
        // A hidden device isn't offered; readings' values (16 lux, 23.5°) never go in.
        #expect(!summary.contains("Closet Light (on"))
        #expect(!summary.contains("16") && !summary.contains("23.5"))
        hidden = vocabulary
        #expect(hidden.offered.count == hidden.targets.count)
    }

    @Test func theAnswerIsMatchedToTheRoomsNames() throws {
        let json = """
        {"name":"Dark Arrival","when":{"kind":"sensor","sensor":"Motion Sensor","detected":true},
         "onlyIf":[{"kind":"sun","when":"dark"},{"kind":"sun","when":"daylight"},{"kind":"days","days":["Monday","Friday"]}],
         "do":[{"device":"Left Lamp","power":"on","level":140},{"device":"Ceiling Light","power":"on","level":50},
               {"device":"Garage Door","power":"on"},{"device":"TV","power":"off"}],
         "turnOffAfterMinutes":15}
        """
        let read = try AutomationPrompt.draft(fromJSON: json, vocabulary: vocabulary)
        #expect(read.name == "Dark Arrival")
        #expect(read.start == .presence(sensorID: S.occupancyID, detected: true))
        #expect(read.conditions == [.dark(true), .days([2, 6])])
        #expect(read.steps == [.init(channelID: S.leftLampID, on: true, level: 100),
                               .init(channelID: S.ceilingLightID, on: true),
                               .init(channelID: S.tvID, on: false)])
        #expect(read.turnOffAfterMinutes == 15)
        #expect(AutomationChecks.problems(read, vocabulary).isEmpty)

        let lost = try AutomationPrompt.draft(fromJSON: #"{"when":{"kind":"sensor","sensor":"Hall Sensor"},"do":[]}"#,
                                              vocabulary: vocabulary)
        #expect(lost.name == "New Automation")
        if case .unknown = lost.start {} else { Issue.record("an unknown sensor should leave the start unknown") }
        #expect(!AutomationChecks.canSave(AutomationChecks.lines(for: lost, in: vocabulary, others: [])))
    }

    // MARK: Levels (12d)

    @Test func aLightTurnedOnAlwaysGetsALevel() throws {
        var room = self.room
        let right = try #require(room.lights.firstIndex { $0.name == "Right Lamp" })
        room.lights[right].channels[0].level = 55
        let vocabulary = AutomationVocabulary(room: room)
        let json = """
        {"name":"Warm Lamps","when":{"kind":"sensor","sensor":"Motion Sensor","detected":true},
         "do":[{"device":"Left Lamp","power":"on","level":35},{"device":"Right Lamp","power":"on"},
               {"device":"Purifier","power":"on"},{"device":"Closet Light","power":"off","level":20}]}
        """
        let read = try AutomationPrompt.draft(fromJSON: json, vocabulary: vocabulary)
        // The model's level; the light's own when it gave none; a purifier's speed only if given;
        // off never has a level.
        #expect(read.steps == [.init(channelID: S.leftLampID, on: true, level: 35),
                               .init(channelID: S.rightLampID, on: true, level: 55),
                               .init(channelID: S.purifierID, on: true),
                               .init(channelID: S.closetID, on: false)])
        #expect(AutomationLabels.step(read.steps[0]) == "On · 35%")
        #expect(AutomationLabels.step(read.steps[2]) == "On")
        #expect(AutomationLabels.step(read.steps[3]) == "Off")
        #expect(AutomationPrompt.buildInstructions.contains("35%"))
    }

    @Test func aChosenLevelIsWrittenAsBrightnessAndReadBack() {
        let built = draft(.presence(sensorID: S.occupancyID, detected: true),
                          steps: [.init(channelID: S.leftLampID, on: true, level: 35)])
        let plan = AutomationMapping.plan(for: built)
        #expect(plan.writes == [.init(channelID: S.leftLampID, field: .level, value: 35),
                                .init(channelID: S.leftLampID, field: .power, value: 1)])
        let read = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(read.steps == [.init(channelID: S.leftLampID, on: true, level: 35)])
        #expect(AutomationLabels.step(read.steps[0]) == "On · 35%")
    }

    @Test func theAmbientSampleIsReady() throws {
        let ambient = try #require(S.sampleDraft(.ambient))
        #expect(problems(ambient).isEmpty)
        #expect(ambient.steps.allSatisfy { $0.level == 35 })
    }

    @Test func theGenerationSchemaBuildsForTheRoom() throws {
        _ = try AutomationSchema.make(for: vocabulary)
        let bare = AutomationVocabulary(room: RoomSnapshot(id: "r", name: "Hall", sensors: [], scenes: [],
                                                           lights: room.lights, air: [], media: [], automations: []))
        _ = try AutomationSchema.make(for: bare)
    }

    @Test func anUnavailableModelLeavesALineAndNoDraft() {
        let writer = SampleAutomationWriter()
        writer.unavailable = true
        let builder = AutomationBuilder(writer: writer)
        builder.prompt = "Lamps on at dusk"
        builder.build(vocabulary: vocabulary, automations: [], choice: .onDevice)
        #expect(builder.notice != nil)
        #expect(builder.draft == nil && builder.phase == .idle)
    }

    @Test func buildShowsTheDraftWithTheModelAndTime() async throws {
        let writer = SampleAutomationWriter()
        writer.delay = .milliseconds(10)
        let builder = AutomationBuilder(writer: writer)
        builder.prompt = "Lamps off when it empties at night"
        builder.build(vocabulary: vocabulary, automations: room.automations, choice: .onDevice)
        #expect(builder.phase == .building)
        try await waitFor { builder.phase == .draft }
        #expect(builder.draft == S.sampleDraft(.overlaps))
        #expect(builder.modelLine?.hasPrefix("On Device · ") == true)
    }

    // MARK: Review fixes, round 1

    /// B1: a start the app couldn't place can't be saved, even with things to do.
    @Test func anUnplacedStartCantBeSavedEvenWithSteps() throws {
        let json = #"{"name":"Lost","when":{"kind":"sensor","sensor":"Hall Sensor"},"do":[{"device":"Left Lamp","power":"on"}]}"#
        let lost = try AutomationPrompt.draft(fromJSON: json, vocabulary: vocabulary)
        #expect(lost.steps.count == 1)
        let lines = AutomationChecks.lines(for: lost, in: vocabulary, others: [])
        #expect(lines.contains { $0.kind == .cantSave && $0.text == "Pick what starts it." })
        #expect(!AutomationChecks.canSave(lines))
    }

    /// B2: a HomeKit time automation only starts at a time, in the picker, the checks and the save.
    @Test func aTimeAutomationOnlyStartsAtATime() {
        var timer = draft(.time(TimeOfDay(hour: 7, minute: 0)))
        timer.isTimer = true
        #expect(WhenOptions.sources(vocabulary, isTimer: timer.isTimer) == [.time])
        #expect(WhenOptions.sources(vocabulary, isTimer: false).count == vocabulary.presence.count + vocabulary.readings.count
                + vocabulary.airQuality.count + vocabulary.buttons.count + 2)
        #expect(problems(timer).isEmpty)
        timer.start = .sun(.sunset, offsetMinutes: 0)
        #expect(problems(timer) == ["A HomeKit time automation can only start at a time. Make a new one for anything else."])

        var before = TriggerPlan(name: "Wake", isTimer: true)
        before.events = [.calendar(TimeOfDay(hour: 7, minute: 0))]
        var later = before
        later.events = [.calendar(TimeOfDay(hour: 7, minute: 30))]
        #expect(ActionSetOwnership.unappliedChange(from: before, to: later, isTimer: true, ownsActions: true, hasActionSet: true) == nil)
        var sunset = before
        sunset.events = [.significant(.sunset, offsetMinutes: 0)]
        #expect(ActionSetOwnership.unappliedChange(from: before, to: sunset, isTimer: true, ownsActions: true, hasActionSet: true)
                == "A HomeKit time automation can only start at a time.")
        var dark = before
        dark.predicates = [.dark(true)]
        #expect(ActionSetOwnership.unappliedChange(from: before, to: dark, isTimer: true, ownsActions: true, hasActionSet: true) != nil)
        // An event automation can change its start.
        #expect(ActionSetOwnership.unappliedChange(from: before, to: sunset, isTimer: false, ownsActions: true, hasActionSet: true) == nil)
    }

    /// M1/M2: the app owns a set only if it made it and one automation runs it; another set's
    /// actions are read-only, and an unchanged Do (in any order) still saves.
    @Test func onlyTheAppsOwnUnsharedSetsAreChanged() {
        let owned = ActionSetOwnership.owned(recorded: ["made", "shared", "gone"], triggersPerSet: ["made": 1, "shared": 2, "scene": 1])
        #expect(owned == ["made"])
        #expect(ActionSetOwnership.canChange(setID: "made", isTriggerOwned: false, owned: owned))
        #expect(!ActionSetOwnership.canChange(setID: "shared", isTriggerOwned: false, owned: owned))
        // A user's scene named like its automation is still not the app's.
        #expect(!ActionSetOwnership.canChange(setID: "scene", isTriggerOwned: false, owned: owned))
        #expect(ActionSetOwnership.canChange(setID: "home-made", isTriggerOwned: true, owned: owned))

        var before = TriggerPlan(name: "Evening")
        before.events = [.significant(.sunset, offsetMinutes: 0)]
        before.writes = [.init(channelID: S.leftLampID, field: .power, value: 1), .init(channelID: S.leftLampID, field: .level, value: 40)]
        before.lockedScene = "Evening"
        var reordered = before
        reordered.writes.reverse()
        reordered.events = [.significant(.sunset, offsetMinutes: 30)]
        #expect(ActionSetOwnership.unappliedChange(from: before, to: reordered, isTimer: false, ownsActions: false, hasActionSet: true) == nil)
        var dimmer = before
        dimmer.writes[1].value = 20
        #expect(ActionSetOwnership.unappliedChange(from: before, to: dimmer, isTimer: false, ownsActions: false, hasActionSet: true)
                == "Its actions are the scene Evening. Change them in the Home app.")
        #expect(ActionSetOwnership.unappliedChange(from: before, to: dimmer, isTimer: false, ownsActions: true, hasActionSet: true) == nil)
        #expect(ActionSetOwnership.unappliedChange(from: before, to: dimmer, isTimer: false, ownsActions: true, hasActionSet: false) != nil)

        // The locked scene survives the round trip, so the card keeps Do read-only.
        let read = AutomationMapping.draft(from: before, triggerID: "t")
        #expect(read.lockedScene == "Evening")
        #expect(AutomationMapping.plan(for: read).lockedScene == "Evening")
        #expect(AutomationChecks.problems(read, vocabulary).isEmpty)
    }

    /// M3: each condition predicate the save path builds reads back as the same condition. A
    /// reading condition needs an `HMCharacteristic`, which can't be made without a home, so it
    /// isn't covered here.
    @Test func conditionPredicatesReadBackAsBuilt() throws {
        let conditions: [TriggerPlan.Predicate] = [
            .between(TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 17, minute: 30)),
            .between(TimeOfDay(hour: 22, minute: 15), TimeOfDay(hour: 6, minute: 0)),
            .dark(true), .dark(false), .presence(atHome: true), .presence(atHome: false),
        ]
        for condition in conditions {
            let (built, ok) = HomeKitStore.predicate([condition], characteristics: [:])
            #expect(ok)
            let predicate = try #require(built)
            #expect(HomeKitStore.predicates(matching: predicate, characteristics: []) == [condition], "\(condition)")
        }
        let together: [TriggerPlan.Predicate] = [conditions[1], .dark(true), .presence(atHome: true)]
        let (built, ok) = HomeKitStore.predicate(together, characteristics: [:])
        #expect(ok)
        #expect(HomeKitStore.predicates(matching: try #require(built), characteristics: []) == together)
        // If HomeKit hands back one flat AND, the window's two comparisons still read as one.
        let window = try #require(HomeKitStore.predicate([conditions[0]], characteristics: [:]).0 as? NSCompoundPredicate)
        let darkPart = try #require(HomeKitStore.predicate([.dark(true)], characteristics: [:]).0)
        let flat = NSCompoundPredicate(andPredicateWithSubpredicates: (window.subpredicates as? [NSPredicate] ?? []) + [darkPart])
        #expect(HomeKitStore.predicates(matching: flat, characteristics: []) == [conditions[0], .dark(true)])
        #expect(HomeKitStore.predicate([], characteristics: [:]).0 == nil)
        // A reading on a characteristic that isn't in the room fails instead of saving without it.
        #expect(!HomeKitStore.predicate([.characteristic(id: "gone", above: true, value: 1)], characteristics: [:]).ok)
    }

    /// From sunset with an offset to sunrise: a window Home can set that this app doesn't read.
    private static func sunWindow(offsetMinutes: Int) -> NSPredicate {
        HMEventTrigger.predicate(
            forEvaluatingTriggerOccurringBetweenSignificantEvent: HMSignificantTimeEvent(significantEvent: .sunset, offset: DateComponents(minute: offsetMinutes)),
            secondSignificantEvent: HMSignificantTimeEvent(significantEvent: .sunrise, offset: nil))
    }

    /// 12b: a condition this app can't read (here, after a time, as another app might set it) is
    /// kept as it is beside the ones it reads, written back unchanged, and doesn't block saving.
    @Test func aConditionSetElsewhereIsKeptAndTheRestStaysEditable() throws {
        let unknown = Self.sunWindow(offsetMinutes: -30)
        let home = try #require(HomeKitStore.predicate([.presence(atHome: true)], characteristics: [:]).0)
        let mixed = NSCompoundPredicate(andPredicateWithSubpredicates: [home, unknown])

        let read = HomeKitStore.conditions(of: mixed, characteristics: [])
        #expect(read == [.presence(atHome: true), .preserved(index: 1, fingerprint: HomeKitStore.canonical(unknown))])

        // Rebuilt from what was read, with the original for the kept part: the same predicate.
        let (rebuilt, ok) = HomeKitStore.predicate(read, characteristics: [:], original: mixed)
        #expect(ok)
        #expect(HomeKitStore.canonical(try #require(rebuilt)) == HomeKitStore.canonical(mixed))

        // Changing what it reads keeps the other part intact.
        let edited = [TriggerPlan.Predicate.presence(atHome: false), read[1]]
        let changed = try #require(HomeKitStore.predicate(edited, characteristics: [:], original: mixed).0 as? NSCompoundPredicate)
        #expect(HomeKitStore.canonical(try #require(changed.subpredicates[1] as? NSPredicate)) == HomeKitStore.canonical(unknown))

        // A predicate that isn't an AND is kept whole.
        #expect(HomeKitStore.conditions(of: unknown, characteristics: []) == [.preserved(index: -1, fingerprint: HomeKitStore.canonical(unknown))])
        let whole = HomeKitStore.predicate([.preserved(index: -1, fingerprint: HomeKitStore.canonical(unknown))], characteristics: [:], original: unknown)
        #expect(whole.ok && whole.0.map(HomeKitStore.canonical) == HomeKitStore.canonical(unknown))

        // Changed in Home since it was opened, or no original: refused, never written without it.
        let later = Self.sunWindow(offsetMinutes: -45)
        #expect(!HomeKitStore.predicate(read, characteristics: [:], original: NSCompoundPredicate(andPredicateWithSubpredicates: [home, later])).ok)
        #expect(!HomeKitStore.predicate(read, characteristics: [:]).ok)

        // In the draft it's a chip, not "Any Time", and the draft can still be saved.
        var plan = TriggerPlan(name: "Kept")
        plan.events = [.calendar(TimeOfDay(hour: 21, minute: 0))]
        plan.predicates = read
        plan.writes = [.init(channelID: S.leftLampID, field: .power, value: 1)]
        let opened = AutomationMapping.draft(from: plan, triggerID: "t")
        #expect(opened.conditions.contains(.setInHome(index: 1, fingerprint: HomeKitStore.canonical(unknown))))
        #expect(AutomationMapping.plan(for: opened).predicates == read)
        #expect(AutomationChecks.canSave(AutomationChecks.lines(for: opened, in: vocabulary, others: [])))
    }

    /// M4: Regenerate on an opened, unchanged automation stores the sentence at once, so the list
    /// agrees with the card; after a change it waits for Save.
    @Test func regenerateOnAnOpenedAutomationStoresItAtOnce() async throws {
        let container = memoryContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let writer = SampleAutomationWriter()
        let builder = AutomationBuilder(writer: writer)
        let roomEmpty = try #require(room.automations.first { $0.name == "Room Empty" })
        builder.open(roomEmpty, stored: nil, vocabulary: vocabulary, choice: .onDevice, context: context)
        try await waitFor { !builder.summarizing }
        let stored = try #require(context.fetch(FetchDescriptor<AutomationSummary>()).first)
        #expect(stored.triggerID == roomEmpty.id && stored.text == S.sampleSummaries[roomEmpty.id])
        let first = stored.written

        builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, regenerate: true, waits: false, context: context)
        try await waitFor { stored.written > first }
        #expect(stored.written > first)

        builder.draft?.steps.removeLast()
        let unchanged = stored.written
        builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, regenerate: true, waits: false, context: context)
        try await waitFor { !builder.summarizing }
        #expect(stored.written == unchanged)
        #expect(stored.fingerprint == AutomationText.describe(try #require(roomEmpty.draft), in: vocabulary))
        builder.discard()
    }

    /// M1/M2: the set a new automation's save made is recorded with it, even without a sentence.
    @Test func savingRecordsTheActionSetItMade() throws {
        let container = memoryContainer()
        defer { withExtendedLifetime(container) {} }
        AutomationSummaries.store(nil, fingerprint: nil, actionSetID: "set-1", for: "trigger", in: container.mainContext)
        AutomationSummaries.store("Lamps on at nine.", fingerprint: "f", for: "trigger", in: container.mainContext)
        let record = try #require(container.mainContext.fetch(FetchDescriptor<AutomationSummary>()).first)
        #expect(record.actionSetID == "set-1" && record.text == "Lamps on at nine." && record.fingerprint == "f")
        // A row with no sentence yet still needs one.
        AutomationSummaries.store(nil, fingerprint: nil, actionSetID: "set-2", for: "other", in: container.mainContext)
        let other = try #require(container.mainContext.fetch(FetchDescriptor<AutomationSummary>()).first { $0.triggerID == "other" })
        #expect(SummaryRule.needsWriting(storedFingerprint: other.fingerprint, description: "When it's 21:00. Do: Left Lamp on."))
    }

    /// m2: Turn Off After has one range, used by validation (and the stepper and schema).
    @Test func turnOffAfterUsesOneRange() {
        var long = draft()
        long.turnOffAfterMinutes = AutomationChecks.turnOffAfterRange.upperBound
        #expect(problems(long).isEmpty)
        long.turnOffAfterMinutes = AutomationChecks.turnOffAfterRange.upperBound + 1
        #expect(problems(long) == ["Turn off after is 1 minute to 4 hours."])
    }

    /// m3: a room with nothing to set gets a line before Build, instead of an empty choice list.
    @Test func aRoomWithNothingToSetGetsALineBeforeBuild() {
        let bare = AutomationVocabulary(room: RoomSnapshot(id: "r", name: "Porch", sensors: room.sensors, scenes: [],
                                                           lights: [], air: [], media: [], automations: []))
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        builder.prompt = "Lights on when someone comes in"
        builder.build(vocabulary: bare, automations: [], choice: .onDevice)
        #expect(builder.notice == "The Porch has nothing an automation can set.")
        #expect(builder.phase == .idle && builder.draft == nil)
    }

    // MARK: Model switch (A9)

    @Test func privateCloudByDefaultAndOnlySetupCanTurnItOff() throws {
        let defaults = try #require(UserDefaults(suiteName: "automation-settings-\(UUID().uuidString)"))
        #expect(AutomationSettings.choice(role: .setup, defaults: defaults) == .privateCloud)
        defaults.set(false, forKey: AutomationSettings.privateCloudKey)
        #expect(AutomationSettings.choice(role: .setup, defaults: defaults) == .onDevice)
        #expect(AutomationSettings.choice(role: .everyday, defaults: defaults) == .privateCloud)
        #expect(AutomationSettings.choice(role: .kid, defaults: defaults) == .privateCloud)
    }

    // MARK: Device feedback (12b)

    @Test func privateCloudFallsBackToOnDeviceOnlyWhenItCantAnswer() throws {
        let both: (AutomationModelChoice) -> AutomationModelState = { _ in .available }
        let noCloud: (AutomationModelChoice) -> AutomationModelState = { $0 == .privateCloud ? .unavailable("no network") : .available }
        let neither: (AutomationModelChoice) -> AutomationModelState = { _ in .unavailable("off") }

        #expect(try ModelRoute.plan(.privateCloud, state: both).get() == ModelRoute(choice: .privateCloud, fellBack: false))
        #expect(try ModelRoute.plan(.privateCloud, state: noCloud).get() == ModelRoute(choice: .onDevice, fellBack: true))
        #expect(try ModelRoute.plan(.onDevice, state: both).get() == ModelRoute(choice: .onDevice, fellBack: false))
        #expect(throws: ModelRoute.Unavailable.self) { try ModelRoute.plan(.privateCloud, state: neither).get() }

        struct Offline: Error {}
        let cloud = ModelRoute(choice: .privateCloud, fellBack: false)
        #expect(cloud.fallback(after: Offline(), state: both) == ModelRoute(choice: .onDevice, fellBack: true))
        #expect(cloud.fallback(after: CancellationError(), state: both) == nil)
        #expect(cloud.fallback(after: Offline(), state: neither) == nil)
        #expect(ModelRoute(choice: .onDevice, fellBack: true).fallback(after: Offline(), state: both) == nil)

        #expect(cloud.line(seconds: 2.14) == "Private Cloud · 2.1 s")
        #expect(ModelRoute(choice: .onDevice, fellBack: true).line(seconds: 1.2) == "On Device · Fallback · 1.2 s")
    }

    @Test func aFailedPrivateCloudBuildIsTriedOnDeviceOnce() async throws {
        let writer = FailingCloudWriter()
        let builder = AutomationBuilder(writer: writer)
        builder.prompt = "Lamps off when it empties at night"
        builder.build(vocabulary: vocabulary, automations: room.automations, choice: .privateCloud)
        try await waitFor { builder.phase == .draft }
        #expect(writer.asked == [.privateCloud, .onDevice])
        #expect(builder.modelLine?.hasPrefix("On Device · Fallback · ") == true)
    }

    /// Build is locked while a draft is open; Discard or save it first.
    @Test func buildIsLockedWhileADraftIsOpen() throws {
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        builder.prompt = "Lamps on at dusk"
        #expect(builder.canBuild)
        let open = try #require(S.sampleDraft(.overlaps))
        builder.show(open, prompt: "Lamps on at dusk", modelLine: nil)
        #expect(!builder.canBuild)
        builder.build(vocabulary: vocabulary, automations: [], choice: .onDevice)
        #expect(builder.draft == open && builder.phase == .draft)
        builder.discard()
        #expect(builder.canBuild)
    }

    /// An in-memory store that saves only when told to, so a test's context never autosaves
    /// after the test ends.
    private func memoryContainer() -> ModelContainer {
        let container = HomeData.container(inMemory: true)
        container.mainContext.autosaveEnabled = false
        return container
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

/// Private Cloud throws (as with no network); on device answers with the sample draft.
private final class FailingCloudWriter: AutomationWriter {
    private(set) var asked: [AutomationModelChoice] = []

    func state(_ choice: AutomationModelChoice) -> AutomationModelState { .available }

    func draft(for request: String, vocabulary: AutomationVocabulary, automations: [RoomAutomation],
               choice: AutomationModelChoice) async throws -> AutomationDraft {
        asked.append(choice)
        struct Offline: Error {}
        if choice == .privateCloud { throw Offline() }
        return SampleHomeStore.sampleDraft(.overlaps) ?? AutomationDraft(name: "", start: .unknown(""))
    }

    func summary(of description: String, choice: AutomationModelChoice) async throws -> String { "" }
}
