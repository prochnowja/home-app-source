import Foundation
import SwiftData

/// Adds a mapping alongside the existing room preferences.
nonisolated enum SchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static var models: [any PersistentModel.Type] {
        SchemaV3.models + [RoomCleaningMapping.self]
    }

    @Model
    final class RoomCleaningMapping {
        #Unique<RoomCleaningMapping>([\.roomID])

        var roomID: String
        var vacuumID: String
        private var storedAreaIDs: [Int64]

        var areaIDs: [UInt32] {
            get {
                let ids = storedAreaIDs.compactMap(UInt32.init(exactly:))
                return ids.count == storedAreaIDs.count ? ids : []
            }
            set { storedAreaIDs = newValue.map(Int64.init) }
        }

        init(roomID: String, vacuumID: String, areaIDs: [UInt32]) {
            self.roomID = roomID
            self.vacuumID = vacuumID
            storedAreaIDs = areaIDs.map(Int64.init)
        }
    }
}

typealias RoomCleaningMapping = SchemaV4.RoomCleaningMapping
