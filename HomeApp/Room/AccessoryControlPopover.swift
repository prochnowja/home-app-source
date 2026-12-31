import SwiftUI

// One accessory popover (12d): the room view (a fan or purifier) and the automation builder show
// the same layout for one accessory. The header is the accessory's icon square, its name and a
// short status line; then On/Off, then its level while it's on. The room view shows the live
// state and writes at once; the builder shows the step's target state. A light's popover is its
// settings (`LightSettingsPopover`), since its row holds the controls.

/// The popover's header: the icon square, the name, and a short status line under it.
struct AccessoryPopoverHeader: View {
    let name: String
    let systemImage: String
    let color: Color
    let tint: Color
    let active: Bool
    let status: String
    /// A light's settings popover: a larger icon and title.
    var large = false
    /// A fan's spin rate (18): its large squircle spins while it's on; nil for anything else.
    var spin: Double? = nil
    /// A fan's light (18b): gold on its icon while on; nil without one.
    var lightOn: Bool? = nil
    /// A humidifier (22b): mist rises from its glyph while it's on.
    var mist = false
    /// A scene that comes from an automation: its icon's badge, and VoiceOver's word for it.
    var fromAutomation = false

    var body: some View {
        HStack(spacing: large ? 14 : 10) {
            IconSquare(systemImage: systemImage, color: color, tint: tint, active: active, size: large ? 48 : 36, spin: spin,
                       lightOn: lightOn, mist: mist, fromAutomation: fromAutomation)
            AccessoryPopoverTitle(name: name, status: status, large: large)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(fromAutomation ? Text("From an automation") : Text(verbatim: ""))
        .accessibilityAddTraits(.isHeader)
    }
}

/// The header's name and status line, beside its icon (the media popover's icon is a button, 21).
struct AccessoryPopoverTitle: View {
    let name: String
    /// nil shows the name alone.
    let status: String?
    var large = false
    /// The media popover while it plays (21b): the status in violet, with moving bars.
    var playing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 2 : 1) {
            Text(name)
                .font(large ? .title3.weight(.semibold) : .headline)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                // At accessibility sizes the words need the room.
                if playing, !typeSize.isAccessibilitySize {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                        .accessibilityHidden(true)
                }
                if let status {
                    Text(status)
                        .monospacedDigit()
                }
            }
            .font(playing ? .subheadline.weight(.semibold) : .subheadline)
            .foregroundStyle(playing ? AnyShapeStyle(Theme.media) : AnyShapeStyle(.secondary))
        }
    }
}

/// The shared layout: header, On/Off, the level slider while there is one, then anything the
/// caller adds (a group's members; the builder's Keep Current Level, device swap and Remove).
struct AccessoryControlPopover<Extra: View>: View {
    let header: AccessoryPopoverHeader
    /// nil hides On/Off (an accessory with nothing to switch).
    let power: Binding<Bool>?
    /// nil hides the slider (off, or no level).
    var level: AccessoryLevel?
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let power {
                Picker("Power", selection: power) {
                    Text("On").tag(true)
                    Text("Off").tag(false)
                }
                .pickerStyle(.segmented)
            }
            if let level {
                AccessoryLevelSlider(level: level)
            }
            extra()
        }
    }
}

extension AccessoryControlPopover where Extra == EmptyView {
    init(header: AccessoryPopoverHeader, power: Binding<Bool>?, level: AccessoryLevel? = nil) {
        self.init(header: header, power: power, level: level) { EmptyView() }
    }
}

/// A level slider's value and what happens to it. `commit` runs when a drag ends, or for each
/// change VoiceOver or the keyboard makes; the builder leaves it nil and uses the binding alone.
struct AccessoryLevel {
    var value: Binding<Double>
    var name: String
    var color: Color
    var disabled = false
    var commit: ((Int) -> Void)?
}

/// "Speed" over a slider with its percent at the end (a fan or purifier).
struct AccessoryLevelSlider: View {
    let level: AccessoryLevel

    @State private var editing = false

    var body: some View {
        let percent = Int(level.value.wrappedValue.rounded())
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(level.name).font(.subheadline)
                Spacer(minLength: 8)
                Text("\(percent)%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityHidden(true)
            Slider(value: level.value, in: 1...100) {
                Text(level.name)
            } onEditingChanged: { editing in
                self.editing = editing
                if !editing { level.commit?(Int(level.value.wrappedValue.rounded())) }
            }
            .tint(level.color)
            .accessibilityValue("\(percent)%")
        }
        .opacity(level.disabled ? 0.45 : 1)
        // VoiceOver and the keyboard move the slider without `onEditingChanged`.
        .onChange(of: percent) { _, new in
            if !editing { level.commit?(new) }
        }
    }
}

// MARK: Room view

/// The room view's popover for a fan or purifier: its live state, written at once (On/Off and its
/// slider). A light or outlet shows its settings popover instead (`LightSettingsPopover`).
struct LiveAccessoryPopover: View {
    let device: Device
    let writing: Bool
    let write: ([ChannelWrite]) async -> Void

    @State private var pendingOn: Bool?
    @State private var level: Double = 0
    /// Set while the slider is being dragged or just committed, so the reading doesn't jump back
    /// before HomeKit reports.
    @State private var heldLevel: Bool = false

    private var dimmable: [Channel] { device.channels.filter { $0.level != nil } }
    private var isOn: Bool { pendingOn ?? device.isOn }
    private var reportedLevel: Int? { device.channels.filter(\.isOn).compactMap(\.level).max() ?? dimmable.first?.level }

    var body: some View {
        if device.reachable {
            AccessoryControlPopover(header: header, power: Binding(get: { isOn }, set: setPower), level: levelControl)
                .disabled(writing)
                .onChange(of: reportedLevel, initial: true) { _, new in
                    if !heldLevel { level = Double(new ?? 100) }
                }
                .onChange(of: device.isOn) { pendingOn = nil }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                header
                UnreachableChip(device: device)
            }
        }
    }

    private var header: AccessoryPopoverHeader {
        AccessoryPopoverHeader(name: device.name, systemImage: device.icon, color: device.color, tint: device.tint,
                               active: device.reachable && isOn, status: device.popoverStatus)
    }

    private var levelControl: AccessoryLevel? {
        guard isOn, !dimmable.isEmpty else { return nil }
        return AccessoryLevel(value: $level, name: device.levelName, color: device.color) { value in
            heldLevel = true
            let requests = dimmable.map { ChannelWrite(channelID: $0.id, on: true, level: value) }
            Task {
                await write(requests)
                heldLevel = false
            }
        }
    }

    private func setPower(_ on: Bool) {
        pendingOn = on
        let requests = device.channels.map { ChannelWrite(channelID: $0.id, on: on, level: nil) }
        Task {
            await write(requests)
            pendingOn = nil
        }
    }
}

/// A light's settings popover (12d), from a long press on its icon: a header with its icon, name
/// and status, the color swatches for a light that can change color (14), then a list of settings
/// rows. A plain light's controls stay in its row itself; a light with a relay and a light group
/// (31) show their own rows here too, a group with each member's under Lights. More,
/// Change Icon and the device's pages (Relay, Add Relay, Automations, Show As; 31) push their page
/// inside the same popover.
struct LightSettingsPopover: View {
    let device: Device
    /// Opens Match Lights (15) for a group; nil where it can't be opened from.
    var matchLights: (() -> Void)?

    enum Page { case main, icon, color, device(DevicePage) }

    @Environment(\.lightColorActions) private var actions
    @Environment(\.deviceRoom) private var room
    @Environment(\.lightAccessoryStore) private var accessoryStore
    @State private var page: Page = LightSettingsPopover.opensPage
    /// The choice just made, shown until the light reports it.
    @State private var pending: LightColorChoice?
    @State private var failures: [String] = []
    @State private var adaptiveTest: String?
    @State private var testingAdaptive = false

    private var capability: LightColor? { device.kind == .light ? device.colorCapability : nil }
    private var selected: LightColorChoice? { pending ?? device.sharedColorChoice }
    private var canChange: Bool { device.reachable && actions != nil }

    var body: some View {
        switch page {
        case .icon:
            LightIconPicker(device: device) { page = .main }
        case .device(let devicePage):
            DevicePageView(device: device, page: devicePage) { page = .main }
        case .color:
            if let capability {
                LightColorPage(capability: capability, selected: selected, enabled: canChange, pick: pick) { page = .main }
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .main:
            ViewThatFits(in: .vertical) {
                main.fixedSize(horizontal: false, vertical: true)
                ScrollView { main }
            }
            .onChange(of: device.sharedColorChoice) { pending = nil }
        }
    }

    private var main: some View {
        let removal = accessoryStore?.accessoryRemoval(for: device)
        return VStack(alignment: .leading, spacing: 16) {
            AccessoryPopoverHeader(name: device.name, systemImage: device.icon, color: headerColor, tint: headerTint,
                                   active: device.reachable && device.isOn, status: device.popoverStatus, large: true)
            if !device.reachable { UnreachableChip(device: device) }
            if let capability {
                LightColorSwatches(capability: capability, selected: selected, enabled: canChange, pick: pick) { page = .color }
                if !failures.isEmpty { FailedChip(names: failures) }
            }
            if device.memberCount != nil, device.channels.count > 1, room != nil || actions != nil {
                GroupPopoverRows(group: device, write: send)
            } else if showsOwnRow {
                DeviceMainRow(device: device, write: send)
            }
            if device.kind == .light || device.kind == .outlet {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    DeviceSettingRows(device: device) { page = .device($0) }
                    if showsMatchLights, let matchLights {
                        PopoverSettingRow(title: "Match Lights", systemImage: "viewfinder", value: String(localized: "Scan Wall"),
                                          action: matchLights)
                    }
                    if LightIcons.canChoose(device.kind) {
                        PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { page = .icon }
                    }
                    if showsAdaptiveTest { adaptiveTestRow }
                    if let removal { AccessoryRemovalRow(accessory: removal) }
                }
            } else if let removal {
                AccessoryRemovalRow(accessory: removal)
            }
        }
    }

    /// A switch with a relay, shown as a light, has its own row here (31); any other single light
    /// is set from its row in the Lights sheet, and a device shown as a Switch from `SwitchPopover`.
    private var showsOwnRow: Bool {
        guard room != nil || actions != nil else { return false }
        return room?.relay(of: device) != nil
    }

    /// Writes through the room (31), else the light's color actions.
    private func send(_ requests: [ChannelWrite]) async {
        if let room {
            await room.write(requests)
        } else if let actions {
            _ = await actions.write(requests)
        }
    }

    /// The header's squircle takes the light's color, like its row (14).
    private var headerColor: Color { device.lightTint?.glyphColor ?? device.color }
    private var headerTint: Color { device.lightTint?.squircleColor ?? device.tint }

    private func pick(_ choice: LightColorChoice) {
        guard let actions else { return }
        let writes = LightColorFanOut.writes(choice, to: device.channels)
        guard !writes.isEmpty else { return }
        pending = choice
        Task {
            failures = await actions.write(writes)
            try? await Task.sleep(for: .seconds(1.5))
            if pending == choice { pending = nil }
        }
    }

    /// Match Lights (15): Setup only, for a group with two or more lights that change color.
    private var showsMatchLights: Bool {
        AppRole.current == .setup && device.canMatchLights && device.reachable && actions != nil
    }

    // MARK: Test Adaptive (Setup only)

    /// The Setup role's "Test Adaptive" (14): tries the transition write on this light and shows
    /// what came back, so it can be tried on real lights.
    private var showsAdaptiveTest: Bool {
        AppRole.current == .setup && capability?.supportsWhite == true && actions != nil
    }

    private var adaptiveTestRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                runAdaptiveTest()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "testtube.2")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24)
                    Text("Test Adaptive").foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if testingAdaptive { ProgressView() }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(testingAdaptive || !device.reachable)
            if let adaptiveTest {
                Text(adaptiveTest)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func runAdaptiveTest() {
        guard let actions, let channel = device.channels.first(where: { $0.color?.supportsWhite == true }) else { return }
        testingAdaptive = true
        Task {
            adaptiveTest = await actions.testAdaptive(channel.id)
            testingAdaptive = false
        }
    }

    /// `-sampleIconPicker` or `-sampleColorPage` with `-sampleHome`: a light's popover opens on
    /// Change Icon or More's Color page, for screenshots.
    private static var opensPage: Page {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-sampleHome") else { return .main }
        if arguments.contains("-sampleIconPicker") { return .icon }
        if arguments.contains("-sampleColorPage") { return .color }
        if let page = DevicePage.opensPage { return .device(page) }
        #endif
        return .main
    }
}

/// One row of a settings popover: its icon in the accent, its name, and a chevron.
struct PopoverSettingRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    /// A short value before the chevron ("Scan Wall").
    var value: String?
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    /// The symbol's, at the largest sizes only (F47).
    @ScaledMetric(relativeTo: .body) private var largeWidth: CGFloat = 24

    var body: some View {
        // The value under it at the largest sizes, where neither fits beside the other (F47).
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: isLarge ? largeWidth : 24)
                layout {
                    Text(title)
                        .foregroundStyle(.primary)
                    if !isLarge { Spacer(minLength: 8) }
                    if let value {
                        Text(value).foregroundStyle(.secondary)
                    }
                }
                if isLarge { Spacer(minLength: 0) }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // VoiceOver reads its name and value ("Relay, On, button"), not the symbols (31).
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value ?? ""))
    }
}

/// Change Icon (12d): its kind's symbols, and Default for its kind's own. Kept in this app.
struct LightIconPicker: View {
    let device: Device
    /// An outlet's squircle (37): a plug's icons in its slide's blue, also when HomeKit lists it as a switch.
    var plainOutlet = false
    let done: () -> Void

    private let icons = LightIcons.shared

    var body: some View {
        let shown = shown
        IconPickerPage(defaultSymbol: shown.systemImage, color: plainOutlet ? Theme.switchInk : shown.color,
                       tint: plainOutlet ? Theme.switchFill : shown.tint,
                       options: LightIcons.options(for: shown.kind), groups: LightIcons.groups(for: shown.kind),
                       label: LightIcons.label, chosen: icons.chosen(for: shown),
                       pick: { icons.set($0, for: shown); done() }, done: done) {
            EmptyView()
        }
    }

    /// The device as the kind whose icons it takes.
    var shown: Device {
        var shown = device
        if plainOutlet { shown.kind = .outlet }
        return shown
    }
}

/// The Change Icon page (12d), shared by a light and a scene (16): Back and "Change Icon",
/// anything the caller adds (a scene's colors), then Default and the grid of symbols.
struct IconPickerPage<Extra: View>: View {
    let defaultSymbol: String
    let color: Color
    let tint: Color
    let options: [String]
    /// The options in titled groups (37); empty for one grid.
    var groups: [(title: String, symbols: [String])] = []
    let label: (String) -> String
    /// nil for Default.
    let chosen: String?
    let pick: (String?) -> Void
    let done: () -> Void
    /// Default's own look where it isn't the grid's (a scene's Default is its kind's symbol in the accent).
    var defaultLook: (color: Color, tint: Color)?
    @ViewBuilder var extra: () -> Extra

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

    var body: some View {
        // The header stays put; Default and the grid scroll when the popover is short (a row near
        // the top of the screen leaves little room above it), opening on the chosen icon.
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Back", systemImage: "chevron.backward", action: done)
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                Text("Change Icon").font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            extra()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Button { pick(nil) } label: {
                            HStack(spacing: 10) {
                                IconSquare(systemImage: defaultSymbol, color: defaultLook?.color ?? color, tint: defaultLook?.tint ?? tint,
                                           active: true, size: 32)
                                Text("Default").foregroundStyle(.primary)
                                Spacer()
                                if chosen == nil { Image(systemName: "checkmark").foregroundStyle(Theme.accent).fontWeight(.semibold) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen == nil ? .isSelected : [])
                        if groups.isEmpty {
                            grid(options)
                        } else {
                            ForEach(groups, id: \.title) { group in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(group.title)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .accessibilityAddTraits(.isHeader)
                                    grid(group.symbols)
                                }
                            }
                        }
                    }
                    // Room for the chosen icon's 2pt ring at the edges.
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    if let chosen { proxy.scrollTo(chosen, anchor: .center) }
                }
            }
            // Its content's height where the popover has room, never taller than this.
            .frame(maxHeight: 420)
        }
    }

    private func grid(_ symbols: [String]) -> some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(symbols, id: \.self) { symbol in
                Button { pick(symbol) } label: {
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(color)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            if chosen == symbol {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Theme.accent, lineWidth: 2)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .id(symbol)
                .accessibilityLabel(label(symbol))
                .accessibilityAddTraits(chosen == symbol ? .isSelected : [])
            }
        }
    }
}

extension Device {
    /// The popover's status line: "On · 60%", "Off", "2 of 3 On", or "No Response".
    var popoverStatus: String {
        guard let color = colorLabel, reachable, isOn else { return powerStatus }
        return "\(powerStatus) · \(color)"
    }

    private var powerStatus: String {
        guard reachable else { return String(localized: "No Response") }
        if channels.count > 1 {
            let on = channels.filter(\.isOn).count
            if on == 0 { return String(localized: "Off") }
            if on == channels.count {
                guard let brightest = channels.compactMap(\.level).max() else { return String(localized: "All On") }
                return String(localized: "All On · \(brightest)%")
            }
            return String(localized: "\(on) of \(channels.count) On")
        }
        guard isOn else { return String(localized: "Off") }
        if let level = channels.first?.level { return String(localized: "On · \(level)%") }
        return String(localized: "On")
    }
}
