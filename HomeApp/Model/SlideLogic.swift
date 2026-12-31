import Foundation

/// How a slide control's handle moves (24, from the mockup's `slide()`), apart from what it
/// controls. Positions run from 0 (down: closed, locked or off) to 1 (up: open, unlocked or on),
/// and a pull is how far the finger went, in handle travels, up positive.
nonisolated struct SlideTrack: Equatable, Sendable {
    enum End: Equatable, Sendable {
        case up, down
    }

    /// Where the handle sits when nobody's holding it.
    var rest: Double
    /// The ends it may go to now.
    var ends: Set<End>
    /// An outlet or a switch: gives way sooner, and a tap flips it.
    var flips = false

    /// The handle covers this much of what the finger does, until it gives way.
    static let lag = 0.55
    /// How far of the way the finger goes before the handle snaps to the end.
    var sticking: Double { flips ? 0.35 : 0.6 }

    private func room(_ end: End) -> Double { end == .up ? 1 - rest : rest }

    /// The end the handle has snapped to with the finger here; nil while it still sticks.
    func end(pulled: Double) -> End? {
        let end: End = pulled > 0 ? .up : .down
        guard pulled != 0, ends.contains(end), room(end) > 0, abs(pulled) / room(end) >= sticking else { return nil }
        return end
    }

    /// Where the handle is with the finger here. Pushed where it can't go, it gives a little.
    func position(pulled: Double) -> Double {
        if let end = end(pulled: pulled) { return end == .up ? 1 : 0 }
        let end: End = pulled > 0 ? .up : .down
        guard ends.contains(end), room(end) > 0 else { return rest + min(max(pulled * 0.1, -0.05), 0.05) }
        return rest + pulled * Self.lag
    }

    /// What letting go does; nil springs back. `moved` is whether the finger ever left its spot.
    func release(pulled: Double, moved: Bool) -> End? {
        moved ? end(pulled: pulled) : flips ? otherEnd : nil
    }

    /// The end away from where it rests, if it may go there: where a tap sends an outlet or a switch.
    private var otherEnd: End? {
        let other: End = rest > 0.5 ? .down : .up
        return ends.contains(other) ? other : nil
    }

    /// How far a tap that does nothing moves the handle, before it settles back.
    var nudge: Double {
        guard let end = otherEnd ?? ends.first else { return 0 }
        return end == .up ? 0.08 : -0.08
    }
}

/// A garage door, lock, outlet, or device shown as a Switch as its popover shows it (24): its
/// track, status line, actions and warnings, from what it reports and what was just asked of it.
nonisolated struct SlideState: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        /// Closed, locked or off.
        case off
        /// Open, unlocked, or on the way.
        case open
        /// An outlet or switch that's on.
        case on
    }

    let fixture: RoomFixture
    /// The target just sent, until the device has had a moment to report it.
    var asked: Int? = nil
    /// The target of a write that failed.
    var failed: Int? = nil
    /// Said as "The switch didn't respond" rather than the outlet.
    var isSwitch = false

    // MARK: The track

    /// The HomeKit target at an end. HomeKit's doors and locks are 0 when open or unlocked.
    func target(_ end: SlideTrack.End) -> Int {
        fixture.kind == .outlet ? (end == .up ? 1 : 0) : (end == .up ? 0 : 1)
    }

    var track: SlideTrack {
        let rest: Double = switch (fixture.kind, asked ?? fixture.state) {
        case (.outlet, let state?): state == 0 ? 0 : 1
        // A door on its way rests at the end it's heading for.
        case (_, 0), (.garageDoor, 2): 1
        case (_, 1), (.garageDoor, 3): 0
        // Stopped, jammed or unknown.
        default: 0.5
        }
        let ends = [SlideTrack.End.up, .down].filter { end in
            fixture.permits(target(end)) && rest != (end == .up ? 1 : 0)
        }
        return SlideTrack(rest: rest, ends: Set(ends), flips: fixture.kind == .outlet)
    }

    /// Amber until a door or lock says it's closed or locked, even once it's asked to.
    var tone: Tone {
        if fixture.kind == .outlet { return (asked ?? fixture.state ?? 0) == 0 ? .off : .on }
        guard let state = fixture.state else { return .off }
        return state == 1 && asked != 0 ? .off : .open
    }

    // MARK: Words

    /// The line under the name; nil with No Response, which its icon says.
    var status: String? {
        guard fixture.reachable else { return nil }
        guard let since = fixture.since, moving == nil, fixture.kind != .outlet, fixture.state == 0 || fixture.state == 1 else {
            return word
        }
        return String(localized: "\(word) · since \(since.formatted(date: .omitted, time: .shortened))")
    }

    /// The state alone, as VoiceOver reads it on the handle.
    var word: String {
        guard fixture.reachable else { return String(localized: "No Response") }
        if let moving { return moving }
        switch (fixture.kind, asked ?? fixture.state) {
        case (.garageDoor, 0): return String(localized: "Open")
        case (.garageDoor, 1): return String(localized: "Closed")
        case (.garageDoor, 4): return String(localized: "Stopped")
        case (.outlet, let state?): return state == 0 ? String(localized: "Off") : String(localized: "On")
        case (.lock, _): return fixture.lockWord
        default: return String(localized: "Unknown")
        }
    }

    private var moving: String? {
        let asked = asked == fixture.state ? nil : asked
        switch (fixture.kind, asked) {
        case (.garageDoor, 0): return String(localized: "Opening…")
        case (.garageDoor, 1): return String(localized: "Closing…")
        case (.garageDoor, nil) where fixture.state == 2: return String(localized: "Opening…")
        case (.garageDoor, nil) where fixture.state == 3: return String(localized: "Closing…")
        case (.lock, 0): return String(localized: "Unlocking…")
        case (.lock, 1): return String(localized: "Locking…")
        default: return nil
        }
    }

    // MARK: Actions

    /// VoiceOver's one step, and where the device can go both ways (stopped, jammed) the other
    /// one after it. Stopped or jammed, closing or locking comes first.
    var actions: [SlideTrack.End] {
        let track = track
        let first: SlideTrack.End = fixture.kind == .outlet ? .up : .down
        return [first, first == .up ? .down : .up].filter(track.ends.contains)
    }

    func name(_ end: SlideTrack.End) -> String {
        switch (fixture.kind, end) {
        case (.lock, .up): String(localized: "Unlock")
        case (.lock, .down): String(localized: "Lock")
        case (.outlet, .up): String(localized: "Turn On")
        case (.outlet, .down): String(localized: "Turn Off")
        case (_, .up): String(localized: "Open")
        case (_, .down): String(localized: "Close")
        }
    }

    // MARK: Warnings

    /// What's wrong now, for the icons at the top right. While it isn't responding, only that and
    /// its battery: anything else it last said may be out of date.
    var warnings: [AccessoryWarning] {
        var shown: [AccessoryWarning] = []
        if fixture.lowBattery { shown.append(.lowBattery(level: fixture.battery)) }
        guard fixture.reachable else { return shown + [.noResponse] }
        if fixture.kind == .garageDoor, fixture.obstructed { shown.append(.obstructed) }
        if fixture.kind == .lock, fixture.state == 2 { shown.append(.jammed) }
        if let failed, !fixture.hasReachedOrIsMoving(to: failed) { shown.append(failure(failed)) }
        return shown
    }

    private func failure(_ target: Int) -> AccessoryWarning {
        let open = target == 0
        return switch fixture.kind {
        case .lock:
            .failed(open ? String(localized: "Couldn’t Unlock") : String(localized: "Couldn’t Lock"),
                    detail: String(localized: "The lock didn’t respond. Slide to try again."))
        case .outlet:
            .failed(open ? String(localized: "Couldn’t Turn Off") : String(localized: "Couldn’t Turn On"),
                    detail: isSwitch ? String(localized: "The switch didn’t respond. Tap to try again.")
                        : String(localized: "The outlet didn’t respond. Tap to try again."))
        default:
            .failed(open ? String(localized: "Couldn’t Open") : String(localized: "Couldn’t Close"),
                    detail: String(localized: "The garage door didn’t respond. Slide to try again."))
        }
    }
}

extension SlideState {
    /// A device shown as a Switch, as the same on/off fixture an outlet is.
    nonisolated static func fixture(for device: Device) -> RoomFixture {
        RoomFixture(id: device.channels.first?.id ?? device.id, name: device.name, kind: .outlet, reachable: device.reachable,
                    state: device.isOn ? 1 : 0, target: device.isOn ? 1 : 0, writable: !device.channels.isEmpty)
    }
}
