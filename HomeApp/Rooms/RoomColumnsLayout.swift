import SwiftUI

/// Room cards in columns that stack on their own, placed by `RoomColumns`:
/// an arranged area's three columns (10b), folded onto narrower screens, or item 10's rule at the
/// columns shown for an area never arranged. While arranging, each shown column ends in its drop
/// zone. Each subview says what it is with `.roomColumnsItem(_:)`.
struct RoomColumnsLayout: Layout {
    /// The columns the width fits; the arrangement shows in at most three.
    let columns: Int
    let spacing: CGFloat

    struct ItemKey: LayoutValueKey {
        static let defaultValue = RoomColumns.Item.room(nil)
    }

    private var shown: Int { min(max(1, columns), RoomColumns.count) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let heights = place(subviews, width: width).heights
        return CGSize(width: width, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = columnWidth(bounds.width)
        for (subview, placement) in zip(subviews, place(subviews, width: bounds.width).placements) {
            let x = bounds.minX + CGFloat(placement.column) * (width + spacing)
            subview.place(at: CGPoint(x: x, y: bounds.minY + placement.y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: nil))
        }
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        let count = CGFloat(shown)
        return max(0, (width - (count - 1) * spacing) / count)
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (placements: [RoomColumns.Placement], heights: [CGFloat]) {
        let column = ProposedViewSize(width: columnWidth(width), height: nil)
        return RoomColumns.place(subviews.map { $0[ItemKey.self] },
                                 heights: subviews.map { $0.sizeThatFits(column).height },
                                 shown: shown, spacing: spacing)
    }
}

extension View {
    /// What this subview of `RoomColumnsLayout` is: a room card with its saved slot, or a drop zone.
    func roomColumnsItem(_ item: RoomColumns.Item) -> some View {
        layoutValue(key: RoomColumnsLayout.ItemKey.self, value: item)
    }
}
