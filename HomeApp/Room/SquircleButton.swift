import SwiftUI

/// The builder's action buttons (12b): an SF Symbol in the room card's squircle,
/// on its color's tint, or filled with the accent for the main action. Each has a spoken label.
struct SquircleButton: View {
    enum Look {
        /// The symbol in `color` on `tint`.
        case tinted(color: Color, tint: Color)
        /// A white symbol on the accent: the main action.
        case filled
    }

    let label: LocalizedStringKey
    let systemImage: String
    var look: Look = .tinted(color: Theme.accent, tint: Theme.selection)
    /// The label beside the symbol, for the save buttons: the same height and
    /// corners, just wider.
    var showsTitle = false
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var side = 44.0

    var body: some View {
        Button(action: action) {
            if showsTitle {
                Label(label, systemImage: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minHeight: min(side, 56))
                    .contentShape(RoomShortcutShape())
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: min(side, 56) * 0.42, weight: .semibold))
                    .frame(width: min(side, 56), height: min(side, 56))
                    .contentShape(RoomShortcutShape())
            }
        }
        .buttonStyle(SquircleStyle(look: look))
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }
}

private struct SquircleStyle: ButtonStyle {
    let look: SquircleButton.Look

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let (color, tint): (Color, Color) = switch look {
        case .tinted(let color, let tint): (color, tint)
        case .filled: (.white, Theme.accent)
        }
        configuration.label
            .foregroundStyle(isEnabled ? color : Color.secondary)
            .background(isEnabled ? tint : Theme.off, in: RoomShortcutShape())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The squircle look without a button, for a menu's label (+ Add on Only If and Do).
struct SquircleLabel: View {
    let systemImage: String

    /// 28 pt, so it sits in a section's title row without making it taller than one without
    /// it; the row's padding keeps the tap target near 44 pt.
    @ScaledMetric(relativeTo: .footnote) private var side = 28.0
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: min(side, 56) * 0.42, weight: .semibold))
            .foregroundStyle(isEnabled ? Theme.accent : Color.secondary)
            .frame(width: min(side, 56), height: min(side, 56))
            .background(isEnabled ? Theme.selection : Theme.off, in: RoomShortcutShape())
            .padding(8)
            .contentShape(.rect)
            .padding(-8)
    }
}
