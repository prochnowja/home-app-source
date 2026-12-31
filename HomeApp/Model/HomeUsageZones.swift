import Foundation

// Zones on the Air page (F36, Z1 to Z5): how long a purifier's own
// rating was in each zone, by clock hour. A rating can change every minute or two, so it's timed by
// when it was recorded, never looked at now and then.

/// A purifier's or an air quality sensor's rating, best first, as HomeKit numbers them. Its 0 is
/// unknown, which isn't a zone.
nonisolated enum HomeUsageZone: Int, CaseIterable, Identifiable, Sendable {
    case excellent = 1, good, fair, inferior, poor

    var id: Int { rawValue }

    init?(rating: Double) { self.init(rawValue: Int(exactly: rating) ?? 0) }
}

/// How some time was split between the zones, adding up to 1.
nonisolated struct HomeUsageZoneShares: Equatable, Sendable {
    /// In the zones' order.
    private var shares: [Double]

    /// From the seconds in each, or anything else in proportion.
    fileprivate init(_ seconds: SIMD8<Double>, of all: Double) { shares = HomeUsageZone.allCases.map { seconds[$0.rawValue - 1] / all } }

    subscript(zone: HomeUsageZone) -> Double { shares[zone.rawValue - 1] }

    /// Good or better, 0 to 100: the reading's own number (Z3).
    var good: Double { (self[.excellent] + self[.good]) * 100 }

    /// Each in whole percent. They add up to 100, and the first two to `good` as it's shown, so the
    /// key can't say something else than the number beside it.
    var percents: [Int] {
        let good = Int(good.rounded(.toNearestOrEven))
        return Self.split(shares.prefix(2), into: good) + Self.split(shares.dropFirst(2), into: 100 - good)
    }

    private static func split(_ shares: ArraySlice<Double>, into total: Int) -> [Int] {
        let shares = shares.map { $0 * 100 }
        var whole = shares.map { Int($0) }
        // What's left goes to those that lost the most.
        let most = shares.indices.sorted { shares[$0] - Double(whole[$0]) > shares[$1] - Double(whole[$1]) }
        for index in most.prefix(max(total - whole.reduce(0, +), 0)) { whole[index] += 1 }
        return whole
    }

    /// Every one of them counts the same (A2).
    static func mean(_ all: [Self]) -> Self? {
        guard var mean = all.first, all.count > 1 else { return all.first }
        for index in mean.shares.indices { mean.shares[index] = all.reduce(0) { $0 + $1.shares[index] } / Double(all.count) }
        return mean
    }
}

/// A room's time in each zone, for each day's hour.
nonisolated struct HomeUsageZones: Equatable, Sendable {
    fileprivate var seconds: [SIMD8<Double>]
    /// The seconds with a rating that counts, once however many devices gave one.
    fileprivate(set) var known: [Int32]

    /// Nil when that's too little to say.
    func shares(_ days: some Sequence<Int>, _ hour: Int) -> HomeUsageZoneShares? { shares(cells: days.lazy.map { $0 * 24 + hour }) }

    /// Over many hours: for each clock hour, some days.
    func shares(_ days: [[Int]]) -> HomeUsageZoneShares? {
        shares(cells: days.enumerated().lazy.flatMap { hour, days in days.lazy.map { $0 * 24 + hour } })
    }

    private func shares(cells: some Sequence<Int>) -> HomeUsageZoneShares? {
        var sum = SIMD8<Double>.zero, known = 0
        for cell in cells {
            sum += seconds[cell]
            known += Int(self.known[cell])
        }
        return known >= Int(HomeUsageTally.least) ? HomeUsageZoneShares(sum, of: Double(known)) : nil
    }
}

/// A room's ratings as they were recorded, from all of its devices.
nonisolated struct HomeUsageRatings {
    private var pieces: [(range: Range<Int>, zone: HomeUsageZone)] = []
    var isEmpty: Bool { pieces.isEmpty }

    /// One device's, in order. `during` is when they count; nil is always.
    mutating func add(_ ratings: [UsagePiece], in range: Range<Int>, during: [Range<Int>]?) {
        // Only what's near these, since a rating can change hundreds of times a day.
        let during = during.map { UsageRanges.intersection($0, [range]) } ?? [range]
        for piece in ratings where piece.end > piece.start {
            guard let zone = HomeUsageZone(rating: piece.value) else { continue }
            pieces += UsageRanges.intersection([piece.start..<piece.end], during).map { ($0, zone) }
        }
    }

    /// Two devices that rate the room at once share that time, so none of it counts twice.
    func zones(_ clock: HomeUsageClock) -> HomeUsageZones {
        let edges = pieces.flatMap { [(at: $0.range.lowerBound, zone: $0.zone, by: 1.0), (at: $0.range.upperBound, zone: $0.zone, by: -1.0)] }.sorted { $0.at < $1.at }
        var spans: [Range<Int>] = [], shares: [SIMD8<Double>] = [], now = SIMD8<Double>.zero, last = 0
        for edge in edges {
            let devices = now.sum()
            if devices > 0, edge.at > last {
                spans.append(last..<edge.at)
                shares.append(now / devices)
            }
            now[edge.zone.rawValue - 1] += edge.by
            last = edge.at
        }
        var result = HomeUsageZones(seconds: .init(repeating: .zero, count: clock.lengths.count), known: .init(repeating: 0, count: clock.lengths.count))
        clock.each(spans) { span, cell, seconds in
            result.seconds[cell] += shares[span] * Double(seconds)
            result.known[cell] += Int32(seconds)
        }
        return result
    }
}
