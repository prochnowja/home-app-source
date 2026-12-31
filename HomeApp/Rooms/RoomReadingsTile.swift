import SwiftUI

/// The room's readings beside the scene selector (19, B2 "big temperature"): a 52pt tile with the
/// squircle's corner, the temperature large and the humidity and light level small beside it.
/// A tap opens thermostat controls when available, or the sensor readings and their sources.
struct RoomReadingsTile: View {
    let roomName: String
    let readings: RoomReadings
    let thermostats: [RoomThermostat]
    let store: any HomeStore

    @State private var selectedThermostatID: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var thermostat: RoomThermostat? {
        thermostats.first { $0.id == selectedThermostatID } ?? thermostats.first
    }

    private var roomTemperature: SensorReading? {
        readings.large.flatMap { $0.kind == .temperature ? $0 : nil }
    }

    @State private var showingDetails = false
    @ScaledMetric(relativeTo: .body) private var height = 52.0

    var body: some View {
        let size = min(height, 66)
        Button { showingDetails = true } label: {
            HStack(spacing: 7) {
                if let thermostat {
                    VStack(alignment: .leading, spacing: 1) {
                        if let value = roomTemperature?.value {
                            Text(RoomThermostat.temperature(value))
                                .font(.title3.weight(.semibold))
                        }
                        Text(thermostat.tileTarget)
                            .font(roomTemperature == nil ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                            .foregroundStyle(thermostat.activityColor)
                    }
                    .monospacedDigit()
                    .padding(.vertical, 3)
                } else if let large = readings.large {
                    HStack(spacing: 3) {
                        // The temperature needs no symbol; anything else in the large slot does.
                        if large.kind != .temperature {
                            Image(systemName: Self.symbol(large.kind))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Self.color(large) ?? .secondary)
                        }
                        Text(large.text)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Self.color(large) ?? .primary)
                    }
                }
                let secondaryReadings = thermostat != nil && roomTemperature == nil
                    ? [readings.large].compactMap { $0 } + readings.small : readings.small
                if (thermostat == nil || !typeSize.isAccessibilitySize), !secondaryReadings.isEmpty {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(secondaryReadings.prefix(2)) { reading in
                            HStack(spacing: 3) {
                                Image(systemName: Self.symbol(reading.kind))
                                    .foregroundStyle(Self.color(reading) ?? Color(uiColor: .tertiaryLabel))
                                Text(reading.text)
                                    .foregroundStyle(Self.color(reading) ?? .secondary)
                            }
                        }
                    }
                    .font(.caption2.weight(.medium))
                }
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minWidth: size, minHeight: size)
            .background(Theme.off, in: RoomShortcutShape())
            .contentShape(RoomShortcutShape())
        }
        .buttonStyle(RoomShortcutStyle { showingDetails = true })
        .accessibilityIdentifier(thermostat == nil ? "roomReadingsTile" : "roomTemperatureControl")
        .accessibilityLabel(thermostat == nil ? Text("Sensors in \(roomName)") : Text("Thermostat in \(roomName)"))
        .accessibilityValue(accessibilityReading)
        .accessibilityHint(thermostat == nil ? Text("Shows readings and sources") : Text("Shows thermostat controls and readings"))
        .popover(isPresented: $showingDetails) {
            if let thermostat {
                ThermostatPopover(thermostats: thermostats, thermostat: thermostat, selection: $selectedThermostatID,
                                  readings: readings.all, store: store)
            } else {
                ViewThatFits(in: .vertical) {
                    SensorReadingDetails(readings: readings.all, store: store)
                    ScrollView {
                        SensorReadingDetails(readings: readings.all, store: store)
                    }
                    .frame(height: 390)
                }
                .popoverContent()
            }
        }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if roomName == "Living Room", thermostat != nil, args.contains("-sampleHome"), args.contains("-sampleThermostat") {
                showingDetails = true
            }
        }
        #endif
    }

    private var accessibilityReading: String {
        guard let thermostat else {
            return readings.all.map { "\($0.kindName), \($0.text)" }.joined(separator: ", ")
        }
        var parts = [String]()
        if let current = roomTemperature?.value {
            parts.append(String(localized: "Room temperature \(RoomThermostat.temperature(current, spoken: true))"))
        }
        if thermostat.reachable, let mode = thermostat.mode, mode != .off { parts.append(mode.label) }
        parts.append(thermostat.status)
        if thermostat.reachable {
            parts += thermostat.visibleTargets.compactMap { target in
                thermostat.targets[target].map { "\(target.label) \(RoomThermostat.temperature($0.celsius, spoken: true))" }
            }
        }
        return parts.joined(separator: ", ")
    }

    /// The small symbols from the mockup: a drop for humidity, the sun for light, a leaf for air.
    static func symbol(_ kind: SensorReading.Kind) -> String {
        switch kind {
        case .humidity: "drop.fill"
        case .lightLevel: "sun.max"
        case .airQuality: "leaf.fill"
        case .temperature: "thermometer.medium"
        case .occupancy: "figure.stand"
        case .motion: "figure.walk.motion"
        }
    }

    /// The air word's color in the tile (A5), as on the purifier's badge; nil for anything else.
    static func color(_ reading: SensorReading) -> Color? {
        guard reading.kind == .airQuality else { return nil }
        return RoomReadings.tier(reading).map(\.color)
    }
}

extension RoomReadings.AirTier {
    /// The purifier popover's air chip colors: warning for Fair, over for Inferior and Poor.
    var color: Color {
        switch self {
        case .fair: Theme.warning
        case .poor: Theme.over
        }
    }
}

/// The air quality on a purifier's squircle (19, A4): a small capsule on its top-right corner, in
/// amber for Fair and red for Inferior or Poor, ringed in the card's color so it lifts off the
/// squircle, which keeps its own on/off look.
struct RoomAirBadge: View {
    let badge: RoomReadings.Badge

    var body: some View {
        Text(badge.word)
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.surface)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(badge.tier.color, in: .capsule)
            .padding(2)
            .background(Theme.surface, in: .capsule)
            .accessibilityHidden(true)
    }
}
