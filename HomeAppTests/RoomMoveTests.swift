import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// Move to Area: the HomeKit writes, undoing them when one fails, and the
/// saved spots a move clears.
@MainActor
struct RoomMoveTests {
    private typealias Step = RoomMove.Step

    // MARK: Destinations

    /// Other areas by name, never ones the room is already in, then No Area.
    @Test func destinationsAreOtherAreasThenNoArea() {
        let areas = [
            RoomArea(id: "up", name: "Upstairs", roomIDs: ["bed"]),
            RoomArea(id: "out", name: "Outdoors", roomIDs: []),
            RoomArea(id: "kids", name: "Kids' Rooms", roomIDs: ["bed"]),
            RoomArea(id: "down", name: "Downstairs", roomIDs: ["kitchen"])
        ]
        #expect(RoomMove.destinations(for: "bed", from: "up", areas: areas).map { $0?.id } == ["down", "out", nil])
        // A room in no area can go to any area, and No Area isn't offered.
        #expect(RoomMove.destinations(for: "hall", from: nil, areas: areas).map { $0?.id } == ["down", "kids", "out", "up"])
    }

    // MARK: Steps

    /// The new zone is added before the old one is removed; No Area is only one write.
    @Test func stepsAddTheNewAreaFirst() {
        #expect(RoomMove.steps(room: "bed", from: "up", to: "down")
                == [.add(room: "bed", zone: "down"), .remove(room: "bed", zone: "up")])
        #expect(RoomMove.steps(room: "bed", from: "up", to: nil) == [.remove(room: "bed", zone: "up")])
        #expect(RoomMove.steps(room: "bed", from: nil, to: "down") == [.add(room: "bed", zone: "down")])
        #expect(RoomMove.steps(room: "bed", from: "up", to: "up").isEmpty)
    }

    // MARK: Run

    @Test func everyStepConfirmedIsMoved() async {
        var made: [Step] = []
        let outcome = await RoomMove.run(RoomMove.steps(room: "bed", from: "up", to: "down")) { made.append($0); return true }
        #expect(outcome == .moved)
        #expect(made == [.add(room: "bed", zone: "down"), .remove(room: "bed", zone: "up")])
    }

    /// The first write fails: nothing else is tried, and the room stays where it was.
    @Test func firstWriteFailingChangesNothing() async {
        var made: [Step] = []
        let outcome = await RoomMove.run(RoomMove.steps(room: "bed", from: "up", to: "down")) { made.append($0); return false }
        #expect(outcome == .failed)
        #expect(made == [.add(room: "bed", zone: "down")])
    }

    /// Removing from the old area fails: the add is undone, so the room is back in only its old area.
    @Test func secondWriteFailingUndoesTheFirst() async {
        var made: [Step] = []
        let outcome = await RoomMove.run(RoomMove.steps(room: "bed", from: "up", to: "down")) { step in
            made.append(step)
            return step != .remove(room: "bed", zone: "up")
        }
        #expect(outcome == .failed)
        #expect(made == [.add(room: "bed", zone: "down"), .remove(room: "bed", zone: "up"),
                         .remove(room: "bed", zone: "down")])
    }

    /// Undoing fails too: reported as partly moved.
    @Test func undoFailingIsPartlyMoved() async {
        var count = 0
        let outcome = await RoomMove.run(RoomMove.steps(room: "bed", from: "up", to: "down")) { _ in
            count += 1
            return count == 1
        }
        #expect(outcome == .partlyMoved)
        #expect(count == 3)
    }

    // MARK: Saved spots

    /// A move clears the room's saved spots in the area it left and the one it joined (v5 orders
    /// and 10b columns), and nothing else: the old area's other rooms keep their columns, and the
    /// room's spot in a third area it's also in stays.
    @Test func moveClearsOnlyTheRoomsSpotsInBothAreas() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        context.insert(RoomPlacement(roomID: "bed", areaID: "up", column: 1, position: 0))
        context.insert(RoomPlacement(roomID: "study", areaID: "up", column: 0, position: 0))
        context.insert(RoomPlacement(roomID: "bed", areaID: "kids", column: 2, position: 0))
        context.insert(RoomPosition(roomID: "bed", areaID: "down", position: 4))
        context.insert(RoomPosition(roomID: "kitchen", areaID: "down", position: 0))
        try context.save()

        RoomOrderStore.roomMoved("bed", areas: ["up", "down"],
                                 positions: try context.fetch(FetchDescriptor<RoomPosition>()),
                                 placements: try context.fetch(FetchDescriptor<RoomPlacement>()), in: context)

        let placements = try context.fetch(FetchDescriptor<RoomPlacement>()).map { "\($0.areaID)/\($0.roomID)/\($0.column)" }
        let positions = try context.fetch(FetchDescriptor<RoomPosition>()).map { "\($0.areaID)/\($0.roomID)" }
        #expect(Set(placements) == ["up/study/0", "kids/bed/2"])
        #expect(positions == ["down/kitchen"])
    }

    /// The moved room, with no saved spot in its new area, joins it like a room never placed:
    /// the first empty column of an arranged area.
    @Test func movedRoomTakesTheFirstEmptyColumn() {
        let slots: [String: RoomColumns.Slot] = ["a": .init(column: 0, position: 0), "b": .init(column: 0, position: 1)]
        let columns = RoomColumns.arrange(["a", "b", "bed"], slots: slots, heights: [:], spacing: 12)
        #expect(columns == [["a", "b"], ["bed"], []])
    }
}
