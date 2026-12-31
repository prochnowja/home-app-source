import SwiftUI

extension SensorReading.Kind {
    var name: String {
        switch self {
        case .occupancy: String(localized: "Occupancy")
        case .motion: String(localized: "Motion")
        case .temperature: String(localized: "Temperature")
        case .humidity: String(localized: "Humidity")
        case .airQuality: String(localized: "Air Quality")
        case .lightLevel: String(localized: "Light Level")
        }
    }
}

struct SensorReadingDetails: View {
    let readings: [SensorReading]
    var store: (any HomeStore)?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(readings) { reading in
                readingDetail(reading)
            }
        }
    }

    private func readingDetail(_ reading: SensorReading) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(reading.text)
                .font(.title2.weight(.semibold))
            if reading.kind == .airQuality, let pm25 = reading.pm25 {
                Text("PM2.5 \(pm25.formatted(.number.precision(.fractionLength(0)))) µg/m³")
                    .font(.headline)
                    .monospacedDigit()
            }
            Text("\(reading.kindName) · \(reading.sensorName)")
                .foregroundStyle(.secondary)
            if let updated = reading.updated {
                Text("Updated \(updated, format: .dateTime.hour().minute())")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let accessory = reading.accessorySettings(in: readings, store: store) {
                AccessorySettingsButton(accessory: accessory)
            }
        }
    }
}

extension SensorReading {
    var isOccupancyActive: Bool {
        (kind == .occupancy || kind == .motion) && (value ?? 0) != 0
    }

    nonisolated var text: String {
        guard let value else { return "–" }
        switch kind {
        case .occupancy: return value != 0 ? String(localized: "Occupied") : String(localized: "Vacant")
        case .motion: return value != 0 ? String(localized: "Motion") : String(localized: "No Motion")
        case .temperature:
            return Measurement(value: value, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
        case .humidity: return (value / 100).formatted(.percent.precision(.fractionLength(0)))
        case .airQuality:
            // HMCharacteristicValueAirQuality: 0 unknown, 1 excellent … 5 poor.
            return switch Int(value) {
            case 1: String(localized: "Excellent")
            case 2: String(localized: "Good")
            case 3: String(localized: "Fair")
            case 4: String(localized: "Inferior")
            case 5: String(localized: "Poor")
            default: String(localized: "Unknown")
            }
        case .lightLevel: return "\(value.formatted(.number.precision(.fractionLength(0)))) lux"
        }
    }

    var kindName: String { kind.name }

    var systemImage: String {
        switch kind {
        case .occupancy: "figure.stand"
        case .motion: "figure.walk.motion"
        case .temperature: "thermometer.medium"
        case .humidity: "humidity.fill"
        case .airQuality: "aqi.medium"
        case .lightLevel: "sun.max.fill"
        }
    }
}
