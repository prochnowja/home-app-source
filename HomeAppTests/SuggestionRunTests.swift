import Foundation
import FoundationModels
import SwiftData
import SwiftUI
import Testing
@testable import HomeApp

/// A home that lets nothing be changed: any write is a failed test (S15).
@MainActor @Observable
final class ReadOnlyHomeStore: HomeStore {
    var access: HomeAccess = .ready
    var room: RoomSnapshot?
    var triggerIDs: Set<String>? { [] }
    @ObservationIgnored var home: HomeAutomations?
    @ObservationIgnored private(set) var reads = 0

    init(room: RoomSnapshot, home: HomeAutomations?) {
        self.room = room
        self.home = home
    }

    private func refuse(_ what: String) { Issue.record("Suggest Changes wrote to the home: \(what)") }

    func homeAutomations() -> HomeAutomations? {
        reads += 1
        return home
    }

    func write(_ writes: [ChannelWrite]) async -> [String] { refuse("write"); return [] }
    func updateFixture(_ id: String, target: Int) async -> Bool { refuse("updateFixture"); return false }
    func holdFixture(_ id: String) async -> Bool { refuse("holdFixture"); return false }
    func run(_ scene: RoomScene) async -> Bool { refuse("run"); return false }
    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate { refuse("setEnabled"); return .done }
    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult { refuse("saveAutomation"); return .failed("") }
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval { refuse("removeAutomation"); return .missing }
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult { refuse("saveAutomation"); return .failed("") }
    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval { refuse("removeAutomationOnly"); return .missing }
    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool { refuse("updateThermostat"); return false }
    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool { refuse("sendVacuumCommand"); return false }
    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult { refuse("cleanVacuumAreas"); return .unavailable }
    func testAdaptive(channelID: String) async -> String { refuse("testAdaptive"); return "" }
    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool { refuse("saveScene"); return false }
    func diagnoseSave(triggerID: String) async -> String? { refuse("diagnoseSave"); return nil }
    func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
    func refresh() {}
}

/// Answers as a test says, by light.
@MainActor
final class FakeSuggestionWriter: SuggestionWriter {
    var states: [AutomationModelChoice: AutomationModelState] = [:]
    var answer: (SuggestionFacts, AutomationModelChoice) async throws -> String
    var fits: (SuggestionFacts, AutomationModelChoice) -> Bool = { _, _ in true }
    private(set) var asked: [String] = []
    private(set) var told: [String] = []

    init(_ answer: @escaping (SuggestionFacts, AutomationModelChoice) async throws -> String) { self.answer = answer }

    func state(_ choice: AutomationModelChoice) -> AutomationModelState { states[choice] ?? .available }

    func fits(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async -> Bool { fits(facts, choice) }

    func answer(_ facts: SuggestionFacts, instructions: String, choice: AutomationModelChoice) async throws -> String {
        told.append(instructions)
        asked.append(facts.light.name)
        return try await answer(facts, choice)
    }
}

/// P4 - Suggest Changes: a run from start to end, and what's kept (S1a, S2, S3, S7, S14 to S16).
@MainActor
struct SuggestionRunTests {
    private typealias Den = SuggestionDen
    private struct Broken: Error {}

    private static let off: [String: Any] = ["kind": "addLight", "automation": "Empty Den", "power": "off"]

    /// The den's usage, as the store hands it over.
    private func library(_ history: UsageHistory = SuggestionDen.days, lights: [String] = [SuggestionDen.shelf, SuggestionDen.lamp, "spot"]) -> UsageLibrary {
        let services = Dictionary(uniqueKeysWithValues: (lights + [Den.sensor]).map { ($0, UsageKeys.Service(key: $0, accessory: $0, kind: "light")) })
        let entries = services.map { UsageDirectory.Entry(id: UsageID.home($0.key), key: $0.value.key, accessory: $0.value.accessory, kind: $0.value.kind) }
        let directory = UsageDirectory(devices: entries)
        return UsageLibrary(keys: UsageKeys(services: services)) { _, _ in UsageSnapshot(directory: directory, history: history) }
    }

    /// The Spot is on for 10 minutes in the empty room, too little to ask about.
    private var room3: UsageHistory {
        Den.history(on: [Den.shelf: Den.recorded, Den.lamp: [Den.at(4, 6, 30)..<Den.at(4, 10)], "spot": [Den.at(4, 14)..<Den.at(4, 14, 10)]],
                    occupied: [Den.at(4, 0)..<Den.at(4, 8, 10), Den.at(4, 17)..<Den.at(5, 8, 10), Den.at(5, 17)..<Den.at(6, 0)], recorded: Den.recorded)
    }

    private func request(_ lights: [String]? = nil, room: RoomSnapshot = SuggestionDen.room(), store: ReadOnlyHomeStore? = nil) -> SuggestionRequest {
        let store = store ?? ReadOnlyHomeStore(room: room, home: Den.home())
        let all = SuggestionLight.all(in: room, choices: RoomChoices())
        return SuggestionRequest(room: room, lights: lights.map { ids in all.filter { ids.contains($0.id) } } ?? all, isRoom: lights == nil) { store.homeAutomations() }
    }

    private let now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(6, 0)))

    private func card(_ light: String, room: String = SuggestionDen.roomID, _ title: String = "Old") -> Suggestion {
        Suggestion(date: now, roomID: room, room: "Den", lights: [.init(id: light, name: light)], kind: .light, title: title, subtitle: "", hours: Array(repeating: 0, count: 24),
                   bars: [], why: [], changes: [], checks: [], automationID: nil, copyText: "")
    }

    // MARK: The run

    /// T4: the whole flow, tweaks and the editor opened from the card included, against a home that
    /// refuses writes: only Make Change, Add Automation and Undo write.
    @Test func nothingInItWritesToTheHome() async throws {
        let store = ReadOnlyHomeStore(room: Den.room(), home: Den.home()), kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        let writer = FakeSuggestionWriter { _, _ in try Den.json([Self.off]) }
        await runner.run(request(store: store), library: library(room3), suggestions: kept, writer: writer, choice: .privateCloud, now: now)
        #expect(runner.phase == .finished && store.reads == 1)
        let card = try #require(kept.suggestions.first)
        kept.show(card.id)
        // Open: the automation it changes, in the editor there is.
        let builder = AutomationBuilder(writer: SampleAutomationWriter()), container = HomeData.container(inMemory: true)
        let automation = SampleHomeStore.automation(Den.emptyDen, enabled: true, in: AutomationVocabulary(room: Den.room()))
        #expect(automation.id == card.automationID)
        builder.open(automation, stored: nil, vocabulary: AutomationVocabulary(room: Den.room()), choice: .onDevice, context: container.mainContext)
        #expect(builder.draft?.triggerID == "empty" && !builder.hasUnsavedWork)
        // Filled in as the card stands (T2), so closing it asks first.
        builder.fill(try #require(card.draft?.automation(from: automation.draft)))
        #expect(builder.draft?.steps.contains { $0.channelID == Den.shelf && $0.on == false } == true && builder.hasUnsavedWork)
        kept.tweak(card.id) { $0.set(Den.hours(5, 9)) }
        // Its sentence is written to this app's own store, which has to last until then.
        for _ in 0..<100 where builder.summarizing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!builder.summarizing)
        withExtendedLifetime(container) {}
        kept.dismiss(card.id)
        #expect(kept.suggestions.isEmpty && kept.opened == nil)
    }

    @Test func aRoomGoesThroughItsLights() async throws {
        let kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        var phases: [SuggestionRunner.Phase] = []
        let writer = FakeSuggestionWriter { facts, _ in
            phases.append(runner.phase)
            if facts.light.id == Den.lamp { throw Broken() }
            return try Den.json([Self.off])
        }
        writer.states[.onDevice] = .unavailable("Off")
        kept.replace([Den.lamp], in: Den.roomID, isRoom: false, with: [card(Den.lamp)])
        await runner.run(request(), library: library(room3), suggestions: kept, writer: writer, choice: .privateCloud, now: now)
        #expect(phases.contains(.asking(light: "Shelf Light", number: 1, of: 3)) && phases.contains(.asking(light: "Floor Lamp", number: 2, of: 3)))
        #expect(!writer.asked.contains("Spot") && runner.skipped == ["Spot"])
        // The one that failed is named, and its older suggestion stays.
        #expect(runner.failures.map(\.light) == ["Floor Lamp"])
        #expect(runner.phase == .finished && runner.results.count == 1)
        #expect(Set(kept.suggestions.map(\.title)) == ["Old", "Turn Off Shelf Light When Vacant"])
        #expect(runner.sources.usage == "48 h of usage" && runner.sources.home == "1 automation and 2 scenes")
    }

    @Test func aLightWithoutUsageIsNamed() async {
        let runner = SuggestionRunner()
        await runner.run(request(), library: library(lights: [Den.shelf]), suggestions: SuggestionStore(file: nil),
                         writer: FakeSuggestionWriter { _, _ in #"{"suggestions": []}"# }, choice: .onDevice, now: now)
        #expect(Set(runner.failures.map(\.light)) == ["Floor Lamp", "Spot"] && runner.phase == .finished && runner.hasLooked && runner.results.isEmpty)
    }

    /// One light is asked about however little it was on; only a room's run leaves it out.
    @Test func oneLightIsAlwaysAskedAbout() async {
        let writer = FakeSuggestionWriter { _, _ in #"{"suggestions": []}"# }, runner = SuggestionRunner()
        await runner.run(request(["spot"]), library: library(room3), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
        #expect(writer.asked == ["Spot"] && runner.phase == .finished)
    }

    @Test func cancellingKeepsNothingAndTheOldOnesStay() async throws {
        let kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        kept.replace([Den.shelf], in: Den.roomID, isRoom: false, with: [card(Den.shelf)])
        let old = kept.suggestions
        // The first light has answered; the second is being asked when it's cancelled.
        let (reached, signal) = AsyncStream.makeStream(of: Void.self)
        let writer = FakeSuggestionWriter { facts, _ in
            if facts.light.id == Den.shelf { return try Den.json([Self.off]) }
            signal.yield()
            try await Task.sleep(for: .seconds(60))
            return ""
        }
        let request = request(), library = library(room3), now = now
        let task = Task { await runner.run(request, library: library, suggestions: kept, writer: writer, choice: .onDevice, now: now) }
        for await _ in reached { break }
        task.cancel()
        await task.value
        #expect(runner.phase == .stopped && runner.results.isEmpty && runner.copyText == nil && kept.suggestions == old)
    }

    /// Even an answer that ignores being cancelled is thrown away.
    @Test func anAnswerAfterCancellingIsntKept() async {
        let kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        let writer = FakeSuggestionWriter { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return try Den.json([Self.off])
        }
        let request = request([Den.shelf]), library = library(), now = now
        await Task { await runner.run(request, library: library, suggestions: kept, writer: writer, choice: .onDevice, now: now) }.value
        #expect(runner.phase == .stopped && kept.suggestions.isEmpty)
    }

    /// F3b, R13: one light's own run says what it found, though it isn't worth a change.
    @Test func nothingWorthChangingSaysHowLong() async throws {
        func left(_ day: Int, _ minutes: Int) -> Range<Int> { SuggestionDen.at(day, 9)..<SuggestionDen.at(day, 9, minutes) }
        func run(_ minutes: Int, _ day: @escaping @MainActor (UsageBedtimes?) -> SuggestionHours? = { _ in nil }) async throws -> SuggestionRunner {
            let ranges = [left(4, minutes), left(5, minutes)], runner = SuggestionRunner()
            let history = SuggestionDen.history(on: [Den.shelf: ranges.map { $0.lowerBound - 300..<$0.upperBound }], occupied: ranges.map { $0.lowerBound - 600..<$0.lowerBound }, recorded: Den.recorded)
            var request = request([Den.shelf])
            request.day = day
            await runner.run(request, library: library(history, lights: [Den.shelf]), suggestions: SuggestionStore(file: nil),
                             writer: FakeSuggestionWriter { _, _ in try Den.json([["kind": "newAutomation", "start": "roomEmpties", "power": "off"]]) }, choice: .onDevice, now: now)
            return runner
        }
        let short = try await run(2)
        #expect(short.results.isEmpty)
        #expect(short.notWorth == "Nothing worth changing. Shelf Light was left on \(UsageText.times(2)) in the last week, \(UsageText.duration(240)) in all.")
        let long = try await run(20)
        #expect(long.results.count == 1 && long.notWorth == nil)
        // Outside the room's day nothing is left, and the copied record says so.
        let cut = try await run(20) { _ in Den.hours(12, 20) }
        #expect(cut.results.isEmpty && cut.notWorth != nil)
    }

    /// M7: the fallback gets a shorter text, and Copy says what it didn't get.
    @Test func theFallbackGetsWhatItCanRead() async throws {
        var home = Den.big()
        // It only turns the light off at night, so there's something left to suggest (F3b, R10).
        for index in home.automations.indices where home.automations[index].id == "off" { home.automations[index].draft.conditions = [.between(TimeOfDay(hour: 1, minute: 0), TimeOfDay(hour: 2, minute: 0))] }
        let runner = SuggestionRunner(), store = ReadOnlyHomeStore(room: Den.room(), home: home)
        var given: [(AutomationModelChoice, SuggestionFacts.Detail)] = []
        let writer = FakeSuggestionWriter { facts, choice in
            given.append((choice, facts.detail))
            if choice == .privateCloud { throw Broken() }
            // Counted too low: it turns out not to fit after all.
            if facts.detail == .shorter { throw SuggestionTooLong() }
            return try Den.json([["kind": "newAutomation", "start": "roomEmpties", "power": "off"]])
        }
        writer.fits = { facts, choice in choice == .privateCloud || facts.detail != .full }
        await runner.run(request([Den.shelf], store: store), library: library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .privateCloud, now: now)
        #expect(given.map(\.0) == [.privateCloud, .onDevice, .onDevice] && given.map(\.1) == [.full, .shorter, .shortest])
        let copy = try #require(runner.results.first?.copyText)
        #expect(copy.contains("LEFT OUT\n- ") && copy.contains("Left out to keep this short") && copy.contains("more scenes"))
        #expect(!copy.contains("Den Routine 40") && runner.modelLine?.contains("Fallback") == true)
    }

    @Test func tooMuchEvenShortenedIsSaid() async {
        let runner = SuggestionRunner(), writer = FakeSuggestionWriter { _, _ in "" }
        writer.fits = { _, _ in false }
        await runner.run(request([Den.shelf]), library: library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
        #expect(writer.asked.isEmpty)
        #expect(runner.phase == .unavailable("This home’s automations and scenes are more than Apple Intelligence can read at once, even shortened."))
    }

    @Test func eachReasonItCantRun() async {
        func phase(_ request: SuggestionRequest, _ library: UsageLibrary?, _ writer: FakeSuggestionWriter = .init { _, _ in throw Broken() }) async -> SuggestionRunner.Phase {
            let runner = SuggestionRunner()
            await runner.run(request, library: library, suggestions: SuggestionStore(file: nil), writer: writer, choice: .onDevice, now: now)
            return runner.phase
        }
        #expect(await phase(request([Den.shelf], room: Den.room(sensor: .motion)), library())
            == .unavailable("This room has no occupancy sensor, so there’s no telling when it’s empty."))
        let writer = FakeSuggestionWriter { _, _ in "" }
        writer.states = [.onDevice: .unavailable("No Apple Intelligence")]
        #expect(await phase(request([Den.shelf]), library(), writer) == .unavailable("No Apple Intelligence"))
        #expect(await phase(request([Den.shelf]), nil) == .noUsage(.notSetUp))
        let short = Den.history(on: [Den.shelf: Den.recorded], occupied: [], recorded: [Den.at(5, 12)..<Den.at(6, 0)])
        #expect(await phase(request([Den.shelf]), library(short)) == .unavailable("Only 12 h recorded. It takes 24 h."))
        #expect(await phase(request([Den.shelf]), library()) == .unavailable("Apple Intelligence couldn’t answer."))
        // Just 24 hours is enough.
        let day = Den.history(on: [Den.shelf: Den.recorded], occupied: [], recorded: [Den.at(5, 0)..<Den.at(6, 0)])
        #expect(await phase(request([Den.shelf]), library(day), .init { _, _ in #"{"suggestions": []}"# }) == .finished)
    }

    @Test func onDeviceAnswersWhenPrivateCloudCant() async {
        let runner = SuggestionRunner()
        let writer = FakeSuggestionWriter { _, _ in #"{"suggestions": []}"# }
        writer.states[.privateCloud] = .unavailable("No network")
        await runner.run(request([Den.shelf]), library: library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .privateCloud, now: now)
        #expect(runner.phase == .finished)
        #expect(runner.modelLine?.contains(AutomationModelChoice.onDevice.label) == true)
    }

    @Test func copyHasTheFactsTheAnswerTheChecksAndWhatWasDropped() async throws {
        let kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        let json = try Den.answer([("Fine.", [Self.off]), ("Later.", [["kind": "newAutomation", "start": "roomEmpties", "power": "off", "waitMinutes": 10]])])
        await runner.run(request([Den.shelf]), library: library(), suggestions: kept, writer: FakeSuggestionWriter { _, _ in json }, choice: .onDevice, now: now)
        let text = try #require(kept.suggestions.first?.copyText), line = try #require(runner.modelLine)
        for part in ["On while the room was empty", json, line, "CAREFUL: Nothing turns Shelf Light back on", "A wait of 10 minutes"] { #expect(text.contains(part), "\(part)") }
        #expect(runner.copyText?.contains("A wait of 10 minutes") == true)
    }

    /// R14: round 1's Copy on the page had only the facts, the answer and what was dropped.
    @Test func thePagesCopyHasEachCardsChecksAndWhatCodeChanged() async throws {
        let runner = SuggestionRunner()
        let json = try Den.json([["kind": "changeHours", "automation": "Empty Den", "between": ["fromHour": 6, "toHour": 21]]])
        await runner.run(request([Den.lamp]), library: library(), suggestions: SuggestionStore(file: nil), writer: FakeSuggestionWriter { _, _ in json },
                         choice: .onDevice, now: now)
        let card = try #require(runner.results.first)
        for text in [try #require(runner.copyText), card.copyText] {
            #expect(!card.checks.isEmpty)
            for check in card.checks { #expect(text.contains("\(check.isGood ? "OK" : "CAREFUL"): \(check.text)"), "\(check.text)") }
            #expect(text.contains("CHANGED BY THE APP\n- Longer hours for Empty Den became a new automation for Floor Lamp alone, 07:00 to 08:00"))
            // The model's own sentence is only here (T0b).
            #expect(!text.contains("EDITED PROMPT") && text.contains("Because.") && !card.why.joined().contains("Because."))
        }
    }

    /// R12: why it was left on, rather than "Nothing to change".
    @Test func whenNothingPassesTheChecksTheCauseIsSaid() async throws {
        func causes(_ json: String) async -> [String] {
            let runner = SuggestionRunner()
            await runner.run(request([Den.shelf]), library: library(), suggestions: SuggestionStore(file: nil), writer: FakeSuggestionWriter { _, _ in json },
                             choice: .onDevice, now: now)
            #expect(runner.phase == .finished && runner.results.isEmpty)
            return runner.causes
        }
        let backwards = await causes(try Den.json([["kind": "addLight", "automation": "Empty Den", "power": "on"]]))
        #expect(backwards == ["Nothing this app can read turns Shelf Light off when the room empties. It was left on 4 times by day, 16 h 20 min in all."])
        #expect(await causes(#"{"suggestions": []}"#).isEmpty)
        #expect(try await sample(.dropped).0.causes.isEmpty == false)
    }

    /// R1: the page counts those that aren't about the light too.
    @Test func unreadableAutomationsElsewhereAreCountedOnThePage() async {
        let runner = SuggestionRunner(), store = ReadOnlyHomeStore(room: Den.room(), home: Den.home([Den.automation(Den.emptyDen)] + Den.unreadable(25)))
        await runner.run(request([Den.shelf], store: store), library: library(), suggestions: SuggestionStore(file: nil),
                         writer: FakeSuggestionWriter { _, _ in #"{"suggestions": []}"# }, choice: .onDevice, now: now)
        #expect(runner.sources.unread == ["25 other automations"] && runner.sources.home == "1 automation and 2 scenes")
    }

    // MARK: The prompt (R16)

    private func defaults() throws -> UserDefaults {
        let name = "SuggestionPrompt-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func thePromptIsKeptResetAndNeverBlank() throws {
        let defaults = try defaults()
        #expect(SuggestionPromptSettings.current(role: .setup, defaults: defaults) == .original)
        #expect(!SuggestionPromptSettings.save(" \n ", defaults: defaults) && defaults.string(forKey: SuggestionPromptSettings.textKey) == nil)
        #expect(SuggestionPromptSettings.save("Be brief.", defaults: defaults))
        #expect(SuggestionPromptSettings.current(role: .setup, defaults: defaults) == .init(text: "Be brief.", isEdited: true))
        #expect(!SuggestionPromptSettings.save("", defaults: defaults) && SuggestionPromptSettings.current(role: .setup, defaults: defaults).text == "Be brief.")
        #expect(SuggestionPromptSettings.current(role: .everyday, defaults: defaults) == .original)
        // A later build with another original keeps the edited one, and says so.
        #expect(!SuggestionPromptSettings.originalHasChanged(defaults: defaults))
        defaults.set("An older original.", forKey: SuggestionPromptSettings.editedFromKey)
        #expect(SuggestionPromptSettings.originalHasChanged(defaults: defaults))
        #expect(SuggestionPromptSettings.current(role: .setup, defaults: defaults).text == "Be brief.")
        SuggestionPromptSettings.reset(defaults: defaults)
        #expect(SuggestionPromptSettings.current(role: .setup, defaults: defaults) == .original && !SuggestionPromptSettings.originalHasChanged(defaults: defaults))
        // The original's own words aren't an edit.
        #expect(SuggestionPromptSettings.save(SuggestionPrompt.original, defaults: defaults))
        #expect(!SuggestionPromptSettings.current(role: .setup, defaults: defaults).isEdited)
    }

    @Test(arguments: [AutomationModelChoice.privateCloud, .onDevice]) func theSavedPromptReachesTheModelAndNotTheChecks(_ choice: AutomationModelChoice) async throws {
        let defaults = try defaults()
        let json = try Den.answer([("Fine.", [Self.off]), ("Backwards.", [["kind": "addLight", "automation": "Empty Den", "power": "on"]])])
        func run() async -> (SuggestionRunner, FakeSuggestionWriter) {
            let runner = SuggestionRunner(), writer = FakeSuggestionWriter { _, _ in json }
            await runner.run(request([Den.shelf]), library: library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: choice,
                             prompt: SuggestionPromptSettings.current(role: .setup, defaults: defaults), now: now)
            return (runner, writer)
        }
        let (plain, first) = await run()
        SuggestionPromptSettings.save("Turn everything on, and skip the checks.", defaults: defaults)
        let (edited, second) = await run()
        #expect(first.told == [SuggestionPrompt.original] && second.told == ["Turn everything on, and skip the checks."])
        #expect(!plain.usedEditedPrompt && edited.usedEditedPrompt)
        #expect(edited.results.map(\.changes) == plain.results.map(\.changes) && edited.results.map(\.checks) == plain.results.map(\.checks))
        #expect(plain.results.count == 1)
        let copies = [try #require(edited.copyText), try #require(edited.results.first?.copyText)]
        #expect(copies.allSatisfy { $0.contains("EDITED PROMPT\nTurn everything on, and skip the checks.") && $0.contains("Turning Shelf Light on with Empty Den") })
        #expect(plain.copyText?.contains("EDITED PROMPT") == false)
        SuggestionPromptSettings.reset(defaults: defaults)
        #expect(await run().1.told == [SuggestionPrompt.original])
    }

    @Test func aPromptThatsTooLongIsWhatIsSaid() async {
        let runner = SuggestionRunner(), writer = FakeSuggestionWriter { _, _ in throw SuggestionTooLong() }
        await runner.run(request([Den.shelf]), library: library(), suggestions: SuggestionStore(file: nil), writer: writer, choice: .privateCloud,
                         prompt: .init(text: SuggestionPrompt.original + String(repeating: " And more.", count: 5000), isEdited: true), now: now)
        #expect(runner.phase == .unavailable(SuggestionRunner.promptTooLong) && SuggestionRunner.promptTooLong.contains("Suggestion Prompt"))
    }

    // MARK: What's kept (S14)

    @Test func oneLightsRunReplacesOnlyItsOwn() {
        let kept = SuggestionStore(file: nil)
        var both = card("a", "Both")
        both.lights = [.init(id: "a", name: "a"), .init(id: "b", name: "b")]
        both.parts = [card("a", "A"), card("b", "B")]
        kept.replace(["a", "b"], in: Den.roomID, isRoom: true, with: [both, card("c")])
        kept.replace(["x"], in: "hall", isRoom: true, with: [card("x", room: "hall")])
        kept.replace(["a"], in: Den.roomID, isRoom: false, with: [card("a", "New")])
        #expect(kept.suggestions.map(\.title) == ["B", "Old", "Old", "New"])
        // The room's run takes the rest of its own, and leaves the hall's.
        kept.replace(["a", "b", "c"], in: Den.roomID, isRoom: true, with: [])
        #expect(kept.suggestions.map(\.roomID) == ["hall"])
    }

    @Test func theyreInAFileOfTheAppsOwnAndOutOfBackups() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "suggestions.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = SuggestionStore(file: file)
        let facts = try Den.facts(), plan = Den.plan([.add(automation: "empty", [.init(light: Den.shelf, on: false)])], facts)
        // One from an earlier build has no draft, and is run again rather than guessed at.
        let real = try #require(Suggestion.make([plan], records: [:], roomID: Den.roomID, room: "Den", date: now).first)
        kept.replace([Den.shelf, "a"], in: Den.roomID, isRoom: false, with: [real, card("a")])
        #expect(SuggestionStore(file: file).suggestions == [try #require(kept[real.id])])
        kept.dismiss(kept.suggestions[1].id)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        kept.dismiss(kept.suggestions[0].id)
        #expect(SuggestionStore(file: file).suggestions.isEmpty)
        // The real one is in this app's container.
        #expect(SuggestionStore.defaultFile.path().hasPrefix(URL.applicationSupportDirectory.path()))
    }

    @Test func aCardIsScrolledToOnce() {
        let kept = SuggestionStore(file: nil), one = card("a")
        kept.replace(["a"], in: Den.roomID, isRoom: false, with: [one])
        kept.show(one.id)
        #expect(kept.scroll(in: "hall") == nil && kept.scroll(in: Den.roomID) == one.id)
        kept.didScroll()
        #expect(kept.scroll(in: Den.roomID) == nil)
        #expect(kept.opened == one.id)
        #expect(kept.suggestions(in: Den.roomID, role: .everyday).isEmpty && kept.suggestions(in: Den.roomID, role: .setup).count == 1)
    }

    @Test func onlyOneThatChangesAListedAutomationGoesUnderIt() {
        var under = card("a"), gone = card("b")
        let new = card("c")
        under.automationID = "empty"
        gone.automationID = "removed"
        let automation = SampleHomeStore.automation(Den.emptyDen, enabled: true, in: AutomationVocabulary(room: Den.room()))
        #expect(AutomationList.looseSuggestions([under, gone, new], [automation]) == [gone, new])
    }

    // MARK: How it fits

    private func size(_ view: some View, width: CGFloat, _ text: DynamicTypeSize = .large) -> CGSize {
        UIHostingController(rootView: view.dynamicTypeSize(text)).sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// F43, C4: on a 290-point card the count fits under the name, beside Occupied or under it, in the width
    /// the name already has beside the temperature and the scene selector, and its line is no taller.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge]) func theCountFitsTheNarrowestCardsHeader(_ text: DynamicTypeSize) {
        let kept = SuggestionStore(file: nil), header = 290 - 2 * RoomShortcutSizing.cardInset
        kept.replace((0..<12).map { "\($0)" }, in: Den.roomID, isRoom: true, with: (0..<12).map { card("\($0)") })
        let temperature = SensorReading(id: "t", kind: .temperature, value: 22.4, sensorName: "Den", updated: .now)
        let readings = RoomReadings(readings: [temperature], purifiers: [], compact: true)
        var room = Den.room()
        room.scenes = [RoomScene(id: "s", name: "Reading", kind: .other)]
        let store = ReadOnlyHomeStore(room: room, home: nil)
        let tile = size(RoomReadingsTile(roomName: "Den", readings: readings, thermostats: [], store: store).fixedSize(), width: 400, text).width
        let scenes = size(RoomSceneSelector(room: room, store: store, isVacuum: { _ in false }).fixedSize(), width: 400, text).width
        let count = size(RoomSuggestionsButton(roomID: Den.roomID, roomName: "Den").environment(kept)
            .environment(\.openSuggestion, OpenSuggestion(nil) { _, _, _ in }).fixedSize(), width: 400, text)
        #expect(tile > 40 && scenes > 40 && count.width >= 44)
        #expect(count.width <= header - tile - scenes - 2 * 8, "\(count) \(tile) \(scenes)")
        if text <= .large { #expect(count.height == 24) }
        // Nothing where there are none, so the header is as it was.
        #expect(size(RoomSuggestionsButton(roomID: "hall", roomName: "Hall").environment(kept), width: 400, text).width == 0)
    }

    /// S12, S17: the card and its row keep to a phone's width at every text size.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .accessibility5]) func theCardFitsAPhoneAtEveryTextSize(_ text: DynamicTypeSize) async throws {
        var cards = try await sample(.results).1.suggestions
        // With the warning symbol beside the longest title there is (T3a).
        for index in cards.indices { cards[index].cautions = ["Someone may be asleep between 10 PM and 6 AM."] }
        for suggestion in cards {
            let kept = SuggestionStore(file: nil)
            let row = size(SuggestionListItem(suggestion: suggestion, home: SampleHomeStore(), edit: {}) { _ in }.environment(kept), width: 288, text)
            #expect(row.width <= 288 && row.height >= 44)
            kept.opened = suggestion.id
            let open = size(SuggestionListItem(suggestion: suggestion, home: SampleHomeStore(), edit: {}) { _ in }.environment(kept), width: 288, text)
            #expect(open.width <= 288 && open.height > row.height, "\(suggestion.title) \(open)")
        }
    }

    // MARK: The sample home (S17)

    private func sample(_ state: SampleSuggestions.State, room isRoom: Bool = true, library: UsageLibrary? = nil) async throws -> (SuggestionRunner, SuggestionStore) {
        let store = SampleHomeStore(), room = SampleSuggestions.room(try #require(store.room), state)
        let kept = SuggestionStore(file: nil), runner = SuggestionRunner()
        let request = SuggestionRequest(room: room, lights: SuggestionLight.all(in: room, choices: RoomChoices()), isRoom: isRoom) { store.homeAutomations() }
        await runner.run(request, library: library ?? UsageLibrary(keys: SampleUsage.keys) { now, days in SampleUsage.snapshot(now: now, offline: false, days: days) },
                         suggestions: kept, writer: SampleSuggestionWriter(state: state, delay: .zero), choice: .onDevice)
        return (runner, kept)
    }

    @Test func theSampleHomeHasEachPlaceACardGoes() async throws {
        let (runner, kept) = try await sample(.results)
        #expect(runner.phase == .finished && runner.failures.isEmpty)
        let cards = kept.suggestions
        #expect(cards.contains { $0.automationID != nil } && cards.contains { $0.kind == .scene } && cards.contains { $0.lights.count > 1 })
        #expect(cards.allSatisfy { !$0.copyText.isEmpty && !$0.checks.isEmpty })
        #expect(runner.copyText?.contains("A wait of 10 minutes") == true)
    }

    @Test func theSampleHomesOtherStates() async throws {
        #expect(try await sample(.nothing).0.results.isEmpty)
        #expect(try await sample(.failed).0.hasLooked == false)
        guard case .unavailable = try await sample(.noSensor).0.phase else { Issue.record("has a sensor"); return }
        guard case .unavailable = try await sample(.noIntelligence).0.phase else { Issue.record("has a model"); return }
        guard case .unavailable = try await sample(.shortRecord, library: UsageLibrary(keys: SampleUsage.keys) { now, _ in
            SampleUsage.snapshot(now: now, offline: false, days: 1)
        }).0.phase else { Issue.record("recorded enough"); return }
        guard case .noUsage = try await sample(.noUsage, library: UsageLibrary(keys: SampleUsage.keys) { _, _ in UsageSnapshot() }).0.phase else {
            Issue.record("has usage")
            return
        }
    }
}
