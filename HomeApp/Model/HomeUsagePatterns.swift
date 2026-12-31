import Foundation

// Room Patterns (F16, F17): one room's shades and light level beside
// what Home Usage already has, in the same table of days by clock hours, so they can be read
// together and narrowed to the hours that match. Everything comes from what's already recorded.

/// A shade, for the room's card. Home Usage's kinds leave shades out.
nonisolated struct HomeUsageShade: Hashable, Identifiable, Sendable {
    /// Its HomeKit service on this device.
    var id: String
    var name: String
    var roomID: String

    /// The shades the rooms' cards show.
    static func make(_ rooms: [RoomSnapshot], choices: (String) -> RoomChoices) -> [HomeUsageShade] {
        rooms.flatMap { room in
            let hidden = choices(room.id).hiddenChannelIDs
            return room.fixtures.filter { $0.kind == .shade && !hidden.contains($0.id) }.map { HomeUsageShade(id: $0.id, name: $0.name, roomID: room.id) }
        }
    }
}

/// A level in each day's hour: how far a shade was open, or how bright it was.
nonisolated struct HomeUsageLevel: Equatable, Sendable {
    /// The level times the seconds at it.
    var sum: [Double]
    /// The seconds it was known.
    var known: [Int32]

    /// Over the time it was known; nil when that's too little to say.
    func average(_ days: some Sequence<Int>, _ hour: Int, least: Int32 = HomeUsageTally.least) -> Double? {
        var sum = 0.0, known = 0
        for day in days {
            sum += self.sum[day * 24 + hour]
            known += Int(self.known[day * 24 + hour])
        }
        return known >= max(least, 1) ? sum / Double(known) : nil
    }

    /// Over many hours: for each clock hour, some days.
    func average(_ days: [[Int]]) -> Double? {
        var sum = 0.0, known = 0
        for (hour, days) in days.enumerated() {
            for day in days {
                sum += self.sum[day * 24 + hour]
                known += Int(self.known[day * 24 + hour])
            }
        }
        return known >= Int(HomeUsageTally.least) ? sum / Double(known) : nil
    }
}

/// What the card shows for a room with a shade or a light sensor; nil for one without.
nonisolated struct HomeUsagePatterns: Equatable, Sendable {
    /// The room asked about, with its shades as this device has them.
    struct Room: Hashable, Sendable {
        var id: String
        var shades: [HomeUsageShade]
        /// Every light's services in it, also of ones hidden or left out here: they light it all the same.
        var lights: [String] = []
        /// The same for shades.
        var allShades: [String] = []
        /// The whole home's thermostats, whose heating reaches this room too (F34, Q3).
        var heating: [String] = []

        static func make(_ rooms: [RoomSnapshot], choices: (String) -> RoomChoices, saved: (String) -> SavedState = { _ in SavedState() }) -> [Room] {
            let shades = Dictionary(grouping: HomeUsageShade.make(rooms, choices: choices), by: \.roomID)
            let heating = rooms.flatMap { $0.thermostats.map(\.id) }
            return rooms.map { room in
                Room(id: room.id, shades: shades[room.id] ?? [], lights: RoomArrangement.lightChannelIDs(in: room, choices: choices(room.id), saved: saved(room.id)),
                     allShades: room.fixtures.filter { $0.kind == .shade }.map(\.id), heating: heating)
            }
        }
    }

    struct Shade: Equatable, Sendable {
        var shade: HomeUsageShade
        /// Nil when none of it was recorded.
        var open: HomeUsageTally?
        /// 0 is closed, 100 open.
        var position: HomeUsageLevel?
    }

    var shades: [Shade]
    /// Any shade open. It's shut only while all of them are known to be.
    var open: HomeUsageTally?
    /// How long any of the shades was recorded: what's open for most of the hour goes by that, since
    /// a tally counts only the time all of them were known.
    var openSeen: [Int32] = []
    /// How bright each light was while it was on, by the device's ID.
    var lightLevels: [String: HomeUsageLevel]
    /// In lux; nil without a light sensor.
    var brightness: HomeUsageLevel?
    /// The brightest hour of any day shown, which a full bar stands for.
    var brightest = 0.0
    /// What's daylight and what the lights add, once that's learned (R5). Without
    /// it the row has one color, and Bright Room, Dim Room and "about N from lights" go too.
    var split: HomeUsageLightSplit?

    /// Direct sun on a sensor reads thousands of lux, which would leave an evening's 20 too low to see.
    static let mostLux = 1000.0

    init?(_ room: Room, lights: [HomeUsageEntry], missing: [HomeUsageDevice], others: [HomeUsageEntry], shown: Range<Int>, keys: UsageKeys,
          snapshot: UsageSnapshot, clock: HomeUsageClock) {
        guard let first = clock.days.first?.range.lowerBound, let last = clock.days.last?.range.upperBound else { return nil }
        let history = snapshot.history, range = first..<last
        let found = room.shades.map { shade -> (HomeUsageShade, String?) in
            if case .found(let entry) = snapshot.directory.match(shade.id, in: keys) { (shade, entry.id) } else { (shade, nil) }
        }
        func tally(_ on: UsageActivity) -> HomeUsageTally {
            HomeUsageTally(amount: clock.seconds(on.runs.map { $0.start..<$0.end }), recorded: clock.seconds(on.recorded), spans: [])
        }
        shades = found.map { shade, id in
            let pieces = id.map { history.pieces($0, "position") } ?? []
            guard let id, !pieces.isEmpty else { return Shade(shade: shade) }
            return Shade(shade: shade, open: tally(history.activity(.open, of: [id])),
                         position: clock.level(pieces.map { UsageLevel(range: $0.start..<$0.end, level: $0.value) }))
        }
        let shadeIDs = found.compactMap(\.1).filter { !history.pieces($0, "position").isEmpty }
        open = shadeIDs.isEmpty ? nil : tally(history.activity(.open, of: shadeIDs))
        openSeen = clock.seen(shadeIDs, "position", history)

        let light = history.room(of: (lights + others).flatMap(\.main) + found.compactMap(\.1)).flatMap { RoomLux(history, room: $0, range: range) }
        guard !shades.isEmpty || light != nil else { return nil }
        lightLevels = Dictionary(lights.compactMap { entry in
            let levels = entry.main.map { clock.level(history.levels(of: [$0], during: .on)) }
            guard let first = levels.first else { return nil }
            let all = levels.dropFirst().reduce(first) { HomeUsageLevel(sum: zip($0.sum, $1.sum).map(+), known: zip($0.known, $1.known).map(+)) }
            return all.known.contains { $0 > 0 } ? (entry.device.id, all) : nil
        }, uniquingKeysWith: { first, _ in first })
        guard let light else { return }
        let brightness = clock.level(light.levels)
        self.brightness = brightness
        brightest = min(shown.flatMap { day in (0..<24).compactMap { brightness.average([day], $0) } }.max() ?? 0, Self.mostLux)
        // A light or a shade nobody recorded would be taken for daylight.
        func recorded(_ services: some Sequence<String>, _ what: String) -> [String]? {
            var ids: [String] = []
            for service in Set(services) {
                guard case .found(let entry) = snapshot.directory.match(service, in: keys), !history.pieces(entry.id, what).isEmpty else { return nil }
                ids.append(entry.id)
            }
            return ids.sorted()
        }
        let services = (lights.map(\.device) + missing).flatMap(\.subject.services) + room.lights
        guard let every = recorded(services, "power"), let moving = recorded(room.shades.map(\.id) + room.allShades, "position") else { return }
        let own = lights.map(\.main), rest = Set(every).subtracting(own.joined()).sorted()
        split = HomeUsageLightSplit(light, lights: own + rest.map { [$0] }, shades: moving, history: history, clock: clock)
    }

    /// The rows that start hidden (R2) are for the room's own four to stand out. Locks always do (D4).
    static func startsHidden(_ usage: HomeUsage) -> Set<HomeUsageType> { usage.patterns == nil ? HomeUsageHidden.others : HomeUsageHidden.patterns }

    /// Each shade's average, then theirs.
    func position(_ days: [Int], _ hour: Int) -> Double? {
        let known = shades.compactMap { $0.position?.average(days, hour) }
        return known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
    }
}

/// Any of a room's lights on, for Only When.
nonisolated struct HomeUsageLit: Equatable, Sendable {
    var tally: HomeUsageTally
    /// How long any of them was recorded, as `HomeUsagePatterns.openSeen`.
    var seen: [Int32]

    init?(_ lights: [String], _ history: UsageHistory, _ clock: HomeUsageClock) {
        guard !lights.isEmpty else { return nil }
        let on = history.activity(.on, of: lights)
        tally = HomeUsageTally(amount: clock.seconds(on.runs.map { $0.start..<$0.end }), recorded: clock.seconds(on.recorded), spans: [])
        seen = clock.seen(lights, "power", history)
    }
}

/// A room's light level for each 5 minutes: the average of its light sensors.
nonisolated struct RoomLux: Sendable {
    /// When the first 5 minutes begin.
    let start: Int
    var lux: [Double?]
    /// How many sensors each is from: one more or less moves the average without any light changing.
    var sensors: [Int8]

    /// Nil when the room has no light sensor.
    init?(_ history: UsageHistory, room: String, range: Range<Int>) {
        var slots = HomeUsageSlots(range), isThere = false
        for block in history.blocks {
            for (device, values) in block.averages where block.rooms[device] == room {
                guard let values = values["lightLevel"] else { continue }
                isThere = true
                slots.add(values, of: block)
            }
        }
        guard isThere else { return nil }
        start = slots.start
        sensors = slots.sensors
        lux = slots.averages
    }

    init(start: Int, lux: [Double?]) {
        self.start = start
        self.lux = lux
        sensors = lux.map { $0 == nil ? 0 : 1 }
    }

    func range(_ slot: Int) -> Range<Int> { start + slot * UsageBlock.slot..<start + (slot + 1) * UsageBlock.slot }

    var levels: [UsageLevel] { HomeUsageSlots.levels(lux, from: start) }
}

extension HomeUsageClock {
    /// For Only When: known on while any of them is seen on, whatever the others did.
    nonisolated func seen(_ ids: [String], _ what: String, _ history: UsageHistory) -> [Int32] {
        seconds(UsageRanges.union(ids.flatMap { history.pieces($0, what).map { $0.start..<$0.end } }))
    }

    /// These levels (in order, not touching) in each day's hour.
    nonisolated func level(_ levels: [UsageLevel]) -> HomeUsageLevel {
        var result = HomeUsageLevel(sum: .init(repeating: 0, count: lengths.count), known: .init(repeating: 0, count: lengths.count))
        each(levels.map(\.range)) { index, cell, seconds in
            result.sum[cell] += levels[index].level * Double(seconds)
            result.known[cell] += Int32(seconds)
        }
        return result
    }
}
