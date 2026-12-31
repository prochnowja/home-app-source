import CoreFoundation
import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// 10 - Arrange Rooms, and 10b - Columns and Areas.
@MainActor
struct RoomOrderTests {
    private typealias Slot = RoomColumns.Slot

    /// Rooms in a layout, never placed: item 10's rule, unchanged.
    private func place(_ heights: [CGFloat], shown: Int = 3, spacing: CGFloat = 12) -> (placements: [RoomColumns.Placement], heights: [CGFloat]) {
        RoomColumns.place(heights.map { _ in .room(nil) }, heights: heights, shown: shown, spacing: spacing)
    }

    // MARK: E1 Placement (rooms never placed)

    /// One row first: the first cards take one column each, left to right, however tall.
    @Test func cardsFillOneRowBeforeStacking() {
        let placed = place([300, 100, 300])
        #expect(placed.placements.map(\.column) == [0, 1, 2])
        #expect(placed.placements.map(\.y) == [0, 0, 0])
        #expect(placed.heights == [300, 100, 300])
    }

    /// Two camera rooms and two short rooms: the cameras each get a column and the short rooms
    /// share the third, in whichever order they come.
    @Test func extraCardsGoToTheShortestColumn() {
        let cameraFirst = place([300, 300, 100, 100])
        #expect(cameraFirst.placements.map(\.column) == [0, 1, 2, 2])
        #expect(cameraFirst.placements[3].y == 112)

        // Home's order with a short room between the cameras: the second short room still goes
        // under the first, not under a camera.
        let homeOrder = place([300, 100, 300, 100])
        #expect(homeOrder.placements.map(\.column) == [0, 1, 2, 1])
        #expect(homeOrder.heights == [300, 212, 300])
    }

    @Test func fewerCardsThanColumnsLeaveTheRestEmpty() {
        let placed = place([120])
        #expect(placed.placements == [RoomColumns.Placement(column: 0, y: 0)])
        #expect(placed.heights == [120, 0, 0])
        #expect(place([50, 60], shown: 1, spacing: 10).placements.map(\.y) == [0, 60])
    }

    // MARK: F1 Column placement

    /// Three short rooms arranged as two stacked in the first column and the third column blank.
    @Test func savedColumnsKeepAnEmptiedColumnEmpty() {
        let slots = ["a": Slot(column: 0, position: 0), "b": Slot(column: 0, position: 1), "c": Slot(column: 1, position: 0)]
        #expect(RoomColumns.arrange(["a", "b", "c"], slots: slots, spacing: 12) == [["a", "b"], ["c"], []])
        let placed = RoomColumns.place(["a", "b", "c"].map { .room(slots[$0]) }, heights: [100, 100, 100], shown: 3, spacing: 12)
        #expect(placed.placements.map(\.column) == [0, 0, 1])
        #expect(placed.placements.map(\.y) == [0, 112, 0])
        #expect(placed.heights == [212, 100, 0])
    }

    /// Placed rooms go by their place in the column, whatever order they come in.
    @Test func placedRoomsFollowTheirPlaceInTheColumn() {
        let slots = ["a": Slot(column: 2, position: 1), "b": Slot(column: 2, position: 0), "c": Slot(column: 0, position: 0)]
        #expect(RoomColumns.arrange(["a", "b", "c"], slots: slots, spacing: 12) == [["c"], [], ["b", "a"]])
        // A column out of range (a later schema's, say) lands in the nearest one.
        #expect(RoomColumns.arrange(["a"], slots: ["a": Slot(column: 7, position: 0)], spacing: 12) == [[], [], ["a"]])
    }

    /// A room never placed fills the first empty column, else stacks under the shortest, in
    /// Home's order.
    @Test func roomsNeverPlacedFillTheFirstEmptyColumnThenTheShortest() {
        let slots = ["a": Slot(column: 0, position: 0), "b": Slot(column: 2, position: 0)]
        #expect(RoomColumns.arrange(["a", "b", "new"], slots: slots, spacing: 12) == [["a"], ["new"], ["b"]])
        let full = ["a": Slot(column: 0, position: 0), "b": Slot(column: 1, position: 0), "c": Slot(column: 2, position: 0)]
        let heights: [String: CGFloat] = ["a": 300, "b": 100, "c": 200, "new": 100, "newer": 100]
        #expect(RoomColumns.arrange(["a", "b", "c", "new", "newer"], slots: full, heights: heights, spacing: 12)
                == [["a"], ["b", "new"], ["c", "newer"]])
    }

    /// F6: a v5 order (no column) places as item 10 did: one row first, then the shortest column,
    /// in the saved order, then rooms not yet arranged in Home's order.
    @Test func aV5OrderPlacesAsItDidBefore() {
        let v5 = ["hall": Slot(column: nil, position: 0), "living": Slot(column: nil, position: 1),
                  "office": Slot(column: nil, position: 2), "kitchen": Slot(column: nil, position: 3)]
        let rooms = ["living", "office", "hall", "kitchen", "new"]
        let heights: [String: CGFloat] = ["hall": 300, "living": 300, "office": 100, "kitchen": 100, "new": 100]
        #expect(RoomColumns.arrange(rooms, slots: v5, heights: heights, spacing: 12)
                == [["hall"], ["living"], ["office", "kitchen", "new"]])
        #expect(RoomColumns.reading(rooms, slots: v5) == ["hall", "living", "office", "kitchen", "new"])
    }

    @Test func readingOrderIsColumnsThenAV5OrderThenHomesOrder() {
        let slots = ["c": Slot(column: 1, position: 0), "a": Slot(column: 0, position: 1), "b": Slot(column: 0, position: 0),
                     "d": Slot(column: nil, position: 0)]
        #expect(RoomColumns.reading(["a", "b", "c", "d", "e", "f"], slots: slots) == ["b", "a", "c", "d", "e", "f"])
        #expect(RoomColumns.slots([["b", "a"], [], ["c"]])
                == ["b": Slot(column: 0, position: 0), "a": Slot(column: 0, position: 1), "c": Slot(column: 2, position: 0)])
    }

    @Test func savedSlotsReadV5PositionsUnderColumns() {
        let slots = RoomOrder.slots(positions: [("z", "a", 0), ("z", "b", 1), ("", "c", 0)],
                                    placements: [("z", "b", 2, 0), ("y", "d", 1, 3)])
        #expect(slots == ["z": ["a": Slot(column: nil, position: 0), "b": Slot(column: 2, position: 0)],
                          "": ["c": Slot(column: nil, position: 0)], "y": ["d": Slot(column: 1, position: 3)]])
        #expect(RoomOrder.key("z") == "z" && RoomOrder.key(nil) == "")
    }

    // MARK: F2 Drop zones

    @Test func droppingOnARoomTakesItsSpotInItsColumn() {
        let columns = [["a", "b", "c"], ["d"], []]
        // Within a column, as item 10: the rooms between shift over.
        #expect(RoomColumns.moving("a", onto: "c", in: columns) == [["b", "c", "a"], ["d"], []])
        #expect(RoomColumns.moving("c", onto: "a", in: columns) == [["c", "a", "b"], ["d"], []])
        // From another column: it takes the spot and the rest shift down.
        #expect(RoomColumns.moving("d", onto: "b", in: columns) == [["a", "d", "b", "c"], [], []])
        #expect(RoomColumns.moving("b", onto: "d", in: columns) == [["a", "c"], ["b", "d"], []])
        #expect(RoomColumns.moving("a", onto: "a", in: columns) == columns)
        #expect(RoomColumns.moving("a", onto: "elsewhere", in: columns) == columns)
    }

    @Test func droppingOnAZoneGoesToTheBottomOfThatColumn() {
        let columns = [["a", "b"], ["c"], []]
        #expect(RoomColumns.moving("a", toColumn: 2, in: columns) == [["b"], ["c"], ["a"]])
        #expect(RoomColumns.moving("c", toColumn: 0, in: columns) == [["a", "b", "c"], [], []])
        #expect(RoomColumns.moving("a", toColumn: 0, in: columns) == [["b", "a"], ["c"], []])
        #expect(RoomColumns.moving("a", toColumn: 3, in: columns) == columns)
    }

    /// The mockup's example: Office under Kitchen, and the third column goes blank.
    @Test func threeShortRoomsArrangedAsOneColumnAndABlankOne() {
        var session = RoomArrangeSession(homeOrders: ["main": ["living", "kitchen", "office"]], homeAreaOrder: ["main"],
                                         slots: [:], areaOrder: ["main"], spacing: 12)
        let rooms = session.reading(in: "main", home: ["living", "kitchen", "office"])
        #expect(session.columns(in: "main", rooms: rooms, heights: [:]) == [["living"], ["kitchen"], ["office"]])
        session.move("office", toColumn: 1, in: "main", heights: [:])
        #expect(session.columns(in: "main", rooms: rooms, heights: [:]) == [["living"], ["kitchen", "office"], []])
        #expect(session.changes == ["main": .save(["living": Slot(column: 0, position: 0),
                                                   "kitchen": Slot(column: 1, position: 0),
                                                   "office": Slot(column: 1, position: 1)])])
    }

    /// Cards can't leave their area: a target from another area is ignored.
    @Test func sessionMovesStayInTheirArea() {
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b"], "down": ["c", "d"]], homeAreaOrder: ["down", "up"],
                                         slots: [:], areaOrder: ["down", "up"], spacing: 12)
        session.move("a", onto: "c", in: "up", heights: [:])
        session.move("a", toColumn: 2, in: "down", heights: [:])
        #expect(session.slots.isEmpty)
        session.move("a", onto: "b", in: "up", heights: [:])
        #expect(session.columns(in: "up", rooms: ["a", "b"], heights: [:]) == [[], ["a", "b"], []])
        #expect(session.slots["down"] == nil)
    }

    // MARK: F3 Narrower screens

    @Test func twoColumnsPutTheThirdUnderTheShorterOfTheFirstTwo() {
        #expect(RoomColumns.fold([300, 100, 100], into: 2) == [[0], [1, 2]])
        #expect(RoomColumns.fold([100, 300, 100], into: 2) == [[0, 2], [1]])
        #expect(RoomColumns.fold([100, 100, 100], into: 2) == [[0, 2], [1]])
        #expect(RoomColumns.fold([1, 2, 3], into: 1) == [[0, 1, 2]])
        #expect(RoomColumns.fold([1, 2, 3], into: 3) == [[0], [1], [2]])

        // A camera room in column 1, a short room in column 2, and two in column 3: the third
        // column's rooms go under the short room, in order.
        let slots: [Slot] = [Slot(column: 0, position: 0), Slot(column: 1, position: 0),
                             Slot(column: 2, position: 0), Slot(column: 2, position: 1)]
        let placed = RoomColumns.place(slots.map { .room($0) }, heights: [300, 100, 100, 50], shown: 2, spacing: 12)
        #expect(placed.placements.map(\.column) == [0, 1, 1, 1])
        #expect(placed.placements.map(\.y) == [0, 0, 112, 224])
        #expect(placed.heights == [300, 274])
    }

    @Test func oneColumnReadsColumnsOneTwoThree() {
        let slots: [Slot] = [Slot(column: 2, position: 0), Slot(column: 0, position: 0), Slot(column: 1, position: 0),
                             Slot(column: 0, position: 1)]
        let placed = RoomColumns.place(slots.map { .room($0) }, heights: [10, 20, 30, 40], shown: 1, spacing: 0)
        #expect(placed.placements.map(\.column) == [0, 0, 0, 0])
        // Column 1 (20, 40), then column 2 (30), then column 3 (10).
        #expect(placed.placements.map(\.y) == [90, 0, 60, 20])
    }

    /// Each column ends in one drop zone, an empty column too; never one mid-column or two in a
    /// row. Zones don't change where rooms go. (The page shows zones only with three columns; the
    /// layout still ends any shown column in its zone.)
    @Test func dropZonesEndEachShownColumn() {
        let rooms: [RoomColumns.Item] = [.room(Slot(column: 0, position: 0)), .room(Slot(column: 0, position: 1)),
                                         .room(Slot(column: 1, position: 0))]
        let wide = RoomColumns.place(rooms + [.zone(0), .zone(1), .zone(2)], heights: [100, 100, 100, 60, 60, 60],
                                     shown: 3, spacing: 12)
        #expect(wide.placements.map(\.column) == [0, 0, 1, 0, 1, 2])
        #expect(wide.placements.map(\.y) == [0, 112, 0, 224, 112, 0])

        let two = RoomColumns.place(rooms + [.zone(0), .zone(1)], heights: [100, 100, 100, 60, 60], shown: 2, spacing: 12)
        #expect(two.placements.map(\.column) == [0, 0, 1, 0, 1])
        #expect(two.placements.map(\.y) == [0, 112, 0, 224, 112])

        let one = RoomColumns.place(rooms + [.zone(0)], heights: [100, 100, 100, 60], shown: 1, spacing: 12)
        #expect(one.placements.map(\.y) == [0, 112, 224, 336])
        #expect(RoomColumns.place(rooms, heights: [100, 100, 100], shown: 1, spacing: 12).heights == [324])
    }

    /// Review blocking 1: an area with no saved columns (Home's order, or a v5 order) is placed with
    /// item 10's rule at the columns shown, not placed for three and folded, so it looks as it did.
    @Test func aV5OrderAtTwoAndOneColumnsPlacesAsItDidBefore() {
        let v5 = ["hall": Slot(column: nil, position: 0), "living": Slot(column: nil, position: 1),
                  "office": Slot(column: nil, position: 2), "kitchen": Slot(column: nil, position: 3)]
        let rooms = RoomColumns.reading(["living", "office", "hall", "kitchen"], slots: v5)
        let heights: [String: CGFloat] = ["hall": 300, "living": 300, "office": 100, "kitchen": 100]
        #expect(RoomColumns.shownColumns(rooms, slots: v5, heights: heights, shown: 2, spacing: 12)
                == [["hall", "office"], ["living", "kitchen"]])
        #expect(RoomColumns.shownColumns(rooms, slots: v5, heights: heights, shown: 1, spacing: 12)
                == [["hall", "living", "office", "kitchen"]])
        #expect(RoomColumns.shownColumns(rooms, slots: v5, heights: heights, shown: 3, spacing: 12)
                == [["hall"], ["living"], ["office", "kitchen"]])

        // Home's order, never arranged: the same rule, so iPhone reads Home's order.
        let home = ["living", "office", "hall", "kitchen"]
        #expect(RoomColumns.shownColumns(home, slots: [:], heights: heights, shown: 2, spacing: 12)
                == [["living", "kitchen"], ["office", "hall"]])
        #expect(RoomColumns.shownColumns(home, slots: [:], heights: heights, shown: 1, spacing: 12) == [home])

        // The layout agrees.
        let placed = RoomColumns.place(rooms.map { .room(v5[$0]) }, heights: rooms.map { heights[$0] ?? 0 },
                                       shown: 2, spacing: 12)
        #expect(placed.placements.map(\.column) == [0, 1, 0, 1])

        // An area with saved columns folds its arrangement instead.
        let saved = ["hall": Slot(column: 0, position: 0), "living": Slot(column: 1, position: 0),
                     "office": Slot(column: 2, position: 0), "kitchen": Slot(column: 2, position: 1)]
        #expect(RoomColumns.shownColumns(home, slots: saved, heights: heights, shown: 2, spacing: 12)
                == [["hall", "office", "kitchen"], ["living"]])
    }

    /// Rooms move only where the three columns show: iPad landscape, not
    /// portrait or iPhone.
    @Test func roomsMoveOnlyWithThreeColumns() {
        #expect(RoomColumns.canMoveRooms(shown: 3))
        #expect(RoomColumns.canMoveRooms(shown: 4))
        #expect(!RoomColumns.canMoveRooms(shown: 2))
        #expect(!RoomColumns.canMoveRooms(shown: 1))
    }

    /// Review minor 4: a card not measured yet never counts as height 0. Where a room's column
    /// depends on it, the session doesn't move anything rather than shuffle untouched rooms; once
    /// every card is measured it places them as the layout does.
    @Test func unmeasuredCardsNeverPlaceRooms() {
        let rooms = ["a", "b", "c", "d"]
        let measured: [String: CGFloat] = ["a": 300, "b": 300, "c": 100, "d": 100]
        // The layout, with every height: two tall rooms, and the short ones stacked in the third.
        let layout = RoomColumns.place(rooms.map { _ in .room(nil) }, heights: rooms.map { measured[$0] ?? 0 },
                                       shown: 3, spacing: 12)
        #expect(layout.placements.map(\.column) == [0, 1, 2, 2])

        // a and b not measured yet: d's column depends on them, so there's no arrangement to move in.
        let partial: [String: CGFloat] = ["c": 100, "d": 100]
        #expect(RoomColumns.measuredArrangement(rooms, slots: [:], heights: partial, spacing: 12) == nil)
        var session = RoomArrangeSession(homeOrders: ["up": rooms], homeAreaOrder: ["up"],
                                         slots: [:], areaOrder: ["up"], spacing: 12)
        session.move("c", toColumn: 0, in: "up", heights: partial)
        #expect(session.slots.isEmpty)

        // Measured: the first move keeps the layout's placement for every room it doesn't move.
        #expect(RoomColumns.measuredArrangement(rooms, slots: [:], heights: measured, spacing: 12)
                == [["a"], ["b"], ["c", "d"]])
        session.move("c", toColumn: 0, in: "up", heights: measured)
        #expect(session.columns(in: "up", rooms: rooms, heights: measured) == [["a", "c"], ["b"], ["d"]])

        // One room per column needs no heights at all.
        #expect(RoomColumns.measuredArrangement(["a", "b", "c"], slots: [:], heights: [:], spacing: 12)
                == [["a"], ["b"], ["c"]])
    }

    /// Review minor 8: the first move in an area never arranged gives its rooms the columns item
    /// 10's rule gives at three columns, whatever the width, using the heights known.
    @Test func aFirstMoveAtAnyWidthKeepsTheThreeColumnPlacement() {
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b", "c", "d"]], homeAreaOrder: ["up"],
                                         slots: [:], areaOrder: ["up"], spacing: 12)
        let heights: [String: CGFloat] = ["a": 300, "b": 300, "c": 100, "d": 100]
        session.move("b", onto: "a", in: "up", heights: heights)
        #expect(session.columns(in: "up", rooms: ["a", "b", "c", "d"], heights: heights) == [["b", "a"], [], ["c", "d"]])
    }

    // MARK: F5 Move Earlier, Later, to Column

    @Test func moveEarlierAndLaterCrossToTheNeighbouringColumn() {
        let columns = [["a", "b"], ["c"], []]
        #expect(RoomColumns.movingEarlier("b", in: columns) == [["b", "a"], ["c"], []])
        #expect(RoomColumns.movingLater("a", in: columns) == [["b", "a"], ["c"], []])
        // From the bottom of a column to the top of the next, and back to the bottom of the last.
        #expect(RoomColumns.movingLater("b", in: columns) == [["a"], ["b", "c"], []])
        #expect(RoomColumns.movingEarlier("c", in: columns) == [["a", "b", "c"], [], []])
        #expect(RoomColumns.movingLater("c", in: columns) == [["a", "b"], [], ["c"]])
        // Stops at the ends.
        #expect(!RoomColumns.canMoveEarlier("a", in: columns) && RoomColumns.canMoveLater("a", in: columns))
        #expect(!RoomColumns.canMoveLater("c", in: [["a"], [], ["c"]]))
        #expect(RoomColumns.movingEarlier("x", in: columns) == columns)
    }

    @Test func sessionMovesEarlierLaterAndToColumn() {
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b", "c"]], homeAreaOrder: ["up"],
                                         slots: [:], areaOrder: ["up"], spacing: 12)
        session.moveLater("a", in: "up", heights: [:])
        #expect(session.columns(in: "up", rooms: ["a", "b", "c"], heights: [:]) == [[], ["a", "b"], ["c"]])
        session.moveEarlier("c", in: "up", heights: [:])
        #expect(session.columns(in: "up", rooms: ["a", "b", "c"], heights: [:]) == [[], ["a", "b", "c"], []])
        session.move("b", toColumn: 0, in: "up", heights: [:])
        #expect(session.columns(in: "up", rooms: ["a", "b", "c"], heights: [:]) == [["b"], ["a", "c"], []])
    }

    // MARK: Item 10's review fixes

    /// Review fix 1: a room HomeKit adds while editing is placed like a room never placed and
    /// moves like the rest; a removed room drops out.
    @Test func roomsAddedWhileEditingCanBeMoved() {
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b"]], homeAreaOrder: ["up"],
                                         slots: ["up": ["a": Slot(column: 0, position: 0), "b": Slot(column: 0, position: 1)]],
                                         areaOrder: ["up"], spacing: 12)
        session.update(home: ["up": ["a", "new", "b"], "down": ["c"]], areas: ["down", "up"])
        #expect(session.areaOrder == ["up", "down"])
        let rooms = session.reading(in: "up", home: ["a", "new", "b"])
        #expect(rooms == ["a", "b", "new"])
        #expect(session.columns(in: "up", rooms: rooms, heights: [:]) == [["a", "b"], ["new"], []])
        session.move("new", onto: "a", in: "up", heights: [:])
        #expect(session.columns(in: "up", rooms: rooms, heights: [:]) == [["new", "a", "b"], [], []])

        session.update(home: ["up": ["new", "b"]], areas: ["up"])
        #expect(session.slots == ["up": ["new": Slot(column: 0, position: 0), "b": Slot(column: 0, position: 2)]])
        #expect(session.areaOrder == ["up"])
        // An added room alone isn't a change to save.
        var untouched = RoomArrangeSession(homeOrders: ["up": ["a", "b"]], homeAreaOrder: ["up"],
                                           slots: ["up": ["b": Slot(column: 0, position: 0)]], areaOrder: ["up"], spacing: 12)
        untouched.update(home: ["up": ["a", "b", "new"]], areas: ["up"])
        #expect(untouched.changes.isEmpty)
        #expect(untouched.areaChange == nil)
    }

    /// Review fix 2: Reset, Done and the Reset button's state go by Home's order now.
    @Test func resetFollowsHomesCurrentOrder() {
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b"]], homeAreaOrder: ["up"],
                                         slots: ["up": ["b": Slot(column: 1, position: 0)]], areaOrder: ["up"], spacing: 12)
        session.update(home: ["up": ["a", "b", "new"], "down": ["c"]], areas: ["down", "up"])
        #expect(!session.isInHomeOrder)
        session.resetToHomeOrder()
        #expect(session.isInHomeOrder)
        #expect(session.areaOrder == ["down", "up"])
        #expect(session.changes == ["up": .followHome, "down": .followHome])
        #expect(session.areaChange == .followHome)
    }

    // MARK: F4 Sort Areas, Reset

    @Test func sortAreasMovesAreasAndResetPutsHomesOrderBack() {
        var session = RoomArrangeSession(homeOrders: ["a": ["1"], "b": ["2"], "": ["3"]], homeAreaOrder: ["a", "b", ""],
                                         slots: [:], areaOrder: ["a", "b", ""], spacing: 12)
        #expect(session.isInHomeOrder)
        session.moveAreas(fromOffsets: [2], toOffset: 0)
        #expect(session.areaOrder == ["", "a", "b"])
        #expect(session.areaChange == .save(["", "a", "b"]))
        session.moveArea("b", by: -1)
        #expect(session.areaOrder == ["", "b", "a"])
        session.moveArea("", by: -1)
        #expect(session.areaOrder == ["", "b", "a"])
        #expect(!session.isInHomeOrder)
        session.move("1", toColumn: 2, in: "a", heights: [:])
        session.resetToHomeOrder()
        #expect(session.isInHomeOrder)
        #expect(session.areaOrder == ["a", "b", ""])
        #expect(session.slots.isEmpty)
    }

    @Test func savedAreaOrderComesFirstThenHomesOrder() {
        #expect(RoomOrder.ordered(["a", "b", "c", "new"], positions: ["c": 0, "a": 1, "gone": 2]) == ["c", "a", "b", "new"])
        #expect(RoomOrder.ordered(["a", "b"], following: ["b", "x"]) == ["b", "a"])
        // A session that starts sorted and isn't touched has nothing to save for the areas.
        let session = RoomArrangeSession(homeOrders: ["a": ["1"], "b": ["2"]], homeAreaOrder: ["a", "b"],
                                         slots: [:], areaOrder: ["b", "a"], spacing: 12)
        #expect(session.areaChange == nil)
    }

    @Test func doneOnlyChangesAreasThatMoved() {
        let start = ["down": ["e": Slot(column: 0, position: 0), "d": Slot(column: 1, position: 0)]]
        var session = RoomArrangeSession(homeOrders: ["up": ["a", "b", "c"], "down": ["d", "e"]], homeAreaOrder: ["down", "up"],
                                         slots: start, areaOrder: ["down", "up"], spacing: 12)
        #expect(session.changes == ["up": .followHome])
        session.move("c", onto: "a", in: "up", heights: [:])
        #expect(session.changes == ["up": .save(["c": Slot(column: 0, position: 0), "a": Slot(column: 0, position: 1),
                                                 "b": Slot(column: 1, position: 0)])])
    }

    // MARK: E5 Save

    @Test func doneSavesColumnsAndAreasAndTheySurviveReopening() throws {
        try withStoreURL { url in
            do {
                let container = HomeData.container(url: url)
                var session = RoomArrangeSession(homeOrders: ["up": ["a", "b", "c"], "down": ["d"]], homeAreaOrder: ["down", "up"],
                                                 slots: [:], areaOrder: ["down", "up"], spacing: 12)
                session.move("c", toColumn: 0, in: "up", heights: [:])
                session.moveAreas(fromOffsets: [1], toOffset: 0)
                RoomOrderStore.save(session, current: ["up": ["a", "b", "c"], "down": ["d"]], positions: [], placements: [],
                                    areas: [], in: container.mainContext)
            }
            let reopened = HomeData.container(url: url)
            let context = reopened.mainContext
            let slots = RoomOrder.slots(positions: [], placements: try context.fetch(FetchDescriptor<RoomPlacement>())
                .map { ($0.areaID, $0.roomID, $0.column, $0.position) })
            #expect(slots == ["up": ["a": Slot(column: 0, position: 0), "c": Slot(column: 0, position: 1),
                                     "b": Slot(column: 1, position: 0)]])
            #expect(RoomColumns.arrange(["a", "b", "c", "new"], slots: slots["up"] ?? [:], spacing: 12)
                    == [["a", "c"], ["b"], ["new"]])
            let areas = try context.fetch(FetchDescriptor<AreaPosition>())
            #expect(Dictionary(uniqueKeysWithValues: areas.map { ($0.areaID, $0.position) }) == ["up": 0, "down": 1])
        }
    }

    @Test func doneReplacesAV5OrderDropsRemovedRoomsAndClearsAreasBackInHomesOrder() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        for (area, room, position) in [("up", "b", 0), ("up", "a", 1), ("up", "removed", 2),
                                       ("down", "d", 0), ("down", "c", 1), ("kept", "k2", 0), ("gone-area", "x", 0)] {
            context.insert(RoomPosition(roomID: room, areaID: area, position: position))
        }
        context.insert(RoomPlacement(roomID: "removed", areaID: "up", column: 2, position: 0))
        context.insert(AreaPosition(areaID: "down", position: 0))
        // An area with no rooms right now (review minor 5): it keeps its place.
        context.insert(AreaPosition(areaID: "empty", position: 3))
        try context.save()
        let positions = try context.fetch(FetchDescriptor<RoomPosition>())
        let placements = try context.fetch(FetchDescriptor<RoomPlacement>())
        let areas = try context.fetch(FetchDescriptor<AreaPosition>())
        let current = ["up": ["a", "b", "new"], "down": ["c", "d"], "kept": ["k1", "k2"]]
        var session = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "kept", "up"],
                                         slots: RoomOrder.slots(positions: positions.map { ($0.areaID, $0.roomID, $0.position) },
                                                                placements: placements.map { ($0.areaID, $0.roomID, $0.column, $0.position) }),
                                         areaOrder: ["down", "kept", "up"], spacing: 12)
        // The v5 order in "up" reads b, a, new: one per column. Move new under b.
        session.move("new", toColumn: 0, in: "up", heights: [:])
        session.moveArea("up", by: -1)

        RoomOrderStore.save(session, current: current, positions: positions, placements: placements, areas: areas, in: context)
        func saved() throws -> [String: [String: Slot]] {
            RoomOrder.slots(
                positions: try context.fetch(FetchDescriptor<RoomPosition>()).map { ($0.areaID, $0.roomID, $0.position) },
                placements: try context.fetch(FetchDescriptor<RoomPlacement>()).map { ($0.areaID, $0.roomID, $0.column, $0.position) })
        }
        // "up" now has columns and no v5 order; untouched areas keep theirs; removed rooms and
        // areas drop out; the sorted areas are stored and the empty area keeps its place.
        #expect(try saved() == [
            "up": ["b": Slot(column: 0, position: 0), "new": Slot(column: 0, position: 1), "a": Slot(column: 1, position: 0)],
            "down": ["d": Slot(column: nil, position: 0), "c": Slot(column: nil, position: 1)],
            "kept": ["k2": Slot(column: nil, position: 0)]])
        let sorted = try context.fetch(FetchDescriptor<AreaPosition>())
        #expect(Dictionary(uniqueKeysWithValues: sorted.map { ($0.areaID, $0.position) })
                == ["down": 0, "up": 1, "kept": 2, "empty": 3])

        // Reset, then Done: everything follows Home again.
        let nowPositions = try context.fetch(FetchDescriptor<RoomPosition>())
        let nowPlacements = try context.fetch(FetchDescriptor<RoomPlacement>())
        var reset = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "kept", "up"], slots: try saved(),
                                       areaOrder: ["down", "up", "kept"], spacing: 12)
        reset.resetToHomeOrder()
        RoomOrderStore.save(reset, current: current, positions: nowPositions, placements: nowPlacements,
                            areas: sorted, in: context)
        #expect(try saved().isEmpty)
        #expect(try context.fetch(FetchDescriptor<AreaPosition>()).isEmpty)
    }

    /// Review minor 3: sorting the areas back into Home's order keeps the place of an area with no
    /// rooms right now; only Reset clears it.
    @Test func areasBackInHomesOrderKeepAnEmptyAreasPlaceUnlessReset() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        context.insert(AreaPosition(areaID: "up", position: 0))
        context.insert(AreaPosition(areaID: "down", position: 1))
        context.insert(AreaPosition(areaID: "empty", position: 2))
        try context.save()
        func stored() throws -> [String: Int] {
            Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<AreaPosition>()).map { ($0.areaID, $0.position) })
        }
        let current = ["up": ["a"], "down": ["b"]]

        // Sorted back by hand: the shown areas take Home's order and "empty" keeps its place.
        var sorted = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "up"], slots: [:],
                                        areaOrder: ["up", "down"], spacing: 12)
        sorted.moveArea("down", by: -1)
        #expect(sorted.areaChange == .followHome)
        RoomOrderStore.save(sorted, current: current, positions: [], placements: [],
                            areas: try context.fetch(FetchDescriptor<AreaPosition>()), in: context)
        #expect(try stored() == ["down": 0, "up": 1, "empty": 2])

        // With no empty area saved, back in Home's order clears the order as before.
        var plain = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "up"], slots: [:],
                                       areaOrder: ["up", "down"], spacing: 12)
        plain.moveArea("down", by: -1)
        let plainContainer = HomeData.container(inMemory: true)
        let plainContext = plainContainer.mainContext
        plainContext.insert(AreaPosition(areaID: "up", position: 0))
        plainContext.insert(AreaPosition(areaID: "down", position: 1))
        try plainContext.save()
        RoomOrderStore.save(plain, current: current, positions: [], placements: [],
                            areas: try plainContext.fetch(FetchDescriptor<AreaPosition>()), in: plainContext)
        #expect(try plainContext.fetchCount(FetchDescriptor<AreaPosition>()) == 0)

        // Reset, then Done: every area follows Home, the empty one too, even when the shown areas
        // were already in Home's order.
        var reset = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "up"],
                                       slots: ["up": ["a": Slot(column: 2, position: 0)]], areaOrder: ["down", "up"], spacing: 12)
        reset.resetToHomeOrder()
        #expect(reset.areaChange == nil)
        RoomOrderStore.save(reset, current: current, positions: [], placements: [],
                            areas: try context.fetch(FetchDescriptor<AreaPosition>()), in: context)
        #expect(try stored().isEmpty)
    }

    @Test func doneWithoutMovesKeepsWhatsSaved() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        context.insert(RoomPosition(roomID: "b", areaID: "up", position: 0))
        context.insert(RoomPosition(roomID: "a", areaID: "up", position: 1))
        context.insert(RoomPlacement(roomID: "c", areaID: "down", column: 2, position: 0))
        context.insert(AreaPosition(areaID: "up", position: 0))
        context.insert(AreaPosition(areaID: "down", position: 1))
        try context.save()
        let positions = try context.fetch(FetchDescriptor<RoomPosition>())
        let placements = try context.fetch(FetchDescriptor<RoomPlacement>())
        let areas = try context.fetch(FetchDescriptor<AreaPosition>())
        let current = ["up": ["a", "b"], "down": ["c"]]
        let session = RoomArrangeSession(homeOrders: current, homeAreaOrder: ["down", "up"],
                                         slots: RoomOrder.slots(positions: positions.map { ($0.areaID, $0.roomID, $0.position) },
                                                                placements: placements.map { ($0.areaID, $0.roomID, $0.column, $0.position) }),
                                         areaOrder: ["up", "down"], spacing: 12)
        RoomOrderStore.save(session, current: current, positions: positions, placements: placements, areas: areas, in: context)
        #expect(try context.fetchCount(FetchDescriptor<RoomPosition>()) == 2)
        #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).map(\.column) == [2])
        #expect(try context.fetchCount(FetchDescriptor<AreaPosition>()) == 2)
    }

    private func withStoreURL(_ body: (URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: "room-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "home.store"))
    }
}
