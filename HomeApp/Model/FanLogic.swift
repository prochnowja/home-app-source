import Foundation

// 18 - Fan Popover (option B). A fan's extra
// state in plain values, and the rules for its popover, its toggles and its automation step, so
// they're tested without HomeKit. Modeled on the purifier's (17, 17b).

/// What a fan reports besides power and speed. Each part is nil when the fan doesn't have the
/// characteristic, so its toggle isn't shown.
nonisolated struct FanState: Equatable, Sendable {
    /// `TargetFanState` (0 manual, 1 auto, the same values as a purifier's mode); nil without it,
    /// so a fan without Auto never shows Auto / Manual.
    var mode: PurifierMode?
    /// `SwingMode`: true while it oscillates.
    var swing: Bool?
    /// `RotationDirection` as the air goes: false for Air Down (the usual way), true for Air Up
    /// (reversed). Which raw value is which is `FanDirection`'s alone (18b).
    var reversed: Bool?
    /// `LockPhysicalControls`: true while the buttons on the fan are locked.
    var childLock: Bool?
}

/// `RotationDirection`'s raw values and the way the air goes (18b, checked against a real
/// fan). HomeKit's counter-clockwise (1) is Air Down, the usual way;
/// clockwise (0) is Air Up, reversed. The one place the raw value turns into Air Up or Down: the
/// fan's state, its writes, and automation steps' save and read-back all go through it.
nonisolated enum FanDirection {
    /// `HMCharacteristicValueRotationDirection.clockwise` / `.counterClockwise` (checked in `FanTests`).
    static let clockwise = 0
    static let counterClockwise = 1

    /// The value written for Air Up (true) or Air Down (false).
    static func rawValue(airUp: Bool) -> Int { airUp ? clockwise : counterClockwise }

    /// Whether a raw value is Air Up; anything but clockwise reads as Air Down, the usual way.
    static func airUp(rawValue: Int) -> Bool { rawValue == clockwise }
}

/// One of the shared toggle row's squircles (B): Oscillate, Direction, the fan's Light (18b, room
/// popover only), Child Lock, and a humidifier's Mute (22, which shares the row).
nonisolated enum FanToggle: Hashable, Sendable, CaseIterable {
    case oscillate, direction, light, childLock, mute
}

/// A fan's speed names (A2): a fan with two or three speeds says Low / Medium / High instead of a
/// percent; any other fan, its percent.
nonisolated enum FanSpeed {
    /// "Low", "Medium", "High" for the speed nearest `level` on a fan whose step makes two or
    /// three speeds; nil for a fan without such a step (its percent is shown).
    static func name(_ level: Int, step: Double?) -> String? {
        guard PurifierSpeed.usesDeviceStep(step), let step else { return nil }
        let count = Int((100 / step).rounded())
        guard count == 2 || count == 3 else { return nil }
        let index = min(count, max(1, Int((Double(level) / step).rounded())))
        let names = count == 2
            ? [String(localized: "Low"), String(localized: "High")]
            : [String(localized: "Low"), String(localized: "Medium"), String(localized: "High")]
        return names[index - 1]
    }

    /// The speed as text: its name on a stepped fan, else "66%".
    static func text(_ level: Int, step: Double?) -> String {
        name(level, step: step) ?? "\(level)%"
    }

    /// How fast the blades spin on the room card and in the popover (A6): slow at the lowest
    /// speed, about twice as fast at the highest; a fan without a speed spins at the usual rate.
    static func spinSpeed(_ level: Int?) -> Double {
        guard let level else { return 1 }
        return 0.4 + 1.6 * Double(min(max(level, 0), 100)) / 100
    }
}

/// The fan's popover (A1–A3) as rules: its status line, its writes, and which toggles show.
nonisolated enum FanLogic {
    /// The header's status: "On · 66%", "On · Medium" on a stepped fan, "Auto", "Off", with
    /// "Oscillating" after it while it's on and swinging.
    static func status(isOn: Bool, reachable: Bool, level: Int?, step: Double?, state: FanState?) -> String {
        guard reachable else { return String(localized: "No Response") }
        guard isOn else { return String(localized: "Off") }
        var parts: [String]
        if state?.mode == .auto {
            parts = [String(localized: "Auto")]
        } else if let level {
            parts = [String(localized: "On"), FanSpeed.text(level, step: step)]
        } else {
            parts = [String(localized: "On")]
        }
        if state?.swing == true { parts.append(String(localized: "Oscillating")) }
        return parts.joined(separator: " · ")
    }

    /// The toggles a fan's row shows (A1): only what it has; the fan's Light (18b) and Child Lock
    /// only in the room popover, Child Lock only for the Setup role (like the
    /// purifier's).
    static func toggles(_ state: FanState?, role: AppRole, inRoom: Bool, hasLight: Bool = false) -> [FanToggle] {
        var toggles: [FanToggle] = []
        if state?.swing != nil { toggles.append(.oscillate) }
        if state?.reversed != nil { toggles.append(.direction) }
        if inRoom, hasLight { toggles.append(.light) }
        if inRoom, role == .setup, state?.childLock != nil { toggles.append(.childLock) }
        return toggles
    }

    /// Whether Auto / Manual shows: only for a fan that reports `TargetFanState`, while it's on.
    static func showsMode(_ state: FanState?, isOn: Bool) -> Bool {
        isOn && state?.mode != nil
    }

    /// A speed set on the row: on, at that speed, and Manual first when it was in Auto. "On"
    /// writes `Active` only when it's off (`writeOrder`, as 17b).
    static func speedWrite(channelID: String, level: Int, mode: PurifierMode?) -> ChannelWrite {
        ChannelWrite(channelID: channelID, on: true, level: level, purifierMode: mode == .auto ? .manual : nil)
    }

    /// One toggle's write (A3): `SwingMode`, `RotationDirection` or `LockPhysicalControls` alone.
    static func toggleWrite(channelID: String, _ toggle: FanToggle, _ on: Bool) -> ChannelWrite {
        switch toggle {
        case .oscillate: ChannelWrite(channelID: channelID, swing: on)
        case .direction: ChannelWrite(channelID: channelID, reversed: on)
        case .childLock: ChannelWrite(channelID: channelID, childLock: on)
        // The light is another channel's power (`FanPopover` writes it).
        case .light: ChannelWrite(channelID: channelID, on: on, level: nil)
        // A humidifier's (22); a fan never shows it.
        case .mute: ChannelWrite(channelID: channelID, mute: on)
        }
    }

    /// One value a fan write sets, in plain terms, so the order is tested without HomeKit.
    enum Field: Equatable, Sendable {
        /// `Active` (or `PowerState` on an older fan).
        case active(Bool)
        /// `TargetFanState`.
        case mode(PurifierMode)
        /// `SwingMode`.
        case swing(Bool)
        /// `RotationDirection`: true is Air Up (`FanDirection` gives its raw value).
        case direction(Bool)
        /// `LockPhysicalControls`.
        case childLock(Bool)
        /// `RotationSpeed`, 0–100 before it's fitted to the characteristic.
        case speed(Int)
    }

    /// The values a write sets on a fan, in the order they go, each awaited before the next, as
    /// the purifier's (17b): when it's on, only what changed (no extra `Active` with a speed);
    /// from Auto, Manual before the speed; when it's off (or unknown), `Active` first.
    static func writeOrder(_ write: ChannelWrite, isActive: Bool?) -> [Field] {
        var fields: [Field] = []
        if write.on == true, isActive != true { fields.append(.active(true)) }
        if let mode = write.purifierMode { fields.append(.mode(mode)) }
        if let swing = write.swing { fields.append(.swing(swing)) }
        if let reversed = write.reversed { fields.append(.direction(reversed)) }
        if let lock = write.childLock { fields.append(.childLock(lock)) }
        if let level = write.level, write.on != false { fields.append(.speed(level)) }
        if write.on == false { fields.append(.active(false)) }
        return fields
    }
}

/// The fan's light on the same accessory: a Light toggle and, for a dimmable light, a gold row in
/// the fan's popover (18, 18b), and the gold light on the fan's icon (18b, item 5). It stays in
/// the room's Lights, with no squircle of its own on the room card (18b reverses 18's A5 there).
nonisolated enum FanLight {
    /// The accessory a row comes from: a relay channel's (`sourceAccessoryIDs`), a fan service's
    /// row ("<accessory>-air"), else the row's own ID.
    static func accessoryID(_ device: Device) -> String {
        if device.memberCount == nil, device.sourceAccessoryIDs.count == 1 { return device.sourceAccessoryIDs[0] }
        if device.id.hasSuffix(airSuffix) { return String(device.id.dropLast(airSuffix.count)) }
        return device.id
    }

    static let airSuffix = "-air"

    /// The icon of a fan with a light when no one chose one (18b): the ceiling fan with its light,
    /// whose light turns gold while it's on.
    static let lightFanSymbol = "fan.and.light.ceiling.fill"

    /// A fan's icon: the one chosen in Change Icon, else the light-and-fan symbol for a fan with a
    /// light, else its kind's.
    static func icon(chosen: String?, kindDefault: String, hasLight: Bool) -> String {
        chosen ?? (hasLight ? lightFanSymbol : kindDefault)
    }

    /// The room card squircle's VoiceOver value (18b): its status, then whether its light is on.
    static func accessibilityValue(status: String, light: Device?) -> String {
        guard let light else { return status }
        return status + ", " + (light.reachable && light.isOn ? String(localized: "light on") : String(localized: "light off"))
    }

    /// How a fan's light is found, so the debug log can say it without names (18b).
    enum Finding: Equatable, Sendable {
        /// The light channels on the fan's own accessory (a ceiling fan's Fan and Lightbulb
        /// services): all of them, whether they're a row of their own, split, or in a group.
        case fanService(channels: Int)
        /// The one other channel of the relay the fan's channel is on.
        case relay
        /// None: why, in plain words.
        case none(String)
    }

    /// Each fan's (and humidifier's, 22) light, from the room's lights as HomeKit gives them (`sources`, before groups),
    /// so a light in a service group or split from its accessory is still found (18b):
    /// - a fan service's accessory: every light channel on it that's still a light (a Lightbulb
    ///   service, or a switch HomeKit marks as a light), not hidden or moved to Air; one Light
    ///   toggle turns them all on or off.
    /// - a relay channel shown as a fan: the relay's one other visible light channel; with two or
    ///   more, none, since which one is its light is a guess.
    /// The light is its row in the room's Lights when one row is exactly those channels (its name
    /// and icon), else a row made from them.
    static func lights(fans: [Device], lights arranged: [Device], sources: [Device],
                       choices: RoomChoices) -> [String: Device] {
        var found: [String: Device] = [:]
        // A humidifier's night light is found the same way as a fan service's light (22).
        for fan in fans where fan.kind == .fan || fan.kind == .humidifier {
            if let light = light(for: fan, lights: arranged, sources: sources, choices: choices).light {
                found[fan.id] = light
            }
        }
        return found
    }

    /// One fan's light and how it was found (or why not).
    static func light(for fan: Device, lights arranged: [Device], sources: [Device],
                      choices: RoomChoices) -> (light: Device?, finding: Finding) {
        let relay = !fan.id.hasSuffix(airSuffix)
        let accessory = accessoryID(fan)
        guard let source = sources.first(where: { $0.id == accessory && $0.memberCount == nil }) else {
            return (nil, .none(relay ? "relay has no light" : "accessory has no light service"))
        }
        let fanChannels = Set(fan.channels.map(\.id))
        // A relay (31) or a channel shown as a switch is never the fan's light.
        let relayIDs = Set(RoomArrangement.activeRelays(choices, lights: sources).values)
        var channels = source.channels.filter {
            !fanChannels.contains($0.id) && !choices.hiddenChannelIDs.contains($0.id) && !relayIDs.contains($0.id)
                && RoomArrangement.shownAs($0, choices) == .light
        }
        let finding: Finding
        if relay {
            guard channels.count == 1 else {
                return (nil, .none(channels.isEmpty ? "relay has no other visible channel"
                                   : "relay has \(channels.count) other channels"))
            }
            finding = .relay
        } else {
            let all = channels.count
            channels = channels.filter { !$0.canBeFan || $0.lightByDefault }
            guard !channels.isEmpty else {
                return (nil, .none(all == 0 ? "light hidden or moved to Air" : "only switches not marked as lights"))
            }
            finding = .fanService(channels: channels.count)
        }
        let ids = Set(channels.map(\.id))
        if let row = arranged.first(where: { $0.memberCount == nil && Set($0.channels.map(\.id)) == ids }) {
            return (row, finding)
        }
        let split = source.channels.count > 1 && channels.count == 1
        let light = Device(id: split ? channels[0].id : source.id, name: split ? channels[0].name : source.name,
                           kind: source.kind, reachable: source.reachable, unreachableSince: source.unreachableSince,
                           channels: channels, roomLightByDefault: false,
                           sourceAccessoryIDs: split ? [source.id] : [])
        return (light, finding)
    }

    /// The debug log's line for each fan (18b): how its light was found, by counts and kinds
    /// only, never a name or an ID.
    static func debugLines(fans: [Device], lights arranged: [Device], sources: [Device], choices: RoomChoices) -> [String] {
        fans.filter { $0.kind == .fan }.enumerated().map { index, fan in
            let finding = light(for: fan, lights: arranged, sources: sources, choices: choices).finding
            let shape = fan.id.hasSuffix(airSuffix) ? "fan service" : "relay channel"
            let result: String = switch finding {
            case .fanService(let channels): "light: \(channels) light channel\(channels == 1 ? "" : "s") on its accessory"
            case .relay: "light: the relay's other channel"
            case .none(let reason): "no light (\(reason))"
            }
            return "fan light: fan \(index + 1) (\(shape)) \(result)"
        }
    }
}
