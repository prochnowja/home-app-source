import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import HomeApp

/// W1 - Whole-House Suggestion Queue: the order, what's skipped, stopping, failing, the model going
/// away, one run at a time, the background, and a card made meanwhile (Q22). Made-up rooms only.
@MainActor
struct SuggestionHouseTests {
    private typealias Den = SuggestionDen
    private struct Broken: Error {}

    // MARK: A made-up house

    /// A room with one lamp or more, on in the empty room for these hours of 4 May; in use from
    /// midnight to 7 AM both days.
    private struct Place {
        var name: String
        var lamps: [[Range<Int>]]
        var hasSensor = true
        var isRecorded = true
        var hasLights = true
        var id: String { name.lowercased() }
        var sensor: String { id + "-sensor" }
        func lamp(_ n: Int = 0) -> String { "\(id)-lamp\(n)" }

        init(_ name: String, _ lamps: [Range<Int>]..., hasSensor: Bool = true, isRecorded: Bool = true, hasLights: Bool = true) {
            (self.name, self.lamps, self.hasSensor, self.isRecorded, self.hasLights) = (name, lamps, hasSensor, isRecorded, hasLights)
        }

        /// Turns nothing off itself, so there's always something to add its lamp to.
        var empties: AutomationDraft {
            AutomationDraft(triggerID: id + "-empties", name: "\(name) Empties", start: .presence(sensorID: sensor, detected: false),
                            steps: [.init(channelID: id + "-other", on: false)])
        }

        var room: RoomSnapshot {
            RoomSnapshot(id: id, name: name, sensors: hasSensor ? [SensorReading(id: sensor, kind: .occupancy, value: 0, sensorName: "Sensor", updated: .distantPast)] : [],
                         scenes: [], lights: hasLights ? lamps.indices.map { SuggestionDen.light(lamp($0), lamps.count == 1 ? "\(name) Lamp" : "\(name) Lamp \($0 + 1)") } : [],
                         air: [], media: [], automations: [])
        }
    }

    /// Left on for this long in the empty room, half of it on each day: a time on one alone isn't
    /// worth a suggestion (F3b, R10).
    private static func hours(_ from: Int, _ to: Int, _ minute: Int = 0) -> [Range<Int>] {
        let half = (Den.at(4, to, minute) - Den.at(4, from)) / 2
        return [4, 5].map { Den.at($0, 6, 30)..<Den.at($0, 7) + half }
    }

    private static let days = [Den.at(4, 0)..<Den.at(6, 0)]
    private let now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(6, 0)))

    /// Most in the kitchen, then the study, then the loft.
    private static let three = [Place("Loft", hours(8, 9)), Place("Kitchen", hours(8, 14)), Place("Study", hours(8, 11))]

    private func library(_ places: [Place], recorded: [Range<Int>] = days) -> UsageLibrary {
        var blocks = UsageBlocks(), services: [String: UsageKeys.Service] = [:]
        func add(_ id: String, _ what: String, _ ranges: [Range<Int>], in place: Place) {
            services[id] = UsageKeys.Service(key: id, accessory: id, kind: "light")
            for known in recorded {
                let ons = UsageRanges.intersection(ranges, [known])
                let edges = Set([known.lowerBound, known.upperBound] + ons.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
                for (from, to) in zip(edges, edges.dropFirst()) {
                    blocks.append(UsageID.home(id), what, from: from, to: to, value: ons.contains { $0.contains(from) } ? 1 : 0, changed: from != known.lowerBound, app: nil)
                }
                for index in UsageBlock.index(at: known.lowerBound)...UsageBlock.index(at: known.upperBound - 1) {
                    blocks.setRoom(UsageID.home(place.id), of: UsageID.home(id), at: index * UsageBlock.seconds)
                }
            }
        }
        for place in places where place.isRecorded {
            for (n, ranges) in place.lamps.enumerated() { add(place.lamp(n), "power", ranges, in: place) }
            add(place.sensor, "occupancy", [Den.at(4, 0)..<Den.at(4, 7), Den.at(5, 0)..<Den.at(5, 7)], in: place)
        }
        let directory = UsageDirectory(devices: services.map { UsageDirectory.Entry(id: UsageID.home($0.key), key: $0.value.key, accessory: $0.value.accessory, kind: $0.value.kind) })
        let history = UsageHistory(Array(blocks.loaded.values))
        return UsageLibrary(keys: UsageKeys(services: services)) { _, _ in UsageSnapshot(directory: directory, history: history) }
    }

    /// Everything a run needs, against homes that refuse to be written to.
    private final class House {
        let house = SuggestionHouse(), kept = SuggestionStore(file: nil), writer: FakeSuggestionWriter
        var stores: [ReadOnlyHomeStore]
        let library: UsageLibrary, now: Date
        var prompt = SuggestionPrompt.Instructions.original

        init(_ places: [Place], library: UsageLibrary, now: Date, writer: FakeSuggestionWriter) {
            let home = SuggestionDen.home(places.map { SuggestionDen.automation($0.empties) }, scenes: [], room: places[0].room)
            (self.library, self.now, self.writer) = (library, now, writer)
            stores = places.map { ReadOnlyHomeStore(room: $0.room, home: home) }
            kept.makeWriter = { writer }
        }

        var job: SuggestionHouse.Job {
            .init(rooms: { self.stores.map { store in SuggestionHouseRoom(id: store.room?.id ?? "") { self.request(store) } } }, library: library, suggestions: kept,
                  choice: { .onDevice }, prompt: { self.prompt }, now: { self.now })
        }

        /// As the room's own ••• menu makes it.
        func request(_ store: ReadOnlyHomeStore) -> SuggestionRequest? {
            guard let room = store.room else { return nil }
            return DeviceRoomContext(room: room, choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in }, setRelay: { _, _ in },
                                     home: { store.homeAutomations() }).suggestions(role: .setup)
        }

        func change(_ change: (inout HomeAutomations) -> Void) {
            for store in stores { store.home.map { var home = $0; change(&home); store.home = home } }
        }

        func run() async {
            #expect(house.start(job, role: .setup))
            await house.finish()
        }

        func state(_ name: String) -> SuggestionHouse.Room.State? { house.rooms.first { $0.name == name }?.state }
        func runner(_ name: String) -> SuggestionRunner? { house.rooms.first { $0.name == name }?.runner }
    }

    private func house(_ places: [Place] = three, library: UsageLibrary? = nil, _ answer: @escaping (SuggestionFacts, AutomationModelChoice) async throws -> String = Self.off) -> House {
        House(places, library: library ?? self.library(places), now: now, writer: FakeSuggestionWriter(answer))
    }

    /// Turn the lamp off with its own room's automation.
    private static func off(_ facts: SuggestionFacts, _: AutomationModelChoice) async throws -> String {
        try Den.json([["kind": "addLight", "automation": "\(facts.roomName) Empties", "power": "off"]])
    }

    private func old(_ place: Place, _ n: Int = 0) -> Suggestion {
        Suggestion(date: now, roomID: place.id, room: place.name, lights: [.init(id: place.lamp(n), name: place.lamp(n))], kind: .light, title: "Old \(place.name)", subtitle: "",
                   hours: Array(repeating: 0, count: 24), bars: [], why: [], changes: [], checks: [], automationID: nil, copyText: "")
    }

    /// Until something is so, or a failed test.
    private func until(_ what: String, _ isSo: () -> Bool) async {
        for _ in 0..<400 where !isSo() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(isSo(), "\(what)")
    }

    // MARK: The order (Q10, Q11)

    private func use(day: Int, night: Int = 0, recorded: Int = 48 * 3600) -> SuggestionLightUse {
        var use = SuggestionUse(window: 0..<(7 * 86400), calendar: Den.calendar())
        (use.recorded, use.empty.day, use.empty.night) = (recorded, day, night)
        return .use(use)
    }

    @Test func theMostDaytimeInTheEmptyRoomGoesFirstAndTiesKeepRoomsOrder() {
        let rooms: [SuggestionHouseOrder.Room] = [.init(id: "a", lights: ["a1"]), .init(id: "b", lights: ["b1", "b2"]), .init(id: "c", lights: ["c1"]),
                                                  .init(id: "night", lights: ["n1"]), .init(id: "d", lights: ["d1"])]
        let uses = ["a1": use(day: 3600), "b1": use(day: 2000), "b2": use(day: 2000), "c1": use(day: 3600), "n1": use(day: 0, night: 30000), "d1": use(day: 3600)]
        let made = SuggestionHouseOrder.make(rooms, uses: uses)
        #expect(made.check == ["b", "a", "c", "d", "night"] && made.skip.isEmpty)
    }

    @Test func eachReasonARoomIsSkipped() {
        let rooms: [SuggestionHouseOrder.Room] = [
            .init(id: "sensorless", hasSensor: false, lights: ["on"]), .init(id: "short", lights: ["s1", "s2"]), .init(id: "none", lights: ["gone"]),
            .init(id: "problem", lights: ["p"]), .init(id: "off", lights: ["o1", "o2"]), .init(id: "partly", lights: ["o1", "gone"]), .init(id: "ok", lights: ["on"]),
        ]
        let uses = ["on": use(day: 3600), "s1": use(day: 900, recorded: 3600), "s2": use(day: 9000, recorded: 12 * 3600), "p": .problem("Two of them."),
                    "o1": use(day: 500, night: 399), "o2": use(day: 0)]
        let made = SuggestionHouseOrder.make(rooms, uses: uses)
        #expect(made.skip == [.init(id: "sensorless", why: .noSensor), .init(id: "short", why: .short(12 * 3600)), .init(id: "none", why: .noUsage),
                              .init(id: "problem", why: .noUsage), .init(id: "off", why: .nothingLeftOn)])
        #expect(made.check == ["ok", "partly"])
        #expect(made.skip.map(\.why.text) == ["No occupancy sensor", "Only 12 h recorded", "No usage found", "No usage found", "Nothing left on"])
        // Just enough of each.
        #expect(SuggestionHouseOrder.make([.init(id: "x", lights: ["x"])], uses: ["x": use(day: 500, night: 400, recorded: 24 * 3600)]).check == ["x"])
    }

    // MARK: A run

    @Test func theRoomsGoOneAfterAnotherAndNothingIsWritten() async {
        let house = house(Self.three + [Place("Attic", Self.hours(8, 9), hasSensor: false), Place("Porch", Self.hours(8, 8, 10)), Place("Hall", [], hasLights: false),
                                        Place("Shed", Self.hours(8, 9), isRecorded: false)])
        var phases: [SuggestionHouse.Phase] = []
        house.writer.answer = { [writer = house.house, kept = house.kept] facts, choice in
            phases.append(writer.phase)
            // Each room's are there as soon as it's done.
            #expect(kept.suggestions.count == phases.count - 1)
            return try await Self.off(facts, choice)
        }
        await house.run()
        #expect(phases == [.checking(room: "Kitchen", number: 1, of: 3), .checking(room: "Study", number: 2, of: 3), .checking(room: "Loft", number: 3, of: 3)])
        #expect(house.house.phase == .finished && house.house.summary(house.kept) == "3 suggestions in 3 rooms")
        // The Hall has no lights, so it isn't listed.
        #expect(house.house.rooms.map(\.name) == ["Kitchen", "Study", "Loft", "Attic", "Porch", "Shed"])
        #expect(house.state("Attic") == .skipped("No occupancy sensor") && house.state("Porch") == .skipped("Nothing left on") && house.state("Shed") == .skipped("No usage found"))
        #expect(Set(house.kept.suggestions.map(\.roomID)) == ["kitchen", "study", "loft"])
        let copy = house.house.copyText ?? ""
        for part in ["KITCHEN\n\n", "STUDY\n\n", "LOFT\n\n", "FACTS", "NOT CHECKED\n- Attic: No occupancy sensor\n- Porch: Nothing left on\n- Shed: No usage found"] {
            #expect(copy.contains(part), "\(part)")
        }
        #expect(!copy.contains("Hall") && house.house.modelLine != nil)
    }

    /// Q12: the same facts, prompt and cards as the room's own run.
    @Test func aRoomInTheQueueGoesAsItsOwnRunDoes() async throws {
        let places = [Place("Loft", Self.hours(8, 9)), Place("Kitchen", Self.hours(8, 14), Self.hours(8, 13), Self.hours(8, 8, 10))]
        var told: [SuggestionFacts] = []
        let house = house(places) { facts, choice in
            told.append(facts)
            return try await Self.off(facts, choice)
        }
        house.prompt = .init(text: "Be brief.", isEdited: true)
        let own = SuggestionRunner(), ownKept = SuggestionStore(file: nil), request = try #require(house.request(house.stores[1]))
        #expect(request.isRoom && request.lights.count == 3)
        await own.run(request, library: house.library, suggestions: ownKept, writer: house.writer, choice: .onDevice, prompt: house.prompt, now: now)
        let ownFacts = told, ownTold = house.writer.told
        told = []
        await house.run()
        let queued = try #require(house.runner("Kitchen"))
        #expect(ownFacts.count == 2 && Array(told.prefix(2)) == ownFacts && Array(house.writer.told.dropFirst(ownTold.count).prefix(2)) == ownTold)
        func plain(_ cards: [Suggestion]) -> [[String]] { cards.map { [$0.cardText, $0.subtitle] + $0.lights.map(\.id) } }
        #expect(plain(queued.results) == plain(own.results) && queued.results.count == 1 && queued.results[0].lights.count == 2)
        #expect(plain(house.kept.suggestions(in: "kitchen", role: .setup)) == plain(ownKept.suggestions))
        #expect(queued.skipped == own.skipped && own.skipped == ["Kitchen Lamp 3"] && queued.sources.home == own.sources.home && queued.usedEditedPrompt)
        // Nothing of one room's in the other's.
        for facts in told {
            let other = facts.roomName == "Loft" ? "Kitchen" : "Loft"
            #expect(!facts.text.contains(other), "\(facts.text)")
        }
    }

    @Test func aRoomThatFailsSaysWhyAndTheNextGoesOn() async {
        let house = house { facts, choice in
            if facts.roomName == "Kitchen" { throw Broken() }
            return try await Self.off(facts, choice)
        }
        house.kept.replace([Self.three[1].lamp()], in: "kitchen", isRoom: true, with: [old(Self.three[1])])
        house.kept.replace([Self.three[2].lamp()], in: "study", isRoom: true, with: [old(Self.three[2])])
        await house.run()
        #expect(house.house.phase == .finished && house.runner("Kitchen")?.failures.map(\.why) == ["Apple Intelligence couldn’t answer."])
        // It keeps its older one; the Study's was replaced.
        #expect(house.kept.suggestions(in: "kitchen", role: .setup).map(\.title) == ["Old Kitchen"])
        #expect(house.kept.suggestions(in: "study", role: .setup).map(\.title) == ["Turn Off Study Lamp When Vacant"])
        #expect(house.house.summary(house.kept) == "2 suggestions in 2 rooms" && house.house.copyText?.contains("Kitchen Lamp: Apple Intelligence couldn’t answer.") == true)
        // One room that can't be read doesn't stop the others either.
        house.stores[2].home = nil
        #expect(house.house.runAgain(role: .setup))
        await house.house.finish()
        #expect(house.runner("Study")?.phase == .unavailable("Apple Home hasn’t loaded its automations yet. Try again soon.") && house.state("Loft") == .checked)
        #expect(house.kept.suggestions(in: "study", role: .setup).count == 1)
    }

    // MARK: Stopping (Q4)

    @Test func stoppingKeepsFinishedRoomsOnly() async {
        let house = house { facts, choice in
            if facts.roomName == "Study" { try await Task.sleep(for: .seconds(60)) }
            return try await Self.off(facts, choice)
        }
        for place in Self.three { house.kept.replace([place.lamp()], in: place.id, isRoom: true, with: [old(place)]) }
        #expect(house.house.start(house.job, role: .setup))
        await until("the Study is asked about") { house.writer.asked.contains("Study Lamp") }
        #expect(house.house.isRunning && house.house.copyText == nil)
        house.house.stop()
        #expect(house.house.phase == .stopped && !house.house.isRunning)
        await house.house.finish()
        #expect(house.state("Kitchen") == .checked && house.state("Study") == .notChecked && house.state("Loft") == .notChecked)
        #expect(Set(house.kept.suggestions.map(\.title)) == ["Turn Off Kitchen Lamp When Vacant", "Old Study", "Old Loft"])
        #expect(house.house.phase == .stopped && house.house.copyText?.contains("- Study: Not checked\n- Loft: Not checked") == true)
    }

    /// An answer that ignores being stopped is thrown away, and the next run waits for it.
    @Test func runAgainWaitsForTheOneThatWasStopped() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        var held = true, going = 0, most = 0
        let house = house { facts, choice in
            going += 1
            most = max(most, going)
            defer { going -= 1 }
            if held {
                held = false
                await Task { for await _ in gate { break } }.value
            }
            return try await Self.off(facts, choice)
        }
        #expect(house.house.start(house.job, role: .setup))
        await until("it's asked") { going == 1 }
        house.house.stop()
        #expect(house.house.runAgain(role: .setup) && house.house.phase == .reading)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(house.writer.asked.count == 1 && house.kept.suggestions.isEmpty)
        open.yield()
        await house.house.finish()
        #expect(most == 1 && house.house.phase == .finished && house.writer.asked.count == 4 && house.kept.suggestions.count == 3)
    }

    // MARK: Apple Intelligence (Q13)

    @Test func withoutTheModelNothingRuns() async {
        let house = house()
        house.writer.states = [.onDevice: .unavailable("Turned off")]
        await house.run()
        #expect(house.house.phase == .unavailable("Turned off") && house.house.rooms.isEmpty && house.writer.asked.isEmpty)
        // Nor without usage.
        let unset = self.house(library: UsageLibrary(keys: UsageKeys(services: [:])) { _, _ in UsageSnapshot() })
        await unset.run()
        guard case .noUsage = unset.house.phase else { Issue.record("has usage"); return }
        #expect(unset.writer.asked.isEmpty)
    }

    @Test func theModelGoingAwayPartwayEndsIt() async {
        let house = house()
        house.writer.answer = { [writer = house.writer] facts, choice in
            if facts.roomName == "Study" {
                writer.states = [.onDevice: .unavailable("Turned off")]
                throw Broken()
            }
            return try await Self.off(facts, choice)
        }
        await house.run()
        #expect(house.house.phase == .unavailable("Turned off"))
        #expect(house.state("Kitchen") == .checked && house.state("Loft") == .notChecked && house.kept.suggestions.map(\.roomID) == ["kitchen"])
    }

    // MARK: One at a time (Q1, Q6)

    @Test func onlyOneRunGoesAtATime() async throws {
        let house = house { _, _ in
            try await Task.sleep(for: .seconds(60))
            return ""
        }
        #expect(!house.house.start(house.job, role: .everyday) && house.house.phase == .idle)
        // A room's own run that doesn't notice its page was closed.
        let (gate, open) = AsyncStream.makeStream(of: Void.self), queue = house.house
        var ran = 0
        let page = Task { await queue.ownRun { ran += 1; await Task { for await _ in gate { break } }.value } }
        await until("the room's run began") { ran == 1 }
        #expect(!queue.start(house.job, role: .setup) && queue.phase == .idle && queue.hasOwnRun)
        page.cancel()
        await until("closing it gave the turn back") { !queue.hasOwnRun }
        #expect(queue.start(house.job, role: .setup))
        open.yield()
        #expect(await page.value)
        // While the house is checked, no other starts.
        #expect(await queue.ownRun { ran += 1 } == false && ran == 1)
        #expect(!queue.start(house.job, role: .setup) && !queue.runAgain(role: .setup) && queue.isRunning)
        queue.stop()
        await queue.finish()
        var started = true
        let isDone = await queue.ownRun { started = queue.runAgain(role: .setup) }
        #expect(isDone && !started && !queue.hasOwnRun)
    }

    /// Awake while any page shows a run that's going, and only then.
    @Test func theScreenStaysAwakeOnlyWhileARunShows() async {
        let house = house { _, _ in try await Task.sleep(for: .seconds(60)); return "" }, queue = house.house
        var awake: [Bool] = []
        queue.setAwake = { awake.append($0) }
        queue.pageAppeared()
        #expect(awake.isEmpty && queue.start(house.job, role: .setup) && awake == [true])
        queue.pageAppeared()
        queue.pageDisappeared()
        #expect(awake == [true])
        queue.pageDisappeared()
        #expect(awake == [true, false] && queue.isRunning)
        queue.pageAppeared()
        queue.stop()
        #expect(awake == [true, false, true, false])
        await queue.finish()
    }

    // MARK: The background (Q7)

    @Test func aRequestThatFailedInTheBackgroundIsTriedOnceMore() async {
        var failures = 2
        let house = house()
        house.kept.replace([Self.three[1].lamp()], in: "kitchen", isRoom: true, with: [old(Self.three[1])])
        house.writer.answer = { [queue = house.house, kept = house.kept] facts, choice in
            guard facts.roomName == "Kitchen", failures > 0 else { return try await Self.off(facts, choice) }
            failures -= 1
            #expect(kept.suggestions.map(\.title) == ["Old Kitchen"])
            queue.setActive(false)
            throw Broken()
        }
        #expect(house.house.start(house.job, role: .setup))
        await until("it failed") { failures == 1 }
        // Nothing is asked until the app is back.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(house.writer.asked == ["Kitchen Lamp"] && house.house.isRunning)
        house.house.setActive(true)
        await until("it failed again") { failures == 0 }
        house.house.setActive(true)
        await house.house.finish()
        // Once more, and then it's a failure like any other.
        #expect(house.writer.asked == ["Kitchen Lamp", "Kitchen Lamp", "Study Lamp", "Loft Lamp"])
        #expect(house.runner("Kitchen")?.failures.count == 1 && house.house.phase == .finished)
    }

    @Test func aRequestThatFailedOnScreenIsntTriedAgain() async {
        let house = house { _, _ in throw Broken() }
        // Away before the run, which is no reason.
        house.house.setActive(false)
        house.house.setActive(true)
        await house.run()
        #expect(house.writer.asked.count == 3)
    }

    /// Leaving between two lights: the next isn't asked until the app is back, and Stop ends the wait.
    @Test(arguments: [true, false]) func nothingIsAskedWhileAway(_ comesBack: Bool) async {
        let house = house([Place("Loft", Self.hours(8, 9), Self.hours(8, 9))])
        house.writer.answer = { [queue = house.house] facts, choice in
            if facts.light.name == "Loft Lamp 1" { queue.setActive(false) }
            return try await Self.off(facts, choice)
        }
        #expect(house.house.start(house.job, role: .setup))
        await until("the first is asked about") { house.writer.asked.count == 1 }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(house.writer.asked == ["Loft Lamp 1"] && house.house.isRunning)
        if comesBack { house.house.setActive(true) } else { house.house.stop() }
        await house.house.finish()
        #expect(house.writer.asked.count == (comesBack ? 2 : 1) && house.kept.suggestions.isEmpty != comesBack)
    }

    /// Private Cloud's failure on return is asked again there, not settled on device.
    @Test func comingBackAsksPrivateCloudAgain() async {
        var asked: [AutomationModelChoice] = []
        let house = house([Place("Loft", Self.hours(8, 9))])
        house.writer.answer = { [queue = house.house] facts, choice in
            asked.append(choice)
            if asked.count == 1 {
                queue.setActive(false)
                queue.setActive(true)
                throw Broken()
            }
            return try await Self.off(facts, choice)
        }
        var job = house.job
        job.choice = { .privateCloud }
        #expect(house.house.start(job, role: .setup))
        await house.house.finish()
        #expect(asked == [.privateCloud, .privateCloud] && house.kept.suggestions.count == 1)
    }

    // MARK: A card made meanwhile (Q9, Q19)

    @Test func aChangeMadeDuringTheRunCounts() async {
        let house = house(), added = AutomationDraft.Step(channelID: Self.three[0].lamp(), on: false)
        var loft: [Bool] = []
        house.writer.answer = { [weak house] facts, choice in
            if facts.roomName == "Loft" { loft.append(facts.step(facts.automations[0].draft.steps) != nil) }
            // Made on the Loft's card while the Kitchen is checked.
            if facts.roomName == "Kitchen" {
                house?.change { home in home.automations.indices.filter { home.automations[$0].name == "Loft Empties" }.forEach { home.automations[$0].draft.steps.append(added) } }
            }
            return try await Self.off(facts, choice)
        }
        await house.run()
        // The Kitchen isn't asked again for a change that isn't about it.
        #expect(loft == [true] && house.writer.asked == ["Kitchen Lamp", "Study Lamp", "Loft Lamp"])
    }

    /// Made in the very room being checked: what it was told is out of date, so it's asked again.
    @Test func aChangeInTheRoomBeingCheckedAsksAgainAndTheOneBeingMadeStays() async throws {
        let house = house([Place("Loft", Self.hours(8, 9))]), place = Place("Loft", Self.hours(8, 9))
        await house.run()
        let card = try #require(house.kept.suggestions.first)
        var told: [Bool] = []
        house.writer.answer = { [weak house] facts, _ in
            told.append(facts.step(facts.automations[0].draft.steps) != nil)
            if told.count == 1 { #expect(house?.kept.begin(card.id) == true) }
            return told.count == 1 ? try await Self.off(facts, .onDevice) : #"{"suggestions": []}"#
        }
        #expect(house.house.runAgain(role: .setup))
        await until("it's asked") { told.count == 1 }
        // While it's being made, the room's results wait.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(house.house.isRunning && house.kept.suggestions.map(\.id) == [card.id])
        house.change { $0.automations[0].draft.steps.append(.init(channelID: place.lamp(), on: false)) }
        house.kept.end()
        await house.house.finish()
        #expect(told == [false, true] && house.house.phase == .finished && house.kept.suggestions.isEmpty)
    }

    /// Stop ends the wait for a card being made, too, and leaves that card alone.
    @Test func stoppingWhileACardIsBeingMade() async throws {
        let house = house([Place("Loft", Self.hours(8, 9))])
        await house.run()
        let card = try #require(house.kept.suggestions.first)
        #expect(house.kept.begin(card.id) && house.house.runAgain(role: .setup))
        await until("it's waiting") { house.state("Loft") == .checking }
        house.house.stop()
        await house.house.finish()
        #expect(house.house.phase == .stopped && house.writer.asked.count == 1 && house.kept.suggestions.map(\.id) == [card.id])
    }

    /// HomeKit gives actions in no order: the same ones in another aren't a change.
    @Test func anotherOrderIsntAChange() async {
        let house = house([Place("Loft", Self.hours(8, 9))]), more = AutomationDraft.Step(channelID: "another", on: false)
        house.change { $0.automations[0].draft.steps.append(more) }
        house.writer.answer = { [weak house] facts, choice in
            house?.change { $0.automations[0].draft.steps.reverse() }
            return try await Self.off(facts, choice)
        }
        await house.run()
        #expect(house.writer.asked.count == 1 && house.kept.suggestions.count == 1)
    }

    /// Two rooms' new automations never share a name: neither once the first is made, nor when it's
    /// made while the second's room is being checked. Undo gives the name back.
    @Test(arguments: [false, true]) func newAutomationsInTwoRoomsGetNamesOfTheirOwn(_ whileChecking: Bool) async throws {
        let house = house(Array(Self.three.prefix(2)))
        for store in house.stores {
            let lights = (store.room?.lights ?? []).map { var light = $0; light.name = "Ceiling Light"; return light }
            store.room?.lights = lights
        }
        func made(_ name: String, _ room: String) -> HomeAutomations.Automation {
            Den.automation(AutomationDraft(triggerID: "made", name: name, start: .presence(sensorID: room + "-sensor", detected: false), steps: [.init(channelID: room + "-lamp0", on: false)]))
        }
        func name(_ room: String) -> String? { house.kept.suggestions(in: room, role: .setup).first?.draft?.name }
        house.writer.answer = { [weak house] facts, _ in
            if whileChecking, facts.roomName == "Loft" { house?.change { $0.automations.append(made("Ceiling Light Off When Empty", "kitchen")) } }
            return try Den.json([["kind": "newAutomation", "start": "roomEmpties", "power": "off"]])
        }
        await house.run()
        let first = try #require(name("kitchen"))
        #expect(first == "Ceiling Light Off When Empty" && name("loft") == (whileChecking ? "\(first) 2" : first))
        guard !whileChecking else { return }
        let card = try #require(house.kept.suggestions(in: "kitchen", role: .setup).first), new = made(first, "kitchen")
        house.kept.settle(card.id, SuggestionOutcome(state: .made, lines: [])) { $0.adopt(new, from: nil) }
        #expect(name("loft") == "\(first) 2")
        house.kept.settle(card.id, nil) { $0.forget("made", after: SuggestionReading(new)) }
        #expect(name("loft") == first && name("kitchen") == first)
    }

    /// The count is of what's still to look at, as the sparkles' is.
    @Test func theCountFollowsWhatsPutAway() async throws {
        let house = house()
        await house.run()
        house.kept.dismiss(try #require(house.kept.suggestions(in: "loft", role: .setup).first).id)
        #expect(house.house.summary(house.kept) == "2 suggestions in 2 rooms")
        house.kept.suggestions.map(\.id).forEach(house.kept.dismiss)
        #expect(house.house.summary(house.kept) == "No suggestions left")
        let none = self.house { _, _ in #"{"suggestions": []}"# }
        await none.run()
        #expect(none.house.summary(none.kept) == "No suggestions" && none.house.copyText?.contains("Nothing to change.") == true)
    }

    // MARK: The sample home and the page (Q14 to Q16, Q23)

    private func sample(_ state: SampleSuggestions.HouseState) async -> (SuggestionHouse, SuggestionStore) {
        let stores = [SampleHomeStore()] + SampleSuggestions.houseRooms(SampleHomeStore.otherRooms()).map { SampleHomeStore(room: $0) }
        let kept = SuggestionStore(file: nil), house = SuggestionHouse(), container = HomeData.container(inMemory: true)
        kept.makeWriter = { SampleSuggestions.houseWriter(state) }
        let library = UsageLibrary(keys: SampleUsage.keys) { now, days in SampleUsage.snapshot(now: now, offline: false, days: days) }
        #expect(house.start(.init(source: .sample(stores), context: container.mainContext, library: library, suggestions: kept), role: .setup))
        if state == .running || state == .stopped {
            await until("the second room") { if case .checking(_, 2, _) = house.phase { true } else { false } }
            if state == .stopped { house.stop() }
        } else {
            await house.finish()
        }
        withExtendedLifetime(container) {}
        return (house, kept)
    }

    @Test(arguments: SampleSuggestions.HouseState.allCases) func theSampleHomeShowsEachState(_ state: SampleSuggestions.HouseState) async {
        let (house, kept) = await sample(state)
        switch state {
        case .running: #expect(house.isRunning && !kept.suggestions.isEmpty)
        case .stopped: #expect(house.phase == .stopped && house.rooms.contains { $0.state == .notChecked } && !kept.suggestions.isEmpty)
        case .finished: #expect(house.phase == .finished && house.rooms.count { $0.state == .checked } > 1 && house.rooms.contains { $0.state == .skipped("No occupancy sensor") })
        case .unavailable: if case .unavailable = house.phase {} else { Issue.record("has a model") }
        }
        // The page keeps to a phone's width, and a popover's, at every text size. A point more, since a 3x screen can round a pixel up.
        for text in [DynamicTypeSize.xSmall, .large, .accessibility5] {
            let page = SuggestionHousePage(place: .popover) {}.environment(house).environment(kept).dynamicTypeSize(text)
            let size = UIHostingController(rootView: page).sizeThatFits(in: CGSize(width: 320, height: 10_000))
            #expect(size.width <= 321 && size.height > 44, "\(state) \(size)")
        }
        house.stop()
        await house.finish()
    }

    /// Rooms' order as it was arranged, areas too; each room once.
    @Test func theRoomsComeInTheOrderTheyreArranged() {
        let container = HomeData.container(inMemory: true), context = container.mainContext
        let source = RoomsScreen.Source.sample([SampleHomeStore()] + SampleHomeStore.otherRooms().map { SampleHomeStore(room: $0) })
        #expect(source.arrangedRooms(in: context).map(\.name) == ["Living Room", "Office", "Hall", "Kitchen", "Courtyard", "Terrace", "Patio", "Bedroom"])
        context.insert(AreaPosition(areaID: "upper-floor", position: 0))
        #expect(source.arrangedRooms(in: context).first?.name == "Bedroom" && source.arrangedRooms(in: context).count == 8)
    }
}
