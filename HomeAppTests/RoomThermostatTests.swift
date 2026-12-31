import Testing
@testable import HomeApp

struct RoomThermostatTests {
    @Test func sharedScaleStopsEachHandleOnItsOwnStepBeforeTheOtherTarget() {
        var thermostat = RoomThermostat(id: "thermostat", name: "Thermostat", reachable: true, mode: .auto, targets: [
            .heating: .init(celsius: 18, bounds: 10...28, step: 1),
            .cooling: .init(celsius: 22.5, bounds: 16.5...32.5, step: 1),
        ])

        #expect(thermostat.sliderBounds == 10...32.5)
        #expect(thermostat.draggedValue(for: .heating, requested: 30) == 22)
        #expect(thermostat.draggedValue(for: .cooling, requested: 15) == 18.5)
        #expect(thermostat.draggedValue(for: .heating, requested: 5) == 10)
        thermostat.targets[.cooling]?.celsius = 22
        #expect(thermostat.draggedValue(for: .heating, requested: 30) == 21)
        thermostat.targets[.heating] = .init(celsius: 10.1, bounds: 10.1...30, step: 0.1)
        thermostat.targets[.cooling]?.celsius = 10.3
        #expect(!thermostat.permits(.heating, value: 10.3.nextDown))
        let target = thermostat.draggedValue(for: .heating, requested: 10.3)
        #expect(target.map { abs($0 - 10.2) < 1e-9 } == true)
    }

    @Test func controlsRespectPartialAndUnavailableThermostatCapabilities() {
        var thermostat = RoomThermostat(id: "thermostat", name: "Thermostat", reachable: true, mode: .auto, targets: [
            .heating: .init(celsius: 18, bounds: nil),
        ])

        #expect(thermostat.visibleTargets == [.heating])
        #expect(thermostat.sliderBounds == nil)
        #expect(thermostat.tileTarget.hasPrefix("Heat to "))
        thermostat.targets[.heating]?.writable = false
        #expect(thermostat.draggedValue(for: .heating, requested: 20) == nil)
        thermostat.targets[.heating]?.writable = true
        thermostat.mode = .off
        #expect(thermostat.visibleTargets.isEmpty)
        #expect(thermostat.tileTarget == "Off")
        thermostat.mode = .auto
        thermostat.reachable = false
        #expect(thermostat.tileTarget == "No Response")
        #expect(thermostat.draggedValue(for: .heating, requested: 20) == nil)
    }

    @Test func sampleUpdatesTheSelectedThermostatAndKeepsAutoTargetsOrdered() async throws {
        let room = try #require(SampleHomeStore.otherRooms().first)
        let thermostat = try #require(room.thermostats.first)
        let store = SampleHomeStore(room: room)

        #expect(await store.updateThermostat("another room", change: .mode(.off)) == false)
        #expect(await store.updateThermostat(thermostat.id, change: .target(.temperature, 23.4)))
        #expect(store.room?.thermostats.first?.targets[.temperature]?.celsius == 23.5)
        #expect(await store.updateThermostat(thermostat.id, change: .mode(.auto)))
        #expect(store.room?.thermostats.first?.visibleTargets == [.heating, .cooling])
        #expect(await store.updateThermostat(thermostat.id, change: .target(.heating, 25)) == false)
        #expect(await store.updateThermostat(thermostat.id, change: .target(.heating, 22)))
        #expect(store.room?.thermostats.first?.activity == .heat)
    }
}
