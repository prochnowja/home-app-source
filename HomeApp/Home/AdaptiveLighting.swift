import Foundation
import HomeKit

/// Adaptive Lighting (14, decision 3). HomeKit has no public API for it, so it's found by the
/// HAP characteristics Apple Home uses: Characteristic Value Transition Control (0x143),
/// Supported Characteristic Value Transition Configuration (0x144), and Characteristic Value
/// Active Transition Count (0x24B, more than 0 while a transition runs). Any color or white
/// write ends it, as in Home. Turning it on is one write of a TLV8 transition to 0x143, built from
/// the light's own 0x144 (its characteristics' HAP instance IDs); it's unproven, so it runs only
/// from Setup's "Test Adaptive" until it works on real lights.
nonisolated enum AdaptiveLighting {
    static let transitionControlType = "00000143-0000-1000-8000-0026BB765291"
    static let supportedConfigurationType = "00000144-0000-1000-8000-0026BB765291"
    static let activeTransitionCountType = "0000024B-0000-1000-8000-0026BB765291"

    struct Characteristics {
        var control: HMCharacteristic?
        var supported: HMCharacteristic?
        var activeCount: HMCharacteristic?

        var isSupported: Bool { control != nil && supported != nil }
    }

    static func characteristics(in service: HMService) -> Characteristics {
        func find(_ type: String) -> HMCharacteristic? {
            service.characteristics.first { $0.characteristicType.caseInsensitiveCompare(type) == .orderedSame }
        }
        return Characteristics(control: find(transitionControlType), supported: find(supportedConfigurationType),
                               activeCount: find(activeTransitionCountType))
    }

    // MARK: TLV8

    struct TLV: Equatable {
        var type: UInt8
        var value: Data
    }

    /// Decodes TLV8, joining a value split across consecutive items of the same type (HAP's
    /// fragments). A 0-length 0x00 item separates list entries and is kept.
    static func decode(_ data: Data) -> [TLV]? {
        var items: [TLV] = []
        var index = data.startIndex
        var lastWasFragment = false
        while index < data.endIndex {
            guard data.endIndex - index >= 2 else { return nil }
            let type = data[index], length = Int(data[index + 1])
            let start = index + 2
            guard data.endIndex - start >= length else { return nil }
            let value = data[start..<start + length]
            if lastWasFragment, let last = items.last, last.type == type {
                items[items.count - 1].value.append(value)
            } else {
                items.append(TLV(type: type, value: Data(value)))
            }
            lastWasFragment = length == 255
            index = start + length
        }
        return items
    }

    static func encode(_ items: [TLV]) -> Data {
        var data = Data()
        for item in items {
            if item.value.isEmpty {
                data.append(contentsOf: [item.type, 0])
                continue
            }
            var rest = item.value[...]
            while !rest.isEmpty {
                let chunk = rest.prefix(255)
                data.append(contentsOf: [item.type, UInt8(chunk.count)])
                data.append(contentsOf: chunk)
                rest = rest.dropFirst(chunk.count)
            }
        }
        return data
    }

    /// A list's entries of one type, with the 0x00 separators between them.
    static func list(_ type: UInt8, _ values: [Data]) -> [TLV] {
        values.enumerated().flatMap { index, value in
            (index == 0 ? [] : [TLV(type: 0, value: Data())]) + [TLV(type: type, value: value)]
        }
    }

    static func uint(_ value: UInt64, bytes: Int) -> Data {
        Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) })
    }

    /// The fewest little-endian bytes (1, 2, 4 or 8) that hold the value.
    static func variableUInt(_ value: UInt64) -> Data {
        let bytes = value <= 0xFF ? 1 : value <= 0xFFFF ? 2 : value <= 0xFFFF_FFFF ? 4 : 8
        return uint(value, bytes: bytes)
    }

    static func readUInt(_ data: Data) -> UInt64 {
        data.prefix(8).enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
    }

    static func float(_ value: Float) -> Data {
        uint(UInt64(value.bitPattern), bytes: 4)
    }

    // MARK: The light's configuration (0x144)

    enum TransitionType: UInt8 { case brightness = 1, colorTemperature = 2 }

    /// The HAP instance IDs 0x144 names for brightness and color temperature.
    static func instanceIDs(supported data: Data) -> [TransitionType: UInt64] {
        var ids: [TransitionType: UInt64] = [:]
        for entry in decode(data) ?? [] where entry.type == 0x01 {
            let fields = decode(entry.value) ?? []
            guard let iid = fields.first(where: { $0.type == 0x01 })?.value,
                  let raw = fields.first(where: { $0.type == 0x02 })?.value.first,
                  let type = TransitionType(rawValue: raw) else { continue }
            ids[type] = readUInt(iid)
        }
        return ids
    }

    // MARK: The transition write (0x143)

    /// One day of whites (mireds) from `start`, an hour apart: warmest at night, coolest at
    /// midday, inside the light's range. Brightness doesn't shift it (adjustment factor 0).
    static func dayCurve(warmest: Double, coolest: Double) -> [(offsetHours: Int, mireds: Float)] {
        (0...24).map { hour in
            let daylight = max(0, sin(Double.pi * (Double(hour) - 6) / 14))
            return (hour, Float(warmest - (warmest - coolest) * daylight))
        }
    }

    /// The write that starts a transition on the color temperature, following brightness.
    static func transitionRequest(temperatureIID: UInt64, brightnessIID: UInt64, warmest: Double, coolest: Double,
                                  start: Date, transitionID: UUID = UUID(), sessionID: UInt64 = .random(in: 1...UInt64.max)) -> Data {
        let uuid = transitionID.uuid
        let idBytes = Data([uuid.0, uuid.1, uuid.2, uuid.3, uuid.4, uuid.5, uuid.6, uuid.7,
                            uuid.8, uuid.9, uuid.10, uuid.11, uuid.12, uuid.13, uuid.14, uuid.15])
        let startMilliseconds = UInt64(max(0, start.timeIntervalSinceReferenceDate * 1000))
        let parameters = encode([
            TLV(type: 0x01, value: idBytes),
            TLV(type: 0x02, value: uint(startMilliseconds, bytes: 8)),
            TLV(type: 0x03, value: uint(sessionID, bytes: 8)),
        ])
        var previous = 0
        let entries = dayCurve(warmest: warmest, coolest: coolest).map { point -> Data in
            let offset = UInt64(point.offsetHours - previous) * 3_600_000
            previous = point.offsetHours
            return encode([
                TLV(type: 0x01, value: float(0)),
                TLV(type: 0x02, value: float(point.mireds)),
                TLV(type: 0x03, value: variableUInt(offset)),
            ])
        }
        let curve = encode(list(0x01, entries) + [
            TLV(type: 0x02, value: variableUInt(brightnessIID)),
            TLV(type: 0x03, value: encode([TLV(type: 0x01, value: uint(10, bytes: 4)), TLV(type: 0x02, value: uint(100, bytes: 4))])),
        ])
        let configuration = encode([
            TLV(type: 0x01, value: variableUInt(temperatureIID)),
            TLV(type: 0x02, value: parameters),
            TLV(type: 0x03, value: Data([1])),
            TLV(type: 0x05, value: curve),
            TLV(type: 0x06, value: uint(60_000, bytes: 2)),
            TLV(type: 0x08, value: uint(600_000, bytes: 4)),
        ])
        return encode([TLV(type: 0x02, value: encode([TLV(type: 0x01, value: configuration)]))])
    }

    /// A TLV8 characteristic's value as HomeKit gives it: Data, or base64 text.
    static func data(_ value: Any?) -> Data? {
        switch value {
        case let data as Data: data
        case let text as String: Data(base64Encoded: text)
        default: nil
        }
    }
}

extension HomeKitStore {
    /// Setup's "Test Adaptive" (14): finds the light's Adaptive Lighting characteristics, reads
    /// its configuration, writes one day's transition, and reads the active count back. Returns
    /// what happened, a line per step, with no names or IDs from the home.
    func testAdaptive(channelID: String, roomID: String?) async -> String {
        guard let home, let service = home.accessories.flatMap(\.services).first(where: { $0.uniqueIdentifier.uuidString == channelID })
        else { return String(localized: "Light not found.") }
        if let roomID, (service.accessory?.room ?? home.roomForEntireHome()).uniqueIdentifier.uuidString != roomID {
            return String(localized: "Light not in this room.")
        }
        var lines: [String] = []
        let found = AdaptiveLighting.characteristics(in: service)
        lines.append("0x143 control: \(found.control == nil ? "missing" : "found")")
        lines.append("0x144 supported: \(found.supported == nil ? "missing" : "found")")
        lines.append("0x24B count: \(found.activeCount == nil ? "missing" : "found")")
        guard let control = found.control, let supported = found.supported else {
            lines.append("Result: HomeKit doesn't show Adaptive Lighting to this app.")
            return lines.joined(separator: "\n")
        }
        func count() async -> String {
            guard let field = found.activeCount else { return "n/a" }
            do { try await field.readValue() } catch { return "read failed (\(error.localizedDescription))" }
            return Self.number(field.value).map { "\(Int($0))" } ?? "no value"
        }
        lines.append("Count before: \(await count())")
        do { try await supported.readValue() } catch {
            lines.append("Reading 0x144 failed: \(error.localizedDescription)")
            return lines.joined(separator: "\n")
        }
        guard let configuration = AdaptiveLighting.data(supported.value) else {
            lines.append("0x144 value isn't TLV8 data (\(type(of: supported.value)))")
            return lines.joined(separator: "\n")
        }
        let ids = AdaptiveLighting.instanceIDs(supported: configuration)
        lines.append("0x144: \(configuration.count) bytes, brightness \(ids[.brightness].map(String.init) ?? "none"), temperature \(ids[.colorTemperature].map(String.init) ?? "none")")
        guard let temperatureIID = ids[.colorTemperature], let brightnessIID = ids[.brightness],
              let temperature = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeColorTemperature })
        else {
            lines.append("Result: no color temperature or brightness in its configuration.")
            return lines.joined(separator: "\n")
        }
        let warmest = temperature.metadata?.maximumValue?.doubleValue ?? 400
        let coolest = temperature.metadata?.minimumValue?.doubleValue ?? 153
        let request = AdaptiveLighting.transitionRequest(temperatureIID: temperatureIID, brightnessIID: brightnessIID,
                                                         warmest: min(warmest, 454), coolest: max(coolest, 153),
                                                         start: Calendar.current.startOfDay(for: .now))
        do {
            try await control.writeValue(request)
            lines.append("Write: accepted (\(request.count) bytes)")
            if let response = AdaptiveLighting.data(control.value) { lines.append("Response: \(response.count) bytes") }
        } catch {
            lines.append("Write: failed (\(error.localizedDescription))")
        }
        try? await Task.sleep(for: .seconds(2))
        let after = await count()
        lines.append("Count after: \(after)")
        lines.append((Int(after) ?? 0) > 0 ? "Result: Adaptive Lighting is on." : "Result: not turned on.")
        Log.debug("test adaptive: \(lines.last ?? "")")
        rebuild()
        return lines.joined(separator: "\n")
    }
}
