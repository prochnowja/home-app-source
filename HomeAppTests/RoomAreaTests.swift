import Testing
@testable import HomeApp

struct RoomAreaTests {
    @Test func sectionsHonorOverlappingMembershipAndKeepUnassignedRooms() {
        let library = room("library", name: "Library")
        let studio = room("studio", name: "Studio")
        let entry = room("entry", name: "Entry")
        let areas = [
            RoomArea(id: "up", name: "Upstairs", roomIDs: [library.id]),
            RoomArea(id: "down", name: "Downstairs", roomIDs: [library.id, studio.id]),
            RoomArea(id: "empty", name: "Empty", roomIDs: ["removed-room"])
        ]

        let sections = RoomArea.sections(rooms: [entry, library, studio], areas: areas)
        #expect(sections.map(\.id) == ["down", "up", nil])
        #expect(sections.map(\.rooms) == [[library, studio], [library], [entry]])
    }

    private func room(_ id: String, name: String) -> RoomSnapshot {
        RoomSnapshot(id: id, name: name, sensors: [], scenes: [], lights: [], air: [], media: [])
    }
}
