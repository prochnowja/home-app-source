import Foundation

// F50, E9: Show As and Add Relay follow a person from one of their devices to another, as the bedtime
// scenes do. They stay where they were, in each device's `RoomLights`; this only passes on what changed.

/// What each switch shows as and which relay it has, by the recording Mac's hashed ID for it: no names,
/// and HomeKit's own IDs differ from device to device. Every part keeps when it was changed, and the
/// latest one stands.
nonisolated struct UsageShown: Codable, Equatable, Sendable {
    static let version = 1

    struct Choice: Codable, Equatable, Sendable {
        /// `ShownAs`, by name: a newer version may have more.
        struct Kind: Codable, Equatable, Sendable {
            var value: String
            var at: Int
        }

        struct Relay: Codable, Equatable, Sendable {
            /// Nil once it's removed.
            var device: String?
            var at: Int
        }

        var kind: Kind?
        var relay: Relay?
    }

    private(set) var version = Self.version
    private(set) var devices: [String: Choice] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard version <= Self.version else { throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "from a newer version") }
        devices = try values.decode([String: Choice].self, forKey: .devices)
    }

    #if DEBUG
    /// As a newer version of the app would write it, for the tests.
    init(version: Int) { self.version = version }
    #endif

    /// Always later than the one it replaces, whatever this device's clock says. A choice from before they
    /// were shared has no time of its own, so it's `nil`: anything chosen since stands over it.
    mutating func set(_ kind: ShownAs, of device: String, at now: Date?) {
        devices[device, default: Choice()].kind = .init(value: kind.rawValue, at: Self.time(now, after: devices[device]?.kind?.at))
    }

    mutating func set(relay: String?, of device: String, at now: Date?) {
        devices[device, default: Choice()].relay = .init(device: relay, at: Self.time(now, after: devices[device]?.relay?.at))
    }

    private static func time(_ now: Date?, after last: Int?) -> Int { max(now.map { Int($0.timeIntervalSince1970) } ?? 0, last.map { $0 + 1 } ?? 0) }

    /// The later of each part; the same whichever side asks.
    func merged(with other: Self) -> Self {
        var result = self
        result.devices.merge(other.devices) { a, b in
            Choice(kind: [a.kind, b.kind].compactMap(\.self).max { ($0.at, $0.value) < ($1.at, $1.value) },
                   relay: [a.relay, b.relay].compactMap(\.self).max { ($0.at, $0.device ?? "") < ($1.at, $1.device ?? "") })
        }
        return result
    }

    /// Switch → relay. Each device is in one pair at most, as in a room: of two devices' choices that
    /// can't both be, the later one stands. Only those still in the home count: one that was paired again has
    /// another ID, and its old one can't hold on to a relay.
    func relays(in home: Set<String>) -> [String: String] {
        var pairs: [String: String] = [:], taken: Set<String> = []
        let chosen = devices.compactMap { device, choice in choice.relay.flatMap { relay in relay.device.map { (device: device, relay: $0, at: relay.at) } } }
        for pair in chosen.sorted(by: { ($0.at, $0.device) > ($1.at, $1.device) }) where pair.device != pair.relay && home.isSuperset(of: [pair.device, pair.relay]) && taken.isDisjoint(with: [pair.device, pair.relay]) {
            pairs[pair.device] = pair.relay
            taken.formUnion([pair.device, pair.relay])
        }
        return pairs
    }

    /// A switch whose relay was picked for another one later has none, also once that one gives it up. Just
    /// later than its own choice, so every device says the same.
    mutating func settleRelays(in home: Set<String>) {
        let relays = relays(in: home)
        for (device, choice) in devices {
            if let relay = choice.relay?.device, home.isSuperset(of: [device, relay]), relays[device] == nil { set(relay: nil, of: device, at: nil) }
        }
    }
}

/// This device's choices as they are in its rooms, and what they were when they were last passed on.
nonisolated struct ShownKeeper: Codable, Equatable, Sendable {
    /// One of the home's services with what its room stores about it, by this device's IDs.
    struct Service: Equatable, Sendable {
        var service: String
        var room: String
        var kind: ShownAs
        var relay: String?
    }

    /// Something another device chose, to be stored in the room, unless it was changed there meanwhile.
    struct Change: Equatable, Sendable {
        enum Part: Equatable, Sendable {
            case kind(from: ShownAs, to: ShownAs)
            case relay(from: String?, to: String?)
        }

        var service: String
        var room: String
        var part: Part
    }

    private struct Last: Codable, Equatable {
        /// A device keeps the one it was matched with while both are there, so two that swap names, or one
        /// that has another before the Mac heard of it, keep their choices.
        var service: String
        /// In another room it has no choices yet: it isn't that they were taken back.
        var room: String
        var kind: String
        /// The relay's hashed ID.
        var relay: String?
        /// What another device chose, given to be stored here: once it is, it isn't this device's own change.
        var givenKind: String?
        var givenRelay: UsageShown.Choice.Relay?
    }

    private var last: [String: Last] = [:]

    init() {}

    /// Passes on what was changed here since, and gives what was changed elsewhere. What's stored here from
    /// before is passed on only where nothing is known of that device, and having chosen nothing says nothing.
    mutating func settle(_ services: [Service], keys: UsageKeys, directory: UsageDirectory, shown: inout UsageShown, now: Date) -> [Change] {
        let home = Set(directory.devices.filter { $0.key != nil }.map(\.id))
        let matched = match(services, keys: keys, directory: directory, home: home)
        let ids = Dictionary(matched.map { ($0.service.service, $0.id) }, uniquingKeysWith: { first, _ in first })
        let places = Dictionary(matched.map { ($0.id, $0.service) }, uniquingKeysWith: { first, _ in first })
        var changes: [Change] = []

        for (id, service) in matched {
            // A relay that can't be matched can't be passed on.
            let relay = service.relay.flatMap { ids[$0] }, canRelay = service.relay == nil || relay != nil
            var last = last[id].flatMap { $0.service == service.service && $0.room == service.room ? $0 : nil }
                ?? Last(service: service.service, room: service.room, kind: service.kind.rawValue, relay: relay)
            if last.givenKind == service.kind.rawValue { last.kind = service.kind.rawValue }
            if canRelay, let given = last.givenRelay, given.device == relay { last.relay = relay }
            (last.givenKind, last.givenRelay) = (nil, nil)

            if let theirs = shown.devices[id]?.kind {
                if theirs.value != service.kind.rawValue {
                    if last.kind != service.kind.rawValue {
                        shown.set(service.kind, of: id, at: now)
                    } else if let kind = ShownAs(rawValue: theirs.value) {
                        changes.append(Change(service: service.service, room: service.room, part: .kind(from: service.kind, to: kind)))
                        last.givenKind = theirs.value
                    }
                }
            } else if last.kind != service.kind.rawValue {
                shown.set(service.kind, of: id, at: now)
            } else if service.kind != .light {
                shown.set(service.kind, of: id, at: nil)
            }
            last.kind = service.kind.rawValue

            if canRelay {
                let theirs = shown.devices[id]?.relay
                if last.relay != relay {
                    // One that gave way to another pair is as good as removed.
                    if theirs == nil || theirs?.device != relay || shown.relays(in: home)[id] != relay { shown.set(relay: relay, of: id, at: now) }
                } else if theirs == nil, let relay {
                    shown.set(relay: relay, of: id, at: nil)
                }
                last.relay = relay
            }
            self.last[id] = last
        }

        // Once every change made here is in.
        shown.settleRelays(in: home)
        let relays = shown.relays(in: home)
        for (id, service) in matched where shown.devices[id]?.relay != nil {
            let theirs = relays[id], ours = service.relay.flatMap { ids[$0] }
            guard theirs != ours, service.relay == nil || ours != nil else { continue }
            // Only within a room, as when it's picked there.
            if let theirs, places[theirs]?.room != service.room { continue }
            changes.append(Change(service: service.service, room: service.room, part: .relay(from: service.relay, to: theirs.flatMap { places[$0]?.service })))
            last[id]?.givenRelay = .init(device: theirs, at: 0)
        }
        // The pairs that go make room for the ones that come.
        return changes.filter(\.isRemoval) + changes.filter { !$0.isRemoval }
    }

    /// Each service with the Mac's ID for it. Never a guess: one that shares its room, name and type with
    /// another isn't in it.
    private func match(_ services: [Service], keys: UsageKeys, directory: UsageDirectory, home: Set<String>) -> [(id: String, service: Service)] {
        var left = Dictionary(services.map { ($0.service, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: Service] = [:]
        for (id, last) in last.sorted(by: { $0.key < $1.key }) where home.contains(id) {
            if let service = left.removeValue(forKey: last.service) { result[id] = service }
        }
        for service in left.values.sorted(by: { $0.service < $1.service }) {
            if case .found(let entry) = directory.match(service.service, in: keys), result[entry.id] == nil { result[entry.id] = service }
        }
        return result.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

private nonisolated extension ShownKeeper.Change {
    var isRemoval: Bool { if case .relay(_, nil) = part { true } else { false } }
}
