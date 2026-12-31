import Foundation
import Testing
@testable import HomeApp

/// F3i - A Break as Two Automations in a bedroom, against a made-up home (Z3, Z4, Z6 to Z8, Z10 to Z13).
@MainActor
struct BreakAsTwoTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let nap = Sample.nap, gap = Sample.nap.condition
    private static var pair: BreakForm { BreakForm(labels: [nap.id: "Nap"]) }

    private func form(_ den: Den, _ id: String = Sample.lights) -> BreakForm? { den.home[id]?.form }
    private func edit(_ den: Den, _ edit: BreakEdit) async throws { await den.make(try den.plan(.dayBreak(edit))) }
    /// The Nap as it was before F3i.
    private func old() -> Den {
        let den = BedroomBreaksTests.split { $0[$0.count - 1].conditions.append(Self.gap) }
        den.standard.change(den.roomID) { $0.breaks = [Self.nap] }
        return den
    }

    @Test func aNewBreakMakesTwo() async throws {
        let den = BedroomBreaksTests.split(), before = den.readings
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(form(den) == Self.pair && form(den, Sample.occupied) == .one)
        // Stop and Delete Break give it its hours back, and Play makes it again.
        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap, isOn: false))
        #expect(form(den) == .one && den.readings == before)
        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap))
        #expect(form(den) == Self.pair)
        var later = Self.nap
        (later.from, later.to) = (Self.time(13), Self.time(16))
        try await edit(den, BreakEdit(old: Self.nap, new: later))
        #expect(form(den) == BreakForm(labels: [later.id: "Nap"]))
        // A second one makes three.
        let rest = StandardBreak(label: "Rest", from: Self.time(9), to: Self.time(9, 45), stops: [Sample.lights])
        try await edit(den, BreakEdit(new: rest))
        #expect(form(den) == BreakForm(labels: [later.id: "Nap", rest.id: "Rest"]))
        try await edit(den, BreakEdit(old: later, new: nil, isOn: false))
        #expect(form(den) == BreakForm(labels: [rest.id: "Rest"]))
        try await edit(den, BreakEdit(old: rest, new: nil, isOn: false))
        #expect(form(den) == .one && den.readings == before)
    }

    @Test func anotherDeviceReadsItsLabel() async throws {
        let den = BedroomBreaksTests.split()
        try await edit(den, BreakEdit(new: Self.nap))
        den.standard.change(den.roomID) { $0.breaks = [] }
        #expect(den.read()?.breaks().map(\.value) == [Self.nap])
        // What was chosen here wins while its hours are the same.
        var quiet = Self.nap
        quiet.label = "Quiet"
        den.standard.change(den.roomID) { $0.breaks = [quiet] }
        #expect(den.read()?.breaks().map(\.value.label) == ["Quiet"])
        quiet.to = Self.time(16)
        den.standard.change(den.roomID) { $0.breaks = [quiet] }
        #expect(den.read()?.breaks().map(\.value.label) == ["Nap"])
    }

    @Test func anotherLabelRenamesTheLaterOne() async throws {
        let den = BedroomBreaksTests.split()
        try await edit(den, BreakEdit(new: Self.nap))
        let readings = den.readings, saves = den.home.saves.count
        var quiet = Self.nap
        quiet.label = "Quiet"
        try await edit(den, BreakEdit(old: Self.nap, new: quiet))
        #expect(form(den) == BreakForm(labels: [Self.nap.id: "Quiet"]) && den.readings == readings && den.home.saves.count == saves + 1)
        // Refused, it keeps its name here too.
        (den.home.refuses, den.home.refusesOn) = ("change its conditions", den.home.saves.count + 1)
        try await edit(den, BreakEdit(old: quiet, new: Self.nap))
        #expect(form(den) == BreakForm(labels: [Self.nap.id: "Quiet"]) && den.read()?.breaks().map(\.value) == [quiet])
        #expect(den.result?.state == .unchanged)
        // Locked, only this device calls it something else.
        den.home.refuses = nil
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        try await edit(den, BreakEdit(old: quiet, new: Self.nap))
        #expect(form(den) == BreakForm(labels: [Self.nap.id: "Quiet"]) && den.read()?.breaks().map(\.value) == [Self.nap])
    }

    // MARK: The old form (Z10)

    @Test func anOldOneIsLeftAndCanBeTwo() async throws {
        let den = old(), readings = den.readings, shown = try #require(den.read()?.breaks().first)
        #expect(form(den) == .one && shown.value == Self.nap)
        // Another reason, and it stays one.
        BedroomBreaksTests.addDoor(den)
        await den.add(try den.plan(.doorShut))
        #expect(form(den) == .one)
        await den.undo()
        #expect(form(den) == .one && den.readings == readings)
        // Its own button.
        let two = try #require(den.read()?.useTwo(shown))
        try await edit(den, two)
        #expect(form(den) == Self.pair && den.readings == readings && den.result == nil)
        #expect(den.read()?.useTwo(shown) == nil)
    }

    @Test func otherHoursMakeItTwo() async throws {
        let den = old(), room = try #require(den.read()), item = try #require(room.items.first { $0.id == Sample.lights })
        var draft = item.draft
        draft.conditions = draft.conditions.map { $0.isHours ? .between(Self.time(7), Self.time(20)) : $0 }
        #expect(room.form(saving: draft, over: item) == Self.pair)
        #expect(room.form(saving: item.draft, over: item) == .one)
        // A new one with a break is two from the start.
        draft.triggerID = nil
        #expect(room.form(saving: draft, over: nil) == Self.pair)
    }

    @Test func useTwoIsAllOrNone() async throws {
        let den = old(), id = Sample.occupied
        den.home.edit(id) { $0.draft.conditions.append(Self.gap) }
        let shown = try #require(den.read()?.breaks().first), readings = den.readings
        (den.home.refuses, den.home.refusesOn) = ("change its conditions", 2)
        try await edit(den, try #require(den.read()?.useTwo(shown)))
        #expect(form(den) == .one && form(den, id) == .one && den.readings == readings)
        #expect(den.result?.state == .unchanged && den.home.saves.count == 3)
        // One that can't be put back says how it is.
        (den.home.refuses, den.home.refusesOn) = (nil, nil)
        den.home.meanwhile = { home in if home.saves.count == 5 { (home.refuses, home.refusesOn) = ("change its conditions", nil) } }
        try await edit(den, try #require(den.read()?.useTwo(shown)))
        #expect(den.readings == readings && den.result?.state == .left)
        #expect(den.result?.lines.contains { $0.contains("as two automations in HomeKit") } == true)
    }

    @Test func aHomeThatKeepsItAsOneIsRefused() async throws {
        let den = old(), shown = try #require(den.read()?.breaks().first), two = try #require(den.read()?.useTwo(shown)), readings = den.readings
        den.home.atTheEnd = { $0.edit(Sample.lights) { $0.form = .one } }
        try await edit(den, two)
        #expect(den.result?.state == .unchanged && den.readings == readings && form(den) == .one)
    }

    @Test func itIsntOfferedWhereItCantBe() throws {
        let den = old(), shown = try #require(den.read()?.breaks().first)
        func offered() -> Bool { den.read()?.useTwo(shown) != nil }
        #expect(offered())
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(!offered())
        den.standard.setLocked(false, Sample.lights, in: den.roomID)
        den.home.cannotPair = [Sample.lights]
        #expect(!offered())
        (den.home.cannotPair, den.home.homeMade) = ([], [Sample.lights])
        #expect(!offered())
        den.home.homeMade = []
        // At the start of its hours it divides nothing.
        den.home.edit(Sample.lights) { $0.draft.conditions = $0.draft.conditions.map { $0.isHours ? .between(Self.time(12, 30), Self.time(20)) : $0 } }
        #expect(den.read()?.breaks().count == 1 && !offered())
        // A stopped one isn't in the home at all.
        #expect(den.read()?.useTwo(.init(value: Self.nap, isOn: false, text: "")) == nil)
    }

    /// One left by a save that didn't finish (Z5, Z9).
    @Test func whatsInTheWayIsSaidAndNothingWritten() async throws {
        let den = BedroomBreaksTests.split(), stray = "Den Lights, After Nap"
        den.home.inTheWay = [Sample.lights: stray]
        let plan = try den.plan(.dayBreak(BreakEdit(new: Self.nap)))
        #expect(plan.problem?.contains(stray) == true)
        await den.make(plan)
        #expect(den.home.saves.isEmpty && form(den) == .one)
        // One that's changed for another reason isn't held up.
        BedroomBreaksTests.addDoor(den)
        #expect(try den.plan(.doorShut).problem == nil)
        // Nor is Use Two Automations offered, and other hours are refused by the save.
        let kept = old()
        kept.home.inTheWay = [Sample.lights: stray]
        let shown = try #require(kept.read()?.breaks().first), readings = kept.readings
        #expect(kept.read()?.useTwo(shown) == nil)
        var draft = try #require(kept.home[Sample.lights]?.draft)
        draft.conditions = draft.conditions.map { $0.isHours ? .between(Self.time(7), Self.time(20)) : $0 }
        guard case .failed(let message) = await kept.home.saveAutomation(draft, enable: true) else { return #expect(Bool(false)) }
        #expect(message.contains(stray) && kept.readings == readings)
    }

    // MARK: Made in the Home app (Z4)

    @Test func oneFromTheHomeAppNeedsAScene() async throws {
        let den = BedroomBreaksTests.split()
        den.home.homeMade = [Sample.lights]
        #expect(den.read()?.breakChoices().first { $0.id == Sample.lights }?.why?.contains("in a scene") == true)
        let both = StandardBreak(label: "Nap", from: Self.nap.from, to: Self.nap.to, stops: [Sample.lights, Sample.occupied])
        try await edit(den, BreakEdit(new: both))
        #expect(form(den) == .one && den.home[Sample.lights]?.draft.conditions.contains(Self.gap) == false && form(den, Sample.occupied) == Self.pair)
        #expect(den.result?.lines.first?.contains("left out") == true)
    }

    @Test func itsOldBreakStillWorks() async throws {
        let den = old(), before = BedroomBreaksTests.split().readings
        den.home.homeMade = [Sample.lights]
        #expect(den.read()?.breakChoices(for: Self.nap).first { $0.id == Sample.lights }?.why == nil)
        var later = Self.nap
        (later.from, later.to) = (Self.time(13), Self.time(16))
        try await edit(den, BreakEdit(old: Self.nap, new: later))
        #expect(den.home[Sample.lights]?.draft.conditions.contains(later.condition) == true && form(den) == .one)
        try await edit(den, BreakEdit(old: later, new: nil, isOn: false))
        #expect(den.home[Sample.lights]?.draft.conditions.contains(where: \.isBreak) == false && den.readings.keys == before.keys)
        #expect(den.home.homeMade == [Sample.lights])
    }

    @Test func oneThatRunsGoodNightKeepsTheOldForm() async throws {
        let den = BedroomBreaksTests.split()
        den.home.cannotPair = [Sample.lights]
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(den.home[Sample.lights]?.draft.conditions.contains(Self.gap) == true && form(den) == .one && den.result == nil)
    }

    // MARK: Beside the other rows (Z11, Z12)

    @Test func theRowsAreTheSameBesideAPair() async throws {
        let one = old(), two = old()
        two.home.edit(Sample.lights) { $0.form = Self.pair }
        func stops(_ den: Den) -> [[String]] { den.day()?.stops.map { $0.automations.map(\.id) } ?? [] }
        #expect(one.rows == two.rows && one.readings == two.readings)
        #expect(!stops(one).isEmpty && stops(one) == stops(two))
        // The door, on both; and a paused one stays so.
        BedroomBreaksTests.addDoor(two)
        await two.add(try two.plan(.doorShut))
        #expect(form(two) == Self.pair)
        two.home.edit(Sample.lights) { $0.isEnabled = false }
        two.pauses = [AutomationPauses(triggers: [Sample.lights: .distantFuture])]
        try await edit(two, BreakEdit(old: Self.nap, new: nil, isOn: false))
        #expect(two.home[Sample.lights]?.isEnabled == false && form(two) == .one)
    }

    @Test func aLockedSceneCanBeShared() async throws {
        let den = BedroomBreaksTests.split()
        den.home.edit(Sample.lights) { $0.draft.lockedScene = "Evening" }
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(form(den) == Self.pair && den.home[Sample.lights]?.draft.lockedScene == "Evening")
        #expect(den.home.saves.last?.draft.steps == den.home[Sample.lights]?.draft.steps)
    }

    @Test func otherRoomsHaveNone() {
        let den = Den(tagged: false)
        #expect(den.home.automations.allSatisfy { $0.form == .one } && den.read()?.breaks().isEmpty == true)
        #expect(den.read()?.breakPlan(BreakEdit(old: Self.nap, new: Self.nap, usesTwo: true)) == nil)
    }

    // MARK: The sample home (Z13)

    @Test func theSampleHomeKeepsBothWays() async throws {
        var room = Sample.room()
        Sample.split(&room, nap: true)
        let store = SampleHomeStore(access: .ready, room: room), draft = try #require(room.automations.first { $0.id == Sample.lights }?.draft)
        func form() -> BreakForm? { store.homeAutomations()?.automations.first { $0.id == Sample.lights }?.form }
        #expect(form() == .one)
        _ = await store.saveAutomation(draft, enable: true)
        #expect(form() == .one)
        _ = await store.saveAutomation(draft, enable: true, form: Self.pair)
        #expect(form() == Self.pair && store.room?.automations.first { $0.id == Sample.lights }?.form == Self.pair)
    }
}
