import Foundation

// 35 - Contact Sensors: Door, Freezer, Door + Lock. A contact
// sensor shows as a Door, a Freezer, a Window or a plain Sensor (Show As, stored in the app like a
// light's), can count how long it's been open against its Alert When Open time, and a door can be
// combined with its lock: one squircle for both where the sensor is, the lock's own hidden. The
// alert itself is item 36; this only stores the time and shows the countdown. Pure, so it's
// tested without HomeKit.

/// What a contact sensor shows as (35, Show As). Sensor is the default: HomeKit doesn't say what
/// a contact sensor is on, so nothing is guessed from its name.
nonisolated enum ContactKind: String, Sendable, CaseIterable {
    case door, freezer, window, sensor
}

/// "<service UUID> <value>" entries, as v10 stores each contact sensor's Show As, Alert When Open
/// time and lock.
nonisolated enum ContactEntries {
    static func encode(_ id: String, _ value: String) -> String { id + " " + value }

    /// ID → value; malformed entries are skipped, and the first entry for an ID wins.
    static func decode(_ stored: [String]) -> [String: String] {
        var values: [String: String] = [:]
        for entry in stored {
            let parts = entry.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count == 2, values[parts[0]] == nil else { continue }
            values[parts[0]] = parts[1]
        }
        return values
    }

    static func kinds(_ stored: [String]) -> [String: ContactKind] {
        decode(stored).compactMapValues(ContactKind.init(rawValue:)).filter { $0.value != .sensor }
    }

    static func minutes(_ stored: [String]) -> [String: Int] {
        decode(stored).compactMapValues(Int.init).filter { ContactLogic.alertStops.contains($0.value) }
    }

    /// Sensor → lock; a sensor paired with itself is skipped.
    static func locks(_ stored: [String]) -> [String: String] {
        decode(stored).filter { $0.key != $0.value }
    }

    /// The entries with this ID's replaced by `value`, or removed with nil.
    static func setting(_ stored: [String], id: String, to value: String?) -> [String] {
        var entries = stored.filter { decode([$0]).keys.first != id && !$0.isEmpty }
        if let value { entries.append(encode(id, value)) }
        return entries
    }
}

/// How long a contact sensor has been open, against its Alert When Open time (A3, A4).
nonisolated struct ContactReading: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        /// No Response, or no state yet.
        case unknown
        case closed
        /// Open: amber, Budget's "needs you".
        case open
        /// Open past its alert time: red-orange, Budget's "over".
        case over
    }

    var tone: Tone
    /// Whole minutes open; nil while closed, or when the app didn't see it open (it was opened
    /// while the app wasn't running), so no time is guessed.
    var minutesOpen: Int?
    /// Whole minutes left before its alert time, at least 1; nil with no alert, no known time
    /// open, or once past it.
    var minutesLeft: Int?
    /// How far along to the alert time, 0…1, for the popover's bar; nil where there's no count.
    var progress: Double?

    var isOpen: Bool { tone == .open || tone == .over }
}

/// One room's contact sensors and locks, as rules (35).
nonisolated enum ContactLogic {
    /// Alert When Open's stops, in minutes (A3); 0 is Off.
    static let alertStops = [0, 1, 2, 5, 10, 15, 30]
    /// A freezer's Alert When Open until someone changes it (question 5).
    static let freezerAlertMinutes = 5

    /// Show As: what was picked, else Sensor.
    static func kind(_ sensorID: String, _ choices: RoomChoices) -> ContactKind {
        choices.contactKinds[sensorID] ?? .sensor
    }

    /// Alert When Open in minutes, 0 for Off: what was picked, else 5 for a freezer and Off for
    /// anything else (A3).
    static func alertMinutes(_ sensorID: String, _ choices: RoomChoices) -> Int {
        choices.openAlerts[sensorID] ?? (kind(sensorID, choices) == .freezer ? freezerAlertMinutes : 0)
    }

    /// Whether a contact sensor reads open; nil with No Response or no reading. HomeKit's
    /// `ContactState` is 0 while the contact is detected (closed), 1 while it isn't (open).
    static func isOpen(_ fixture: RoomFixture) -> Bool? {
        guard fixture.kind == .contact, fixture.reachable, let state = fixture.state else { return nil }
        return state != 0
    }

    /// The state rule (A4): closed, open, or open past its alert time once it's been open that
    /// long. Without a known open time it's only open: never red on a guess.
    static func reading(_ fixture: RoomFixture, alertMinutes: Int, now: Date) -> ContactReading {
        guard let open = isOpen(fixture) else { return ContactReading(tone: .unknown) }
        guard open else { return ContactReading(tone: .closed) }
        guard let since = fixture.since else { return ContactReading(tone: .open) }
        let elapsed = max(0, now.timeIntervalSince(since))
        let minutesOpen = Int(elapsed / 60)
        guard alertMinutes > 0 else { return ContactReading(tone: .open, minutesOpen: minutesOpen) }
        let limit = Double(alertMinutes * 60)
        if elapsed >= limit {
            return ContactReading(tone: .over, minutesOpen: minutesOpen, progress: 1)
        }
        let left = max(1, Int(((limit - elapsed) / 60).rounded(.up)))
        return ContactReading(tone: .open, minutesOpen: minutesOpen, minutesLeft: left, progress: elapsed / limit)
    }

    /// The short state under a squircle's name and in VoiceOver: "Open 6 min", "Open" (under a
    /// minute, or since unknown), "Closed", or "No Response".
    static func caption(_ fixture: RoomFixture, _ reading: ContactReading) -> String {
        switch reading.tone {
        case .unknown:
            fixture.reachable ? String(localized: "Unknown") : String(localized: "No Response")
        case .closed:
            String(localized: "Closed")
        case .open, .over:
            if let minutes = reading.minutesOpen, minutes > 0 {
                String(localized: "Open \(minutes) min")
            } else {
                String(localized: "Open")
            }
        }
    }

    /// The popover's status line: the caption, and since when where the app saw it change
    /// ("Open 6 min · since 2:14 PM", "Closed · since 2:16 PM").
    static func status(_ fixture: RoomFixture, _ reading: ContactReading) -> String {
        let caption = caption(fixture, reading)
        guard reading.tone != .unknown, let since = fixture.since else { return caption }
        return String(localized: "\(caption) · since \(since.formatted(date: .omitted, time: .shortened))")
    }

    /// The line under the popover's bar while open with an alert (A4): "Alert in 4 min", or
    /// "Open past 5 min" once past it; nil otherwise.
    static func alertLine(_ reading: ContactReading, alertMinutes: Int) -> String? {
        guard alertMinutes > 0, reading.isOpen else { return nil }
        if reading.tone == .over { return String(localized: "Open past \(alertMinutes) min") }
        return reading.minutesLeft.map { String(localized: "Alert in \($0) min") }
    }

    /// A stop's label: "Off" or "5 min".
    static func alertText(_ minutes: Int) -> String {
        minutes == 0 ? String(localized: "Off") : String(localized: "\(minutes) min")
    }
}

// MARK: Door + lock

/// A lock somewhere in the home, with its room, for Combine With Lock… and the combined door (35).
nonisolated struct HomeLock: Identifiable, Equatable, Sendable {
    var fixture: RoomFixture
    var roomID: String
    var roomName: String

    var id: String { fixture.id }
}

/// What a tap on the combined squircle, or its popover's Lock tile, does (A6).
nonisolated enum LockTap: Equatable, Sendable {
    case lock
    case unlock
    /// The door is open: ask first ("The door is open. Lock anyway?"), since a bolt thrown on an
    /// open door can hit the frame.
    case confirmLock
    /// No Response, or the lock can't be set from here.
    case unavailable

    /// Locked unlocks; anything else (unlocked, jammed, unknown) locks. Locking with the door
    /// open asks first; unlocking never asks.
    static func decide(doorOpen: Bool?, lock: RoomFixture) -> LockTap {
        guard lock.kind == .lock, lock.reachable, lock.writable else { return .unavailable }
        if lock.state == 1 { return .unlock }
        return doorOpen == true ? .confirmLock : .lock
    }

    /// The target the write sends: 1 to lock, 0 to unlock.
    var target: Int? {
        switch self {
        case .lock, .confirmLock: 1
        case .unlock: 0
        case .unavailable: nil
        }
    }
}

/// A door combined with its lock (35): the lock, wherever it is, and the automations that use
/// either part (A8).
nonisolated struct CombinedLock: Equatable, Sendable {
    var lock: HomeLock
    var automations: [RoomAutomation]
}

/// One room's share of the home's doors and locks (35), worked out from every room so a lock in
/// another room still works: the room's combined doors, its locks shown inside a door (no
/// squircle of their own), and the locks Combine With Lock… offers.
nonisolated struct RoomDoorLocks: Equatable, Sendable {
    /// Contact sensor → its lock, for this room's sensors.
    var combined: [String: CombinedLock] = [:]
    /// This room's locks shown inside a door: no squircle of their own (A5).
    var hiddenLockIDs: Set<String> = []
    /// Every lock in the home not yet combined, this room's first (Combine With Lock…). Only for
    /// a room with a contact sensor.
    var candidates: [HomeLock] = []
    /// Other rooms' locks that this room shows too (F53).
    var shared: [SharedLock] = []

    /// The other rooms' locks shown here, whether picked or combined with one of its doors, by their own room's ID,
    /// which their automations go by (S5). Never this room itself: a lock of its own that shows as another room's door
    /// has its rows here already.
    var sharing: [String: Set<String>] = [:]
}

/// A lock from another room that a room shows too (F53, Also Show In).
nonisolated struct SharedLock: Identifiable, Equatable, Sendable {
    /// The door it's combined with (35), which shows instead (S4).
    struct Door: Equatable, Sendable {
        var sensor: RoomFixture
        var room: RoomSnapshot
        var combined: CombinedLock
    }

    var lock: HomeLock
    var door: Door?

    var id: String { lock.id }
}

nonisolated enum DoorLocks {
    /// The stored pairs that apply (A5, A7): a pair's sensor must be a contact sensor in the room
    /// whose record holds it, and its lock a lock anywhere in the home. Each lock and each sensor
    /// is in one pair at most (in sensor order, the first wins); a pair whose sensor left its room
    /// or whose lock is gone does nothing, so the other part shows as it was.
    /// `pairs`: room ID → (sensor → lock), from each room's record.
    static func active(rooms: [RoomSnapshot], pairs: [String: [String: String]]) -> [String: HomeLock] {
        let locks = homeLocks(rooms)
        let byID = Dictionary(locks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<String> = []
        var active: [String: HomeLock] = [:]
        for room in rooms {
            let sensors = Set(room.fixtures.filter { $0.kind == .contact }.map(\.id))
            for (sensorID, lockID) in (pairs[room.id] ?? [:]).sorted(by: { $0.key < $1.key })
            where sensors.contains(sensorID) && active[sensorID] == nil && !used.contains(lockID) {
                guard let lock = byID[lockID] else { continue }
                active[sensorID] = lock
                used.insert(lockID)
            }
        }
        return active
    }

    /// Every lock in the home, by room.
    static func homeLocks(_ rooms: [RoomSnapshot]) -> [HomeLock] {
        rooms.flatMap { room in
            room.fixtures.filter { $0.kind == .lock }.map { HomeLock(fixture: $0, roomID: room.id, roomName: room.name) }
        }
    }

    /// The room's share (A5, A8): its combined doors with the automations of both parts, its
    /// hidden locks, and for a room with a contact sensor the locks still free, this room's first.
    /// `shared`: room ID → the devices from other rooms it shows (F53).
    static func forRoom(_ room: RoomSnapshot, rooms: [RoomSnapshot], pairs: [String: [String: String]], shared: [String: [String]] = [:]) -> RoomDoorLocks {
        let all = rooms.contains(where: { $0.id == room.id }) ? rooms : rooms + [room]
        let active = active(rooms: all, pairs: pairs)
        let ownLocks = Set(room.fixtures.filter { $0.kind == .lock }.map(\.id))
        let sensors = Set(room.fixtures.filter { $0.kind == .contact }.map(\.id))
        var result = RoomDoorLocks()
        result.hiddenLockIDs = Set(active.values.map(\.id)).intersection(ownLocks)
        for (sensorID, lock) in active where sensors.contains(sensorID) {
            let lockRoom = all.first { $0.id == lock.roomID }
            result.combined[sensorID] = CombinedLock(lock: lock, automations: automations(sensorID: sensorID, lockID: lock.id,
                                                                                         room: room, lockRoom: lockRoom))
        }
        if !sensors.isEmpty {
            let taken = Set(active.values.map(\.id))
            result.candidates = homeLocks(all).filter { !taken.contains($0.id) }.sorted { a, b in
                if (a.roomID == room.id) != (b.roomID == room.id) { return a.roomID == room.id }
                if a.roomName != b.roomName { return a.roomName.localizedStandardCompare(b.roomName) == .orderedAscending }
                return a.fixture.name.localizedStandardCompare(b.fixture.name) == .orderedAscending
            }
        }
        result.shared = self.shared(in: room, rooms: all, active: active, ids: Set(shared[room.id] ?? []))
        let elsewhere = (result.shared.map(\.lock) + result.combined.values.map(\.lock)).filter { $0.roomID != room.id }
        result.sharing = Dictionary(grouping: elsewhere, by: \.roomID).mapValues { Set($0.map(\.id)) }
        return result
    }

    /// The locks a room shows from elsewhere, by name (F53). One that's in the room already, moved there or
    /// combined with one of its doors, isn't one, so it shows once (S7), and one that's gone does nothing.
    private static func shared(in room: RoomSnapshot, rooms: [RoomSnapshot], active: [String: HomeLock], ids: Set<String>) -> [SharedLock] {
        guard !ids.isEmpty else { return [] }
        return homeLocks(rooms).filter { ids.contains($0.id) }.compactMap { lock -> SharedLock? in
            if let sensorID = active.first(where: { $0.value.id == lock.id })?.key {
                guard let doorRoom = rooms.first(where: { $0.fixtures.contains { $0.id == sensorID } }), doorRoom.id != room.id,
                      let sensor = doorRoom.fixtures.first(where: { $0.id == sensorID }) else { return nil }
                let automations = automations(sensorID: sensorID, lockID: lock.id, room: doorRoom, lockRoom: rooms.first { $0.id == lock.roomID })
                return SharedLock(lock: lock, door: .init(sensor: sensor, room: doorRoom, combined: CombinedLock(lock: lock, automations: automations)))
            }
            return lock.roomID == room.id ? nil : SharedLock(lock: lock)
        }.sorted { ($0.lock.fixture.name, $0.id) < ($1.lock.fixture.name, $1.id) }
    }

    /// Every automation that uses the door sensor or its lock (A8), from the sensor's room and
    /// the lock's (when that's another room), each once, by name.
    static func automations(sensorID: String, lockID: String, room: RoomSnapshot, lockRoom: RoomSnapshot?) -> [RoomAutomation] {
        var seen: Set<String> = []
        let here = DeviceAutomations.using([sensorID, lockID], in: room)
        let there = lockRoom.map { $0.id == room.id ? [] : DeviceAutomations.using([lockID], in: $0) } ?? []
        return (here + there)
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Room ID → (sensor → lock), from every room's record.
    static func pairs(_ records: [(roomID: String, doorLocks: [String])]) -> [String: [String: String]] {
        var pairs: [String: [String: String]] = [:]
        for record in records where pairs[record.roomID] == nil {
            pairs[record.roomID] = ContactEntries.locks(record.doorLocks)
        }
        return pairs
    }
}

extension RoomFixture {
    /// A lock's state in a word: "Locked", "Unlocked", "Jammed", "Unknown" or "No Response".
    nonisolated var lockWord: String {
        guard reachable else { return String(localized: "No Response") }
        switch state {
        case 0: return String(localized: "Unlocked")
        case 1: return String(localized: "Locked")
        case 2: return String(localized: "Jammed")
        default: return String(localized: "Unknown")
        }
    }

    /// A lock that's moving to its target: "Locking…" or "Unlocking…"; nil when it's there.
    nonisolated var lockMoving: String? {
        guard kind == .lock, reachable, let target, target != state, target == 0 || target == 1 else { return nil }
        return target == 1 ? String(localized: "Locking…") : String(localized: "Unlocking…")
    }

    /// The lock's last action, as HomeKit's `LockMechanismLastKnownAction` gives it ("Locked by keypad");
    /// nil where it isn't exposed.
    nonisolated var lockActionText: String? {
        guard let lockAction else { return nil }
        return switch lockAction {
        case 0: String(localized: "Locked from inside")
        case 1: String(localized: "Unlocked from inside")
        case 2: String(localized: "Locked from outside")
        case 3: String(localized: "Unlocked from outside")
        case 4: String(localized: "Locked by keypad")
        case 5: String(localized: "Unlocked by keypad")
        case 6: String(localized: "Locked remotely")
        case 7: String(localized: "Unlocked remotely")
        case 8: String(localized: "Locked automatically")
        case 9: String(localized: "Locked by hand")
        case 10: String(localized: "Unlocked by hand")
        default: nil
        }
    }
}
