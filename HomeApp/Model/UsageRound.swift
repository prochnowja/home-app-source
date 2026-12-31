import Foundation

/// How one 5-minute re-read of the whole home went (P3g). Its line in the log has counts only. Which
/// device answered goes to the outage rule on this Mac (`UsageOutage`) and nowhere else.
final class UsageRound {
    private(set) var asked = 0
    private(set) var answered = 0
    private(set) var failed = 0
    private(set) var skipped = 0
    private(set) var timedOut = 0
    private(set) var errors: [String: Int] = [:]
    private(set) var answers: [String: UsageOutage.Answer] = [:]

    /// Every device asked has answered or failed. They're all asked before the first can answer.
    var isOver: Bool { answered + failed == asked }

    /// A device was asked for its values.
    func ask() { asked += 1 }

    /// A device wasn't asked: all its values were being read already, for another reason. Nobody knows
    /// yet whether it answers, so it hasn't failed.
    func skip(_ device: String? = nil) {
        skipped += 1
        if let device { answers[device] = .skipped }
    }

    /// HomeKit answered one read with an error.
    func refused(_ error: String) { errors[error, default: 0] += 1 }

    /// HomeKit never answered these reads.
    func timedOut(_ reads: Int) { timedOut += reads }

    /// A device's reads are all done. It answered when any of them did, by the same rule as its gap.
    func finished(_ device: String? = nil, answered: Bool) {
        if answered { self.answered += 1 } else { failed += 1 }
        if let device { answers[device] = answered ? .answered : .failed }
    }

    /// The error's domain and code. Its text isn't kept: it could name a device.
    nonisolated static func name(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    func event(at date: Date, hub: UsageEvent.Hub) -> UsageEvent {
        UsageEvent(kind: .reread, at: date, asked: asked, answered: answered, failed: failed, skipped: skipped,
                   errors: errors, timedOut: timedOut, hub: hub)
    }
}

/// The home hub's state (P3g), one for each time recording runs: logged when it starts, so an outage
/// already under way shows, and then only when it changes, whoever noticed.
nonisolated struct UsageHub {
    private var state: UsageEvent.Hub?

    mutating func look(_ now: UsageEvent.Hub, at date: Date) -> [UsageEvent] {
        guard now != state else { return [] }
        state = now
        return [UsageEvent(kind: .hub, at: date, hub: now)]
    }
}
