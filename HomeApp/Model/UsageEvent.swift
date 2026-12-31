import Foundation

/// One line of the usage log (P3): what a device did, when, and how the Mac noticed. IDs only,
/// never a home, room, device or person's name; the app looks names up in HomeKit.
nonisolated struct UsageEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// A value changed while it was being watched.
        case change
        /// The first value after a start or a gap, so nothing is claimed about before it.
        case baseline
        /// A noisy sensor's average over 5 minutes (`from` to `to`).
        case average
        /// Time that wasn't recorded: one device's when it has an `accessory`, else the whole
        /// home's. A device's gap is written when it starts (no `to`) and again when it ends,
        /// with the same `from`.
        case gap
        /// The recorder was running, every 5 minutes.
        case heartbeat
        /// HomeKit's notification for a change a re-read had just found (`after` is when), so
        /// that change wasn't missed.
        case confirmed
        /// The scene the room showed once it settled after a light or air device turned on (P3d):
        /// `after` is when it turned on, and `scene` the scene's key. Without a `service` it's a run
        /// of the scene itself (F23a): `what` is `ran` or `likelyRan`, and `after` when it ran.
        case scene
        /// How a 5-minute re-read of the whole home went (P3g): counts of devices and reads.
        case reread
        /// The home hub's state (P3g): when recording starts, and each time it changes.
        case hub

        /// About how recording itself went, not a device. These are for `report.py` only: everything
        /// else that reads the log skips them, so its numbers stay as they'd be without them.
        var isCheck: Bool { self == .reread || self == .hub }
        /// Settings counts it as an event.
        var isCounted: Bool { self != .heartbeat && !isCheck }
    }

    /// `app`: Home App on this Mac made the change itself, which HomeKit doesn't report back to it.
    enum How: String, Codable, Sendable { case notification, reread, app }

    /// Whether HomeKit was set to report this value by itself.
    enum Notifications: String, Codable, Sendable { case on, off, unsupported }

    /// Whether Apple's Home app was open, for the trial's comparison: `mixed` when it opened or
    /// closed between two re-reads.
    enum HomeApp: String, Codable, Sendable { case open, closed, mixed }

    /// The home hub's state as HomeKit has it. `unknown` is one added to HomeKit since.
    enum Hub: String, Codable, Sendable { case connected, disconnected, notAvailable, unknown }

    var kind: Kind
    var at: Date
    var accessory: String?
    var service: String?
    var room: String?
    var device: String?
    var what: String?
    var old: Double?
    var new: Double?
    var how: How?
    /// For a change found by a re-read: it happened between this time and `at`.
    var after: Date?
    var notifications: Notifications?
    var homeApp: HomeApp?
    /// The notification came while a re-read of the same value was under way, so either could
    /// have brought it.
    var duringReread: Bool?
    var from: Date?
    var to: Date?
    var samples: Int?
    /// For an average, how its changes were noticed: by notification, only by a re-read, by either
    /// (both within moments), or by a re-read of a value HomeKit wasn't set to report.
    var notified: Int?
    var found: Int?
    var either: Int?
    var rereadOnly: Int?
    /// `UsageID.scene`, or `UsageBlock.noScene`; never a scene's name.
    var scene: String?
    /// For a re-read, devices: a device answered when any of its values did, and failed when none did.
    var asked: Int?
    var answered: Int?
    var failed: Int?
    /// For a re-read, devices it didn't ask because all their values were being read already.
    var skipped: Int?
    /// For a re-read, single reads: how many HomeKit refused, by error ("HMErrorDomain 4"), and how
    /// many it never answered. A device that answered can have some too.
    var errors: [String: Int]?
    var timedOut: Int?
    var hub: Hub?
}

/// Where a value comes from.
nonisolated struct UsageSource: Hashable, Sendable {
    struct Key: Hashable, Sendable {
        var accessory: String
        var service: String
        var what: String
    }

    var accessory: String
    var service: String
    var room: String?
    /// The kind of service, such as "light".
    var device: String
    /// The kind of value, such as "power".
    var what: String

    var key: Key { Key(accessory: accessory, service: service, what: what) }

    /// Stored as 5-minute averages; everything else per change.
    var isNoisy: Bool { Self.noisy.contains(what) }

    static let noisy: Set<String> = ["temperature", "humidity", "lightLevel", "pm25"]
}

/// One value as it arrived.
nonisolated struct UsageReading: Sendable {
    var source: UsageSource
    var value: Double
    var at: Date
    var how: UsageEvent.How
    var notifications: UsageEvent.Notifications
    var homeApp: UsageEvent.HomeApp
    var duringReread = false
}

/// Turns readings into events (P3). It holds no HomeKit objects and does no I/O, so its rules
/// are tested with made-up times.
nonisolated struct UsageLogic {
    static let interval: TimeInterval = 5 * 60
    /// How far past `interval` a tick may come before the time counts as not recorded.
    static let slack: TimeInterval = 60
    /// How soon after a re-read found a change its own notification can still arrive.
    static let confirmWindow: TimeInterval = 10

    private struct Known {
        var value: Double
        var seen: Date
        /// When a re-read found this value, while its notification may still come.
        var foundAt: Date?
        var foundHomeApp: UsageEvent.HomeApp?
    }
    private struct Bucket {
        var source: UsageSource
        var start: Date
        var sum = 0.0
        var samples = 0
        var notified = 0
        var found = 0
        var either = 0
        var rereadOnly = 0
    }
    private struct Gap { var from: Date; var room: String? }

    /// Nil while recording; otherwise the last time it's known to have recorded (nil inside: never).
    private var pausedSince: Date??
    private var known: [UsageSource.Key: Known] = [:]
    private var buckets: [UsageSource.Key: Bucket] = [:]
    private var gaps: [String: Gap] = [:]
    /// When each accessory last answered or reported.
    private var contact: [String: Date] = [:]
    private var lastTick: Date?

    /// `lastSeen`: the time of the last line in the log, from before this launch.
    init(lastSeen: Date?) { pausedSince = .some(lastSeen) }

    var isRecording: Bool { pausedSince == nil }

    /// Recording starts, or starts again: the time since it last ran wasn't recorded.
    mutating func start(at now: Date) -> [UsageEvent] {
        guard let since = pausedSince else { return [] }
        pausedSince = nil
        lastTick = now
        var events: [UsageEvent] = []
        if let since, since < now { events.append(UsageEvent(kind: .gap, at: now, from: since, to: now)) }
        events.append(UsageEvent(kind: .heartbeat, at: now))
        return events
    }

    /// Recording stops: switched off, the home went away, or the app is quitting.
    mutating func stop(at now: Date) -> [UsageEvent] {
        guard isRecording else { return [] }
        let events = gapIfLate(at: now) + flush(at: now) + closeGaps(at: now) + [UsageEvent(kind: .heartbeat, at: now)]
        forget()
        pausedSince = .some(now)
        return events
    }

    /// Every 5 minutes. A tick that comes far too late means the Mac slept or the app was held
    /// up, so that time wasn't recorded either.
    mutating func tick(at now: Date) -> [UsageEvent] {
        guard isRecording else { return [] }
        let events = gapIfLate(at: now) + flush(at: now, onlyFinished: true)
        lastTick = now
        return events + [UsageEvent(kind: .heartbeat, at: now)]
    }

    /// Checked before anything else is written too: after a sleep, a notification, or word that an
    /// accessory stopped answering, can come before the tick.
    private mutating func gapIfLate(at now: Date) -> [UsageEvent] {
        guard let last = lastTick, now.timeIntervalSince(last) > Self.interval + Self.slack else { return [] }
        let events = flush(at: last) + closeGaps(at: last) + [UsageEvent(kind: .gap, at: now, from: last, to: now)]
        forget()
        lastTick = now
        return events
    }

    mutating func reading(_ reading: UsageReading) -> [UsageEvent] {
        guard isRecording else { return [] }
        let source = reading.source, key = source.key
        var events = gapIfLate(at: reading.at)
        contact[source.accessory] = reading.at
        if let gap = gaps.removeValue(forKey: source.accessory) {
            events.append(UsageEvent(kind: .gap, at: reading.at, accessory: source.accessory, room: gap.room,
                                     from: gap.from, to: reading.at))
        }
        let before = known[key]
        let changed = before.map { $0.value != reading.value } ?? false
        var now = Known(value: reading.value, seen: reading.at)
        if changed, reading.how == .reread, reading.notifications == .on {
            now.foundAt = reading.at
            now.foundHomeApp = reading.homeApp
        } else if !changed, reading.how != .notification {
            now.foundAt = before?.foundAt
            now.foundHomeApp = before?.foundHomeApp
        }
        known[key] = now
        // The notification for a change a re-read got to first.
        let confirms = !changed && reading.how == .notification
            && (before?.foundAt).map { reading.at.timeIntervalSince($0) <= Self.confirmWindow } == true

        if source.isNoisy {
            let start = Self.bucketStart(reading.at)
            if let bucket = buckets[key], bucket.start != start { events.append(Self.average(bucket, at: reading.at)) }
            var bucket = buckets[key].flatMap { $0.start == start ? $0 : nil } ?? Bucket(source: source, start: start)
            bucket.source = source
            bucket.sum += reading.value
            bucket.samples += 1
            if changed {
                switch reading.how {
                case .notification: if reading.duringReread { bucket.either += 1 } else { bucket.notified += 1 }
                case .reread: if reading.notifications == .on { bucket.found += 1 } else { bucket.rereadOnly += 1 }
                case .app: break
                }
            } else if confirms, bucket.found > 0 {
                bucket.found -= 1
                bucket.either += 1
            }
            buckets[key] = bucket
            return events
        }

        if confirms {
            events.append(UsageEvent(kind: .confirmed, at: reading.at, accessory: source.accessory, service: source.service,
                                     room: source.room, device: source.device, what: source.what, new: reading.value,
                                     after: before?.foundAt, homeApp: before?.foundHomeApp))
        }
        guard before == nil || changed else { return events }
        events.append(UsageEvent(kind: before == nil ? .baseline : .change, at: reading.at,
                                 accessory: source.accessory, service: source.service, room: source.room,
                                 device: source.device, what: source.what, old: before?.value, new: reading.value,
                                 how: reading.how, after: reading.how == .reread ? before?.seen : nil,
                                 notifications: reading.notifications, homeApp: reading.homeApp,
                                 duringReread: reading.duringReread ? true : nil))
        return events
    }

    /// An accessory stopped answering. When only its reads fail, nobody knows when it went, so
    /// the gap starts at its last answer (`sinceLastContact`).
    mutating func notResponding(_ accessory: String, room: String?, at now: Date, sinceLastContact: Bool) -> [UsageEvent] {
        guard isRecording, gaps[accessory] == nil else { return [] }
        var events: [UsageEvent] = []
        if let last = lastTick, now.timeIntervalSince(last) > Self.interval + Self.slack {
            // Its last answer is forgotten with the rest, so when it went is written first.
            if sinceLastContact, let seen = contact[accessory], seen < last {
                gaps[accessory] = Gap(from: seen, room: room)
                events.append(UsageEvent(kind: .gap, at: last, accessory: accessory, room: room, from: seen))
            }
            events += gapIfLate(at: now)
        }
        let from = sinceLastContact ? contact[accessory] ?? now : now
        gaps[accessory] = Gap(from: from, room: room)
        for (key, bucket) in buckets where key.accessory == accessory {
            events.append(Self.average(bucket, at: now))
            buckets[key] = nil
        }
        known = known.filter { $0.key.accessory != accessory }
        events.append(UsageEvent(kind: .gap, at: now, accessory: accessory, room: room, from: from))
        return events
    }

    /// The home's own gap takes over from here.
    private func closeGaps(at now: Date) -> [UsageEvent] {
        gaps.sorted { $0.key < $1.key }.map { accessory, gap in
            UsageEvent(kind: .gap, at: now, accessory: accessory, room: gap.room, from: gap.from, to: max(gap.from, now))
        }
    }

    // MARK: Averages

    static func bucketStart(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / interval).rounded(.down) * interval)
    }

    private mutating func flush(at now: Date, onlyFinished: Bool = false) -> [UsageEvent] {
        let due = buckets.filter { !onlyFinished || $0.value.start.addingTimeInterval(Self.interval) <= now }
        for key in due.keys { buckets[key] = nil }
        return due.values
            .sorted { ($0.start, $0.source.service, $0.source.what) < ($1.start, $1.source.service, $1.source.what) }
            .map { Self.average($0, at: now) }
    }

    private static func average(_ bucket: Bucket, at now: Date) -> UsageEvent {
        let source = bucket.source
        return UsageEvent(kind: .average, at: now, accessory: source.accessory, service: source.service, room: source.room,
                          device: source.device, what: source.what,
                          new: (bucket.sum / Double(bucket.samples) * 100).rounded() / 100,
                          from: bucket.start, to: min(bucket.start.addingTimeInterval(interval), max(now, bucket.start)),
                          samples: bucket.samples, notified: bucket.notified, found: bucket.found,
                          either: bucket.either, rereadOnly: bucket.rereadOnly)
    }

    private mutating func forget() {
        known = [:]
        buckets = [:]
        gaps = [:]
        contact = [:]
        lastTick = nil
    }
}
