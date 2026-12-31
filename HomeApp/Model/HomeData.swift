import Foundation
import SwiftData

// The store, its migration plan and the current models. Kept apart from the schema files so a new
// schema version never needs a frozen one's file edited.

nonisolated enum HomeMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self, SchemaV8.self, SchemaV9.self, SchemaV10.self, SchemaV11.self, SchemaV12.self] }
    static var stages: [MigrationStage] { [v1ToV2, v2ToV3, v3ToV4, v4ToV5, v5ToV6, v6ToV7, v7ToV8, v8ToV9, v9ToV10, v10ToV11, v11ToV12] }

    /// v2 only adds fields with defaults.
    static let v1ToV2 = MigrationStage.lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self)
    /// v3 only adds `vacuumSceneIDs`, with a default.
    static let v2ToV3 = MigrationStage.lightweight(fromVersion: SchemaV2.self, toVersion: SchemaV3.self)
    /// v4 adds a separate room cleaning mapping model.
    static let v3ToV4 = MigrationStage.lightweight(fromVersion: SchemaV3.self, toVersion: SchemaV4.self)
    /// v5 adds a separate room position model (10 - Arrange Rooms).
    static let v4ToV5 = MigrationStage.lightweight(fromVersion: SchemaV4.self, toVersion: SchemaV5.self)
    /// v6 adds separate room placement and area position models (10b - Columns and Areas).
    static let v5ToV6 = MigrationStage.lightweight(fromVersion: SchemaV5.self, toVersion: SchemaV6.self)
    /// v7 adds a separate automation summary model (12 - Room Automations and Builder).
    static let v6ToV7 = MigrationStage.lightweight(fromVersion: SchemaV6.self, toVersion: SchemaV7.self)
    /// v8 adds `relayPairs` and `switchChannelIDs` to the room's choices, with defaults (31).
    static let v7ToV8 = MigrationStage.lightweight(fromVersion: SchemaV7.self, toVersion: SchemaV8.self)
    /// v9 adds `triggerPauses`, each automation's own pause, with a default (34).
    static let v8ToV9 = MigrationStage.lightweight(fromVersion: SchemaV8.self, toVersion: SchemaV9.self)
    /// v10 adds `contactKinds`, `openAlerts` and `doorLocks`, contact sensors' choices, with defaults (35).
    static let v9ToV10 = MigrationStage.lightweight(fromVersion: SchemaV9.self, toVersion: SchemaV10.self)
    /// v11 adds two separate models for device usage (P3, Round 2).
    static let v10ToV11 = MigrationStage.lightweight(fromVersion: SchemaV10.self, toVersion: SchemaV11.self)
    /// v12 adds `sharedDevices`, other rooms' devices that a room shows too, with a default (F53).
    static let v11ToV12 = MigrationStage.lightweight(fromVersion: SchemaV11.self, toVersion: SchemaV12.self)
}

typealias RoomLights = SchemaV12.RoomLights
typealias SavedLight = SchemaV12.SavedLight
typealias UsageRecord = SchemaV11.UsageRecord
typealias UsageProgress = SchemaV11.UsageProgress

enum HomeData {
    /// The app's store: on this device only (`cloudKitDatabase: .none`). Usage alone syncs, through
    /// `UsageSync`'s own engine; the other choices will when that's planned.
    /// In memory for the sample home, so previews never touch real saved state.
    static func container(inMemory: Bool) -> ModelContainer {
        #if targetEnvironment(macCatalyst)
        // Without a sandbox, the default place on a Mac is shared by every app (P3).
        if !inMemory {
            let folder = URL.applicationSupportDirectory.appending(path: "Home App", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            return container(url: folder.appending(path: "HomeApp.store"))
        }
        #endif
        let schema = Schema(versionedSchema: SchemaV12.self)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        return open(schema, configuration)
    }

    /// A store at a given file, for the migration tests.
    static func container(url: URL) -> ModelContainer {
        let schema = Schema(versionedSchema: SchemaV12.self)
        let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return open(schema, configuration)
    }

    private static func open(_ schema: Schema, _ configuration: ModelConfiguration) -> ModelContainer {
        do {
            return try ModelContainer(for: schema, migrationPlan: HomeMigrationPlan.self, configurations: configuration)
        } catch {
            fatalError("Couldn't open the store: \(error)")
        }
    }
}
