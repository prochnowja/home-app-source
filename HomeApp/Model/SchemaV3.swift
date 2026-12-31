import Foundation
import SwiftData

// The third schema (2b - Room view follow-ups, 2026-12-07). Adds the scenes marked "Use Vacuum
// Symbol", per room like the pins, so it syncs with them once iCloud sync is planned. The new
// field has a default, so v2 stores move over with a lightweight stage. Once shipped, frozen:
// never edit these models; add SchemaV4 and a stage in `HomeMigrationPlan` instead.

nonisolated enum SchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)

    static var models: [any PersistentModel.Type] {
        [RoomLights.self, SavedLight.self]
    }

    /// A room's lights as saved with "Save Current Lights as Room Lights", and the room's display choices.
    @Model
    final class RoomLights {
        #Unique<RoomLights>([\.roomID])

        /// The HomeKit room's UUID.
        var roomID: String = ""
        /// When the light state was last saved; nil when only exclusions are stored.
        var savedAt: Date?
        /// Accessory UUIDs of lights left out of the room's lights (still listed).
        var excludedLightIDs: [String] = []
        /// Accessory UUIDs of lights not counted by default (an outlet) that were added.
        var includedLightIDs: [String] = []
        @Relationship(deleteRule: .cascade, inverse: \SavedLight.room)
        var lights: [SavedLight] = []

        /// Service UUIDs hidden from the room (or an accessory's UUID, for one with no services
        /// to control): no row, and counted nowhere. (v2)
        var hiddenChannelIDs: [String] = []
        /// Service UUIDs of switch or outlet channels shown as fans on the Air card. (v2)
        var fanChannelIDs: [String] = []
        /// Action set UUIDs of home scenes pinned to this room's scenes row. (v2)
        var pinnedSceneIDs: [String] = []
        /// Trigger UUIDs this app turned off with Pause Automations, to turn back on. (v2)
        var pausedTriggerIDs: [String] = []
        /// When the pause ends; nil when the room isn't paused. (v2)
        var pausedUntil: Date?

        /// Action set UUIDs of pinned scenes marked "Use Vacuum Symbol" (HomeKit has no robot
        /// vacuum category to tell). Always a subset of `pinnedSceneIDs`. (v3)
        var vacuumSceneIDs: [String] = []

        init(roomID: String) {
            self.roomID = roomID
        }
    }

    /// One channel's saved state.
    @Model
    final class SavedLight {
        /// The HomeKit service's UUID.
        var channelID: String = ""
        var isOn: Bool = false
        /// 0–100, nil for a light that doesn't dim.
        var brightness: Int?
        var room: RoomLights?

        init(channelID: String, isOn: Bool, brightness: Int?) {
            self.channelID = channelID
            self.isOn = isOn
            self.brightness = brightness
        }
    }
}
