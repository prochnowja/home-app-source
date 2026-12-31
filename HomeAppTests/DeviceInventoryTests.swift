import Foundation
import HomeKit
import Testing
@testable import HomeApp

struct DeviceInventoryTests {
    @Test func serviceFreeVacuumRequiresAnExplicitVacuumLabel() {
        #expect(HomeKitStore.isServiceFreeVacuum(name: "Cleaner", model: "Robotic Vacuum", serviceCount: 0))
        #expect(HomeKitStore.isServiceFreeVacuum(name: "Office Vacuum", model: "Model X", serviceCount: 0))
        #expect(!HomeKitStore.isServiceFreeVacuum(name: "Wall Switch", model: nil, serviceCount: 0))
        #expect(!HomeKitStore.isServiceFreeVacuum(name: "Vacuum Outlet", model: "Smart Plug", serviceCount: 2))
    }

    @Test func presenceServicesUseTheSameTypesAsRoomCards() {
        let motion = HomeKitStore.inventorySensorType(HMServiceTypeMotionSensor)
        let occupancy = HomeKitStore.inventorySensorType(HMServiceTypeOccupancySensor)
        #expect(motion == .sensor(.motion))
        #expect(occupancy == .sensor(.occupancy))
        #expect(HomeKitStore.inventorySensorType(HMServiceTypeLeakSensor) == .service(HMServiceTypeLeakSensor))
        let entries: [DeviceInventory.Discovered] = [
            .init(category: .sensors, name: "Motion Sensor", type: motion),
            .init(category: .sensors, name: "Presence Sensor", type: occupancy)
        ]
        #expect(DeviceInventory.undisplayed(entries, shown: [.sensor(.motion), .sensor(.occupancy)]).isEmpty)
    }

    @Test func roomCardsShowStandaloneAndGroupedMedia() throws {
        let rooms = MediaBridgeRooms.merging(SampleHomeStore.mediaFeed,
                                             into: SampleHomeStore.otherRooms() + [SampleHomeStore.bedroom()],
                                             connected: true)
        let shortcuts = rooms.flatMap { room in
            DeviceInventory.shortcuts(in: RoomArrangement.arrange(room, RoomChoices()))
                .filter { $0.kind == .speaker || $0.kind == .television }
        }

        #expect(shortcuts.map(\.name) == ["Apple TV", "HomePod mini", "TV"])
        let speaker = try #require(shortcuts.first { $0.kind == .speaker })
        #expect(speaker.channels.isEmpty)
        #expect(speaker.bridgePlayback?.state == .paused)
        #expect(speaker.mediaHardware?.symbol == "homepodmini")
        #expect(shortcuts.filter(\.hasTVSpeakers).map(\.name) == ["Apple TV", "TV"])
        #expect(shortcuts.first?.mediaPlaying == true)
        #expect(shortcuts.last?.tvSpeakerSymbols == ["homepod", "homepod"])
    }

    @Test func mediaSymbolsUseAppleModelMetadata() {
        #expect(Device.MediaHardware(manufacturer: "Apple Inc.", model: "Apple TV 4K")?.symbol == "appletv")
        #expect(Device.MediaHardware(manufacturer: "Apple", model: "AudioAccessory5,1")?.symbol == "homepodmini")
        #expect(Device.MediaHardware(manufacturer: "Apple", model: "HomePod (2nd generation)")?.symbol == "homepod")
        #expect(Device.MediaHardware(manufacturer: "Other", model: "Apple TV 4K") == nil)
    }

    @Test func declaredSpeakersAndReceiversSurviveTheCameraFilter() {
        #expect(HomeKitStore.mediaKind(category: HMAccessoryCategoryTypeSpeaker, hardware: nil, isCamera: true,
                                      hasTVService: false, hasSpeakerService: true) == .speaker)
        #expect(HomeKitStore.mediaKind(category: HMAccessoryCategoryTypeAudioReceiver, hardware: nil, isCamera: false,
                                      hasTVService: true, hasSpeakerService: false) == .speaker)
        #expect(HomeKitStore.mediaKind(category: HMAccessoryCategoryTypeIPCamera, hardware: nil, isCamera: true,
                                      hasTVService: false, hasSpeakerService: true) == nil)
    }

    @Test func discoveryKeepsOnlyTypesThatNoRoomCardShows() {
        let purifier = Device(id: "purifier", name: "Air Purifier", kind: .purifier, reachable: true,
                              channels: [Channel(id: "power", name: "Air Purifier", isOn: true, level: 20)])
        let temperature = SensorReading(id: "temp", kind: .temperature, value: 21,
                                        sensorName: "Temperature Sensor", updated: .now)
        let room = RoomSnapshot(id: "guest", name: "Guest Room", sensors: [temperature], scenes: [],
                                lights: [], air: [purifier], media: [])
        let entries: [DeviceInventory.Discovered] = [
            .init(category: .air, name: "Another Purifier", type: .accessory(.purifier)),
            .init(category: .air, name: "Thermostat", type: .service("thermostat")),
            .init(category: .sensors, name: "Another Temperature Sensor", type: .sensor(.temperature)),
            .init(category: .sensors, name: "Air Quality Sensor", type: .sensor(.airQuality)),
            .init(category: .sensors, name: "Second Air Quality Sensor", type: .sensor(.airQuality)),
        ]

        let shown = DeviceInventory.cardTypes(in: RoomArrangement.arrange(room, RoomChoices()))
        #expect(DeviceInventory.undisplayed(entries, shown: shown).map(\.name) == ["Thermostat", "Air Quality Sensor"])
    }

    @Test func relayChannelsFollowRoomChoicesAndStatelessRemoteStaysInInventory() {
        let fan = Channel(id: "vent", name: "Ceiling Fan", isOn: false, canBeFan: true, lightByDefault: false)
        let light = Channel(id: "lamp", name: "Ceiling Light", isOn: false)
        let relay = Device(id: "relay", name: "Ceiling Relay", kind: .light, reachable: true, channels: [fan, light])
        let room = RoomSnapshot(id: "workshop", name: "Workshop", sensors: [], scenes: [], lights: [relay], air: [], media: [],
                                discoveredTypes: [
                                    .init(category: .switches, name: "Ceiling Fan", channelID: fan.id),
                                    .init(category: .switches, name: "Wall Remote", channelID: "remote")
                                ])

        let choices = RoomChoices(fanChannelIDs: [fan.id])
        let entries = examples(room, choices)
        #expect(entries.map(\.category) == [.air, .switches])
        #expect(entries.map(\.name) == ["Ceiling Fan", "Wall Remote"])

        let hidden = RoomChoices(hiddenChannelIDs: [fan.id], fanChannelIDs: [fan.id])
        #expect(examples(room, hidden).map(\.name) == ["Wall Remote"])
    }

    @Test func inventoryUsesPairedSpeakersAndOnlyExplicitlyMarkedVacuumScenes() {
        let television = Device(id: "tv", name: "Studio TV", kind: .television, reachable: true, channels: [])
        let speaker = Device(id: "speaker", name: "Bookshelf Speaker", kind: .speaker, reachable: true, channels: [])
        let scene = RoomScene(id: "clean", name: "Clean Playroom", kind: .other)
        let room = RoomSnapshot(id: "studio", name: "Studio", sensors: [], scenes: [], lights: [], air: [],
                                media: [television, speaker], homeScenes: [scene])
        let pinned = RoomChoices(pinnedSceneIDs: [scene.id])
        #expect(examples(room, pinned).map(\.category) == [.media])
        let marked = RoomChoices(pinnedSceneIDs: [scene.id], vacuumSceneIDs: [scene.id])
        let entries = examples(room, marked)
        #expect(entries.map(\.category) == [.media, .cleaning])
        #expect(entries.map(\.name) == ["Studio TV · Bookshelf Speaker", "Clean Playroom"])
    }

    private func examples(_ room: RoomSnapshot, _ choices: RoomChoices) -> [DeviceInventory.Discovered] {
        DeviceInventory.examples(in: room, choices: choices, arranged: RoomArrangement.arrange(room, choices))
    }
}
