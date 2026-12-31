import Foundation

// What Home Usage is about (P3d): the home's devices by kind, with this device's own choices
// applied, so the same device is counted here as on its own Usage page.

nonisolated enum HomeUsageKind: String, CaseIterable, Identifiable, Sendable {
    case lights, media, air, heating, doors, locks

    /// Those with a row under By Kind and a page. Locks only have a row in All Together (F21, D2).
    static let listed: [HomeUsageKind] = [.lights, .media, .air, .heating, .doors]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lights: String(localized: "Lights")
        case .media: String(localized: "TVs and Speakers")
        case .air: String(localized: "Air")
        case .heating: String(localized: "Heating")
        case .doors: String(localized: "Doors")
        case .locks: String(localized: "Locks")
        }
    }

    /// Doors are times opened; everything else is a length of time. All Together has their time open.
    var isCounted: Bool { self == .doors }
}

nonisolated enum HomeUsageRange: Int, CaseIterable, Sendable {
    case week = 7, month = 30, quarter = 90

    var days: Int { rawValue }
}

/// What the squircle on a kind's page narrows it to (H5).
nonisolated enum HomeUsagePart: Hashable, Sendable {
    case all
    /// Lights, by whether the room was in use.
    case occupied, vacant
    /// TVs and speakers, by app; then speakers and TVs with no app named.
    case app(String), speakers, noApp
    case purifiers, fans, humidifiers
}

/// Which of the lights a page is about, where there are both main and secondary ones (F41, U2).
nonisolated enum HomeUsageLights: String, CaseIterable, Identifiable, Sendable {
    case main, secondary, all

    var id: String { rawValue }

    var name: String {
        switch self {
        case .main: LightRole.main.name
        case .secondary: LightRole.secondary.name
        case .all: String(localized: "All")
        }
    }

    /// Whether a device is one of these. Only lights are told apart.
    func has(_ device: HomeUsageDevice) -> Bool {
        self == .all || device.kind == .lights && device.isSecondary == (self == .secondary)
    }
}

nonisolated struct HomeUsageDevice: Identifiable, Hashable, Sendable {
    /// The room's ID and the row's.
    var id: String
    var name: String
    var room: String
    var roomID: String
    var kind: HomeUsageKind
    var subject: UsageSubject
    var isSpeaker = false
    /// A contact sensor's Alert When Open time, 0 for off: open longer than that is left open (D5).
    var alertMinutes = 0
    /// A light's kind (F41, U1), as it is now, for past days too (U9).
    var isSecondary = false
    /// A lock combined with a door that's listed, here or in another room: the Doors page has it there (F54, R2).
    var hasDoor = false
    /// The lights whose kind the row's menu picks (F42, A3): a group's are all of them.
    var lightIDs: [String] = []
    /// In its small line, where main and accent ones are listed together (F42, A5).
    var kindName: String { (isSecondary ? LightRole.secondary : .main).name }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Whether a part is about this device at all, recorded or not. Any light may have been on while
    /// its room was in use, and any TV may have played an app.
    func isIn(_ part: HomeUsagePart) -> Bool {
        switch part {
        case .purifiers: subject.kind == .purifier
        case .fans: subject.kind == .fan
        case .humidifiers: subject.kind == .humidifier
        case .speakers: isSpeaker
        case .app, .noApp: !isSpeaker
        case .all, .occupied, .vacant: true
        }
    }

    /// The rooms' devices as their cards show them: hidden ones and relays aren't there, a group is
    /// one light, a TV has its speakers folded in, and Show As has made each a light, a fan or a
    /// switch. A switch or an outlet isn't one of the kinds, unless it was added to the room's
    /// lights. Locks are a kind of their own, one combined with a door too; shades aren't here, and a
    /// freezer isn't a door (F54, R6).
    /// `roles` are a room's lights whose kind someone picked.
    static func make(_ rooms: [RoomSnapshot], choices: (String) -> RoomChoices, saved: (String) -> SavedState,
                     roles: (String) -> [String: LightRole] = { _ in [:] }) -> [HomeUsageDevice] {
        let locks = DoorLocks.active(rooms: rooms, pairs: Dictionary(rooms.map { ($0.id, choices($0.id).doorLocks) }, uniquingKeysWith: { first, _ in first }))
        var all = rooms.flatMap { room -> [HomeUsageDevice] in
            let choices = choices(room.id), saved = saved(room.id), roles = roles(room.id)
            let arranged = RoomArrangement.arrange(room, choices)
            func entry(_ kind: HomeUsageKind, _ device: Device) -> HomeUsageDevice? {
                UsageSubject.make(device, in: room, choices: choices).map {
                    HomeUsageDevice(id: room.id + "/" + device.id, name: device.name, room: room.name, roomID: room.id, kind: kind, subject: $0,
                                    isSpeaker: device.kind == .speaker)
                }
            }
            // A fixture's or a thermostat's service, as its popover stands in for it.
            func stand(_ id: String, _ name: String) -> Device {
                Device(id: id, name: name, kind: .outlet, reachable: true, unreachableSince: nil, channels: [])
            }
            var devices = arranged.lights.filter { $0.kind == .light || RoomLightsLogic.isIncluded($0, saved) }.compactMap { light in
                var made = entry(.lights, light)
                made?.isSecondary = LightRole.counted(light, chosen: roles) == .secondary
                made?.lightIDs = LightRole.ids(light)
                return made
            }
            // What's recorded is the Apple TV's and the speakers' playing, so the television doesn't join them here (21e, T12).
            var recorded = room
            recorded.televisions = []
            devices += RoomArrangement.arrange(recorded, choices).media.compactMap { entry(.media, $0) }
            devices += arranged.air.compactMap { entry(.air, $0) }
            devices += room.thermostats.compactMap { entry(.heating, stand($0.id, $0.name)) }
            for fixture in room.fixtures where [.contact, .garageDoor].contains(fixture.kind) && !choices.hiddenChannelIDs.contains(fixture.id) {
                // It's still recorded, and its own Usage page has it.
                if fixture.kind == .contact, ContactLogic.kind(fixture.id, choices) == .freezer { continue }
                guard var door = entry(.doors, stand(fixture.id, fixture.name)) else { continue }
                if fixture.kind == .contact {
                    door.subject = .contact(fixture.id, lock: locks[fixture.id]?.id)
                    door.alertMinutes = ContactLogic.alertMinutes(fixture.id, choices)
                }
                devices.append(door)
            }
            devices += room.fixtures.filter { $0.kind == .lock && !choices.hiddenChannelIDs.contains($0.id) }.compactMap { entry(.locks, stand($0.id, $0.name)) }
            return devices
        }
        let combined = Set(all.compactMap { $0.kind == .doors ? $0.subject.lock : nil })
        for index in all.indices where all[index].kind == .locks { all[index].hasDoor = !combined.isDisjoint(with: all[index].subject.services) }
        return all
    }
}
