import SwiftUI

// 17d - Purifier Airflow (Extra Waves): a purifier that's on keeps its
// own symbol, air.purifier.fill, untouched, and a short wave leaves the end of each of its three
// lines in turn, drifting right and fading. SF Symbols has no
// effect for this (the symbol draws as one layer), so the waves are drawn beside it. Still when
// off, in Do rows, and under Reduce Motion.

// 18 - Fan Popover: a fan that's on spins its blades on the room card and in its popover (the
// SF Symbols rotate effect), faster at a higher speed (`FanSpeed.spinSpeed`), still when off, and
// still under Reduce Motion.
//
// 18b (a ceiling fan turned upside down): `.rotate.byLayer` turns only a symbol's blades
// when the symbol marks them as its rotating layer; on any other symbol it turns the whole
// symbol, mount and all. Checked per symbol in the iOS 27.2 simulator (`-sampleFanSymbols`): the
// blades turn alone in `spinningFans`. A fan with a light shows its light gold while the light is
// on (`FanLightOverlay`).
//
// 18c - Ceiling Fan Motion (Blades Spin, Side View): the ceiling fans pulsed in 18b. Now
// their mount, downrod and hub (and light) stay still, taken from the symbol itself, while four
// blades drawn top-down and squashed to a side view turn under them (`CeilingFanBlades`). Only the
// filled ceiling fans, the ones Change Icon offers, have the clean gaps between hub and blades
// this needs; the outline ones and `wind` stay still rather than pulse.

/// A fan's motion while it's on: its blades spin (the SF Symbols effect), or a ceiling fan's drawn
/// blades turn under its still mount (18c); none when off, where it doesn't animate, or under
/// Reduce Motion.
nonisolated enum FanMotion: Equatable, Sendable {
    case none, spin, ceiling
}

extension EnvironmentValues {
    /// Whether the room card these glyphs are on has scrolled off the screen (32, S2): their
    /// moving drawings hold still until it's back. Each frame is drawn from the time, so they pick
    /// up where they'd be. Presented popovers and sheets set it back to false.
    @Entry var offScreen = false
}

/// A device's symbol; a purifier that's on sends out waves, and a fan that's on spins its blades.
struct DeviceSymbol: View {
    let name: String
    /// On: a purifier's airflow can move, a fan's blades can spin.
    var active = false
    /// Where it moves (the room card and the popover); still elsewhere.
    var animates = false
    /// A fan's spin rate (1 is the usual rate); nil for anything that isn't a fan, so a light
    /// with a fan icon never spins.
    var spin: Double? = nil
    /// A fan's light (18b): true while it's on, so the symbol's light turns gold; nil for a fan
    /// without a light, or anything else (a humidifier's night light has no mark, 22b).
    var lightOn: Bool? = nil
    /// A humidifier (22b): mist rises from the top of its symbol while it's on, whichever icon.
    var mist = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func isPurifier(_ name: String) -> Bool { name == "air.purifier.fill" || name == "air.purifier" }

    /// Fan symbols whose blades turn alone with `.rotate.byLayer` (checked in the iOS 27.2
    /// simulator, 18b): the stand, ring and oscillation arrows stay put.
    static let spinningFans: Set<String> = [
        "fan", "fan.fill", "fanblades", "fanblades.fill", "fan.circle", "fan.circle.fill",
        "fan.desk", "fan.desk.fill", "fan.floor", "fan.floor.fill", "fan.oscillation", "fan.oscillation.fill",
    ]

    /// Ceiling fans whose blades are drawn turning under the symbol's still mount (18c, B).
    static let ceilingFans: Set<String> = ["fan.ceiling.fill", "fan.and.light.ceiling.fill"]

    /// Fan icons that stay still while on (18c): `.rotate.byLayer` turns them whole (18b), and
    /// their outline hubs join their blades, so the ceiling drawing can't be cut from them.
    static let stillFans: Set<String> = ["fan.ceiling", "fan.and.light.ceiling", "wind"]

    #if DEBUG
    /// Every fan symbol checked for 18b (`-sampleFanSymbols`): the icon options and their outline
    /// and fill pairs.
    static let checkedFans = [
        "fan", "fan.fill", "fanblades", "fanblades.fill", "fan.circle", "fan.circle.fill",
        "fan.desk", "fan.desk.fill", "fan.floor", "fan.floor.fill", "fan.ceiling", "fan.ceiling.fill",
        "fan.and.light.ceiling", "fan.and.light.ceiling.fill", "fan.oscillation", "fan.oscillation.fill", "wind",
    ]
    #endif

    /// Whether the airflow moves: a purifier, on, in a place that animates, without Reduce Motion.
    static func moves(name: String, active: Bool, animates: Bool, reduceMotion: Bool) -> Bool {
        active && animates && !reduceMotion && isPurifier(name)
    }

    /// Whether a humidifier's mist rises (22b): on, in a place that animates, without Reduce Motion.
    static func mists(mist: Bool, active: Bool, animates: Bool, reduceMotion: Bool) -> Bool {
        mist && active && animates && !reduceMotion
    }

    /// How a fan's symbol moves (A6, 18b, 18c): a fan, on, in a place that animates, without
    /// Reduce Motion; its blades spin only where they turn alone, a filled ceiling fan's drawn
    /// blades turn under its still mount, and nothing pulses or turns whole.
    static func motion(name: String, isFan: Bool, active: Bool, animates: Bool, reduceMotion: Bool) -> FanMotion {
        guard isFan, active, animates, !reduceMotion else { return .none }
        if spinningFans.contains(name) { return .spin }
        if ceilingFans.contains(name) { return .ceiling }
        return .none
    }

    /// Whether the blades spin (A6).
    static func spins(name: String, isFan: Bool, active: Bool, animates: Bool, reduceMotion: Bool) -> Bool {
        motion(name: name, isFan: isFan, active: active, animates: animates, reduceMotion: reduceMotion) == .spin
    }

    var body: some View {
        let motion = Self.motion(name: name, isFan: spin != nil, active: active, animates: animates, reduceMotion: reduceMotion)
        Group {
            if motion == .ceiling {
                // The turning ceiling fan draws its own gold light, so a blade in front can pass
                // over it (18e).
                CeilingFanSymbol(name: name, speed: spin ?? 1, light: lightOn == true && FanLightOverlay.hasLight(name))
            } else {
                Image(systemName: name)
                    .symbolEffect(.rotate.byLayer, options: .repeat(.continuous).speed(spin ?? 1), isActive: motion == .spin)
            }
        }
        // The light stays gold and still while the blades turn under it.
        .overlay {
            if motion != .ceiling, lightOn == true, FanLightOverlay.hasLight(name) { FanLightOverlay(name: name) }
        }
        .overlay {
            if Self.moves(name: name, active: active, animates: animates, reduceMotion: reduceMotion) {
                PurifierWaves()
            }
        }
        .overlay {
            if Self.mists(mist: mist, active: active, animates: animates, reduceMotion: reduceMotion) {
                HumidifierMist()
            }
        }
        // A new speed starts the motion again at its new rate.
        .id(spin)
    }
}

/// A filled ceiling fan turning (18c, B): the symbol's own mount, downrod and hub (with its light)
/// stay still, cut from the symbol, while four blades drawn top-down and squashed to a side view
/// turn under them, cleared around the hub the way the symbol leaves a gap. Drawn in the symbol's
/// own frame (320 x 277 at 200pt, measured in the iOS 27.2 simulator), so it lines up at any size
/// and Dynamic Type, in the symbol's foreground style.
///
/// 18d - Ceiling Fan Blade Depth ("when the blades are on top, they should be
/// in front of the stalk"): the blades are drawn in depth order each frame. A blade in the upper
/// half of the flattened circle (the near side) is drawn in front; one in the lower half (the far
/// side) stays behind the stalk and hub. Blades change sides edge-on, at the circle's left and
/// right ends, where none reaches the stalk or hub, so nothing pops.
///
/// 18e - Ceiling Fan Top Blade ("Would expect to see most of the top blade
/// here"): a blade in front is drawn whole over everything, the stalk, collar, hub and gold light;
/// the stalk gets the gap cut around it instead. Each blade starts at the hub's rim, as the symbol's own
/// blades do, rather than at its middle: under the 0.35 squash a blade pointing up from the middle
/// was only a few units long and sat inside the hub. Starting at the rim keeps the full squashed
/// length above the hub, and leaves the side blades (and so the squash) as they were.
struct CeilingFanSymbol: View {
    let name: String
    /// The fan's spin rate (1 is the usual rate, `FanSpeed.spinSpeed`).
    var speed: Double = 1
    /// Whether the fan's light is on (18b): drawn here in gold, so a blade in front passes over it.
    var light: Bool = false
    /// A fixed angle in radians, for checking the drawing (`-sampleFanSymbols`, `-sampleFanAngle`);
    /// nil turns.
    var angle: Double? = nil

    /// The symbol's frame in its units, and the middle of its hub, where the blades turn.
    static let symbolSize = CGSize(width: 320, height: 277)
    static let hub = CGPoint(x: 161.5, y: 181.5)
    /// How flat the blades' circle looks from the side (about a third).
    static let squash: CGFloat = 0.35
    /// Seconds per turn at the usual rate.
    static let period = 1.6
    /// The gap the symbol leaves between its blades and its still parts (measured from the symbol at
    /// 200pt: about 9 units between a blade and the hub), cut from the stalk around a blade in front.
    static let gap: CGFloat = 9
    /// The gap kept between the hub and a blade's root: the hub clearing's margin, as 18d cleared it.
    static let hubGap: CGFloat = 6

    /// The stalk: the mount, the downrod and its collar.
    static var stalk: Path {
        var path = Path()
        path.addRect(CGRect(x: 100, y: 0, width: 120, height: 76))
        path.addRect(CGRect(x: 148, y: 70, width: 26, height: 56))
        path.addLines([CGPoint(x: 126, y: 122), CGPoint(x: 196, y: 122), CGPoint(x: 161, y: 150)])
        path.closeSubpath()
        return path
    }

    /// The hub (and its light).
    static let hubRadii = CGSize(width: 50, height: 33)
    static var hubOval: Path {
        Path(ellipseIn: CGRect(x: hub.x - hubRadii.width, y: hub.y - hubRadii.height,
                               width: hubRadii.width * 2, height: hubRadii.height * 2))
    }

    /// The symbol's still parts: the stalk and the hub, each inside the gap the symbol leaves around
    /// its own blades.
    static func still(_ unit: CGAffineTransform) -> Path {
        var path = stalk
        path.addPath(hubOval)
        return path.applying(unit)
    }

    /// The still parts at `angle` (18d, 18e): the stalk with the symbol's gap cut around each blade
    /// in front, so the blade stays whole on top, and the hub, which no blade crosses (each starts
    /// at its margin).
    static func still(at angle: Double, _ unit: CGAffineTransform) -> Path {
        let front = blades(at: angle, front: true, .identity)
        guard !front.isEmpty else { return still(unit) }
        let cover = front.union(front.strokedPath(StrokeStyle(lineWidth: gap * 2, lineJoin: .round)))
        return stalk.subtracting(cover).union(hubOval).applying(unit)
    }

    /// Where the blades behind are cleared: the still parts with the symbol's gap around them.
    static func clearing(_ unit: CGAffineTransform) -> Path {
        var path = Path()
        path.addRect(CGRect(x: 139, y: 0, width: 44, height: 126))
        path.addLines([CGPoint(x: 112, y: 116), CGPoint(x: 210, y: 116), CGPoint(x: 161, y: 162)])
        path.closeSubpath()
        path.addPath(hubClearing(.identity))
        return path.applying(unit)
    }

    /// The hub with its margin: where each blade's root sits (18e).
    static let rootRadii = CGSize(width: hubRadii.width + hubGap, height: hubRadii.height + hubGap)
    static func hubClearing(_ unit: CGAffineTransform) -> Path {
        Path(ellipseIn: CGRect(x: hub.x - rootRadii.width, y: hub.y - rootRadii.height,
                               width: rootRadii.width * 2, height: rootRadii.height * 2)).applying(unit)
    }

    /// One blade seen from above, pointing right from its root at the hub's rim (x = 0): a paddle
    /// widening to a round tip that reaches as far as the symbol's blades (in its units). It's 18d's
    /// blade moved out by the hub's margin, so the side blades look the same; its root runs a little
    /// inside the rim and is trimmed to it when placed.
    static let blade: Path = {
        var path = Path()
        path.move(to: CGPoint(x: -12, y: -21.9))
        path.addLine(to: CGPoint(x: 42, y: -37))
        path.addArc(center: CGPoint(x: 42, y: 0), radius: 37, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: -12, y: 21.9))
        path.closeSubpath()
        return path
    }()

    /// Whether a blade at `angle` is in front (18d): in the upper half of the flattened circle,
    /// the near side. Exactly edge-on counts as behind.
    static func isFront(_ angle: Double) -> Bool { sin(angle) < -1e-9 }

    /// One blade at `angle`, turned, squashed to the side view and set with its root on the hub's
    /// margin (18e) in that direction, trimmed to follow it, so no blade ever crosses the hub.
    static func blade(at angle: Double) -> Path {
        let root = CGPoint(x: hub.x + rootRadii.width * cos(angle), y: hub.y + rootRadii.height * sin(angle))
        let place = CGAffineTransform(rotationAngle: angle)
            .concatenating(CGAffineTransform(scaleX: 1, y: squash))
            .concatenating(CGAffineTransform(translationX: root.x, y: root.y))
        return blade.applying(place).subtracting(hubClearing(.identity))
    }

    /// The blades at `angle`: all four, or only those in front (`front: true`) or behind
    /// (`front: false`).
    static func blades(at angle: Double, front: Bool? = nil, _ unit: CGAffineTransform) -> Path {
        var path = Path()
        for index in 0..<4 {
            let bladeAngle = angle + Double(index) * .pi / 2
            if let front, isFront(bladeAngle) != front { continue }
            path.addPath(blade(at: bladeAngle))
        }
        return path.applying(unit)
    }

    /// The fan's light, in the symbol's units (as `FanLightOverlay` measures it).
    static func lightOval(_ name: String) -> Path {
        let light = FanLightOverlay.light(name)
        return Path(ellipseIn: CGRect(x: light.minX * symbolSize.width, y: light.minY * symbolSize.height,
                                      width: light.width * symbolSize.width, height: light.height * symbolSize.height))
    }

    @Environment(\.offScreen) private var offScreen

    /// The blades' angle `time` seconds in, at `speed`.
    static func angle(at time: Double, speed: Double) -> Double {
        (time * speed / period).truncatingRemainder(dividingBy: 1) * 2 * .pi
    }

    #if DEBUG
    /// `-sampleFanAngle <degrees>` (Debug, 18d): hold every turning ceiling fan's blades at one
    /// angle, for screenshots of a blade in front of the stalk (270 points one straight up).
    static let sampleAngle: Double? = UserDefaults.standard.string(forKey: "sampleFanAngle")
        .flatMap(Double.init).map { $0 * .pi / 180 }
    #else
    static let sampleAngle: Double? = nil
    #endif

    var body: some View {
        // The symbol itself, unseen, sets the frame and baseline so the squircle lays out as before.
        Image(systemName: name)
            .hidden()
            .overlay {
                GeometryReader { geometry in
                    let size = geometry.size
                    let unit = CGAffineTransform(scaleX: size.width / Self.symbolSize.width, y: size.height / Self.symbolSize.height)
                    let fixed = angle ?? Self.sampleAngle
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: fixed != nil || offScreen)) { context in
                        let angle = fixed ?? Self.angle(at: context.date.timeIntervalSinceReferenceDate, speed: speed)
                        let still = Self.still(at: angle, unit)
                        // Blades behind, the still parts (and light) and blades in front never
                        // overlap (each is cleared or cut around the next), so they're drawn side
                        // by side, front blades last and whole.
                        ZStack {
                            Canvas { canvas, _ in
                                var behind = canvas
                                behind.clip(to: Self.clearing(unit), options: .inverse)
                                behind.fill(Self.blades(at: angle, front: false, unit), with: .foreground)
                            }
                            Image(systemName: name)
                                .frame(width: size.width, height: size.height)
                                .mask { still }
                            if light {
                                Image(systemName: name)
                                    .foregroundStyle(Theme.bulb)
                                    .frame(width: size.width, height: size.height)
                                    .mask { still.intersection(Self.lightOval(name).applying(unit)) }
                                    .accessibilityHidden(true)
                            }
                            Canvas { canvas, _ in
                                canvas.fill(Self.blades(at: angle, front: true, unit), with: .foreground)
                            }
                        }
                    }
                }
            }
    }
}

/// The light on a light-and-fan symbol in the Lights tile's gold (18b, item 5). The symbol draws
/// as one layer (checked in the simulator: palette colors color all of it), so this is the
/// symbol again in gold, masked to its light: the oval hub under the blades, in the symbol's own
/// frame, so it lines up at any size and Dynamic Type.
struct FanLightOverlay: View {
    let name: String

    /// Symbols with a light to color.
    static func hasLight(_ name: String) -> Bool {
        name == "fan.and.light.ceiling.fill" || name == "fan.and.light.ceiling"
    }

    /// The light's oval, as fractions of the symbol's frame (measured in the iOS 27.2 simulator).
    static func light(_ name: String) -> CGRect {
        name.hasSuffix(".fill") ? CGRect(x: 0.34, y: 0.515, width: 0.33, height: 0.28)
            : CGRect(x: 0.335, y: 0.54, width: 0.33, height: 0.25)
    }

    var body: some View {
        Image(systemName: name)
            .foregroundStyle(Theme.bulb)
            .mask {
                GeometryReader { geometry in
                    let size = geometry.size, light = Self.light(name)
                    Ellipse()
                        .frame(width: light.width * size.width, height: light.height * size.height)
                        .position(x: light.midX * size.width, y: light.midY * size.height)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Short waves leaving the purifier symbol's three lines (17d, option A). Drawn in the symbol's
/// own units (223 x 277 at 200pt), so they line up with its lines at any size and Dynamic Type;
/// they use the symbol's foreground style.
struct PurifierWaves: View {
    @Environment(\.offScreen) private var offScreen

    /// The symbol's size in its units, and where each of its lines ends (x) and sits (y).
    static let symbolSize = CGSize(width: 223, height: 277)
    static let lanes: [CGFloat] = [52, 77, 100]
    static let start: CGFloat = 224
    /// How far a wave drifts, a wave's length and its stroke, in the symbol's units.
    static let drift: CGFloat = 44
    static let length: CGFloat = 48
    static let lineWidth: CGFloat = 13
    /// One wave's trip, and the gap between lanes, in seconds.
    static let period = 1.8
    static let stagger = 0.3

    /// Where lane `lane`'s wave is at `time` seconds: its drift (0...drift, easing out) and its
    /// opacity (fades in over the first quarter, then out).
    static func wave(lane: Int, at time: Double) -> (offset: CGFloat, opacity: Double) {
        let t = ((time - Double(lane) * stagger).truncatingRemainder(dividingBy: period) + period)
            .truncatingRemainder(dividingBy: period) / period
        let eased = 1 - (1 - t) * (1 - t)
        let opacity = t < 0.25 ? t / 0.25 * 0.9 : 0.9 * (1 - (t - 0.25) / 0.75)
        return (drift * CGFloat(eased), opacity)
    }

    /// One wave, starting at `x` on lane `y`: up and down once over its length.
    static func path(x: CGFloat, y: CGFloat) -> Path {
        var path = Path()
        let half = length / 2
        path.move(to: CGPoint(x: x, y: y))
        path.addQuadCurve(to: CGPoint(x: x + half, y: y), control: CGPoint(x: x + half / 2, y: y - 9))
        path.addQuadCurve(to: CGPoint(x: x + length, y: y), control: CGPoint(x: x + half * 1.5, y: y + 9))
        return path
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.height / Self.symbolSize.height
            TimelineView(.animation(minimumInterval: 1 / 30, paused: offScreen)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                Canvas { canvas, _ in
                    canvas.scaleBy(x: scale, y: scale)
                    for (index, y) in Self.lanes.enumerated() {
                        let wave = Self.wave(lane: index, at: time)
                        var layer = canvas
                        layer.opacity = wave.opacity
                        layer.stroke(Self.path(x: Self.start + wave.offset, y: y), with: .foreground,
                                     style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                    }
                }
                // Past the symbol's right edge, where the waves drift.
                .frame(width: (Self.start + Self.drift + Self.length + Self.lineWidth) * scale,
                       height: geometry.size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Mist rising from the top of a humidifier's symbol (22b: "add mist coming out of the
/// top"): three short wisps, centered over the symbol and drawn in its foreground style, each
/// drifting up, swaying a little and fading, one after another. In units of the symbol's height,
/// so it fits any humidifier icon at any size and Dynamic Type. Still when off, in Do rows, and
/// under Reduce Motion (`DeviceSymbol.mists`).
struct HumidifierMist: View {
    @Environment(\.offScreen) private var offScreen

    /// Where each wisp rises, across the symbol's width (0...1).
    static let lanes: [CGFloat] = [0.32, 0.5, 0.68]
    /// Where a wisp starts (just inside the symbol's top) and how far it rises, a wisp's length
    /// and its stroke, as fractions of the symbol's height.
    static let start: CGFloat = 0.08
    static let rise: CGFloat = 0.32
    static let length: CGFloat = 0.22
    static let lineWidth: CGFloat = 0.075
    /// One wisp's trip, and the gap between wisps, in seconds.
    static let period = 2.1
    static let stagger = 0.7

    /// Where wisp `lane` is at `time` seconds: how far it has risen (0...rise, easing out) and
    /// its opacity (fades in over the first fifth, then out).
    static func wisp(lane: Int, at time: Double) -> (offset: CGFloat, opacity: Double) {
        let t = ((time - Double(lane) * stagger).truncatingRemainder(dividingBy: period) + period)
            .truncatingRemainder(dividingBy: period) / period
        let eased = 1 - (1 - t) * (1 - t)
        let opacity = t < 0.2 ? t / 0.2 * 0.85 : 0.85 * (1 - (t - 0.2) / 0.8)
        return (rise * CGFloat(eased), opacity)
    }

    /// One wisp from its bottom at (`x`, `y`), up and swaying once, in points for a symbol `h` tall.
    static func path(x: CGFloat, y: CGFloat, h: CGFloat) -> Path {
        var path = Path()
        let half = length * h / 2, sway = h * 0.06
        path.move(to: CGPoint(x: x, y: y))
        path.addQuadCurve(to: CGPoint(x: x, y: y - half), control: CGPoint(x: x + sway, y: y - half / 2))
        path.addQuadCurve(to: CGPoint(x: x, y: y - half * 2), control: CGPoint(x: x - sway, y: y - half * 1.5))
        return path
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let above = (Self.rise + Self.length + Self.lineWidth) * size.height
            TimelineView(.animation(minimumInterval: 1 / 30, paused: offScreen)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                Canvas { canvas, _ in
                    for (index, lane) in Self.lanes.enumerated() {
                        let wisp = Self.wisp(lane: index, at: time)
                        var layer = canvas
                        layer.opacity = wisp.opacity
                        let y = above + (Self.start - wisp.offset) * size.height
                        layer.stroke(Self.path(x: lane * size.width, y: y, h: size.height), with: .foreground,
                                     style: StrokeStyle(lineWidth: Self.lineWidth * size.height, lineCap: .round))
                    }
                }
                // Above the symbol's top, where the mist rises.
                .frame(width: size.width, height: above + Self.start * size.height)
                .offset(y: -above)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#Preview("Humidifier mist") {
    HStack(spacing: 20) {
        ForEach(["humidifier.fill", "humidifier.and.droplets.fill", "drop.fill"], id: \.self) { symbol in
            DeviceSymbol(name: symbol, active: true, animates: true, mist: true)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Theme.waterGlyph)
                .frame(width: 64, height: 64)
                .background(Theme.waterSquircle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    .padding()
}

#Preview("Fan spin") {
    HStack(spacing: 20) {
        ForEach([nil, 20, 100] as [Int?], id: \.self) { level in
            DeviceSymbol(name: "fan.fill", active: level != nil, animates: true, spin: FanSpeed.spinSpeed(level))
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(level != nil ? Theme.airGlyph : Color.secondary)
                .frame(width: 64, height: 64)
                .background(level != nil ? Theme.airSquircle : Theme.off, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    .padding()
}

#Preview("Purifier airflow") {
    HStack(spacing: 20) {
        ForEach([false, true], id: \.self) { on in
            DeviceSymbol(name: "air.purifier.fill", active: on, animates: true)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(on ? Theme.airGlyph : Color.secondary)
                .frame(width: 64, height: 64)
                .background(on ? Theme.airSquircle : Theme.off, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
    .padding()
}
