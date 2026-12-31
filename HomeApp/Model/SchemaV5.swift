import Foundation
import SwiftData

// The fifth schema (10 - Arrange Rooms, 2026-12-10). Adds each area's chosen room order as its own
// model, so v4 stores move over with a lightweight stage. Plain values with defaults, so it can
// sync once iCloud sync is decided. Once shipped, frozen: never edit these models; add SchemaV6
// and a stage in `HomeMigrationPlan` instead.

nonisolated enum SchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static var models: [any PersistentModel.Type] {
        SchemaV4.models + [RoomPosition.self]
    }

    /// Where a room sits in its area's order, as set with Arrange Rooms. One per room and area,
    /// since HomeKit lets a room belong to several zones. Rooms without one follow Home's order
    /// after the arranged ones.
    @Model
    final class RoomPosition {
        #Unique<RoomPosition>([\.areaID, \.roomID])

        /// The HomeKit room's UUID.
        var roomID: String = ""
        /// The HomeKit zone's UUID, or "" for the rooms in no zone (Other Rooms).
        var areaID: String = ""
        /// The room's place in its area, from 0.
        var position: Int = 0

        init(roomID: String, areaID: String, position: Int) {
            self.roomID = roomID
            self.areaID = areaID
            self.position = position
        }
    }
}

typealias RoomPosition = SchemaV5.RoomPosition
