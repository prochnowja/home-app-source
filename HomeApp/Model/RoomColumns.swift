import CoreGraphics

/// Where room cards go in an area (10 - Arrange Rooms, 10b - Columns and Areas). Pure and keyed by
/// index, so the layout (with its measured heights) and the editing session (with the heights it
/// last saw, leaving out cards not measured yet) place rooms with the same rules.
///
/// An area that has been arranged has one arrangement, made for three columns (F3): each placed
/// room keeps its column and its place in that column, and a room never placed fills the first
/// empty column, else stacks under the shortest (F1). On narrower screens the three columns fold
/// for display only: rooms move only where the three columns show.
///
/// An area with no saved columns (never arranged, or with only an order saved before columns, in
/// v5) isn't folded: it's placed with item 10's rule (E1) at the columns shown, one row first,
/// then the shortest column, in the v5 order and then Home's order. So it looks as it did before
/// 10b at every width.
nonisolated enum RoomColumns {
    /// The arrangement's columns.
    static let count = 3

    /// A room's saved place: its column and its place in that column; or, for an order saved before
    /// columns (v5), no column and its place in the area's order.
    struct Slot: Hashable, Sendable {
        var column: Int?
        var position: Int
    }

    /// What the columns layout stacks: a room card, or a column's drop zone while arranging.
    /// Rooms move only where the three columns show, so zones show only there.
    enum Item: Equatable, Sendable {
        case room(Slot?)
        /// The drop zone at the bottom of this column.
        case zone(Int)
    }

    /// Rooms can be moved: the three columns show.
    static func canMoveRooms(shown: Int) -> Bool { shownCount(shown) == count }

    struct Placement: Equatable {
        let column: Int
        let y: CGFloat
    }

    // MARK: F1 Column placement

    /// Each column's rooms, as indices into `slots`, top to bottom, in `columnCount` columns
    /// (three for the arrangement). Placed rooms go in their column by place (then by index);
    /// rooms never placed (a v5 order first, by its place, then the rest by index) each fill the
    /// first empty column, else the shortest (the leftmost on a tie), which with no placed rooms
    /// is item 10's rule. A column emptied by hand stays empty unless a room never placed comes
    /// along.
    static func columns(slots: [Slot?], heights: [CGFloat], spacing: CGFloat,
                        columnCount: Int = count) -> [[Int]] {
        columns(slots: slots, measured: heights.map(Optional.some), spacing: spacing, columnCount: columnCount)
    }

    /// `columns`, where a card not measured yet (nil) counts toward no column's height rather
    /// than as an empty card. Use for display only: a move needs `measuredColumns`.
    static func columns(slots: [Slot?], measured heights: [CGFloat?], spacing: CGFloat,
                        columnCount: Int = count) -> [[Int]] {
        placing(slots: slots, measured: heights, spacing: spacing, columnCount: columnCount).columns
    }

    /// `columns`, or nil when where a room goes depends on a card not measured yet: a room never
    /// placed that stacks under the shortest column while some card above it has no height. The
    /// layout always knows every height, so a move made from a guess could shuffle rooms the
    /// person didn't touch (10b review, minor 4).
    static func measuredColumns(slots: [Slot?], measured heights: [CGFloat?], spacing: CGFloat,
                                columnCount: Int = count) -> [[Int]]? {
        let placed = placing(slots: slots, measured: heights, spacing: spacing, columnCount: columnCount)
        return placed.dependsOnUnmeasured ? nil : placed.columns
    }

    private static func placing(slots: [Slot?], measured heights: [CGFloat?], spacing: CGFloat,
                                columnCount: Int) -> (columns: [[Int]], dependsOnUnmeasured: Bool) {
        let columnCount = max(1, columnCount)
        var columns = Array(repeating: [Int](), count: columnCount)
        var tops = Array(repeating: CGFloat(0), count: columnCount)
        var unmeasured = false
        var dependsOnUnmeasured = false
        func add(_ index: Int, to column: Int) {
            columns[column].append(index)
            if index < heights.count, let height = heights[index] {
                tops[column] += height + spacing
            } else {
                unmeasured = true
            }
        }

        let placed = slots.indices.compactMap { index in
            slots[index].flatMap { slot in slot.column.map { (index, min(max($0, 0), columnCount - 1), slot.position) } }
        }
        for (index, column, _) in placed.sorted(by: { ($0.1, $0.2, $0.0) < ($1.1, $1.2, $1.0) }) {
            add(index, to: column)
        }
        let earlier = slots.indices.filter { slots[$0] != nil && slots[$0]?.column == nil }
            .sorted { (slots[$0]?.position ?? 0, $0) < (slots[$1]?.position ?? 0, $1) }
        let never = slots.indices.filter { slots[$0] == nil }
        for index in earlier + never {
            if let empty = columns.firstIndex(where: \.isEmpty) {
                add(index, to: empty)
            } else {
                if unmeasured { dependsOnUnmeasured = true }
                add(index, to: tops.indices.min { tops[$0] < tops[$1] } ?? 0)
            }
        }
        return (columns, dependsOnUnmeasured)
    }

    /// An area's three-column arrangement by room ID: `rooms` in page order, with their saved
    /// slots and the cards' heights as the layout measured them (a room missing from `heights`
    /// isn't measured yet and counts toward no column). For an area with no saved columns this
    /// is item 10's rule at three columns, as the layout shows it on a wide screen.
    static func arrange(_ rooms: [String], slots: [String: Slot], heights: [String: CGFloat] = [:],
                        spacing: CGFloat) -> [[String]] {
        columns(slots: rooms.map { slots[$0] }, measured: rooms.map { heights[$0] }, spacing: spacing)
            .map { $0.map { rooms[$0] } }
    }

    /// `arrange`, or nil when it depends on a card not measured yet (`measuredColumns`).
    static func measuredArrangement(_ rooms: [String], slots: [String: Slot], heights: [String: CGFloat],
                                    spacing: CGFloat) -> [[String]]? {
        measuredColumns(slots: rooms.map { slots[$0] }, measured: rooms.map { heights[$0] }, spacing: spacing)
            .map { $0.map { $0.map { rooms[$0] } } }
    }

    /// The slots that keep an arrangement as it is: each room's column and place in it.
    static func slots(_ columns: [[String]]) -> [String: Slot] {
        var result: [String: Slot] = [:]
        for (column, rooms) in columns.enumerated() {
            for (position, room) in rooms.enumerated() where result[room] == nil {
                result[room] = Slot(column: column, position: position)
            }
        }
        return result
    }

    /// `rooms` (Home's order) in the order they read: placed rooms by column and place, then a v5
    /// order, then the rest in Home's order. Before heights are known, close to the page's order.
    static func reading(_ rooms: [String], slots: [String: Slot]) -> [String] {
        let home = Dictionary(rooms.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func key(_ room: String) -> (Int, Int, Int, Int) {
            let index = home[room] ?? 0
            guard let slot = slots[room] else { return (2, 0, 0, index) }
            guard let column = slot.column else { return (1, 0, slot.position, index) }
            return (0, column, slot.position, index)
        }
        return rooms.sorted { key($0) < key($1) }
    }

    // MARK: F3 Narrower screens

    /// The columns shown: at most three.
    static func shownCount(_ columns: Int) -> Int { min(max(1, columns), count) }

    /// Which arrangement columns each shown column stacks, top to bottom. Three shown columns show
    /// the arrangement as it is. With two, the third column's rooms go to the bottom of the
    /// shorter of the first two (the left on a tie). With one, columns read 1, 2, then 3.
    /// `heights` are the arrangement columns' heights.
    static func fold(_ heights: [CGFloat], into shown: Int) -> [[Int]] {
        switch shown {
        case ...1: return [Array(0..<count)]
        case 2:
            let first = heights.indices.contains(0) ? heights[0] : 0
            let second = heights.indices.contains(1) ? heights[1] : 0
            return second < first ? [[0], [1, 2]] : [[0, 2], [1]]
        default: return (0..<count).map { [$0] }
        }
    }

    /// Each column's height, with a gap after each card, from the cards' heights (a card not
    /// measured yet counts for nothing).
    private static func heights(of columns: [[Int]], _ heights: [CGFloat?], spacing: CGFloat) -> [CGFloat] {
        columns.map { column in
            column.reduce(CGFloat(0)) { top, index in
                guard index < heights.count, let height = heights[index] else { return top }
                return top + height + spacing
            }
        }
    }

    /// Each shown column's rooms, as indices into `slots`, top to bottom. An area with saved
    /// columns folds its arrangement; one without is placed with item 10's rule at the columns
    /// shown.
    static func shownColumns(slots: [Slot?], heights: [CGFloat], shown: Int, spacing: CGFloat) -> [[Int]] {
        shownColumns(slots: slots, measured: heights.map(Optional.some), shown: shown, spacing: spacing)
    }

    /// `shownColumns`, where a card not measured yet (nil) counts toward no column's height.
    static func shownColumns(slots: [Slot?], measured heights: [CGFloat?], shown: Int, spacing: CGFloat) -> [[Int]] {
        let shown = shownCount(shown)
        guard shown < count, slots.contains(where: { $0?.column != nil }) else {
            return columns(slots: slots, measured: heights, spacing: spacing, columnCount: shown)
        }
        let arranged = columns(slots: slots, measured: heights, spacing: spacing)
        return fold(Self.heights(of: arranged, heights, spacing: spacing), into: shown).map { $0.flatMap { arranged[$0] } }
    }

    /// `shownColumns` by room ID; a room missing from `heights` isn't measured yet.
    static func shownColumns(_ rooms: [String], slots: [String: Slot], heights: [String: CGFloat] = [:],
                             shown: Int, spacing: CGFloat) -> [[String]] {
        shownColumns(slots: rooms.map { slots[$0] }, measured: rooms.map { heights[$0] }, shown: shown, spacing: spacing)
            .map { $0.map { rooms[$0] } }
    }

    // MARK: Layout

    /// Each item's shown column and top, in the items' order, and each shown column's height.
    /// Rooms go by `shownColumns`; each shown column ends in its drop zone, so a zone is never in
    /// the middle of a column and never next to another. Drop zones don't count toward where rooms
    /// go, so nothing moves when they show.
    static func place(_ items: [Item], heights: [CGFloat], shown: Int,
                      spacing: CGFloat) -> (placements: [Placement], heights: [CGFloat]) {
        let rooms = items.indices.filter { if case .room = items[$0] { true } else { false } }
        let slots = rooms.map { index -> Slot? in if case .room(let slot) = items[index] { slot } else { nil } }
        func height(_ index: Int) -> CGFloat { index < heights.count ? heights[index] : 0 }
        var stacks = shownColumns(slots: slots, heights: rooms.map(height), shown: shown, spacing: spacing)
            .map { $0.map { rooms[$0] } }
        for index in items.indices {
            if case .zone(let column) = items[index] { stacks[min(max(column, 0), stacks.count - 1)].append(index) }
        }

        var placements = Array(repeating: Placement(column: 0, y: 0), count: items.count)
        var tops = Array(repeating: CGFloat(0), count: stacks.count)
        for (column, stacked) in stacks.enumerated() {
            for index in stacked {
                placements[index] = Placement(column: column, y: tops[column])
                tops[column] += height(index) + spacing
            }
        }
        return (placements, tops.map { max(0, $0 - spacing) })
    }

    // MARK: F2 Drop, F5 Move

    /// Where a room is: its column and its place in that column.
    static func find(_ room: String, in columns: [[String]]) -> (column: Int, index: Int)? {
        for (column, rooms) in columns.enumerated() {
            if let index = rooms.firstIndex(of: room) { return (column, index) }
        }
        return nil
    }

    /// Dropped on another room, a room takes that room's spot in its column: within a column the
    /// rooms between shift over (as in item 10); from another column the target and the rooms
    /// under it shift down.
    static func moving(_ room: String, onto target: String, in columns: [[String]]) -> [[String]] {
        guard room != target, let from = find(room, in: columns), let to = find(target, in: columns) else {
            return columns
        }
        var result = columns
        if from.column == to.column {
            result[to.column] = RoomOrder.moving(room, onto: target, in: columns[to.column])
        } else {
            result[from.column].remove(at: from.index)
            result[to.column].insert(room, at: to.index)
        }
        return result
    }

    /// Dropped on a column's drop zone (or Move to Column N), a room goes to the bottom of that
    /// column.
    static func moving(_ room: String, toColumn column: Int, in columns: [[String]]) -> [[String]] {
        guard columns.indices.contains(column), let from = find(room, in: columns) else { return columns }
        var result = columns
        result[from.column].remove(at: from.index)
        result[column].append(room)
        return result
    }

    /// One place earlier in reading order: up its column, or from the top of a column to the
    /// bottom of the one to its left. Unchanged at the top of the first column.
    static func movingEarlier(_ room: String, in columns: [[String]]) -> [[String]] {
        guard let from = find(room, in: columns) else { return columns }
        if from.index > 0 { return moving(room, onto: columns[from.column][from.index - 1], in: columns) }
        return from.column > 0 ? moving(room, toColumn: from.column - 1, in: columns) : columns
    }

    /// One place later in reading order: down its column, or from the bottom of a column to the
    /// top of the one to its right. Unchanged at the bottom of the last column.
    static func movingLater(_ room: String, in columns: [[String]]) -> [[String]] {
        guard let from = find(room, in: columns) else { return columns }
        if from.index < columns[from.column].count - 1 {
            return moving(room, onto: columns[from.column][from.index + 1], in: columns)
        }
        guard from.column < columns.count - 1 else { return columns }
        var result = columns
        result[from.column].remove(at: from.index)
        result[from.column + 1].insert(room, at: 0)
        return result
    }

    static func canMoveEarlier(_ room: String, in columns: [[String]]) -> Bool {
        movingEarlier(room, in: columns) != columns
    }

    static func canMoveLater(_ room: String, in columns: [[String]]) -> Bool {
        movingLater(room, in: columns) != columns
    }
}
