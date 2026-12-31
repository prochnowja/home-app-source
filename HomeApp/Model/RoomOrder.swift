import CoreGraphics
import Foundation
import SwiftData

/// Orders of IDs: the areas on the Rooms page (10b, Sort Areas), and the rooms in one column.
nonisolated enum RoomOrder {
    /// The key an area's rooms and place are stored under: its zone ID, or "" for Other Rooms.
    static func key(_ areaID: String?) -> String { areaID ?? "" }

    /// `homeOrder` in the arranged order: IDs with a saved position first, by position, then the
    /// rest in Home's order. Saved IDs that are no longer there drop out.
    static func ordered(_ homeOrder: [String], positions: [String: Int]) -> [String] {
        let home = Dictionary(homeOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let arranged = homeOrder.filter { positions[$0] != nil }.sorted { a, b in
            let (pa, pb) = (positions[a] ?? 0, positions[b] ?? 0)
            return pa == pb ? home[a] ?? 0 < home[b] ?? 0 : pa < pb
        }
        return arranged + homeOrder.filter { positions[$0] == nil }
    }

    /// `ordered`, with an earlier arrangement given as a list (the editing session's).
    static func ordered(_ homeOrder: [String], following arranged: [String]) -> [String] {
        ordered(homeOrder, positions: Dictionary(arranged.enumerated().map { ($1, $0) },
                                                 uniquingKeysWith: { first, _ in first }))
    }

    /// Dragging `room` onto `target` puts it in the target's spot; the IDs between shift over.
    static func moving(_ room: String, onto target: String, in order: [String]) -> [String] {
        guard room != target, let from = order.firstIndex(of: room), let to = order.firstIndex(of: target) else {
            return order
        }
        var result = order
        result.remove(at: from)
        result.insert(room, at: to)
        return result
    }

    /// Saved slots by area key, then room ID: a v5 order (no column) under each room's column
    /// and place where both are saved.
    static func slots(positions: [(areaID: String, roomID: String, position: Int)],
                      placements: [(areaID: String, roomID: String, column: Int, position: Int)])
        -> [String: [String: RoomColumns.Slot]] {
        var result: [String: [String: RoomColumns.Slot]] = [:]
        for entry in positions {
            result[entry.areaID, default: [:]][entry.roomID] = RoomColumns.Slot(column: nil, position: entry.position)
        }
        for entry in placements {
            result[entry.areaID, default: [:]][entry.roomID] = RoomColumns.Slot(column: entry.column, position: entry.position)
        }
        return result
    }
}

/// An Arrange Rooms editing session: each area's room slots and the areas' order while editing.
/// Nothing is stored until Done (`RoomOrderStore.save`); Cancel drops the session.
nonisolated struct RoomArrangeSession: Equatable {
    typealias Slots = [String: RoomColumns.Slot]

    /// Room IDs by area key, in Home's order now (`update(home:areas:)` keeps it current).
    private(set) var homeOrders: [String: [String]]
    /// Area keys in Home's order now.
    private(set) var homeAreaOrder: [String]
    /// Each area's slots when editing started, kept to the rooms in the home now.
    private(set) var startSlots: [String: Slots]
    /// Each area's slots now. An empty area follows Home's order.
    private(set) var slots: [String: Slots]
    /// The areas' order when editing started, and now.
    private(set) var startAreaOrder: [String]
    private(set) var areaOrder: [String]
    /// The gap between cards, for placing rooms never placed (as the layout does).
    let spacing: CGFloat

    init(homeOrders: [String: [String]], homeAreaOrder: [String], slots: [String: Slots], areaOrder: [String],
         spacing: CGFloat) {
        self.homeOrders = homeOrders
        self.homeAreaOrder = homeAreaOrder
        startSlots = slots
        self.slots = slots
        startAreaOrder = areaOrder
        self.areaOrder = areaOrder
        self.spacing = spacing
        update(home: homeOrders, areas: homeAreaOrder)
    }

    /// Keeps the session in step with the home while editing: rooms HomeKit adds have no slot, so
    /// they're placed like rooms never placed (and can be moved like the rest); removed rooms and
    /// areas drop out; added areas go at the end; and Reset and Done compare with Home's order
    /// as it is now.
    mutating func update(home: [String: [String]], areas: [String]) {
        func kept(_ all: [String: Slots]) -> [String: Slots] {
            home.reduce(into: [:]) { result, area in
                let rooms = Set(area.value)
                let slots = (all[area.key] ?? [:]).filter { rooms.contains($0.key) }
                if !slots.isEmpty { result[area.key] = slots }
            }
        }
        homeOrders = home
        homeAreaOrder = areas
        startSlots = kept(startSlots)
        slots = kept(slots)
        startAreaOrder = RoomOrder.ordered(areas, following: startAreaOrder)
        areaOrder = RoomOrder.ordered(areas, following: areaOrder)
    }

    /// Every area's rooms and the areas themselves are in Home's order, so Reset has nothing to do.
    var isInHomeOrder: Bool { slots.isEmpty && areaOrder == homeAreaOrder }

    /// An area's columns now. `rooms` are its rooms in page order (`RoomColumns.reading`), and
    /// `heights` the cards' heights, for placing rooms never placed as the layout does.
    func columns(in area: String, rooms: [String], heights: [String: CGFloat]) -> [[String]] {
        RoomColumns.arrange(rooms, slots: slots[area] ?? [:], heights: heights, spacing: spacing)
    }

    /// An area's rooms in page order, before heights are known.
    func reading(in area: String, home homeOrder: [String]) -> [String] {
        RoomColumns.reading(homeOrder, slots: slots[area] ?? [:])
    }

    // MARK: Rooms

    /// F2: dropped on a room in its area, a room takes that room's spot in its column.
    mutating func move(_ room: String, onto target: String, in area: String, heights: [String: CGFloat]) {
        change(area, heights: heights) { RoomColumns.moving(room, onto: target, in: $0) }
    }

    /// F2, F5: dropped on a column's drop zone, or Move to Column N: to the bottom of that column.
    mutating func move(_ room: String, toColumn column: Int, in area: String, heights: [String: CGFloat]) {
        change(area, heights: heights) { RoomColumns.moving(room, toColumn: column, in: $0) }
    }

    mutating func moveEarlier(_ room: String, in area: String, heights: [String: CGFloat]) {
        change(area, heights: heights) { RoomColumns.movingEarlier(room, in: $0) }
    }

    mutating func moveLater(_ room: String, in area: String, heights: [String: CGFloat]) {
        change(area, heights: heights) { RoomColumns.movingLater(room, in: $0) }
    }

    /// A move keeps the whole area's three-column arrangement as the layout shows it (with the
    /// cards' measured heights), each room in its column, so nothing else shifts; a move that
    /// changes nothing leaves the area as it was. Where the arrangement would depend on a card not
    /// measured yet, nothing moves rather than guess (10b review, minor 4).
    private mutating func change(_ area: String, heights: [String: CGFloat], _ move: ([[String]]) -> [[String]]) {
        guard let home = homeOrders[area],
              let before = RoomColumns.measuredArrangement(reading(in: area, home: home), slots: slots[area] ?? [:],
                                                           heights: heights, spacing: spacing)
        else { return }
        let after = move(before)
        guard after != before else { return }
        slots[area] = RoomColumns.slots(after)
    }

    // MARK: F4 Sort Areas

    /// The native list's move: the areas at `source` go before the one at `destination` (as the
    /// list counts it, before they're taken out), keeping their order.
    mutating func moveAreas(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.filter(areaOrder.indices.contains).map { areaOrder[$0] }
        let before = areaOrder.indices.filter { $0 < destination && !source.contains($0) }.count
        var rest = areaOrder.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        rest.insert(contentsOf: moving, at: min(before, rest.count))
        areaOrder = rest
    }

    /// VoiceOver's Move Up (-1) and Move Down (+1) in the Sort Areas list.
    mutating func moveArea(_ area: String, by offset: Int) {
        guard let index = areaOrder.firstIndex(of: area), areaOrder.indices.contains(index + offset) else { return }
        areaOrder.swapAt(index, index + offset)
    }

    // MARK: Reset and Done

    /// Reset: every area's rooms placed as Home orders them, and the areas in Home's order. Done
    /// then clears the saved slots and places, so the page follows Home again.
    mutating func resetToHomeOrder() {
        slots = [:]
        areaOrder = homeAreaOrder
        didReset = true
    }

    /// Reset was used this session: Done then clears every area's saved place, including areas
    /// with no rooms right now.
    private(set) var didReset = false

    /// What Done stores for an area's rooms, or for the areas' order.
    enum Change<Value: Equatable>: Equatable {
        /// Back in Home's order: what's saved is cleared, so it follows Home again.
        case followHome
        /// The new arrangement.
        case save(Value)
    }

    /// The areas whose rooms Done changes; areas left as they started aren't listed.
    var changes: [String: Change<Slots>] {
        var result: [String: Change<Slots>] = [:]
        for area in homeOrders.keys {
            let now = slots[area] ?? [:]
            if now.isEmpty {
                result[area] = .followHome
            } else if now != startSlots[area] ?? [:] {
                result[area] = .save(now)
            }
        }
        return result
    }

    /// What Done stores for the areas' order, if anything: nothing when it's as it started.
    var areaChange: Change<[String]>? {
        guard areaOrder != startAreaOrder else { return nil }
        return areaOrder == homeAreaOrder ? .followHome : .save(areaOrder)
    }
}

/// Saves an Arrange Rooms session on Done.
enum RoomOrderStore {
    /// Stores each changed area's columns, clears areas back in Home's order, and removes saved
    /// places of rooms no longer in that area (or of areas that are gone). An area saved here
    /// drops its v5 order, now replaced by columns. Then stores or clears the areas' order.
    /// `current` is each shown area's rooms (area key → room IDs).
    static func save(_ session: RoomArrangeSession, current: [String: [String]], positions: [RoomPosition],
                     placements: [RoomPlacement], areas: [AreaPosition], in context: ModelContext) {
        let changes = session.changes
        func stale(_ area: String, _ room: String) -> Bool { !(current[area]?.contains(room) ?? false) }

        var seenPositions: Set<[String]> = []
        for entry in positions {
            let replaced = changes[entry.areaID] != nil
            if stale(entry.areaID, entry.roomID) || replaced
                || !seenPositions.insert([entry.areaID, entry.roomID]).inserted {
                context.delete(entry)
            }
        }

        var kept: [String: [String: RoomPlacement]] = [:]
        for entry in placements {
            let unplaced: Bool = switch changes[entry.areaID] {
            case .followHome: true
            case .save(let slots): slots[entry.roomID]?.column == nil
            case nil: false
            }
            if stale(entry.areaID, entry.roomID) || unplaced || kept[entry.areaID]?[entry.roomID] != nil {
                context.delete(entry)
            } else {
                kept[entry.areaID, default: [:]][entry.roomID] = entry
            }
        }
        for (area, change) in changes {
            guard case .save(let slots) = change else { continue }
            for (room, slot) in slots where !stale(area, room) {
                guard let column = slot.column else { continue }
                if let entry = kept[area]?[room] {
                    if entry.column != column { entry.column = column }
                    if entry.position != slot.position { entry.position = slot.position }
                } else {
                    context.insert(RoomPlacement(roomID: room, areaID: area, column: column, position: slot.position))
                }
            }
        }

        // An area with no rooms right now isn't in the session's order; unless Reset was used, it
        // keeps its saved place for when its rooms come back (10b review, minor 3). When such an
        // area has a place, the shown areas are stored in Home's order around it rather than
        // cleared, so it doesn't jump ahead of them.
        let shownAreas = Set(session.homeAreaOrder)
        let hasHidden = areas.contains { !shownAreas.contains($0.areaID) }
        if session.didReset, session.areaOrder == session.homeAreaOrder {
            // Reset and not sorted since: every area follows Home again, those with no rooms too.
            for entry in areas { context.delete(entry) }
        } else {
            switch session.areaChange {
            case .followHome where !hasHidden:
                for entry in areas { context.delete(entry) }
            case .followHome:
                store(session.homeAreaOrder, areas: areas, in: context)
            case .save(let order):
                store(order, areas: areas, in: context)
            case nil:
                break
            }
        }
        RoomLightsEditing.save(context)
    }

    /// Stores `order`'s places, keeping the places of areas not in it.
    private static func store(_ order: [String], areas: [AreaPosition], in context: ModelContext) {
        var keptAreas: [String: AreaPosition] = [:]
        for entry in areas {
            if keptAreas[entry.areaID] != nil {
                context.delete(entry)
            } else {
                keptAreas[entry.areaID] = entry
            }
        }
        for (position, area) in order.enumerated() {
            if let entry = keptAreas[area] {
                if entry.position != position { entry.position = position }
            } else {
                context.insert(AreaPosition(areaID: area, position: position))
            }
        }
    }
}
