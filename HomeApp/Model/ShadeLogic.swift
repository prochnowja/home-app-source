import Foundation

/// A shade's popover (25) as rules: its status line, where a drag lands, and what each arrow does.
/// 100% is fully open.
nonisolated enum ShadeLogic {
    enum Arrow: Equatable {
        case move, off, stop
    }

    /// Which way it's moving, as the shade reports it; nil once it's where it was going, even if
    /// the shade hasn't said it stopped yet.
    static func motion(_ shade: RoomFixture) -> RoomFixture.ShadeMotion? {
        guard shade.reachable, shade.state == nil || shade.state != shade.target else { return nil }
        return shade.motion
    }

    /// Where it is, or where it's going: `asked` is a position just sent that it hasn't acted on yet.
    static func goal(_ shade: RoomFixture, asked: Int? = nil) -> Int? {
        asked ?? (motion(shade) == nil ? shade.state : shade.target)
    }

    /// The position the accent line marks; nil when the shade is already there.
    static func mark(_ shade: RoomFixture, asked: Int? = nil) -> Int? {
        guard shade.reachable, let goal = goal(shade, asked: asked), goal != shade.state else { return nil }
        return goal
    }

    /// "60% Open", "Open" or "Closed".
    static func word(_ position: Int) -> String {
        switch position {
        case ...0: String(localized: "Closed")
        case 100...: String(localized: "Open")
        default: String(localized: "\(position)% Open")
        }
    }

    /// The header's status line; `dragged` is the position under the finger.
    static func status(_ shade: RoomFixture, dragged: Int? = nil) -> String {
        guard shade.reachable else { return String(localized: "No Response") }
        if let dragged { return word(dragged) }
        // "to 75%" only for a target that lies the way it's moving.
        switch motion(shade) {
        case .opening:
            if let target = shade.target, target < 100, target > shade.state ?? 0 { return String(localized: "Opening to \(target)%") }
            return String(localized: "Opening…")
        case .closing:
            if let target = shade.target, target > 0, target < shade.state ?? 100 { return String(localized: "Closing to \(target)%") }
            return String(localized: "Closing…")
        case nil:
            return shade.state.map(word) ?? String(localized: "Unknown")
        }
    }

    /// What's wrong now, for the icons at the top right (24): with No Response only that and the
    /// battery, since anything else it last said may be out of date.
    static func warnings(_ shade: RoomFixture, failed: ShadeWriter.Request?) -> [AccessoryWarning] {
        var shown: [AccessoryWarning] = shade.lowBattery ? [.lowBattery(level: shade.battery)] : []
        guard shade.reachable else { return shown + [.noResponse] }
        if shade.obstructed { shown.append(.obstructed) }
        if let failed {
            let title = switch failed {
            case .stop: String(localized: "Couldn’t Stop")
            case .move(100): String(localized: "Couldn’t Open")
            case .move(0): String(localized: "Couldn’t Close")
            case .move: String(localized: "Couldn’t Move")
            }
            shown.append(.failed(title, detail: String(localized: "The shade didn’t respond. Try again.")))
        }
        return shown
    }

    /// A raw drag position (0…100) as a position: the lights' sticky 10% stops, then the shade's step.
    static func snap(_ raw: Double, step: Double?) -> Int {
        let clamped = min(max(raw, 0), 100)
        let stop = (clamped / 10).rounded() * 10
        return rounded(abs(clamped - stop) <= LightLevels.stickiness ? stop : clamped, step: step)
    }

    /// VoiceOver's increment and decrement: the next 10%, or the shade's step where that's coarser.
    static func adjusted(_ position: Int, up: Bool, step: Double?) -> Int {
        let size = max(10, PurifierSpeed.usesDeviceStep(step) ? step ?? 10 : 10)
        let count = Double(position) / size
        let next = up ? (count + 0.001).rounded(.up) : (count - 0.001).rounded(.down)
        return rounded(min(max(next * size, 0), 100), step: step)
    }

    private static func rounded(_ position: Double, step: Double?) -> Int {
        guard PurifierSpeed.usesDeviceStep(step), let step else { return Int(position.rounded()) }
        return min(100, Int(((position / step).rounded() * step).rounded()))
    }

    /// What the arrow for `target` (100 up, 0 down) does now.
    static func arrow(to target: Int, _ shade: RoomFixture, asked: Int? = nil) -> Arrow {
        if motion(shade) == (target == 100 ? .opening : .closing) { return shade.canHold ? .stop : .off }
        return shade.permits(target) && goal(shade, asked: asked) != target ? .move : .off
    }
}
