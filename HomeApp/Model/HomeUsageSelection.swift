import Foundation

/// A room Home Usage can be narrowed to (P3d, H13).
nonisolated struct HomeUsageRoom: Hashable, Identifiable, Sendable {
    var id: String
    var name: String

    /// The rooms with devices that are recorded, by name. The one that's picked is always there, so
    /// opening it from a room with none still says which room it is.
    static func list(_ devices: [HomeUsageDevice], picked: HomeUsageRoom?) -> [HomeUsageRoom] {
        var rooms = Dictionary(devices.map { ($0.roomID, HomeUsageRoom(id: $0.roomID, name: $0.room)) }, uniquingKeysWith: { first, _ in first })
        if let picked, rooms[picked.id] == nil { rooms[picked.id] = picked }
        return rooms.values.sorted(by: isBefore)
    }

    static func isBefore(_ a: Self, _ b: Self) -> Bool {
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
}

/// A room's sensors for the Air page (F34, Q4). A room with nothing else has no numbers anywhere
/// else on Home Usage, so it's only in that page's list.
nonisolated struct HomeUsageSensors: Hashable, Sendable {
    var room: HomeUsageRoom
    /// This device's IDs of the accessories that measure one of `HomeUsageReading`.
    var accessories: [String]

    static func make(_ rooms: [RoomSnapshot]) -> [HomeUsageSensors] {
        rooms.compactMap { room in
            // The media bridge's readings aren't recorded, and come and go.
            let accessories = Set(room.sensors.filter { [.temperature, .humidity, .airQuality].contains($0.kind) }.compactMap(\.accessoryID)
                .filter { !$0.hasPrefix("media-bridge") })
            return accessories.isEmpty ? nil : HomeUsageSensors(room: HomeUsageRoom(id: room.id, name: room.name), accessories: accessories.sorted())
        }
    }
}

/// What's picked on Home Usage, kept from page to page (H13). A room only narrows the devices the
/// numbers are worked out from; there's no other path for one.
nonisolated struct HomeUsageSelection: Equatable, Sendable {
    /// Nil for the whole home.
    private(set) var room: HomeUsageRoom?
    /// The kind beside the overview, where both show; nil for the card with all of them.
    var kind: HomeUsageKind?
    /// What each kind's squircle is on.
    var parts: [HomeUsageKind: HomeUsagePart] = [:]
    /// What the Lights page's other squircle is on, where there are both kinds (F41, U2).
    var lights = HomeUsageLights.main
    /// What the Doors page's squircle is on (F54, R1).
    var doors = HomeUsageDoorChoice.all
    /// Until the new room's numbers say which parts it has.
    private var isNewRoom = false

    init(room: HomeUsageRoom? = nil, kind: HomeUsageKind? = nil, parts: [HomeUsageKind: HomeUsagePart] = [:], lights: HomeUsageLights = .main, doors: HomeUsageDoorChoice = .all) {
        self.room = room
        self.kind = kind
        self.parts = parts
        self.lights = lights
        self.doors = doors
    }

    func devices(_ all: [HomeUsageDevice]) -> [HomeUsageDevice] {
        guard let room else { return all }
        return all.filter { $0.roomID == room.id }
    }

    /// Picks a room, or all of them. False when the page that's open is for a kind the room doesn't
    /// have, so it closes. The Air page stays for a room that only `isMeasured` (F34, Q4).
    mutating func pick(_ room: HomeUsageRoom?, of all: [HomeUsageDevice], open: HomeUsageKind?, isMeasured: Bool = false) -> Bool {
        guard room?.id != self.room?.id else { return true }
        self.room = room
        isNewRoom = true
        guard let open else { return true }
        return open == .air && isMeasured || devices(all).contains { $0.kind == open }
    }

    /// After a room is picked, a part it doesn't have (Vacant without an occupancy sensor, With Locks
    /// without one) goes back to All, and stays there; so do the lights to Main without both kinds. True when the room was new.
    @discardableResult
    mutating func settle(_ report: HomeUsageReport) -> Bool {
        guard isNewRoom else { return false }
        isNewRoom = false
        if !report.hasBothLights { lights = .main }
        if report.doors[doors] == nil { doors = .all }
        parts = parts.filter { kind, part in report.pages(kind, lights)?.contains { $0.part == part } == true }
        return true
    }

    /// The Lights page opens on Vacant, the time that's meant to go down (F50), or All where no room has a sensor.
    func lightPart(_ report: HomeUsageReport) -> HomeUsagePart {
        let part = parts[.lights] ?? .vacant
        return report.pages(.lights, lights)?.contains { $0.part == part } == true ? part : .all
    }

    /// The kind shown beside the overview: the first there is when the one picked isn't there.
    func shownKind(_ report: HomeUsageReport) -> HomeUsageKind? {
        // None where there's only a lock, which has no page.
        kind.flatMap { !report.hasPage($0) ? report.kinds.first?.kind : $0 }
    }
}
