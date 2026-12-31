#if DEBUG
import Foundation

/// A HomePod's temperature and humidity, read on the Mac by the "HomePod Climate" shortcut and
/// sent over the media bridge (20 - HomePod Climate). Debug only, like the rest of the bridge.
nonisolated struct MediaBridgeClimate: Decodable, Equatable, Sendable {
    /// The Home room name the shortcut keys it by.
    let roomName: String
    /// °C.
    let temperature: Double?
    /// %.
    let humidity: Double?
    /// When the Mac read it, in seconds since 1970.
    let readAt: Double
}

/// The bridge's climate list, from a `snapshot` or a `climate` message. Any other message isn't
/// one, and a snapshot from a bridge without climate carries none.
nonisolated struct MediaBridgeClimateMessage: Decodable, Sendable {
    let climate: [MediaBridgeClimate]

    private enum Key: String, CodingKey { case type, climate }
    private enum Kind: String, Decodable { case snapshot, climate }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        switch try fields.decode(Kind.self, forKey: .type) {
        case .snapshot:
            climate = try fields.decodeIfPresent([Lossy].self, forKey: .climate)?.compactMap(\.reading) ?? []
        case .climate:
            climate = try fields.decode([Lossy].self, forKey: .climate).compactMap(\.reading)
        }
    }

    /// One reading the app can't read mustn't drop the others.
    private struct Lossy: Decodable {
        let reading: MediaBridgeClimate?
        init(from decoder: any Decoder) throws { reading = try? MediaBridgeClimate(from: decoder) }
    }
}

nonisolated enum MediaBridgeClimateRooms {
    /// Three missed five-minute polls: a reading this old is gone, not dimmed (A6).
    static let maxAge: TimeInterval = 15 * 60

    /// The popover's source line.
    static var source: String { String(localized: "HomePod (via Mac)") }

    /// The readings still fresh at `now`.
    static func fresh(_ climate: [MediaBridgeClimate], at now: Date) -> [MediaBridgeClimate] {
        climate.filter { abs(now.timeIntervalSince1970 - $0.readAt) <= maxAge }
    }

    /// When the first fresh reading goes stale, to drop it then.
    static func nextExpiry(of climate: [MediaBridgeClimate]) -> Date? {
        climate.map { Date(timeIntervalSince1970: $0.readAt + maxAge) }.min()
    }

    /// Adds each room's HomePod readings as sensor readings (A4), matched by the exact HomeKit room
    /// name, like the bridge's media placement. A room name used twice, in Home or in the feed,
    /// gets nothing. A room with a responding temperature sensor that has a value keeps its
    /// reading, and the same for humidity, each on its own (A5). Readings older than 15
    /// minutes are dropped (A6).
    static func merging(_ climate: [MediaBridgeClimate], into rooms: [RoomSnapshot], now: Date) -> [RoomSnapshot] {
        rooms.map { adding(climate, to: $0, among: rooms, now: now) }
    }

    /// One room with its HomePod readings, for the room's own screen; `rooms` is the whole home,
    /// to tell whether its name is used twice.
    static func adding(_ climate: [MediaBridgeClimate], to room: RoomSnapshot, among rooms: [RoomSnapshot],
                       now: Date) -> RoomSnapshot {
        let matched = fresh(climate, at: now).filter { $0.roomName == room.name }
        guard matched.count == 1, let reading = matched.first,
              rooms.count(where: { $0.name == room.name }) == 1 else { return room }
        var result = room
        result.sensors += sensors(reading, in: room)
        return result
    }

    static func sensors(_ reading: MediaBridgeClimate, in room: RoomSnapshot) -> [SensorReading] {
        let own = Set(room.sensors.lazy.filter { $0.accessoryReachable && $0.value != nil }.map(\.kind))
        let accessory = "media-bridge-climate:" + reading.roomName
        let updated = Date(timeIntervalSince1970: reading.readAt)
        var result: [SensorReading] = []
        if let temperature = reading.temperature, temperature.isFinite, (-20...60).contains(temperature),
           !own.contains(.temperature) {
            result.append(SensorReading(id: accessory + ":temperature", kind: .temperature, value: temperature,
                                        sensorName: source, updated: updated, accessoryID: accessory))
        }
        if let humidity = reading.humidity, humidity.isFinite, (0...100).contains(humidity),
           !own.contains(.humidity) {
            result.append(SensorReading(id: accessory + ":humidity", kind: .humidity, value: humidity,
                                        sensorName: source, updated: updated, accessoryID: accessory))
        }
        return result
    }
}
#endif
