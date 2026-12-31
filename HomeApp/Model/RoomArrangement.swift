import Foundation

/// What a room stores about how it's shown (A2, A3, A10, C3), as plain values from `RoomLights`.
nonisolated struct RoomChoices: Equatable, Sendable {
    var hiddenChannelIDs: Set<String> = []
    var fanChannelIDs: Set<String> = []
    var pinnedSceneIDs: Set<String> = []
    /// Pinned scenes marked "Use Vacuum Symbol" (C3).
    var vacuumSceneIDs: Set<String> = []
    /// Each wall switch's relay (31), by channel: switch → relay. Only what someone picked.
    var relays: [String: String] = [:]
    /// On/off channels shown as switches with the outlets (31, Show As Switch).
    var switchChannelIDs: Set<String> = []
    /// Each contact sensor's Show As (35), by service; Sensor isn't listed.
    var contactKinds: [String: ContactKind] = [:]
    /// Each contact sensor's Alert When Open (35) in minutes, 0 for Off, where someone picked one.
    var openAlerts: [String: Int] = [:]
    /// Each door combined with its lock (35): contact sensor → lock. Only what someone picked.
    var doorLocks: [String: String] = [:]
    /// Other rooms' devices that this one shows too (F53). Only locks are offered it.
    var sharedDevices: Set<String> = []

    /// Every relay's channel ID.
    var relayIDs: Set<String> { Set(relays.values) }

    /// Whether a scene shows the vacuum symbol (C3): only a pinned scene marked by hand, never
    /// from its name.
    func isVacuum(_ sceneID: String) -> Bool {
        pinnedSceneIDs.contains(sceneID) && vacuumSceneIDs.contains(sceneID)
    }
}

/// An accessory with hidden channels, for "Hidden Devices" (A2).
nonisolated struct HiddenDevice: Identifiable, Equatable, Sendable {
    /// The accessory's UUID.
    var id: String
    var name: String
    var channelIDs: [String]
}

/// What an on/off channel shows as (31): a light in the room's Lights, a fan on Air, or a switch
/// with the outlets.
nonisolated enum ShownAs: String, Sendable, CaseIterable {
    case light, fan, powerSwitch
}

/// A relay pair as `RoomLights.relayPairs` stores it: "<switch channel> <relay channel>" (31).
nonisolated enum RelayPairs {
    static func encode(switchID: String, relayID: String) -> String { switchID + " " + relayID }

    /// Switch → relay; malformed entries and a channel paired with itself are skipped.
    static func decode(_ stored: [String]) -> [String: String] {
        var relays: [String: String] = [:]
        for entry in stored {
            let parts = entry.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 2, parts[0] != parts[1] else { continue }
            relays[parts[0]] = parts[1]
        }
        return relays
    }
}

/// The room as the screen lays it out: hidden channels gone, fan channels on Air, service groups
/// as one row, a TV with its speakers folded in, and only chips that can be trusted. A relay (31)
/// is in none of it: it lives in its switch's popover.
nonisolated struct ArrangedRoom: Equatable, Sendable {
    var sensors: [SensorReading]
    var scenes: [RoomScene]
    var lights: [Device]
    var air: [Device]
    var media: [Device]
    var hidden: [HiddenDevice]
    /// On/off channels shown as switches (31): squircles with the outlets, out of the room's
    /// lights and All Off.
    var switches: [Device] = []
}

/// A channel the Add Relay page offers (31): the room's on/off channel, with its accessory's name.
nonisolated struct RelayCandidate: Identifiable, Equatable, Sendable {
    var channel: Channel
    var accessoryName: String
    var reachable: Bool

    var id: String { channel.id }
}

/// Turns a room's snapshot and its stored choices into rows. Pure, so it's tested without HomeKit.
/// Nothing here looks at names: what a row is comes from HomeKit's types and the stored choices.
nonisolated enum RoomArrangement {
    /// Outlet fixtures are presented only while their channels are outside the room's Lights and Air.
    /// A switch shown as one (31), and a relay, are never an outlet squircle of their own too.
    static func fixtures(in room: RoomSnapshot, arranged: ArrangedRoom, choices: RoomChoices,
                         saved: SavedState) -> [RoomFixture] {
        let airIDs = Set(arranged.air.flatMap { $0.channels.map(\.id) })
        let lightIDs = Set(arranged.lights.filter { $0.memberCount != nil || RoomLightsLogic.isIncluded($0, saved) }
            .flatMap { $0.channels.map(\.id) })
        let switchIDs = Set(arranged.switches.flatMap { $0.channels.map(\.id) })
        let relayIDs = Set(activeRelays(choices, lights: room.lights).values)
        return room.fixtures.filter { fixture in
            !choices.hiddenChannelIDs.contains(fixture.id) && !relayIDs.contains(fixture.id)
                && (fixture.kind != .outlet
                    || (!airIDs.contains(fixture.id) && !lightIDs.contains(fixture.id) && !switchIDs.contains(fixture.id)))
        }
    }

    /// Whether a row of the room's Lights is a light and not a plug that may power anything (F62): one HomeKit
    /// marks as a light, or one someone added to the room's lights.
    static func isShownAsLight(_ row: Device, _ saved: SavedState) -> Bool {
        row.kind != .outlet || row.channels.allSatisfy(\.lightByDefault) || RoomLightsLogic.isIncluded(row, saved)
    }

    /// What the room shows a channel as where HomeKit lists it as something else: an outlet or a Switch
    /// (37), a plug that's a light, and a plug or switch that's a fan (F62).
    static func plugs(in room: RoomSnapshot, choices: RoomChoices, saved: SavedState) -> [String: Device.Kind] {
        let arranged = arrange(room, choices)
        var plugs: [String: Device.Kind] = [:]
        for channel in arranged.switches.flatMap(\.channels) { plugs[channel.id] = .powerSwitch }
        for fixture in fixtures(in: room, arranged: arranged, choices: choices, saved: saved) where fixture.kind == .outlet {
            plugs[fixture.id] = .outlet
        }
        let outlets = Set(room.lights.filter { $0.kind == .outlet }.flatMap { $0.channels.map(\.id) })
        for channel in arranged.lights.filter({ isShownAsLight($0, saved) }).flatMap(\.channels) where outlets.contains(channel.id) && plugs[channel.id] == nil {
            plugs[channel.id] = .light
        }
        for channel in arranged.air.filter({ $0.kind == .fan }).flatMap(\.channels) where channel.canBeFan && !channel.fanByAssociation { plugs[channel.id] = .fan }
        return plugs
    }

    /// The services that light the room, also of hidden lights: a plug's only where it's shown as a light (F62).
    static func lightChannelIDs(in room: RoomSnapshot, choices: RoomChoices, saved: SavedState) -> [String] {
        var all = choices
        all.hiddenChannelIDs = []
        let plugs = plugs(in: room, choices: all, saved: saved)
        return room.lights.flatMap { device in device.channels.map(\.id).filter { device.kind == .light || plugs[$0] == .light } }
    }

    static func arrange(_ room: RoomSnapshot, _ given: RoomChoices) -> ArrangedRoom {
        var choices = given
        choices.relays = activeRelays(given, lights: room.lights)
        let relayIDs = choices.relayIDs
        // A relay isn't listed under Hidden Devices either, even if it was hidden before (31).
        let hidden = (room.lights + room.air + room.media).compactMap { device -> HiddenDevice? in
            let ids = hideIDs(device).filter { choices.hiddenChannelIDs.contains($0) && !relayIDs.contains($0) }
            return ids.isEmpty ? nil : HiddenDevice(id: device.id, name: device.name, channelIDs: ids)
        }
        let (lights, fans, switches) = lightRows(room.lights, groups: room.lightGroups, choices)
        let air = fans + room.air.compactMap { visible($0, choices) }
        return ArrangedRoom(sensors: chips(room.sensors), scenes: scenes(room, choices), lights: lights,
                            air: air, media: media(room.media.compactMap { visible($0, choices) }, room.televisions), hidden: hidden,
                            switches: switches)
    }

    /// An on/off channel is a fan when HomeKit says it powers one or it was marked Show As Fan (A3).
    static func isFan(_ channel: Channel, _ choices: RoomChoices) -> Bool {
        channel.canBeFan && (channel.fanByAssociation || choices.fanChannelIDs.contains(channel.id))
    }

    /// What an on/off channel shows as (31): a fan as above, a switch when marked Show As Switch,
    /// else a light.
    static func shownAs(_ channel: Channel, _ choices: RoomChoices) -> ShownAs {
        if isFan(channel, choices) { return .fan }
        if channel.canBeFan, choices.switchChannelIDs.contains(channel.id) { return .powerSwitch }
        return .light
    }

    /// Show As (31) is offered for an on/off channel (a light with only On, a switch or an
    /// outlet), except one HomeKit itself marks as powering a fan.
    static func offersShowAs(_ device: Device) -> Bool {
        device.memberCount == nil && device.channels.count == 1
            && device.channels[0].canBeFan && !device.channels[0].fanByAssociation
    }

    // MARK: Relays (31)

    /// The stored pairs whose switch and relay are both among the room's light channels, each
    /// channel in one pair at most (the first stored wins); a pair whose switch or relay left the
    /// room does nothing, so the other comes back as it was.
    static func activeRelays(_ choices: RoomChoices, lights: [Device]) -> [String: String] {
        let present = Set(lights.flatMap { $0.channels.map(\.id) })
        var used: Set<String> = []
        var active: [String: String] = [:]
        for (switchID, relayID) in choices.relays.sorted(by: { $0.key < $1.key })
        where present.contains(switchID) && present.contains(relayID) && switchID != relayID
            && !used.contains(switchID) && !used.contains(relayID) {
            active[switchID] = relayID
            used.formUnion([switchID, relayID])
        }
        return active
    }

    /// The device's relay as a row of its own (its channel's name on a relay with several, else
    /// the accessory's), or nil when it has none.
    static func relay(of device: Device, in room: RoomSnapshot, choices: RoomChoices) -> Device? {
        guard device.memberCount == nil, device.channels.count == 1,
              let relayID = activeRelays(choices, lights: room.lights)[device.channels[0].id],
              let source = room.lights.first(where: { $0.channels.contains { $0.id == relayID } }),
              let channel = source.channels.first(where: { $0.id == relayID }) else { return nil }
        let split = source.channels.count > 1
        return Device(id: split ? channel.id : source.id, name: split ? channel.name : source.name, kind: .light,
                      reachable: source.reachable, unreachableSince: source.unreachableSince, channels: [channel],
                      roomLightByDefault: false, sourceAccessoryIDs: split ? [source.id] : [])
    }

    /// Add Relay… (A1) is offered for one on/off channel that isn't a relay and has none.
    static func offersAddRelay(_ device: Device, in room: RoomSnapshot, choices: RoomChoices) -> Bool {
        guard device.memberCount == nil, device.channels.count == 1, device.channels[0].canBeFan else { return false }
        let active = activeRelays(choices, lights: room.lights)
        let id = device.channels[0].id
        return active[id] == nil && !active.values.contains(id)
    }

    /// What Add Relay… lists (A1): the room's other on/off channels that aren't a relay yet and
    /// have none of their own, hidden ones too (a relay is often hidden today), in the room's
    /// order, each with its accessory's name.
    static func relayCandidates(for device: Device, in room: RoomSnapshot, choices: RoomChoices) -> [RelayCandidate] {
        guard offersAddRelay(device, in: room, choices: choices) else { return [] }
        let active = activeRelays(choices, lights: room.lights)
        let taken = Set(active.keys).union(active.values).union(device.channels.map(\.id))
        return room.lights.flatMap { source in
            source.channels.filter { $0.canBeFan && !taken.contains($0.id) }.map {
                RelayCandidate(channel: $0, accessoryName: source.name, reachable: source.reachable)
            }
        }
    }

    /// What "Hide" stores for a row (A2): its channels, so one side of a relay can be hidden, or
    /// the accessory's own UUID for a device with no channels (a TV with no power switch), so
    /// every row's Hide works the same way.
    static func hideIDs(_ device: Device) -> [String] {
        device.channels.isEmpty ? [device.id] : device.channels.map(\.id)
    }

    /// The device without its hidden channels; nil when nothing's left of a device that had any,
    /// or when a device with no channels was hidden.
    private static func visible(_ device: Device, _ choices: RoomChoices) -> Device? {
        var device = device
        guard !device.channels.isEmpty else { return choices.hiddenChannelIDs.contains(device.id) ? nil : device }
        device.channels.removeAll { choices.hiddenChannelIDs.contains($0.id) }
        return device.channels.isEmpty ? nil : device
    }

    /// One row per light (A4): a service group's members as one row where its first member was,
    /// an accessory with several light channels as a row each, fan channels moved out to Air,
    /// switch channels out to the outlets (31), and relays in none (31). `choices.relays` are the
    /// room's active pairs.
    private static func lightRows(_ devices: [Device], groups: [LightGroup], _ choices: RoomChoices)
        -> (lights: [Device], fans: [Device], switches: [Device]) {
        var fans: [Device] = []
        var switches: [Device] = []
        let relayIDs = choices.relayIDs
        // Each accessory's visible light channels, in order.
        var remaining: [(device: Device, channels: [Channel])] = []
        for device in devices {
            let visibleChannels = device.channels.filter { !choices.hiddenChannelIDs.contains($0.id) && !relayIDs.contains($0.id) }
            let split = device.channels.count > 1
            for channel in visibleChannels {
                switch shownAs(channel, choices) {
                case .fan:
                    // Its relay is its source (18), so the light on the relay's other side is the fan's light.
                    fans.append(Device(id: channel.id, name: split ? channel.name : device.name, kind: .fan,
                                       reachable: device.reachable, unreachableSince: device.unreachableSince, channels: [channel],
                                       roomLightByDefault: false, sourceAccessoryIDs: [device.id]))
                case .powerSwitch:
                    // The same ID as its light row, so its icon and room-light choices follow it.
                    switches.append(Device(id: split ? channel.id : device.id, name: split ? channel.name : device.name,
                                           kind: .powerSwitch, reachable: device.reachable,
                                           unreachableSince: device.unreachableSince, channels: [channel],
                                           roomLightByDefault: false, sourceAccessoryIDs: split ? [device.id] : []))
                case .light:
                    break
                }
            }
            remaining.append((device, visibleChannels.filter { shownAs($0, choices) == .light }))
        }

        // A group needs two visible members to be one row; with fewer, its member is a plain row.
        let lightChannelIDs = Set(remaining.flatMap { $0.channels.map(\.id) })
        var groupOf: [String: LightGroup] = [:]
        for group in groups {
            let members = group.channelIDs.filter { lightChannelIDs.contains($0) && groupOf[$0] == nil }
            guard members.count >= 2 else { continue }
            for id in members { groupOf[id] = LightGroup(id: group.id, name: group.name, channelIDs: members) }
        }

        var rows: [Device] = []
        var placedGroups: Set<String> = []
        for (device, channels) in remaining {
            let own = channels.filter { groupOf[$0.id] == nil }
            for channel in channels {
                guard let group = groupOf[channel.id], !placedGroups.contains(group.id) else { continue }
                placedGroups.insert(group.id)
                rows.append(groupRow(group, remaining))
            }
            // A row's ID follows the accessory, not what's visible: an accessory with several
            // channels gives each row its channel's ID, so hiding one side of a relay or moving
            // it to Air never changes the other's ID (and what's stored under it).
            let split = device.channels.count > 1
            for channel in own {
                rows.append(Device(id: split ? channel.id : device.id,
                                   name: split ? channel.name : device.name,
                                   kind: device.kind, reachable: device.reachable, unreachableSince: device.unreachableSince,
                                   channels: [channel], roomLightByDefault: device.roomLightByDefault && channel.lightByDefault,
                                   sourceAccessoryIDs: split ? [device.id] : []))
            }
        }
        return (rows, fans, switches)
    }

    /// Every channel row of each accessory that shows as a row per channel (a relay), as
    /// `lightRows` makes it with nothing hidden, moved to Air or grouped: what each row would be
    /// if it came back as a light (C6).
    static func channelRows(_ devices: [Device]) -> [Device] {
        devices.filter { $0.channels.count > 1 }.flatMap { device in
            device.channels.map { channel in
                Device(id: channel.id, name: channel.name, kind: device.kind, reachable: device.reachable,
                       unreachableSince: device.unreachableSince, channels: [channel],
                       roomLightByDefault: device.roomLightByDefault && channel.lightByDefault,
                       sourceAccessoryIDs: [device.id])
            }
        }
    }

    private static func groupRow(_ group: LightGroup, _ remaining: [(device: Device, channels: [Channel])]) -> Device {
        let members = remaining.flatMap { entry in
            entry.channels.filter { group.channelIDs.contains($0.id) }.map { (device: entry.device, channel: $0) }
        }
        var accessories: [String] = []
        for member in members where !accessories.contains(member.device.id) { accessories.append(member.device.id) }
        return Device(id: group.id, name: group.name, kind: .light,
                      reachable: members.allSatisfy(\.device.reachable),
                      unreachableSince: members.compactMap(\.device.unreachableSince).max(),
                      channels: members.map(\.channel),
                      roomLightByDefault: members.allSatisfy { $0.device.roomLightByDefault && $0.channel.lightByDefault },
                      memberCount: members.count, sourceAccessoryIDs: accessories)
    }

    /// With a TV, the room's speakers are its sound: no rows of their own, their names after the
    /// TV's ("HomePods" when they're all HomePods). With no TV, speakers keep their rows (A9).
    /// The first television in Apple Home joins them in the one row (21e, T1).
    private static func media(_ devices: [Device], _ televisions: [RoomTelevision]) -> [Device] {
        func row(of television: RoomTelevision) -> Device? { devices.first { $0.channels.contains { $0.id == television.id } } }
        let boxes = devices.filter { $0.kind == .television && ($0.mediaHardware == .appleTV || $0.bridgePlayback != nil) }
        let joined = boxes.isEmpty ? televisions.first { row(of: $0) != nil } : televisions.first
        // The television the Apple TV is plugged into isn't a second TV here (F3g, N5). A second one is.
        let others = Set(televisions.filter { $0.id != joined?.id }.compactMap { row(of: $0)?.id })
        let devices = boxes.isEmpty ? devices : devices.filter { $0.kind != .television || boxes.contains($0) || others.contains($0.id) }
        let tv = boxes.first { $0.bridgePlayback != nil } ?? boxes.first ?? joined.flatMap(row) ?? devices.first { $0.kind == .television }
        guard let tv else { return devices }
        // Keep bridged speakers actionable beside a TV whose popover has no player: only one with
        // its own bridge row, or its television, has one for the speakers that fold into it.
        let hasPlayer = tv.bridgePlayback != nil || joined != nil
        let speakers = devices.filter { $0.kind == .speaker && (hasPlayer || $0.bridgePlayback == nil) }
        let speakerIDs = Set(speakers.map(\.id))
        var rows = devices.filter { !speakerIDs.contains($0.id) }
        guard let index = rows.firstIndex(where: { $0.id == tv.id }) else { return rows }
        if let joined {
            rows[index].television = joined
            rows[index].name = String(localized: "TV")
        }
        guard !speakers.isEmpty else { return rows }

        let playingSpeakers = speakers.filter { $0.reachable && $0.mediaPlaying == true }
        if !playingSpeakers.isEmpty {
            rows[index].mediaPlaying = true
            rows[index].speakersPlaying = tv.bridgePlayback?.isPlaying != true
        }
        if hasPlayer, tv.bridgePlayback?.isPlaying != true,
           let playback = playingSpeakers.compactMap(\.bridgePlayback).first {
            rows[index].bridgePlayback = playback
            rows[index].reachable = true
        }
        rows[index].speakerPlaybacks = speakers.compactMap(\.bridgePlayback)
        rows[index].speakerVolumes = speakers.compactMap(\.bridgePlayback).compactMap { playback in
            guard playback.availability == .available, let id = playback.source?.id else { return nil }
            return playback.volume.map { MediaVolume.Target(id: id, level: $0) }
        }
        rows[index].tvSpeakerSymbols = speakers.prefix(2).map { $0.mediaHardware?.symbol ?? "hifispeaker" }
        rows[index].hasFoldedSpeakers = true
        if speakers.allSatisfy(\.isHomePod) {
            rows[index].subtitle = speakers.count == 1 ? String(localized: "HomePod") : String(localized: "HomePods")
        } else {
            rows[index].subtitle = speakers.map(\.name).formatted(.list(type: .and))
        }
        return rows
    }

    /// Occupancy takes precedence over motion when both report detection.
    static func chips(_ sensors: [SensorReading]) -> [SensorReading] {
        let live = sensors.filter(\.accessoryReachable)
        let detected = live.first { $0.kind == .occupancy && $0.value == 1 }
            ?? live.first { $0.kind == .motion && $0.value == 1 }
        return [detected].compactMap { $0 } + live.filter { !$0.kind.isPresence }
    }

    /// The scenes that touch the room, then those pinned to it (A10).
    private static func scenes(_ room: RoomSnapshot, _ choices: RoomChoices) -> [RoomScene] {
        let shown = Set(room.scenes.map(\.id))
        return room.scenes + room.homeScenes.filter { choices.pinnedSceneIDs.contains($0.id) && !shown.contains($0.id) }
    }
}

/// What a device's popover rows write (31): power for exactly the channels given, so a switch's
/// row never reaches its relay, a relay's row never reaches its switch, and a group member's row
/// sets only that member.
nonisolated enum DeviceWrites {
    static func power(_ on: Bool, _ channels: [Channel]) -> [ChannelWrite] {
        channels.map { ChannelWrite(channelID: $0.id, on: on, level: nil) }
    }
}
