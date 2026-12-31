import Foundation

nonisolated struct MediaBridgeDevice: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let hardware: Device.MediaHardware
    let reachable: Bool
    let state: MediaPlayback.State
    let mediaKind: String?
    let appName: String?
    let title: String?
    let secondLine: String?
    let position: Double?
    let length: Double?
    let readAt: Double
    var roomName: String?
    /// "on" or "off" for an Apple TV the Mac can switch (a paired one); nil otherwise.
    var power: String? = nil
    // 21b, nil from a bridge without it, which leaves the controls and picture out.
    /// The commands the device takes right now, by `MediaCommand`'s names; others are ignored.
    var controls: [String]? = nil
    /// The stream says it's live.
    var live: Bool? = nil
    /// 0–100, only when the device can report and set it.
    var volume: Double? = nil
    /// Changes with what's playing's picture; nil without one.
    var artwork: String? = nil

    /// Whether the TV is on, when the Mac can read and change it. Any other value means no control.
    var isOn: Bool? {
        switch power {
        case "on": true
        case "off": false
        default: nil
        }
    }

    func row(bridgeConnected: Bool) -> Device {
        let playback = MediaPlayback(
            availability: bridgeConnected ? (reachable ? .available : .deviceOffline) : .bridgeOffline,
            state: state, title: title, secondLine: secondLine, appName: appName,
            position: position, length: length, readAt: Date(timeIntervalSince1970: readAt),
            source: .init(id: id, hardware: hardware), mediaKind: mediaKind,
            controls: Set((controls ?? []).compactMap(MediaCommand.init(rawValue:))), live: live ?? false,
            volume: volume.map { Int(min(100, max(0, $0)).rounded()) }, artwork: artwork
        )
        var row = Device(id: "media-bridge:" + id, name: name, kind: hardware == .appleTV ? .television : .speaker,
                         reachable: bridgeConnected && reachable, channels: [], roomLightByDefault: false,
                         mediaHardware: hardware, mediaPlaying: playback.isPlaying, bridgePlayback: playback)
        if hardware == .appleTV, bridgeConnected, reachable, let isOn {
            row.bridgePower = BridgePower(bridgeID: id, isOn: isOn)
        }
        return row
    }
}

nonisolated enum MediaBridgeMessage: Decodable, Sendable {
    case snapshot([MediaBridgeDevice])
    case device(MediaBridgeDevice)
    case placementError(id: String)
    case powerError(id: String?)
    /// A playback command or a volume this app sent didn't work (21b).
    case commandError(id: String?)
    /// The picture this app asked for; no data when there's none.
    case artwork(id: String?, key: String?, data: Data?)

    private enum Key: String, CodingKey { case type, devices, device, id, artwork, data }
    private enum Kind: String, Decodable { case snapshot, device, placementError, powerError, commandError, artwork }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        switch try fields.decode(Kind.self, forKey: .type) {
        // One device the app can't read (a newer bridge's hardware or state) mustn't empty the list.
        case .snapshot: self = .snapshot(try fields.decode([Lossy].self, forKey: .devices).compactMap(\.device))
        case .device: self = .device(try fields.decode(MediaBridgeDevice.self, forKey: .device))
        case .placementError: self = .placementError(id: try fields.decode(String.self, forKey: .id))
        case .powerError: self = .powerError(id: try fields.decodeIfPresent(String.self, forKey: .id))
        case .commandError: self = .commandError(id: try fields.decodeIfPresent(String.self, forKey: .id))
        case .artwork: self = .artwork(id: try fields.decodeIfPresent(String.self, forKey: .id),
                                       key: try fields.decodeIfPresent(String.self, forKey: .artwork),
                                       data: try fields.decodeIfPresent(Data.self, forKey: .data))
        }
    }

    private struct Lossy: Decodable {
        let device: MediaBridgeDevice?
        init(from decoder: any Decoder) throws { device = try? MediaBridgeDevice(from: decoder) }
    }
}

nonisolated struct MediaBridgePlacement: Encodable, Sendable {
    let id: String
    let roomName: String?

    private enum Key: String, CodingKey { case type, id, roomName }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode("placement", forKey: .type)
        try fields.encode(id, forKey: .id)
        try fields.encode(roomName, forKey: .roomName)
    }
}

nonisolated struct MediaBridgePowerRequest: Encodable, Sendable {
    let id: String
    let on: Bool

    private enum Key: String, CodingKey { case type, id, on }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode("power", forKey: .type)
        try fields.encode(id, forKey: .id)
        try fields.encode(on, forKey: .on)
    }
}

/// What a player can be told to do (21b), by the names the bridge uses.
nonisolated enum MediaCommand: String, CaseIterable, Sendable {
    case play, pause, stop, skipBackward, skipForward, previous, next
}

/// A playback command, a volume or a request for the picture (21b).
nonisolated struct MediaBridgePlayerRequest: Encodable, Equatable, Sendable {
    let type: String
    let id: String
    var command: String? = nil
    var level: Int? = nil

    static func command(_ command: MediaCommand, to id: String) -> Self {
        Self(type: "command", id: id, command: command.rawValue)
    }

    static func volume(_ level: Int, of id: String) -> Self {
        Self(type: "volume", id: id, level: min(100, max(0, level)))
    }

    static func artwork(of id: String) -> Self { Self(type: "artwork", id: id) }
}

/// An Apple TV the Mac can turn on and off, from its bridge row.
nonisolated struct BridgePower: Equatable, Sendable {
    let bridgeID: String
    let isOn: Bool
}

nonisolated struct MediaPlayback: Equatable, Sendable {
    enum Availability: Sendable { case available, deviceOffline, bridgeOffline }
    enum State: String, Decodable, Sendable { case playing, paused, idle, unavailable }

    let availability: Availability
    var state: State
    let title: String?
    let secondLine: String?
    let appName: String?
    let position: Double?
    let length: Double?
    let readAt: Date

    /// The device that's playing (21b). A TV's row can show its HomePod's playback, and then this
    /// is the HomePod, so its controls always go to what's shown.
    struct Source: Equatable, Sendable {
        let id: String
        let hardware: Device.MediaHardware
    }

    var source: Source? = nil
    var mediaKind: String? = nil
    var controls: Set<MediaCommand> = []
    var live = false
    /// 0–100, only when the device can report and set it.
    var volume: Int? = nil
    /// Changes with the picture; nil without one.
    var artwork: String? = nil

    var isPlaying: Bool { availability == .available && state == .playing }

    var statusText: String {
        switch availability {
        case .bridgeOffline: return String(localized: "Mac mini not reachable")
        case .deviceOffline: return String(localized: "No Response")
        case .available:
            switch state {
            case .playing: return String(localized: "Playing")
            case .paused: return String(localized: "Paused")
            case .idle: return String(localized: "Not Playing")
            case .unavailable: return String(localized: "Playback Status Unavailable")
            }
        }
    }

    var duration: Double? {
        guard let length, length.isFinite, length > 0 else { return nil }
        return length
    }

    func elapsed(at date: Date) -> Double? {
        guard let duration, let position, position.isFinite else { return nil }
        let advance = isPlaying ? max(0, date.timeIntervalSince(readAt)) : 0
        return min(duration, max(0, position + advance))
    }
}

nonisolated enum MediaBridgeRooms {
    /// Placement uses the exact HomeKit room name. Ambiguous names require a room rename in Home.
    static func merging(_ devices: [MediaBridgeDevice], into rooms: [RoomSnapshot],
                        connected: Bool) -> [RoomSnapshot] {
        let roomCounts = Dictionary(grouping: rooms, by: \.name)
        let placements = Dictionary(grouping: devices) { $0.roomName }
        return rooms.map { room in
            guard roomCounts[room.name]?.count == 1, let placed = placements[room.name] else { return room }
            var result = room
            result.media += placed.map { $0.row(bridgeConnected: connected) }
            return result
        }
    }

    /// Each Apple TV's room by its id, whether or not it answers (F3l, O1). One the Mac doesn't list keeps the room
    /// it had, since after a restart the list starts empty; only a new room, or none, for that one changes it.
    static func televisions(_ devices: [MediaBridgeDevice], kept: [String: String] = [:]) -> [String: String] {
        devices.filter { $0.hardware == .appleTV }.reduce(into: kept) { $0[$1.id] = $1.roomName }
    }

    static func placeableRoomNames(in rooms: [RoomSnapshot]) -> [String] {
        Dictionary(grouping: rooms, by: \.name)
            .filter { $0.value.count == 1 }
            .keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
