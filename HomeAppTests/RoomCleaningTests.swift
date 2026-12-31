import Foundation
import Matter
import Testing
@testable import HomeApp

struct RoomCleaningTests {
    @Test func cleaningRequiresAreasAdvertisedByTheSelectedVacuum() async throws {
        let room = try #require(SampleHomeStore.otherRooms().first { room in
            room.fixtures.contains { $0.id == SampleHomeStore.sampleMappedVacuumID }
        })
        let store = SampleHomeStore(room: room)
        let vacuum = SampleHomeStore.sampleMappedVacuumID
        #expect(await store.cleanVacuumAreas([], with: vacuum) == .unavailable)
        #expect(await store.cleanVacuumAreas([1, 1], with: vacuum) == .unavailable)
        #expect(await store.cleanVacuumAreas([1, 99], with: vacuum) == .unavailable)
        #expect(await store.cleanVacuumAreas([1], with: "different vacuum") == .unavailable)
        #expect(await store.vacuumStatus(vacuum)?.state == .docked)
        #expect(await store.cleanVacuumAreas([1, 3], with: vacuum) == .started)
        #expect(await store.vacuumStatus(vacuum)?.selectedAreaIDs == [1, 3])
        #expect(await store.vacuumStatus(vacuum)?.state == .running)
        #expect(await store.cleanVacuumAreas([2], with: vacuum) == .unavailable)
        #expect(await store.vacuumStatus(vacuum)?.selectedAreaIDs == [1, 3])
    }

    @Test func matterAreaReportDecodesNamesMapsAndExactIDs() {
        let location = field(0, "Reading Room")
        let info = field(0, [location])
        let area = entry([field(0, NSNumber(value: UInt32.max)), field(1, 7), field(2, [info])])
        let map = entry([field(0, 7), field(1, "Upstairs")])
        let supported = MatterVacuums.serviceAreas([area], maps: [map])
        #expect(supported == [.init(id: .max, name: "Reading Room", mapName: "Upstairs")])
        #expect(MatterVacuums.serviceAreas([area, area], maps: [map]) == nil)
        #expect(MatterVacuums.serviceAreas(nil, maps: [map]) == nil)
    }

    private func entry(_ value: Any) -> [String: Any] {
        [MTRDataKey: [MTRValueKey: value]]
    }

    private func field(_ tag: Int, _ value: Any) -> [String: Any] {
        [MTRContextTagKey: NSNumber(value: tag), MTRDataKey: [MTRValueKey: value]]
    }
}
