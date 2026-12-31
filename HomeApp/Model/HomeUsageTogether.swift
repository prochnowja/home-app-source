import Foundation

// Home Usage's card with every type on one clock (P3, All Together):
// a row of 24 hours for each, averaged over the days shown. It's read from the same table as the
// kinds' pages (`HomeUsage.square`, `HomeUsage.moment`), once for each room and range.

/// A row of the card: the room being in use, its shades and light level, or a kind of device.
nonisolated enum HomeUsageType: String, CaseIterable, Identifiable, Sendable {
    case inUse, shade, brightness, lights, mainLights, secondaryLights, media, air, heating, doors, locks

    var id: String { rawValue }
    /// Nil for In Use, and for what only a room's card has.
    var kind: HomeUsageKind? {
        switch self {
        case .mainLights, .secondaryLights: .lights
        default: HomeUsageKind(rawValue: rawValue)
        }
    }

    /// Which lights are in its row: a room with both kinds has a row for each in place of Lights (F41, U4).
    var lights: HomeUsageLights {
        switch self {
        case .mainLights: .main
        case .secondaryLights: .secondary
        default: .all
        }
    }

    /// Those two rows.
    static let lightKinds: Set<HomeUsageType> = [.mainLights, .secondaryLights]

    /// The four a room with a shade or a light sensor is about (R2); the rest start hidden there.
    static let patterns: Set<HomeUsageType> = [.inUse, .shade, .brightness, .lights, .mainLights, .secondaryLights]

    /// Short enough for a row's label.
    var title: String {
        switch self {
        case .inUse: String(localized: "In Use")
        case .shade: String(localized: "Shade")
        case .brightness: String(localized: "Brightness")
        case .mainLights, .secondaryLights: lights.name
        case .media: String(localized: "TVs")
        default: spokenTitle
        }
    }

    var spokenTitle: String {
        switch self {
        case .shade: String(localized: "Window Shade")
        case .brightness: String(localized: "Room Brightness")
        case .mainLights: String(localized: "Main Lights")
        case .secondaryLights: String(localized: "Accent Lights")
        default: kind?.title ?? String(localized: "In Use")
        }
    }
}

nonisolated struct HomeUsageTogether: Equatable, Sendable {
    /// 24 hours on one color scale.
    struct Strip: Equatable, Sendable {
        var squares: [HomeUsage.Square]
        /// The strongest color.
        var most: Double
        /// When something was left open or unlocked in it (D5), in order.
        var left: [HomeUsageLeft] = []
        /// The hours of those, which get a dot.
        var dots: Set<Int> = []

        /// Compared with its own busiest hour, unless there's a full one to compare with.
        init(_ squares: [HomeUsage.Square], most: Double? = nil) {
            self.squares = squares
            self.most = most ?? squares.reduce(0) { if case .amount(let amount) = $1 { max($0, amount) } else { $0 } }
        }
    }

    /// What a type opens to.
    struct Row: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var strip: Strip
    }

    struct Lane: Equatable, Sendable, Identifiable {
        var type: HomeUsageType
        /// Time on, open or unlocked, how far open (0 to 100), or lux.
        var strip: Strip
        /// Most used first; none for In Use and Brightness, which are the room's own.
        var devices: [Row]
        /// By name. A row's ID is the room's.
        var rooms: [Row]
        /// For each clock hour, the days with enough of it recorded.
        var days: [[Int]]
        /// Of Brightness, the lux the lights add in each hour, nil where that can't be told; nil
        /// until it's learned (R5).
        var lights: [Double?]?
        var id: String { type.id }
    }

    /// What Only When found (R6).
    struct Match: Equatable, Sendable {
        /// Hours of single days, the days they're on, and of how many.
        var hours: Int
        var days: Int
        var of: Int
    }

    /// Only the types there are.
    let lanes: [Lane]
    /// Nil while it isn't narrowed.
    let match: Match?
    /// For each clock hour, the days its numbers are about.
    private let days: [[Int]]

    init(_ usage: HomeUsage, kinds present: Set<HomeUsageKind>, when: HomeUsageWhen = HomeUsageWhen(), sun: HomeUsageSun? = nil) {
        let isNarrowed = when.only(usage.topics(sun)).isActive
        let days = isNarrowed ? usage.matching(when, sun) : [[Int]](repeating: Array(usage.shown), count: 24)
        self.days = days
        match = isNarrowed ? Match(hours: days.reduce(0) { $0 + $1.count }, days: Set(days.joined()).count, of: usage.shown.count) : nil
        func strip(most: Double? = nil, _ square: (_ hour: Int) -> HomeUsage.Square) -> Strip {
            Strip((0..<24).map { days[$0].isEmpty ? .unmatched : square($0) }, most: most)
        }
        func strip(_ tallies: [HomeUsageTally], _ kind: HomeUsageKind?, most: Double? = nil) -> Strip {
            strip(most: most) { usage.square(tallies, kind, days[$0], $0) }
        }
        /// Compared with their own longest hour, or a lock's with a full one (D1, D2).
        func strip(_ open: HomeUsageOpen?, _ type: HomeUsageType) -> Strip {
            var strip = strip(most: type == .locks ? 3600 : nil) { usage.square(open, days[$0], $0) }
            strip.left = open?.left(days) ?? []
            strip.dots = Set(strip.left.flatMap(\.cells).filter { days[$0 % 24].contains($0 / 24) }.map { $0 % 24 })
            return strip
        }
        func recorded(_ known: [[Int32]]) -> [[Int]] {
            (0..<24).map { hour in days[hour].filter { day in known.contains { $0[day * 24 + hour] >= HomeUsageTally.least } } }
        }
        lanes = HomeUsageType.allCases.compactMap { type in
            switch type {
            case .inUse:
                guard !usage.inUse.isEmpty else { return nil }
                let tallies = usage.inUse.map(\.tally)
                return Lane(type: type, strip: strip(tallies, nil), devices: [],
                            rooms: usage.inUse.map { Row(id: $0.room.id, name: $0.room.name, strip: strip([$0.tally], nil)) }, days: recorded(tallies.map(\.recorded)))
            case .shade:
                guard let patterns = usage.patterns, !patterns.shades.isEmpty else { return nil }
                return Lane(type: type, strip: strip(most: 100) { usage.square(patterns.position(days[$0], $0), least: 0.5, days[$0], $0) },
                            devices: patterns.shades.map { shade in
                                Row(id: shade.shade.id, name: shade.shade.name,
                                    strip: strip(most: 100) { usage.square(shade.position?.average(days[$0], $0), least: 0.5, days[$0], $0) })
                            },
                            rooms: [], days: recorded(patterns.shades.compactMap(\.position?.known)))
            case .brightness:
                guard let patterns = usage.patterns, let brightness = patterns.brightness else { return nil }
                let strip = strip(most: patterns.brightest) { usage.square(brightness.average(days[$0], $0), least: 0.5, days[$0], $0) }
                return Lane(type: type, strip: strip, devices: [], rooms: [], days: recorded([brightness.known]), lights: patterns.split.map { split in
                    strip.squares.enumerated().map { hour, square in
                        guard case .amount(let lux) = square else { return nil }
                        return split.added(to: lux, days[hour], hour, of: brightness)
                    }
                })
            case .doors, .locks:
                guard let kind = type.kind, present.contains(kind) else { return nil }
                let entries = usage.entries(kind)
                // Longest first, then those with nothing recorded, as the other kinds.
                let used = entries.map { ($0.device, $0.open, $0.open?.tally.hours(usage.shown).knownSum ?? 0) }.sorted { ($0.2, $1.0.name) > ($1.2, $0.0.name) }
                let all = used.map { ($0.0, $0.1) } + usage.missing.filter { $0.kind == kind }.map { ($0, nil) }
                let rooms = usage.isRoom ? [] : Dictionary(grouping: all, by: \.0.roomID).map { id, own in
                    (HomeUsageRoom(id: id, name: own[0].0.room), HomeUsageOpen(own.compactMap(\.1), clock: usage.clock))
                }
                return Lane(type: type, strip: strip(kind == .doors ? usage.doors : usage.locks, type),
                            devices: all.map { Row(id: $0.id, name: $0.name, strip: strip($1, type)) },
                            rooms: rooms.sorted { HomeUsageRoom.isBefore($0.0, $1.0) }.map { Row(id: $0.id, name: $0.name, strip: strip($1, type)) },
                            days: recorded(entries.compactMap { $0.open?.tally.recorded }))
            case .lights, .mainLights, .secondaryLights, .media, .air, .heating:
                guard let kind = type.kind, present.contains(kind) else { return nil }
                // All rooms keep one row for their lights (F41, U4).
                if kind == .lights, Self.splitsLights(usage) == (type == .lights) { return nil }
                // One with nothing recorded has a row too, hatched.
                let entries = usage.entries(kind, type.lights), missing = usage.missing.filter { $0.kind == kind && type.lights.has($0) }
                let used = entries.map { ($0.device, $0.tallies[.all], $0.tallies[.all]?.hours(usage.shown).knownSum ?? 0) }
                    .sorted { ($0.2, $1.0.name) > ($1.2, $0.0.name) }
                let all = used.map { ($0.0, $0.1) } + missing.map { ($0, nil) }
                let rooms = Dictionary(grouping: all, by: \.0.roomID).map { id, own in
                    (HomeUsageRoom(id: id, name: own[0].0.room), own.compactMap(\.1))
                }
                let tallies = entries.compactMap { $0.tallies[.all] }
                return Lane(type: type, strip: strip(tallies, kind),
                            // A device can be on for a full hour.
                            devices: all.map { device, tally in
                                Row(id: device.id, name: device.name, strip: strip([tally].compactMap(\.self), kind, most: 3600))
                            },
                            rooms: rooms.sorted { HomeUsageRoom.isBefore($0.0, $1.0) }.map { Row(id: $0.id, name: $0.name, strip: strip($1, kind)) },
                            days: recorded(tallies.map(\.recorded)))
            }
        }
    }

    private static func splitsLights(_ usage: HomeUsage) -> Bool { usage.isRoom && usage.hasBothLights }

    // MARK: An hour's popover

    struct Moment: Equatable, Sendable {
        struct Line: Equatable, Sendable, Identifiable {
            var id: String
            var type: HomeUsageType
            /// Nil for the type itself.
            var device: String?
            /// Seconds on, open or unlocked, or lux; nil when it wasn't recorded.
            var amount: Double?
            /// How bright a light was or how far a shade was open meanwhile (0 to 100), or the lux
            /// the lights add.
            var level: Double?
            /// Of a door or a lock, the days it was open on, and of how many (D6).
            var days: Days?
            /// The latest time it was left open in this hour, and how many there were.
            var left: Left?
        }

        struct Days: Equatable, Sendable { var on: Int, of: Int }
        struct Left: Equatable, Sendable { var latest: HomeUsageLeft, count: Int }

        var hour: Int
        /// The one day it was recorded, or how many it's the average of.
        var day: Date?
        var averaged: Int
        /// On one day, how much of the hour was recorded when it wasn't all of it.
        var recorded: Int?
        /// Nothing from these days has reached this device yet.
        var isPending: Bool
        /// Only days that match are in it.
        var isMatch = false
        var lines: [Line]
    }

    /// Everything on in a clock hour, of the types shown: a room's devices, or the whole home's types.
    /// A room with a shade or a light sensor always says how those, In Use and the lights were (R8).
    func moment(_ hour: Int, of types: Set<HomeUsageType>, in usage: HomeUsage, isRoom: Bool) -> Moment {
        let patterns = usage.patterns, types = patterns == nil ? types : types.union(HomeUsageType.patterns)
        let lanes = lanes.filter { types.contains($0.type) }
        let recorded = Set(lanes.flatMap { $0.days[hour] })
        let one = recorded.count == 1 ? recorded.first : nil
        // One day is what happened then, as in a kind's own popover.
        let days = one.map { [$0] } ?? self.days[hour]
        var known = 0
        var lines: [Moment.Line] = []
        /// Seconds on or open: that one day's, or the average.
        func time(_ tally: HomeUsageTally) -> Double? {
            tally.perHour(days, hour).map { average in one.map { Double(tally.amount[$0 * 24 + hour]) } ?? average }
        }
        for lane in recorded.isEmpty ? [] : lanes {
            if let one {
                let own: [[Int32]] = switch lane.type {
                case .shade: patterns?.shades.compactMap(\.position?.known) ?? []
                case .brightness: [patterns?.brightness?.known].compactMap(\.self)
                case .inUse: usage.inUse.map(\.tally.recorded)
                default: lane.type.kind.map { usage.entries($0, lane.type.lights).compactMap { $0.tallies[.all]?.recorded } } ?? []
                }
                known = max(known, own.map { Int($0[one * 24 + hour]) }.max() ?? 0)
            }
            switch lane.type {
            case .shade:
                for shade in patterns?.shades ?? [] {
                    let open = shade.open.flatMap(time)
                    // How far while it was open, not over the whole hour.
                    let seconds = shade.open.map { open in days.reduce(0) { $0 + Double(open.amount[$1 * 24 + hour]) } } ?? 0
                    let far = shade.position.map { position in days.reduce(0) { $0 + position.sum[$1 * 24 + hour] } } ?? 0
                    lines.append(.init(id: shade.shade.id, type: lane.type, device: shade.shade.name, amount: open, level: seconds > 0 ? far / seconds : nil))
                }
            case .brightness:
                guard let brightness = patterns?.brightness else { continue }
                let lux = brightness.average(days, hour)
                lines.append(.init(id: lane.id, type: lane.type, amount: lux,
                                   level: lux.flatMap { patterns?.split?.added(to: $0, days, hour, of: brightness) }))
            case .doors, .locks:
                // Not recorded isn't closed or locked (D8), so it has a line too.
                func line(_ id: String, _ device: String?, _ open: HomeUsageOpen?) -> Moment.Line? {
                    let left = open?.left(days, hour) ?? [], amount: Double?
                    switch usage.square(open, days, hour) {
                    case .amount(let average): amount = open.flatMap { time($0.tally) } ?? average
                    case .nothing where left.isEmpty: return nil
                    case .nothing: amount = 0
                    case .skipped, .unmatched: return nil
                    case .notRecorded, .pending: amount = nil
                    }
                    let seen = days.filter { open?.tally.recorded[$0 * 24 + hour] ?? 0 >= HomeUsageTally.least }
                    let on = seen.count { open?.tally.amount[$0 * 24 + hour] ?? 0 > 0 }
                    return .init(id: id, type: lane.type, device: device, amount: amount,
                                 days: amount == nil || on == 0 ? nil : .init(on: on, of: seen.count),
                                 left: left.last.map { .init(latest: $0, count: left.count) })
                }
                if isRoom, let kind = lane.type.kind {
                    let all = usage.entries(kind).map { ($0.device, $0.open) } + usage.missing.filter { $0.kind == kind }.map { ($0, nil) }
                    lines += all.compactMap { line($0.id, $0.name, $1) }
                        .sorted { ($0.amount ?? -1, $1.device ?? "") > ($1.amount ?? -1, $0.device ?? "") }
                } else if let line = line(lane.id, nil, lane.type == .doors ? usage.doors : usage.locks) { lines.append(line) }
            case .inUse, .lights, .mainLights, .secondaryLights, .media, .air, .heating:
                let kind = lane.type.kind
                let tallies = kind.map { usage.entries($0, lane.type.lights).compactMap { $0.tallies[.all] } } ?? usage.inUse.map(\.tally)
                switch usage.square(tallies, kind, days, hour) {
                case .amount(let average):
                    if isRoom, let kind {
                        lines += usage.moment(kind, .all, lane.type.lights, row: .init(weekday: 0, days: days), hour: hour).lines.map {
                            .init(id: $0.id, type: lane.type, device: $0.device.name, amount: $0.amount,
                                  level: kind == .lights ? patterns?.lightLevels[$0.device.id]?.average(days, hour, least: 1) : nil)
                        }
                    } else {
                        let happened = one.map { day in tallies.reduce(0.0) { $0 + Double($1.amount[day * 24 + hour]) } }
                        lines.append(.init(id: lane.id, type: lane.type, amount: happened ?? average))
                    }
                case .notRecorded, .pending: lines.append(.init(id: lane.id, type: lane.type))
                case .nothing where lane.type == .inUse && usage.hasWhen: lines.append(.init(id: lane.id, type: lane.type, amount: 0))
                case .nothing, .skipped, .unmatched: break
                }
            }
        }
        let length = one.map { Int(usage.clock.lengths[$0 * 24 + hour]) } ?? 0
        return Moment(hour: hour, day: one.map { usage.clock.days[$0].start }, averaged: recorded.count, recorded: known < length - 60 ? known : nil,
                      isPending: !lanes.isEmpty && lanes.allSatisfy { $0.strip.squares[hour] == .pending }, isMatch: match != nil, lines: lines)
    }
}

/// The types hidden from the card, for each room and for all of them, kept on this device only.
nonisolated struct HomeUsageHidden {
    /// What starts hidden in a room with a shade or a light sensor (R2).
    static let patterns: Set<HomeUsageType> = Set(HomeUsageType.allCases).subtracting(HomeUsageType.patterns)
    /// And anywhere else (D4).
    static let others: Set<HomeUsageType> = [.locks]
    /// Saved with a choice since Locks has a row. One without it was made before, so Locks starts hidden there too.
    private static let knowsLocks = "+locks"
    /// And since a room's lights can be two rows. Without it, those are as Lights was (F41, U4).
    private static let knowsKinds = "+kinds"

    private let defaults: UserDefaults
    private let key: String
    private var types: [String: Set<HomeUsageType>]

    init(_ defaults: UserDefaults = .standard, isSample: Bool = false) {
        self.defaults = defaults
        // The sample home's choices aren't the real one's.
        key = isSample ? "homeUsageHidden.sample" : "homeUsageHidden"
        let saved = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        types = saved.mapValues { names in
            var types = Set(names.compactMap(HomeUsageType.init))
            if !names.contains(Self.knowsLocks) { types.formUnion(Self.others) }
            return names.contains(Self.knowsKinds) ? types : Self.kept(types, .lights)
        }
    }

    /// By the room's ID; nil for all rooms. `initial` is for one where nothing was chosen yet.
    subscript(room: String?, initial initial: Set<HomeUsageType> = []) -> Set<HomeUsageType> {
        get { types[room ?? "all"] ?? initial }
        set {
            // Showing everything is a choice too.
            types[room ?? "all"] = newValue
            defaults.set(types.mapValues { $0.map(\.rawValue).sorted() + [Self.knowsLocks, Self.knowsKinds] }, forKey: key)
        }
    }

    mutating func toggle(_ type: HomeUsageType, in room: String?, initial: Set<HomeUsageType> = []) {
        self[room, initial: initial] = Self.kept(self[room, initial: initial].symmetricDifference([type]), type)
    }

    /// Lights and its two rows go together, whichever the room has now: a light's kind can change that.
    /// Lights is hidden while both of the others are.
    private static func kept(_ types: Set<HomeUsageType>, _ changed: HomeUsageType) -> Set<HomeUsageType> {
        let kinds = HomeUsageType.lightKinds
        if changed == .lights { return types.contains(.lights) ? types.union(kinds) : types.subtracting(kinds) }
        guard kinds.contains(changed) else { return types }
        return types.isSuperset(of: kinds) ? types.union([.lights]) : types.subtracting([.lights])
    }

    /// Hides the others the room has. What it doesn't have stays as it was, for when it does.
    mutating func showOnly(_ type: HomeUsageType, of all: [HomeUsageType], in room: String?, initial: Set<HomeUsageType> = []) {
        let types = self[room, initial: initial].union(all).subtracting([type])
        self[room] = Self.kept(types, all.contains(.lights) ? .lights : all.first(where: HomeUsageType.lightKinds.contains) ?? type)
    }
}
