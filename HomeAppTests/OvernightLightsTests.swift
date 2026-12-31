import Foundation
import Testing
@testable import HomeApp

/// F3l - Kitchen Template (O1 to O6): a room's hours without a TV, and the accents overnight, against made-up homes only.
@MainActor
struct OvernightLightsTests {
    typealias Sample = SampleLivingRoom
    typealias Den = SharedRoomTests.Den
    typealias Condition = AutomationDraft.Condition

    /// Where the room's TV is, if it has one.
    enum TV: CaseIterable { case none, inHome, onTheMac, amongMedia }

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = Condition.between(time(6, 30), time(22)), early = Condition.between(time(6, 30), time(18, 30))
    /// First to Last Occupied, as `Den.use` has them.
    nonisolated private static let used = Condition.between(time(5, 45), time(22, 45))
    nonisolated private static let below = Condition.reading(sensorID: Sample.lux, above: false, value: 20)
    nonisolated private static let tvOff = Condition.television(id: Sample.tv, on: false)

    private func put(_ tv: TV, in den: Den) {
        switch tv {
        case .none: break
        case .inHome: den.home.room?.televisions = [RoomTelevision(id: Sample.tv, name: "Example TV", reachable: true)]
        case .onTheMac: den.standard.setBridgeTVs([Sample.roomName])
        case .amongMedia: den.home.room?.media.append(Device(id: "box", name: "Example Box", kind: .television, reachable: false, unreachableSince: nil, channels: []))
        }
    }

    /// The sample room with its lights in one automation for the dark, at any hour unless `hours` says when.
    private func den(_ tv: TV = .none, hours: Condition? = nil, lightSensor: Bool = true) throws -> Den {
        let den = try Den(lightSensor: lightSensor) { drafts in
            drafts[0].name = StandardKind.darkLights.name(in: Sample.roomName)
            drafts[0].conditions = [hours, lightSensor ? Self.below : .dark(true)].compactMap(\.self)
            drafts[1].name = StandardKind.vacant.name(in: Sample.roomName)
            drafts[1].steps.append(.init(channelID: Sample.strip, on: false))
            drafts.remove(at: 2)
        }
        den.home.room = try Sample.withMainLight(#require(den.home.room), hasTV: false)
        den.home.isBedroom = false
        put(tv, in: den)
        den.use { $0.lights = Sample.splitUse }
        return den
    }

    /// Split already, with these conditions on each half.
    private func split(_ main: [Condition], _ accents: [Condition], _ tv: TV = .none, _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
        let den = try Den { drafts in
            drafts = Sample.splitDrafts
            (drafts[0].conditions, drafts[1].conditions) = (main, accents)
            change(&drafts)
        }
        den.home.room = try Sample.withMainLight(#require(den.home.room), hasTV: false)
        den.home.isBedroom = false
        put(tv, in: den)
        den.use()
        return den
    }

    private func plain(_ texts: [String]) -> [String] { texts.map { $0.replacing("\u{202F}", with: " ") } }
    private func conditions(_ den: Den, _ kind: StandardKind) -> [Condition]? { den.one(kind)?.draft.conditions }

    // MARK: The split (O1 to O3)

    @Test func whichTVItIs() throws {
        for tv in TV.allCases {
            let read = try #require(den(tv).read())
            #expect(read.hasTV == (tv != .none) && read.hasOtherTV == (tv == .onTheMac || tv == .amongMedia), "\(tv)")
        }
        // Once Apple Home has it, that's the one.
        let both = try den(.onTheMac)
        put(.inHome, in: both)
        #expect(both.read()?.hasOtherTV == false && both.read()?.hasTV == true)
        // The Mac's in another room isn't here.
        let other = try den()
        other.standard.setBridgeTVs(["Another Room"])
        #expect(other.read()?.hasTV == false)
    }

    @Test func withoutATVTheAccentsRunOvernight() async throws {
        let den = try den(), before = den.readings, levels = den.home[Sample.occupied]?.draft.steps, plan = try den.plan(.splitLights)
        #expect(plan.isReady && plan.hours == SuggestionHours([Self.used]))
        #expect(plain(plan.notes) == ["From 10:45 PM to 5:45 AM only the accent lights come on.", "The hours are from First to Last Occupied."])
        await den.make(plan)
        #expect(conditions(den, .darkLights) == [Self.used, Self.below] && conditions(den, .secondaryLights) == [])
        // Each at the level it had.
        #expect(den.one(.secondaryLights)?.draft.steps == levels)
        // The hours can still be picked, and what's left is said by those.
        await den.undo()
        #expect(den.readings == before)
        var tweak = StandardTweak()
        tweak.hours = SuggestionHours(from: Self.time(7), to: Self.time(21))
        let picked = try den.plan(.splitLights, tweak)
        #expect(plain(picked.notes) == ["From 9 PM to 7 AM only the accent lights come on."] && picked.new?.conditions == [])
        // Before anything is recorded it's 6 AM to 10 PM.
        den.use { ($0.first, $0.last, $0.lights) = (nil, nil, Sample.splitUse) }
        #expect(try den.plan(.splitLights).hours == SuggestionHours(from: Self.time(6), to: Self.time(22)))
    }

    @Test func withoutATVItsOwnHoursStayOnBoth() async throws {
        let den = try den(hours: Self.day), plan = try den.plan(.splitLights)
        #expect(plan.hours == SuggestionHours([Self.day]) && plan.notes.isEmpty)
        await den.make(plan)
        #expect(conditions(den, .darkLights) == [Self.day, Self.below] && conditions(den, .secondaryLights) == [Self.day])
    }

    /// As they did before.
    @Test(arguments: [TV.onTheMac, .amongMedia]) func withATVElsewhereItStillStops(_ tv: TV) throws {
        let any = try den(tv).plan(.splitLights), own = try den(tv, hours: Self.day).plan(.splitLights)
        #expect(any.hours == SuggestionHours(from: Self.time(4), to: Self.time(18, 30)) && any.new?.conditions == [])
        #expect(own.hours == SuggestionHours([Self.early]) && own.new?.conditions == [Self.day])
        #expect(plain(own.notes) == ["This room has no TV in Apple Home, so after 6:30 PM only the accent lights come on."])
        #expect(try den(tv, lightSensor: false).plan(.splitLights).hours == nil)
    }

    @Test func withATVInAppleHomeNothingChanges() throws {
        let plan = try den(.inHome).plan(.splitLights)
        #expect(plan.hours == nil && plan.new?.conditions == [] && plan.changes[0].draft.conditions == [Self.below, Self.tvOff])
    }

    // MARK: Turn On Lights When Dark (O4)

    @Test(arguments: TV.allCases) func aNewOneRunsAtAnyHourWithoutATV(_ tv: TV) async throws {
        let den = try Den { $0.removeAll() }
        put(tv, in: den)
        den.use()
        var tweak = StandardTweak()
        tweak.lights[Sample.lamp] = true
        let plan = try den.plan(.darkLights, tweak)
        #expect(plan.hours == (tv == .none ? nil : SuggestionHours([Self.used])))
        #expect(plan.notes == [tv == .none ? "It runs at any hour, so a light comes on at night too." : "The hours are from First to Last Occupied."])
        await den.make(plan)
        #expect(conditions(den, .darkLights) == (tv == .none ? [Self.below] : [Self.used, Self.below]))
        // Hours that are picked are kept.
        tweak.hours = SuggestionHours([Self.day])
        await den.undo()
        #expect(try den.plan(.darkLights, tweak).new?.conditions.first == Self.day)
    }

    /// One that takes over lights keeps what they had, any hour included.
    @Test(arguments: [day, nil] as [Condition?]) func oneThatTakesOverKeepsTheHours(_ hours: Condition?) async throws {
        let den = try Den { $0[0].conditions = [hours, .dark(true)].compactMap(\.self) }
        den.use()
        let plan = try den.plan(.darkLights)
        #expect(plan.hours == hours.flatMap { SuggestionHours([$0]) } && plan.notes == ["The hours are the ones Room Occupied has now."])
        await den.make(plan)
        #expect(conditions(den, .darkLights)?.first(where: \.isHours) == hours)
    }

    /// Something else turns a light on already, so it isn't the room's first.
    @Test func besideAnotherOneItRunsFirstToLast() throws {
        let den = try Den { drafts in
            drafts = [AutomationDraft(triggerID: "motion", name: "Motion", start: .presence(sensorID: "motion-only", detected: true), steps: [.init(channelID: Sample.strip, on: true)])]
        }
        den.home.room?.sensors.append(SensorReading(id: "motion-only", kind: .motion, value: 0, sensorName: "Motion", updated: .now, accessoryID: "other"))
        den.use()
        #expect(try den.plan(.darkLights).hours == SuggestionHours([Self.used]))
    }

    @Test func aNewOneInABedroomKeepsItsDay() throws {
        let den = BedroomTemplateTests.Den { $0.removeAll { $0.start == .presence(sensorID: SampleBedroom.sensor, detected: true) } }
        let plan = try den.plan(.darkLights)
        #expect(plan.hours != nil && !plan.notes.contains { $0.contains("any hour") })
    }

    // MARK: Never shorter (O5)

    @Test func matchTheHoursNeverShortens() throws {
        // The accents at any hour aren't missing anyone, so there's no row, and none for a room's only light.
        let nights = [1 * 60, 2 * 60, 3 * 60, 5 * 60 + 50, 6 * 60]
        let any = try split([Self.day, Self.below], [])
        any.use { $0.missed = nights }
        #expect(!any.has(.matchHours))
        let one = try Den { $0[0].conditions = [Self.below] }
        one.use { $0.missed = nights }
        #expect(!one.has(.matchHours))
        // With hours, whatever is picked, each keeps every minute it had.
        let both = try split([Self.day, Self.below], [Self.day])
        both.use { $0.missed = nights }
        for (hours, count) in [(nil, 2), (SuggestionHours(from: Self.time(9), to: Self.time(17)), 0), (SuggestionHours(from: Self.time(5), to: Self.time(20)), 2), (SuggestionHours(from: Self.time(8), to: Self.time(1)), 2)] as [(SuggestionHours?, Int)] {
            var tweak = StandardTweak()
            tweak.hours = hours
            let plan = try both.plan(.matchHours, tweak)
            #expect(plan.changes.count == count)
            for change in plan.changes {
                let was = try #require(both.home[change.id]?.draft.conditions)
                #expect(StandardRoom.runs(change.draft.conditions).isSuperset(of: StandardRoom.runs(was)), "\(String(describing: hours))")
            }
        }
        // Both halves get longer together: neither one is cut short for the other.
        #expect(try both.plan(.matchHours).changes.allSatisfy { $0.draft.conditions.contains(Self.used) } && both.plan(.matchHours).changes.count == 2)
    }

    /// After a split without a TV the accents have every hour the main lights have. Where someone gave them
    /// fewer, the move says so before it's made (F42, A10 to A13), and never changes their hours.
    @Test func movingALightNeverShortensItUnsaid() async throws {
        func reading(_ drafts: inout [AutomationDraft]) { drafts[0].steps.append(.init(channelID: Sample.reading, on: true, level: 55)) }
        func moved(_ main: [Condition], _ accents: [Condition]) throws -> Den {
            let den = try split(main, accents, .none, reading)
            den.home.room = try Sample.withLampDimmer(#require(den.home.room))
            return den
        }
        for (main, accents) in [([Self.used, Self.below], []), ([Self.day, Self.below], [Self.day])] as [([Condition], [Condition])] {
            let den = try moved(main, accents)
            #expect(StandardRoom.runs(accents).isSuperset(of: StandardRoom.runs(main)))
            await den.make(try den.plan(.moveAccents))
            #expect(conditions(den, .secondaryLights) == accents && den.one(.secondaryLights)?.draft.steps.contains { $0.channelID == Sample.reading && $0.level == 55 } == true)
        }
        let fewer = try moved([Self.below], [Self.day]), plan = try fewer.plan(.moveAccents)
        #expect(plain(plan.warnings) == ["The Reading Lamp will come on only from 6:30 AM to 10 PM."] && !plan.addsNow(in: fewer.home))
    }

    // MARK: What reads those hours (O6)

    @Test func whatStopsEarly() {
        func hours(_ condition: Condition) -> SuggestionHours { SuggestionHours([condition])! }
        #expect(StandardRoom.stops(hours(Self.early), before: hours(Self.day)) && StandardRoom.stops(hours(Self.early), before: nil))
        #expect(StandardRoom.stops(SuggestionHours(from: Self.time(4), to: Self.time(18, 30)), before: nil))
        #expect(!StandardRoom.stops(hours(Self.day), before: hours(Self.day)) && !StandardRoom.stops(hours(Self.used), before: nil))
        // Last Occupied can be past midnight, or in the afternoon.
        #expect(!StandardRoom.stops(SuggestionHours(from: Self.time(6), to: Self.time(17)), before: nil))
        #expect(!StandardRoom.stops(SuggestionHours(from: Self.time(6), to: Self.time(0, 30)), before: nil))
    }

    /// It keeps the row for dusk away from main lights without accents, and their evening out of Match the Hours.
    @Test func onlyAnEarlyEndStopsEarly() throws {
        func isEarly(_ main: [Condition], _ accents: [Condition]) throws -> Bool {
            let items = try #require(split(main, accents).read()?.items)
            return StandardRoom.stopsEarly(try #require(items.first { $0.kind == .darkLights }), items)
        }
        #expect(try !isEarly([Self.used, Self.below], []) && !isEarly([Self.day, Self.below], [Self.day]) && !isEarly([Self.below], []))
        // One made before, for a TV that wasn't in Apple Home.
        #expect(try isEarly([Self.early, Self.below], []) && isEarly([Self.early, Self.below], [Self.day]))
        #expect(try !isEarly([Self.early, Self.below, Self.tvOff], []) && !isEarly([Self.early, .dark(true)], [Self.day]))
    }

    @Test func firstAndLastOccupied() throws {
        #expect(try split([Self.day, Self.below], []).ends()?.hours == SuggestionHours([Self.day]))
        #expect(try split([Self.early, Self.below], []).ends()?.last.time == Self.time(22, 45))
    }

    @Test func itsLineSaysWhenItEnds() throws {
        func line(_ main: [Condition], _ accents: [Condition]) throws -> [String] {
            let den = try split(main, accents), room = try #require(den.home.room)
            let automation = try #require(room.automations.first { $0.id == Sample.occupied })
            return plain(AutomationBullets.all(try #require(automation.draft), said: .start, AutomationVocabulary(room: room)))
        }
        for own in [Self.used, Self.early, Self.day] {
            let hours = plain([SuggestionText.hours(SuggestionHours([own]))])
            #expect(try line([own, Self.below], [Self.day]) == hours + ["Only below 20 lux", "Fan Light at 100%"])
        }
    }

    /// A TV that Apple Home gets later: only the condition goes in, so a night visit still gets only the accents.
    @Test(arguments: [([used, below], []), ([.between(time(6), time(17)), below], []), ([day, below], [day])] as [([Condition], [Condition])]) func aTVLaterLeavesTheHours(_ main: [Condition], _ accents: [Condition]) async throws {
        #expect(try !split(main, accents).has(.goByTV) && !split(main, accents, .onTheMac).has(.goByTV))
        let den = try split(main, accents, .inHome), before = den.readings, plan = try den.plan(.goByTV)
        #expect(plan.isReady && plan.changes.map(\.id) == [Sample.occupied])
        await den.make(plan)
        #expect(conditions(den, .darkLights) == main + [Self.tvOff] && conditions(den, .secondaryLights) == accents && !den.has(.goByTV))
        await den.undo()
        #expect(den.readings == before && den.has(.goByTV))
        den.standard.dismiss(try den.plan(.goByTV))
        #expect(!den.has(.goByTV) && den.read()?.dismissedRows().contains { $0.row == .goByTV } == true)
    }

    // MARK: The sample (O7)

    /// `splitNoTV` has the sample's Apple TV, which `splitAnyHour` takes out of the feed.
    @Test func theSampleRunsAtAnyHour() {
        #expect(Sample.State(rawValue: "splitAnyHour")?.isSplit == true && Sample.anyHourDrafts[0].conditions == [.dark(true)])
        #expect(MediaBridgeRooms.televisions(SampleHomeStore.mediaFeed).values.contains(Sample.roomName))
    }
}
