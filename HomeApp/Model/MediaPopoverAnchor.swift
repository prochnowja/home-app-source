import CoreGraphics

/// Where the media popover points on iPhone (21d). A popover only gets the room above or below its
/// anchor, which beside an icon mid-screen is too short for the player.
nonisolated enum MediaPopoverAnchor {
    /// The icon itself when the popover fits beside it. Otherwise a line past it, moved only as far
    /// as `height` needs, so the popover covers the icon and stays whole. Both rects in one space;
    /// `screen` is its safe area.
    static func rect(for icon: CGRect, in screen: CGRect, height: CGFloat) -> CGRect {
        let above = icon.minY - screen.minY, below = screen.maxY - icon.maxY
        guard max(above, below) < height else { return icon }
        let y = above >= below ? min(screen.minY + height, screen.maxY) : max(screen.maxY - height, screen.minY)
        return CGRect(x: icon.minX, y: y, width: icon.width, height: 1)
    }
}
