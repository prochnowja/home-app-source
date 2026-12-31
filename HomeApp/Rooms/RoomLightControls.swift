import SwiftData
import SwiftUI

/// Zone memberships can show a room twice. The tiles and sheet share its in-flight write, and
/// each room's remembered mix (12d), kept on this device across launches.
@Observable
final class RoomLightWrites {
    private(set) var writing: Set<String> = []
    private(set) var failures: [String: [String]] = [:]
    private(set) var restores: [String: RoomLightRestore]
    /// nil keeps the mixes in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    static let restoresKey = "roomLightRestores"

    /// The sample home never keeps anything on disk.
    static var standardDefaults: UserDefaults? {
        ProcessInfo.processInfo.arguments.contains("-sampleHome") ? nil : .standard
    }

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        let data = defaults?.data(forKey: Self.restoresKey)
        restores = data.flatMap { try? JSONDecoder().decode([String: RoomLightRestore].self, from: $0) } ?? [:]
    }

    /// The Lights button (12d): turning a mixed room off remembers the mix, and turning it on
    /// brings that mix back.
    func toggle(_ lights: RoomQuickLights, roomID: String, store: any HomeStore) async {
        guard !writing.contains(roomID) else { return }
        let requests = lights.toggleWrites(restoring: restores[roomID])
        if lights.status == .on || lights.status == .mixed { setRestore(lights.restoreOnOff, for: roomID) }
        await send(requests, roomID: roomID, store: store)
    }

    /// A remembered mix no longer applies once any of the room's lights is on again (turned on
    /// here, by hand, or by the mix itself).
    func roomLightsChanged(_ status: RoomQuickLights.Status, roomID: String) {
        if status == .on || status == .mixed { setRestore(nil, for: roomID) }
    }

    private func setRestore(_ restore: RoomLightRestore?, for roomID: String) {
        guard restores[roomID] != restore else { return }
        restores[roomID] = restore
        if let data = try? JSONEncoder().encode(restores) { defaults?.set(data, forKey: Self.restoresKey) }
    }

    /// A flip from a Switch's popover (24): waits its turn while the room's last writes are out,
    /// rather than being dropped. False only when the device didn't respond.
    func sendInTurn(_ requests: [ChannelWrite], roomID: String, store: any HomeStore) async -> Bool {
        while writing.contains(roomID) { try? await Task.sleep(for: .milliseconds(50)) }
        return await send(requests, roomID: roomID, store: store)
    }

    /// False when a device didn't respond, or while the room's last writes are still out.
    @discardableResult
    func send(_ requests: [ChannelWrite], roomID: String, store: any HomeStore) async -> Bool {
        guard !requests.isEmpty, writing.insert(roomID).inserted else { return false }
        defer { writing.remove(roomID) }
        let failed = await store.write(requests)
        failures[roomID] = failed
        return failed.isEmpty
    }
}

struct RoomLightsButton: View {
    let roomName: String
    let status: RoomQuickLights.Status
    let writing: Bool
    let toggle: () -> Void
    let showLights: () -> Void

    @ScaledMetric(relativeTo: .body) private var diameter = 58.0

    private var size: CGFloat { min(diameter, 74) }
    private var tint: Color { status.litBulbs > 0 ? Theme.lightTint : Theme.off }

    var body: some View {
        Button(action: activate) {
            ZStack {
                RoomShortcutShape().fill(tint)
                if writing {
                    ProgressView()
                } else if status == .unavailable {
                    Image(systemName: "lightbulb.slash")
                        .font(.system(size: size * 0.39, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    let rearLit = status.litBulbs == 3
                    HStack(spacing: size * 0.035) {
                        bulb(lit: rearLit, scale: 0.28)
                        bulb(lit: rearLit, scale: 0.28)
                    }
                    .offset(y: -size * 0.10)
                    bulb(lit: status.litBulbs > 0, scale: 0.34)
                        .background(tint, in: Capsule())
                        .offset(y: size * 0.085)
                }
            }
            .frame(width: size, height: size)
            .contentShape(RoomShortcutShape())
        }
        .buttonStyle(RoomShortcutStyle(showDetails: showLights))
        .accessibilityRepresentation {
            Button(action: activate) {
                Text("\(roomName) Lights")
            }
            .accessibilityValue(writing ? Text("Updating lights") : Text(status.title))
            .accessibilityHint(Text(writing ? "Wait for the update" : status.hint))
            .accessibilityAction(named: Text("Show individual lights"), showLights)
        }
    }

    private func activate() {
        if status == .unavailable { showLights() }
        else if !writing { toggle() }
    }

    private func bulb(lit: Bool, scale: CGFloat) -> some View {
        Image(systemName: lit ? "lightbulb.fill" : "lightbulb")
            .font(.system(size: size * scale, weight: .semibold))
            .foregroundStyle(lit ? Theme.bulb : Color.secondary)
            .frame(width: size * scale, height: size * (scale + 0.055))
    }
}

struct RoomShortcutStyle: PrimitiveButtonStyle {
    let showDetails: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .gesture(LongPressGesture().exclusively(before: TapGesture()).onEnded { result in
                switch result {
                case .first: showDetails()
                case .second: configuration.trigger()
                }
            })
    }
}

/// A right-click, or a two-finger tap on a trackpad (F3.34). It's UIKit's, since SwiftUI's own gestures
/// don't say which button was used. Fingers on the screen never start it.
struct SecondaryClickGesture: UIGestureRecognizerRepresentable {
    let clicked: () -> Void

    /// Every other gesture waits for this one to fail, so the click that opens the page is never also
    /// a tap. Clicks of the main button and fingers never reach it, and wait for nothing.
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool { event.buttonMask.contains(.secondary) }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.buttonMaskRequired = .secondary
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { clicked() }
    }
}

extension View {
    /// Ahead of the view's own tap, so a right-click never does what a tap does.
    func onSecondaryClick(perform action: @escaping () -> Void) -> some View {
        gesture(SecondaryClickGesture(clicked: action))
    }
}

private extension RoomQuickLights.Status {
    var title: LocalizedStringKey {
        switch self {
        case .unavailable: "Main lights unavailable"
        case .off: "Main lights off"
        case .mixed: "Some main lights on"
        case .on: "Main lights on"
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .unavailable: "Shows individual lights"
        case .off: "Turns main lights on"
        case .mixed, .on: "Turns main lights off"
        }
    }
}

struct RoomLightDetails: View {
    let store: any HomeStore
    let roomID: String
    let roomName: String
    let writes: RoomLightWrites
    @Query private var savedRooms: [RoomLights]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    var body: some View {
        NavigationStack {
            ScrollView {
                if let room = store.room {
                    controls(for: room)
                        .padding(20)
                } else {
                    ContentUnavailableView("Room Unavailable", systemImage: "square.dashed")
                }
            }
            .background(Theme.ground)
            .navigationTitle("\(store.room?.name ?? roomName) Lights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func controls(for room: RoomSnapshot) -> some View {
        let stored = RoomLightsEditing.find(roomID, in: savedRooms)
        let choices = RoomLightsEditing.choices(of: stored)
        let saved = RoomLightsEditing.state(of: stored)
        let arranged = RoomArrangement.arrange(room, choices)
        let fixtures = RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: saved)
        let outletIDs = Set(fixtures.filter { $0.kind == .outlet }.map(\.id))
        let rows = arranged.lights.filter { !$0.channels.contains { outletIDs.contains($0.id) } }
        let lights = RoomQuickLights(lights: rows, saved: saved, sources: room.lights)

        // The light rows (12d option A) straight on the page: a power squircle and a level row
        // each; a group is one row with its members behind the expand squircle.
        return VStack(alignment: .leading, spacing: 8) {
            if let failures = writes.failures[roomID], !failures.isEmpty {
                FailedChip(names: failures)
            }
            if rows.isEmpty {
                ContentUnavailableView("No Lights to Control", systemImage: "lightbulb.slash")
            } else {
                ForEach(rows) { light in
                    RoomLightRow(light: responding(light, lights)) { requests in
                        await writes.send(requests, roomID: roomID, store: store)
                    }
                }
            }
        }
        .disabled(writes.writing.contains(roomID))
        // The rows' popovers offer Relay ›, Add Relay…, Show As › and Automations › (31).
        .environment(\.deviceRoom, DeviceRoomContext.make(room: room, existing: stored, store: store, writes: writes,
                                                          context: context))
        .environment(\.lightColorActions, LightColorActions(store: store) { requests in
            await writes.send(requests, roomID: roomID, store: store)
            return writes.failures[roomID] ?? []
        })
        .environment(\.lightAccessoryStore, store)
    }

    /// A row's light as its sources report it: a group is unreachable only when no member responds.
    private func responding(_ light: Device, _ lights: RoomQuickLights) -> Device {
        var light = light
        let sources = light.channels.compactMap { lights.sourceByChannel[$0.id] }
        if !sources.isEmpty { light.reachable = sources.contains(where: \.reachable) }
        return light
    }
}

/// A light in the room's Lights sheet: the light row, or a group's rows. A long press on a
/// light's icon opens its settings popover (its header and Change Icon).
struct RoomLightRow: View {
    let light: Device
    let write: ([ChannelWrite]) async -> Void

    @State private var pendingOn: Bool?

    private var problem: String? { light.reachable ? nil : String(localized: "No Response") }

    var body: some View {
        rows
    }

    @ViewBuilder private var rows: some View {
        if light.channels.count > 1 {
            LightGroupRows(name: light.name, symbol: light.icon, members: light.channels, settings: light,
                           reachable: light.reachable, problem: problem, write: write)
        } else {
            let channel = light.channels.first
            LightRowControl(name: light.name, symbol: light.icon, isOn: pendingOn ?? light.isOn, level: channel?.level, problem: problem,
                            setPower: { on in send(on: on, level: nil) },
                            setLevel: channel?.level == nil ? nil : { level in send(on: true, level: level) },
                            settings: light, tint: light.lightTint)
                .onChange(of: light.isOn) { pendingOn = nil }
        }
    }

    private func send(on: Bool, level: Int?) {
        pendingOn = on
        let requests = light.channels.map { ChannelWrite(channelID: $0.id, on: on, level: level) }
        Task {
            await write(requests)
            pendingOn = nil
        }
    }
}
