import SwiftUI

// 27 - Button and Remote Popovers: the
// name, a warning icon only while something is wrong, a key per button in the garage door's gray
// track, and beside each key a ••• with what its presses do.

/// What a remote's ••• or a scene's page asks of the room's Automations list.
enum AutomationRequest: Hashable, Sendable {
    /// Open this automation, by its trigger's ID.
    case open(String)
    /// Start a draft with this button and press as its When. Nothing is saved.
    case add(buttonID: String, press: AutomationDraft.ButtonPress)
    /// Offer to run this scene at a set time, from when it's usually run (F3.34).
    case setTime(sceneID: String, usual: TimeOfDay?)
    /// The same for the bedroom's Good Morning scene.
    case morningTime(sceneID: String)
}

/// Takes a request to the room's builder (27): in place on the room's own view, or going to the
/// room first from Rooms. Nil where there's no builder to go to (Unassigned Devices).
struct RequestAutomation: Sendable {
    /// Off while the builder is busy, as its rows are.
    var isEnabled = true
    var perform: @MainActor @Sendable (AutomationRequest) -> Void
}

extension EnvironmentValues {
    @Entry var requestAutomation: RequestAutomation? = nil
}

struct RemotePopover: View {
    static let width: CGFloat = 208

    let fixture: RoomFixture
    let store: any HomeStore
    let runner: RemoteRunner
    /// Closes this popover and anything open over it.
    let close: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    /// The button whose ••• is open.
    @State private var settings: String?

    var body: some View {
        let large = typeSize.isAccessibilitySize
        // Scrolls only where it doesn't fit (many buttons, large text, or a short screen).
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(large: large)
                if let room = store.room {
                    keys(Remote(fixture: fixture, room: room), large: large)
                }
            }
            // The largest text needs the room.
            .popoverContent(width: large ? 380 : Self.width)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationCompactAdaptation(.popover)
        .sensoryFeedback(.impact(weight: .medium), trigger: runner.runs)
        #if DEBUG
        .task { await openForScreenshot() }
        #endif
    }

    @ViewBuilder private func header(large: Bool) -> some View {
        let title = Text(fixture.name)
            .font(.title3.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        let warnings = AccessoryWarnings(warnings: warnings, opens: SampleHomeStore.RemoteSample.openWarning)
        if large {
            VStack(alignment: .leading, spacing: 4) {
                warnings.frame(maxWidth: .infinity, alignment: .trailing)
                title
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                title.frame(minHeight: 32)
                Spacer(minLength: 0)
                warnings.padding(.bottom, -6)
            }
        }
    }

    private var warnings: [AccessoryWarning] {
        var warnings: [AccessoryWarning] = []
        if fixture.lowBattery { warnings.append(.lowBattery(level: fixture.battery)) }
        if !fixture.reachable {
            warnings.append(AccessoryWarning(kind: .noResponse, title: String(localized: "No Response"),
                                             detail: String(localized: "It may be out of range or out of power. The keys here still work.")))
        }
        if let failure = runner.failure { warnings.append(failure.warning) }
        return warnings
    }

    private func keys(_ remote: Remote, large: Bool) -> some View {
        let parts = RoomParts.now(store.room, usage)
        return VStack(spacing: 6) {
            ForEach(remote.keys) { key in
                HStack(spacing: large ? 8 : 0) {
                    RemoteKeyButton(key: key, part: key.face.flatMap(parts.part), isSingle: remote.isSingle, isLit: runner.lit.contains(key.id)) { press in
                        runner.press(press, on: key) { await store.runAutomation(triggerID: $0) }
                    }
                    .frame(maxWidth: large ? .infinity : 104)
                    .padding(.horizontal, 6)
                    if !large { Spacer(minLength: 0) }
                    settingsButton(key, isSingle: remote.isSingle)
                }
            }
        }
        .padding(.vertical, 6)
        .background(alignment: .leading) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Theme.off)
                .frame(maxWidth: large ? .infinity : 116)
                .padding(.trailing, large ? 52 : 0)
        }
        // The dots, not their larger tap areas, sit at the popover's edge.
        .padding(.trailing, -14)
    }

    private func settingsButton(_ key: RemoteKey, isSingle: Bool) -> some View {
        let isOpen = settings == key.id
        return Button { settings = key.id } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(isOpen ? AnyShapeStyle(Theme.switchInk) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 32)
                .background(isOpen ? Theme.switchFill : .clear, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSingle ? Text("Settings") : Text("\(key.name) Settings"))
        .popover(isPresented: Binding(get: { settings == key.id }, set: { if !$0, settings == key.id { settings = nil } })) {
            RemoteKeySettings(key: key) {
                settings = nil
                close()
            }
        }
    }

    #if DEBUG
    /// `-sampleRemoteButton <1-4>` opens that button's •••, and `-sampleRemoteState failed` presses
    /// the first key that presses, which the sample home refuses.
    private func openForScreenshot() async {
        guard SampleHomeStore.RemoteSample.opens(fixture.id), let room = store.room else { return }
        let keys = Remote(fixture: fixture, room: room).keys
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        if SampleHomeStore.RemoteSample.fails(fixture.id), runner.failure == nil, let key = keys.first(where: { $0.state == .live }),
           let press = key.live.first {
            runner.press(press, on: key) { await store.runAutomation(triggerID: $0) }
        }
        if let number = SampleHomeStore.RemoteSample.openButton, keys.indices.contains(number - 1) { settings = keys[number - 1].id }
    }
    #endif
}

/// One key: its automation's icon and name. It sinks when touched; one that runs nothing is flat in
/// the track and doesn't press.
private struct RemoteKeyButton: View {
    let key: RemoteKey
    /// What its automation is for in the room (F3g, S11).
    let part: RoomPart?
    let isSingle: Bool
    let isLit: Bool
    let fire: RemoteKeyPress.Fire

    @State private var press = RemoteKeyPress()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let live = key.state == .live
        Button {
            press.tap(waits: !key.runs(.double).isEmpty, fire)
        } label: {
            face
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: isSingle ? 98 : 66)
        }
        .buttonStyle(RemoteKeyStyle(isFlat: !live, held: press.held) { down in
            if down { press.down(fire) } else { press.up(fire) }
        })
        .disabled(!live)
        .onChange(of: live) { _, live in if !live { press.stopHolding() } }
        .onDisappear { press.stopHolding() }
        .accessibilityRepresentation {
            Button { if !key.runs(.single).isEmpty { fire(.single) } } label: { Text(spoken) }
                .accessibilityValue(value)
                .disabled(!live)
                .accessibilityActions {
                    ForEach(key.live, id: \.self) { press in
                        Button(press.title) { fire(press) }
                    }
                }
        }
    }

    private var spoken: String {
        [key.name, key.face?.name ?? String(localized: "Not Set Up")].joined(separator: ", ")
    }

    private var value: Text {
        switch key.state {
        case .off: Text("Off")
        case .cannotRun: Text("Can’t run from here")
        case .notSetUp, .live: Text(verbatim: "")
        }
    }

    private var face: some View {
        let live = key.state == .live
        return VStack(spacing: 4) {
            if let automation = key.face {
                Image(systemName: AutomationIcons.shared.symbol(for: automation, part: part))
                    .font(.system(size: isSingle ? 27 : 20, weight: .semibold))
                    .foregroundStyle(isLit ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                    .opacity(live ? 1 : 0.7)
                    .frame(height: isSingle ? 32 : 24)
                    .animation(.easeOut(duration: 0.2), value: isLit)
                VStack(spacing: 0) {
                    name(AccentNames.shown(automation.name))
                    if key.state == .off { name(String(localized: "Off")) }
                }
            } else {
                name(String(localized: "Not Set Up"))
            }
        }
        .foregroundStyle(live ? .primary : .secondary)
    }

    /// Up to two lines, a little smaller where a long name needs it; at the largest sizes as many as it takes.
    private func name(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.75)
            .padding(.horizontal, 6)
    }
}

private struct RemoteKeyStyle: ButtonStyle {
    let isFlat: Bool
    /// A hold already ran, so the key is back up under the finger.
    let held: Bool
    let pressed: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed && !held && !isFlat
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let shadow = colorScheme == .dark ? 0.4 : 0.06
        configuration.label
            .background {
                if !isFlat {
                    shape.fill(Theme.surface)
                        .overlay { shape.strokeBorder(Theme.cardEdge, lineWidth: 0.5).opacity(down ? 1 : 0) }
                        .shadow(color: .black.opacity(down ? 0 : shadow), radius: 1, y: 1)
                        .shadow(color: .black.opacity(down ? 0 : shadow), radius: 5, y: 3)
                }
            }
            .contentShape(shape)
            .scaleEffect(down && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : down ? .easeOut(duration: 0.06) : .spring(duration: 0.3, bounce: 0.4), value: down)
            .onChange(of: configuration.isPressed) { _, isPressed in pressed(isPressed) }
    }
}

/// A button's •••: each press it supports, with its automations and their switches, or Add.
private struct RemoteKeySettings: View {
    let key: RemoteKey
    let close: () -> Void

    @Environment(\.deviceRoom) private var room
    @Environment(\.requestAutomation) private var request
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let large = typeSize.isAccessibilitySize
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(key.settingsTitle)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider().overlay(Theme.rowDivider) }
                    Group {
                        if let automation = row.automation {
                            self.automation(automation, press: row.press)
                        } else {
                            free(row.press)
                        }
                    }
                    .frame(minHeight: 56)
                }
            }
            .popoverContent(width: large ? 340 : 252, padding: 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationCompactAdaptation(.popover)
    }

    private struct Row: Identifiable {
        let press: AutomationDraft.ButtonPress
        let automation: RoomAutomation?
        var id: String { "\(press.rawValue) \(automation?.id ?? "")" }
    }

    private var rows: [Row] {
        key.supported.flatMap { press in
            let automations = key.automations(press)
            return automations.isEmpty ? [Row(press: press, automation: nil)] : automations.map { Row(press: press, automation: $0) }
        }
    }

    private func automation(_ automation: RoomAutomation, press: AutomationDraft.ButtonPress) -> some View {
        // One that only acts in other rooms has nothing to open here, as on a device's Automations page.
        let opens = request != nil && automation.draft != nil
        return HStack(spacing: 8) {
            Button { ask(.open(automation.id)) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(press.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Text(AccentNames.shown(automation.name))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if opens {
                            Image(systemName: "chevron.forward")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    ForEach(DeviceAutomations.lines(note(automation), automation), id: \.self) { line in
                        Text(line)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!opens || request?.isEnabled == false)
            .accessibilityHint(opens ? Text("Opens it in the draft card") : Text(verbatim: ""))
            DeviceSwitch(label: AccentNames.shown(automation.name), isOn: automation.isEnabled, color: Theme.good) { on in
                await room?.setEnabled(on, automation.id)
            }
            .labelsHidden()
            .disabled(room == nil)
        }
    }

    private func note(_ automation: RoomAutomation) -> String? {
        guard let start = automation.buttonStart else { return nil }
        if !start.canRun { return String(localized: "Can’t run from here") }
        return start.turnsOffAfter ? String(localized: "Won’t turn off by itself from here") : nil
    }

    private func free(_ press: AutomationDraft.ButtonPress) -> some View {
        HStack(spacing: 8) {
            Text(press.title).font(.subheadline)
            Spacer(minLength: 0)
            if let request {
                Button("Add") { ask(.add(buttonID: key.id, press: press)) }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(.rect)
                    .disabled(!request.isEnabled)
                    .accessibilityLabel(Text("Add \(press.title)"))
            } else {
                Text("Not Set Up").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func ask(_ wanted: AutomationRequest) {
        guard let request, request.isEnabled else { return }
        close()
        request.perform(wanted)
    }
}

extension AutomationDraft.ButtonPress {
    var title: String {
        switch self {
        case .single: String(localized: "Single Press")
        case .double: String(localized: "Double Press")
        case .long: String(localized: "Long Press")
        }
    }
}
