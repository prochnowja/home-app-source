import Testing
@testable import HomeApp

struct RoomFixtureTests {
    @Test func standaloneOutletMovesBetweenAccessoriesLightsAndAir() throws {
        var room = SampleHomeStore.bedroom()
        let id = "outlet-channel"
        room.lights = [
            Device(id: "outlet", name: "Outlet", kind: .outlet, reachable: true,
                   channels: [.init(id: id, name: "Outlet", isOn: false, canBeFan: true, lightByDefault: false)])
        ]
        room.fixtures = [.init(id: id, name: "Outlet", kind: .outlet, reachable: true, writable: true)]

        func visible(_ choices: RoomChoices = .init(), saved: SavedState = .init()) -> [RoomFixture] {
            let arranged = RoomArrangement.arrange(room, choices)
            return RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: saved)
        }

        #expect(visible().map(\.id) == [id])
        #expect(visible(saved: .init(includedLightIDs: ["outlet"])).isEmpty)
        #expect(visible(.init(fanChannelIDs: [id])).isEmpty)
        #expect(visible(.init(hiddenChannelIDs: [id])).isEmpty)
    }

    @Test func accessoryCommandsRespectStateAndRoom() async throws {
        let room = try #require(SampleHomeStore.otherRooms().first)
        let shade = try #require(room.fixtures.first)
        let store = SampleHomeStore(room: room)
        #expect(!(await store.updateFixture("another room", target: 50)))
        #expect(!(await store.updateFixture(shade.id, target: 101)))
        #expect(await store.updateFixture(shade.id, target: 50))
        #expect(store.room?.fixtures.first?.state == 50)

        let garage = RoomFixture(id: "door", name: "Door", kind: .garageDoor, reachable: true,
                                 state: 0, target: 0, writable: true, obstructed: true)
        #expect(!garage.permits(1))
        #expect(garage.permits(0))

        var stopped = garage
        stopped.state = 4
        #expect(!stopped.hasReachedOrIsMoving(to: 0))
        stopped.state = 2
        #expect(stopped.hasReachedOrIsMoving(to: 0))
    }

    @Test func vacuumCommandsUseTheSelectedVacuum() async throws {
        let rooms = [SampleHomeStore.bedroom()] + SampleHomeStore.otherRooms()
        let vacuums = rooms.flatMap(\.fixtures).filter { $0.kind == .vacuum }
        try #require(vacuums.count == 2)
        let store = SampleHomeStore(room: rooms[0])
        let first = vacuums[0].id
        let otherRoom = vacuums[1].id
        #expect(!(await store.sendVacuumCommand(.start, to: otherRoom)))
        #expect(!(await store.sendVacuumCommand(.pause, to: first)))
        #expect(await store.sendVacuumCommand(.start, to: first))
        #expect(await store.vacuumStatus(first)?.state == .running)
        #expect(await store.sendVacuumCommand(.pause, to: first))
        #expect(await store.vacuumStatus(first)?.commands == [.resume, .dock])
        #expect(await store.sendVacuumCommand(.dock, to: first))
        #expect(await store.vacuumStatus(first)?.state == .docked)
    }
}
