import Foundation

// P3g - Not Responding on Rooms: which devices count, which are in Dismissed Alerts, and how the
// recorder is doing. No HomeKit objects and no clock of its own, so it's tested with made-up times.

/// A device this iPhone or iPad gets no response from.
nonisolated struct QuietDevice: Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var roomID: String
    var roomName: String
    var symbol: String
    /// When this app saw it stop responding; nil when it already wasn't as the app opened.
    var since: Date?
    /// False for one that's in no room, which has no page to go to.
    var opensRoom = true
}

/// Counts a device once it hasn't responded for a minute, so one that drops for a moment, or the home
/// still connecting as the app opens, doesn't flash the icon.
nonisolated struct QuietDevices: Equatable, Sendable {
    var wait: TimeInterval = 60
    /// Moved to Dismissed Alerts. One leaves once it has responded for a minute, so it's new the next time.
    private(set) var dismissed: Set<UUID> = []
    /// In the order they were given.
    private(set) var listed: [QuietDevice] = []
    /// Those in Dismissed Alerts that don't respond now.
    private(set) var dismissedNow: [QuietDevice] = []

    /// When each device's minute began.
    private var began: [UUID: Date] = [:]
    private var counted: Set<UUID> = []
    /// When a dismissed device was first seen responding again. Kept while the app is away, so short
    /// visits add up to the minute.
    private(set) var responding: [UUID: Date] = [:]
    /// Since when this device has been watching. HomeKit has to connect again first, so nothing counts from before.
    private var watching: Date?

    /// What HomeKit says just after the app comes back may be old, so nothing is forgotten before this.
    private var settle: TimeInterval { min(10, wait) }

    init(wait: TimeInterval = 60, dismissed: Set<UUID> = [], responding: [UUID: Date] = [:]) {
        self.wait = wait
        self.dismissed = dismissed
        self.responding = responding
    }

    /// `quiet` is every device that doesn't respond now, in page order. Only once the home has loaded.
    mutating func look(_ quiet: [QuietDevice], at now: Date) {
        let start = watching ?? now
        watching = start
        let ids = Set(quiet.map(\.id))
        began = began.filter { ids.contains($0.key) }
        counted.formIntersection(ids)
        for device in quiet {
            let seen = device.since.map { min($0, now) }
            // It may have responded and stopped again since the last look.
            let first = began[device.id].map { max($0, seen ?? $0) } ?? max(start, seen ?? now)
            began[device.id] = first
            if now.timeIntervalSince(first) >= wait { counted.insert(device.id) }
        }
        for id in dismissed {
            guard !ids.contains(id) else { responding[id] = nil; continue }
            let first = responding[id] ?? now
            responding[id] = first
            if now.timeIntervalSince(first) >= wait, now.timeIntervalSince(start) >= settle { dismissed.remove(id) }
        }
        responding = responding.filter { dismissed.contains($0.key) }
        list(quiet)
    }

    private mutating func list(_ quiet: [QuietDevice]) {
        listed = quiet.filter { counted.contains($0.id) && !dismissed.contains($0.id) }
        dismissedNow = quiet.filter { dismissed.contains($0.id) }
    }

    /// The app went to the background: what HomeKit says as it comes back may be old, so minutes begin
    /// again. The ones that already counted stay until they respond.
    mutating func pause() {
        began = began.filter { counted.contains($0.key) }
        watching = nil
    }

    mutating func dismiss(_ id: UUID, among quiet: [QuietDevice]) {
        dismissed.insert(id)
        list(quiet)
    }

    /// Back in the list at once: it's still not responding.
    mutating func putBack(_ id: UUID, among quiet: [QuietDevice]) {
        dismissed.remove(id)
        responding[id] = nil
        if quiet.contains(where: { $0.id == id }) { counted.insert(id) }
        list(quiet)
    }

    /// When a look would next find something else, if nothing changes in the home. It may just have passed.
    func nextChange(after now: Date) -> Date? {
        let start = watching ?? now
        return (began.filter { !counted.contains($0.key) }.values.map { $0.addingTimeInterval(wait) }
            + responding.values.map { max($0.addingTimeInterval(wait), start.addingTimeInterval(settle)) }).min()
    }

    /// From this many devices they're under their rooms' names.
    static let grouped = 6

    struct Group: Equatable, Identifiable, Sendable {
        /// Nil for one list, with each device's room beside its name.
        var room: String?
        var devices: [QuietDevice]
        var id: String { devices.first?.roomID ?? "" }
    }

    /// By name while there are few, else by room in page order and then by name.
    static func groups(_ devices: [QuietDevice]) -> [Group] {
        func named(_ devices: [QuietDevice]) -> [QuietDevice] { devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        guard !devices.isEmpty else { return [] }
        guard devices.count >= grouped else { return [Group(room: nil, devices: named(devices))] }
        var rooms: [String] = []
        for device in devices where !rooms.contains(device.roomID) { rooms.append(device.roomID) }
        return rooms.map { room in
            let own = devices.filter { $0.roomID == room }
            return Group(room: own[0].roomName, devices: named(own))
        }
    }
}

/// The Mac that records, for its row in Not Responding.
nonisolated enum RecorderStatus: Equatable, Sendable {
    case upToDate
    /// Many of the home's devices don't answer it.
    case quiet(Int, since: Date)
    case late(Date)
    /// This device hasn't got the latest, so nothing can be said about the recorder.
    case checking, behind

    /// Nil when no recorder has ever sent anything.
    static func make(_ heartbeat: UsageHeartbeat, fetch: UsageFetch?, now: Date) -> RecorderStatus? {
        guard let seen = heartbeat.home else { return nil }
        switch UsageFreshness.make(lastSeen: seen, heartbeat: heartbeat, fetch: fetch, now: now) {
        case .upToDate:
            guard let since = heartbeat.since, let quiet = heartbeat.quiet, quiet > 0 else { return .upToDate }
            // It may be over by now, so like a late recorder it takes an answer from since the app came to the front (P3e).
            if let fetch, !fetch.hasAnswer { return fetch.isChecking(now) ? .checking : .behind }
            return .quiet(quiet, since: since)
        case .recorderLate(let seen): return .late(seen)
        case .checking: return .checking
        case .behind: return .behind
        }
    }

    var isTrouble: Bool {
        switch self {
        case .quiet, .late: true
        case .upToDate, .checking, .behind: false
        }
    }

    func text(now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .upToDate: return String(localized: "Up to date")
        case .quiet(let count, let since):
            let time = calendar.isDate(since, inSameDayAs: now) ? since.formatted(date: .omitted, time: .shortened)
                : since.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return String(localized: "\(count) quiet since \(time)")
        case .late(let seen): return String(localized: "Last seen \(UsageText.ago(seen, now: now))")
        case .checking: return String(localized: "Checking…")
        case .behind: return String(localized: "Not known yet")
        }
    }
}

/// Where Not Responding is: its own icon, or only Dismissed Alerts in the ••• menu, or nowhere.
nonisolated enum QuietEntry: Equatable, Sendable {
    case icon, menu, none

    static func make(listed: Int, dismissed: Int, recorder: RecorderStatus?) -> QuietEntry {
        if listed > 0 || recorder?.isTrouble == true { return .icon }
        return dismissed > 0 ? .menu : .none
    }
}
