import Foundation
import SwiftData

// The eleventh schema (P3 - Usage Recording, Round 2, 2026-12-23). Adds two models for device
// usage: what syncs between the Mac that records and the devices that show it, and where the
// import and the sync got to. They're in the store, rather than files of their own, so a pass over
// the log saves its spans and its place in one step and can't count a line twice. Usage is one
// compressed payload per record (`UsageBlock`, `UsageDay`, `UsageDirectory`, `UsageHeartbeat`),
// each with a version of its own, so changing what's in them needs no schema change. The other
// models are as they were. Only new models, so v10 stores move over with a lightweight stage; v10
// stays frozen. Once shipped, frozen: never edit these models; add SchemaV12 and a stage in
// `HomeMigrationPlan` instead.

nonisolated enum SchemaV11: VersionedSchema {
    static let versionIdentifier = Schema.Version(11, 0, 0)

    static var models: [any PersistentModel.Type] {
        [SchemaV10.RoomLights.self, SchemaV10.SavedLight.self, SchemaV4.RoomCleaningMapping.self, SchemaV5.RoomPosition.self,
         SchemaV6.RoomPlacement.self, SchemaV6.AreaPosition.self, SchemaV7.AutomationSummary.self,
         UsageRecord.self, UsageProgress.self]
    }

    /// One synced record. No room, device or person's name is in it, or in its name.
    @Model
    final class UsageRecord {
        #Unique<UsageRecord>([\.name])

        /// Also its name in iCloud: "block-<n>", "day-2027-01-05", "directory" or "heartbeat".
        var name: String = ""
        /// `UsagePayload`; empty once it's to be deleted from iCloud.
        var payload: Data = Data()
        /// Not in iCloud yet as it is here. Only on the Mac that records.
        var needsSending: Bool = false
        /// CloudKit's own fields from the last save or fetch.
        var systemFields: Data?

        init(name: String) { self.name = name }
    }

    /// Where the import of the log, or the sync, got to.
    @Model
    final class UsageProgress {
        #Unique<UsageProgress>([\.name])

        var name: String = ""
        var value: Data = Data()

        init(name: String) { self.name = name }
    }
}
