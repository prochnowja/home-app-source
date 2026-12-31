import SwiftUI

/// The same popover opens from the room's round shortcut and its compact detail row.
struct RoomFixtureControl: View {
    let fixture: RoomFixture
    let store: any HomeStore
    var shortcut = false

    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .body) private var diameter = 58.0
    /// A slide's popover with every row, its arrow and margins; more only covers a little more of the icon.
    @ScaledMetric(relativeTo: .body) private var slideHeight = 620.0
    /// A plug's has one row more, Change Icon (37).
    @ScaledMetric(relativeTo: .body) private var plugHeight = 664.0
    /// The vacuum's popover, the same way (26).
    @ScaledMetric(relativeTo: .body) private var vacuumHeight = 470.0
    @State private var showing = false
    /// Kept here, so the row says what its popover last read (26).
    @State private var vacuum = VacuumControls()
    /// Kept here, so a slide that fails after the popover closed still shows when it opens again (24).
    @State private var writer = SlideWriter()
    /// Kept here, so a key's automation that fails after the popover closed still shows (27).
    @State private var runner = RemoteRunner()
    /// A key and the space under it, and a remote's popover around them, with its arrow and margins (27).
    @ScaledMetric(relativeTo: .body) private var keyHeight = 72.0
    @ScaledMetric(relativeTo: .body) private var remoteHeight = 150.0

    /// What the squircle and row show: as the popover does, without a late report of the old state (24c).
    private var shown: RoomFixture { writer.shown(fixture) }

    var body: some View {
        Button(action: open) {
            if shortcut {
                let size = min(diameter, 74)
                Image(systemName: shown.symbol)
                    .font(.system(size: size * 0.39, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .frame(width: size, height: size)
                    .background(iconBackground, in: RoomShortcutShape())
                    .contentShape(RoomShortcutShape())
            } else {
                HStack(spacing: 10) {
                    IconSquare(systemImage: shown.symbol, color: iconColor, tint: iconBackground,
                               active: shown.isActive || shown.obstructed)
                    Text(fixture.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if let status {
                        Text(status).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
        }
        // A hold opens it while the finger is still down, like every other squircle (24c).
        .buttonStyle(RoomShortcutStyle(showDetails: open))
        // 35b: a plain lock's squircle and row open or close the shackle when the lock moves.
        .lockGlyphTransition(fixture.kind == .lock ? shown : nil)
        .accessibilityRepresentation {
            Button(fixture.name, action: open)
                .accessibilityValue(status ?? "")
                .accessibilityHint("Shows accessory details")
        }
        .onChange(of: fixture.state) { _, state in writer.reported(state, kind: fixture.kind) }
        .fittedPopover(isPresented: $showing, height: fittedHeight) {
            if slides {
                SlidePopover(fixture: fixture, writer: writer, removal: removal) { target in
                    await store.updateFixture(fixture.id, target: target)
                }
            } else if fixture.kind == .shade {
                ShadePopover(fixture: fixture, store: store, removal: removal,
                             opensWarning: SampleHomeStore.ShadeState.openWarning)
            } else if fixture.kind == .vacuum {
                VacuumPopover(fixture: fixture, controls: vacuum, store: store, removal: removal,
                              opensWarning: SampleHomeStore.VacuumSample.openWarning)
            } else if isRemote {
                RemotePopover(fixture: fixture, store: store, runner: runner) { showing = false }
            } else {
                controlPopover
            }
        }
        .onAppear {
            // `-sampleShade <state>` (debug): the sample shade's popover opens.
            if fixture.kind == .shade, SampleHomeStore.ShadeState.chosen != nil { showing = true }
        }
        .task {
            // `-sampleSlide <device>` (24) `-sampleVacuum <state>` (26) and `-sampleRemote <device>` (27): that device's popover opens,
            // after `-sampleScrollHold`'s scroll.
            guard SampleHomeStore.SlideSample.opens(fixture.id) || SampleHomeStore.VacuumSample.opens(fixture.id)
                || SampleHomeStore.RemoteSample.opens(fixture.id) else { return }
            if ProcessInfo.processInfo.arguments.contains("-sampleScrollHold") { try? await Task.sleep(for: .seconds(8)) }
            if !Task.isCancelled { open() }
        }
    }

    private func open() {
        if fixture.kind == .vacuum, !showing { vacuum.open() }
        showing = true
    }

    /// Nil opens a plain popover.
    private var fittedHeight: CGFloat? {
        if isRemote { return min(remoteHeight + keyHeight * CGFloat(max(fixture.buttonCount, 2)), 700) }
        if fixture.kind == .outlet { return min(plugHeight, 700) }
        return slides ? min(slideHeight, 700) : fixture.kind == .vacuum ? min(vacuumHeight, 700) : nil
    }

    /// A device with buttons to show as keys (27).
    private var isRemote: Bool { fixture.kind == .button && fixture.buttonCount > 0 }

    /// The garage door, a lock and an outlet have the slide (24).
    private var slides: Bool { [.garageDoor, .lock, .outlet].contains(fixture.kind) }

    /// A programmable switch without keys to press; a shade has its own (25), and so do the slides
    /// (24), a vacuum (26) and a remote (27).
    private var controlPopover: some View {
        // Automations › under its controls (31).
        DevicePopoverPages(source: .service(id: fixture.id, name: fixture.name), removal: removal) {
            VStack(alignment: .leading, spacing: 12) {
                // The same header as a light's popover (12d).
                AccessoryPopoverHeader(name: fixture.name, systemImage: fixture.symbol, color: iconColor, tint: iconBackground,
                                       active: fixture.isActive || fixture.obstructed, status: status ?? "")
                if fixture.kind == .button, fixture.reachable {
                    Button("Set Up in Home") { openURL(HomeLinks.homeApp) }
                } else if !fixture.reachable && fixture.kind != .contact {
                    Button("Show in Home") { openURL(HomeLinks.homeApp) }
                }
            }
        }
        .popoverContent()
    }

    /// Remove from Apple Home (item 4): a vacuum by its accessory, anything else by its service.
    private var removal: AccessoryRemoval? {
        store.accessoryRemoval(for: fixture.kind == .vacuum ? .accessory(fixture.id) : .service(fixture.id))
    }

    private var status: String? {
        if fixture.kind == .vacuum, let state = vacuum.status?.state { return state.label }
        return shown.status
    }

    private var iconColor: Color {
        if fixture.obstructed && fixture.reachable { return Theme.warning }
        return shown.isActive ? Theme.accent : .secondary
    }

    private var iconBackground: Color {
        if fixture.obstructed && fixture.reachable { return Theme.warningBackground }
        return shown.isActive ? Theme.accent.opacity(0.14) : Theme.off
    }
}

extension RoomFixture {
    /// Its squircle's and row's symbol: a plug's chosen icon (37), else its kind's.
    var symbol: String {
        switch kind {
        case .shade: "blinds.horizontal.closed"
        case .garageDoor: "door.garage.closed"
        case .lock: state == 0 && reachable ? "lock.open.fill" : "lock.fill"
        case .outlet: LightIcons.shared.symbol(outlet: id)
        case .contact: "sensor.fill"
        case .button: buttonCount > 1 ? "av.remote.fill" : buttonCount == 1 ? "button.programmable" : "switch.programmable"
        case .vacuum: "robotic.vacuum.fill"
        }
    }
}

private extension RoomFixture {
    var isActive: Bool {
        guard reachable, let state else { return false }
        switch kind {
        case .shade, .outlet, .contact: return state > 0
        case .garageDoor: return state != 1
        case .lock: return state == 0
        case .button, .vacuum: return false
        }
    }

    var status: String? {
        if kind == .vacuum { return nil }
        guard reachable else { return String(localized: "No Response") }
        if obstructed { return String(localized: "Obstructed") }
        if kind == .button { return String(localized: "Programmable Button") }
        switch (kind, state) {
        case (.shade, let position?): return position.formatted(.percent.scale(1))
        case (.garageDoor, 0), (.contact, 1): return String(localized: "Open")
        case (.garageDoor, 1), (.contact, 0): return String(localized: "Closed")
        case (.garageDoor, 2): return String(localized: "Opening")
        case (.garageDoor, 3): return String(localized: "Closing")
        case (.garageDoor, 4): return String(localized: "Stopped")
        case (.lock, 0): return String(localized: "Unlocked")
        case (.lock, 1): return String(localized: "Locked")
        case (.lock, 2): return String(localized: "Jammed")
        case (.outlet, 0): return String(localized: "Off")
        case (.outlet, 1): return String(localized: "On")
        default: return String(localized: "Unknown")
        }
    }
}

private extension RoomFixture.Vacuum.State {
    var label: String {
        switch self {
        case .stopped: String(localized: "Stopped")
        case .running: String(localized: "Running")
        case .paused: String(localized: "Paused")
        case .error: String(localized: "Error")
        case .seekingCharger: String(localized: "Returning to Dock")
        case .charging: String(localized: "Charging")
        case .docked: String(localized: "Docked")
        }
    }
}

struct RoomCleaningScenesShortcut: View {
    let scenes: [RoomScene]
    let store: any HomeStore

    @ScaledMetric(relativeTo: .body) private var diameter = 58.0
    @State private var showing = false
    @State private var running = false
    @State private var failed = false

    var body: some View {
        Button(action: open) {
            let size = min(diameter, 74)
            Image(systemName: RoomScene.defaultSymbol)
                .font(.system(size: size * 0.39, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Theme.off, in: RoomShortcutShape())
                .contentShape(RoomShortcutShape())
        }
        .buttonStyle(RoomShortcutStyle(showDetails: open))
        .accessibilityRepresentation { Button("Cleaning Scenes", action: open) }
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Cleaning Scenes").font(.headline)
                ForEach(scenes) { scene in
                    Button(AccentNames.shown(scene.name)) {
                        running = true
                        failed = false
                        Task {
                            failed = !(await store.run(scene))
                            running = false
                        }
                    }
                    .disabled(running)
                }
                if failed { Text("Couldn’t Run Scene").foregroundStyle(Theme.warning) }
            }
            .popoverContent()
        }
    }

    private func open() { showing = true }
}

struct RoomFixtureCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardHeader(title: title, systemImage: "switch.2", color: Theme.accent,
                       tint: Theme.accent.opacity(0.14), active: true)
                .padding(.bottom, 4)
            content
        }
        .padding(12)
        .groupCard()
    }
}
