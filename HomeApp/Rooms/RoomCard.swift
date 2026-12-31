import SwiftData
import SwiftUI

/// A room the home view opens.
struct RoomDestination: Hashable, Identifiable {
    let id: String
    let name: String
    /// What a remote's ••• asked for, once the room is open (27).
    var request: AutomationRequest? = nil
}

/// Move to Area on a room card (11): where the room can go, a move HomeKit hasn't confirmed yet,
/// and whether the list of areas shows.
struct RoomCardMove {
    var destinations: [RoomArea?]
    /// The area a move is waiting on, by name.
    var pending: String?
    /// Off while arranging rooms.
    var enabled: Bool
    var choosing: Binding<Bool>
    var perform: (RoomArea?) -> Void
    /// Grouped by template, the list has the templates instead (F61); nil by area.
    var template: RoomCardTemplate?

    var canChoose: Bool { (template != nil || !destinations.isEmpty) && pending == nil }
}

/// Change Template on a room card (F61, G4): the one chosen by hand, nil for Automatic.
struct RoomCardTemplate {
    var chosen: RoomTemplateGroup?
    var choose: (RoomTemplateGroup?) -> Void
}

/// The list a hold on the card opens while Rooms is grouped by template.
private struct RoomTemplateList: View {
    let template: RoomCardTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Template")
                .font(.headline)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            row(nil, String(localized: "Automatic"))
            Divider()
            ForEach(RoomTemplateGroup.allCases) { row($0, $0.name) }
        }
        .popoverContent(width: 260)
    }

    private func row(_ value: RoomTemplateGroup?, _ name: String) -> some View {
        let isChosen = template.chosen == value
        return Button { template.choose(value) } label: {
            HStack(spacing: 8) {
                Text(name)
                Spacer(minLength: 8)
                if isChosen { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// One room as the home view shows it: its name, presence and readings tile, an open camera, and its
/// shortcuts (Lights, accessories, cleaning, camera). The room view opens with the
/// same card (12 - Room Automations), where the name isn't a link.
struct RoomCard: View {
    let room: RoomSnapshot
    let store: any HomeStore
    /// The room's choices (hidden devices, room lights) and its cleaning mapping.
    let existing: RoomLights?
    let cleaningMapping: RoomCleaningMapping?
    /// Opens the room; nil on the room's own view.
    let destination: RoomDestination?
    let writes: RoomLightWrites
    let camera: RoomCameraViewer.Card
    let cameraViewer: RoomCameraViewer
    /// The name the camera's controls read out ("Unassigned Devices" for the whole home's room).
    var cameraName: String?
    let cameraRequest: (RoomCamera) -> (any RoomCameraRequest)?
    /// One still for the camera while it's closed (7d).
    let cameraStill: (RoomCamera) -> (any RoomCameraRequest)?
    let vacuumSources: [RoomVacuumSource]
    let sizing: RoomShortcutSizing
    @Binding var showsPresence: Bool
    let showLights: () -> Void
    var previewsNowPlaying: (Device) -> Bool = { _ in false }
    var move: RoomCardMove?
    /// Off on the room's own view, where the screen's title already names the room.
    var showsTitle = true
    /// The room's doors combined with their locks, its locks shown inside a door, the locks a
    /// door can combine with (35), and other rooms' locks it shows too (F53), worked out from every room.
    var doorLocks = RoomDoorLocks()
    /// Another room's store, for a door's lock in that room (35); nil keeps to this room's.
    var storeForRoom: (String) -> (any HomeStore)? = { _ in nil }

    /// The header's width, for the narrowest card's temperature-only tile (19).
    @State private var headerWidth: CGFloat = 0
    /// Whether any of the card shows; its moving glyphs hold still while it doesn't (32, S2).
    @State private var onScreen = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.modelContext) private var context
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let _ = ViewSignposts.roomCard()
        let choices = RoomLightsEditing.choices(of: existing)
        let saved = RoomLightsEditing.state(of: existing)
        let arranged = RoomArrangement.arrange(room, choices)
        let lights = RoomQuickLights(lights: arranged.lights, saved: saved, sources: room.lights)
        let fixtures = RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: saved)
        let cleaning = arranged.scenes.filter { choices.isVacuum($0.id) }
        let readings = arranged.sensors.filter { !$0.kind.isPresence && $0.value != nil }
        let presence = room.sensors.filter { $0.kind.isPresence }
        let detected = arranged.sensors.first { $0.kind.isPresence }
        let writing = writes.writing.contains(room.id)
        let canMoveArea = move?.canChoose ?? false
        let chooseArea = { if canMoveArea { move?.choosing.wrappedValue = true } }
        let fanLights = FanLight.lights(fans: arranged.air, lights: arranged.lights, sources: room.lights, choices: choices)

        let shortcuts = DeviceInventory.shortcuts(in: arranged)
        let summary = RoomReadings(readings: readings, purifiers: shortcuts,
                                   compact: RoomReadings.isCompact(headerWidth: headerWidth))
        // At accessibility sizes the tile drops below the name rather than squeeze it (19).
        let tileBelow = typeSize.isAccessibilitySize
        let showsTile = summary.showsTile || !room.thermostats.isEmpty
        // The room's own view has the suggestions themselves (F43).
        let hasCount = destination != nil && RoomSuggestionsButton.count(in: room.id, sharing: doorLocks.sharing, suggestions) > 0
        let fitsName = showsTile && !tileBelow && RoomReadings.isCompact(headerWidth: headerWidth)

        RoomCardLayout {
            // The readings tile (19) and the scene selector (16) sit at the top right, beside the
            // name and its occupancy line.
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if showsTitle {
                        title(presence: presence, minHeight: RoomReadings.titleMinHeight(hasLine: detected != nil || hasCount),
                              fitsOneLine: fitsName, chooseArea: chooseArea)
                            .accessibilityActions {
                                if canMoveArea {
                                    Button(move?.template == nil ? "Move to Area" : "Change Template", action: chooseArea)
                                }
                            }
                    }
                    if let target = move?.pending {
                        Label {
                            Text("Moving to \(target)…")
                        } icon: {
                            ProgressView().controlSize(.mini)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    if detected != nil || hasCount { underName(detected, hasCount: hasCount) }
                    if tileBelow && showsTile {
                        RoomReadingsTile(roomName: room.name, readings: summary, thermostats: room.thermostats, store: store)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !tileBelow && showsTile {
                    RoomReadingsTile(roomName: room.name, readings: summary, thermostats: room.thermostats, store: store)
                }
                if room.hasSceneButton {
                    RoomSceneSelector(room: room, store: store, isVacuum: choices.isVacuum)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
            cameraPanel
            VStack(alignment: .leading, spacing: 6) {
                if let failures = writes.failures[room.id], !failures.isEmpty {
                    FailedChip(names: failures)
                }
                RoomShortcutLayout(sizing: sizing) {
                    RoomLightsButton(roomName: room.name, status: lights.status, writing: writing) {
                        Task { await writes.toggle(lights, roomID: room.id, store: store) }
                    } showLights: {
                        showLights()
                    }
                    ForEach(shortcuts) { device in
                        RoomAccessoryShortcut(device: device, roomName: room.name, writing: writing,
                                              initiallyShowingDetails: previewsNowPlaying(device),
                                              fanLight: fanLights[device.id],
                                              airBadge: summary.badge?.deviceID == device.id ? summary.badge : nil,
                                              readings: device.kind == .humidifier ? room.sensors : []) { requests in
                            await writes.send(requests, roomID: room.id, store: store)
                        }
                        .environment(\.lightColorActions, LightColorActions(store: store) { requests in
                            await writes.send(requests, roomID: room.id, store: store)
                            return writes.failures[room.id] ?? []
                        })
                        .environment(\.lightAccessoryStore, store)
                    }
                    // A lock combined with a door shows inside the door's squircle instead (35).
                    ForEach(fixtures.filter { Self.showsShortcut($0) && !doorLocks.hiddenLockIDs.contains($0.id) }) { fixture in
                        if fixture.kind == .contact {
                            ContactShortcut(sensor: fixture, context: ContactContext(
                                room: room, choices: choices, existing: existing, doorLocks: doorLocks, store: store,
                                storeForRoom: storeForRoom))
                        } else {
                            RoomFixtureControl(fixture: fixture, store: store, shortcut: true)
                        }
                    }
                    ForEach(doorLocks.shared.filter { !choices.hiddenChannelIDs.contains($0.id) }) { shared in
                        SharedLockShortcut(shared: shared, writes: writes, storeForRoom: storeForRoom)
                    }
                    if let cleaningMapping {
                        RoomCleaningShortcut(roomName: room.name, mapping: cleaningMapping,
                                             source: vacuumSources.first { $0.id == cleaningMapping.vacuumID }, round: true)
                    }
                    if !cleaning.isEmpty {
                        RoomCleaningScenesShortcut(scenes: cleaning, store: store)
                    }
                    cameraShortcut
                        .layoutValue(key: RoomShortcutLayout.Trailing.self, value: true)
                }
            }
        }
        .groupCard()
        // Relay ›, Add Relay…, Show As › and Automations › in its devices' popovers (31).
        .environment(\.deviceRoom, DeviceRoomContext.make(room: room, existing: existing, store: store, writes: writes,
                                                          context: context))
        .onChange(of: lights.status, initial: true) { _, status in
            writes.roomLightsChanged(status, roomID: room.id)
        }
        // Which light each fan found (18b), by shape and count only, for the Setup debug log.
        .onChange(of: FanLight.debugLines(fans: arranged.air, lights: arranged.lights, sources: room.lights, choices: choices),
                  initial: true) { _, lines in
            for line in lines { Log.setupDebug(line) }
        }
        // Move to Area: a long press anywhere on the card that isn't a control with a long
        // press of its own (the lights, sensors and shortcuts keep theirs).
        .gesture(LongPressGesture().onEnded { _ in chooseArea() }, isEnabled: canMoveArea && (move?.enabled ?? false))
        .environment(\.offScreen, !onScreen)
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            onScreen = visible
            if visible { cameraViewer.resume(camera) } else { cameraViewer.leave(camera) }
        }
        .popover(isPresented: $showsPresence) {
            RoomPresenceDetails(readings: presence, store: store)
                .popoverContent()
        }
        .popover(isPresented: choosing(template: true)) {
            if let template = move?.template { RoomTemplateList(template: template) }
        }
        .confirmationDialog(Text("Move \(room.name) to"), isPresented: choosing(template: false),
                            titleVisibility: .visible) {
            ForEach(move?.destinations ?? [], id: \.?.id) { area in
                Button(area?.name ?? String(localized: "No Area")) { move?.perform(area) }
            }
        }
    }

    /// Whether the hold's list shows: the areas or the templates, whichever the page is grouped by.
    private func choosing(template: Bool) -> Binding<Bool> {
        guard let move, (move.template != nil) == template else { return .constant(false) }
        return move.choosing
    }

    /// Whether someone's there, and beside it how many suggestions wait (F43, layout A), under it where
    /// both don't fit.
    private func underName(_ detected: SensorReading?, hasCount: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                occupancy(detected)
                if hasCount { RoomSuggestionsButton(roomID: room.id, roomName: room.name, sharing: doorLocks.sharing) }
            }
            VStack(alignment: .leading, spacing: 2) {
                occupancy(detected)
                if hasCount { RoomSuggestionsButton(roomID: room.id, roomName: room.name, sharing: doorLocks.sharing) }
            }
        }
    }

    @ViewBuilder private func occupancy(_ detected: SensorReading?) -> some View {
        if let detected {
            Button {
                showsPresence = true
            } label: {
                Text(detected.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.good)
                    .frame(minWidth: 44, minHeight: 24, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(RoomShortcutStyle { showsPresence = true })
            .accessibilityHint("Shows all occupancy and motion sensors")
        }
    }

    /// The room's name: a link to the room in the home view, plain text on the room's own view.
    /// A long press on it opens the presence popover, or with no presence sensors moves the room.
    @ViewBuilder private func title(presence: [SensorReading], minHeight: CGFloat, fitsOneLine: Bool,
                                          chooseArea: @escaping () -> Void) -> some View {
        let label = HStack(spacing: 5) {
            // On the narrowest card the name shrinks a little to stay on one line beside the
            // tile and the selector ("Living Room", 19); elsewhere it wraps as before.
            Text(room.name)
                .font(.body.weight(.semibold))
                .lineLimit(fitsOneLine ? 1 : nil)
                .minimumScaleFactor(fitsOneLine ? 0.8 : 1)
                .fixedSize(horizontal: false, vertical: true)
            if destination != nil {
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(minHeight: minHeight, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)

        if let destination {
            let link = NavigationLink(value: destination) { label }
                .accessibilityHint("Opens the room")
            if presence.isEmpty {
                // A long press on the name moves the room, as on the rest of the card.
                link.buttonStyle(RoomShortcutStyle(showDetails: chooseArea))
            } else {
                link.buttonStyle(RoomShortcutStyle { showsPresence = true })
                    .accessibilityAction(named: Text("Show occupancy and motion sensors")) { showsPresence = true }
            }
        } else {
            label
                .accessibilityAddTraits(.isHeader)
                .onLongPressGesture { if !presence.isEmpty { showsPresence = true } }
                .accessibilityActions {
                    if !presence.isEmpty {
                        Button("Show occupancy and motion sensors") { showsPresence = true }
                    }
                }
        }
    }

    /// The room's camera area: its latest still while closed, the feed while open.
    @ViewBuilder private var cameraPanel: some View {
        if !room.cameras.isEmpty {
            RoomCameraPanel(card: camera, session: cameraViewer.session(for: camera), cameras: room.cameras,
                            roomName: cameraName ?? room.name, viewer: cameraViewer,
                            makeStill: cameraStill) { selected in
                cameraViewer.open(selected, in: camera, makeRequest: cameraRequest)
            }
        }
    }

    @ViewBuilder private var cameraShortcut: some View {
        if !room.cameras.isEmpty {
            RoomCameraShortcut(roomID: room.id, roomName: cameraName ?? room.name,
                               expanded: cameraViewer.session(for: camera) != nil,
                               settings: store.cameraAccessorySettings(room.cameras)) {
                guard scenePhase == .active else { return }
                cameraViewer.toggle(in: camera, cameras: room.cameras, makeRequest: cameraRequest)
            }
        }
    }
}

/// Rooms shows each card with `.equatable()` (32, S2), so one room's update re-evaluates only that
/// room's card, not every card on the page. Everything the card shows is compared. The closures
/// aren't: each is made again with the same room, card and screen state on every pass. The store
/// isn't either: it's the room's own (one per room ID, which `room` carries), and the live home
/// makes a new handle for it on every pass. What the card reads itself (its saved choices,
/// `writes`, `cameraViewer`, its environment) still updates it as before.
extension RoomCard: Equatable {
    /// A programmable switch without buttons to press has nothing to show on the card (27).
    static func showsShortcut(_ fixture: RoomFixture) -> Bool { fixture.kind != .button || fixture.buttonCount > 0 }

    static func == (a: RoomCard, b: RoomCard) -> Bool {
        a.room == b.room && a.existing === b.existing && a.cleaningMapping === b.cleaningMapping
            && a.destination == b.destination && a.writes === b.writes && a.camera == b.camera
            && a.cameraViewer === b.cameraViewer && a.cameraName == b.cameraName
            && a.vacuumSources.map(\.fixture) == b.vacuumSources.map(\.fixture)
            && a.vacuumSources.map(\.roomName) == b.vacuumSources.map(\.roomName)
            && a.sizing.diameter == b.sizing.diameter && a.showsPresence == b.showsPresence
            && a.move?.destinations == b.move?.destinations && a.move?.pending == b.move?.pending
            && a.move?.enabled == b.move?.enabled && a.move?.choosing.wrappedValue == b.move?.choosing.wrappedValue
            && a.move?.template?.chosen == b.move?.template?.chosen && (a.move?.template == nil) == (b.move?.template == nil)
            && a.showsTitle == b.showsTitle && a.doorLocks == b.doorLocks
    }
}

/// Places the title and shortcut group at opposite edges, with room for an open camera between them.
struct RoomCardLayout: Layout {
    private let inset = RoomShortcutSizing.cardInset
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? ((subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) + 2 * inset)
        let content = contentProposal(width)
        let gaps = CGFloat(max(0, subviews.count - 1)) * spacing
        let contentHeight = subviews.reduce(2 * inset + gaps) { height, subview in
            height + subview.sizeThatFits(content).height
        }
        // Cards fit their content: no fixed shape, so a card without a feed stays short.
        return CGSize(width: width, height: contentHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let content = contentProposal(bounds.width)
        let x = bounds.minX + inset
        var y = bounds.minY + inset
        for subview in subviews.dropLast() {
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: content)
            y += subview.sizeThatFits(content).height + spacing
        }
        subviews.last?.place(at: CGPoint(x: x, y: bounds.maxY - inset), anchor: .bottomLeading, proposal: content)
    }

    private func contentProposal(_ width: CGFloat) -> ProposedViewSize {
        ProposedViewSize(width: max(0, width - 2 * inset), height: nil)
    }
}
