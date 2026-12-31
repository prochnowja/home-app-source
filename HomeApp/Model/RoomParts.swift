import Foundation

// F3g, S11: the icon and color a scene or automation has by what it's for in its room, until one is
// chosen. Pure; the icons themselves are drawn by `SceneIcons` and `AutomationIcons`.

/// A part of a room's day that scenes and automations are for.
nonisolated enum RoomPart: Equatable, Sendable, CaseIterable {
    case goodMorning, lights, air
    /// Air with only a fan in it.
    case fan
    case vacant, bedtime
    /// Vacant's scene once more, as its hours start (F3.36).
    case vacantAtStart
    /// The lights as it gets dark (F3g, S8).
    case dusk
    /// Its lamps and accents (F3g, N2).
    case secondaryLights
    /// Its shades closing (F3.19).
    case shade
    /// Its lights off long after the last motion (F30, M9).
    case leftOn
    /// Its locks locking, and its garage doors closing (F3.32).
    case lock, garage

    init(_ kind: StandardKind, onlyFans: Bool) {
        self = switch kind {
        case .goodMorning: .goodMorning
        case .darkLights, .lightsOn: .lights
        case .occupied, .airOccupied: onlyFans ? .fan : .air
        case .vacant, .lightsOff, .airEmpty, .fansOff: .vacant
        case .vacantAtStart: .vacantAtStart
        case .dusk: .dusk
        case .secondaryLights: .secondaryLights
        case .closeShade: .shade
        case .lightsLeftOn, .lightsBedtime: .leftOn
        case .lockNight, .lockLeaving: .lock
        case .garageNight, .garageLeaving: .garage
        }
    }

    /// A scene's, filled.
    var sceneSymbol: String {
        switch self {
        case .goodMorning: "sun.horizon.fill"
        case .lights: "lightbulb.fill"
        case .air: "air.purifier.fill"
        case .fan: "fan.fill"
        case .vacant: "figure.walk.departure"
        case .bedtime: "bed.double.fill"
        case .dusk: "sunset.fill"
        case .secondaryLights: "lightbulb.2.fill"
        case .shade: "blinds.horizontal.closed"
        case .leftOn: "moon.fill"
        case .vacantAtStart: "figure.walk.departure"
        case .lock: "lock.fill"
        case .garage: "door.garage.closed"
        }
    }

    /// An automation's, outlined.
    var automationSymbol: String {
        switch self {
        case .goodMorning: "sun.horizon"
        case .lights: "lightbulb"
        case .air: "air.purifier"
        case .fan: "fan"
        case .vacant: "figure.walk.departure"
        case .bedtime: "bed.double"
        case .dusk: "sunset"
        case .secondaryLights: "lightbulb.2"
        case .shade: "blinds.horizontal.closed"
        case .leftOn: "moon"
        case .vacantAtStart: "clock"
        case .lock: "lock.fill"
        case .garage: "door.garage.closed"
        }
    }

    var color: SceneColor {
        switch self {
        case .goodMorning, .lights, .dusk, .secondaryLights: .amber
        case .air, .fan: .teal
        case .vacant, .vacantAtStart, .shade: .blue
        case .bedtime, .leftOn: .indigo
        case .lock, .garage: .brown
        }
    }
}

/// What each of a room's scenes and automations is for, where that's known: by `StandardKind`, and by
/// the scenes tagged as its Bedtime and Good Morning.
nonisolated struct RoomParts: Equatable, Sendable {
    private var automations: [String: RoomPart] = [:]
    private var scenes: [String: RoomPart] = [:]

    init() {}

    /// `known`: the kinds kept for the room here. `home` finds an automation that has only a copy of
    /// the bedtime scene's actions, as the Home app makes.
    init(_ room: RoomSnapshot, known: [String: StandardKind], bedtimes: UsageBedtimes?, home: HomeAutomations? = nil) {
        let all = room.scenes + room.automationScenes
        let bedtime = bedtimes.map(room.bedtimeScenes) ?? [], morning = bedtimes.flatMap(room.morningScene)
        let hasMore = Set(room.air.filter { [.purifier, .humidifier].contains($0.kind) }.flatMap { $0.channels.map(\.id) })
        func runs(_ automation: RoomAutomation, _ scene: RoomScene) -> Bool {
            if scene.source?.triggerID == automation.id || automation.draft?.sceneName == scene.name || automation.draft?.lockedScene == scene.name { return true }
            guard let home, let now = home.automations.first(where: { $0.id == automation.id }) else { return false }
            return RoomNight.runs(now, scene, in: home)
        }
        for automation in room.automations {
            if let kind = StandardKind.of(automation.id, automation.draft, in: room.name, known: known) {
                let steps = automation.draft?.steps ?? []
                automations[automation.id] = RoomPart(kind, onlyFans: !steps.isEmpty && !steps.contains { hasMore.contains($0.channelID) })
            } else if bedtime.contains(where: { runs(automation, $0) }) {
                automations[automation.id] = .bedtime
            } else if let morning, runs(automation, morning) {
                automations[automation.id] = .goodMorning
            }
            guard let part = automations[automation.id] else { continue }
            // The scene that holds its actions. One that's someone's own is only named here, so it's
            // for the part only where a tag or Good Morning's choice says so.
            for scene in all where scene.source?.triggerID == automation.id || automation.draft?.sceneName == scene.name
                || part == .goodMorning && automation.draft?.lockedScene == scene.name { 
                // One that Lights at Dusk runs too is the accent lights' (F3o), and the one at Vacant's start is Vacant's (F3.36).
                if part == .vacantAtStart { scenes[scene.id] = .vacant } else if part != .dusk || scenes[scene.id] == nil { scenes[scene.id] = part }
            }
        }
        if let morning { scenes[morning.id] = .goodMorning }
        for scene in bedtime { scenes[scene.id] = .bedtime }
    }

    func part(of automation: RoomAutomation) -> RoomPart? { automations[automation.id] }
    func part(of scene: RoomScene) -> RoomPart? { scenes[scene.id] }
}

extension RoomParts {
    /// As this device has the room now.
    static func now(_ room: RoomSnapshot?, _ usage: UsageLibrary?, home: HomeAutomations? = nil) -> RoomParts {
        room.map { RoomParts($0, known: StandardSetStore.shared.choices(in: $0.id).standard, bedtimes: usage?.knownBedtimes, home: home) } ?? RoomParts()
    }
}
