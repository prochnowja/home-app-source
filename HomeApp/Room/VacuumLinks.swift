import SwiftData
import SwiftUI

// 26b - Link to a Room: holding a room's button in the vacuum's popover links
// that area to one of the home's rooms, in the same saved setup as Cleaning Areas….

/// The home's rooms, and its vacuums' names, for the menu. Set by Rooms and by a room's own view.
nonisolated struct VacuumHome: Equatable, Sendable {
    struct Room: Equatable, Sendable {
        let id: String
        let name: String
    }

    var rooms: [Room] = []
    var vacuums: [String: String] = [:]

    /// Unassigned devices aren't a room to link to, but a vacuum can be among them.
    init(rooms: [RoomSnapshot] = [], unassigned: RoomSnapshot? = nil) {
        self.rooms = rooms.map { Room(id: $0.id, name: $0.name) }
        let fixtures = (rooms + [unassigned].compactMap { $0 }).flatMap(\.fixtures)
        vacuums = Dictionary(fixtures.filter { $0.kind == .vacuum }.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

extension EnvironmentValues {
    @Entry var vacuumHome = VacuumHome()
}

/// What linking an area changes. Nothing here writes.
nonisolated enum VacuumLinks {
    /// A room's saved setup, as `RoomCleaningMapping` keeps it.
    struct Setup: Equatable, Sendable {
        let roomID: String
        var vacuumID: String
        var areaIDs: [UInt32]
    }

    /// A room in the menu.
    struct Choice: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let linked: Bool
        /// Set up with another vacuum, which picking it replaces.
        var note: String?
    }

    /// The setups once `area` belongs to `roomID` alone, or to no room (nil). A room left without
    /// areas loses its setup, and one set up with another vacuum changes to this one.
    static func linking(_ area: UInt32, of vacuumID: String, to roomID: String?, reported: [UInt32], in setups: [Setup]) -> [Setup] {
        guard reported.contains(area) else { return setups }
        var result = setups.compactMap { setup -> Setup? in
            guard setup.vacuumID == vacuumID, setup.roomID != roomID, setup.areaIDs.contains(area) else { return setup }
            var left = setup
            // Nor any it no longer reports: with one, the room couldn't be cleaned.
            left.areaIDs.removeAll { $0 == area || !reported.contains($0) }
            return left.areaIDs.isEmpty ? nil : left
        }
        guard let roomID else { return result }
        if let index = result.firstIndex(where: { $0.roomID == roomID }) {
            // In the vacuum's order, again without areas it no longer reports.
            let kept = result[index].vacuumID == vacuumID ? result[index].areaIDs : []
            result[index] = Setup(roomID: roomID, vacuumID: vacuumID, areaIDs: reported.filter { $0 == area || kept.contains($0) })
        } else {
            result.append(Setup(roomID: roomID, vacuumID: vacuumID, areaIDs: [area]))
        }
        return result
    }

    /// The home's rooms in its order, those with the area's name first.
    static func choices(for area: RoomFixture.Vacuum.Area, of vacuumID: String, in home: VacuumHome, setups: [Setup]) -> [Choice] {
        let choices = home.rooms.map { room in
            let setup = setups.first { $0.roomID == room.id }
            var choice = Choice(id: room.id, name: room.name, linked: setup?.vacuumID == vacuumID && setup?.areaIDs.contains(area.id) == true)
            if let setup, setup.vacuumID != vacuumID {
                choice.note = home.vacuums[setup.vacuumID].map { String(localized: "Uses \($0)") } ?? String(localized: "Uses Another Vacuum")
            }
            return choice
        }
        func matches(_ choice: Choice) -> Bool {
            choice.name.compare(area.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return choices.filter(matches) + choices.filter { !matches($0) }
    }
}

extension RoomCleaningMapping {
    var setup: VacuumLinks.Setup { .init(roomID: roomID, vacuumID: vacuumID, areaIDs: areaIDs) }

    /// Saves only what differs from `mappings`; on an error nothing changes.
    static func save(_ setups: [VacuumLinks.Setup], over mappings: [RoomCleaningMapping], in context: ModelContext) throws {
        do {
            try context.transaction {
                for mapping in mappings where !setups.contains(where: { $0.roomID == mapping.roomID }) {
                    context.delete(mapping)
                }
                for setup in setups {
                    guard let mapping = mappings.first(where: { $0.roomID == setup.roomID }) else {
                        context.insert(RoomCleaningMapping(roomID: setup.roomID, vacuumID: setup.vacuumID, areaIDs: setup.areaIDs))
                        continue
                    }
                    guard mapping.setup != setup else { continue }
                    mapping.vacuumID = setup.vacuumID
                    mapping.areaIDs = setup.areaIDs
                }
            }
        } catch {
            context.rollback()
            throw error
        }
    }
}
