import SwiftUI

// 17 - Air Purifier Popover (option A): from holding a
// purifier's squircle on the room card, like a light. The header, then the light row in teal
// (power squircle + Speed), then Auto / Manual while it's on; then, only for what the purifier
// has, its air-quality chips, Filter, and Child Lock (Setup only), and Change Icon. It shows the
// live state and writes at once.

struct PurifierPopover: View {
    let device: Device
    let writing: Bool
    var removal: AccessoryRemoval?
    let write: ([ChannelWrite]) async -> Void

    enum Page { case main, icon, filter, device(DevicePage) }

    @State private var page: Page = DevicePage.opensPage.map { .device($0) } ?? .main
    /// Shown until the purifier reports it, so a tap doesn't flick back.
    @State private var pendingOn: Bool?
    @State private var pendingMode: PurifierMode?
    @State private var pendingLock: Bool?
    @State private var filterReset = false

    /// The purifier's own service; a fan on the same accessory is its other channel.
    private var channel: Channel? { device.channels.first { $0.purifier != nil } ?? device.channels.first }
    private var state: PurifierState? { channel?.purifier }
    private var isOn: Bool { pendingOn ?? device.isOn }
    private var mode: PurifierMode? { state?.mode.map { pendingMode ?? $0 } }
    /// Its state with a mode just picked.
    private var shownState: PurifierState? {
        guard var state else { return nil }
        state.mode = mode
        return state
    }
    private var rows: [PurifierLogic.Row] { PurifierLogic.rows(state, isOn: isOn && device.reachable, role: AppRole.current) }

    var body: some View {
        Group {
            switch page {
            case .icon:
                IconPickerPage(defaultSymbol: device.systemImage, color: Theme.airGlyph, tint: Theme.airSquircle,
                               options: LightIcons.options(for: .purifier), label: LightIcons.label,
                               chosen: LightIcons.shared.chosen(for: device),
                               pick: { LightIcons.shared.set($0, for: device); page = .main }, done: { page = .main }) {
                    EmptyView()
                }
            case .filter:
                filterPage
                    .fixedSize(horizontal: false, vertical: true)
            case .device(let devicePage):
                DevicePageView(device: device, page: devicePage) { page = .main }
            case .main:
                ViewThatFits(in: .vertical) {
                    main.fixedSize(horizontal: false, vertical: true)
                    ScrollView { main }
                }
                .onChange(of: device.isOn) { pendingOn = nil }
                .onChange(of: state?.mode) { pendingMode = nil }
                .onChange(of: state?.childLock) { pendingLock = nil }
            }
        }

    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccessoryPopoverHeader(name: device.name, systemImage: device.icon, color: Theme.airGlyph, tint: Theme.airSquircle,
                                   active: device.reachable && isOn,
                                   status: PurifierLogic.status(isOn: isOn, reachable: device.reachable,
                                                                level: channel?.level, state: shownState),
                                   large: true)
            if !device.reachable { UnreachableChip(device: device) }
            speedRow
            if rows.contains(.mode), let mode { modePicker(mode) }
            if rows.contains(.airQuality), let state { PurifierAirChips(state: state) }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if rows.contains(.filter), let state { filterRow(state) }
                if rows.contains(.childLock), let lock = state?.childLock { childLockRow(pendingLock ?? lock) }
                // Automations › (31), on every device's popover.
                DeviceSettingRows(device: device) { page = .device($0) }
                PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { page = .icon }
                if let removal { AccessoryRemovalRow(accessory: removal) }
            }
        }
    }

    // MARK: Power and Speed

    private var speedRow: some View {
        LightRowControl(name: String(localized: "Speed"), symbol: device.icon, isOn: isOn,
                        level: channel?.level,
                        problem: device.reachable ? nil : String(localized: "No Response"),
                        setPower: setPower,
                        setLevel: channel?.level == nil ? nil : { setSpeed($0) },
                        palette: .air, auto: mode == .auto, levelStep: channel?.levelStep)
        .disabled(writing)
    }

    private func setPower(_ on: Bool) {
        pendingOn = on
        let requests = device.channels.map { ChannelWrite(channelID: $0.id, on: on, level: nil) }
        Task {
            await write(requests)
            pendingOn = nil
        }
    }

    /// A speed turns it on, and switches Auto to Manual first (A2).
    private func setSpeed(_ level: Int) {
        guard let channel else { return }
        let switchesMode = mode == .auto
        if switchesMode { pendingMode = .manual }
        pendingOn = true
        Task {
            await write([PurifierLogic.speedWrite(channelID: channel.id, level: level, mode: mode)])
            pendingOn = nil
            // A purifier that ignored it, or stayed in Auto, shows Auto again (review of 17).
            guard switchesMode else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if pendingMode == .manual { pendingMode = nil }
        }
    }

    // MARK: Auto / Manual (A3)

    private func modePicker(_ current: PurifierMode) -> some View {
        Picker("Mode", selection: Binding(get: { current }, set: setMode)) {
            Text("Auto").tag(PurifierMode.auto)
            Text("Manual").tag(PurifierMode.manual)
        }
        .pickerStyle(.segmented)
        .disabled(writing)
    }

    private func setMode(_ new: PurifierMode) {
        guard let channel, new != mode else { return }
        pendingMode = new
        Task {
            await write([PurifierLogic.modeWrite(channelID: channel.id, mode: new)])
            try? await Task.sleep(for: .seconds(1.5))
            if pendingMode == new { pendingMode = nil }
        }
    }

    // MARK: Filter and Child Lock (A4)

    @ViewBuilder
    private func filterRow(_ state: PurifierState) -> some View {
        let value = PurifierLogic.filterText(state)
        if rows.contains(.resetFilter) {
            PopoverSettingRow(title: "Filter", systemImage: "line.3.horizontal.decrease", value: value) { page = .filter }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24)
                Text("Filter")
                Spacer(minLength: 8)
                if let value {
                    Text(value).foregroundStyle(state.filterChange == true ? Theme.warning : .secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityElement(children: .combine)
        }
    }

    private var filterPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Back", systemImage: "chevron.backward") { page = .main }
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                Text("Filter").font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            if let life = state?.filterLife {
                LabeledContent("Filter Life", value: "\(life)%")
                    .monospacedDigit()
            }
            if state?.filterChange == true {
                Label("Change Filter", systemImage: "exclamationmark.triangle.fill")
                    .chip(Theme.warning, Theme.warningBackground)
            }
            Divider()
            Button {
                resetFilter()
            } label: {
                Label(filterReset ? "Filter Reset" : "Reset Filter",
                      systemImage: filterReset ? "checkmark" : "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .disabled(writing || filterReset || !device.reachable)
            Text("After putting in a new filter.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func resetFilter() {
        guard let channel else { return }
        Task {
            await write([ChannelWrite(channelID: channel.id, resetFilter: true)])
            filterReset = true
        }
    }

    private func childLockRow(_ locked: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
                .accessibilityHidden(true)
            Toggle("Child Lock", isOn: Binding(get: { locked }, set: setLock))
                .disabled(writing || !device.reachable)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    private func setLock(_ locked: Bool) {
        guard let channel else { return }
        pendingLock = locked
        Task {
            await write([ChannelWrite(channelID: channel.id, childLock: locked)])
            try? await Task.sleep(for: .seconds(1.5))
            if pendingLock == locked { pendingLock = nil }
        }
    }
}

/// The purifier's air reading as chips: "Air Excellent" in its status color, and PM2.5.
struct PurifierAirChips: View {
    let state: PurifierState

    var body: some View {
        HStack(spacing: 6) {
            if let quality = state.airQuality, let name = PurifierLogic.airQualityName(quality) {
                let colors = Self.colors(quality)
                Text("Air \(name)")
                    .chip(colors.0, colors.1)
                    .fontWeight(.semibold)
            }
            if let pm25 = state.pm25 {
                Text("PM2.5 \(pm25.formatted(.number.precision(.fractionLength(0)))) µg/m³")
                    .monospacedDigit()
                    .chip()
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Good for Excellent and Good, warning for Fair, over for Inferior and Poor.
    static func colors(_ quality: Int) -> (Color, Color) {
        switch quality {
        case ...2: (Theme.good, Theme.goodBackground)
        case 3: (Theme.warning, Theme.warningBackground)
        default: (Theme.over, Theme.overBackground)
        }
    }
}
