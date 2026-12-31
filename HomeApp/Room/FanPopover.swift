import SwiftUI

// 18 - Fan Popover (option B): from holding a fan's squircle on the
// room card, like the purifier (17). The header, then the light row in teal (power squircle +
// Speed), Auto / Manual only for a fan that reports it, then the shared toggle row (Oscillate,
// Direction, the fan's Light (18b), and Child Lock for Setup), the fan's own light as a gold
// brightness row when it dims, and Change Icon. It shows the live state and writes at once.

struct FanPopover: View {
    let device: Device
    /// The light on the same accessory (`FanLight`): a Light toggle, and a gold brightness row
    /// when it dims (18b); it has no room-card squircle of its own.
    var light: Device?
    let writing: Bool
    let write: ([ChannelWrite]) async -> Void
    var removal: AccessoryRemoval?

    /// Change Icon, or one of the device's pages (31): Relay, Add Relay, Automations, Show As.
    enum Page { case main, icon, device(DevicePage) }

    @State private var page: Page = DevicePage.opensPage.map { .device($0) } ?? .main
    /// Shown until the fan reports it, so a tap doesn't flick back.
    @State private var pendingOn: Bool?
    @State private var pendingMode: PurifierMode?
    @State private var pendingToggles: [FanToggle: Bool] = [:]
    @State private var pendingLightOn: Bool?

    /// The fan's own service.
    private var channel: Channel? { device.channels.first { $0.fan != nil } ?? device.channels.first }
    private var state: FanState? { channel?.fan }
    private var isOn: Bool { pendingOn ?? device.isOn }
    private var mode: PurifierMode? { state?.mode.map { pendingMode ?? $0 } }
    /// Its state with what was just tapped.
    private var shownState: FanState? {
        guard var state else { return nil }
        state.mode = mode
        if state.swing != nil, let swing = pendingToggles[.oscillate] { state.swing = swing }
        if state.reversed != nil, let reversed = pendingToggles[.direction] { state.reversed = reversed }
        if state.childLock != nil, let lock = pendingToggles[.childLock] { state.childLock = lock }
        return state
    }
    private var running: Bool { isOn && device.reachable }
    /// The fan's icon: chosen, else the light-and-fan symbol for a fan with a light (18b).
    private var icon: String {
        FanLight.icon(chosen: LightIcons.shared.chosen(for: device), kindDefault: device.systemImage, hasLight: light != nil)
    }
    private var lightOn: Bool? { light.map { pendingLightOn ?? $0.isOn } }

    var body: some View {
        switch page {
        case .icon:
            IconPickerPage(defaultSymbol: light == nil ? device.systemImage : FanLight.lightFanSymbol, color: Theme.airGlyph, tint: Theme.airSquircle,
                           options: LightIcons.options(for: .fan), label: LightIcons.fanLabel,
                           chosen: LightIcons.shared.chosen(for: device),
                           pick: { LightIcons.shared.set($0, for: device); page = .main }, done: { page = .main }) {
                EmptyView()
            }
        case .device(let devicePage):
            DevicePageView(device: device, page: devicePage) { page = .main }
        case .main:
            ViewThatFits(in: .vertical) {
                main.fixedSize(horizontal: false, vertical: true)
                ScrollView { main }
            }
            .onChange(of: device.isOn) { pendingOn = nil }
            .onChange(of: state?.mode) { pendingMode = nil }
            .onChange(of: state) { pendingToggles = [:] }
            .onChange(of: light?.isOn) { pendingLightOn = nil }
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccessoryPopoverHeader(name: device.name, systemImage: icon, color: Theme.airGlyph, tint: Theme.airSquircle,
                                   active: running,
                                   status: FanLogic.status(isOn: isOn, reachable: device.reachable, level: channel?.level,
                                                           step: channel?.levelStep, state: shownState),
                                   large: true, spin: FanSpeed.spinSpeed(mode == .auto ? nil : channel?.level), lightOn: lightOn)
            if !device.reachable { UnreachableChip(device: device) }
            speedRow
            if FanLogic.showsMode(state, isOn: isOn && device.reachable), let mode { modePicker(mode) }
            FanToggleRow(toggles: FanLogic.toggles(shownState, role: AppRole.current, inRoom: true, hasLight: light != nil),
                         state: shownState ?? FanState(), running: running,
                         light: light.map { FanToggleRow.Light(isOn: pendingLightOn ?? $0.isOn, symbol: $0.icon,
                                                               reachable: $0.reachable) },
                         fanReachable: device.reachable, set: setToggle)
                .disabled(writing)
            // The gold brightness row only for a light that dims; otherwise the toggle is enough.
            if let light, light.channels.count == 1, light.channels[0].level != nil { lightRow(light) }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                // Relay ›, Automations ›, Show As › (31): a switch shown as a fan, with its relay.
                DeviceSettingRows(device: device) { page = .device($0) }
                PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { page = .icon }
                if let removal { AccessoryRemovalRow(accessory: removal) }
            }
        }
    }

    // MARK: Power and Speed (A2)

    private var speedRow: some View {
        LightRowControl(name: channel?.level == nil ? String(localized: "Power") : String(localized: "Speed"),
                        symbol: icon, isOn: isOn,
                        level: channel?.level,
                        problem: device.reachable ? nil : String(localized: "No Response"),
                        setPower: setPower,
                        setLevel: channel?.level == nil ? nil : { setSpeed($0) },
                        palette: .air, auto: mode == .auto, levelStep: channel?.levelStep, fan: true, fanLightOn: lightOn)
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

    /// A speed turns it on, and switches Auto to Manual first.
    private func setSpeed(_ level: Int) {
        guard let channel else { return }
        let switchesMode = mode == .auto
        if switchesMode { pendingMode = .manual }
        pendingOn = true
        Task {
            await write([FanLogic.speedWrite(channelID: channel.id, level: level, mode: mode)])
            pendingOn = nil
            // A fan that ignored it, or stayed in Auto, shows Auto again.
            guard switchesMode else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if pendingMode == .manual { pendingMode = nil }
        }
    }

    // MARK: Auto / Manual (only with `TargetFanState`)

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
            await write([ChannelWrite(channelID: channel.id, purifierMode: new)])
            try? await Task.sleep(for: .seconds(1.5))
            if pendingMode == new { pendingMode = nil }
        }
    }

    // MARK: Toggles (A3)

    private func setToggle(_ toggle: FanToggle, _ on: Bool) {
        // Light goes only to the fan's light; never fall through to a fan power write.
        if toggle == .light {
            if let light { setLightPower(on, light) }
            return
        }
        guard let channel else { return }
        pendingToggles[toggle] = on
        Task {
            await write([FanLogic.toggleWrite(channelID: channel.id, toggle, on)])
            // A fan that ignores it (some take a direction only while off) shows what it reports.
            try? await Task.sleep(for: .seconds(1.5))
            if pendingToggles[toggle] == on { pendingToggles[toggle] = nil }
        }
    }

    // MARK: The fan's light (A5)

    @ViewBuilder
    private func lightRow(_ light: Device) -> some View {
        let lightChannel = light.channels.first
        VStack(alignment: .leading, spacing: 8) {
            Text("Light on This Fan")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            LightRowControl(name: light.name, symbol: light.icon, isOn: pendingLightOn ?? light.isOn,
                            level: lightChannel?.level,
                            problem: light.reachable ? nil : String(localized: "No Response"),
                            setPower: { on in setLightPower(on, light) },
                            setLevel: lightChannel?.level == nil ? nil : { level in
                                guard let lightChannel else { return }
                                Task { await write([ChannelWrite(channelID: lightChannel.id, on: true, level: level)]) }
                            },
                            tint: light.lightTint)
            .disabled(writing)
        }
    }

    private func setLightPower(_ on: Bool, _ light: Device) {
        pendingLightOn = on
        let requests = light.channels.map { ChannelWrite(channelID: $0.id, on: on, level: nil) }
        Task {
            await write(requests)
            pendingLightOn = nil
        }
    }
}

// MARK: The shared toggle row

/// The fan's squircle toggles (B), one view for the room popover and the automation step popover
/// (A4): Oscillate, Direction, the fan's Light (18b, room only) and Child Lock, each only when the
/// fan has it (`FanLogic.toggles`). A humidifier's Child Lock and Mute use it too (22,
/// `HumidifierLogic.toggles`).
/// Each always shows a value (no Not Set): the fan's live state in the room, the step's values in
/// an automation. Oscillate's fan rocks while it's on; Direction's air flows down or up; both move
/// only while the fan runs, and never under Reduce Motion.
struct FanToggleRow: View {
    let toggles: [FanToggle]
    let state: FanState
    /// The fan is running (or the step turns it on): the glyphs move.
    let running: Bool
    /// The fan's light, for its Light toggle (18b): gold while on, with the light's own icon.
    var light: Light? = nil
    /// The fan responds; its own toggles are disabled while it doesn't.
    var fanReachable = true
    /// A humidifier's Mute (22), which shares this row with its Child Lock.
    var muted = false
    /// Teal for a fan, water blue for a humidifier (22b); the Light stays gold.
    var palette: LightRowPalette = .air
    let set: (FanToggle, Bool) -> Void

    struct Light: Equatable {
        var isOn: Bool
        var symbol: String
        var reachable = true
    }

    @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1

    var body: some View {
        if !toggles.isEmpty {
            HStack(spacing: 10) {
                ForEach(toggles, id: \.self) { toggle in
                    // The fan's own toggles wait for the fan; its Light for the light.
                    tile(toggle)
                        .disabled(toggle == .light ? light?.reachable == false : !fanReachable)
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ toggle: FanToggle) -> some View {
        let width = min(96 * scale, 96 * 1.6), height = min(72 * scale, 72 * 1.6)
        switch toggle {
        case .oscillate:
            let on = state.swing ?? false
            Toggle(isOn: Binding(get: { on }, set: { set(.oscillate, $0) })) {
                FanToggleLabel(title: String(localized: "Oscillate")) {
                    OscillateGlyph(moving: on && running)
                }
            }
            .toggleStyle(FanSquircleToggleStyle(lit: on, width: width, height: height, palette: palette))
            .accessibilityLabel("Oscillate")
        case .direction:
            let up = state.reversed ?? false
            // Always lit: it always blows one way or the other.
            Toggle(isOn: Binding(get: { up }, set: { set(.direction, $0) })) {
                FanToggleLabel(title: up ? String(localized: "Air Up") : String(localized: "Air Down")) {
                    AirDirectionGlyph(up: up, moving: running)
                }
            }
            .toggleStyle(FanSquircleToggleStyle(lit: true, width: width, height: height, palette: palette))
            .accessibilityLabel("Direction")
            .accessibilityValue(up ? Text("Air Up") : Text("Air Down"))
            .accessibilityHint("Switches the way the air blows")
        case .light:
            let on = light?.isOn ?? false
            Toggle(isOn: Binding(get: { on }, set: { set(.light, $0) })) {
                FanToggleLabel(title: String(localized: "Light")) {
                    Image(systemName: light?.symbol ?? "lightbulb.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .toggleStyle(FanSquircleToggleStyle(lit: on, width: width, height: height, palette: .light))
            .accessibilityLabel("Light")
        case .childLock:
            let locked = state.childLock ?? false
            Toggle(isOn: Binding(get: { locked }, set: { set(.childLock, $0) })) {
                FanToggleLabel(title: String(localized: "Child Lock")) {
                    Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .toggleStyle(FanSquircleToggleStyle(lit: locked, width: width, height: height, palette: palette))
            .accessibilityLabel("Child Lock")
        case .mute:
            Toggle(isOn: Binding(get: { muted }, set: { set(.mute, $0) })) {
                FanToggleLabel(title: String(localized: "Mute")) {
                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .toggleStyle(FanSquircleToggleStyle(lit: muted, width: width, height: height, palette: palette))
            .accessibilityLabel("Mute")
        }
    }
}

/// A toggle tile's glyph over its name.
private struct FanToggleLabel<Glyph: View>: View {
    let title: String
    @ViewBuilder let glyph: () -> Glyph

    var body: some View {
        VStack(spacing: 4) {
            glyph()
                .frame(height: 30)
                .accessibilityHidden(true)
            Text(title)
                .font(.footnote)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
    }
}

/// A squircle that's lit (teal, or gold for the Light, 18b) while on and gray while off, as the
/// room card's (B). Tap flips it; VoiceOver reads it as a switch with its state.
private struct FanSquircleToggleStyle: ToggleStyle {
    let lit: Bool
    let width: CGFloat
    let height: CGFloat
    var palette: LightRowPalette = .air

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .fontWeight(lit ? .semibold : .medium)
                .foregroundStyle(lit ? palette.glyph : Color.secondary)
                .padding(.horizontal, 4)
                .frame(maxWidth: width, minHeight: height)
                .background(lit ? palette.squircle : Theme.off, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: lit)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// Oscillate's fan, rocking side to side while it's on (B).
private struct OscillateGlyph: View {
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animated = moving && !reduceMotion
        TimelineView(.animation(paused: !animated)) { context in
            // ±22° over 4.8 s, easing at each end, as in the mockup.
            let angle = animated ? 22 * sin(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 4.8) : 0
            Image(systemName: "fan.fill")
                .font(.system(size: 20, weight: .semibold))
                .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 0.7))
        }
    }
}

/// Direction's glyph (round 3): the fan's mount with chevrons of air moving
/// down (Air Down) or up (Air Up); still when the fan is off and under Reduce Motion.
struct AirDirectionGlyph: View {
    let up: Bool
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animated = moving && !reduceMotion
        TimelineView(.animation(paused: !animated)) { context in
            let phase = animated ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4 : 0.5
            Canvas { graphics, size in
                // Drawn in the mockup's 24 × 30 box.
                graphics.scaleBy(x: size.width / 24, y: size.height / 30)
                let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                var mount = Path()
                mount.move(to: CGPoint(x: 3, y: 4)); mount.addLine(to: CGPoint(x: 21, y: 4))
                mount.move(to: CGPoint(x: 12, y: 1)); mount.addLine(to: CGPoint(x: 12, y: 4))
                graphics.stroke(mount, with: .foreground, style: style)
                // Down: from 6pt up to where they sit; up: from where they sit to 6pt up.
                let shift = up ? -6 * phase : -6 + 6 * phase
                var air = Path()
                for row in 0..<3 {
                    let y = Double(row) * 6 + shift
                    if up {
                        air.move(to: CGPoint(x: 7, y: 15 + y)); air.addLine(to: CGPoint(x: 12, y: 11 + y))
                        air.addLine(to: CGPoint(x: 17, y: 15 + y))
                    } else {
                        air.move(to: CGPoint(x: 7, y: 11 + y)); air.addLine(to: CGPoint(x: 12, y: 15 + y))
                        air.addLine(to: CGPoint(x: 17, y: 11 + y))
                    }
                }
                graphics.clip(to: Path(CGRect(x: 0, y: 6, width: 24, height: 24)))
                graphics.stroke(air, with: .foreground, style: style)
            }
            .frame(width: 22, height: 27.5)
        }
    }
}

#Preview("Fan toggles") {
    VStack(spacing: 16) {
        FanToggleRow(toggles: [.oscillate, .direction, .childLock],
                     state: FanState(swing: true, reversed: false, childLock: false), running: true) { _, _ in }
        FanToggleRow(toggles: [.oscillate, .direction],
                     state: FanState(swing: false, reversed: true), running: false) { _, _ in }
    }
    .padding()
}
