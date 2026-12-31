import Foundation

/// A made-up wall lit by a group's strips (15), for the simulator, the screenshots and the
/// matcher's tests: each strip lights a soft patch, with its own strength and a cast from where
/// it sits (the left one under a low ceiling is brighter; the TV one has a lavender cast). Its
/// frames come out as the camera's would, clipped at 1.
nonisolated struct VirtualWall: Sendable {
    struct Strip: Sendable {
        var id: String
        var center: SpotPoint
        /// The patch's size, 0–1 of the frame, across and down.
        var radius: (x: Double, y: Double)
        /// How strongly it lights the wall.
        var gain: Double
        /// What the wall and the strip do to its color, per channel.
        var cast: LinearRGB
    }

    var strips: [Strip]
    var ambient: LinearRGB
    var settings: [String: LightSetting]

    /// The light a strip gives at its setting, before the wall.
    static func emitted(_ setting: LightSetting) -> LinearRGB {
        guard setting.isOn else { return .zero }
        let color: LinearRGB = switch setting.color {
        case let .color(hue, saturation): LinearRGB(encoded: RGB(hue: hue, saturation: saturation))
        case .white(let kelvin): LinearRGB(encoded: RGB(kelvin: kelvin))
        case .adaptive, nil: LinearRGB(encoded: RGB(kelvin: 2700))
        }
        return color.scaled(Double(setting.level ?? 100) / 100)
    }

    func frame(columns: Int = LightMatcher.columns, rows: Int = LightMatcher.rows) -> WallFrame {
        var frame = WallFrame(columns: columns, rows: rows, fill: ambient)
        for strip in strips {
            guard let setting = settings[strip.id] else { continue }
            let light = Self.emitted(setting) * strip.cast
            guard light.sum > 0 else { continue }
            for row in 0..<rows {
                for column in 0..<columns {
                    let dx = ((Double(column) + 0.5) / Double(columns) - strip.center.x) / strip.radius.x
                    let dy = ((Double(row) + 0.5) / Double(rows) - strip.center.y) / strip.radius.y
                    let falloff = exp(-(dx * dx + dy * dy) / 2)
                    frame[column, row] = frame[column, row] + light.scaled(strip.gain * falloff)
                }
            }
        }
        frame.pixels = frame.pixels.map { LinearRGB(r: min($0.r, 1), g: min($0.g, 1), b: min($0.b, 1)) }
        return frame
    }

    // MARK: The sample shelf

    static let leftID = "virtual-left", tvID = "virtual-tv", rightID = "virtual-right"

    /// Three strips like the mockup's: Left Shelf (white and color, brighter under the low
    /// ceiling), TV Strip (color only, a lavender cast) and Right Shelf (white and color, the
    /// one that looks right).
    static func sampleMembers() -> [MatchMember] {
        [
            MatchMember(id: leftID, name: "Left Shelf",
                        color: LightColor(supportsColor: true, whiteRange: 2000...6500, kelvin: 2700, mode: .white), hasLevel: true),
            MatchMember(id: tvID, name: "TV Strip",
                        color: LightColor(supportsColor: true, whiteRange: nil, hue: 32, saturation: 45, mode: .color), hasLevel: true),
            MatchMember(id: rightID, name: "Right Shelf",
                        color: LightColor(supportsColor: true, whiteRange: 2000...6500, kelvin: 2700, mode: .white), hasLevel: true),
        ]
    }

    static func sample() -> VirtualWall {
        VirtualWall(
            strips: [
                Strip(id: leftID, center: SpotPoint(x: 0.2, y: 0.3), radius: (0.13, 0.13), gain: 0.62,
                      cast: LinearRGB(r: 1.0, g: 0.97, b: 0.9)),
                Strip(id: tvID, center: SpotPoint(x: 0.5, y: 0.42), radius: (0.13, 0.15), gain: 0.42,
                      cast: LinearRGB(r: 0.9, g: 0.78, b: 1.35)),
                Strip(id: rightID, center: SpotPoint(x: 0.8, y: 0.24), radius: (0.12, 0.12), gain: 0.45,
                      cast: LinearRGB(r: 1.0, g: 1.0, b: 1.0)),
            ],
            ambient: LinearRGB(r: 0.035, g: 0.032, b: 0.028),
            settings: [
                leftID: LightSetting(isOn: true, level: 100, color: .white(kelvin: 2700)),
                tvID: LightSetting(isOn: true, level: 100, color: .color(hue: 32, saturation: 45)),
                rightID: LightSetting(isOn: true, level: 100, color: .white(kelvin: 2700)),
            ])
    }
}
