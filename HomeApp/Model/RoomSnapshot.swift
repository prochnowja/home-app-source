import Foundation

nonisolated enum AccessoryReference: Equatable, Sendable {
    case accessory(String)
    case service(String)
    case cameraProfile(String)
}

nonisolated struct RoomAccessoryIdentity: Equatable, Sendable {
    let id: UUID
    let name: String
    let reachable: Bool
    /// While it isn't: when this app saw it stop, if it did, and its kind's symbol (P3g).
    var unreachableSince: Date? = nil
    var symbol: String? = nil
}

extension Device {
    var accessoryRemovalReference: AccessoryReference? {
        guard memberCount == nil, sourceAccessoryIDs.count <= 1,
              bridgePlayback == nil, !id.hasPrefix("media-bridge:"),
              !hasFoldedSpeakers else { return nil }
        if let source = sourceAccessoryIDs.first {
            return UUID(uuidString: source) == nil ? nil : .accessory(source)
        }
        if channels.count == 1, channels.first?.id == id {
            return UUID(uuidString: id) == nil ? nil : .service(id)
        }
        let accessory = id.hasSuffix("-media") ? String(id.dropLast("-media".count)) : FanLight.accessoryID(self)
        return UUID(uuidString: accessory) == nil ? nil : .accessory(accessory)
    }
}

/// One room as the screen shows it, in plain values, so the sample home and HomeKit fill the
/// same screen and the room-lights logic can be tested without HomeKit.
nonisolated struct RoomSnapshot: Equatable, Sendable {
    var id: String
    var name: String
    var sensors: [SensorReading]
    var scenes: [RoomScene]
    var lights: [Device]
    var air: [Device]
    var media: [Device]
    var thermostats: [RoomThermostat] = []
    var fixtures: [RoomFixture] = []
    /// HomeKit service groups whose members are all in this room (A4).
    var lightGroups: [LightGroup] = []
    /// The home's automations whose actions touch this room (A11).
    var automations: [RoomAutomation] = []
    /// The home's other automations whose start or conditions use one of this room's channels
    /// (a relay turning on starts something elsewhere), for a device's Automations page (31).
    /// They aren't in the room's Automations list, which is about what changes the room.
    var watchingAutomations: [RoomAutomation] = []
    /// Every scene in the home, to pin one to the room (A10).
    var homeScenes: [RoomScene] = []
    /// The app's own "<automation> Actions" scenes (15g) that touch this room, for the scene
    /// selector's From Automations section (16). They aren't in `scenes` or `homeScenes`.
    var automationScenes: [RoomScene] = []
    var discoveredTypes: [DeviceInventory.Discovered] = []
    var cameras: [RoomCamera] = []
    /// Programmable buttons, for an automation that starts with a press (12).
    var buttons: [RoomButton] = []
    /// The televisions, for an automation's condition (F3g, N5) and for the TV's squircle (21e). They're no rows:
    /// `media` has those.
    var televisions: [RoomTelevision] = []
    var accessoryIdentities: [RoomAccessoryIdentity] = []
}

nonisolated struct RoomCamera: Identifiable, Equatable, Sendable {
    enum Mode: Sendable { case live, snapshot }

    enum Controls: Sendable {
        case live, snapshot, liveAndSnapshot

        init?(live: Bool, snapshot: Bool) {
            switch (live, snapshot) {
            case (true, true): self = .liveAndSnapshot
            case (true, false): self = .live
            case (false, true): self = .snapshot
            case (false, false): return nil
            }
        }
    }

    /// Unique to the camera profile, including distinct lenses on one accessory.
    var id: String
    var name: String
    var controls: Controls
    var reachable: Bool

    var mode: Mode { controls == .snapshot ? .snapshot : .live }
}

/// A HomeKit service group (`HMServiceGroup`): its members show as one row.
nonisolated struct LightGroup: Identifiable, Equatable, Sendable {
    /// The group's UUID.
    var id: String
    var name: String
    /// Its services' UUIDs.
    var channelIDs: [String]
}

/// One HomeKit automation (`HMTrigger`) that touches the room, as plain values (A11, A12).
nonisolated struct RoomAutomation: Identifiable, Equatable, Sendable {
    /// Grouped in the Automations sheet as the mockup's sections.
    enum Group: Int, Sendable, CaseIterable {
        case someoneHere, empty, time, buttons, other
    }

    /// The trigger's UUID.
    var id: String
    var name: String
    var isEnabled: Bool
    var group: Group
    /// What starts it, briefly ("Sunset", "10:30 PM", a button's name); nil when unknown.
    var whenText: String?
    /// Its writes to this room's accessories; writes elsewhere aren't listed.
    var actions: [AutomationAction]
    /// It also acts outside this room (a home-wide "Leave Home"), so Pause leaves it alone (C4).
    var alsoElsewhere = false
    /// The whole automation as the draft card shows it, read from HomeKit (12); nil for one
    /// with nothing in this room to show.
    var draft: AutomationDraft?
    /// How its breaks are kept in HomeKit (F3i).
    var form = BreakForm.one
    /// The other automation that runs its scene, so a change to its actions changes both (F3o).
    var sharedWith: String?
    /// The room's service UUIDs its start and conditions use (a light's power starting it), for
    /// a device's Automations page (31).
    var usedChannelIDs: Set<String> = []
    /// The button presses that start it, and whether a key can run it from here (27); nil when no
    /// button in this room starts it.
    var buttonStart: ButtonStart?

    /// Every one of the room's channels it uses: in its start, conditions or actions (31).
    var channelIDs: Set<String> {
        usedChannelIDs.union(actions.map(\.channelID)).union(draft?.steps.map(\.channelID) ?? [])
    }
}

/// One write an automation makes.
nonisolated struct AutomationAction: Equatable, Sendable {
    /// The service's UUID.
    var channelID: String
    /// The service's (or accessory's) name.
    var targetName: String
    /// Power, when the action sets it.
    var on: Bool?
    /// Brightness or speed 0–100, when the action sets it.
    var level: Int?
    /// Any other value it sets, as text, for the read-only list.
    var detail: String?
}

nonisolated struct SensorReading: Identifiable, Equatable, Sendable {
    enum Kind: Int, Codable, Sendable, CaseIterable, Hashable {
        case occupancy, motion, temperature, humidity, airQuality, lightLevel

        var isPresence: Bool { self == .occupancy || self == .motion }
    }

    /// The characteristic's UUID.
    var id: String
    var kind: Kind
    /// Occupancy and motion: 1 or 0. Temperature in °C, humidity in %, light level in lux, air
    /// quality as HomeKit's 0 (unknown) to 5 (poor).
    var value: Double?
    var sensorName: String
    /// When the reading arrived (HomeKit doesn't say when the sensor took it).
    var updated: Date?
    /// Air quality only: PM2.5 density in µg/m³, from the same sensor, if it reports one.
    var pm25: Double?
    /// Whether the sensor's accessory is responding; an unreachable one's readings are dropped (A7).
    var accessoryReachable = true
    /// The accessory that reports it (19): pairs a temperature with the humidity from the same
    /// sensor, and puts the air quality on the purifier that measures it.
    var accessoryID: String?
    /// Motion only: a camera's or a doorbell's, which doesn't say how the room is used (F30, M1).
    var isCameras = false
}

nonisolated struct RoomScene: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case wakeUp, sleep, leave, arrive, other }
    var id: String
    var name: String
    var kind: Kind
    /// Every action in it matches its accessory's current value, within `SceneMatch`'s
    /// tolerances (16), as Apple Home lights a scene tile.
    var isActive = false
    /// When it last ran (`HMActionSet.lastExecutionDate`); nil if never.
    var lastRun: Date?
    /// For the app's own "<automation> Actions" scene; nil for an ordinary one.
    var source: AutomationSource?

    /// The automation that runs it, for its icon. Both are nil when it can't be told which one does.
    struct AutomationSource: Equatable, Sendable {
        var triggerID: String?
        var group: RoomAutomation.Group?
    }

    /// Why it can't be renamed here (F3c, N3); nil when it can.
    var whyNamed: String? {
        if source != nil { return String(localized: "This scene is an automation’s, so its name stays.") }
        return kind == .other ? nil : String(localized: "This is one of Apple Home’s own scenes, so its name stays.")
    }

    /// The scenes of these rooms, each once, though every room lists the home's.
    static func distinct(_ rooms: [RoomSnapshot]) -> [RoomScene] {
        var seen: Set<String> = []
        return rooms.flatMap { $0.homeScenes + $0.scenes + $0.automationScenes }.filter { seen.insert($0.id).inserted }
    }
}

/// An accessory as one row: a light (maybe with several channels, like a dual relay), a purifier,
/// a TV.
nonisolated struct Device: Identifiable, Equatable, Sendable {
    enum Kind: Codable, Sendable, Hashable {
        /// `powerSwitch`: an on/off channel shown as a switch with the outlets (31).
        /// `shade`, `lock` and `garageDoor`: only an automation's step (F3.19, F3.32); in the room each is a
        /// `RoomFixture`.
        case light, outlet, fan, purifier, humidifier, television, speaker, powerSwitch, shade, lock, garageDoor

        /// The lock or garage door an automation can lock or close (F3.32); nil for any other fixture.
        init?(securing fixture: RoomFixture.Kind) {
            switch fixture {
            case .lock: self = .lock
            case .garageDoor: self = .garageDoor
            case .shade, .outlet, .contact, .button, .vacuum: return nil
            }
        }

        /// The only thing an automation can do to it, for a lock or a garage door.
        var secured: AutomationDraft.Step.Secured? {
            switch self {
            case .lock: .locked
            case .garageDoor: .closed
            case .light, .outlet, .fan, .purifier, .humidifier, .television, .speaker, .powerSwitch, .shade: nil
            }
        }
    }

    /// The accessory's UUID.
    var id: String
    var name: String
    var kind: Kind
    var reachable: Bool
    /// When this app saw it stop responding, if it did while open.
    var unreachableSince: Date?
    var channels: [Channel]
    /// Whether it's one of the room's lights until someone says otherwise: true for a light bulb
    /// or a switch HomeKit marks as a light; false for any other outlet or switch, which may
    /// power a TV or a humidifier (it's listed, and added from the long-press menu).
    var roomLightByDefault = true
    /// A service group's row: how many lights it stands for ("Lamps 2"); nil for one accessory.
    var memberCount: Int?
    /// Small gray text after the name: a TV's speakers ("HomePods").
    var subtitle: String?
    enum MediaHardware: String, Decodable, Sendable {
        case appleTV, homePod, homePodMini, airPlay

        init?(manufacturer: String?, model: String?) {
            guard manufacturer?.lowercased().hasPrefix("apple") == true, let model else { return nil }
            let identifier = model.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "," }
            switch identifier {
            case let name where name.hasPrefix("appletv"): self = .appleTV
            case let name where name.hasPrefix("homepodmini") || name == "audioaccessory5,1": self = .homePodMini
            case let name where name.hasPrefix("homepod") || ["audioaccessory1,1", "audioaccessory1,2", "audioaccessory6,1"].contains(name):
                self = .homePod
            default: return nil
            }
        }

        var symbol: String {
            switch self {
            case .appleTV: "appletv"
            case .homePod: "homepod"
            case .homePodMini: "homepodmini"
            case .airPlay: "hifispeaker"
            }
        }
    }

    var mediaHardware: MediaHardware?
    var isHomePod: Bool { mediaHardware == .homePod || mediaHardware == .homePodMini }
    /// Playback reported by the accessory. Nil means the state is unavailable.
    var mediaPlaying: Bool? = nil
    var bridgePlayback: MediaPlayback?
    /// Power control for an Apple TV the Mac mini can switch. It stays with the TV's row even when
    /// the row shows a speaker's playback.
    var bridgePower: BridgePower?
    /// The television this row stands for with its Apple TV and speakers (21e); nil where Apple Home has none.
    var television: RoomTelevision?
    var tvSpeakerSymbols: [String] = []
    var hasFoldedSpeakers = false
    /// Its folded speakers are playing while the TV itself isn't (21).
    var speakersPlaying = false
    /// Its folded speakers' volumes, for a TV that has none of its own (21b).
    var speakerVolumes: [MediaVolume.Target] = []
    /// What its folded speakers are playing or have paused, for `holding` (21b).
    var speakerPlaybacks: [MediaPlayback] = []
    /// The popover is holding a folded speaker's paused playback.
    var speakersHeld = false
    var hasTVSpeakers: Bool { !tvSpeakerSymbols.isEmpty }
    /// For a row that stands for part of an accessory (one light channel of a relay) or for
    /// several (a service group): the accessories it came from. Item 1 stored which lights count
    /// by accessory UUID, so those choices still apply to the row (B7). Empty for a plain row,
    /// whose `id` is the accessory's own.
    var sourceAccessoryIDs: [String] = []

    var isOn: Bool { channels.contains { $0.isOn } }
    var onCount: Int { channels.filter(\.isOn).count }
}

/// One thing that turns on and off: a light bulb, one side of a relay, a purifier's fan.
nonisolated struct Channel: Identifiable, Equatable, Sendable {
    /// The service's UUID.
    var id: String
    var name: String
    var isOn: Bool
    /// 0–100: a light's brightness or a fan's speed; nil when it has none.
    var level: Int?
    /// An on/off channel (a switch, an outlet, or a light with only On), which Show As can move
    /// to the Air card or the outlets (A3, 31), and Add Relay can pair (31).
    var canBeFan = false
    /// HomeKit marks it as powering a fan (`associatedServiceType` Fan), so it's a fan row.
    var fanByAssociation = false
    /// Counted as a room light by default (B7): false for a switch or outlet channel HomeKit
    /// doesn't mark as a light.
    var lightByDefault = true
    /// A light's color (14): what it supports and shows; nil when it can't change color.
    var color: LightColor?
    /// What a light is in, where that says it's an accent (F42); nil for the rest.
    var hardware: LightHardware? = nil
    /// The level characteristic's step in percent of its range (a 3-speed purifier's 33.3); nil
    /// when it has none (17).
    var levelStep: Double?
    /// A purifier's mode, filter, lock and air quality (17); nil for anything else.
    var purifier: PurifierState?
    /// A fan's Auto / Manual, oscillation, direction and lock (18); nil for anything else (a
    /// relay channel shown as a fan has none: power alone).
    var fan: FanState?
    /// A humidifier's target, humidity, activity, lock and mute (22); nil for anything else.
    var humidifier: HumidifierState? = nil
}

/// What to set on one channel; nil leaves that part alone.
nonisolated struct ChannelWrite: Equatable, Sendable {
    var channelID: String
    var on: Bool?
    var level: Int?
    /// A color, a white or Adaptive (14).
    var color: LightColorChoice?
    /// A purifier's Auto or Manual (`TargetAirPurifierState`, 17), or a fan's (`TargetFanState`,
    /// 18), written before its speed.
    var purifierMode: PurifierMode?
    /// A purifier's or fan's Child Lock (`LockPhysicalControls`, 17, 18).
    var childLock: Bool?
    /// A fan's Oscillate (`SwingMode`, 18).
    var swing: Bool? = nil
    /// A fan's Direction (`RotationDirection`, 18): true for Air Up (clockwise, `FanDirection`, 18b).
    var reversed: Bool? = nil
    /// Resets a purifier's filter (`FilterResetChangeIndication`, 17).
    var resetFilter = false
    /// A humidifier's target humidity in percent (`RelativeHumidityHumidifierThreshold`, 22).
    var target: Int? = nil
    /// A humidifier's Mute (22).
    var mute: Bool? = nil
}
