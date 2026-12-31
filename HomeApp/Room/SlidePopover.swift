import SwiftUI

// 24 - Garage Door, Lock and Outlet Popovers:
// the name and state, warning icons at the top right only while something is wrong, one handle you
// slide up to open, unlock or turn on, then the same rows as every device's popover.

struct SlidePopover: View {
    static let width: CGFloat = 280
    /// A lock's, so Also Show In and a room's name are on one line (F53, S1).
    static let lockWidth: CGFloat = 320

    let fixture: RoomFixture
    /// A device shown as a Switch: its rows and its own icon; nil for a fixture.
    var device: Device?
    let writer: SlideWriter
    var removal: AccessoryRemoval?
    let write: @MainActor (Int) async -> Bool

    @Environment(\.dynamicTypeSize) private var typeSize

    private var state: SlideState {
        SlideState(fixture: writer.shown(fixture), asked: writer.asked, failed: writer.failed, isSwitch: device != nil)
    }

    var body: some View {
        let state = state
        DevicePopoverPages(source: device.map { .device($0) } ?? .service(id: fixture.id, name: fixture.name), removal: removal,
                           // The largest text needs the room.
                           mainWidth: typeSize.isAccessibilitySize ? 380 : fixture.kind == .lock ? Self.lockWidth : Self.width, choosesIcon: choosesIcon) {
            VStack(alignment: .leading, spacing: 16) {
                header(state)
                SlideControl(state: state, symbol: symbol) { move($0) }
                    .frame(maxWidth: .infinity)
            }
            .padding(.bottom, 4)
        }
        .task { await failForScreenshot() }
        .task { await moveForRecording() }
    }

    @ViewBuilder private func header(_ state: SlideState) -> some View {
        let title = AccessoryPopoverTitle(name: fixture.name, status: state.status, large: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        let warnings = AccessoryWarnings(warnings: state.warnings, opens: SampleHomeStore.SlideSample.openWarning)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                warnings.frame(maxWidth: .infinity, alignment: .trailing)
                title
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                title
                Spacer(minLength: 0)
                warnings
            }
        }
    }

    /// A plug (37) or a device shown as a Switch, whose fixture is an outlet's too; never a door or lock.
    var choosesIcon: Bool { fixture.kind == .outlet }

    /// The device's own symbol, at its last known state when it isn't responding.
    var symbol: String {
        if let device { return device.icon }
        switch fixture.kind {
        case .garageDoor: return state.tone == .off ? "door.garage.closed" : "door.garage.open"
        // The lock's reported state only: its shackle moves when the lock does (35b).
        case .lock: return state.fixture.state == 0 ? "lock.open.fill" : "lock.fill"
        default: return LightIcons.shared.symbol(outlet: fixture.id)
        }
    }

    private func move(_ end: SlideTrack.End) {
        writer.move(to: state.target(end), from: state.fixture.state, hold: fixture.slideHold, write: write)
    }

    /// `-sampleSlideState failed` (debug): one slide that doesn't work, as the sample home refuses it.
    private func failForScreenshot() async {
        guard SampleHomeStore.SlideSample.fails(fixture.id), writer.failed == nil else { return }
        try? await Task.sleep(for: .milliseconds(600))
        if let end = state.actions.first { move(end) }
    }

    /// `-sampleSlideMove` (debug, 24c): it keeps moving from end to end, for a screen recording.
    private func moveForRecording() async {
        guard SampleHomeStore.SlideSample.moves(fixture.id) else { return }
        guard var end = state.actions.first else { return }
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled {
            move(end)
            end = end == .up ? .down : .up
            try? await Task.sleep(for: fixture.kind == .garageDoor ? .seconds(6) : .seconds(3))
        }
    }
}

/// A device shown as a Switch (31), with the outlet's slide. It writes only the device's own
/// channel, never its relay.
struct SwitchPopover: View {
    let device: Device
    var removal: AccessoryRemoval?

    @Environment(\.deviceRoom) private var room
    @State private var writer = SlideWriter()

    var body: some View {
        SlidePopover(fixture: SlideState.fixture(for: device), device: device, writer: writer, removal: removal) { target in
            await room?.flip(DeviceWrites.power(target == 1, device.channels)) ?? false
        }
        .onChange(of: device.isOn) { _, on in writer.reported(on ? 1 : 0, kind: .outlet) }
    }
}

/// The track and its handle. The handle lags behind the finger, then snaps to the end; let go
/// there and it acts, sooner and it springs back.
struct SlideControl: View {
    let state: SlideState
    let symbol: String
    let act: (SlideTrack.End) -> Void

    static let size = CGSize(width: 104, height: 216)
    static let handle = CGSize(width: 92, height: 98)
    private static let inset: CGFloat = 6
    /// How far the handle goes, end to end.
    static let travel = size.height - inset * 2 - handle.height
    /// A finger that moved less than this, in points, tapped.
    private static let tapSlop: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    /// How far the finger is from where it started, in travels; back to nil when the drag ends
    /// or is cancelled, which writes nothing.
    @GestureState private var pulled: Double?
    @State private var moved = false
    @State private var nudge = 0.0
    @State private var flips = 0

    var body: some View {
        let track = state.track
        let snapped = pulled.flatMap(track.end(pulled:))
        let position = pulled.map(track.position(pulled:)) ?? track.rest + nudge
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .fill(fill)
            .overlay(alignment: .bottom) {
                handle
                    // Its icon rides along with it, also while the shackle animates on its own (24c).
                    .geometryGroup()
                    .padding(Self.inset)
                    .offset(y: -position * Self.travel)
                    .animation(animation(snapped: snapped != nil), value: position)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .animation(.easeOut(duration: 0.25), value: state.tone)
            .opacity(state.fixture.reachable ? 1 : 0.45)
            .contentShape(.rect)
            .gesture(drag(track), isEnabled: !track.ends.isEmpty)
            .onChange(of: pulled == nil) { _, ended in if ended { moved = false } }
            .sensoryFeedback(.impact(weight: .medium), trigger: snapped) { _, new in new != nil }
            .sensoryFeedback(.impact(weight: .medium), trigger: flips)
            .accessibilityRepresentation { spoken }
    }

    private var handle: some View {
        let dark = colorScheme == .dark
        return Image(systemName: symbol)
            .font(.system(size: 32, weight: .semibold))
            .lockGlyphTransition(state.fixture.kind == .lock ? state.fixture : nil)
            .foregroundStyle(ink)
            .frame(width: Self.handle.width, height: Self.handle.height)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Theme.surface)
                    .shadow(color: .black.opacity(dark ? 0.4 : 0.06), radius: 1, y: 1)
                    .shadow(color: .black.opacity(dark ? 0.4 : 0.06), radius: 5, y: 3)
            }
    }

    private var fill: Color {
        switch state.tone {
        case .off: Theme.off
        case .open: Theme.warningBackground
        case .on: Theme.switchFill
        }
    }

    private var ink: Color {
        switch state.tone {
        case .off: .secondary
        case .open: Theme.warning
        case .on: Theme.switchInk
        }
    }

    private func animation(snapped: Bool) -> Animation? {
        let held = pulled != nil
        if reduceMotion { return held && !snapped ? nil : .easeOut(duration: 0.2) }
        if held { return snapped ? .spring(duration: 0.18, bounce: 0.3) : .interactiveSpring(response: 0.12, dampingFraction: 0.9) }
        return .spring(duration: 0.38, bounce: 0.35)
    }

    private func drag(_ track: SlideTrack) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($pulled) { value, pulled, _ in pulled = Self.pull(value) }
            .onChanged { value in
                if hypot(value.translation.width, value.translation.height) > Self.tapSlop { moved = true }
            }
            .onEnded { value in
                if let end = track.release(pulled: Self.pull(value), moved: moved) {
                    if !moved { flips += 1 }
                    act(end)
                } else if !moved {
                    nudgeOnce(by: track.nudge)
                }
                moved = false
            }
    }

    private static func pull(_ value: DragGesture.Value) -> Double {
        -value.translation.height / travel
    }

    private func nudgeOnce(by amount: Double) {
        nudge = amount
        Task {
            try? await Task.sleep(for: .milliseconds(110))
            nudge = 0
        }
    }

    // MARK: VoiceOver and Switch Control

    /// One button that opens, closes, locks, unlocks or flips in one step, no slide. A device
    /// that can go both ways has the other as an action too.
    @ViewBuilder private var spoken: some View {
        let actions = state.actions
        if let first = actions.first {
            Button(state.name(first)) { act(first) }
                .accessibilityValue(Text(state.word))
                .accessibilityActions {
                    ForEach(actions.dropFirst(), id: \.self) { end in
                        Button(state.name(end)) { act(end) }
                    }
                }
        } else {
            Text(state.fixture.name)
                .accessibilityValue(Text(state.word))
        }
    }
}
