import SwiftData
import SwiftUI

// 26 - Robot Vacuum Popover: the name and
// state, warning icons at the top right only while something is wrong, the cleaning type beside one
// button for the whole run, the rooms on one line, then the same rows as every device's popover.

struct VacuumPopover: View {
    static let width: CGFloat = 380
    static let padding: CGFloat = 24
    static let tileHeight: CGFloat = 96
    /// What isn't blue: `Theme.off`'s gray in light mode, and lighter than it in dark, where that
    /// is the popover's own color and a room would lose its shape.
    static let quiet = Color.primary.opacity(0.08)

    let fixture: RoomFixture
    let controls: VacuumControls
    let store: any HomeStore
    var removal: AccessoryRemoval?
    /// Opens a warning's popover by itself, for screenshots and tests.
    var opensWarning: AccessoryWarning.Kind?

    @Environment(\.openURL) private var openURL
    @Environment(\.modelContext) private var context
    @Environment(\.vacuumHome) private var home
    @Query private var mappings: [RoomCleaningMapping]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Scrolls only where it doesn't fit (large text, or a short screen).
        ScrollView {
            DevicePopoverPages(source: .service(id: fixture.id, name: fixture.name), removal: removal) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let button = controls.button {
                        // Above the header, so the hold's small popover covers it.
                        tiles(button).zIndex(1)
                        rooms
                    } else if !controls.checked {
                        ProgressView("Checking Vacuum")
                            .frame(maxWidth: .infinity, minHeight: Self.tileHeight)
                    } else if controls.warnings.isEmpty {
                        // It answers, but takes no command now.
                        Button("Show in Home") { openURL(HomeLinks.homeApp) }
                    }
                }
                .padding(.bottom, 4)
            }
            .popoverContent(width: Self.width, padding: Self.padding)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationCompactAdaptation(.popover)
        .task { await controls.watch(fixture.id, store: store) }
        .task { await failForScreenshot() }
    }

    // MARK: The header

    @ViewBuilder private var header: some View {
        let state = controls.status?.state
        let failing = state == .error
        let icon = IconSquare(systemImage: "robotic.vacuum.fill", color: failing ? Theme.warning : Theme.switchInk,
                              tint: failing ? Theme.warningBackground : Theme.switchFill, active: failing || state == .running, size: 48)
        let title = AccessoryPopoverTitle(name: fixture.name, status: VacuumLogic.status(controls.status), large: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        let warnings = AccessoryWarnings(warnings: controls.warnings, opens: opensWarning)
        if typeSize.isAccessibilitySize {
            // The name needs the whole width.
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    icon
                    Spacer(minLength: 0)
                    warnings
                }
                title
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                HStack(spacing: 14) {
                    icon
                    title
                }
                Spacer(minLength: 0)
                warnings
            }
        }
    }

    // MARK: The buttons

    private func tiles(_ button: VacuumButton) -> some View {
        // Side by side; the largest text needs a line each.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            if let type = controls.type {
                Button { controls.nextType(fixture.id, store: store) } label: {
                    VacuumTile(title: type.title, blue: false, dimmed: !controls.changesType) { VacuumTypeGlyph(type: type) }
                }
                .buttonStyle(.plain)
                .disabled(!controls.changesType)
                .accessibilityLabel("Cleaning Type")
                .accessibilityValue(Text(type.title))
                .accessibilityHint("Changes to the next type")
            }
            VacuumRunButton(button: button, holds: controls.holds, sending: controls.sending != nil) { command in
                controls.send(command, to: fixture.id, store: store)
            }
            .zIndex(1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: The rooms

    @ViewBuilder private var rooms: some View {
        if let status = controls.status {
            let rooms = VacuumLogic.rooms(status, picked: controls.picked)
            if !rooms.isEmpty {
                let setups = mappings.map(\.setup)
                VacuumRoomLine(rooms: rooms, running: VacuumLogic.showsRun(status), enabled: controls.picksRooms,
                               dimmed: status.state == .seekingCharger,
                               choices: { id in
                                   guard case .area(let id) = id, let area = status.areas.first(where: { $0.id == id }) else { return [] }
                                   return VacuumLinks.choices(for: area, of: fixture.id, in: home, setups: setups)
                               },
                               link: link) { controls.toggle($0) }
                    .padding(.horizontal, -Self.padding)
            }
        }
    }

    /// Links the area to the room, or to none, in the same setup as Cleaning Areas… (26b).
    private func link(_ room: VacuumRoom.ID, to roomID: String?) {
        guard case .area(let area) = room, let status = controls.status else { return }
        do {
            // Read again: a room's button can keep this closure from before another room was linked.
            let mappings = try context.fetch(FetchDescriptor<RoomCleaningMapping>())
            let setups = VacuumLinks.linking(area, of: fixture.id, to: roomID, reported: status.areas.map(\.id), in: mappings.map(\.setup))
            try RoomCleaningMapping.save(setups, over: mappings, in: context)
            controls.linked(true)
        } catch {
            controls.linked(false)
        }
    }

    /// `-sampleVacuum failed` (debug): one start that doesn't work, as the sample home refuses it.
    private func failForScreenshot() async {
        guard SampleHomeStore.VacuumSample.fails(fixture.id) else { return }
        try? await Task.sleep(for: .milliseconds(600))
        controls.send(.start, to: fixture.id, store: store)
    }
}

/// One of the two buttons: an icon over a word.
private struct VacuumTile<Icon: View>: View {
    let title: String
    let blue: Bool
    let dimmed: Bool
    @ViewBuilder let icon: Icon

    @ScaledMetric(relativeTo: .title2) private var iconHeight = 30.0

    var body: some View {
        VStack(spacing: 5) {
            icon
                .font(.title2.weight(.semibold))
                .frame(minHeight: iconHeight)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(blue ? AnyShapeStyle(Theme.switchInk) : AnyShapeStyle(.primary))
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: VacuumPopover.tileHeight, maxHeight: .infinity)
        .background(blue ? Theme.switchFill : VacuumPopover.quiet, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(dimmed ? 0.45 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct VacuumTypeGlyph: View {
    let type: RoomFixture.Vacuum.CleaningType

    var body: some View {
        switch type {
        case .vacuum: Image(systemName: "wind")
        case .mop: Image(systemName: "drop.fill")
        case .vacuumAndMop:
            HStack(spacing: 2) {
                Image(systemName: "wind")
                Image(systemName: "drop.fill").imageScale(.small)
            }
        }
    }
}

/// Start, then Pause or Resume (hold to dock), then Returning.
struct VacuumRunButton: View {
    let button: VacuumButton
    let holds: Bool
    /// A command is out: its icon waits, and taps do nothing.
    let sending: Bool
    let send: (RoomFixture.Vacuum.Command) -> Void

    @State private var hold = VacuumHold()

    var body: some View {
        let off = button.command == nil
        Button {
            guard hold.taps(button), !sending, let command = button.command else { return }
            send(command)
        } label: {
            VacuumTile(title: button.title, blue: button != .start(enabled: false), dimmed: button == .start(enabled: false)) {
                if sending {
                    ProgressView()
                } else {
                    glyph
                }
            }
        }
        // Not disabled while a command is out: that would end the press that sent it.
        .buttonStyle(VacuumPressStyle { down in
            if down {
                hold.press(button, holds: holds && !sending) { send(.dock) }
            } else {
                hold.release()
            }
        })
        .disabled(off)
        .onChange(of: holds) { _, holds in if !holds { hold.cancel() } }
        .onDisappear { hold.cancel() }
        .overlay(alignment: .top) {
            if hold.showing || SampleHomeStore.VacuumSample.holds {
                // Its bottom sits just above the button, whatever its height.
                HoldToDock()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: 0, alignment: .bottom)
                    .offset(y: -10)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: hold.docks)
        .accessibilityRepresentation {
            Button(button.title) {
                if !sending, let command = button.command { send(command) }
            }
            .disabled(off)
            .accessibilityActions {
                if holds {
                    Button("Return to Dock") { if !sending { send(.dock) } }
                }
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        switch button {
        case .start, .resume: Image(systemName: "play.fill")
        case .pause: Image(systemName: "pause.fill")
        case .returning: ReturningGlyph(moves: true)
        case .dock: ReturningGlyph(moves: false)
        }
    }
}

/// Says when the finger goes down and when it lifts or slides off.
private struct VacuumPressStyle: ButtonStyle {
    let pressed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onChange(of: configuration.isPressed) { _, down in pressed(down) }
    }
}

/// "Hold to Dock" over a bar that fills while the button is held, pointing down at it.
private struct HoldToDock: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var full = SampleHomeStore.VacuumSample.holds

    var body: some View {
        let dark = colorScheme == .dark
        VStack(spacing: 9) {
            Text("Hold to Dock")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Capsule()
                .fill(Theme.windowFrame)
                .overlay {
                    Capsule().fill(Theme.accent)
                        .scaleEffect(x: full ? (SampleHomeStore.VacuumSample.holds ? 0.6 : 1) : 0, anchor: .leading)
                }
                .clipShape(Capsule())
                .frame(height: 6)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(minWidth: 150, maxWidth: 190)
        .background {
            HoldBubble()
                .fill(Theme.surface)
                .stroke(Theme.cardEdge, lineWidth: 0.5)
                .shadow(color: .black.opacity(dark ? 0.4 : 0.05), radius: 1, y: 1)
                .shadow(color: .black.opacity(dark ? 0.4 : 0.1), radius: 12, y: 6)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !full else { return }
            withAnimation(.linear(duration: VacuumHold.fills / .seconds(1))) { full = true }
        }
    }
}

/// A rounded card with a small arrow under its middle.
private nonisolated struct HoldBubble: Shape {
    func path(in rect: CGRect) -> Path {
        var arrow = Path()
        arrow.move(to: CGPoint(x: rect.midX - 9, y: rect.maxY - 1))
        arrow.addLine(to: CGPoint(x: rect.midX, y: rect.maxY + 7))
        arrow.addLine(to: CGPoint(x: rect.midX + 9, y: rect.maxY - 1))
        arrow.closeSubpath()
        return Path(roundedRect: rect, cornerRadius: 16, style: .continuous).union(arrow)
    }
}

/// An arrow going into the house. SF Symbols has none, so it's drawn as in the mockup.
private struct ReturningGlyph: View {
    let moves: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var side = 28.0

    var body: some View {
        let style = StrokeStyle(lineWidth: side / 11, lineCap: .round, lineJoin: .round)
        ZStack {
            Lines(lines: [[(10, 7.5), (14.5, 4), (21.5, 9.5)], [(12.5, 19.5), (19.5, 19.5), (19.5, 9.5)]]).stroke(style: style)
            let arrow = Lines(lines: [[(2.5, 13.5), (12.5, 13.5)], [(9, 10), (12.5, 13.5), (9, 17)]]).stroke(style: style)
            if moves, !reduceMotion {
                arrow.phaseAnimator([false, true]) { arrow, arrived in
                    arrow.offset(x: arrived ? 0 : -side / 8).opacity(arrived ? 1 : 0.35)
                } animation: { arrived in
                    arrived ? .easeInOut(duration: 1) : .linear(duration: 0.01).delay(0.6)
                }
            } else {
                arrow
            }
        }
        .frame(width: side, height: side)
    }

    /// Lines on the mockup's 24-point grid.
    private nonisolated struct Lines: Shape {
        let lines: [[(Double, Double)]]

        func path(in rect: CGRect) -> Path {
            Path { path in
                for line in lines {
                    path.addLines(line.map { CGPoint(x: rect.minX + $0.0 / 24 * rect.width, y: rect.minY + $0.1 / 24 * rect.height) })
                }
            }
        }
    }
}

/// The rooms on one line that scrolls sideways, opening at the picked ones, or at the one being
/// cleaned. Only a run starting or ending moves it, or going back to Whole Home.
private struct VacuumRoomLine: View {
    let rooms: [VacuumRoom]
    let running: Bool
    let enabled: Bool
    let dimmed: Bool
    /// The home's rooms to link an area to; none for Whole Home.
    let choices: (VacuumRoom.ID) -> [VacuumLinks.Choice]
    let link: (VacuumRoom.ID, String?) -> Void
    let toggle: (VacuumRoom.ID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var wholeHome: Bool { rooms.first { $0.id == .wholeHome }?.blue == true }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(rooms) { room in
                        VacuumRoomChip(room: room, running: running, enabled: enabled, choices: running ? [] : choices(room.id),
                                       link: link, toggle: toggle)
                            .equatable()
                            .id(room.id)
                    }
                }
            }
            .contentMargins(.horizontal, VacuumPopover.padding, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onAppear { show(proxy) }
            .onChange(of: running) {
                // Once the new rooms are laid out.
                Task { show(proxy) }
            }
            .onChange(of: wholeHome) { _, whole in
                // Unpicking the last room goes back to it, so it has to be seen (26b).
                guard whole else { return }
                withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(VacuumRoom.ID.wholeHome, anchor: .leading) }
            }
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 40)
            }
        }
        .opacity(dimmed ? 0.5 : 1)
    }

    private func show(_ proxy: ScrollViewProxy) {
        guard let first = rooms.first(where: \.blue), first.id != rooms.first?.id else { return }
        // A little of the room before it still shows.
        proxy.scrollTo(first.id, anchor: UnitPoint(x: 0.16, y: 0.5))
    }

}

/// A room on the line: a tap picks it, and holding an area's opens the menu that links it to one of
/// the home's rooms (26b). Compared by what it shows, so a report that changes none of it leaves an
/// open menu alone.
private struct VacuumRoomChip: View, Equatable {
    let room: VacuumRoom
    let running: Bool
    let enabled: Bool
    let choices: [VacuumLinks.Choice]
    let link: (VacuumRoom.ID, String?) -> Void
    let toggle: (VacuumRoom.ID) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.room == b.room && a.running == b.running && a.enabled == b.enabled && a.choices == b.choices
    }

    var body: some View {
        if running {
            label
                .accessibilityElement()
                .accessibilityLabel(Text(room.name))
                .accessibilityValue(value(room.mark))
        } else if choices.isEmpty {
            Button { toggle(room.id) } label: { label }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .accessibilityAddTraits(room.blue ? .isSelected : [])
        } else {
            let linked = choices.filter(\.linked)
            Menu {
                Section("Clean This Room") {
                    ForEach(choices) { choice in
                        Toggle(isOn: Binding(get: { choice.linked }, set: { _ in link(room.id, choice.id) })) {
                            Text(choice.name)
                            if let note = choice.note { Text(note) }
                        }
                    }
                }
                Section {
                    Toggle("None", isOn: Binding(get: { linked.isEmpty }, set: { _ in link(room.id, nil) }))
                }
            } label: {
                label
            } primaryAction: {
                toggle(room.id)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .menuOrder(.fixed)
            .disabled(!enabled)
            .accessibilityAddTraits(room.blue ? .isSelected : [])
            .accessibilityValue(linked.isEmpty ? Text(verbatim: "")
                                : Text("Linked to \(linked.map(\.name).formatted(.list(type: .and)))"))
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if room.mark == .done {
                Image(systemName: "checkmark").font(.footnote.weight(.bold))
            }
            Text(room.name)
        }
        .font(.subheadline.weight(room.blue ? .semibold : .medium))
        .foregroundStyle(ink)
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(room.blue ? Theme.switchFill : VacuumPopover.quiet, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .contentShape(.rect)
    }

    private var ink: AnyShapeStyle {
        if room.blue { return AnyShapeStyle(Theme.switchInk) }
        return room.mark == .unpicked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }

    private func value(_ mark: VacuumRoom.Mark) -> Text {
        switch mark {
        case .cleaning: Text("Cleaning")
        case .done: Text("Done")
        case .skipped: Text("Skipped")
        case .waiting: Text("Waiting")
        case .picked, .unpicked: Text(verbatim: "")
        }
    }
}
