import Foundation
import SwiftData
import Testing
@testable import HomeApp

@MainActor
struct MigrationTests {
    /// P3, V1: a store written by v10 opens with every choice it held, and takes usage records.
    @Test func v10StoreOpensThroughV11() throws {
        try withStoreURL { url in
            let until = Date(timeIntervalSince1970: 2_000)
            do {
                let schema = Schema(versionedSchema: SchemaV10.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v10 = try ModelContainer(for: schema, migrationPlan: V10Only.self, configurations: configuration)
                let room = SchemaV10.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.pinnedSceneIDs = ["vacuum", "reading"]
                room.pausedTriggerIDs = ["sunset"]
                room.pausedUntil = until
                room.relayPairs = ["switch.light relay.light"]
                room.switchChannelIDs = ["plug"]
                room.contactKinds = [ContactEntries.encode("contact", ContactKind.door.rawValue)]
                room.doorLocks = [ContactEntries.encode("contact", "lock")]
                v10.mainContext.insert(room)
                room.lights = [SchemaV10.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                v10.mainContext.insert(RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [3, 5]))
                v10.mainContext.insert(AutomationSummary(triggerID: "sunset", text: "Lamps on", fingerprint: "f"))
                try v10.mainContext.save()
            }

            do {
                let v11 = HomeData.container(url: url)
                let rooms = try v11.mainContext.fetch(FetchDescriptor<RoomLights>())
                let room = try #require(rooms.first)
                #expect(rooms.count == 1 && room.roomID == "room")
                #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
                #expect(room.excludedLightIDs == ["night"] && room.pinnedSceneIDs == ["vacuum", "reading"])
                #expect(room.pausedTriggerIDs == ["sunset"] && room.pausedUntil == until)
                #expect(room.relayPairs == ["switch.light relay.light"] && room.switchChannelIDs == ["plug"])
                #expect(room.contactKinds == ["contact door"] && room.doorLocks == ["contact lock"])
                #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
                #expect(try v11.mainContext.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [3, 5])
                #expect(try v11.mainContext.fetch(FetchDescriptor<AutomationSummary>()).first?.text == "Lamps on")
                #expect(try v11.mainContext.fetchCount(FetchDescriptor<UsageRecord>()) == 0)

                let record = UsageRecord(name: "heartbeat")
                record.payload = Data([1, 2])
                record.needsSending = true
                v11.mainContext.insert(record)
                let progress = UsageProgress(name: "import")
                progress.value = Data([3])
                v11.mainContext.insert(progress)
                try v11.mainContext.save()
            }

            let again = HomeData.container(url: url)
            let record = try #require(try again.mainContext.fetch(FetchDescriptor<UsageRecord>()).first)
            #expect(record.name == "heartbeat" && record.payload == Data([1, 2]) && record.needsSending && record.systemFields == nil)
            #expect(try again.mainContext.fetch(FetchDescriptor<UsageProgress>()).first?.value == Data([3]))
        }
    }

    @Test func v3StoreKeepsRoomPreferencesAndPersistsCleaningMapping() throws {
        try withStoreURL { url in
            do {
                let schema = Schema(versionedSchema: SchemaV3.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v3 = try ModelContainer(for: schema, configurations: configuration)
                let room = SchemaV3.RoomLights(roomID: "room")
                room.pinnedSceneIDs = ["scene"]
                room.vacuumSceneIDs = ["scene"]
                v3.mainContext.insert(room)
                try v3.mainContext.save()
            }
            do {
                let v4 = HomeData.container(url: url)
                #expect(try v4.mainContext.fetch(FetchDescriptor<RoomLights>()).first?.vacuumSceneIDs == ["scene"])
                #expect(try v4.mainContext.fetch(FetchDescriptor<RoomCleaningMapping>()).isEmpty)
                let mapping = RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [1, .max])
                v4.mainContext.insert(mapping)
                try v4.mainContext.save()
            }
            let reopened = HomeData.container(url: url)
            let mapping = try #require(reopened.mainContext.fetch(FetchDescriptor<RoomCleaningMapping>()).first)
            #expect(mapping.roomID == "room" && mapping.vacuumID == "vacuum")
            #expect(mapping.areaIDs == [1, .max])
        }
    }

    /// E6 (10 - Arrange Rooms): a store written by v4 opens as v5 with its room preferences and
    /// cleaning mapping intact, and stores room positions, one per room and area.
    @Test func v4StoreOpensAsV5AndPersistsRoomPositions() throws {
        try withStoreURL { url in
            do {
                let schema = Schema(versionedSchema: SchemaV4.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v4 = try ModelContainer(for: schema, migrationPlan: V4Only.self, configurations: configuration)
                let room = SchemaV3.RoomLights(roomID: "room")
                room.pinnedSceneIDs = ["scene"]
                v4.mainContext.insert(room)
                room.lights = [SchemaV3.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                v4.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                try v4.mainContext.save()
            }
            do {
                let v5 = HomeData.container(url: url)
                let room = try #require(v5.mainContext.fetch(FetchDescriptor<RoomLights>()).first)
                #expect(room.pinnedSceneIDs == ["scene"])
                #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
                let mapping = try #require(v5.mainContext.fetch(FetchDescriptor<RoomCleaningMapping>()).first)
                #expect(mapping.vacuumID == "vacuum" && mapping.areaIDs == [2])
                #expect(try v5.mainContext.fetch(FetchDescriptor<RoomPosition>()).isEmpty)
                // The same room in two zones keeps a position in each.
                v5.mainContext.insert(RoomPosition(roomID: "room", areaID: "up", position: 1))
                v5.mainContext.insert(RoomPosition(roomID: "room", areaID: "down", position: 0))
                try v5.mainContext.save()
            }
            let reopened = HomeData.container(url: url)
            let positions = try reopened.mainContext.fetch(FetchDescriptor<RoomPosition>())
            #expect(Set(positions.map { "\($0.areaID)/\($0.roomID)/\($0.position)" }) == ["up/room/1", "down/room/0"])
        }
    }

    /// F6 (10b - Columns and Areas): a store written by v5 with an arranged area opens as v6 with
    /// its room order intact, read as rooms never placed in that order, so the columns come out as
    /// v5 placed them (one row first, then the shortest column). It then stores room columns and
    /// area places.
    @Test func v5StoreOpensAsV6AndKeepsTheArrangement() throws {
        try withStoreURL { url in
            do {
                let schema = Schema(versionedSchema: SchemaV5.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v5 = try ModelContainer(for: schema, migrationPlan: V5Only.self, configurations: configuration)
                v5.mainContext.insert(SchemaV3.RoomLights(roomID: "room"))
                v5.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                for (room, position) in [("hall", 0), ("living", 1), ("office", 2), ("kitchen", 3)] {
                    v5.mainContext.insert(SchemaV5.RoomPosition(roomID: room, areaID: "main", position: position))
                }
                try v5.mainContext.save()
            }
            do {
                let v6 = HomeData.container(url: url)
                let context = v6.mainContext
                #expect(try context.fetch(FetchDescriptor<RoomLights>()).map(\.roomID) == ["room"])
                #expect(try context.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [2])
                let positions = try context.fetch(FetchDescriptor<RoomPosition>())
                #expect(Set(positions.map { "\($0.areaID)/\($0.roomID)/\($0.position)" })
                        == ["main/hall/0", "main/living/1", "main/office/2", "main/kitchen/3"])
                #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).isEmpty)
                #expect(try context.fetch(FetchDescriptor<AreaPosition>()).isEmpty)

                // Two camera rooms and two short rooms, as v5 placed them.
                let slots = RoomOrder.slots(positions: positions.map { ($0.areaID, $0.roomID, $0.position) }, placements: [])
                let heights: [String: CGFloat] = ["hall": 300, "living": 300, "office": 100, "kitchen": 100]
                let rooms = RoomColumns.reading(["living", "office", "hall", "kitchen"], slots: slots["main"] ?? [:])
                #expect(RoomColumns.arrange(rooms, slots: slots["main"] ?? [:], heights: heights, spacing: 12)
                        == [["hall"], ["living"], ["office", "kitchen"]])

                context.insert(RoomPlacement(roomID: "office", areaID: "main", column: 0, position: 1))
                context.insert(AreaPosition(areaID: "main", position: 0))
                try context.save()
            }
            let reopened = HomeData.container(url: url)
            let placement = try #require(reopened.mainContext.fetch(FetchDescriptor<RoomPlacement>()).first)
            #expect(placement.roomID == "office" && placement.column == 0 && placement.position == 1)
            #expect(try reopened.mainContext.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == ["main"])
        }
    }

    /// A8 (12 - Room Automations and Builder): a store written by v6 with an arrangement opens
    /// as v7 with it intact, and stores automation summaries, one per automation.
    @Test func v6StoreOpensAsV7AndStoresSummaries() throws {
        try withStoreURL { url in
            do {
                let schema = Schema(versionedSchema: SchemaV6.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v6 = try ModelContainer(for: schema, migrationPlan: V6Only.self, configurations: configuration)
                v6.mainContext.insert(SchemaV3.RoomLights(roomID: "room"))
                v6.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                v6.mainContext.insert(SchemaV5.RoomPosition(roomID: "room", areaID: "main", position: 1))
                v6.mainContext.insert(SchemaV6.RoomPlacement(roomID: "room", areaID: "main", column: 1, position: 0))
                v6.mainContext.insert(SchemaV6.AreaPosition(areaID: "main", position: 0))
                try v6.mainContext.save()
            }
            do {
                let v7 = HomeData.container(url: url)
                let context = v7.mainContext
                #expect(try context.fetch(FetchDescriptor<RoomLights>()).map(\.roomID) == ["room"])
                #expect(try context.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [2])
                #expect(try context.fetch(FetchDescriptor<RoomPosition>()).first?.position == 1)
                let placement = try #require(context.fetch(FetchDescriptor<RoomPlacement>()).first)
                #expect(placement.roomID == "room" && placement.column == 1)
                #expect(try context.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == ["main"])
                #expect(try context.fetch(FetchDescriptor<AutomationSummary>()).isEmpty)
                AutomationSummaries.store("At sunset, turns on both lamps.", fingerprint: "start sunset", for: "trigger", in: context)
                // Writing again replaces it: one summary per automation.
                AutomationSummaries.store("At sunset, turns on the lamps at 70%.", fingerprint: "start sunset 70", for: "trigger", in: context)
            }
            let reopened = HomeData.container(url: url)
            let summaries = try reopened.mainContext.fetch(FetchDescriptor<AutomationSummary>())
            #expect(summaries.count == 1)
            #expect(summaries.first?.triggerID == "trigger" && summaries.first?.fingerprint == "start sunset 70")
            #expect(summaries.first?.text == "At sunset, turns on the lamps at 70%.")
        }
    }

    /// A7 (31 - Combine a Wall Switch With Its Relay): a store written by v7 with hidden, fan and
    /// pinned choices opens as v8 (now through to v10) with them intact and no relays or switches, then stores both.
    @Test func v7StoreOpensAsV8AndKeepsTheRoomsChoices() throws {
        try withStoreURL { url in
            let until = Date(timeIntervalSince1970: 3_000)
            do {
                let schema = Schema(versionedSchema: SchemaV7.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v7 = try ModelContainer(for: schema, migrationPlan: V7Only.self, configurations: configuration)
                let room = SchemaV3.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.includedLightIDs = ["outlet"]
                room.hiddenChannelIDs = ["relay.light", "spare"]
                room.fanChannelIDs = ["switch.fan"]
                room.pinnedSceneIDs = ["vacuum", "reading"]
                room.vacuumSceneIDs = ["vacuum"]
                room.pausedTriggerIDs = ["sunset"]
                room.pausedUntil = until
                v7.mainContext.insert(room)
                room.lights = [SchemaV3.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                v7.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                v7.mainContext.insert(SchemaV6.RoomPlacement(roomID: "room", areaID: "main", column: 1, position: 0))
                v7.mainContext.insert(SchemaV7.AutomationSummary(triggerID: "trigger", text: "At sunset.", fingerprint: "sunset"))
                try v7.mainContext.save()
            }
            do {
                let v8 = HomeData.container(url: url)
                let context = v8.mainContext
                let rooms = try context.fetch(FetchDescriptor<RoomLights>())
                let room = try #require(rooms.first)
                #expect(rooms.count == 1)
                #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
                #expect(room.excludedLightIDs == ["night"] && room.includedLightIDs == ["outlet"])
                #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
                #expect(room.hiddenChannelIDs == ["relay.light", "spare"])
                #expect(room.fanChannelIDs == ["switch.fan"])
                #expect(room.pinnedSceneIDs == ["vacuum", "reading"] && room.vacuumSceneIDs == ["vacuum"])
                #expect(room.pausedTriggerIDs == ["sunset"] && room.pausedUntil == until)
                #expect(room.relayPairs.isEmpty && room.switchChannelIDs.isEmpty)
                #expect(try context.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [2])
                #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).first?.column == 1)
                #expect(try context.fetch(FetchDescriptor<AutomationSummary>()).first?.text == "At sunset.")

                RoomLightsEditing.setRelay("relay.light", for: "switch.light", roomID: "room", existing: room, in: context)
                RoomLightsEditing.setShownAs("plug", .powerSwitch, roomID: "room", existing: room, in: context)
                try context.save()
            }
            let reopened = HomeData.container(url: url)
            let room = try #require(reopened.mainContext.fetch(FetchDescriptor<RoomLights>()).first)
            #expect(room.relayPairs == ["switch.light relay.light"] && room.switchChannelIDs == ["plug"])
            #expect(room.hiddenChannelIDs == ["relay.light", "spare"] && room.fanChannelIDs == ["switch.fan"])
        }
    }

    /// A7 (34 - Automation Icons and Play, Pause, Stop): a store written by v8 with a room pause,
    /// relays and the room's other choices opens as v9 with them intact and no automation paused on
    /// its own, then stores one.
    @Test func v8StoreOpensAsV9AndKeepsThePauseAndChoices() throws {
        try withStoreURL { url in
            let until = Date(timeIntervalSince1970: 3_000)
            do {
                let schema = Schema(versionedSchema: SchemaV8.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v8 = try ModelContainer(for: schema, migrationPlan: V8Only.self, configurations: configuration)
                let room = SchemaV8.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.includedLightIDs = ["outlet"]
                room.hiddenChannelIDs = ["spare"]
                room.fanChannelIDs = ["switch.fan"]
                room.pinnedSceneIDs = ["vacuum", "reading"]
                room.vacuumSceneIDs = ["vacuum"]
                room.pausedTriggerIDs = ["sunset", "bedtime"]
                room.pausedUntil = until
                room.relayPairs = ["switch.light relay.light"]
                room.switchChannelIDs = ["plug"]
                v8.mainContext.insert(room)
                room.lights = [SchemaV8.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                v8.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                v8.mainContext.insert(SchemaV5.RoomPosition(roomID: "room", areaID: "main", position: 1))
                v8.mainContext.insert(SchemaV6.RoomPlacement(roomID: "room", areaID: "main", column: 1, position: 0))
                v8.mainContext.insert(SchemaV6.AreaPosition(areaID: "main", position: 0))
                v8.mainContext.insert(SchemaV7.AutomationSummary(triggerID: "trigger", text: "At sunset.", fingerprint: "sunset"))
                try v8.mainContext.save()
            }
            do {
                let v9 = HomeData.container(url: url)
                let context = v9.mainContext
                let rooms = try context.fetch(FetchDescriptor<RoomLights>())
                let room = try #require(rooms.first)
                #expect(rooms.count == 1)
                #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
                #expect(room.excludedLightIDs == ["night"] && room.includedLightIDs == ["outlet"])
                #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
                #expect(room.hiddenChannelIDs == ["spare"] && room.fanChannelIDs == ["switch.fan"])
                #expect(room.pinnedSceneIDs == ["vacuum", "reading"] && room.vacuumSceneIDs == ["vacuum"])
                #expect(room.pausedTriggerIDs == ["sunset", "bedtime"] && room.pausedUntil == until)
                #expect(room.relayPairs == ["switch.light relay.light"] && room.switchChannelIDs == ["plug"])
                #expect(room.triggerPauses.isEmpty)
                #expect(try context.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [2])
                #expect(try context.fetch(FetchDescriptor<RoomPosition>()).first?.position == 1)
                #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).first?.column == 1)
                #expect(try context.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == ["main"])
                #expect(try context.fetch(FetchDescriptor<AutomationSummary>()).first?.text == "At sunset.")

                RoomLightsEditing.setTriggerPause("closet", until: Date(timeIntervalSince1970: 5_000), roomID: "room",
                                                  existing: room, in: context)
                try context.save()
            }
            let reopened = HomeData.container(url: url)
            let room = try #require(reopened.mainContext.fetch(FetchDescriptor<RoomLights>()).first)
            #expect(AutomationLogic.decodePauses(room.triggerPauses) == ["closet": Date(timeIntervalSince1970: 5_000)])
            #expect(room.pausedTriggerIDs == ["sunset", "bedtime"] && room.pausedUntil == until)
            #expect(room.relayPairs == ["switch.light relay.light"])
        }
    }

    /// A5 (35 - Contact Sensors: Door, Freezer, Door + Lock): a store written by v9 with relays,
    /// pauses and the room's other choices opens as v10 with them intact and no contact sensor
    /// choices, then stores a Show As, an Alert When Open time and a door combined with its lock.
    @Test func v9StoreOpensAsV10AndKeepsTheRoomsChoices() throws {
        try withStoreURL { url in
            let until = Date(timeIntervalSince1970: 3_000)
            do {
                let schema = Schema(versionedSchema: SchemaV9.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v9 = try ModelContainer(for: schema, migrationPlan: V9Only.self, configurations: configuration)
                let room = SchemaV9.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.includedLightIDs = ["outlet"]
                room.hiddenChannelIDs = ["spare"]
                room.fanChannelIDs = ["switch.fan"]
                room.pinnedSceneIDs = ["vacuum", "reading"]
                room.vacuumSceneIDs = ["vacuum"]
                room.pausedTriggerIDs = ["sunset"]
                room.pausedUntil = until
                room.relayPairs = ["switch.light relay.light"]
                room.switchChannelIDs = ["plug"]
                room.triggerPauses = [AutomationLogic.encodePause("closet", until: Date(timeIntervalSince1970: 5_000))]
                v9.mainContext.insert(room)
                room.lights = [SchemaV9.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                v9.mainContext.insert(SchemaV4.RoomCleaningMapping(roomID: "room", vacuumID: "vacuum", areaIDs: [2]))
                v9.mainContext.insert(SchemaV5.RoomPosition(roomID: "room", areaID: "main", position: 1))
                v9.mainContext.insert(SchemaV6.RoomPlacement(roomID: "room", areaID: "main", column: 1, position: 0))
                v9.mainContext.insert(SchemaV6.AreaPosition(areaID: "main", position: 0))
                v9.mainContext.insert(SchemaV7.AutomationSummary(triggerID: "trigger", text: "At sunset.", fingerprint: "sunset"))
                try v9.mainContext.save()
            }
            do {
                let v10 = HomeData.container(url: url)
                let context = v10.mainContext
                let rooms = try context.fetch(FetchDescriptor<RoomLights>())
                let room = try #require(rooms.first)
                #expect(rooms.count == 1)
                #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
                #expect(room.excludedLightIDs == ["night"] && room.includedLightIDs == ["outlet"])
                #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
                #expect(room.hiddenChannelIDs == ["spare"] && room.fanChannelIDs == ["switch.fan"])
                #expect(room.pinnedSceneIDs == ["vacuum", "reading"] && room.vacuumSceneIDs == ["vacuum"])
                #expect(room.pausedTriggerIDs == ["sunset"] && room.pausedUntil == until)
                #expect(room.relayPairs == ["switch.light relay.light"] && room.switchChannelIDs == ["plug"])
                #expect(AutomationLogic.decodePauses(room.triggerPauses) == ["closet": Date(timeIntervalSince1970: 5_000)])
                #expect(room.contactKinds.isEmpty && room.openAlerts.isEmpty && room.doorLocks.isEmpty)
                #expect(try context.fetch(FetchDescriptor<RoomCleaningMapping>()).first?.areaIDs == [2])
                #expect(try context.fetch(FetchDescriptor<RoomPosition>()).first?.position == 1)
                #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).first?.column == 1)
                #expect(try context.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == ["main"])
                #expect(try context.fetch(FetchDescriptor<AutomationSummary>()).first?.text == "At sunset.")

                RoomLightsEditing.setContactKind("back.door", .door, roomID: "room", existing: room, in: context)
                RoomLightsEditing.setOpenAlert("back.door", minutes: 2, roomID: "room", existing: room, in: context)
                RoomLightsEditing.setDoorLock("back.lock", for: "back.door", roomID: "room", existing: room, in: context)
                try context.save()
            }
            let reopened = HomeData.container(url: url)
            let room = try #require(reopened.mainContext.fetch(FetchDescriptor<RoomLights>()).first)
            let choices = RoomLightsEditing.choices(of: room)
            #expect(choices.contactKinds == ["back.door": .door] && choices.openAlerts == ["back.door": 2])
            #expect(choices.doorLocks == ["back.door": "back.lock"])
            #expect(room.relayPairs == ["switch.light relay.light"] && room.pausedUntil == until)
        }
    }

    /// A folder for one store file, removed after the test.
    private func withStoreURL(_ body: (URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: "migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "home.store"))
    }

    /// A1, C2: a store written by v1 (as first installed on the iPad) opens through v3 with its
    /// data intact.
    @Test func v1StoreOpensThroughV3() throws {
        try withStoreURL { url in
            do {
                let schema = Schema(versionedSchema: SchemaV1.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v1 = try ModelContainer(for: schema, configurations: configuration)
                let room = SchemaV1.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.includedLightIDs = ["outlet"]
                v1.mainContext.insert(room)
                room.lights = [SchemaV1.SavedLight(channelID: "lamp", isOn: true, brightness: 40),
                               SchemaV1.SavedLight(channelID: "strip", isOn: false, brightness: nil)]
                try v1.mainContext.save()
            }

            let v3 = HomeData.container(url: url)
            let rooms = try v3.mainContext.fetch(FetchDescriptor<RoomLights>())
            let room = try #require(rooms.first)
            #expect(rooms.count == 1)
            #expect(room.roomID == "room")
            #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
            #expect(room.excludedLightIDs == ["night"])
            #expect(room.includedLightIDs == ["outlet"])
            #expect(Set(room.lights.map(\.channelID)) == ["lamp", "strip"])
            #expect(room.lights.first { $0.channelID == "lamp" }?.brightness == 40)
            #expect(room.hiddenChannelIDs.isEmpty && room.fanChannelIDs.isEmpty && room.pinnedSceneIDs.isEmpty)
            #expect(room.pausedTriggerIDs.isEmpty && room.pausedUntil == nil)
            #expect(room.vacuumSceneIDs.isEmpty)

            room.hiddenChannelIDs = ["switch"]
            room.vacuumSceneIDs = ["vacuum"]
            try v3.mainContext.save()
            let again = try v3.mainContext.fetch(FetchDescriptor<RoomLights>()).first
            #expect(again?.hiddenChannelIDs == ["switch"] && again?.vacuumSceneIDs == ["vacuum"])
        }
    }

    /// C2: a store written by v2 (installed on the iPad as of 2026-12-07) opens through v3 with
    /// everything v2 stored, and no vacuum marks.
    @Test func v2StoreOpensThroughV3() throws {
        try withStoreURL { url in
            let until = Date(timeIntervalSince1970: 2_000)
            do {
                let schema = Schema(versionedSchema: SchemaV2.self)
                let configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                let v2 = try ModelContainer(for: schema, migrationPlan: V2Only.self, configurations: configuration)
                let room = SchemaV2.RoomLights(roomID: "room")
                room.savedAt = Date(timeIntervalSince1970: 1_000)
                room.excludedLightIDs = ["night"]
                room.includedLightIDs = ["outlet"]
                room.hiddenChannelIDs = ["switch"]
                room.fanChannelIDs = ["plug"]
                room.pinnedSceneIDs = ["vacuum", "reading"]
                room.pausedTriggerIDs = ["sunset"]
                room.pausedUntil = until
                v2.mainContext.insert(room)
                room.lights = [SchemaV2.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
                try v2.mainContext.save()
            }

            let v3 = HomeData.container(url: url)
            let rooms = try v3.mainContext.fetch(FetchDescriptor<RoomLights>())
            let room = try #require(rooms.first)
            #expect(rooms.count == 1)
            #expect(room.roomID == "room")
            #expect(room.savedAt == Date(timeIntervalSince1970: 1_000))
            #expect(room.excludedLightIDs == ["night"] && room.includedLightIDs == ["outlet"])
            #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
            #expect(room.hiddenChannelIDs == ["switch"] && room.fanChannelIDs == ["plug"])
            #expect(room.pinnedSceneIDs == ["vacuum", "reading"])
            #expect(room.pausedTriggerIDs == ["sunset"] && room.pausedUntil == until)
            #expect(room.vacuumSceneIDs.isEmpty)

            room.vacuumSceneIDs = ["vacuum"]
            try v3.mainContext.save()
            #expect(try v3.mainContext.fetch(FetchDescriptor<RoomLights>()).first?.vacuumSceneIDs == ["vacuum"])
        }
    }
}

/// F53, S8: a store written by v11 opens with everything it had, and no lock shown in another room yet.
@MainActor
struct SharedDevicesMigrationTests {
    @Test func v11StoreOpensThroughV12() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Home.store")
        do {
            let schema = Schema(versionedSchema: SchemaV11.self)
            let v11 = try ModelContainer(for: schema, migrationPlan: V11Only.self, configurations: ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none))
            let room = SchemaV10.RoomLights(roomID: "hall")
            room.savedAt = Date(timeIntervalSince1970: 1_000)
            (room.hiddenChannelIDs, room.pinnedSceneIDs, room.doorLocks, room.triggerPauses) = (["switch"], ["scene"], ["door|lock"], ["pause"])
            v11.mainContext.insert(room)
            room.lights = [SchemaV10.SavedLight(channelID: "lamp", isOn: true, brightness: 40)]
            try v11.mainContext.save()
        }
        do {
            // Held on to: a context doesn't keep its container.
            let v12 = HomeData.container(url: url), rooms = try v12.mainContext.fetch(FetchDescriptor<RoomLights>())
            let room = try #require(rooms.first)
            #expect(rooms.count == 1 && room.roomID == "hall" && room.savedAt == Date(timeIntervalSince1970: 1_000))
            #expect(room.hiddenChannelIDs == ["switch"] && room.pinnedSceneIDs == ["scene"] && room.doorLocks == ["door|lock"] && room.triggerPauses == ["pause"])
            #expect(room.lights.map(\.channelID) == ["lamp"] && room.lights.first?.brightness == 40)
            #expect(room.sharedDevices.isEmpty)
            room.sharedDevices = ["entry-lock"]
            try v12.mainContext.save()
        }
        let again = HomeData.container(url: url)
        #expect(try again.mainContext.fetch(FetchDescriptor<RoomLights>()).first?.sharedDevices == ["entry-lock"])
    }
}

/// Writes a v11 store as the v11 build did: its plan ended at v11.
nonisolated private enum V11Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { V10Only.schemas + [SchemaV11.self] }
    static var stages: [MigrationStage] { V10Only.stages + [HomeMigrationPlan.v10ToV11] }
}

/// Writes a v2 store as the v2 build did: its plan ended at v2.
nonisolated private enum V2Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self] }
    static var stages: [MigrationStage] { [HomeMigrationPlan.v1ToV2] }
}

/// Writes a v10 store as the v10 build did: its plan ended at v10.
nonisolated private enum V10Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self,
         SchemaV8.self, SchemaV9.self, SchemaV10.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5,
         HomeMigrationPlan.v5ToV6, HomeMigrationPlan.v6ToV7, HomeMigrationPlan.v7ToV8, HomeMigrationPlan.v8ToV9,
         HomeMigrationPlan.v9ToV10]
    }
}

/// Writes a v9 store as the v9 build did: its plan ended at v9.
nonisolated private enum V9Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self,
         SchemaV8.self, SchemaV9.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5,
         HomeMigrationPlan.v5ToV6, HomeMigrationPlan.v6ToV7, HomeMigrationPlan.v7ToV8, HomeMigrationPlan.v8ToV9]
    }
}

/// Writes a v8 store as the v8 build did: its plan ended at v8.
nonisolated private enum V8Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self, SchemaV8.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5,
         HomeMigrationPlan.v5ToV6, HomeMigrationPlan.v6ToV7, HomeMigrationPlan.v7ToV8]
    }
}

/// Writes a v7 store as the v7 build did: its plan ended at v7.
nonisolated private enum V7Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self, SchemaV7.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5,
         HomeMigrationPlan.v5ToV6, HomeMigrationPlan.v6ToV7]
    }
}

/// Writes a v6 store as the v6 build did: its plan ended at v6.
nonisolated private enum V6Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5,
         HomeMigrationPlan.v5ToV6]
    }
}

/// Writes a v5 store as the v5 build did: its plan ended at v5.
nonisolated private enum V5Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self]
    }
    static var stages: [MigrationStage] {
        [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4, HomeMigrationPlan.v4ToV5]
    }
}

/// Writes a v4 store as the v4 build did: its plan ended at v4.
nonisolated private enum V4Only: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self] }
    static var stages: [MigrationStage] { [HomeMigrationPlan.v1ToV2, HomeMigrationPlan.v2ToV3, HomeMigrationPlan.v3ToV4] }
}
