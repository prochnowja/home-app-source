import Foundation
import Testing
@testable import HomeApp

/// 19 - Room Readings Tile: which temperature the tile shows (A2), the narrowest card (A3), the
/// air quality badge on the purifier (A4), the air word in the tile without a purifier (A5), and
/// no tile without readings (A7). Made-up sensors and the sample home only.
@MainActor
struct RoomReadingsTests {
    private func reading(_ id: String, _ kind: SensorReading.Kind, _ value: Double?, accessory: String? = nil) -> SensorReading {
        SensorReading(id: id, kind: kind, value: value, sensorName: id, updated: nil, accessoryID: accessory)
    }

    private func purifier(_ id: String) -> Device {
        Device(id: id, name: id, kind: .purifier, reachable: true, unreachableSince: nil,
               channels: [Channel(id: id + "-c", name: id, isOn: true, level: 25)])
    }

    // MARK: A1 Contents

    @Test func theTileShowsTemperatureLargeWithHumidityAndLightBeside() {
        let summary = RoomReadings(readings: [
            reading("lux", .lightLevel, 99, accessory: "motion"),
            reading("hum", .humidity, 55, accessory: "climate"),
            reading("temp", .temperature, 17, accessory: "climate"),
        ], purifiers: [], compact: false)
        #expect(summary.showsTile)
        #expect(summary.large?.id == "temp")
        #expect(summary.small.map(\.id) == ["hum", "lux"])
        #expect(summary.all.map(\.id) == ["temp", "hum", "lux"], "the popover lists every reading")
    }

    @Test func withoutATemperatureHumidityTakesTheLargeSlot() {
        let summary = RoomReadings(readings: [reading("lux", .lightLevel, 3), reading("hum", .humidity, 41)],
                                   purifiers: [], compact: false)
        #expect(summary.large?.id == "hum")
        #expect(summary.small.map(\.id) == ["lux"])
    }

    // MARK: A2 Two temperature sensors

    @Test func twoTemperaturesShowTheOnePairedWithHumidity() {
        // The thermostat sorts first, but the climate sensor reports the humidity too.
        let summary = RoomReadings(readings: [
            reading("thermostat", .temperature, 18, accessory: "thermostat"),
            reading("climate-temp", .temperature, 17, accessory: "climate"),
            reading("climate-hum", .humidity, 55, accessory: "climate"),
        ], purifiers: [], compact: false)
        #expect(summary.large?.id == "climate-temp")
        #expect(summary.small.map(\.id) == ["climate-hum"])
        #expect(summary.all.filter { $0.kind == .temperature }.count == 2, "the other stays in the popover")
    }

    @Test func withNoPairTheFirstTemperatureShows() {
        let summary = RoomReadings(readings: [
            reading("a", .temperature, 18, accessory: "a"),
            reading("b", .temperature, 17, accessory: "b"),
            reading("hum", .humidity, 55, accessory: "c"),
        ], purifiers: [], compact: false)
        #expect(summary.large?.id == "a")
        let unpaired = RoomReadings.pair([reading("a", .temperature, 18), reading("b", .temperature, 17)])
        #expect(unpaired.temperature?.id == "a")
        #expect(unpaired.humidity == nil)
    }

    // MARK: A3 Narrowest card

    @Test func theNarrowestCardShowsOnlyTheTemperature() {
        let readings = [reading("temp", .temperature, 22), reading("hum", .humidity, 42), reading("lux", .lightLevel, 16)]
        let compact = RoomReadings(readings: readings, purifiers: [], compact: true)
        #expect(compact.large?.id == "temp")
        #expect(compact.small.isEmpty)
        #expect(compact.all.count == 3, "the popover still has every reading")
        // A 290pt card's header is 266pt wide (12pt insets); an iPhone's or a wider column's isn't compact.
        let inset = RoomShortcutSizing.cardInset
        #expect(RoomReadings.isCompact(headerWidth: 290 - 2 * inset))
        #expect(!RoomReadings.isCompact(headerWidth: 375 - 2 * 18 - 2 * inset))
        #expect(!RoomReadings.isCompact(headerWidth: 0), "not before the header is measured")
    }

    // MARK: A4 Air quality badge

    @Test(arguments: [(3.0, RoomReadings.AirTier.fair, "Fair"), (4, .poor, "Inferior"), (5, .poor, "Poor")])
    func fairOrWorseBadgesThePurifier(value: Double, tier: RoomReadings.AirTier, word: String) {
        let summary = RoomReadings(readings: [reading("air", .airQuality, value, accessory: "p"), reading("lux", .lightLevel, 3)],
                                   purifiers: [purifier("p")], compact: false)
        #expect(summary.badge == RoomReadings.Badge(deviceID: "p", word: word, tier: tier))
        #expect(summary.large?.id == "lux", "the air stays out of the tile; light keeps its place")
        #expect(!summary.small.contains { $0.kind == .airQuality })
    }

    @Test(arguments: [0.0, 1, 2])
    func goodOrUnknownAirHasNoBadge(value: Double) {
        let summary = RoomReadings(readings: [reading("air", .airQuality, value, accessory: "p"), reading("t", .temperature, 20)],
                                   purifiers: [purifier("p")], compact: false)
        #expect(summary.badge == nil)
        #expect(summary.small.isEmpty, "nor the tile: the purifier carries it")
    }

    @Test func theBadgeGoesOnThePurifierThatMeasuresTheAir() {
        let air = reading("air", .airQuality, 5, accessory: "second")
        #expect(RoomReadings(readings: [air], purifiers: [purifier("first"), purifier("second")], compact: false)
            .badge?.deviceID == "second")
        // A fan-service row ("<accessory>-air") is the same accessory.
        #expect(RoomReadings.carrier(for: air, among: [purifier("first"), purifier("second" + FanLight.airSuffix)])?.id
            == "second" + FanLight.airSuffix)
        // A separate air sensor: the first purifier.
        let sensor = reading("air", .airQuality, 5, accessory: "sensor")
        #expect(RoomReadings(readings: [sensor], purifiers: [purifier("first"), purifier("second")], compact: false)
            .badge?.deviceID == "first")
    }

    @Test func onlyPurifiersCarryTheBadge() {
        let fan = Device(id: "fan", name: "Fan", kind: .fan, reachable: true, unreachableSince: nil,
                         channels: [Channel(id: "fan-c", name: "Fan", isOn: true, level: 50)])
        let summary = RoomReadings(readings: [reading("air", .airQuality, 5, accessory: "fan")], purifiers: [fan],
                                   compact: false)
        #expect(summary.badge == nil)
        #expect(summary.large?.kind == .airQuality, "no purifier squircle: the tile shows it")
    }

    @Test func theSamplePurifierShowsItsBadgeOnlyWhenTheAirIsFairOrWorse() {
        // The sample Bedroom: Excellent air, so no badge; the purifier's accessory reports it.
        let room = SampleHomeStore.bedroom()
        let arranged = RoomArrangement.arrange(room, RoomChoices())
        let readings = arranged.sensors.filter { !$0.kind.isPresence && $0.value != nil }
        let summary = RoomReadings(readings: readings, purifiers: DeviceInventory.shortcuts(in: arranged), compact: false)
        #expect(summary.badge == nil)
        let air = readings.first { $0.kind == .airQuality }
        let carrier = air.flatMap { RoomReadings.carrier(for: $0, among: DeviceInventory.shortcuts(in: arranged)) }
        #expect(carrier?.name == "Purifier")
    }

    // MARK: A5 No purifier: the air word in the tile

    @Test func withoutAPurifierTheAirWordTakesTheLightsPlace() {
        let summary = RoomReadings(readings: [
            reading("temp", .temperature, 20), reading("hum", .humidity, 41),
            reading("air", .airQuality, 3), reading("lux", .lightLevel, 3),
        ], purifiers: [], compact: false)
        #expect(summary.small.map(\.id) == ["hum", "air"])
        #expect(summary.badge == nil)
        #expect(summary.all.contains { $0.id == "lux" }, "light moves to the popover")
        #expect(RoomReadings.tier(summary.small[1]) == .fair, "colored as the badge would be")
    }

    @Test func anUnknownAirQualityLeavesTheLightInTheTile() {
        let summary = RoomReadings(readings: [reading("temp", .temperature, 20), reading("air", .airQuality, 0),
                                              reading("lux", .lightLevel, 3)], purifiers: [], compact: false)
        #expect(summary.small.map(\.id) == ["lux"])
    }

    // MARK: A7 No readings

    @Test func aRoomWithNoReadingsHasNoTile() {
        let none = RoomReadings(readings: [], purifiers: [purifier("p")], compact: false)
        #expect(!none.showsTile)
        #expect(none.badge == nil)
        // Presence and readings without a value don't count.
        let presence = RoomReadings(readings: [reading("occ", .occupancy, 1), reading("temp", .temperature, nil)],
                                    purifiers: [], compact: false)
        #expect(!presence.showsTile)
        // The sample Hall has none.
        let hall = SampleHomeStore.otherRooms().first { $0.name == "Hall" }
        #expect(hall.map { RoomReadings(readings: $0.sensors, purifiers: [], compact: false).showsTile } == false)
    }

    @Test func theNameKeepsTheHeightItHadWithoutReadings() {
        // Before 19: 44 without presence or readings, 24 with presence. A room with no readings
        // keeps both, so its header height doesn't change.
        #expect(RoomReadings.titleMinHeight(hasLine: false) == 44)
        #expect(RoomReadings.titleMinHeight(hasLine: true) == 24)
    }
}
