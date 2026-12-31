import Foundation
import SwiftData

/// Move to Area: a long press on a room card moves the room to another area.
/// Areas are HomeKit zones, so the move is made in HomeKit (`HMZone.addRoom` / `removeRoom`) and
/// the page follows once HomeKit confirms it. HomeKit lets a room belong to several zones: the move
/// changes only the area the card is shown in.
nonisolated enum RoomMove {
    /// One HomeKit write.
    enum Step: Equatable, Sendable {
        case add(room: String, zone: String)
        case remove(room: String, zone: String)
    }

    enum Outcome: Equatable, Sendable {
        case moved
        /// Nothing changed in HomeKit: the first write failed, or a later one failed and was undone.
        case failed
        /// A write failed and undoing the earlier ones failed too; HomeKit holds whatever it holds,
        /// and the page shows that once it reloads.
        case partlyMoved
    }

    /// The areas a room shown in `from` can move to: every other area it isn't already in, by
    /// name, then No Area (nil) when it's shown in an area.
    static func destinations(for room: String, from: String?, areas: [RoomArea]) -> [RoomArea?] {
        let others = areas.filter { $0.id != from && !$0.roomIDs.contains(room) }.sorted { a, b in
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
        }
        return others.map(Optional.some) + (from == nil ? [] : [nil])
    }

    /// The writes that move `room` from the area it's shown in (nil: No Area) to `to` (nil: No
    /// Area). The new zone is added first, so a failure part way never leaves the room in no
    /// area by mistake.
    static func steps(room: String, from: String?, to: String?) -> [Step] {
        guard from != to else { return [] }
        var steps: [Step] = []
        if let to { steps.append(.add(room: room, zone: to)) }
        if let from { steps.append(.remove(room: room, zone: from)) }
        return steps
    }

    /// The write that undoes `step`.
    static func undo(_ step: Step) -> Step {
        switch step {
        case .add(let room, let zone): .remove(room: room, zone: zone)
        case .remove(let room, let zone): .add(room: room, zone: zone)
        }
    }

    /// Runs `steps` in order with `perform` (true when HomeKit confirms). If one fails, the steps
    /// already made are undone, last first.
    @MainActor static func run(_ steps: [Step], perform: (Step) async -> Bool) async -> Outcome {
        var done: [Step] = []
        for step in steps {
            guard await perform(step) else {
                for made in done.reversed() {
                    guard await perform(undo(made)) else { return .partlyMoved }
                }
                return .failed
            }
            done.append(step)
        }
        return .moved
    }
}

extension RoomOrderStore {
    /// After a move HomeKit confirmed: the room's saved spots in the area it left and the one it
    /// joined are cleared (v5 orders and 10b columns), so it's placed in the new area like a room
    /// never placed (first empty column, else the shortest; F1) and the old area keeps its other
    /// rooms where they are. Area keys as `RoomOrder.key`.
    static func roomMoved(_ room: String, areas: Set<String>, positions: [RoomPosition],
                          placements: [RoomPlacement], in context: ModelContext) {
        for entry in positions where entry.roomID == room && areas.contains(entry.areaID) { context.delete(entry) }
        for entry in placements where entry.roomID == room && areas.contains(entry.areaID) { context.delete(entry) }
        RoomLightsEditing.save(context)
    }
}
