import Foundation

// F47 - Mark a Change: what someone did to a humidifier or purifier, such as Distilled Water or New
// Filter, and the day they did it. What's compared because of it is `HomeUsageMarkedChange`.

/// What changed (M2). The raw value is what's stored.
nonisolated enum MarkedChangeKind: String, CaseIterable, Identifiable, Sendable {
    case distilledWater, tapWater, newFilter, cleaned, moved, other

    var id: String { rawValue }

    static func choices(for device: UsageSubject.Kind) -> [Self] {
        switch device {
        case .humidifier: [.distilledWater, .tapWater, .cleaned, .moved, .other]
        case .purifier: [.newFilter, .cleaned, .moved, .other]
        default: []
        }
    }

    var name: String {
        switch self {
        case .distilledWater: String(localized: "Distilled Water")
        case .tapWater: String(localized: "Tap Water")
        case .newFilter: String(localized: "New Filter")
        case .cleaned: String(localized: "Cleaned")
        case .moved: String(localized: "Moved")
        case .other: String(localized: "Other…")
        }
    }

    var symbol: String {
        switch self {
        case .distilledWater, .tapWater: "drop.fill"
        case .newFilter: "line.3.horizontal.decrease"
        case .cleaned: "sparkles"
        case .moved: "arrow.right"
        case .other: "flag.fill"
        }
    }
}

/// One change of one device.
nonisolated struct MarkedChange: Equatable, Hashable, Identifiable, Sendable {
    var id: String
    /// The recording Mac's hashed ID for the device.
    var device: String
    /// The day as a number, 20270305, so it's the same day wherever it's read.
    var day: Int
    /// By name: a newer version may have more.
    var kind: String
    /// Only for Other….
    var name: String?
    /// When it was last changed, to put two on one day in order.
    var at: Int

    /// The longest name that fits its row (M2).
    static let longestName = 24

    var known: MarkedChangeKind? { MarkedChangeKind(rawValue: kind) }
    var title: String {
        if let name, !name.isEmpty { return name }
        guard let known, known != .other else { return String(localized: "Change") }
        return known.name
    }
    var symbol: String { (known ?? .other).symbol }

    /// Older first (M3).
    static func isBefore(_ a: Self, _ b: Self) -> Bool { (a.day, a.at, a.id) < (b.day, b.at, b.id) }

    static func trimmed(_ name: String) -> String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestName)) }

    static func day(_ date: Date, _ calendar: Calendar) -> Int {
        let parts = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    /// When that day begins; nil for a number that isn't one.
    static func date(_ day: Int, _ calendar: Calendar) -> Date? {
        let calendar = gregorian(calendar), parts = DateComponents(year: day / 10_000, month: day / 100 % 100, day: day % 100)
        guard let date = calendar.date(from: parts), Self.day(date, calendar) == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        guard calendar.identifier != .gregorian else { return calendar }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// The days one can be marked on: as far back as readings are kept, and not after today (M3).
    static func days(now: Date, calendar: Calendar) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        return (calendar.date(byAdding: .day, value: -Int(UsageStore.keep / (24 * 3600)), to: today) ?? today)...today
    }
}

/// Every marked change, in one record all of a person's devices can change (M4). There's no text in it but
/// the names someone gave. Each keeps when it was last changed, and the latest stands; a deleted one leaves a
/// mark that nothing brings back, whichever copy comes later.
nonisolated struct UsageMarkedChanges: Codable, Equatable, Sendable {
    static let version = 1

    private struct Entry: Codable, Equatable, Sendable {
        /// Nil once it's deleted, with all the rest but the time.
        var device: String?
        var day: Int?
        var kind: String?
        var name: String?
        var at: Int

        var isDeleted: Bool { device == nil }

        /// The later one; the same whichever side asks.
        static func later(_ a: Self, _ b: Self) -> Self {
            if a.isDeleted || b.isDeleted { return Entry(at: max(a.at, b.at)) }
            func order(_ entry: Self) -> (Int, Int, String, String, String) { (entry.at, entry.day ?? 0, entry.kind ?? "", entry.name ?? "", entry.device ?? "") }
            return order(a) < order(b) ? b : a
        }
    }

    private(set) var version = Self.version
    private var changes: [String: Entry] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard version <= Self.version else { throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "from a newer version") }
        changes = try values.decode([String: Entry].self, forKey: .changes)
    }

    #if DEBUG
    /// As a newer version of the app would write it, for the tests.
    init(version: Int) { self.version = version }
    #endif

    var isEmpty: Bool { changes.isEmpty }

    /// Those that weren't deleted, newest first.
    var all: [MarkedChange] {
        changes.compactMap { id, entry in
            guard let device = entry.device, let day = entry.day, let kind = entry.kind else { return nil }
            return MarkedChange(id: id, device: device, day: day, kind: kind, name: entry.name, at: entry.at)
        }.sorted { MarkedChange.isBefore($1, $0) }
    }

    func of(_ device: String) -> [MarkedChange] { all.filter { $0.device == device } }

    /// Adds one, or changes the one with its ID. Always later than what it replaces, whatever this device's
    /// clock says. One that was deleted stays so.
    mutating func set(_ change: MarkedChange, at now: Date) {
        let last = changes[change.id]
        guard last?.isDeleted != true else { return }
        let name = change.known == .other ? change.name.map(MarkedChange.trimmed) : nil
        changes[change.id] = Entry(device: change.device, day: change.day, kind: change.kind, name: name?.isEmpty == false ? name : nil, at: Self.time(now, after: last?.at))
    }

    mutating func delete(_ id: String, at now: Date) {
        guard let last = changes[id], !last.isDeleted else { return }
        changes[id] = Entry(at: Self.time(now, after: last.at))
    }

    private static func time(_ now: Date, after last: Int?) -> Int { max(Int(now.timeIntervalSince1970), last.map { $0 + 1 } ?? 0) }

    /// The later of each; the same whichever side asks.
    func merged(with other: Self) -> Self {
        var result = self
        result.changes.merge(other.changes, uniquingKeysWith: Entry.later)
        return result
    }
}
