import Foundation

/// A HomeKit zone groups rooms by ID. HomeKit allows a room to belong to several zones.
nonisolated struct RoomArea: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let roomIDs: Set<String>

    struct Section: Identifiable {
        let area: RoomArea?
        let rooms: [RoomSnapshot]

        var id: String? { area?.id }
    }

    static func sections(rooms: [RoomSnapshot], areas: [RoomArea]) -> [Section] {
        let sections = areas.sorted { a, b in
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
        }.compactMap { area -> Section? in
            let members = rooms.filter { area.roomIDs.contains($0.id) }
            return members.isEmpty ? nil : Section(area: area, rooms: members)
        }
        let assigned = Set(sections.flatMap { $0.rooms.map(\.id) })
        let others = rooms.filter { !assigned.contains($0.id) }
        return others.isEmpty ? sections : sections + [Section(area: nil, rooms: others)]
    }
}
