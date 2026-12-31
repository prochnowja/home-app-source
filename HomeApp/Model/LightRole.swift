import Foundation

// F3g - Living Room Template, N3: whether a room's light is a main or an accent one (F42 calls the
// secondary ones that). The one place that decides, for the automations and for Home Usage (F41). Pure:
// what a light can do, what it's in and how often it's used come in. Its name never does.

/// What a light is in, as far as HomeKit says, where that makes it an accent (F42, A2). Nil for the rest: a
/// wall dimmer, a wall switch, a relay, a fan's light, and any maker or model that isn't known here.
nonisolated enum LightHardware: String, Codable, Sendable {
    /// On a smart plug, whoever made it.
    case plug
    /// A dimmer that a lamp plugs into.
    case lampDimmer
    /// A bulb of a maker whose bulbs only go in a socket, most likely a lamp's.
    case socketBulb
    /// The light of a camera, a humidifier or a purifier.
    case anothersOwn

    /// The makers and models that say so, by the start of the model. In small letters.
    private static let lampDimmers = [(maker: "lutron", model: "pd-3pcl")]
    private static let socketBulbMakers = ["signify", "philips"]

    /// `isOutlet`: an outlet shown as a light. `isBulb`: HomeKit has it as a light, not a switch.
    init?(isOutlet: Bool, isBulb: Bool, isAnothersOwn: Bool, manufacturer: String?, model: String?) {
        let maker = manufacturer?.lowercased() ?? "", model = model?.lowercased() ?? ""
        if isOutlet { self = .plug } else if !isBulb { return nil } else if isAnothersOwn { self = .anothersOwn } else if Self.lampDimmers.contains(where: { maker.hasPrefix($0.maker) && model.hasPrefix($0.model) }) {
            self = .lampDimmer
        } else if Self.socketBulbMakers.contains(where: maker.hasPrefix) { self = .socketBulb } else { return nil }
    }

    var reason: LightRole.Reason {
        switch self {
        case .plug: .plug
        case .lampDimmer: .lampDimmer
        case .socketBulb: .socketBulb
        case .anothersOwn: .accent
        }
    }
}

/// What a light is for in its room.
nonisolated enum LightRole: String, Codable, CaseIterable, Sendable {
    /// What the room is lit with once it's dark.
    case main
    /// Lamps and accents, which can be on at any time. Shown as Accent (F42); what's saved is still "secondary".
    case secondary
    /// On through the night: with the bedtime scene, off in the morning, and never as someone comes in (F3k).
    case nightLight
    /// Hardly ever used, so no automation is offered for it.
    case leftOut

    var name: String {
        switch self {
        case .main: String(localized: "Main")
        case .secondary: String(localized: "Accent")
        case .nightLight: String(localized: "Night Light")
        case .leftOut: String(localized: "Leave Out")
        }
    }

    /// What a tap makes it. One that comes on by itself already can't be left out.
    func next(canLeaveOut: Bool) -> LightRole {
        switch self {
        case .main: .secondary
        case .secondary: canLeaveOut ? .leftOut : .main
        case .leftOut, .nightLight: .main
        }
    }

    /// On how many of the recorded days a light was on with someone there.
    struct Use: Equatable, Sendable {
        /// The days whose record of the light has no gap.
        var days = 0
        var used = 0
        /// Of those, on how many it was on while it was dark.
        var dark = 0
    }

    /// The numbers behind it, all in one place. They're a proposal, not measured.
    enum Rule {
        /// How many days have to be recorded, and the part of them a light is used on, before it's a used one.
        static let leastDays = 5, usedPart = 0.2
    }

    /// Why, said beside the light.
    enum Reason: Equatable, Sendable {
        case color, plug, lampDimmer, socketBulb, accent, bedtime, usedInTheDark, usedInTheDarkSoFar, automated, hardlyUsed, unknown, chosen

        var text: String {
            switch self {
            case .color: String(localized: "Color or color temperature")
            case .plug: String(localized: "On a plug")
            case .lampDimmer: String(localized: "On a lamp dimmer")
            case .socketBulb: String(localized: "A bulb, most likely in a lamp")
            case .accent: String(localized: "Another device’s own light")
            case .bedtime: String(localized: "Comes on with the bedtime scene")
            case .usedInTheDark: String(localized: "White only. Used when it’s dark")
            case .usedInTheDarkSoFar: String(localized: "White only. Used when it’s dark, an early guess")
            case .automated: String(localized: "White only. Comes on by itself already")
            case .hardlyUsed: String(localized: "White only. Hardly ever used")
            case .unknown: String(localized: "White only. Not recorded for long enough")
            case .chosen: String(localized: "Your choice")
            }
        }

        /// What the light is says it's no main one, not that anyone wants it on (F42, A8).
        var isByKind: Bool { [.color, .plug, .lampDimmer, .socketBulb, .accent].contains(self) }
    }

    struct Decision: Equatable, Sendable {
        var role: LightRole
        var reason: Reason
    }

    /// `hasColor`: it has colors or a color temperature. `hardware`: what it's in (F42, A2). `use`: nil without a record. `isAutomated`: the
    /// room's own automation turns it on as someone comes in. `isAtBedtime`: only the bedtime scene turns it
    /// on (`StandardRoom.nightChannels`). `chosen`: someone's own correction, which goes before everything else.
    static func decide(hasColor: Bool, hardware: LightHardware? = nil, use: Use?, isAutomated: Bool, isAtBedtime: Bool = false, chosen: LightRole? = nil) -> Decision {
        if let chosen { return .init(role: chosen, reason: .chosen) }
        if isAtBedtime { return .init(role: .nightLight, reason: .bedtime) }
        if hasColor { return .init(role: .secondary, reason: .color) }
        if let hardware { return .init(role: .secondary, reason: hardware.reason) }
        if let use, isEnough(use.dark, of: use) { return .init(role: .main, reason: .usedInTheDark) }
        if isAutomated { return .init(role: .main, reason: .automated) }
        guard let use, use.days >= Rule.leastDays else {
            // Too few days to say how often, but once in the dark is enough to start from.
            return use.map { $0.dark > 0 } == true ? .init(role: .main, reason: .usedInTheDarkSoFar) : .init(role: .leftOut, reason: .unknown)
        }
        return .init(role: .leftOut, reason: .hardlyUsed)
    }

    /// Main or accent, for Home Usage (F41, U11): what the rule says without a record. A record only
    /// tells a main light from one that's left out, which counts as main here, so going without gives the
    /// same answer whatever the days shown, and it never changes by itself.
    static func counted(hasColor: Bool, hardware: LightHardware? = nil, chosen: LightRole?) -> LightRole {
        let role = decide(hasColor: hasColor, hardware: hardware, use: nil, isAutomated: false, chosen: chosen).role
        return switch role {
        case .main, .secondary: role
        // It counts with the lamps and accents (F3k, L1).
        case .nightLight: .secondary
        case .leftOut: hasColor || hardware != nil ? .secondary : .main
        }
    }

    /// The same for a light as its room shows it. A group's lights each have their own kind; the group
    /// is one row, so it's an accent only when all of them are.
    static func counted(_ device: Device, chosen: [String: LightRole]) -> LightRole {
        if device.memberCount == nil {
            return counted(hasColor: device.channels.contains { $0.color?.isAdjustable == true }, hardware: device.channels.first?.hardware,
                           chosen: device.channels.first.flatMap { chosen[$0.id] })
        }
        return device.channels.allSatisfy { counted(hasColor: $0.color?.isAdjustable == true, hardware: $0.hardware, chosen: chosen[$0.id]) == .secondary } ? .secondary : .main
    }

    /// Why a light is what it is without a pick, where that takes no record to say (F42): beside Automatic.
    static func why(_ device: Device, isAtBedtime: Bool) -> Reason? {
        let reason = decide(hasColor: device.channels.contains { $0.color?.isAdjustable == true }, hardware: device.channels.first?.hardware, use: nil, isAutomated: false, isAtBedtime: isAtBedtime).reason
        return reason.isByKind || reason == .bedtime ? reason : nil
    }

    /// What of `lightRoles` a light's row is about: one light, or every one of a group's (F42, A3).
    static func ids(_ device: Device) -> [String] { device.memberCount == nil ? device.channels.prefix(1).map(\.id) : device.channels.map(\.id) }

    /// Whether anyone uses it, whatever the light.
    static func isUsed(_ use: Use?) -> Bool { use.map { isEnough($0.used, of: $0) } ?? false }

    private static func isEnough(_ days: Int, of use: Use) -> Bool {
        use.days >= Rule.leastDays && Double(days) >= Double(use.days) * Rule.usedPart
    }
}

/// The picks of a row's lights, for its menu: Main, Accent or Automatic (F42, A3).
nonisolated struct LightKindPicks: Equatable, Sendable {
    /// Each light's, nil for Automatic. A group's lights can each have their own.
    var picks: Set<LightRole?>

    init(_ lights: [String], _ roles: [String: LightRole]) { picks = Set(lights.map { roles[$0] }) }

    /// With what's picked somewhere else, a night light or one that's left out, only while it is.
    var options: [LightRole?] { [.main, .secondary, nil] + [LightRole.nightLight, .leftOut].filter { picks == [$0] } }

    /// Checked only when it's true of all of them.
    func isOn(_ option: LightRole?) -> Bool { picks == [option] }
}
