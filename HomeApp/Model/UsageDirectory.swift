import CryptoKit
import Foundation

// Matching the recording Mac's devices with this one's (P3, V1b). HomeKit gives each of a person's
// devices its own IDs for the same accessory, so both sides work out the same key from what they
// both see. Names go into the hash and nowhere else: they're never stored, synced or logged.

/// One of the home's services, as this device's HomeKit has it. Only in memory.
nonisolated struct UsageServiceIdentity: Equatable, Sendable {
    /// This device's own IDs.
    var service: String
    var accessory: String
    /// Empty for an accessory in no room.
    var roomName: String
    var accessoryName: String
    var serviceName: String
    /// HomeKit's service type.
    var type: String
    /// `UsageNames`' short name for it.
    var kind: String

    /// SHA-256 of the room's name, the device's, the service's and its type.
    var key: String {
        let parts = [Self.normalized(roomName), Self.normalized(accessoryName), Self.normalized(serviceName), type.uppercased()]
        return Data(SHA256.hash(data: Data(("usage-key-1\u{1F}" + parts.joined(separator: "\u{1F}")).utf8))).base64EncodedString()
    }

    /// The same whatever the device's language, and however an accent was typed.
    static func normalized(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.lowercased(with: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// This device's services and their keys.
nonisolated struct UsageKeys: Equatable, Sendable {
    struct Service: Equatable, Sendable {
        var key: String
        var accessory: String
        var kind: String
    }

    private(set) var services: [String: Service] = [:]
    /// Keys more than one service here has.
    private(set) var shared: Set<String> = []

    init(_ identities: [UsageServiceIdentity] = []) {
        var seen: Set<String> = []
        for identity in identities {
            let key = identity.key
            if !seen.insert(key).inserted { shared.insert(key) }
            services[identity.service] = Service(key: key, accessory: identity.accessory, kind: identity.kind)
        }
    }

    init(services: [String: Service]) { self.services = services }

    func services(of accessory: String, kinds: Set<String>) -> [String] {
        services.filter { $0.value.accessory == accessory && kinds.contains($0.value.kind) }.keys.sorted()
    }
}

/// What the Mac syncs about the devices it records: its own ID for each, beside the key that
/// matches it here. Renaming or moving a device changes only its key, so its history stays.
nonisolated struct UsageDirectory: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// `UsageID.home` of the Mac's service.
        var id: String
        /// Nil once the service has left the home.
        var key: String?
        var accessory: String
        var kind: String
    }

    enum Match: Equatable, Sendable {
        case found(Entry)
        /// Two devices have the same room, name and type, here or on the Mac.
        case duplicate
        case missing
    }

    var version = 1
    private(set) var devices: [Entry] = []

    /// The home as it is now, keeping services that left it, without a key.
    mutating func update(with identities: [UsageServiceIdentity]) {
        var entries = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in entries.keys { entries[id]?.key = nil }
        for identity in identities {
            let id = UsageID.home(identity.service)
            entries[id] = Entry(id: id, key: identity.key, accessory: UsageID.home(identity.accessory), kind: identity.kind)
        }
        devices = entries.values.sorted { $0.id < $1.id }
    }

    /// Never a guess: a key that two devices share, on either side, matches neither.
    func match(_ service: String, in keys: UsageKeys) -> Match {
        guard let key = keys.services[service]?.key else { return .missing }
        let entries = devices.filter { $0.key == key }
        if keys.shared.contains(key) || entries.count > 1 { return .duplicate }
        return entries.first.map(Match.found) ?? .missing
    }

    /// The other services of the same accessory: a purifier's filter and air quality.
    func companions(of entry: Entry, kind: String) -> [Entry] {
        devices.filter { $0.accessory == entry.accessory && $0.kind == kind && $0.id != entry.id && $0.key != nil }
    }

    /// The kinds that have a Usage page of their own; the rest (a filter, a battery) are found
    /// through their accessory, so a shared name does no harm.
    static let paged: Set<String> = ["light", "switch", "outlet", "fan", "purifier", "humidifier", "thermostat", "door", "garage",
                                     "lock", "contactSensor", "window", "shade", "television", "speaker"]

    /// How many devices share their room, name and type with another, so they can't be matched.
    var duplicateCount: Int {
        let keys = devices.filter { Self.paged.contains($0.kind) }.compactMap(\.key)
        let counts = Dictionary(keys.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.values.filter { $0 > 1 }.reduce(0, +)
    }
}

/// When each log was last known to be recording.
nonisolated struct UsageHeartbeat: Codable, Equatable, Sendable {
    var version = 1
    var home: Date?
    var media: Date?
    // From the last 5-minute re-read (P3g). Each is nil from an older build on the Mac, and an older build
    // here passes over them. `quiet` and `since` are only there while many devices are quiet.
    /// How many devices were asked for their values.
    var asked: Int?
    var quiet: Int?
    var since: Date?
    var hub: UsageEvent.Hub?

    /// Later than this and the page says when the recorder was last seen (V4).
    static let late: TimeInterval = 15 * 60
}

/// How getting usage from iCloud is going on a device that only shows it.
nonisolated struct UsageFetch: Equatable, Sendable {
    /// When iCloud was last asked and answered, with all it had by then saved here, whether or not that was
    /// anything new. The time it was asked, since a slow answer says nothing about what came after (P3e).
    var lastSuccess: Date?
    /// Set while asking.
    var started: Date?
    /// The last try didn't work.
    var failed = false
    /// When this device last asked by itself, whatever came of it. The engine's own passes aren't here.
    var asked: Date?
    /// When the app last came to the front: only an answer from after that says anything about the recorder
    /// (P3e). `away` while it isn't there.
    var front = Date.distantPast
    /// As it was here after the last answer, so a page can tell that it still shows an older one.
    var heartbeat: UsageHeartbeat?

    static let away = Date.distantFuture

    /// Asked again this long after the last answer while a page is open, and at the next look after a failure.
    static let interval: TimeInterval = 5 * 60
    /// Longer than this without an answer isn't "checking" any more.
    static let patience: TimeInterval = 30

    /// Not after a failure: trying again now and then shouldn't change what the page says.
    func isChecking(_ now: Date) -> Bool { !failed && started.map { now.timeIntervalSince($0) < Self.patience } ?? false }

    func isDue(_ now: Date) -> Bool {
        guard started == nil else { return false }
        guard let lastSuccess, !failed else { return true }
        // An answer from before the app came back doesn't put off asking, but having asked just now does.
        return now.timeIntervalSince(hasAnswer ? lastSuccess : asked ?? .distantPast) >= Self.interval
    }

    /// Whether iCloud has answered since the app came to the front.
    var hasAnswer: Bool { lastSuccess.map { $0 >= front } ?? false }

    /// Whether there was a newer one after the last answer than this one, read before it.
    func isNewer(than shown: UsageHeartbeat) -> Bool {
        func isNewer(_ ours: Date?, _ theirs: Date?) -> Bool { ours.map { $0 > theirs ?? .distantPast } ?? false }
        return isNewer(heartbeat?.home, shown.home) || isNewer(heartbeat?.media, shown.media)
    }
}

/// Whether what a page shows is the latest, and if not, whose doing that is.
nonisolated enum UsageFreshness: Equatable, Sendable {
    case upToDate
    /// The recorder itself has been quiet for more than 15 minutes (V4).
    case recorderLate(Date)
    /// This device is asking iCloud for newer use.
    case checking
    /// This device hasn't got the latest, so nothing can be said about the recorder.
    case behind

    /// `lastSeen` is one of the times in `heartbeat`, which came with the use that's shown.
    /// `fetch` is nil on the Mac that records: it has its own log to go by.
    static func make(lastSeen: Date?, heartbeat: UsageHeartbeat, fetch: UsageFetch?, now: Date) -> UsageFreshness {
        func isLate(_ since: Date?) -> Bool { since.map { $0.timeIntervalSince(lastSeen ?? .distantPast) > UsageHeartbeat.late } ?? false }
        guard isLate(now) else { return .upToDate }
        guard let fetch else { return lastSeen.map(recorderLate) ?? .behind }
        // iCloud answered lately, since the app came to the front, and even then the recorder had been quiet too long.
        if let lastSeen, let answered = fetch.lastSuccess, fetch.hasAnswer, isLate(answered), now.timeIntervalSince(answered) <= UsageHeartbeat.late {
            // The newer use is here, and the page is about to show it.
            return fetch.isNewer(than: heartbeat) ? .checking : .recorderLate(lastSeen)
        }
        return fetch.isChecking(now) ? .checking : .behind
    }
}

/// Why there's nothing at all to show yet.
nonisolated enum UsageEmpty: Equatable, Sendable {
    case notSetUp, noAccount, fetching, failed
    /// iCloud answered, and the Mac has sent nothing.
    case nothingSent
    /// On the Mac that records.
    case nothingRecorded

    static func make(status: UsageSyncStatus, fetch: UsageFetch?, now: Date) -> UsageEmpty {
        guard let fetch else { return .nothingRecorded }
        switch status {
        case .notSetUp: return .notSetUp
        case .noAccount: return .noAccount
        case .waiting, .upToDate, .storageFull, .deletedByUser, .failed: break
        }
        if fetch.isChecking(now) { return .fetching }
        if fetch.failed || fetch.started != nil { return .failed }
        return fetch.lastSuccess == nil ? .fetching : .nothingSent
    }
}
