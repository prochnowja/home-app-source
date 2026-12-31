import Foundation
import Testing
@testable import HomeApp

struct AccessoryRemovalTests {
    @Test(arguments: [Device.Kind.purifier, .humidifier, .fan, .light, .outlet])
    func anOfflineDeviceKeepsItsPhysicalAccessoryIdentity(kind: Device.Kind) {
        let accessoryID = UUID().uuidString
        let suffix = [Device.Kind.purifier, .humidifier, .fan].contains(kind) ? "-air" : ""
        let device = Device(id: accessoryID + suffix, name: "Test Device", kind: kind,
                            reachable: false, channels: [])

        #expect(device.accessoryRemovalReference == .accessory(accessoryID))
    }

    @Test func splitLightsAndGroupMembersHaveOneExactRemovalTarget() {
        let accessoryID = UUID().uuidString
        let serviceID = UUID().uuidString
        let channel = Channel(id: serviceID, name: "Lamp", isOn: false, level: nil)
        var light = Device(id: serviceID, name: "Lamp", kind: .light, reachable: true,
                           channels: [channel], sourceAccessoryIDs: [accessoryID])

        #expect(light.accessoryRemovalReference == .accessory(accessoryID))

        light.sourceAccessoryIDs = []
        #expect(light.accessoryRemovalReference == .service(serviceID))
    }

    @Test func aGroupOrSyntheticMediaCannotIdentifyAnAccessoryToRemove() {
        let id = UUID().uuidString
        var group = Device(id: id, name: "Lamps", kind: .light, reachable: true,
                           channels: [], memberCount: 2, sourceAccessoryIDs: [UUID().uuidString])
        #expect(group.accessoryRemovalReference == nil)
        group.memberCount = nil
        group.sourceAccessoryIDs.append(UUID().uuidString)
        #expect(group.accessoryRemovalReference == nil)

        var television = Device(id: id + "-media", name: "TV", kind: .television, reachable: true,
                                channels: [], tvSpeakerSymbols: ["speaker"])
        #expect(television.accessoryRemovalReference == .accessory(id))
        let speaker = Device(id: UUID().uuidString + "-media", name: "Speaker", kind: .speaker,
                             reachable: true, channels: [])
        let room = RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [], air: [],
                                media: [television, speaker])
        let arranged = RoomArrangement.arrange(room, .init())
        #expect(arranged.media.count == 1)
        #expect(arranged.media.first?.accessoryRemovalReference == nil)

        television.id = "media-bridge:" + id
        #expect(television.accessoryRemovalReference == nil)
    }
}
