import Foundation

/// Many devices quiet at once on the Mac that records (P3g): when an outage starts, which devices are in
/// it and when it's over. Fed by each 5-minute re-read. It holds no HomeKit objects and does no I/O, so
/// its rules are tested with made-up times. It's saved on the Mac after each re-read, so a restart
/// neither ends an outage nor starts it again.
nonisolated struct UsageOutage: Codable, Equatable, Sendable {
    /// How a device's part of a re-read went.
    enum Answer: Sendable {
        case answered, failed
        /// It was still being read for another reason, so nobody knows. It stays as it was last known.
        case skipped
    }

    /// What the other devices are told: counts, a time and the hub's state.
    struct Report: Equatable, Sendable {
        var asked: Int?
        /// Only during an outage: how many of its devices are quiet now, and since when.
        var quiet: Int?
        var since: Date?
        var hub: UsageEvent.Hub?
    }

    /// Re-reads in a row, to start and to end.
    static let rounds = 3
    /// At least this many devices, and at least one in `share` of them.
    static let fewest = 10, share = 5
    /// A device that has been quiet for longer than this doesn't count towards a new outage.
    static let memory: TimeInterval = 24 * 3600
    /// Re-reads further apart than this aren't in a row: the Mac slept, or recording was off.
    static let apart: TimeInterval = 10 * 60
    static let currentVersion = 1

    private struct Current: Codable, Equatable {
        /// The first of the re-reads that started it.
        var since: Date
        /// Fixed when it starts, so one that has been out for more than a day still counts.
        var devices: Set<String>
        /// Re-reads in a row with fewer than half of them quiet.
        var calm = 0
    }

    private(set) var version = Self.currentVersion
    /// When each device last answered a re-read.
    private var answered: [String: Date] = [:]
    /// Those that didn't when last asked.
    private var quiet: Set<String> = []
    private var streak = 0
    private var streakSince: Date?
    private var last: Date?
    private var current: Current?
    private var asked: Int?
    private var hub: UsageEvent.Hub?

    var isOut: Bool { current != nil }

    var report: Report {
        Report(asked: asked, quiet: current.map { $0.devices.intersection(quiet).count }, since: current?.since, hub: hub)
    }

    /// One re-read is over. `home` is every device in the home now: one that has left it stops counting.
    mutating func add(_ answers: [String: Answer], home: Set<String>, hub: UsageEvent.Hub? = nil, at now: Date) {
        // The home hasn't loaded, or everything was still being read: nothing is known.
        let answers = answers.filter { home.contains($0.key) }
        guard answers.contains(where: { $0.value != .skipped }) else {
            // Still one of the re-reads in a row, though it says nothing.
            if !answers.isEmpty, let last, now >= last, now.timeIntervalSince(last) <= Self.apart { self.last = now }
            return
        }
        answered = answered.filter { home.contains($0.key) }
        quiet.formIntersection(home)
        current?.devices.formIntersection(home)
        if current?.devices.isEmpty == true { current = nil }

        if !(last.map { now >= $0 && now.timeIntervalSince($0) <= Self.apart } ?? false) {
            (streak, streakSince) = (0, nil)
            current?.calm = 0
        }
        last = now
        self.hub = hub
        asked = answers.count { $0.value != .skipped }

        let failed = Set(answers.filter { $0.value == .failed }.keys)
        let responded = Set(answers.filter { $0.value == .answered }.keys)
        // The ones that weren't asked are shown as they were, but any of them may be quiet.
        quiet = failed.union(quiet.subtracting(responded))
        let possible = quiet.union(answers.filter { $0.value == .skipped }.keys)

        if let current {
            let sure = failed.intersection(current.devices).count, most = possible.intersection(current.devices).count
            if most * 2 < current.devices.count {
                self.current?.calm += 1
            } else if sure * 2 >= current.devices.count {
                self.current?.calm = 0
            }
            if self.current?.calm == Self.rounds { self.current = nil }
        } else {
            let recent = Set(answered.filter { now.timeIntervalSince($0.value) <= Self.memory }.keys)
            if Self.isMany(failed.intersection(recent).count, of: answers.count) {
                streak += 1
                if streakSince == nil { streakSince = now }
            } else if !Self.isMany(possible.intersection(recent).count, of: answers.count) {
                (streak, streakSince) = (0, nil)
            }
            if streak == Self.rounds, let since = streakSince {
                current = Current(since: since, devices: quiet.intersection(recent))
                (streak, streakSince) = (0, nil)
            }
        }
        for device in responded { answered[device] = now }
    }

    private static func isMany(_ count: Int, of all: Int) -> Bool { count >= fewest && count * share >= all }

    // MARK: Saved on the Mac

    /// A new one when there's none, or it's from another version.
    static func saved(_ data: Data?) -> UsageOutage {
        guard let data, let saved = try? JSONDecoder().decode(UsageOutage.self, from: data), saved.version == currentVersion else { return UsageOutage() }
        return saved
    }
}
