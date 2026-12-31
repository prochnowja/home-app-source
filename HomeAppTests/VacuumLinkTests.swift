import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// 26b: an area's name (B1), and linking it to a room (B2).
@MainActor
struct VacuumLinkTests {
    private typealias Area = RoomFixture.Vacuum.Area
    private typealias Setup = VacuumLinks.Setup

    private let reported: [UInt32] = [1, 2, 3]

    private func linking(_ area: UInt32, to room: String?, in setups: [Setup]) -> [Setup] {
        VacuumLinks.linking(area, of: "v", to: room, reported: reported, in: setups)
    }

    // MARK: B1

    @Test func theMapIsNamedOnlyToTellTwoAreasApart() {
        let areas = [Area(id: 1, name: "Office", mapName: "Down"), Area(id: 2, name: "Hall", mapName: "Down"),
                     Area(id: 3, name: "Hall", mapName: "Up"), Area(id: 4, name: "Hall")]
        #expect(areas.map(areas.label) == ["Office", "Hall · Down", "Hall · Up", "Hall"])
        let vacuum = RoomFixture.Vacuum(state: .docked, commands: [.start], areas: areas, selectedAreaIDs: [], canSelectAreas: true)
        #expect(VacuumLogic.rooms(vacuum, picked: [1]).map(\.name) == ["Whole Home", "Office", "Hall · Down", "Hall · Up", "Hall"])
        // A run in one of the two still says which.
        var run = vacuum
        (run.state, run.selectedAreaIDs) = (.running, [3])
        #expect(VacuumLogic.rooms(run, picked: []).map(\.name) == ["Hall · Up"])
    }

    // MARK: B2

    @Test func linkingAddsTheAreaToTheRoom() {
        #expect(linking(2, to: "a", in: []) == [Setup(roomID: "a", vacuumID: "v", areaIDs: [2])])
        // In the vacuum's order, without one it no longer reports.
        let setups = [Setup(roomID: "a", vacuumID: "v", areaIDs: [3, 99])]
        #expect(linking(1, to: "a", in: setups) == [Setup(roomID: "a", vacuumID: "v", areaIDs: [1, 3])])
        #expect(linking(99, to: "a", in: setups) == setups)
        // The same link again changes nothing.
        let same = [Setup(roomID: "a", vacuumID: "v", areaIDs: [1, 3])]
        #expect(linking(3, to: "a", in: same) == same)
    }

    @Test func anAreaMovesBetweenRooms() {
        let setups = [Setup(roomID: "a", vacuumID: "v", areaIDs: [1, 2]), Setup(roomID: "b", vacuumID: "v", areaIDs: [3])]
        #expect(linking(2, to: "b", in: setups) == [Setup(roomID: "a", vacuumID: "v", areaIDs: [1]),
                                                    Setup(roomID: "b", vacuumID: "v", areaIDs: [2, 3])])
    }

    @Test func aRoomLeftWithoutAreasLosesItsSetup() {
        let setups = [Setup(roomID: "a", vacuumID: "v", areaIDs: [2]), Setup(roomID: "b", vacuumID: "v", areaIDs: [3])]
        #expect(linking(2, to: "b", in: setups) == [Setup(roomID: "b", vacuumID: "v", areaIDs: [2, 3])])
        #expect(linking(2, to: nil, in: setups) == [setups[1]])
        #expect(linking(1, to: nil, in: setups) == setups)
        // One it no longer reports doesn't keep the setup.
        #expect(linking(2, to: nil, in: [Setup(roomID: "a", vacuumID: "v", areaIDs: [2, 99])]) == [])
        #expect(linking(2, to: nil, in: [Setup(roomID: "a", vacuumID: "v", areaIDs: [1, 2, 99])]) == [Setup(roomID: "a", vacuumID: "v", areaIDs: [1])])
    }

    @Test func aRoomSetUpWithTheOtherVacuumChangesToThisOne() {
        // The other vacuum's areas have the same IDs, and aren't this one's.
        let setups = [Setup(roomID: "a", vacuumID: "other", areaIDs: [1, 2]), Setup(roomID: "b", vacuumID: "other", areaIDs: [2])]
        #expect(linking(2, to: "a", in: setups) == [Setup(roomID: "a", vacuumID: "v", areaIDs: [2]), setups[1]])
        #expect(linking(2, to: nil, in: setups) == setups)
    }

    @Test func theMenuListsTheHomesRoomsWithTheSameNameFirst() {
        var home = VacuumHome()
        home.rooms = [.init(id: "a", name: "Kitchen"), .init(id: "b", name: "Office"), .init(id: "c", name: "hall"), .init(id: "d", name: "Den")]
        home.vacuums = ["v": "Upstairs", "other": "Downstairs"]
        let setups = [Setup(roomID: "a", vacuumID: "other", areaIDs: [3]), Setup(roomID: "b", vacuumID: "v", areaIDs: [3]),
                      Setup(roomID: "d", vacuumID: "gone", areaIDs: [3])]
        let choices = VacuumLinks.choices(for: Area(id: 3, name: "Hall"), of: "v", in: home, setups: setups)
        #expect(choices.map(\.name) == ["hall", "Kitchen", "Office", "Den"])
        #expect(choices.map(\.linked) == [false, false, true, false])
        #expect(choices.map(\.note) == [nil, "Uses Downstairs", nil, "Uses Another Vacuum"])
    }

    @Test func theHomeLeavesOutUnassignedDevicesButKeepsTheirVacuum() throws {
        let rooms = SampleHomeStore.otherRooms()
        let office = try #require(rooms.first { $0.fixtures.contains { $0.id == SampleHomeStore.sampleMappedVacuumID } })
        let home = VacuumHome(rooms: rooms.filter { $0.id != office.id }, unassigned: office)
        #expect(!home.rooms.contains { $0.id == office.id })
        #expect(home.vacuums[SampleHomeStore.sampleMappedVacuumID] == "Office Vacuum")
    }

    @Test func onlyWhatChangedIsSaved() throws {
        let container = try ModelContainer(for: RoomCleaningMapping.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = container.mainContext
        for setup in [Setup(roomID: "a", vacuumID: "v", areaIDs: [2]), Setup(roomID: "b", vacuumID: "other", areaIDs: [1])] {
            context.insert(RoomCleaningMapping(roomID: setup.roomID, vacuumID: setup.vacuumID, areaIDs: setup.areaIDs))
        }
        try context.save()
        func saved() throws -> [RoomCleaningMapping] {
            try context.fetch(FetchDescriptor<RoomCleaningMapping>(sortBy: [SortDescriptor(\.roomID)]))
        }
        let before = try saved()
        try RoomCleaningMapping.save(linking(2, to: "b", in: before.map(\.setup)), over: before, in: context)
        #expect(try saved().map(\.setup) == [Setup(roomID: "b", vacuumID: "v", areaIDs: [2])])
        #expect(try saved().first === before[1])
        try RoomCleaningMapping.save(linking(3, to: "c", in: try saved().map(\.setup)), over: try saved(), in: context)
        #expect(try saved().map(\.setup) == [Setup(roomID: "b", vacuumID: "v", areaIDs: [2]), Setup(roomID: "c", vacuumID: "v", areaIDs: [3])])
        #expect(!context.hasChanges)
    }
}
