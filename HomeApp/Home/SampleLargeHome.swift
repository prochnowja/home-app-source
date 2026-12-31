#if DEBUG
import Foundation

/// `-sampleLargeHome` (debug, with `-sampleHome`): the sample home grown to a real one's size, for
/// measuring (P3d): 20 rooms, about 40 lights and 50 scenes, which every room lists as HomeKit's do.
/// Everything in it is made up.
nonisolated enum SampleLargeHome {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-sampleLargeHome")
    /// `-sampleHomeUsageDays <n>` (debug): how many full days were recorded, up to yesterday.
    static let days: Int? = {
        let days = UserDefaults.standard.integer(forKey: "sampleHomeUsageDays")
        return days > 0 ? days : nil
    }()

    /// The rooms added to the sample home's own.
    static let rooms = Array(stride(from: 8000, through: 19000, by: 1000))

    static func id(_ n: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", n) }

    static func scenes(now: Date) -> [RoomScene] {
        (0..<50).map { RoomScene(id: id(90_000 + $0), name: "Example Scene \($0 + 1)", kind: .other, lastRun: now.addingTimeInterval(-3600 * Double($0 + 1))) }
    }

    static func added(now: Date = .now) -> [RoomSnapshot] {
        rooms.enumerated().map { index, number in
            let lights = (0..<(index % 3 == 0 ? 3 : 2)).map { n in
                let name = "Example Light \(n + 1)"
                return Device(id: id(number + 10 + n), name: name, kind: .light, reachable: true, unreachableSince: nil,
                              channels: [Channel(id: id(number + 100 + n), name: name, isOn: n == 0, level: 55)])
            }
            return RoomSnapshot(id: id(number), name: "Example Room \(index + 1)", sensors: [
                SensorReading(id: id(number + 301), kind: .temperature, value: 21, sensorName: "Climate Sensor", updated: now, accessoryID: id(number + 31)),
            ], scenes: [], lights: lights, air: [], media: [], fixtures: index % 2 == 0 ? [
                .init(id: id(number + 103), name: "Example Window \(index + 1)", kind: .contact, reachable: true, state: 0,
                      since: now.addingTimeInterval(-3600), battery: 80),
            ] : [])
        }
    }

    /// The sample home's rooms and the added ones, each with every scene in the home.
    static func grow(_ rooms: [RoomSnapshot], now: Date = .now) -> [RoomSnapshot] {
        let scenes = scenes(now: now)
        return (rooms + added(now: now)).map { room in
            var room = room
            room.homeScenes += scenes
            return room
        }
    }
}
#endif
