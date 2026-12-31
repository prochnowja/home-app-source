import Foundation

/// What the room card's readings tile and its purifier badge show (19 - Room Readings Tile): the
/// readings tile beside the scene selector, with one reading large and up to two small beside it,
/// and the air quality as a badge on the purifier's squircle, or in the tile when there's no
/// purifier to carry it.
nonisolated struct RoomReadings: Equatable {
    /// How the air quality colors its badge or its word: amber for Fair, red for Inferior and Poor
    /// (the same colors as the purifier popover's air chip).
    enum AirTier: Equatable { case fair, poor }

    /// The air quality on a purifier's squircle.
    struct Badge: Equatable {
        /// The purifier row (`Device.id`) that carries it.
        var deviceID: String
        var word: String
        var tier: AirTier
    }

    /// The tile's large reading: the temperature, else the humidity, else whatever comes first.
    var large: SensorReading?
    /// Small beside it: the humidity, then the light level (or the air quality, without a purifier).
    var small: [SensorReading]
    /// Every reading, in the order the popover and VoiceOver list them.
    var all: [SensorReading]
    var badge: Badge?

    /// Whether the room shows a tile at all (A7).
    var showsTile: Bool { large != nil }

    /// - Parameters:
    ///   - readings: the room's readings with a value, presence left out.
    ///   - purifiers: the purifier squircles on the card, in their order.
    ///   - compact: the narrowest card (290pt column): the tile shows only its large reading (A3).
    init(readings: [SensorReading], purifiers: [Device], compact: Bool) {
        let sorted = readings.filter { !$0.kind.isPresence && $0.value != nil }
            .enumerated()
            .sorted { (Self.order($0.element.kind), $0.offset) < (Self.order($1.element.kind), $1.offset) }
            .map(\.element)
        all = sorted

        let (temperature, humidity) = Self.pair(sorted)
        let light = sorted.first { $0.kind == .lightLevel }
        let air = Self.air(sorted)
        let carrier = air.flatMap { Self.carrier(for: $0, among: purifiers) }

        if let air, let carrier, let tier = Self.tier(air), let word = PurifierLogic.airQualityName(Int(air.value ?? 0)) {
            badge = Badge(deviceID: carrier.id, word: word, tier: tier)
        } else {
            badge = nil
        }
        // Without a purifier squircle, a known air quality takes the light level's place (A5).
        let third = carrier == nil && air.map(Self.isKnown) == true ? air : light
        let items = [temperature, humidity, third].compactMap { $0 }
        large = items.first
        small = compact ? [] : Array(items.dropFirst())
    }

    /// The temperature and humidity the tile shows: a pair from the same accessory if there is one
    /// (A2), else the first of each.
    static func pair(_ readings: [SensorReading]) -> (temperature: SensorReading?, humidity: SensorReading?) {
        let temperatures = readings.filter { $0.kind == .temperature }
        let humidities = readings.filter { $0.kind == .humidity }
        for humidity in humidities {
            guard let accessory = humidity.accessoryID else { continue }
            if let temperature = temperatures.first(where: { $0.accessoryID == accessory }) {
                return (temperature, humidity)
            }
        }
        return (temperatures.first, humidities.first)
    }

    /// The room's air quality reading: a known one first.
    static func air(_ readings: [SensorReading]) -> SensorReading? {
        let air = readings.filter { $0.kind == .airQuality }
        return air.first(where: isKnown) ?? air.first
    }

    /// The purifier that carries the badge: the one whose accessory reports the reading, else the
    /// first (A4).
    static func carrier(for air: SensorReading, among purifiers: [Device]) -> Device? {
        let purifiers = purifiers.filter { $0.kind == .purifier }
        return purifiers.first { air.accessoryID != nil && FanLight.accessoryID($0) == air.accessoryID } ?? purifiers.first
    }

    /// Fair is amber, Inferior and Poor red; Excellent, Good and unknown have no badge (A4).
    static func tier(_ air: SensorReading) -> AirTier? {
        guard air.kind == .airQuality, let value = air.value else { return nil }
        return switch Int(value) {
        case 3: .fair
        case 4, 5: .poor
        default: nil
        }
    }

    static func isKnown(_ air: SensorReading) -> Bool {
        guard let value = air.value else { return false }
        return (1...5).contains(Int(value))
    }

    /// The narrowest card: a header this narrow (a 290pt card's 266pt) shows only the temperature.
    static func isCompact(headerWidth: CGFloat) -> Bool {
        headerWidth > 0 && headerWidth < 300
    }

    /// The room name's minimum height: a full tap target when nothing's under it, as before the tile (A7).
    static func titleMinHeight(hasLine: Bool) -> CGFloat {
        hasLine ? 24 : 44
    }

    private static func order(_ kind: SensorReading.Kind) -> Int {
        switch kind {
        case .temperature: 0
        case .humidity: 1
        case .airQuality: 2
        case .lightLevel: 3
        case .occupancy: 4
        case .motion: 5
        }
    }
}
