import Foundation
import Testing
@testable import HomeApp

/// F3h - Light Level in Bedrooms (Y1 to Y5), against a made-up home only.
@MainActor
struct BedroomLightLevelTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let day = AutomationDraft.Condition.between(time(6, 30), time(20)), gap = AutomationDraft.Condition.outside(time(12, 30), time(15))
    private static let open = AutomationDraft.Condition.contact(sensorID: Sample.door, open: true)
    private static func below(_ lux: Double, orEqual: Bool = false) -> AutomationDraft.Condition { .reading(sensorID: Sample.lux, above: false, value: lux, orEqual: orEqual) }

    /// Its lights wait for sunset, with a break and the door.
    private static func den(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        BedroomBreaksTests.split(door: true) { drafts in
            Sample.waitForSunset(&drafts)
            edit(&drafts) { $0.conditions.append(gap) }
            change(&drafts)
        }
    }

    private static func edit(_ drafts: inout [AutomationDraft], _ id: String = Sample.lights, _ change: (inout AutomationDraft) -> Void) {
        for index in drafts.indices where drafts[index].triggerID == id { change(&drafts[index]) }
    }

    private func lights(_ den: Den) throws -> AutomationDraft { try #require(den.home[Sample.lights]?.draft) }

    // MARK: Adding it (Y1 to Y3)

    @Test func onlySunsetGivesWay() async throws {
        let den = Self.den(), before = den.readings, old = try lights(den), plan = try den.plan(.lightLevel)
        #expect(plan.title == "Turn On Lights When Dark" && plan.closed == "Below 20 lux instead of after sunset")
        #expect(plan.new == nil && plan.isReady && plan.changes.map(\.id) == [Sample.lights] && plan.lux == 20)
        #expect(plan.say.last?.contains("in the day too when the room is dark, not only after sunset") == true)
        #expect(!den.has(.darkLights))
        await den.add(plan)
        #expect(den.result?.state == .done)
        let new = try lights(den)
        #expect(new.conditions.count == 4 && [Self.day, Self.gap, Self.open, Self.below(20)].allSatisfy(new.conditions.contains))
        #expect(new.name == old.name && new.steps == old.steps && new.start == old.start)
        #expect(den.readings.filter { $0.key != Sample.lights } == before.filter { $0.key != Sample.lights })
        #expect(!den.has(.lightLevel) && !den.has(.darkLights))
        await den.undo()
        #expect(den.readings == before && den.has(.lightLevel))
    }

    @Test func goesByTheLevelInUse() throws {
        #expect(try Self.den().plan(.lightLevel, StandardTweak(lux: 35)).changes.first?.draft.conditions.contains(Self.below(35)) == true)
        let den = Self.den { drafts in Self.edit(&drafts, Sample.occupied) { $0.conditions.append(Self.below(12, orEqual: true)) } }
        #expect(try den.plan(.lightLevel).changes.first?.draft.conditions.contains(Self.below(12, orEqual: true)) == true)
    }

    @Test func oneWithALevelOnlyLosesSunset() throws {
        let den = Self.den { drafts in Self.edit(&drafts) { $0.conditions.append(Self.below(8)) } }
        let plan = try den.plan(.lightLevel), new = try #require(plan.changes.first?.draft.conditions)
        #expect(new.count == 4 && [Self.day, Self.gap, Self.open, Self.below(8)].allSatisfy(new.contains))
        // Its level isn't this row's to change.
        #expect(plan.lux == nil && plan.isReady && plan.closed == "Below 8 lux instead of after sunset")
    }

    @Test func otherConditionsAndDevicesStay() throws {
        let den = Self.den { drafts in
            Self.edit(&drafts) {
                $0.conditions += [.anyoneHome(true), .days([2, 3])]
                $0.steps.append(.init(channelID: Sample.fan, on: true, level: 25))
            }
        }
        let old = try lights(den), plan = try den.plan(.lightLevel), new = try #require(plan.changes.first?.draft)
        #expect(new.conditions == old.conditions.map { $0 == .dark(true) ? Self.below(20) : $0 } && new.steps == old.steps)
        #expect(plan.notes.contains { $0.contains("goes by the light level too") })
        #expect(plan.closed == "Below 20 lux instead of after sunset, for everything Turn On Lights does")
    }

    // MARK: Where it's offered (Y1, Y4)

    @Test func neverWhereItIsntCertain() {
        #expect(!BedroomBreaksTests.split(door: true).has(.lightLevel))
        // Without a light sensor sunset is all there is.
        let dim = Self.den()
        dim.home.room?.sensors.removeAll { $0.kind == .lightLevel }
        #expect(!dim.has(.lightLevel))
        #expect(!Self.den { drafts in Self.edit(&drafts) { $0.start = .time(Self.time(18)) } }.has(.lightLevel))
        #expect(!Self.den { drafts in Self.edit(&drafts) { $0.start = .power(channelID: Sample.fan, on: true) } }.has(.lightLevel))
        // Turning lights off isn't its business.
        #expect(!Self.den { drafts in Self.edit(&drafts) { draft in draft.steps = draft.steps.map { .init(channelID: $0.channelID, on: false) } } }.has(.lightLevel))
        // Only a bedroom has this row.
        #expect(!Den(tagged: false) { $0[0].conditions.append(.dark(true)) }.has(.lightLevel))
    }

    @Test func dismissedLockedAndPaused() throws {
        let den = Self.den(), plan = try den.plan(.lightLevel)
        den.standard.dismiss(plan)
        #expect(!den.has(.lightLevel) && !den.has(.darkLights))
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .lightLevel }))
        #expect(den.has(.lightLevel))
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(!den.has(.lightLevel))
        den.standard.setLocked(false, Sample.lights, in: den.roomID)
        // Stopped, then paused.
        den.home.edit(Sample.lights) { $0.isEnabled = false }
        #expect(!den.has(.lightLevel))
        den.pauses = [AutomationPauses(triggers: [Sample.lights: .distantFuture])]
        #expect(!den.has(.lightLevel))
    }

    @Test func aHomeMadeOneKeepsItsActionsWhereTheyAre() throws {
        let den = Self.den()
        den.home.edit(Sample.lights) { $0.hasHomeActions = true }
        #expect(try den.plan(.lightLevel).changes.map(\.id) == [Sample.lights])
    }

    // MARK: What the row says (Y5)

    @Test func saysEveryCondition() async throws {
        let den = Self.den()
        func shown() throws -> String? {
            let room = try #require(den.home.room), listed = try #require(room.automations.first { $0.id == Sample.lights })
            return StandardKind.shownHours(listed, in: room.name, known: [:], AutomationVocabulary(room: room))?.plain
        }
        // With its break, each stretch it runs (F3.18, V6).
        #expect(try shown() == "6:30 AM to 12:30 PM and 3 PM to 8 PM, after sunset, only if the Bedroom Door is open")
        await den.add(try den.plan(.lightLevel))
        #expect(try shown() == "6:30 AM to 12:30 PM and 3 PM to 8 PM, below 20 lux, only if the Bedroom Door is open")
        den.home.edit(Sample.lights) { $0.draft.conditions = [Self.below(12, orEqual: true), .anyoneHome(true)] }
        #expect(try shown() == "Any hour, at or below 12 lux, only if someone is home")
    }
}
