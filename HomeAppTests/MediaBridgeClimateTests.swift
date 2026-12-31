#if DEBUG
import Foundation
import Testing
@testable import HomeApp

/// 20 - HomePod Climate: the Mac's HomePod readings in the app, with made-up rooms.
struct MediaBridgeClimateTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func room(_ name: String, id: String? = nil, sensors: [SensorReading] = []) -> RoomSnapshot {
        RoomSnapshot(id: id ?? name, name: name, sensors: sensors, scenes: [], lights: [], air: [], media: [])
    }

    private func decode(_ json: String) throws -> [MediaBridgeClimate] {
        try JSONDecoder().decode(MediaBridgeClimateMessage.self, from: Data(json.utf8)).climate
    }

    // A4: a `climate` message, or a snapshot's list, decodes; other messages aren't climate.
    @Test func decodesClimateMessagesAndSnapshots() throws {
        let climate = try decode("""
        {"type":"climate","climate":[
          {"roomName":"Garden Room","temperature":19.7,"humidity":50,"readAt":1000000},
          {"roomName":"Loft","temperature":18,"humidity":null,"readAt":1000000},
          {"roomName":"Broken","temperature":"warm","readAt":1000000}
        ]}
        """)
        #expect(climate == [
            MediaBridgeClimate(roomName: "Garden Room", temperature: 19.7, humidity: 50, readAt: 1_000_000),
            MediaBridgeClimate(roomName: "Loft", temperature: 18, humidity: nil, readAt: 1_000_000)
        ])
        let snapshot = try decode("""
        {"type":"snapshot","devices":[],"climate":[{"roomName":"Loft","temperature":18,"humidity":40,"readAt":1}]}
        """)
        #expect(snapshot.map(\.roomName) == ["Loft"])
        // A bridge from before 20 sends no climate in its snapshot.
        #expect(try decode(#"{"type":"snapshot","devices":[]}"#).isEmpty)
        #expect(throws: (any Error).self) { try decode(#"{"type":"device","device":{}}"#) }
        // The media feed still reads a snapshot that carries climate.
        let media = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data("""
        {"type":"snapshot","devices":[],"climate":[]}
        """.utf8))
        guard case .snapshot(let devices) = media else {
            Issue.record("Unexpected message type")
            return
        }
        #expect(devices.isEmpty)
    }

    // A4: a matched room gets both readings, sourced "HomePod (via Mac)", as one accessory.
    @Test func matchedRoomGetsReadingsFromTheHomePod() throws {
        let climate = [MediaBridgeClimate(roomName: "Garden Room", temperature: 19.7, humidity: 50,
                                          readAt: now.timeIntervalSince1970 - 60)]
        let rooms = MediaBridgeClimateRooms.merging(climate, into: [room("Garden Room"), room("Study")], now: now)
        let sensors = rooms[0].sensors
        #expect(sensors.map(\.kind) == [.temperature, .humidity])
        #expect(sensors.map(\.value) == [19.7, 50])
        #expect(sensors.allSatisfy { $0.sensorName == "HomePod (via Mac)" })
        #expect(sensors.allSatisfy { $0.updated == now.addingTimeInterval(-60) })
        #expect(Set(sensors.map(\.accessoryID)).count == 1)
        #expect(rooms[1].sensors.isEmpty)

        // They reach 19's readings tile and its popover as they are.
        let readings = RoomReadings(readings: sensors, purifiers: [], compact: false)
        #expect(readings.large?.sensorName == "HomePod (via Mac)")
        #expect(readings.large?.kind == .temperature)
        #expect(readings.small.map(\.kind) == [.humidity])
    }

    // A4: an unmatched room, a room name used twice in Home, or a room the feed names twice,
    // shows nothing.
    @Test func unmatchedOrDuplicateRoomsShowNothing() {
        let read = now.timeIntervalSince1970
        let unmatched = MediaBridgeClimateRooms.merging(
            [MediaBridgeClimate(roomName: "Garden room", temperature: 20, humidity: 40, readAt: read)],
            into: [room("Garden Room")], now: now)
        #expect(unmatched[0].sensors.isEmpty)

        let twice = [room("Den", id: "den-1"), room("Den", id: "den-2")]
        let doubled = MediaBridgeClimateRooms.merging(
            [MediaBridgeClimate(roomName: "Den", temperature: 20, humidity: 40, readAt: read)], into: twice, now: now)
        #expect(doubled.allSatisfy { $0.sensors.isEmpty })
        let single = MediaBridgeClimateRooms.adding(
            [MediaBridgeClimate(roomName: "Den", temperature: 20, humidity: 40, readAt: read)],
            to: twice[0], among: twice, now: now)
        #expect(single.sensors.isEmpty)

        let fedTwice = MediaBridgeClimateRooms.merging([
            MediaBridgeClimate(roomName: "Loft", temperature: 20, humidity: 40, readAt: read),
            MediaBridgeClimate(roomName: "Loft", temperature: 22, humidity: 45, readAt: read)
        ], into: [room("Loft")], now: now)
        #expect(fedTwice[0].sensors.isEmpty)
    }

    // A5: the room's own sensor wins, for temperature and humidity separately.
    @Test func roomsOwnSensorsWinForEachKind() {
        let read = now.timeIntervalSince1970
        let climate = ["Study", "Loft", "Den"].map {
            MediaBridgeClimate(roomName: $0, temperature: 20, humidity: 40, readAt: read)
        }
        let thermometer = SensorReading(id: "t", kind: .temperature, value: 22.5, sensorName: "Thermostat")
        let hygrometer = SensorReading(id: "h", kind: .humidity, value: 35, sensorName: "Humidifier")
        let rooms = MediaBridgeClimateRooms.merging(climate, into: [
            room("Study", sensors: [thermometer]), room("Loft", sensors: [hygrometer]),
            room("Den", sensors: [thermometer, hygrometer])
        ], now: now)

        #expect(rooms[0].sensors.filter { $0.kind == .temperature }.map(\.sensorName) == ["Thermostat"])
        #expect(rooms[0].sensors.filter { $0.kind == .humidity }.map(\.sensorName) == ["HomePod (via Mac)"])
        #expect(rooms[1].sensors.filter { $0.kind == .humidity }.map(\.sensorName) == ["Humidifier"])
        #expect(rooms[1].sensors.filter { $0.kind == .temperature }.map(\.sensorName) == ["HomePod (via Mac)"])
        #expect(rooms[2].sensors.map(\.sensorName) == ["Thermostat", "Humidifier"])
    }

    @Test func homePodHumidityFillsInUntilTheRoomsSensorReportsAgain() {
        let climate = [MediaBridgeClimate(roomName: "Loft", temperature: 20, humidity: 40,
                                          readAt: now.timeIntervalSince1970)]
        let temperature = SensorReading(id: "t", kind: .temperature, value: 22, sensorName: "Thermostat")
        var humidity = SensorReading(id: "h", kind: .humidity, value: 35, sensorName: "Purifier",
                                     accessoryReachable: false)

        func displayedReadings(_ humidity: SensorReading) -> RoomReadings {
            let loft = room("Loft", sensors: [temperature, humidity])
            let merged = MediaBridgeClimateRooms.adding(climate, to: loft, among: [loft], now: now)
            #expect(merged.sensors.contains(humidity))
            return RoomReadings(readings: RoomArrangement.chips(merged.sensors), purifiers: [], compact: false)
        }

        let offline = displayedReadings(humidity)
        #expect(offline.large == temperature)
        #expect(offline.small.map(\.value) == [40])
        #expect(offline.small.map(\.sensorName) == [MediaBridgeClimateRooms.source])

        humidity.accessoryReachable = true
        humidity.value = nil
        #expect(displayedReadings(humidity).small.map(\.sensorName) == [MediaBridgeClimateRooms.source])

        humidity.value = 36
        #expect(displayedReadings(humidity).small == [humidity])
    }

    // A6: a reading more than 15 minutes old is gone.
    @Test func readingsOlderThanFifteenMinutesAreDropped() {
        let read = now.timeIntervalSince1970
        let climate = [MediaBridgeClimate(roomName: "Loft", temperature: 20, humidity: 40, readAt: read)]
        let rooms = [room("Loft")]
        #expect(MediaBridgeClimateRooms.merging(climate, into: rooms, now: now.addingTimeInterval(15 * 60))[0]
            .sensors.count == 2)
        #expect(MediaBridgeClimateRooms.merging(climate, into: rooms, now: now.addingTimeInterval(15 * 60 + 1))[0]
            .sensors.isEmpty)
        #expect(MediaBridgeClimateRooms.fresh(climate, at: now.addingTimeInterval(15 * 60 + 1)).isEmpty)
        #expect(MediaBridgeClimateRooms.nextExpiry(of: climate) == now.addingTimeInterval(15 * 60))
        // A clock far ahead of the Mac's doesn't keep a reading forever either.
        #expect(MediaBridgeClimateRooms.fresh(climate, at: now.addingTimeInterval(-(15 * 60 + 1))).isEmpty)
    }

    // F20: the Mac's bridge saves readings under this key, so a day's log can be matched to its room.
    // `test_room_keys_match_home_app` in Tools/MediaBridge has the same value.
    @Test func theSavedRoomKeyMatchesTheBridges() {
        #expect(UsageID.room("Garden Room") == "VvHLDftSAD0")
    }

    // A HomePod value out of range (a newer bridge's mistake) is left out, as on the Mac.
    @Test func outOfRangeValuesAreLeftOut() {
        let climate = [MediaBridgeClimate(roomName: "Loft", temperature: 75, humidity: 120,
                                          readAt: now.timeIntervalSince1970)]
        #expect(MediaBridgeClimateRooms.merging(climate, into: [room("Loft")], now: now)[0].sensors.isEmpty)
    }
}
#endif
