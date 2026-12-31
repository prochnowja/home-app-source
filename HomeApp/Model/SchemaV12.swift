import Foundation
import SwiftData

// The twelfth schema (F53 - Show a Lock in More Than One Room, 2026-12-29). Adds one of a room's display
// choices to `RoomLights`: the devices of other rooms it shows too. It's by room, like what a room hides,
// so it lives with that. Only locks are offered it now, but the field holds any device's service. It has a
// default, so v11 stores move over with a lightweight stage; v11 and v10 stay frozen. The other models are
// as they were. Once shipped, frozen: never edit these models; add SchemaV13 and a stage in
// `HomeMigrationPlan` instead.

nonisolated enum SchemaV12: VersionedSchema {
    static let versionIdentifier = Schema.Version(12, 0, 0)

    static var models: [any PersistentModel.Type] {
        [RoomLights.self, SavedLight.self, SchemaV4.RoomCleaningMapping.self, SchemaV5.RoomPosition.self,
         SchemaV6.RoomPlacement.self, SchemaV6.AreaPosition.self, SchemaV7.AutomationSummary.self,
         SchemaV11.UsageRecord.self, SchemaV11.UsageProgress.self]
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

        /// Each contact sensor's Show As (35), as "<service UUID> <door|freezer|window>"; a sensor
        /// with no entry shows as a Sensor. (v10)
        var contactKinds: [String] = []
        /// Each contact sensor's Alert When Open (35), as "<service UUID> <minutes>", 0 for Off; a
        /// sensor with no entry uses its kind's default (a freezer's 5 minutes, else Off). (v10)
        var openAlerts: [String] = []
        /// Each door combined with its lock (35), as "<contact service UUID> <lock service UUID>"
        /// (Combine With Lock…): one squircle for both where the sensor is, and the lock's own
        /// squircle hidden, in whichever room it's in. Only ever what someone picked. (v10)
        var doorLocks: [String] = []

        /// Service UUIDs of other rooms' devices that this room shows too (Also Show In). The device stays its
        /// own room's, and its automations with it; one that's moved into this room is only that room's. (v12)
        var sharedDevices: [String] = []

        init(roomID: String) {
            self.roomID = roomID
        }
    }

    /// One channel's saved state, as in v3 and v8 to v10.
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
