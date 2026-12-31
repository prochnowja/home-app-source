import Foundation

// The scene a room showed when a light or air device came on (P3d, H7). It says what was set, not
// what caused it. Pure, so when it's read and what counts are tested without HomeKit; the Mac's
// `UsageRecorder` asks `HomeKitStore` for the values.

/// Which devices came on and when their room has settled enough to read its scene.
nonisolated struct UsageSceneWatch: Sendable {
    /// One device that turned on.
    struct Arrival: Equatable, Sendable {
        var service: String
        var device: String
        var what: String
        var at: Date
    }

    /// Nothing a scene could set has changed in the room for this long.
    static let quiet: TimeInterval = 10
    /// Still changing after this long and it isn't read: it would say what came later.
    static let limit: TimeInterval = 90

    private static let devices: Set<String> = ["light", "switch", "outlet", "fan", "purifier", "humidifier"]
    /// Values that change by themselves, so they don't say the room is still settling.
    private static let reported: Set<String> = ["occupancy", "motion", "temperature", "humidity", "airQuality", "lightLevel", "pm25",
                                                "purifierActivity", "humidifierActivity", "heatingCooling", "filterLife", "filterChange",
                                                "battery", "mediaState", "contact", "obstruction", "lockAction", "adaptiveLighting"]

    private var arrivals: [String: [Arrival]] = [:]
    private var lastChange: [String: Date] = [:]

    mutating func note(_ event: UsageEvent) {
        if event.kind == .gap, event.accessory == nil { self = Self() }
        guard event.kind == .change, let room = event.room, let service = event.service, let what = event.what,
              !Self.reported.contains(what) else { return }
        lastChange[room] = event.at
        guard what == "power" || what == "active", let device = event.device else { return }
        arrivals[room]?.removeAll { $0.service == service }
        // One only a re-read found came on up to 5 minutes ago, so the scene now may not be the one then.
        if event.new != 0, event.how != .reread, Self.devices.contains(device) {
            arrivals[room, default: []].append(Arrival(service: service, device: device, what: what, at: event.at))
        }
        if arrivals[room]?.isEmpty == true { arrivals[room] = nil }
    }

    /// When the next room may have settled; nil with nothing to wait for.
    var next: Date? { arrivals.keys.map(settles).min() }

    /// A room that has settled and since when nothing changed there. Devices that waited too long
    /// are dropped first.
    mutating func settled(at now: Date) -> (room: String, since: Date)? {
        arrivals = arrivals.mapValues { $0.filter { now.timeIntervalSince($0.at) <= Self.limit } }.filter { !$0.value.isEmpty }
        return arrivals.keys.sorted().first { settles($0) <= now }.map { ($0, lastChange[$0] ?? now) }
    }

    /// The devices to save the scene for; none when the room changed again while it was read, and
    /// they wait for it to settle once more.
    mutating func take(_ room: String, since: Date) -> [Arrival] {
        guard lastChange[room] == since else { return [] }
        return arrivals.removeValue(forKey: room) ?? []
    }

    private func settles(_ room: String) -> Date { (lastChange[room] ?? .distantPast).addingTimeInterval(Self.quiet) }
}

/// What the room's scenes said once it had settled.
nonisolated enum UsageSceneCheck {
    /// One value a scene sets.
    struct Write: Equatable, Sendable {
        var matches: Bool
        /// False when the accessory should have answered and didn't, so its value may be old.
        var isKnown = true
    }

    /// Whether every value matches; nil when it comes down to one that couldn't be read.
    static func isActive(_ writes: [Write]) -> Bool? {
        if writes.contains(where: { !$0.matches && $0.isKnown }) { return false }
        if writes.contains(where: { !$0.isKnown }) { return nil }
        return SceneMatch.isActive(writes.map(\.matches))
    }

    /// The key to save: the scene the selector shows (`SceneSelection.shown`), `noScene` when none
    /// matches, or nil when that can't be told, so nothing is saved. With several matching, the one
    /// that ran last wins, and it has to have run about when the device came on: the Mac may not
    /// have heard yet that another one ran.
    static func key(_ scenes: [(scene: RoomScene, isActive: Bool?)], cameOn: Date) -> String? {
        guard !scenes.contains(where: { $0.isActive == nil }) else { return nil }
        let active = scenes.map { scene, isActive in
            var scene = scene
            scene.isActive = isActive == true
            return scene
        }
        guard let shown = SceneSelection.shown(active) else { return UsageBlock.noScene }
        if active.count(where: \.isActive) > 1 {
            guard let ran = shown.lastRun, abs(ran.timeIntervalSince(cameOn)) <= UsageSceneWatch.limit else { return nil }
        }
        return UsageID.scene(shown.name)
    }
}

/// Which values to read before a room's scenes can be told, a few at a time and no more than it
/// takes: a scene that already doesn't match needs nothing more read, so a scene about the whole home
/// asks the other rooms only when this room matches it, and locks, which run on batteries, last.
nonisolated struct UsageSceneReads: Sendable {
    enum Place: Int, Comparable, Sendable {
        case room, elsewhere, lock
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// One value a scene sets, as it is now.
    struct Write: Equatable, Sendable {
        var field: UUID
        var place: Place
        /// False when it can't be asked: its accessory isn't responding, so the scene doesn't match,
        /// as in the selector.
        var isReadable = true
        var matches: Bool
    }

    /// At once, so a room that just changed isn't flooded.
    static let atOnce = 4

    private var read: Set<UUID> = [], failed: Set<UUID> = []

    /// The next values to read; none once nothing more would help.
    func next(_ scenes: [[Write]]) -> [UUID] {
        var wanted: [UUID: Place] = [:]
        for writes in scenes where !writes.isEmpty {
            // Until it's read, what HomeKit last heard isn't enough to drop a scene.
            if writes.contains(where: { isKnown($0) && !$0.matches }) { continue }
            let left = writes.filter { !isKnown($0) && !failed.contains($0.field) }
            // One that comes down to a value that didn't answer: nothing can be saved.
            if left.isEmpty, writes.contains(where: { !isKnown($0) }) { return [] }
            for write in left { wanted[write.field] = min(write.place, wanted[write.field] ?? write.place) }
        }
        guard let first = wanted.values.min() else { return [] }
        return Array(wanted.filter { $0.value == first }.keys.sorted { $0.uuidString < $1.uuidString }.prefix(Self.atOnce))
    }

    mutating func note(_ field: UUID, answered: Bool) {
        if answered { read.insert(field) } else { failed.insert(field) }
    }

    /// `UsageSceneCheck.isActive`, where a value that wasn't read isn't known.
    func isActive(_ writes: [Write]) -> Bool? {
        UsageSceneCheck.isActive(writes.map { .init(matches: $0.matches, isKnown: isKnown($0)) })
    }

    /// One that stopped responding while it was asked isn't known either.
    private func isKnown(_ write: Write) -> Bool { !failed.contains(write.field) && (!write.isReadable || read.contains(write.field)) }
}

/// The home's scenes by their keys, to name what was saved.
nonisolated struct UsageSceneNames: Equatable, Sendable {
    private var names: [String: String] = [:]

    /// The home's scenes, each once, though every room lists them all. Comparing two of these says
    /// whether the names have to be worked out again, without making a key.
    struct Scenes: Equatable, Sendable {
        fileprivate struct Entry: Hashable { var id: String, name: String, isAutomation: Bool }
        fileprivate var entries: [Entry] = []

        init(_ rooms: [RoomSnapshot]) {
            var seen: Set<Entry> = []
            func add(_ scene: RoomScene, isAutomation: Bool) {
                let entry = Entry(id: scene.id, name: scene.name, isAutomation: isAutomation)
                if seen.insert(entry).inserted { entries.append(entry) }
            }
            for room in rooms {
                for scene in room.homeScenes { add(scene, isAutomation: false) }
                for scene in room.scenes { add(scene, isAutomation: false) }
            }
            for room in rooms {
                for scene in room.automationScenes { add(scene, isAutomation: true) }
            }
        }
    }

    init(rooms: [RoomSnapshot] = []) { self.init(Scenes(rooms)) }

    init(_ scenes: Scenes) {
        var ids: [String: String] = [:], shared: Set<String> = []
        for scene in scenes.entries {
            let key = UsageID.scene(scene.name)
            if let id = ids[key], id != scene.id { shared.insert(key) }
            ids[key] = scene.id
            // An automation built in this app goes by its own name, as in the selector.
            names[key] = scene.isAutomation ? SceneSelection.automationLabel(scene.name) : AccentNames.shown(scene.name)
        }
        // Two with the same name can't be told apart.
        for key in shared { names[key] = nil }
    }

    /// Nil for one that's gone or was renamed.
    subscript(key: String) -> String? { names[key] }
}
