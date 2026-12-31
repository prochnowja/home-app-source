import SwiftUI

/// Something wrong with an accessory (25, 24): its icon's kind, and its popover's own words.
nonisolated struct AccessoryWarning: Equatable, Identifiable, Sendable {
    enum Kind: String, Sendable {
        case lowBattery, noResponse, obstructed, jammed, needsAttention, failed
        /// Something to know before a suggestion is made (P4, T3a).
        case checkFirst
    }

    let kind: Kind
    let title: String
    var detail: String?
    /// When there can be several things to say, each on its own; VoiceOver reads them with the icon.
    var reasons: [String] = []

    var id: Kind { kind }

    /// `level` is 0–100, said where the accessory reports it.
    static func lowBattery(level: Int?) -> AccessoryWarning {
        AccessoryWarning(kind: .lowBattery, title: String(localized: "Battery Low"),
                         detail: level.map { String(localized: "\($0)% left") })
    }

    static let noResponse = AccessoryWarning(kind: .noResponse, title: String(localized: "No Response"),
                                             detail: String(localized: "It may be out of range or out of power."))
    static let obstructed = AccessoryWarning(kind: .obstructed, title: String(localized: "Obstructed"),
                                             detail: String(localized: "Something is in the way, so it can only open."))
    static let jammed = AccessoryWarning(kind: .jammed, title: String(localized: "Lock Jammed"),
                                         detail: String(localized: "Check that the door is fully shut, then slide either way."))

    static func checkFirst(_ reasons: [String]) -> AccessoryWarning {
        AccessoryWarning(kind: .checkFirst, title: String(localized: "Check First"), reasons: reasons)
    }

    /// A write that didn't work ("Couldn't Open").
    static func failed(_ title: String, detail: String) -> AccessoryWarning {
        AccessoryWarning(kind: .failed, title: title, detail: detail)
    }
}

/// The warning icons in a popover's top right corner (25, 24): an amber battery while the accessory reports a low battery, a red-orange triangle
/// for anything else that's wrong, and nothing otherwise. A tap opens a small popover from the
/// icon saying what it means.
struct AccessoryWarnings: View {
    /// What shows, left to right.
    let warnings: [AccessoryWarning]
    /// Opens this warning's popover by itself, for screenshots and tests.
    var opens: AccessoryWarning.Kind?
    /// In a popover's corner; a card's header (P4) lines up the tap areas instead.
    var isInCorner = true

    var body: some View {
        if !warnings.isEmpty {
            HStack(spacing: 0) {
                ForEach(warnings) { warning in
                    AccessoryWarningIcon(warning: warning, opens: opens == warning.kind)
                }
            }
            // The squircles, not their larger tap areas, line up with the popover's padding.
            .padding([.top, .trailing], isInCorner ? -6 : 0)
        }
    }
}

private struct AccessoryWarningIcon: View {
    let warning: AccessoryWarning
    let opens: Bool

    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    @State private var showing = false

    var body: some View {
        let battery = warning.kind == .lowBattery
        let side = 32 * min(scale, 1.4)
        Button { showing = true } label: {
            Image(systemName: battery ? "battery.25percent" : "exclamationmark.triangle.fill")
                .font(.system(size: side * 0.47, weight: .semibold))
                .foregroundStyle(battery ? Theme.warning : Theme.over)
                .frame(width: side, height: side)
                .background(battery ? Theme.warningBackground : Theme.overBackground, in: RoomShortcutShape())
                .frame(width: side + 12, height: side + 12)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(warning.title))
        .accessibilityValue(Text(verbatim: warning.reasons.joined(separator: " ")))
        .accessibilityHint("Shows what it means")
        .task {
            guard opens else { return }
            // Once the popover it sits in is up.
            try? await Task.sleep(for: .milliseconds(600))
            showing = true
        }
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(warning.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    if let detail = warning.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(warning.reasons, id: \.self) { reason in
                        Text(reason)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, reason == warning.reasons.first ? 0 : 6)
                    }
                    if warning.kind == .noResponse {
                        Button("Show in Home") { openURL(HomeLinks.homeApp) }
                            .padding(.top, 6)
                    }
                }
                .font(.subheadline)
            }
            .popoverContent(width: 232, padding: 16)
        }
    }
}
