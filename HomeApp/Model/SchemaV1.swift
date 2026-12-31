import Foundation
import SwiftData

// The first schema (1 - The Bedroom, 2026-12-06): each room's saved light state and which
// lights count as its room lights. Local only for now. Once shipped, frozen: never edit these
// models; add SchemaV2 and a stage in `HomeMigrationPlan` instead.

nonisolated enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [RoomLights.self, SavedLight.self]
    }

    /// A room's lights as saved with "Save Current Lights as Room Lights".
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
