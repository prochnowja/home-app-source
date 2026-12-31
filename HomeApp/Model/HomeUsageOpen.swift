import Foundation

// Doors and Locks rows (F21, D1 to D11): how long doors were open
// and locks unlocked in each day's hour, and when one was left so. By Kind still counts openings
// (`HomeUsageEntry.tallies`). Everything comes from what's already recorded.

/// One time a door was left open, or a lock unlocked.
nonisolated struct HomeUsageLeft: Equatable, Sendable {
    /// The door's or lock's name.
    var device: String
    /// When it was opened and closed. Nil where nobody saw it: it wasn't recorded then, or it's still
    /// open.
    var start: Int?, end: Int?
    /// The hours it was open in, by their place in the table.
    var cells: [Int]

    /// The times it was still open at one of these moments (3 AM), or for longer than its alert time
    /// (0 for none), in order.
    static func find(_ on: UsageActivity, device: String, alertMinutes: Int, nights: [Int], clock: HomeUsageClock) -> [HomeUsageLeft] {
        on.runs.compactMap { run in
            let isLong = alertMinutes > 0 && run.end - run.start > alertMinutes * 60
            guard isLong || nights.contains(where: { run.start <= $0 && $0 < run.end }) else { return nil }
            var cells: [Int] = []
            clock.each([run.start..<run.end]) { _, cell, _ in if cells.last != cell { cells.append(cell) } }
            guard !cells.isEmpty else { return nil }
            // It was seen to close only when it's known to be closed right after.
            return HomeUsageLeft(device: device, start: run.changed ? run.start : nil, end: on.isOn(at: run.end) == false ? run.end : nil, cells: cells)
        }
    }

    /// 3 AM on each of these days and on the one after, which the last evening runs into.
    static func nights(_ days: [UsageDate], _ calendar: Calendar) -> [Int] {
        guard let last = days.last else { return [] }
        let next = UsageDate(containing: Date(timeIntervalSince1970: TimeInterval(last.range.upperBound)), calendar: calendar)
        return (days + [next]).compactMap { $0.night(calendar) }
    }
}

nonisolated extension UsageDate {
    /// 3 AM: something still open or unlocked then was left so overnight.
    func night(_ calendar: Calendar) -> Int? {
        calendar.date(bySettingHour: 3, minute: 0, second: 0, of: start).map { Int($0.timeIntervalSince1970) }
    }
}

/// How long a door was open or a lock unlocked, or any of several.
nonisolated struct HomeUsageOpen: Equatable, Sendable {
    /// Seconds open, once for two open together, and seconds any of them was recorded.
    var tally: HomeUsageTally
    /// Seconds it's known whether any was open: one of them was, or all of them were recorded.
    var sure: [Int32]
    /// When that was.
    var certain: [Range<Int>]
    /// When it was recorded.
    var known: [Range<Int>]
    var left: [HomeUsageLeft]

    /// `spans` are when it was open, up to the end of the table.
    init(_ on: UsageActivity, spans: [Range<Int>], left: [HomeUsageLeft], clock: HomeUsageClock) {
        let end = clock.days.last?.range.upperBound ?? 0
        known = on.recorded.filter { $0.lowerBound < end }.map { $0.lowerBound..<min($0.upperBound, end) }
        tally = HomeUsageTally(amount: clock.seconds(spans), recorded: clock.seconds(known), spans: spans)
        sure = tally.recorded
        certain = known
        self.left = left
    }

    /// Anything on during these times (in order, not touching), such as a purifier's fan (F34).
    init(_ on: [Range<Int>], known: [Range<Int>], clock: HomeUsageClock) {
        // Today isn't shown, so it doesn't make other numbers.
        let end = clock.days.last?.range.upperBound ?? 0
        let runs = on.filter { $0.lowerBound < end }.map { UsageRun(start: $0.lowerBound, end: min($0.upperBound, end), changed: false) }
        self.init(UsageActivity(runs: runs, recorded: known), spans: runs.map { $0.start..<$0.end }, left: [], clock: clock)
    }

    /// Open in one day's hour at all, since most openings are short, or known not to have been (D7).
    func isOpen(_ isOpen: Bool, _ cell: Int) -> Bool {
        guard tally.recorded[cell] >= HomeUsageTally.least else { return false }
        return isOpen ? tally.amount[cell] > 0 : tally.amount[cell] == 0 && sure[cell] >= HomeUsageTally.least
    }

    /// On, or off, for most of one day's hour (R6).
    func isMostly(_ isOn: Bool, _ cell: Int) -> Bool {
        HomeUsageTally(amount: tally.amount, recorded: sure, spans: []).isMostly(isOn, cell, seen: tally.recorded)
    }

    /// Whether one day's hour was recorded well enough to say if it was mostly on, or neither (F36, A4).
    func isRecorded(_ cell: Int) -> Bool {
        isMostly(true, cell) || isMostly(false, cell) || sure[cell] >= max(tally.recorded[cell], HomeUsageTally.least)
    }

    /// Several as one; nil for none.
    init?(_ all: [HomeUsageOpen], clock: HomeUsageClock) {
        guard let first = all.first else { return nil }
        self = first
        guard all.count > 1 else { return }
        let spans = UsageRanges.union(all.flatMap(\.tally.spans))
        known = UsageRanges.union(all.flatMap(\.known))
        tally = HomeUsageTally(amount: clock.seconds(spans), recorded: clock.seconds(known), spans: spans)
        certain = UsageRanges.union(all.dropFirst().reduce(first.known) { UsageRanges.intersection($0, $1.known) } + spans)
        sure = clock.seconds(certain)
        left = all.flatMap(\.left).sorted { ($0.cells[0], $0.start ?? 0, $0.device) < ($1.cells[0], $1.start ?? 0, $1.device) }
    }

    /// The times left open in one clock hour of these days, or in any hour of each clock hour's.
    func left(_ days: [Int], _ hour: Int) -> [HomeUsageLeft] {
        left.filter { $0.cells.contains { $0 % 24 == hour && days.contains($0 / 24) } }
    }

    func left(_ days: [[Int]]) -> [HomeUsageLeft] {
        left.filter { $0.cells.contains { days[$0 % 24].contains($0 / 24) } }
    }
}
