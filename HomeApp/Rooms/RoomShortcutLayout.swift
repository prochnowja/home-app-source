import SwiftUI

nonisolated struct RoomShortcutSizing {
    static let cardInset: CGFloat = 12
    static let cardSpacing: CGFloat = 12
    static let preferredGap: CGFloat = 8
    static let minimumGap: CGFloat = 4
    private static let maximumPerRow = 6
    private static let compactCardWidth: CGFloat = 290

    let diameter: CGFloat

    func roomColumns(in width: CGFloat, accessibilitySize: Bool) -> Int {
        if accessibilitySize { return 1 }
        let wideCardWidth = rowWidth(Self.maximumPerRow, gap: Self.minimumGap) + 2 * Self.cardInset
        let available = width + Self.cardSpacing
        let wide = Int(available / (wideCardWidth + Self.cardSpacing))
        let compact = max(1, Int(available / (Self.compactCardWidth + Self.cardSpacing)))
        // Preserve two columns once the compact cards can fit them. Shortcuts wrap until six fit.
        return max(min(2, compact), min(wide, compact))
    }

    func rows(for count: Int, in width: CGFloat) -> (counts: [Int], gap: CGFloat) {
        guard count > 0 else { return ([], Self.preferredGap) }
        let fit = (width + Self.minimumGap) / (diameter + Self.minimumGap)
        let capacity = Int(max(1, min(CGFloat(Self.maximumPerRow), fit)))
        let gap = capacity > 1
            ? min(Self.preferredGap, (width - CGFloat(capacity) * diameter) / CGFloat(capacity - 1))
            : Self.preferredGap
        let rowCount = (count - 1) / capacity + 1
        let shortRow = count / rowCount
        let longRows = count % rowCount
        return ((0..<rowCount).map { $0 < longRows ? shortRow + 1 : shortRow }, max(Self.minimumGap, gap))
    }

    func rowWidth(_ count: Int, gap: CGFloat) -> CGFloat {
        CGFloat(count) * diameter + CGFloat(max(0, count - 1)) * gap
    }

    func idealWidth(for count: Int) -> CGFloat {
        rowWidth(min(count, Self.maximumPerRow), gap: Self.preferredGap)
    }
}

/// Wraps the room shortcuts and places the camera at the bottom right.
struct RoomShortcutLayout: Layout {
    /// The camera shortcut: the last round control, placed at the right end of the last row.
    struct Trailing: LayoutValueKey {
        static let defaultValue = false
    }

    private struct Arrangement {
        let size: CGSize
        let rows: [Int]
        let gap: CGFloat
    }

    let sizing: RoomShortcutSizing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposedWidth: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(proposedWidth: bounds.width, subviews: subviews)
        let diameter = sizing.diameter
        let circle = ProposedViewSize(width: diameter, height: diameter)
        var index = subviews.startIndex
        let hasTrailing = subviews.last?[Trailing.self] == true
        for (row, count) in layout.rows.enumerated() {
            for column in 0..<count {
                let y = bounds.minY + CGFloat(row) * (diameter + RoomShortcutSizing.preferredGap)
                let isTrailing = hasTrailing && row == layout.rows.count - 1 && column == count - 1
                let x = isTrailing ? bounds.maxX - diameter : bounds.minX + CGFloat(column) * (diameter + layout.gap)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: circle)
                index += 1
            }
        }
    }

    private func arrange(proposedWidth: CGFloat?, subviews: Subviews) -> Arrangement {
        let idealWidth = sizing.idealWidth(for: subviews.count)
        let width = max(sizing.diameter, proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
        let rows = sizing.rows(for: subviews.count, in: width)
        let height = CGFloat(rows.counts.count) * sizing.diameter
            + CGFloat(max(0, rows.counts.count - 1)) * RoomShortcutSizing.preferredGap
        return Arrangement(size: CGSize(width: width, height: height), rows: rows.counts, gap: rows.gap)
    }
}

/// The squircle every room-card shortcut sits in: a continuous rounded square.
struct RoomShortcutShape: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: min(rect.width, rect.height) * 0.28, style: .continuous).path(in: rect)
    }
}
