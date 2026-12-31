import Foundation
import SwiftData

// The eighth schema (31 - Combine a Wall Switch With Its Relay, 2026-12-18). Adds two of the
// room's display choices to `RoomLights`, beside Hide and Show as Fan: each wall switch's relay,
// and the channels shown as switches. They're the same kind of choice as those, so they live (and
// will sync) with them rather than in UserDefaults. Both fields have defaults, so v7 stores move
// over with a lightweight stage; v7 (and the v3 models it carries) stay frozen. Once shipped,
// frozen: never edit these models; add SchemaV9 and a stage in `HomeMigrationPlan` instead.

nonisolated enum SchemaV8: VersionedSchema {
    static let versionIdentifier = Schema.Version(8, 0, 0)

    static var models: [any PersistentModel.Type] {
        [RoomLights.self, SavedLight.self, SchemaV4.RoomCleaningMapping.self, SchemaV5.RoomPosition.self,
         SchemaV6.RoomPlacement.self, SchemaV6.AreaPosition.self, SchemaV7.AutomationSummary.self]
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
        /// Service UUIDs of on/off channels shown as fans on the Air card. (v2)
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

        /// Each wall switch's relay, as "<switch service UUID> <relay service UUID>" (Add Relay…):
        /// the relay leaves every row and lives in the switch's popover. Only ever what someone
        /// picked, never guessed. (v8)
        var relayPairs: [String] = []
        /// Service UUIDs of on/off channels shown as switches with the outlets (Show As Switch):
        /// out of the room's lights and All Off. Fan stays in `fanChannelIDs`; Light is neither. (v8)
        var switchChannelIDs: [String] = []

        init(roomID: String) {
            self.roomID = roomID
        }
    }

    /// One channel's saved state, as in v3.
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
