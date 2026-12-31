import Foundation

// 14 - Light Color: what a light can show, what it
// shows now, the fixed swatches, a group's fan-out, the status words and the row tint. Plain
// values, so the sample home and HomeKit fill the same screen and it's all testable.

/// A light's color: what it supports (from HomeKit's characteristics and their metadata) and its
/// current state. A channel without Hue + Saturation or Color Temperature has none (nil).
nonisolated struct LightColor: Equatable, Codable, Sendable {
    enum Mode: Codable, Sendable, Equatable { case color, white, adaptive }

    /// Hue and Saturation.
    var supportsColor: Bool
    /// Color Temperature, in kelvin, from its metadata (mireds); nil without one.
    var whiteRange: ClosedRange<Int>?
    /// Adaptive Lighting's transition characteristics are present (0x143 and 0x144).
    var supportsAdaptive = false

    /// 0–360.
    var hue: Double = 0
    /// 0–100.
    var saturation: Double = 0
    var kelvin: Int?
    var mode: Mode

    var supportsWhite: Bool { whiteRange != nil }
    /// More than one white, which makes a light a secondary one (`LightRole`).
    var isAdjustable: Bool { supportsColor || supportsWhite }

    /// The color it shows now: its hue for a color, its white's color for a white or Adaptive.
    var shownRGB: RGB {
        switch mode {
        case .color: RGB(hue: hue, saturation: saturation)
        case .white, .adaptive: RGB(kelvin: kelvin ?? 2700)
        }
    }

    /// The status words: "Red", "Warm White", "Adaptive".
    var label: String {
        switch mode {
        case .color: LightColor.name(hue: hue, saturation: saturation)
        case .white: LightColor.whiteName(kelvin ?? 2700)
        case .adaptive: String(localized: "Adaptive")
        }
    }

    /// The light's choice as one, to compare with a swatch.
    var choice: LightColorChoice {
        switch mode {
        case .color: .color(hue: hue, saturation: saturation)
        case .white: .white(kelvin: kelvin ?? 2700)
        case .adaptive: .adaptive
        }
    }

    // MARK: Reading HomeKit

    /// Kelvin from a Color Temperature value in mireds.
    static func kelvin(mireds: Double) -> Int? {
        guard mireds.isFinite, mireds > 0 else { return nil }
        return Int((1_000_000 / mireds).rounded())
    }

    /// Mireds to write for a white, inside the characteristic's own range.
    static func mireds(kelvin: Int, low: Double = 140, high: Double = 500) -> Int {
        let value = 1_000_000 / Double(max(kelvin, 1))
        return Int(min(max(value, low), high).rounded())
    }

    /// The kelvin range from Color Temperature's metadata (mireds); HAP's 140–500 when it has none.
    static func whiteRange(minimumMireds: Double?, maximumMireds: Double?) -> ClosedRange<Int>? {
        let low = minimumMireds ?? 140, high = maximumMireds ?? 500
        guard low > 0, high >= low, let warm = kelvin(mireds: high), let cool = kelvin(mireds: low) else { return nil }
        return warm...cool
    }

    /// HomeKit has no "which mode" characteristic. Adaptive when a transition is running; a light
    /// with only one kind is that kind; a light with both is White while its hue and saturation
    /// sit where its white puts them (bulbs report their white as a color too), else Color.
    static func inferMode(supportsColor: Bool, supportsWhite: Bool, hue: Double, saturation: Double,
                          kelvin: Int?, adaptiveOn: Bool) -> Mode {
        if adaptiveOn { return .adaptive }
        if !supportsColor { return .white }
        guard supportsWhite, let kelvin else { return .color }
        let white = RGB(kelvin: kelvin).hueSaturation
        if saturation < 5 { return .white }
        let hueGap = abs(((hue - white.hue).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
        return hueGap <= 15 && abs(saturation - white.saturation) <= 15 ? .white : .color
    }

    // MARK: Words

    /// A color's everyday name, "Soft" when it's pale.
    static func name(hue: Double, saturation: Double) -> String {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let name: String = switch h {
        case ..<15: String(localized: "Red")
        case ..<40: String(localized: "Orange")
        case ..<65: String(localized: "Yellow")
        case ..<160: String(localized: "Green")
        case ..<195: String(localized: "Teal")
        case ..<255: String(localized: "Blue")
        case ..<290: String(localized: "Purple")
        case ..<340: String(localized: "Pink")
        default: String(localized: "Red")
        }
        return saturation < 40 ? String(localized: "Soft \(name)") : name
    }

    static func whiteName(_ kelvin: Int) -> String {
        kelvin < 3000 ? String(localized: "Warm White")
            : kelvin < 4500 ? String(localized: "Neutral White") : String(localized: "Cool White")
    }

    /// "2700K", to the nearest 100.
    static func kelvinText(_ kelvin: Int) -> String {
        "\(Int((Double(kelvin) / 100).rounded()) * 100)K"
    }
}

/// What a swatch, the wheel or the bar asks a light to do.
nonisolated enum LightColorChoice: Equatable, Codable, Sendable {
    case color(hue: Double, saturation: Double)
    case white(kelvin: Int)
    case adaptive

    /// Close enough to count as the same swatch (HomeKit rounds what it stores).
    func matches(_ other: LightColorChoice) -> Bool {
        switch (self, other) {
        case let (.color(h1, s1), .color(h2, s2)):
            let gap = abs(((h1 - h2).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180)
            return gap <= 3 && abs(s1 - s2) <= 3
        case let (.white(k1), .white(k2)): return abs(k1 - k2) <= 50
        case (.adaptive, .adaptive): return true
        default: return false
        }
    }
}

// MARK: Swatches

/// The fixed favorites (no recents for now).
nonisolated enum LightSwatches {
    struct Swatch: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var choice: LightColorChoice
        var rgb: RGB
    }

    static let whites = [2200, 2700, 4000, 6500]
    static let colors: [(hue: Double, saturation: Double, name: String)] = [
        (0, 90, String(localized: "Red")), (28, 95, String(localized: "Orange")), (130, 70, String(localized: "Green")),
        (215, 85, String(localized: "Blue")), (275, 70, String(localized: "Purple")), (330, 60, String(localized: "Pink")),
    ]

    /// The whites inside the range, then the colors for a color light. Adaptive and More are
    /// added by the view.
    static func swatches(_ capability: LightColor) -> [Swatch] {
        var items: [Swatch] = []
        if let range = capability.whiteRange {
            for kelvin in whites where range.contains(kelvin) {
                items.append(Swatch(id: "k\(kelvin)", name: LightColor.kelvinText(kelvin), choice: .white(kelvin: kelvin),
                                    rgb: RGB(kelvin: kelvin)))
            }
        }
        if capability.supportsColor {
            for color in colors {
                items.append(Swatch(id: "c\(Int(color.hue))", name: color.name,
                                    choice: .color(hue: color.hue, saturation: color.saturation),
                                    rgb: RGB(hue: color.hue, saturation: color.saturation)))
            }
        }
        return items
    }
}

// MARK: Groups and devices

extension Device {
    /// The color capability of the row: one light's own, or for a group every member's together
    /// (color if any member has it, whites across their ranges, Adaptive if any has it). nil when
    /// no member can change color (the popover shows no swatches).
    var colorCapability: LightColor? {
        let colors = channels.compactMap(\.color)
        guard !colors.isEmpty else { return nil }
        if colors.count == 1 { return colors[0] }
        let ranges = colors.compactMap(\.whiteRange)
        let range = ranges.isEmpty ? nil : (ranges.map(\.lowerBound).min()!)...(ranges.map(\.upperBound).max()!)
        // The shared state when every capable member agrees, else the first's (no swatch is ringed).
        let first = colors[0]
        return LightColor(supportsColor: colors.contains(where: \.supportsColor), whiteRange: range,
                          supportsAdaptive: colors.contains(where: \.supportsAdaptive),
                          hue: first.hue, saturation: first.saturation, kelvin: first.kelvin, mode: first.mode)
    }

    /// What every capable member shows, when they all agree; nil when they differ.
    var sharedColorChoice: LightColorChoice? {
        let choices = channels.compactMap(\.color).map(\.choice)
        guard let first = choices.first, choices.allSatisfy({ $0.matches(first) }) else { return nil }
        return first
    }

    /// The words after its status: one light's, or a group's when its lit, capable members agree.
    var colorLabel: String? {
        let lit = channels.filter(\.isOn).compactMap(\.color)
        guard let first = lit.first else { return nil }
        let labels = Set(lit.map(\.label))
        return labels.count == 1 ? first.label : nil
    }

    /// The row's tint (14): a color light that's on and showing a color; for a group, when its lit
    /// members all show the same color. Whites and Adaptive keep the gold (nil).
    var lightTint: LightTint? {
        let lit = channels.filter(\.isOn)
        guard !lit.isEmpty else { return nil }
        let tints = lit.map(\.lightTint)
        guard let first = tints.first, let tint = first, tints.allSatisfy({ $0 == tint }) else { return nil }
        return tint
    }
}

extension Channel {
    /// Its tint while it shows a color; nil for a white, Adaptive or no color.
    var lightTint: LightTint? {
        guard let color, color.mode == .color else { return nil }
        return LightTint(RGB(hue: color.hue, saturation: color.saturation), hue: color.hue)
    }
}

nonisolated enum LightColorFanOut {
    /// The writes for a choice across a light or a group: only members that can show it, each
    /// white clamped to that member's own range. Members without it are left alone.
    static func writes(_ choice: LightColorChoice, to channels: [Channel]) -> [ChannelWrite] {
        channels.compactMap { channel in
            guard let color = channel.color else { return nil }
            switch choice {
            case .color:
                guard color.supportsColor else { return nil }
                return ChannelWrite(channelID: channel.id, on: true, color: choice)
            case .white(let kelvin):
                guard let range = color.whiteRange else { return nil }
                return ChannelWrite(channelID: channel.id, on: true,
                                    color: .white(kelvin: min(max(kelvin, range.lowerBound), range.upperBound)))
            case .adaptive:
                guard color.supportsAdaptive else { return nil }
                return ChannelWrite(channelID: channel.id, color: .adaptive)
            }
        }
    }
}

// MARK: Color math

/// A color as red, green and blue from 0 to 1.
nonisolated struct RGB: Equatable, Sendable {
    var red: Double, green: Double, blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// Hue 0–360 and saturation 0–100 at full brightness, as a bulb shows them.
    init(hue: Double, saturation: Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let s = min(max(saturation, 0), 100) / 100
        let x = 1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (1, x, 0)
        case 1: (x, 1, 0)
        case 2: (0, 1, x)
        case 3: (0, x, 1)
        case 4: (x, 0, 1)
        default: (1, 0, x)
        }
        self.init(red: 1 - s * (1 - r), green: 1 - s * (1 - g), blue: 1 - s * (1 - b))
    }

    /// A white's color, warm to cool (the mockup's bar: 2000K amber to 6500K blue-white).
    init(kelvin: Int) {
        let stops: [(Double, RGB)] = [
            (2000, RGB(hex: 0xFF9B3D)), (2700, RGB(hex: 0xFFC58A)), (3800, RGB(hex: 0xFFE9CF)),
            (5000, RGB(hex: 0xF4F3FF)), (6500, RGB(hex: 0xCFDDFF)),
        ]
        let k = min(max(Double(kelvin), 2000), 6500)
        for (index, stop) in stops.enumerated().dropLast() {
            let next = stops[index + 1]
            if k <= next.0 {
                self = stop.1.mixed(with: next.1, by: (k - stop.0) / (next.0 - stop.0))
                return
            }
        }
        self = stops[stops.count - 1].1
    }

    /// `other` mixed in by `amount` (0 is this color, 1 is `other`).
    func mixed(with other: RGB, by amount: Double) -> RGB {
        RGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount)
    }

    /// Hue 0–360 and saturation 0–100 (HSV).
    var hueSaturation: (hue: Double, saturation: Double) {
        let high = max(red, green, blue), low = min(red, green, blue), span = high - low
        guard span > 0, high > 0 else { return (0, 0) }
        var hue: Double
        if high == red { hue = ((green - blue) / span).truncatingRemainder(dividingBy: 6) }
        else if high == green { hue = (blue - red) / span + 2 }
        else { hue = (red - green) / span + 4 }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, span / high * 100)
    }
}

/// A color light's row tint (14: quieter than the mockup's 45/55): about 30% of
/// its color into the row's surface for the level fill and 40% for the power squircle, with the
/// glyph in a deep shade of its hue (a pale one in dark mode).
nonisolated struct LightTint: Equatable, Sendable {
    static let fillAmount = 0.30
    static let squircleAmount = 0.40
    /// `Theme.surface`.
    static let lightSurface = RGB(hex: 0xFFFFFF)
    static let darkSurface = RGB(hex: 0x1B1E21)

    let color: RGB
    /// The pure hue, for the glyph.
    let pure: RGB

    init(_ color: RGB, hue: Double) {
        self.color = color
        pure = RGB(hue: hue, saturation: 100)
    }

    func fill(dark: Bool) -> RGB { surface(dark).mixed(with: color, by: Self.fillAmount) }
    func squircle(dark: Bool) -> RGB { surface(dark).mixed(with: color, by: Self.squircleAmount) }
    func glyph(dark: Bool) -> RGB {
        dark ? RGB(hex: 0xFFFFFF).mixed(with: pure, by: 0.45) : RGB(hex: 0x000000).mixed(with: pure, by: 0.70)
    }

    private func surface(_ dark: Bool) -> RGB { dark ? Self.darkSurface : Self.lightSurface }
}

// MARK: White or color

/// Whether a light that does both shows a white or a color (2700K's ring went
/// away once the light reported back). HomeKit has no Color Mode, and a Matter light keeps
/// reporting its last hue and saturation while it shows a white, so the values alone read a
/// white as an old color. What changed last decides instead:
/// - a white or color this app wrote, once the light reports it;
/// - Color Temperature moved while hue and saturation didn't: a white; the reverse: a color;
/// - nothing moved: as it was; both moved, or no history yet: `LightColor.inferMode`.
nonisolated struct LightModeTracker: Equatable, Sendable {
    struct Seen: Codable, Equatable, Sendable {
        var hue: Double
        var saturation: Double
        var kelvin: Int?
        var white: Bool
    }

    private(set) var seen: [String: Seen]
    /// Written by this app and not reported back yet.
    private var written: [String: LightColorChoice] = [:]

    init(seen: [String: Seen] = [:]) {
        self.seen = seen
    }

    mutating func wrote(_ choice: LightColorChoice, to id: String) {
        switch choice {
        case .color, .white: written[id] = choice
        case .adaptive: written[id] = nil
        }
    }

    /// The light's mode from its reported values; `inferred` is `LightColor.inferMode`'s answer.
    mutating func mode(for id: String, inferred: LightColor.Mode, hue: Double, saturation: Double,
                       kelvin: Int?) -> LightColor.Mode {
        guard inferred != .adaptive else { return .adaptive }
        let white: Bool
        if let choice = written[id], Self.reports(choice, hue: hue, saturation: saturation, kelvin: kelvin) {
            written[id] = nil
            white = if case .white = choice { true } else { false }
        } else if let last = seen[id] {
            let colorMoved = !Self.sameColor(hue, saturation, last.hue, last.saturation)
            let whiteMoved = !Self.sameWhite(kelvin, last.kelvin)
            white = switch (colorMoved, whiteMoved) {
            case (false, false): last.white
            case (true, false): false
            case (false, true): true
            case (true, true): inferred == .white
            }
        } else {
            white = inferred == .white
        }
        seen[id] = Seen(hue: hue, saturation: saturation, kelvin: kelvin, white: white)
        return white ? .white : .color
    }

    /// The light reports what was written: the same white (to a few mireds, as HomeKit rounds),
    /// or the same color.
    static func reports(_ choice: LightColorChoice, hue: Double, saturation: Double, kelvin: Int?) -> Bool {
        switch choice {
        case let .white(written): sameWhite(kelvin, written)
        case let .color(writtenHue, writtenSaturation): sameColor(hue, saturation, writtenHue, writtenSaturation)
        case .adaptive: false
        }
    }

    private static func sameColor(_ h1: Double, _ s1: Double, _ h2: Double, _ s2: Double) -> Bool {
        LightColorChoice.color(hue: h1, saturation: s1).matches(.color(hue: h2, saturation: s2))
    }

    private static func sameWhite(_ k1: Int?, _ k2: Int?) -> Bool {
        guard let k1, let k2 else { return k1 == k2 }
        return abs(1_000_000 / Double(k1) - 1_000_000 / Double(k2)) <= 3
    }
}
