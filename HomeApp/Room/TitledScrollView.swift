import SwiftUI

/// A scroll view under a large title, for a room's two columns.
///
/// Content that fits only once the title has collapsed, or only just fits under the full one, can
/// freeze the app when it's scrolled as the room slides in: the navigation bar collapses the title,
/// the content fits, the offset goes back, the title opens, and so on without end in one layout pass
/// (iPadOS 27.3; seen as a watchdog stop, 0x8BADF00D). So content of about that height gets a little
/// empty space at its end, enough to scroll the title away. Any other height is left as it is.
struct TitledScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    @State private var space: TitleSpace?
    /// More than the title's own height (52 points at the default size), which grows with the text.
    @ScaledMetric(relativeTo: .largeTitle) private var margin = 60.0

    var body: some View {
        ScrollView {
            ClearOfTitleLayout(visible: space?.visible, margin: margin) { content }
        }
        .onScrollGeometryChange(for: TitleSpace.self) { geometry in
            TitleSpace(size: geometry.containerSize, top: geometry.contentInsets.top, bottom: geometry.contentInsets.bottom)
        } action: { _, new in
            let next = new.keepingTitle(of: space)
            if next != space { space = next }
        }
    }
}

/// The room a scroll view has under the full title, whether or not the title has collapsed since.
nonisolated struct TitleSpace: Equatable {
    var size: CGSize
    var top: CGFloat
    var bottom: CGFloat

    var visible: CGFloat { size.height - top - bottom }

    /// The title only ever takes space away from the top, so the most it has taken is the full one,
    /// until the screen changes size.
    func keepingTitle(of old: TitleSpace?) -> TitleSpace {
        guard let old, old.size == size else { return self }
        return TitleSpace(size: size, top: max(top, old.top), bottom: bottom)
    }

    /// The height to give content that's `height` tall by itself.
    static func height(_ height: CGFloat, visible: CGFloat?, margin: CGFloat) -> CGFloat {
        guard let visible, visible > margin, height > visible - margin, height < visible + margin else { return height }
        return visible + margin
    }
}

/// Its content at its own height, or a little more where that would be about the space there is.
private struct ClearOfTitleLayout: Layout {
    let visible: CGFloat?
    let margin: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = natural(proposal.width, subviews)
        return CGSize(width: proposal.width ?? size.width, height: TitleSpace.height(size.height, visible: visible, margin: margin))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }

    private func natural(_ width: CGFloat?, _ subviews: Subviews) -> CGSize {
        subviews.reduce(.zero) { size, subview in
            let own = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: max(size.width, own.width), height: max(size.height, own.height))
        }
    }
}
