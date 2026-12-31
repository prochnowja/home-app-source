import Foundation
import Testing
@testable import HomeApp

/// F3.35 - Lights for a Room with Only a Motion Sensor (P1 to P7), against a made-up home only.
@MainActor
struct MotionLightsTests {
    typealias Den = MotionRoomTests.Den
    typealias Sample = SampleMotionRoom

    private func plan(_ den: Den, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(den.read()?.plan(.darkLights, tweak), "\(den.rows)") }

    @Test func whatItMakes() async throws {
        let den = Den(.start)
        let plan = try plan(den), draft = try #require(plan.new)
        #expect(plan.changes.isEmpty && draft.start == .presence(sensorID: Sample.sensor, detected: true))
        #expect(draft.conditions == [.reading(sensorID: Sample.lux, above: false, value: 20)] && draft.turnOffAfterMinutes == 10)
        #expect(draft.name == "Den - When Motion and Dark" && draft.sceneName == "Den Motion Lights")
        let read = try #require(den.read())
        #expect(draft.steps.map(\.channelID) == [Sample.reading, Sample.table, Sample.fairy])
        #expect(draft.steps.map(\.level) == read.lights.map { $0.id == Sample.fairy ? nil : read.templateLevel(for: $0) })
        #expect(den.home.saves.isEmpty)

        await den.make(plan)
        let made = try #require(den.read()?.items.first { $0.kind == .darkLights })
        #expect(made.draft.turnOffAfterMinutes == 10 && made.draft.conditions == draft.conditions)
        #expect(den.parts.contains(.someoneHere) && !den.rows.contains(.darkLights) && !den.rows.contains(.matchTemplate))
        await den.undo()
        #expect(den.home.automations.isEmpty && den.rows.contains(.darkLights))
    }

    @Test func deletingItBringsItBack() {
        #expect(!Den(.found).rows.contains(.darkLights))
        #expect(Den(.found, room: { _ in }) { $0.removeAll { $0.triggerID == Sample.lights } }.rows.contains(.darkLights))
    }

    @Test func whatCanBePicked() async throws {
        let den = Den(.start)
        var tweak = StandardTweak()
        (tweak.lux, tweak.turnOffAfter, tweak.lights, tweak.levels) = (35, 30, [Sample.fairy: false], [Sample.table: 25])
        let plan = try plan(den, tweak), draft = try #require(plan.new)
        #expect(draft.turnOffAfterMinutes == 30 && draft.steps.map(\.channelID) == [Sample.reading, Sample.table] && draft.steps[1].level == 25)
        #expect(draft.conditions.contains(.reading(sensorID: Sample.lux, above: false, value: 35)) && draft.conditions.count == 1)
        await den.make(plan)
        #expect(!den.rows.contains(.matchTemplate), "picked on purpose")
    }

    @Test func dismissedAndReset() throws {
        let den = Den(.start)
        den.standard.dismiss(try plan(den))
        #expect(!den.rows.contains(.darkLights))
        den.standard.reset(den.roomID)
        #expect(den.rows.contains(.darkLights))
    }

    @Test func oneThatsSwitchedOffIsAChoice() {
        let den = Den(.found)
        var all = den.home.automations
        for index in all.indices where all[index].id == Sample.lights { all[index].isEnabled = false }
        den.home.set(all)
        #expect(!den.rows.contains(.darkLights))
    }

    @Test func notInOtherRooms() {
        func addTV(_ room: inout RoomSnapshot) { room.televisions = [RoomTelevision(id: "den-tv", name: "Example TV", reachable: true)] }
        #expect(!Den(.start, room: addTV).rows.contains(.darkLights))
        let silent = Den(.start)
        silent.use { $0.silentDays = 5 }
        #expect(!silent.rows.contains(.darkLights))
    }

    @Test func withoutALightSensorItAsksForSunset() throws {
        let den = Den(.start, room: { $0.sensors.removeAll { $0.kind == .lightLevel } })
        #expect(try !plan(den).isReady)
        var tweak = StandardTweak()
        tweak.isAfterSunset = true
        #expect(try plan(den, tweak).isReady && plan(den, tweak).new?.conditions == [.dark(true)])
    }

    /// What's most likely a lamp is an accent, and one that only turns on and off has no level.
    @Test func eachKindOfLight() throws {
        let kinds: [LightHardware] = [.plug, .lampDimmer, .socketBulb]
        for kind in kinds {
            let den = Den(.start, room: { $0.lights[1].channels[0].hardware = kind }), steps = try #require(plan(den).new).steps
            #expect(steps.first { $0.channelID == Sample.reading }?.level == 70 && steps.first { $0.channelID == Sample.table }?.level == 50, "\(kind)")
            #expect(steps.first { $0.channelID == Sample.fairy }.map { $0.on == true && $0.level == nil } == true)
        }
        // Another device's own isn't one of the room's.
        #expect(try !plan(Den(.start, room: { $0.lights[1].channels[0].hardware = .anothersOwn })).lights.contains { $0.id == Sample.table })
        let den = Den(.start)
        den.standard.change(den.roomID) { ($0.lightRoles[Sample.fairy], $0.lightRoles[Sample.table]) = (.nightLight, .leftOut) }
        #expect(try plan(den).lights.map(\.id) == [Sample.reading])
    }

    /// The room's others stay as they are, and Undo takes away only the new one.
    @Test func besideOthers() async throws {
        let den = Den(.stops, room: { _ in }) { $0.removeAll { $0.triggerID == Sample.lights } }, before = den.home.automations
        #expect(before.count == 2)
        await den.make(try plan(den))
        #expect(den.standard.results[den.roomID]?.last?.state == .done)
        #expect(before.allSatisfy(den.home.automations.contains) && den.home.automations.count == 3)
        let read = try #require(den.read()), made = try #require(read.items.first { $0.kind == .darkLights })
        #expect(read.timelineName(made) == "Lights" && den.ids(.someoneHere) == [made.id])
        await den.undo()
        #expect(den.home.automations == before)
    }

    /// Without its Turn Off After the lights would stay on, so it isn't kept.
    @Test func withoutItsTurnOffAfterItIsTakenBack() async throws {
        let den = Den(.start)
        den.home.atTheEnd = { home in for id in home.automations.map(\.id) { home.edit(id) { $0.draft.turnOffAfterMinutes = nil } } }
        await den.make(try plan(den))
        #expect(den.standard.results[den.roomID]?.last?.state != .done && den.home.automations.isEmpty)
    }

    /// One made in the Home app gets the same names as it moves to a scene.
    @Test func aMovedOneNeverSaysOccupied() throws {
        let den = Den(.match)
        den.home.homeMade = [Sample.lights]
        let move = try #require(den.read()?.rows().first { if case .convert = $0.row { true } else { false } }), draft = try #require(move.changes.first?.draft)
        #expect(draft.name == "Den - When Motion and Dark" && draft.sceneName == "Den Motion Lights")
    }
}
