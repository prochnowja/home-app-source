import SwiftUI

/// A card's header, as Budget's group header: a colored icon square and the title in title 3
/// semibold, with an optional summary on the right.
struct CardHeader: View {
    let title: String
    let systemImage: String
    let color: Color
    let tint: Color
    let active: Bool
    var summary: String?

    var body: some View {
        HStack(spacing: 10) {
            IconSquare(systemImage: systemImage, color: color, tint: tint, active: active, size: 32)
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let summary {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An icon on a rounded square: the group's color on its tint when on, gray when off.
struct IconSquare: View {
    let systemImage: String
    let color: Color
    let tint: Color
    let active: Bool
    var size: CGFloat = 28
    /// A fan's spin rate (18); nil for anything else.
    var spin: Double? = nil
    /// A fan's light (18b): gold on its icon while on; nil without one.
    var lightOn: Bool? = nil
    /// A humidifier (22b): mist rises from its glyph while it's on, in the large header.
    var mist = false
    /// A scene that comes from an automation: the cycle badge at its corner.
    var fromAutomation = false

    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        // A purifier that's on animates its airflow (17d), and a fan spins (18), in the large header.
        DeviceSymbol(name: systemImage, active: active, animates: size >= 44, spin: spin, lightOn: lightOn, mist: mist)
            .font(size >= 44 ? .title2.weight(.semibold) : size > 30 ? .body.weight(.semibold) : .subheadline)
            .foregroundStyle(active ? color : .secondary)
            .frame(width: size * scale, height: size * scale)
            .background(active ? tint : Theme.off, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if fromAutomation { AutomationSceneBadge(size: size * scale, color: color, tint: tint) }
            }
            .accessibilityHidden(true)
    }
}

/// On a scene that comes from an automation: a small squircle with a cycle at its icon's corner,
/// in the scene's own color, set off like the lock's (`LockBadge`).
struct AutomationSceneBadge: View {
    /// The icon's side.
    let size: CGFloat
    let color: Color
    let tint: Color

    var body: some View {
        let side = size * 0.4
        Image(systemName: "arrow.2.squarepath")
            .font(.system(size: side * 0.56, weight: .bold))
            .foregroundStyle(color)
            .frame(width: side, height: side)
            .background(tint, in: RoomShortcutShape())
            // The card's white between the badge and the icon.
            .padding(size * 0.04)
            .background(Theme.surface, in: RoomShortcutShape())
            .offset(x: size * 0.12, y: size * 0.12)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A small capsule chip: a sensor's reading, a warning.
    func chip(_ foreground: Color = Theme.chipText, _ background: Color = Theme.chip) -> some View {
        font(.footnote.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(background, in: Capsule())
    }

    /// A popover's content: padded, a set width so text wraps (narrower where the screen is, as a
    /// 380pt popover on iPhone), and a popover on iPhone too. `fitsHeight: false` lets content
    /// that scrolls (Change Icon) take the height the popover has left instead of its full height.
    func popoverContent(width: CGFloat = 300, padding: CGFloat = 20, fitsHeight: Bool = true) -> some View {
        self.padding(padding)
            .frame(minWidth: min(width, 300), idealWidth: width, maxWidth: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: fitsHeight)
            .presentationCompactAdaptation(.popover)
            .environment(\.offScreen, false)
    }
}

/// A switch that shows the new state at once and goes back to the accessory's own state once
/// the write finishes (HomeKit's value changes only when the accessory confirms).
struct DeviceSwitch: View {
    let label: String
    let isOn: Bool
    let color: Color
    let set: (Bool) async -> Void

    @State private var pending: Bool?

    var body: some View {
        Toggle(label, isOn: Binding(
            get: { pending ?? isOn },
            set: { value in
                pending = value
                Task {
                    await set(value)
                    pending = nil
                }
            }))
        .tint(color)
    }
}

/// An accessory that isn't responding (A7, B9): "No Response" in the over color, in place of the
/// row's value and switch. Its popover says since when.
struct UnreachableChip: View {
    let device: Device

    @State private var shown = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { shown = true } label: {
            Text("No Response")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.over)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Theme.overBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows since when")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(device.name) Isn't Responding")
                    .font(.headline)
                if let since = device.unreachableSince {
                    Text("Since \(since, format: .dateTime.weekday(.abbreviated).hour().minute())")
                        .foregroundStyle(.secondary)
                }
                Button("Show in Home") { openURL(HomeLinks.homeApp) }
            }
            .popoverContent()
        }
    }
}

/// Writes that failed (B10): "1 didn't respond", whose popover names them.
struct FailedChip: View {
    let names: [String]

    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            Label("\(names.count) didn't respond", systemImage: "exclamationmark.triangle.fill")
                .chip(Theme.warning, Theme.warningBackground)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Didn't Respond")
                    .font(.headline)
                ForEach(names, id: \.self) { Text($0) }
                Text("Check that it has power and is in range, then try again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .popoverContent()
        }
    }
}

enum HomeLinks {
    /// Opens Apple's Home app.
    static let homeApp = URL(string: "com.apple.home://")!
}

extension Device {
    /// A row's value: "60%", "On" or "Off". A service group's row shows its brightest member
    /// that's on. A purifier or fan in Auto reads "Auto", not the speed it picked (18, A8).
    var valueText: String {
        guard !channels.isEmpty else { return "" }
        let on = channels.filter(\.isOn)
        guard !on.isEmpty else { return String(localized: "Off") }
        if isAuto { return String(localized: "Auto") }
        // A humidifier that's on reads its target, "50%" or "Continuous" (22), not its mist.
        if kind == .humidifier, let target = channels.lazy.compactMap(\.humidifier).first?.target {
            return HumidifierLogic.targetText(target)
        }
        if channels.count > 1, memberCount == nil { return String(localized: "\(on.count) on") }
        return on.compactMap(\.level).max().map { "\($0)%" } ?? String(localized: "On")
    }

    /// A fan's speed while it's on, for its spin (18); nil without one.
    var speedLevel: Int? {
        channels.filter(\.isOn).compactMap(\.level).max()
    }

    /// A purifier or fan that's on in Auto (`TargetAirPurifierState` or `TargetFanState`).
    var isAuto: Bool {
        guard kind == .purifier || kind == .fan else { return false }
        let channel = channels.first { $0.purifier != nil || $0.fan != nil }
        guard let channel, channel.isOn else { return false }
        return (channel.purifier?.mode ?? channel.fan?.mode) == .auto
    }

    /// The brightness bar's level (A4): a dimmable light that's on, its brightest member for a group.
    var dimLevel: Int? {
        guard kind == .light || kind == .outlet else { return nil }
        return channels.filter(\.isOn).compactMap(\.level).max()
    }

    /// A switch's own icon (31): a wall switch.
    static let switchSymbol = "lightswitch.on.fill"
    /// A plug's own icon until someone picks another (37).
    static let outletSymbol = "poweroutlet.type.b.fill"
    /// A relay's icon on its page (31).
    static let relaySymbol = "switch.2"

    var systemImage: String {
        switch kind {
        case .light: memberCount != nil || channels.count > 1 ? "lightbulb.2.fill" : "lightbulb.fill"
        case .outlet: Device.outletSymbol
        case .powerSwitch: Device.switchSymbol
        case .fan: "fan.fill"
        case .purifier: "air.purifier.fill"
        case .humidifier: "humidifier.fill"
        case .television: "tv.fill"
        case .speaker: "hifispeaker.fill"
        case .shade: "blinds.horizontal.closed"
        case .lock: "lock.fill"
        case .garageDoor: "door.garage.closed"
        }
    }

    /// Its card's color, so a row looks the same wherever it shows (the Automations sheet too).
    var color: Color {
        switch kind {
        case .light, .outlet: Theme.light
        case .powerSwitch, .shade: Theme.switchInk
        case .lock, .garageDoor: Theme.lockInk
        case .fan, .purifier: Theme.air
        case .humidifier: Theme.water
        case .television, .speaker: Theme.media
        }
    }

    var tint: Color {
        switch kind {
        case .light, .outlet: Theme.lightTint
        case .powerSwitch, .shade: Theme.switchFill
        case .lock, .garageDoor: Theme.lockFill
        case .fan, .purifier: Theme.airTint
        case .humidifier: Theme.waterTint
        case .television, .speaker: Theme.mediaTint
        }
    }

    /// What its level is called in its popover.
    var levelName: String {
        switch kind {
        case .light, .outlet: String(localized: "Brightness")
        default: String(localized: "Speed")
        }
    }
}
