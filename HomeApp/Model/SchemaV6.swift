import Foundation
import SwiftData

// The sixth schema (10b - Columns and Areas, 2026-12-10). Adds each room's chosen column and each
// area's chosen place as models of their own, so v5 stores move over with a lightweight stage and
// v5's `RoomPosition` stays as it was. Plain values with defaults, so they can sync once iCloud
// sync is decided. Once shipped, frozen: never edit these models; add SchemaV7 and a stage in
// `HomeMigrationPlan` instead.
//
// How a v5 order carries over: v5's `RoomPosition` rows stay and are read as an order with no
// column. Those rooms are placed as v5 placed them (`RoomColumns.arrange`: each fills the first
// empty column, then the shortest, in the saved order), so the page looks as it did. The first
// Done that changes the area writes `RoomPlacement` rows and removes its `RoomPosition` rows.

nonisolated enum SchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static var models: [any PersistentModel.Type] {
        SchemaV5.models + [RoomPlacement.self, AreaPosition.self]
    }

    /// Where a room sits in its area, as set with Arrange Rooms: its column (of three) and its
    /// place in that column. One per room and area, since HomeKit lets a room belong to several
    /// zones. Rooms without one are placed by `RoomColumns.arrange`.
    @Model
    final class RoomPlacement {
        #Unique<RoomPlacement>([\.areaID, \.roomID])

        /// The HomeKit room's UUID.
        var roomID: String = ""
        /// The HomeKit zone's UUID, or "" for the rooms in no zone (Other Rooms).
        var areaID: String = ""
        /// The room's column, from 0 (left) to 2.
        var column: Int = 0
        /// The room's place in its column, from 0 (top).
        var position: Int = 0

        init(roomID: String, areaID: String, column: Int, position: Int) {
            self.roomID = roomID
            self.areaID = areaID
            self.column = column
            self.position = position
        }
    }

    /// Where an area sits on the Rooms page, as set with Sort Areas. Areas without one follow
    /// Home's order after the sorted ones.
    @Model
    final class AreaPosition {
        #Unique<AreaPosition>([\.areaID])

        /// The HomeKit zone's UUID, or "" for Other Rooms.
        var areaID: String = ""
        /// The area's place on the page, from 0.
        var position: Int = 0

        init(areaID: String, position: Int) {
            self.areaID = areaID
            self.position = position
        }
    }
}

typealias RoomPlacement = SchemaV6.RoomPlacement
typealias AreaPosition = SchemaV6.AreaPosition
