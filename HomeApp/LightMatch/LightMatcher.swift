import Foundation

// 15 - Match Lights: the
// pure logic of the guided wall scan. Frames from the camera (or the virtual wall) come in as a
// small grid of linear RGB; this finds the patch of wall each light makes, reads it, and works
// out the next brightness and color for each light until the patches look alike. Nothing here
// touches the camera or HomeKit, so all of it is testable.

/// A color as the camera measured it, in linear light (sRGB gamma undone), 0–1 per channel.
nonisolated struct LinearRGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double

    static let zero = LinearRGB(r: 0, g: 0, b: 0)

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// From an sRGB-encoded color (a swatch's or a white's `RGB`).
    init(encoded: RGB) {
        self.init(r: LightMatcher.linear(encoded.red), g: LightMatcher.linear(encoded.green), b: LightMatcher.linear(encoded.blue))
    }

    var sum: Double { r + g + b }
    var maxChannel: Double { max(r, g, b) }
    /// Relative luminance (Rec. 709).
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// Red and green shares of the total: the color without its brightness.
    var chroma: Chroma {
        sum > 0 ? Chroma(x: r / sum, y: g / sum) : Chroma(x: 1.0 / 3, y: 1.0 / 3)
    }

    /// Warm (positive) to cool: red minus blue, as a share of the total. A warmer white raises it.
    var warmth: Double { sum > 0 ? (r - b) / sum : 0 }

    /// The same color at luminance 1, to average colors of different brightness.
    var normalized: LinearRGB {
        let y = luminance
        return y > 0 ? scaled(1 / y) : self
    }

    /// For a dot on screen: scaled so its brightest channel is 1, then sRGB-encoded.
    var display: RGB {
        let top = maxChannel
        guard top > 0 else { return RGB(red: 0, green: 0, blue: 0) }
        return RGB(red: LightMatcher.encoded(r / top), green: LightMatcher.encoded(g / top), blue: LightMatcher.encoded(b / top))
    }

    func scaled(_ factor: Double) -> LinearRGB { LinearRGB(r: r * factor, g: g * factor, b: b * factor) }

    static func + (a: LinearRGB, b: LinearRGB) -> LinearRGB { LinearRGB(r: a.r + b.r, g: a.g + b.g, b: a.b + b.b) }
    static func * (a: LinearRGB, b: LinearRGB) -> LinearRGB { LinearRGB(r: a.r * b.r, g: a.g * b.g, b: a.b * b.b) }
}

nonisolated struct Chroma: Equatable, Sendable {
    var x: Double, y: Double

    func distance(to other: Chroma) -> Double { hypot(x - other.x, y - other.y) }
}

/// A small grid of the camera's picture in linear RGB, in the camera's own orientation (the
/// sensor's, as the preview converts capture-device points).
nonisolated struct WallFrame: Equatable, Sendable {
    var columns: Int
    var rows: Int
    var pixels: [LinearRGB]

    init(columns: Int, rows: Int, pixels: [LinearRGB]) {
        self.columns = columns
        self.rows = rows
        self.pixels = pixels
    }

    init(columns: Int, rows: Int, fill: LinearRGB = .zero) {
        self.init(columns: columns, rows: rows, pixels: Array(repeating: fill, count: columns * rows))
    }

    subscript(column: Int, row: Int) -> LinearRGB {
        get { pixels[row * columns + column] }
        set { pixels[row * columns + column] = newValue }
    }
}

/// A point on the wall, 0–1 across and down the camera's frame.
nonisolated struct SpotPoint: Equatable, Sendable {
    var x: Double, y: Double
}

/// One light of the group: a member channel and what it can do.
nonisolated struct MatchMember: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var color: LightColor?
    var hasLevel: Bool

    var supportsWhite: Bool { color?.whiteRange != nil }
    var supportsColor: Bool { color?.supportsColor == true }

    init(id: String, name: String, color: LightColor?, hasLevel: Bool) {
        self.id = id
        self.name = name
        self.color = color
        self.hasLevel = hasLevel
    }

    init(_ channel: Channel) {
        self.init(id: channel.id, name: channel.name, color: channel.color, hasLevel: channel.level != nil)
    }
}

/// What a light is set to: saved before the scan so Cancel, Stop and Undo can put it back, and
/// what the scan sets it to.
nonisolated struct LightSetting: Equatable, Sendable {
    var isOn: Bool
    var level: Int?
    /// nil: no color, or nothing to set. Adaptive can't be written back by the app.
    var color: LightColorChoice?

    init(isOn: Bool, level: Int?, color: LightColorChoice?) {
        self.isOn = isOn
        self.level = level
        self.color = color
    }

    init(_ channel: Channel) {
        self.init(isOn: channel.isOn, level: channel.level, color: channel.color?.choice)
    }

    /// The kelvin it shows while white, else nil.
    var kelvin: Int? {
        if case .white(let kelvin) = color { return kelvin }
        return nil
    }
}

/// What the others are matched to: one light (the one that looks right), the average of all,
/// or Warm White 2700K.
nonisolated enum MatchTarget: Hashable, Sendable {
    case member(String)
    case average
    case warmWhite
}

/// What every patch is brought to: a color (at luminance 1) and a luminance.
nonisolated struct MatchGoal: Equatable, Sendable {
    var color: LinearRGB
    var luminance: Double
    /// Whether to match with whites (Color Temperature) first, where a light has them.
    var prefersWhite: Bool

    var chroma: Chroma { color.chroma }
    var warmth: Double { color.warmth }
}

/// How one light's matching is going.
nonisolated struct MemberProgress: Equatable, Sendable {
    enum Knob: Equatable, Sendable {
        /// Color Temperature, plus brightness.
        case white
        /// Hue and Saturation, plus brightness.
        case color
        /// The target itself, or a light without color: brightness only.
        case brightnessOnly
    }

    enum Outcome: Equatable, Sendable {
        case matched
        /// Out of steps, or nothing left to change.
        case closeEnough
    }

    var knob: Knob
    var steps = 0
    var outcome: Outcome?
    /// The last white step's mireds and the warmth it gave, for the next step's slope.
    var lastMireds: Double?
    var lastWarmth: Double?
}

/// How a patch compares with the goal, for its row's tag.
nonisolated enum MatchTag: Equatable, Sendable {
    case target
    case match
    case bright
    case dim
    case offColor
    case working
    case closeEnough
    case notFound
}

nonisolated enum MatchNudge: Sendable, CaseIterable {
    case warmer, cooler, brighter, dimmer
}

nonisolated enum LightMatcher {
    /// The grid every frame is brought down to.
    static let columns = 64
    static let rows = 48
    /// A spot's reading: the mean over a patch about 3% of the frame.
    static let patchArea = 0.03
    /// Just-visible: red/green share apart, and luminance apart (relative).
    static let chromaThreshold = 0.008
    static let luminanceThreshold = 0.07
    /// Steps per light before it's "Close enough".
    static let maxSteps = 8
    /// A reading's brightest channel must stay under this, or the camera is clipping it.
    static let clipLevel = 0.9

    // MARK: Camera frames

    static func linear(_ encoded: Double) -> Double {
        let v = min(max(encoded, 0), 1)
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    static func encoded(_ linear: Double) -> Double {
        let v = min(max(linear, 0), 1)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    /// sRGB byte to linear, for the camera's frames.
    private static let byteToLinear: [Double] = (0..<256).map { linear(Double($0) / 255) }

    /// A BGRA picture brought down to the grid: each cell the mean of its pixels (every other
    /// pixel each way, which is plenty), in linear RGB.
    static func frame(bgra: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                      columns: Int = LightMatcher.columns, rows: Int = LightMatcher.rows) -> WallFrame {
        var sums = [LinearRGB](repeating: .zero, count: columns * rows)
        var counts = [Int](repeating: 0, count: columns * rows)
        guard width > 0, height > 0, bgra.count >= bytesPerRow * height else {
            return WallFrame(columns: columns, rows: rows)
        }
        let table = byteToLinear
        for y in stride(from: 0, to: height, by: 2) {
            let row = min(y * rows / height, rows - 1)
            let base = y * bytesPerRow
            for x in stride(from: 0, to: width, by: 2) {
                let column = min(x * columns / width, columns - 1)
                let offset = base + x * 4
                let cell = row * columns + column
                sums[cell].b += table[Int(bgra[offset])]
                sums[cell].g += table[Int(bgra[offset + 1])]
                sums[cell].r += table[Int(bgra[offset + 2])]
                counts[cell] += 1
            }
        }
        let pixels = zip(sums, counts).map { sum, count in count > 0 ? sum.scaled(1 / Double(count)) : .zero }
        return WallFrame(columns: columns, rows: rows, pixels: pixels)
    }

    /// The mean of several frames of the same size (noise down).
    static func average(_ frames: [WallFrame]) -> WallFrame? {
        guard let first = frames.first else { return nil }
        var pixels = first.pixels
        for frame in frames.dropFirst() where frame.pixels.count == pixels.count {
            for index in pixels.indices { pixels[index] = pixels[index] + frame.pixels[index] }
        }
        let count = Double(frames.filter { $0.pixels.count == pixels.count }.count)
        return WallFrame(columns: first.columns, rows: first.rows, pixels: pixels.map { $0.scaled(1 / count) })
    }

    // MARK: Find

    /// Each light's spot: with every light off (`dark`) and then each on alone (`lit`), the
    /// centroid of the brightest connected region where that light adds clearly more than any
    /// other. A light that adds too little anywhere has no spot (its ring is placed by hand).
    static func findSpots(dark: WallFrame, lit: [String: WallFrame], dominance: Double = 1.5,
                          minimumGain: Double = 0.015) -> [String: SpotPoint] {
        let cells = dark.columns * dark.rows
        var gains: [String: [Double]] = [:]
        for (id, frame) in lit where frame.pixels.count == cells {
            gains[id] = (0..<cells).map { max(0, frame.pixels[$0].luminance - dark.pixels[$0].luminance) }
        }
        var spots: [String: SpotPoint] = [:]
        for (id, gain) in gains {
            let others = gains.filter { $0.key != id }.map(\.value)
            var mask = [Bool](repeating: false, count: cells)
            var peak = -1
            for cell in 0..<cells {
                let other = others.map { $0[cell] }.max() ?? 0
                guard gain[cell] >= minimumGain, gain[cell] >= other * dominance else { continue }
                mask[cell] = true
                if peak < 0 || gain[cell] > gain[peak] { peak = cell }
            }
            guard peak >= 0 else { continue }
            // The region joined to the peak, down to half its brightness.
            let floor = gain[peak] * 0.5
            var seen = [Bool](repeating: false, count: cells)
            var queue = [peak]
            seen[peak] = true
            var weight = 0.0, sumX = 0.0, sumY = 0.0
            while let cell = queue.popLast() {
                let column = cell % dark.columns, row = cell / dark.columns
                weight += gain[cell]
                sumX += (Double(column) + 0.5) * gain[cell]
                sumY += (Double(row) + 0.5) * gain[cell]
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let c = column + dx, r = row + dy
                    guard c >= 0, c < dark.columns, r >= 0, r < dark.rows else { continue }
                    let next = r * dark.columns + c
                    if !seen[next], mask[next], gain[next] >= floor {
                        seen[next] = true
                        queue.append(next)
                    }
                }
            }
            spots[id] = SpotPoint(x: sumX / weight / Double(dark.columns), y: sumY / weight / Double(dark.rows))
        }
        return spots
    }

    /// Where a ring goes when its light wasn't found: spread across the middle, in member order.
    static func fallbackSpot(index: Int, of count: Int) -> SpotPoint {
        SpotPoint(x: Double(index + 1) / Double(count + 1), y: 0.5)
    }

    /// A spot's reading: the mean over a patch about `patchArea` of the frame, centered on it.
    static func reading(_ frame: WallFrame, at spot: SpotPoint) -> LinearRGB {
        let side = patchArea.squareRoot()
        let halfColumns = max(0, Int((Double(frame.columns) * side / 2).rounded()))
        let halfRows = max(0, Int((Double(frame.rows) * side / 2).rounded()))
        let center = (min(max(Int(spot.x * Double(frame.columns)), 0), frame.columns - 1),
                      min(max(Int(spot.y * Double(frame.rows)), 0), frame.rows - 1))
        var sum = LinearRGB.zero
        var count = 0
        for row in max(0, center.1 - halfRows)...min(frame.rows - 1, center.1 + halfRows) {
            for column in max(0, center.0 - halfColumns)...min(frame.columns - 1, center.0 + halfColumns) {
                sum = sum + frame[column, row]
                count += 1
            }
        }
        return count > 0 ? sum.scaled(1 / Double(count)) : .zero
    }

    // MARK: Goal

    /// What every patch is brought to. The color is the target light's, the average of all, or
    /// the average of the whites set to 2700K. The luminance is the target's, but never more than
    /// the dimmest light can reach at 100% (a light can only be dimmed further).
    static func goal(_ target: MatchTarget, members: [MatchMember], readings: [String: LinearRGB],
                     settings: [String: LightSetting]) -> MatchGoal? {
        let references: [LinearRGB]
        let prefersWhite: Bool
        switch target {
        case .member(let id):
            guard let reading = readings[id] else { return nil }
            references = [reading]
            if let setting = settings[id] {
                switch setting.color {
                case .color: prefersWhite = false
                default: prefersWhite = true
                }
            } else {
                prefersWhite = true
            }
        case .average:
            references = members.compactMap { readings[$0.id] }
            let whites = members.filter { if case .color = settings[$0.id]?.color { false } else { true } }.count
            prefersWhite = whites * 2 >= members.count
        case .warmWhite:
            let whites = members.filter(\.supportsWhite).compactMap { readings[$0.id] }
            references = whites.isEmpty ? members.compactMap { readings[$0.id] } : whites
            prefersWhite = true
        }
        let usable = references.filter { $0.luminance > 0 }
        guard !usable.isEmpty else { return nil }
        let color = usable.map(\.normalized).reduce(LinearRGB.zero, +).scaled(1 / Double(usable.count))
        let wanted = usable.map(\.luminance).reduce(0, +) / Double(usable.count)
        var ceiling = Double.infinity
        for member in members {
            guard let reading = readings[member.id], reading.luminance > 0 else { continue }
            if member.hasLevel, let level = settings[member.id]?.level, level > 0 {
                ceiling = min(ceiling, reading.luminance * 100 / Double(level))
            } else {
                ceiling = min(ceiling, reading.luminance)
            }
        }
        return MatchGoal(color: color, luminance: min(wanted, ceiling), prefersWhite: prefersWhite)
    }

    /// The goal for a second pass: no brighter than the dimmest light can now reach, since a
    /// patch also gets light from its neighbors, which the first pass may have dimmed.
    static func lowered(_ goal: MatchGoal, members: [MatchMember], readings: [String: LinearRGB],
                        settings: [String: LightSetting]) -> MatchGoal {
        var goal = goal
        for member in members {
            guard let reading = readings[member.id], reading.luminance > 0 else { continue }
            if member.hasLevel, let level = settings[member.id]?.level, level > 0 {
                goal.luminance = min(goal.luminance, reading.luminance * 100 / Double(level))
            } else {
                goal.luminance = min(goal.luminance, reading.luminance)
            }
        }
        return goal
    }

    /// Which knob a light is matched with: brightness only for the target itself and a light
    /// without color; whites first where it has them and the goal is a white (or it has nothing
    /// else); else hue and saturation.
    static func knob(for member: MatchMember, isTarget: Bool, goal: MatchGoal) -> MemberProgress.Knob {
        if isTarget || member.color == nil { return .brightnessOnly }
        if member.supportsWhite, !member.supportsColor || goal.prefersWhite { return .white }
        return member.supportsColor ? .color : .brightnessOnly
    }

    // MARK: Compare

    /// How far a reading is from the goal: red/green shares apart, and luminance apart relative
    /// to the goal's (positive: brighter).
    static func gap(_ reading: LinearRGB, _ goal: MatchGoal) -> (chroma: Double, luminance: Double) {
        let luminance = goal.luminance > 0 ? reading.luminance / goal.luminance - 1 : 0
        return (reading.chroma.distance(to: goal.chroma), luminance)
    }

    /// The stop rule: within a just-visible difference (brightness only for `brightnessOnly`).
    static func isMatched(_ reading: LinearRGB, _ goal: MatchGoal, brightnessOnly: Bool = false) -> Bool {
        let gap = gap(reading, goal)
        return abs(gap.luminance) < luminanceThreshold && (brightnessOnly || gap.chroma < chromaThreshold)
    }

    /// A found patch's tag and its few words ("Found · 20% brighter", "Found · purple cast").
    static func describe(_ reading: LinearRGB, _ goal: MatchGoal) -> (tag: MatchTag, text: String) {
        let gap = gap(reading, goal)
        if gap.chroma >= chromaThreshold * 1.5 {
            return (.offColor, String(localized: "Found · \(castName(reading, goal)) cast"))
        }
        if gap.luminance >= luminanceThreshold {
            return (.bright, String(localized: "Found · \(Int((gap.luminance * 100).rounded()))% brighter"))
        }
        if gap.luminance <= -luminanceThreshold {
            return (.dim, String(localized: "Found · \(Int((-gap.luminance * 100).rounded()))% dimmer"))
        }
        if gap.chroma >= chromaThreshold {
            return (.offColor, String(localized: "Found · \(castName(reading, goal)) cast"))
        }
        return (.match, String(localized: "Found · close already"))
    }

    /// The color a patch has too much of, in everyday words: "purple", "blue", "orange".
    static func castName(_ reading: LinearRGB, _ goal: MatchGoal) -> String {
        let a = reading.normalized, b = goal.color
        let difference = (a.r - b.r, a.g - b.g, a.b - b.b)
        let low = min(difference.0, difference.1, difference.2)
        let cast = RGB(red: difference.0 - low, green: difference.1 - low, blue: difference.2 - low).hueSaturation
        return LightColor.name(hue: cast.hue, saturation: 100).lowercased()
    }

    // MARK: Step

    /// The next setting for one light from its patch's reading, or nil when it's done (matched,
    /// or out of steps; `progress.outcome` says which).
    static func step(_ member: MatchMember, setting: LightSetting, reading: LinearRGB, goal: MatchGoal,
                     progress: inout MemberProgress) -> LightSetting? {
        let brightnessOnly = progress.knob == .brightnessOnly
        if isMatched(reading, goal, brightnessOnly: brightnessOnly) {
            progress.outcome = .matched
            return nil
        }
        guard progress.steps < maxSteps else {
            progress.outcome = .closeEnough
            return nil
        }
        progress.steps += 1
        var next = setting
        next.isOn = true

        // Brightness: proportional toward the goal's luminance, damped.
        if member.hasLevel, reading.luminance > 0 {
            let level = Double(setting.level ?? 100)
            let ratio = goal.luminance / reading.luminance
            let wanted = level * (1 + 0.85 * (ratio - 1))
            next.level = Int(min(max(wanted, 1), 100).rounded())
        }

        let gap = gap(reading, goal)
        if progress.knob == .white, gap.chroma >= chromaThreshold, let range = member.color?.whiteRange {
            let warmthGap = goal.warmth - reading.warmth
            let kelvin = setting.kelvin ?? member.color?.kelvin ?? 2700
            let mireds = 1_000_000 / Double(kelvin)
            let lowMireds = 1_000_000 / Double(range.upperBound), highMireds = 1_000_000 / Double(range.lowerBound)
            // A white can't fix a green or magenta tint, or go past its range: hue and
            // saturation take over where the light has them.
            let tintOnly = abs(warmthGap) < 0.012
            let pinned = (warmthGap > 0 && mireds >= highMireds - 1) || (warmthGap < 0 && mireds <= lowMireds + 1)
            if member.supportsColor, tintOnly || pinned {
                progress.knob = .color
            } else {
                // The slope from the last step when it moved enough; else about 0.0025 per mired.
                var slope = 0.0025
                if let lastMireds = progress.lastMireds, let lastWarmth = progress.lastWarmth, abs(mireds - lastMireds) >= 3 {
                    let measured = (reading.warmth - lastWarmth) / (mireds - lastMireds)
                    if measured > 0.0003 { slope = measured }
                }
                let change = min(max(0.8 * warmthGap / slope, -80), 80)
                let newMireds = min(max(mireds + change, lowMireds), highMireds)
                progress.lastMireds = mireds
                progress.lastWarmth = reading.warmth
                next.color = .white(kelvin: Int((1_000_000 / newMireds).rounded()))
            }
        }
        if progress.knob == .color, gap.chroma >= chromaThreshold, member.supportsColor {
            let (hue, saturation): (Double, Double) = switch setting.color {
            case let .color(hue, saturation): (hue, saturation)
            case let .white(kelvin): RGB(kelvin: kelvin).hueSaturation
            case .adaptive, nil: RGB(kelvin: member.color?.kelvin ?? 2700).hueSaturation
            }
            // Compared as the eye-ish (encoded) colors, which sit close to a bulb's own scale.
            let measured = reading.display.hueSaturation
            let wanted = goal.color.display.hueSaturation
            let hueGap = ((wanted.hue - measured.hue).truncatingRemainder(dividingBy: 360) + 540)
                .truncatingRemainder(dividingBy: 360) - 180
            // A pale patch's hue is noisy: move the hue less the paler it is.
            let hueWeight = min(1, min(measured.saturation, wanted.saturation) / 15)
            let newHue = ((hue + 0.6 * hueGap * hueWeight).truncatingRemainder(dividingBy: 360) + 360)
                .truncatingRemainder(dividingBy: 360)
            let newSaturation = min(max(saturation + 0.5 * (wanted.saturation - measured.saturation), 0), 100)
            next.color = .color(hue: newHue.rounded(), saturation: newSaturation.rounded())
        }
        if next == setting {
            // Nothing left to change (at 100% and still too dim, say).
            progress.outcome = .closeEnough
            return nil
        }
        return next
    }

    // MARK: Nudge, scene, undo

    /// A small change by hand after the match: 100K warmer or cooler for a white, 4° of hue
    /// toward orange or blue for a color, 5% brighter or dimmer.
    static func nudged(_ setting: LightSetting, _ member: MatchMember, _ nudge: MatchNudge) -> LightSetting {
        var next = setting
        switch nudge {
        case .brighter, .dimmer:
            guard member.hasLevel else { return setting }
            let level = setting.level ?? 100
            next.level = min(max(level + (nudge == .brighter ? 5 : -5), 1), 100)
        case .warmer, .cooler:
            switch setting.color {
            case .white(let kelvin):
                guard let range = member.color?.whiteRange else { return setting }
                next.color = .white(kelvin: min(max(kelvin + (nudge == .warmer ? -100 : 100), range.lowerBound), range.upperBound))
            case let .color(hue, saturation):
                let toward: Double = nudge == .warmer ? 30 : 215
                let gap = ((toward - hue).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180
                let move = min(abs(gap), 4) * (gap < 0 ? -1 : 1)
                next.color = .color(hue: ((hue + move).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360),
                                    saturation: saturation)
            case .adaptive, nil:
                guard let range = member.color?.whiteRange else { return setting }
                let kelvin = member.color?.kelvin ?? 2700
                next.color = .white(kelvin: min(max(kelvin + (nudge == .warmer ? -100 : 100), range.lowerBound), range.upperBound))
            }
        }
        return next
    }

    /// The writes for settings: power, the level where the light has one, and the color only as
    /// far as the light can show it (a white clamped to its range; Adaptive left out, since the
    /// app can't turn it on).
    static func writes(_ settings: [String: LightSetting], members: [MatchMember]) -> [ChannelWrite] {
        members.compactMap { member in
            guard let setting = settings[member.id] else { return nil }
            var write = ChannelWrite(channelID: member.id, on: setting.isOn, level: member.hasLevel ? setting.level : nil)
            switch setting.color {
            case .color:
                if member.supportsColor { write.color = setting.color }
            case .white(let kelvin):
                if let range = member.color?.whiteRange {
                    write.color = .white(kelvin: min(max(kelvin, range.lowerBound), range.upperBound))
                }
            case .adaptive, nil:
                break
            }
            return write
        }
    }

    // MARK: Words

    /// "82% · 2650K", "100% · Hue 34° · Sat 42", "Off".
    static func settingText(_ setting: LightSetting) -> String {
        guard setting.isOn else { return String(localized: "Off") }
        return ([setting.level.map { "\($0)%" }] + [colorText(setting.color)]).compactMap(\.self).joined(separator: " · ")
    }

    /// "100% → 82% · 2650K": the level and color, each with an arrow where it changed.
    static func changeText(from before: LightSetting, to after: LightSetting) -> String {
        guard before != after else { return String(localized: "Unchanged") }
        guard after.isOn else { return String(localized: "Off") }
        var parts: [String] = []
        if let level = after.level {
            if before.isOn, let old = before.level, old != level { parts.append("\(old)% → \(level)%") } else { parts.append("\(level)%") }
        }
        switch (before.color, after.color) {
        case let (.white(old), .white(new)) where LightColor.kelvinText(old) != LightColor.kelvinText(new):
            parts.append("\(LightColor.kelvinText(old)) → \(LightColor.kelvinText(new))")
        case let (.color(oldHue, _), .color(hue, saturation)) where Int(oldHue) != Int(hue):
            parts.append(String(localized: "Hue \(Int(oldHue))° → \(Int(hue))° · Sat \(Int(saturation))"))
        default:
            if let text = colorText(after.color) { parts.append(text) }
        }
        return parts.joined(separator: " · ")
    }

    private static func colorText(_ color: LightColorChoice?) -> String? {
        switch color {
        case .white(let kelvin): LightColor.kelvinText(kelvin)
        case let .color(hue, saturation): String(localized: "Hue \(Int(hue))° · Sat \(Int(saturation))")
        case .adaptive: String(localized: "Adaptive")
        case nil: nil
        }
    }
}

// MARK: Who can match

extension Device {
    /// Match Lights (15): a group of two or more lights of which at least two can change color
    /// or white. The Setup role only (checked by the popover).
    var canMatchLights: Bool {
        kind == .light && channels.count >= 2 && channels.filter { $0.color != nil }.count >= 2
    }
}
