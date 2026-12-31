import Foundation
import SwiftData

// The ninth schema (34 - Automation Icons and Play, Pause, Stop, 2026-12-19). Adds
// `triggerPauses` to `RoomLights`: each automation paused on its own, with its own end, beside the
// room's Pause All (`pausedTriggerIDs` / `pausedUntil`, unchanged). A pause has to outlast the app
// being stopped, so it's stored with the room's other choices rather than in UserDefaults. The
// field has a default, so v8 stores move over with a lightweight stage; v8 stays frozen. Once
// shipped, frozen: never edit these models; add SchemaV10 and a stage in `HomeMigrationPlan` instead.

nonisolated enum SchemaV9: VersionedSchema {
    static let versionIdentifier = Schema.Version(9, 0, 0)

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

        /// Automations paused one at a time (34), each "<trigger UUID> <end as seconds since
        /// 1970>": off until then, when the app turns it back on. Beside the room's own pause
        /// (`pausedTriggerIDs`, `pausedUntil`), which Pause All still uses. (v9)
        var triggerPauses: [String] = []

        init(roomID: String) {
            self.roomID = roomID
        }
    }

    /// One channel's saved state, as in v3 and v8.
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
