import SwiftUI

// 31 - Combine a Wall Switch With Its Relay: the
// rows a device's popover adds under its divider (Relay › or Add Relay…, Automations ›, Show As ›),
// and the pages they open inside the same popover. The device is the wall switch: its own row
// writes only the switch, and the relay is set only from its page. Nothing on the card or in the
// popover marks the pair as combined.

/// A page a device's popover pushes (31).
enum DevicePage: String, Hashable, CaseIterable {
    case relay, addRelay, automations, usage, changes, addChange, showIn, suggest, kind, showAs

    /// `-sampleDevicePage <relay|addRelay|automations|usage|changes|addChange|showIn|suggest|kind|showAs>` with `-sampleHome` (debug): the
    /// first device popover that opens starts on that page, for screenshots.
    static var opensPage: DevicePage? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleDevicePage").flatMap(DevicePage.init(rawValue:))
        #else
        return nil
        #endif
    }
}

extension ShownAs {
    var title: LocalizedStringKey {
        switch self {
        case .light: "Light"
        case .fan: "Fan"
        case .powerSwitch: "Switch"
        }
    }

    var text: String {
        switch self {
        case .light: String(localized: "Light")
        case .fan: String(localized: "Fan")
        case .powerSwitch: String(localized: "Switch")
        }
    }

    var systemImage: String {
        switch self {
        case .light: "lightbulb.fill"
        case .fan: "fan.fill"
        case .powerSwitch: Device.switchSymbol
        }
    }

    /// Its kind's color, as on the card: gold, teal or the switch's blue.
    var color: Color {
        switch self {
        case .light: Theme.light
        case .fan: Theme.air
        case .powerSwitch: Theme.switchInk
        }
    }
}

extension LightRowPalette {
    /// A relay's own row on its page (31): neutral, since it isn't the device you use.
    static let relay = LightRowPalette(fill: Theme.field, squircle: Theme.field, glyph: .primary, accent: .primary)
}

/// Relay › (or Add Relay…), Automations ›, Usage › (P3), Changes › (F47) and Suggest Changes › (P4; all three Setup only)
/// and Show As ›, for the popover's settings list. Each row shows only where it applies, and none
/// without the room (`deviceRoom`).
struct DeviceSettingRows: View {
    let device: Device
    let open: (DevicePage) -> Void

    @Environment(\.deviceRoom) private var room

    var body: some View {
        if let room {
            if let relay = room.relay(of: device) {
                PopoverSettingRow(title: "Relay", systemImage: Device.relaySymbol, value: relay.plainState) { open(.relay) }
            } else if RoomArrangement.offersAddRelay(device, in: room.room, choices: room.choices) {
                PopoverSettingRow(title: "Add Relay…", systemImage: "plus.circle") { open(.addRelay) }
            }
            let count = room.automations(of: device).count
            PopoverSettingRow(title: "Automations", systemImage: "clock",
                              value: count == 0 ? String(localized: "None") : count.formatted()) { open(.automations) }
            if room.usage(of: device) != nil {
                PopoverSettingRow(title: "Usage", systemImage: "chart.bar") { open(.usage) }
            }
            if let device = room.markable(device) { MarkedChangesRow(device: device) { open(.changes) } }
            if let places = room.alsoShowIn(device) {
                PopoverSettingRow(title: "Also Show In", systemImage: "square.on.square", value: places.value) { open(.showIn) }
            }
            if room.suggestions(for: device) != nil {
                PopoverSettingRow(title: "Suggest Changes", systemImage: "sparkles") { open(.suggest) }
            }
            if let kind = room.pickableKind(of: device) {
                PopoverSettingRow(title: "Kind", systemImage: "lightbulb.2", value: kind.text) { open(.kind) }
            }
            if RoomArrangement.offersShowAs(device) {
                PopoverSettingRow(title: "Show As", systemImage: "square.on.circle",
                                  value: room.shownAsText(device)) { open(.showAs) }
            }
        }
    }
}

/// A popover that isn't a light's, fan's, purifier's, humidifier's or media's (a thermostat, a lock,
/// blind, garage door, outlet, vacuum or button; 31): its own content, then Automations › (and
/// Relay › and Show As › where they apply, as for an outlet) under a divider, in the same rows as
/// the other popovers, and the pages they open in place. The caller pads it with `popoverContent`,
/// unless it gives a `mainWidth`.
struct DevicePopoverPages<Content: View>: View {
    /// The device whose rows these are.
    enum Source {
        case device(Device)
        /// A fixture's or thermostat's service, by its ID (the same ID automations name).
        case service(id: String, name: String)
    }

    let source: Source
    /// Remove from Apple Home (item 4), the last row, under the device's own rows.
    var removal: AccessoryRemoval? = nil
    /// A narrow popover (24), padded here: this wide, and 380 while one of its pages is open.
    var mainWidth: CGFloat? = nil
    /// Change Icon › too, for an outlet (37) or a device shown as a Switch.
    var choosesIcon = false
    @ViewBuilder let content: Content

    @Environment(\.deviceRoom) private var room
    @State private var page = DevicePage.opensPage
    @State private var choosingIcon = false

    var body: some View {
        if let mainWidth {
            if room != nil, page != nil || choosingIcon {
                inside.popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else {
                // Scrolls only where it doesn't fit (large text, or a short screen).
                ScrollView { inside.popoverContent(width: mainWidth) }
                    .scrollBounceBehavior(.basedOnSize)
                    .presentationCompactAdaptation(.popover)
            }
        } else {
            inside
        }
    }

    @ViewBuilder private var inside: some View {
        if let room {
            let device = device(in: room)
            if let page {
                DevicePageView(device: device, page: page) { self.page = nil }
            } else if choosingIcon {
                LightIconPicker(device: device, plainOutlet: isService) { choosingIcon = false }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    content
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        DeviceSettingRows(device: device) { page = $0 }
                        if choosesIcon {
                            PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3") { choosingIcon = true }
                        }
                        if let removal { AccessoryRemovalRow(accessory: removal) }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                content
                if let removal { AccessoryRemovalRow(accessory: removal) }
            }
        }
    }

    private var isService: Bool {
        if case .service = source { true } else { false }
    }

    private func device(in room: DeviceRoomContext) -> Device {
        switch source {
        case .device(let device): device
        case .service(let id, let name): room.device(service: id, name: name)
        }
    }
}

/// One of the device's pages.
struct DevicePageView: View {
    let device: Device
    let page: DevicePage
    let back: () -> Void

    @Environment(\.deviceRoom) private var room

    var body: some View {
        Group {
            if let room {
                switch page {
                case .relay:
                    if let relay = room.relay(of: device) {
                        RelayPage(device: device, relay: relay, room: room, back: back)
                    } else {
                        // Removed (or gone from the room): back to the popover.
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .addRelay:
                    AddRelayPage(device: device, room: room, back: back)
                case .automations:
                    DeviceAutomationsPage(automations: room.automations(of: device), back: back)
                case .usage:
                    if let subject = room.usage(of: device) {
                        DeviceUsagePage(subject: subject, back: back)
                    } else {
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .changes, .addChange:
                    if let own = room.markable(device) {
                        MarkedChangesPage(device: own, alike: room.alike, isAdding: page == .addChange, back: back)
                    } else {
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .showIn:
                    if let places = room.alsoShowIn(device) {
                        AlsoShowInPage(places: places, back: back)
                    } else {
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .suggest:
                    if let request = room.suggestions(for: device) {
                        SuggestionPage(request: request, place: .popover, close: back)
                    } else {
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .kind:
                    if let kind = room.pickableKind(of: device) {
                        LightKindPage(kind: kind, room: room, morningNote: { room.morningNote(for: device) }, back: back)
                    } else {
                        Color.clear.frame(height: 0).onAppear(perform: back)
                    }
                case .showAs:
                    ShowAsPage(device: device, room: room, back: back)
                }
            } else {
                Color.clear.frame(height: 0).onAppear(perform: back)
            }
        }
        // Changes scrolls in the height there is (F47).
        .fixedSize(horizontal: false, vertical: page != .changes && page != .addChange)
    }
}

/// The relay's page: its own power row (it sets the relay directly, for when the switch stops
/// responding), the automations that use it, and Remove Relay, which brings back its own row as it
/// was. Its row shows the relay's plain state, with no warning when it disagrees with the switch
/// (the hub's rule may lag a second).
private struct RelayPage: View {
    let device: Device
    let relay: Device
    let room: DeviceRoomContext
    let back: () -> Void

    @State private var pendingOn: Bool?

    var body: some View {
        let automations = DeviceAutomations.using(Set(relay.channels.map(\.id)), in: room.room)
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Relay", back: back)
            LightRowControl(name: relay.name, symbol: Device.relaySymbol, isOn: pendingOn ?? relay.isOn, level: nil,
                            problem: relay.reachable ? nil : String(localized: "No Response"),
                            setPower: setPower, palette: .relay)
                .onChange(of: relay.isOn) { pendingOn = nil }
            Text("Sets the relay directly.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !automations.isEmpty {
                Text("Automations")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
                DeviceAutomationRows(automations: automations)
            }
            Divider()
            Button(role: .destructive) {
                guard let switchID = device.channels.first?.id else { return }
                room.setRelay(nil, switchID)
                back()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "minus.circle")
                        .font(.body.weight(.medium))
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text("Remove Relay")
                    Spacer(minLength: 8)
                }
                .foregroundStyle(Theme.over)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    /// Writes only the relay.
    private func setPower(_ on: Bool) {
        pendingOn = on
        Task {
            await room.write(DeviceWrites.power(on, relay.channels))
            pendingOn = nil
        }
    }
}

/// Add Relay…: the room's other on/off channels that aren't a relay yet, each with its accessory's
/// name; picking one makes it this switch's relay.
private struct AddRelayPage: View {
    let device: Device
    let room: DeviceRoomContext
    let back: () -> Void

    var body: some View {
        let candidates = RoomArrangement.relayCandidates(for: device, in: room.room, choices: room.choices)
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Add Relay", back: back)
            Text("Pick the relay this switch turns on.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if candidates.isEmpty {
                Text("No other on/off device in this room.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(candidates) { candidate in
                            row(candidate)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 420)
            }
        }
    }

    private func row(_ candidate: RelayCandidate) -> some View {
        Button {
            guard let switchID = device.channels.first?.id else { return }
            room.setRelay(candidate.channel.id, switchID)
            back()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Device.relaySymbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.channel.name).foregroundStyle(.primary)
                    Text(subtitle(candidate))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// "Dual Relay · On": the accessory's name and the channel's state.
    private func subtitle(_ candidate: RelayCandidate) -> String {
        let state = !candidate.reachable ? String(localized: "No Response")
            : candidate.channel.isOn ? String(localized: "On") : String(localized: "Off")
        return candidate.accessoryName + " · " + state
    }
}

/// Show As: Light (or Outlet), Fan or Switch, the current one checked. The device moves to that card at once.
private struct ShowAsPage: View {
    let device: Device
    let room: DeviceRoomContext
    let back: () -> Void

    var body: some View {
        let current = device.channels.first.map { RoomArrangement.shownAs($0, room.choices) }
        // Shown as neither a fan nor a switch, an outlet outside the room's lights is an outlet (24).
        let outlet = room.isPlainOutlet(device)
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Show As", back: back)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ShownAs.allCases, id: \.self) { choice in
                    Button {
                        guard let channelID = device.channels.first?.id, choice != current else { return back() }
                        room.setShownAs(channelID, choice)
                        back()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: outlet && choice == .light ? Device.outletSymbol : choice.systemImage)
                                .font(.body.weight(.medium))
                                .foregroundStyle(outlet && choice == .light ? Theme.accent : choice.color)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            Text(outlet && choice == .light ? "Outlet" : choice.title).foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if choice == current {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Theme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(choice == current ? .isSelected : [])
                }
            }
        }
    }
}

/// A light's kind: what someone picked, else what the rule says (F41, U8).
struct LightKindChoice: Equatable {
    /// As `StandardRoomChoices.lightRoles` names it.
    var light: String
    var picked: LightRole?
    var automatic: LightRole
    /// Why, where it's something about the light itself (F42, A2).
    var why: String?

    var text: String { picked?.name ?? automaticText }
    var automaticText: String { String(localized: "Automatic (\(automatic.name))") }
    /// Leave Out is only for the automations' own row, so it's here only while it's picked.
    /// What it is now.
    var role: LightRole { picked ?? automatic }
    var options: [LightRole?] { [nil, .main, .secondary, .nightLight] + (picked == .leftOut ? [.leftOut] : []) }
}

/// Kind: Automatic, Main, Accent or Night Light, the current one checked. Home Usage and the room's automations
/// go by it.
private struct LightKindPage: View {
    let kind: LightKindChoice
    let room: DeviceRoomContext
    /// What the Good Morning scene leaves out, for a night light (F3k, L6).
    let morningNote: () -> MorningNote?
    let back: () -> Void

    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @State private var note: MorningNote?
    @State private var editor: SceneEditorModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Kind", back: back)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(kind.options, id: \.self) { option in
                    Button {
                        if option != kind.picked { StandardSetStore.shared.setLightRole(option, of: kind.light, in: room.room.id) }
                        back()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: LightRole.symbol(option))
                                .font(.body.weight(.medium))
                                .foregroundStyle(option == nil ? Theme.accent : Theme.light)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option?.name ?? kind.automaticText).foregroundStyle(.primary)
                                if option == nil, let why = kind.why {
                                    Text(why).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                            if option == kind.picked {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Theme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option == kind.picked ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Main lights are for when it’s dark. Accent lights can be on at any time. Home Usage counts them apart.")
                Text("A night light comes on with the bedtime scene, goes off in the morning, and never comes on as someone comes in.")
                if let note, let store = room.store() {
                    MorningNoteView(note: note) { request throws(SceneEditorModel.Unavailable) in
                        editor = try .open(request, store: store, vocabulary: room.vocabulary, room: room.room, usage: usage)
                    }
                    .foregroundStyle(.primary)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: readNote)
        .sheet(item: $editor, onDismiss: readNote) { editor in
            if let store = room.store() {
                SceneEditor(model: editor, room: room.room, store: store, vocabulary: room.vocabulary, isVacuum: { room.choices.isVacuum($0) })
            }
        }
    }

    private func readNote() { note = kind.role == .nightLight ? morningNote() : nil }
}

extension LightRole {
    /// Nil is Automatic.
    static func symbol(_ option: LightRole?) -> String {
        switch option {
        case nil: "wand.and.sparkles"
        case .main: "lightbulb.fill"
        case .secondary: "lightbulb.2.fill"
        case .nightLight: "moon.fill"
        case .leftOut: "lightbulb.slash.fill"
        }
    }
}

extension Device {
    /// "On", "Off" or "No Response": a relay's plain state (31).
    var plainState: String {
        guard reachable else { return String(localized: "No Response") }
        return isOn ? String(localized: "On") : String(localized: "Off")
    }
}

// MARK: Rows in a popover

/// A device's own row in its popover (31): a switch with a relay, shown as a light. It writes only
/// the device's own channel, never its relay.
struct DeviceMainRow: View {
    let device: Device
    let write: ([ChannelWrite]) async -> Void

    @State private var pendingOn: Bool?

    var body: some View {
        let channel = device.channels.first
        LightRowControl(name: device.name, symbol: device.icon, isOn: pendingOn ?? device.isOn, level: channel?.level,
                        problem: device.reachable ? nil : String(localized: "No Response"),
                        setPower: { send(on: $0, level: nil) },
                        setLevel: channel?.level == nil ? nil : { send(on: true, level: $0) },
                        tint: device.kind == .light ? device.lightTint : nil)
            .onChange(of: device.isOn) { pendingOn = nil }
    }

    private func send(on: Bool, level: Int?) {
        pendingOn = on
        let requests = level == nil ? DeviceWrites.power(on, device.channels)
            : device.channels.map { ChannelWrite(channelID: $0.id, on: on, level: level) }
        Task {
            await write(requests)
            pendingOn = nil
        }
    }
}

/// A light group's popover rows (31, A5): the group's row, which sets every member and keeps their
/// relative levels, then "Lights" with each member's own smaller row, as the humidifier's night
/// light, so one lamp can be set alone. Each member's row writes only that member.
struct GroupPopoverRows: View {
    let group: Device
    let write: ([ChannelWrite]) async -> Void

    @State private var pendingOn: [String: Bool] = [:]
    @State private var ratios: [String: Double]?
    @State private var preview: Int?

    private var members: [Channel] { group.channels }
    private var dimmable: Bool { members.contains { $0.level != nil } }
    private var problem: String? { group.reachable ? nil : String(localized: "No Response") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            groupRow
            Text("Lights")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
            ForEach(members) { member in
                memberRow(member)
            }
        }
        .onChange(of: members) { pendingOn = [:] }
    }

    private var groupRow: some View {
        let isOn = members.contains { pendingOn[$0.id] ?? $0.isOn }
        let level: Int? = dimmable ? (LightLevels.groupLevel(members) ?? members.compactMap(\.level).max() ?? 100) : nil
        return LightRowControl(name: group.name, symbol: group.icon, isOn: isOn, level: level, problem: problem,
                               setPower: { setPower($0, for: members) },
                               setLevel: dimmable ? { setGroupLevel($0) } : nil,
                               previewLevel: { value in
                                   if value != nil, ratios == nil { ratios = LightLevels.ratios(members) }
                                   preview = value
                               }, tint: group.lightTint)
    }

    private func memberRow(_ member: Channel) -> some View {
        let previewed = preview.flatMap { level in ratios?[member.id].map { RoomLightsLogic.scaledLevel(level, $0) } }
        let light = Device.groupMember(member, reachable: group.reachable)
        return LightRowControl(name: member.name, symbol: light.icon,
                               isOn: previewed != nil || (pendingOn[member.id] ?? member.isOn),
                               level: member.level.map { previewed ?? $0 }, size: .member, problem: problem,
                               setPower: { setPower($0, for: [member]) },
                               setLevel: member.level == nil ? nil : { level in
                                   Task { await write([ChannelWrite(channelID: member.id, on: true, level: level)]) }
                               }, tint: member.lightTint)
    }

    private func setPower(_ on: Bool, for channels: [Channel]) {
        for channel in channels { pendingOn[channel.id] = on }
        let requests = DeviceWrites.power(on, channels)
        Task {
            await write(requests)
            for channel in channels { pendingOn[channel.id] = nil }
        }
    }

    private func setGroupLevel(_ level: Int) {
        let shares = ratios ?? LightLevels.ratios(members)
        ratios = nil
        let requests = LightLevels.groupWrites(shares, to: level)
        Task { await write(requests) }
    }
}
