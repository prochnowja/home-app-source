import SwiftUI

/// The line at the top of a room's Automations while its bedtime isn't known (F3c, N5): what's missing,
/// a tap to its scene's page, and an × that keeps it away. With enough recorded runs it offers when the
/// scene is usually run (N6).
struct BedtimeNoticeLine: View {
    let notice: BedtimeNotice
    let usual: BedroomNight?
    let open: () -> Void
    let use: (BedroomNight) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        Image(systemName: "bed.double.fill")
                            .foregroundStyle(Theme.accent)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(notice.text)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the scene")
                DontShowAgainButton(action: dismiss)
            }
            if let usual { UsualBedtimeRow(usual: usual) { use(usual) }.padding(.leading, 34) }
        }
        .font(.subheadline)
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupCard()
    }
}

/// "Usually around 9:40 PM." and Use It, which saves it as the time set by hand (F3c, N6).
struct UsualBedtimeRow: View {
    let usual: BedroomNight
    let use: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 0) { content }
        }
    }

    @ViewBuilder private var content: some View {
        Text(usual.text)
            .foregroundStyle(.secondary)
        Button("Use It", action: use)
            .fontWeight(.semibold)
            .foregroundStyle(Theme.accent)
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .accessibilityHint("Saves it as the bedtime")
    }
}

/// The same line where the room's occupancy sensor never detects anyone, so nothing it starts is offered (F46).
struct SilentSensorLine: View {
    let text: String
    let dismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                // The words need the width more at the largest sizes.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "sensor.fill")
                        .foregroundStyle(Theme.accent)
                        .frame(minWidth: 24)
                        .accessibilityHidden(true)
                }
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
            }
            .frame(minHeight: 44)
            DontShowAgainButton(action: dismiss)
        }
        .font(.subheadline)
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupCard()
    }
}

private struct DontShowAgainButton: View {
    let action: () -> Void

    var body: some View {
        Button("Don’t Show Again", systemImage: "xmark", action: action)
            .labelStyle(.iconOnly)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}
