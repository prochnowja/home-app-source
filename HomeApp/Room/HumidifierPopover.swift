import SwiftUI

// 22 - Humidifier Popover (option A, the target bar):
// from holding a humidifier's squircle on the room card, like the purifier (17) and fan (18). The
// header ("Humidifying · 47% → 50%"), then the light row in teal with its power squircle and the
// Target bar (5% stops, 100% reads Continuous, a thin line at the humidity now), the Mist row for
// a humidifier with a speed, the shared toggle row (Child Lock for Setup, Mute), its own
// temperature and humidity as chips, the night light as a gold row with its color swatches, and
// Change Icon. It shows the live state and writes at once.

struct HumidifierPopover: View {
    let device: Device
    /// The night light on the same accessory (`FanLight.lights`): a gold row with its swatches.
    /// It keeps its row in Lights and has no room-card squircle of its own.
    var light: Device?
    /// The room's readings; those from the humidifier's own sensors show as chips.
    var readings: [SensorReading] = []
    let writing: Bool
    let write: ([ChannelWrite]) async -> Void
    var removal: AccessoryRemoval?

    enum Page { case main, icon, color, device(DevicePage) }

    @State private var page: Page = DevicePage.opensPage.map { .device($0) } ?? .main
    /// Shown until the humidifier reports it, so a tap doesn't flick back.
    @State private var pendingOn: Bool?
    @State private var pendingTarget: Int?
    @State private var pendingToggles: [FanToggle: Bool] = [:]
    @State private var pendingLightOn: Bool?
    @State private var pendingColor: LightColorChoice?

    /// The humidifier's own service.
    private var channel: Channel? { device.channels.first { $0.humidifier != nil } ?? device.channels.first }
    private var state: HumidifierState? { channel?.humidifier }
    private var isOn: Bool { pendingOn ?? device.isOn }
    private var target: Int? { state?.target.map { pendingTarget ?? $0 } }
    /// Its state with what was just tapped.
    private var shownState: HumidifierState? {
        guard var state else { return nil }
        state.target = target
        if state.childLock != nil, let lock = pendingToggles[.childLock] { state.childLock = lock }
        if state.mute != nil, let mute = pendingToggles[.mute] { state.mute = mute }
        return state
    }
    private var running: Bool { isOn && device.reachable }

    var body: some View {
        switch page {
        case .icon:
            IconPickerPage(defaultSymbol: device.systemImage, color: Theme.waterGlyph, tint: Theme.waterSquircle,
                           options: LightIcons.options(for: .humidifier), label: LightIcons.label,
                           chosen: LightIcons.shared.chosen(for: device),
                           pick: { LightIcons.shared.set($0, for: device); page = .main }, done: { page = .main }) {
                EmptyView()
            }
        case .device(let devicePage):
            DevicePageView(device: device, page: devicePage) { page = .main }
        case .color:
            if let light, let capability = light.colorCapability {
                LightColorPage(capability: capability, selected: pendingColor ?? light.sharedColorChoice,
                               enabled: light.reachable, pick: pickColor) { page = .main }
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .main:
            ViewThatFits(in: .vertical) {
                main.fixedSize(horizontal: false, vertical: true)
                ScrollView { main }
            }
            .onChange(of: device.isOn) { pendingOn = nil }
            .onChange(of: state?.target) { pendingTarget = nil }
            .onChange(of: state) { pendingToggles = [:] }
            .onChange(of: light?.isOn) { pendingLightOn = nil }
            .onChange(of: light?.sharedColorChoice) { pendingColor = nil }
        }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccessoryPopoverHeader(name: device.name, systemImage: device.icon, color: Theme.waterGlyph, tint: Theme.waterSquircle,
                                   active: running,
                                   status: HumidifierLogic.status(isOn: isOn, reachable: device.reachable, state: shownState),
                                   large: true, mist: true)
            if !device.reachable { UnreachableChip(device: device) }
            targetRow
            if HumidifierLogic.showsMist(level: channel?.level, isOn: running) { mistRow }
            if running {
                FanToggleRow(toggles: HumidifierLogic.toggles(shownState, role: AppRole.current, inRoom: true),
                             state: FanState(childLock: shownState?.childLock), running: running,
                             fanReachable: device.reachable, muted: shownState?.mute ?? false, palette: .water, set: setToggle)
                    .disabled(writing)
            }
            let chips = HumidifierLogic.chips(readings, accessoryID: FanLight.accessoryID(device))
            if !chips.isEmpty { HumidifierReadingChips(readings: chips) }
            if let light { lightSection(light) }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                // Automations › (31), on every device's popover.
                DeviceSettingRows(device: device) { page = .device($0) }
                PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { page = .icon }
                if let removal { AccessoryRemovalRow(accessory: removal) }
            }
        }
    }

    // MARK: Power and Target (A1, A2)

    private var targetRow: some View {
        LightRowControl(name: target == nil ? String(localized: "Power") : String(localized: "Target"),
                        symbol: device.icon, isOn: isOn, level: target,
                        problem: device.reachable ? nil : String(localized: "No Response"),
                        setPower: setPower,
                        setLevel: target == nil ? nil : { setTarget($0) },
                        palette: .water, mist: true,
                        humidity: state.map { HumidityBar(range: $0.targetRange, step: $0.targetStep, current: $0.current) })
        .disabled(writing)
    }

    private var mistRow: some View {
        LightRowControl(name: String(localized: "Mist"), symbol: "wind", isOn: true, level: channel?.level,
                        setPower: { _ in }, setLevel: { setMist($0) },
                        palette: .water, levelStep: channel?.levelStep, squircleSwitches: false)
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

    /// A target turns it on when it's off; while on, only the target is written (17b).
    private func setTarget(_ new: Int) {
        guard let channel else { return }
        let wasOn = isOn
        pendingTarget = new
        if !wasOn { pendingOn = true }
        Task {
            await write([HumidifierLogic.targetWrite(channelID: channel.id, target: new, isOn: wasOn)])
            pendingOn = nil
            // One that ignored it, or reset it, shows what it reports.
            try? await Task.sleep(for: .seconds(1.5))
            if pendingTarget == new { pendingTarget = nil }
        }
    }

    private func setMist(_ level: Int) {
        guard let channel else { return }
        Task { await write([ChannelWrite(channelID: channel.id, on: true, level: level)]) }
    }

    // MARK: Child Lock and Mute (A3)

    private func setToggle(_ toggle: FanToggle, _ on: Bool) {
        guard let channel, let request = HumidifierLogic.toggleWrite(channelID: channel.id, toggle, on) else { return }
        pendingToggles[toggle] = on
        Task {
            await write([request])
            try? await Task.sleep(for: .seconds(1.5))
            if pendingToggles[toggle] == on { pendingToggles[toggle] = nil }
        }
    }

    // MARK: The night light (A4)

    @ViewBuilder
    private func lightSection(_ light: Device) -> some View {
        let lightChannel = light.channels.first
        VStack(alignment: .leading, spacing: 10) {
            // The light's own name is usually "Night Light": no heading to repeat it.
            if light.name.localizedCaseInsensitiveCompare(String(localized: "Night Light")) != .orderedSame {
                Text("Night Light")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            LightRowControl(name: light.name, symbol: light.icon, isOn: pendingLightOn ?? light.isOn,
                            level: lightChannel?.level,
                            problem: light.reachable ? nil : String(localized: "No Response"),
                            setPower: { on in setLightPower(on, light) },
                            setLevel: lightChannel?.level == nil ? nil : { level in
                                let requests = light.channels.map { ChannelWrite(channelID: $0.id, on: true, level: level) }
                                Task { await write(requests) }
                            },
                            tint: (pendingLightOn ?? light.isOn) ? light.lightTint : nil)
            .disabled(writing)
            if let capability = light.colorCapability {
                LightColorSwatches(capability: capability, selected: pendingColor ?? light.sharedColorChoice,
                                   enabled: light.reachable && !writing, pick: pickColor) { page = .color }
            }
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

    /// A color or white for the night light: it turns the light on (as in the mockup).
    private func pickColor(_ choice: LightColorChoice) {
        guard let light else { return }
        let requests = LightColorFanOut.writes(choice, to: light.channels)
        guard !requests.isEmpty else { return }
        pendingColor = choice
        pendingLightOn = true
        Task {
            await write(requests)
            pendingLightOn = nil
            try? await Task.sleep(for: .seconds(1.5))
            if pendingColor == choice { pendingColor = nil }
        }
    }
}

/// The humidifier's own temperature and humidity as chips (22): "Temperature 19°", "Humidity 51%".
struct HumidifierReadingChips: View {
    let readings: [SensorReading]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(readings) { reading in
                Text("\(reading.kindName) \(reading.text)")
                    .monospacedDigit()
                    .chip()
            }
        }
        .accessibilityElement(children: .combine)
    }
}
