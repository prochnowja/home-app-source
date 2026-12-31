import Foundation

/// Read-only examples for the accessory types found across the home.
nonisolated enum DeviceInventory {
    enum Category: CaseIterable, Hashable, Sendable {
        case air, media, cleaning, sensors, switches, cameras
    }

    enum DeviceType: Hashable, Sendable {
        case accessory(Device.Kind)
        case sensor(SensorReading.Kind)
        case service(String)
        case category(Category)
    }

    struct Discovered: Equatable, Sendable {
        var category: Category
        var name: String
        var channelID: String? = nil
        var type: DeviceType? = nil

        var deviceType: DeviceType { type ?? .category(category) }
    }

    /// The room card's squircles: each air device, then media, then the channels shown as switches
    /// (31), just before the outlets. A fan's light has none of its own: it's in the room's Lights
    /// (18b, reversing 18's own squircle) and the fan's popover. A relay has none either (31).
    static func shortcuts(in room: ArrangedRoom) -> [Device] {
        room.air.filter { !$0.channels.isEmpty } + room.media + room.switches
    }

    static func cardTypes(in room: ArrangedRoom) -> Set<DeviceType> {
        let accessories = shortcuts(in: room).map { DeviceType.accessory($0.kind) }
        let readings = room.sensors.filter { $0.value != nil }.map { DeviceType.sensor($0.kind) }
        return Set(accessories + readings)
    }

    static func undisplayed(_ entries: [Discovered], shown: Set<DeviceType>) -> [Discovered] {
        var seen = shown
        return entries.filter { seen.insert($0.deviceType).inserted }
    }

    static func examples(in room: RoomSnapshot, choices: RoomChoices, arranged: ArrangedRoom) -> [Discovered] {
        let fanIDs = Set(arranged.air.flatMap { $0.channels.map(\.id) })
        let discovered = room.discoveredTypes.filter { entry in
            guard let id = entry.channelID else { return true }
            return !choices.hiddenChannelIDs.contains(id)
                && (entry.category != .switches || !fanIDs.contains(id))
        }
        let air = arranged.air.map { Discovered(category: .air, name: $0.name, type: .accessory($0.kind)) }
        let media = arranged.media.map { device in
            Discovered(category: .media, name: [device.name, device.subtitle].compactMap { $0 }.joined(separator: " · "),
                       type: .accessory(device.kind))
        }
        let cleaning = room.homeScenes.filter { choices.isVacuum($0.id) }.map {
            Discovered(category: .cleaning, name: $0.name)
        }
        return air + media + cleaning + discovered
    }
}
