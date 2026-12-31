import SwiftData
import SwiftUI

/// A room's own view, opened from Rooms or from a suggestion in Home Usage.
struct RoomScreenDestination: View {
    let source: RoomsScreen.Source
    let destination: RoomDestination
    #if DEBUG
    @Environment(MediaBridgeClient.self) private var mediaBridge: MediaBridgeClient?
    #endif

    private var rooms: [RoomSnapshot] {
        #if DEBUG
        source.rooms(mediaBridge)
        #else
        source.rooms()
        #endif
    }

    var body: some View {
        if let store = source.store(for: destination.id) {
            switch source {
            case .sample:
                RoomScreen(store: store, roomName: destination.name, managesPause: true, vacuumSources: vacuums(nil),
                           presentedMedia: rooms.first { $0.id == destination.id }?.media, usageSource: source,
                           request: destination.request)
            case .live(let home):
                RoomScreen(store: store, roomName: destination.name, managesPause: false, vacuumSources: vacuums(home.unassigned),
                           settingsHome: home, usageSource: source, request: destination.request)
            }
        }
    }

    private func vacuums(_ unassigned: RoomSnapshot?) -> [RoomVacuumSource] {
        RoomVacuumSource.inRooms(rooms + [unassigned].compactMap(\.self), storeFor: source.store(for:))
    }
}

struct RoomsScreen: View {
    enum Source {
        case sample([SampleHomeStore])
        case live(HomeKitStore)

        @MainActor func store(for roomID: String) -> (any HomeStore)? {
            switch self {
            case .sample(let stores): stores.first { $0.room?.id == roomID }
            case .live(let home): home.store(for: roomID)
            }
        }

        /// Every room once, in the order Rooms shows them (W1, Q10).
        @MainActor func arrangedRooms(in context: ModelContext) -> [RoomSnapshot] {
            let rooms: [RoomSnapshot], areas: [RoomArea]
            switch self {
            case .sample(let stores): (rooms, areas) = (stores.compactMap(\.room), SampleHomeStore.areas)
            case .live(let home): (rooms, areas) = (home.rooms, home.areas)
            }
            func all<Model: PersistentModel>(_: Model.Type) -> [Model] { (try? context.fetch(FetchDescriptor<Model>())) ?? [] }
            return RoomsScreen.byArea(rooms, areas: areas, positions: all(RoomPosition.self), placements: all(RoomPlacement.self),
                                      areaPositions: all(AreaPosition.self))
        }

        #if DEBUG
        /// Every room, with the media bridge's devices in theirs.
        @MainActor func rooms(_ mediaBridge: MediaBridgeClient?) -> [RoomSnapshot] {
            switch self {
            case .sample(let stores):
                return MediaBridgeRooms.merging(SampleHomeStore.mediaFeed, into: stores.compactMap(\.room), connected: true)
            case .live(let home):
                guard let mediaBridge, mediaBridge.enabled else { return home.rooms }
                let rooms = MediaBridgeRooms.merging(mediaBridge.devices, into: home.rooms, connected: mediaBridge.connected)
                // The HomePods' readings from the Mac (20), where a room has no live reading.
                return MediaBridgeClimateRooms.merging(mediaBridge.climate, into: rooms, now: .now)
            }
        }
        #else
        /// Every room. Release has no media bridge (13), so the sample home shows no Apple TV from the Mac.
        @MainActor func rooms() -> [RoomSnapshot] {
            switch self {
            case .sample(let stores): stores.compactMap(\.room)
            case .live(let home): home.rooms
            }
        }
        #endif
    }

    let source: Source
    /// The app's tabs (F50); nil where there are none.
    var tabs: HomeTabs?
    @Query private var allSaved: [RoomLights]
    @Query private var cleaningMappings: [RoomCleaningMapping]
    @Query private var savedPositions: [RoomPosition]
    @Query private var savedPlacements: [RoomPlacement]
    @Query private var savedAreaPositions: [AreaPosition]
    @Environment(\.modelContext) private var modelContext
    #if DEBUG
    @Environment(MediaBridgeClient.self) private var mediaBridge: MediaBridgeClient?
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var shortcutDiameter = 58.0
    @State private var writes = RoomLightWrites()
    @State private var sampleCameraViewer = RoomCameraViewer()
    @State private var cameraScreenID = UUID()
    @State private var shownLights: RoomDestination?
    @State private var shownPresence: RoomDestination?
    @State private var showSettings = false
    /// The room templates' editor (F3.38).
    @State private var showTemplates = false
    @State private var suggestedRoom: RoomDestination?
    /// Suggest Changes for the whole house (W1), which only `-sampleSuggestHouse` opens now (F43, C5).
    @State private var showHouse = false
    @Environment(SuggestionHouse.self) private var house: SuggestionHouse?
    @Environment(UsageLibrary.self) private var library: UsageLibrary?
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    /// Each room's suggestions, worked out as its own list does (F43): one room at a time, by the place
    /// and day as Rooms last came into view.
    @State private var rowsQueue = RoomRowsQueue()
    @State private var place: HomeUsagePlace?
    @State private var today = Calendar.current.startOfDay(for: .now)
    /// What doesn't respond (P3g), and Dismissed Alerts opened from the ••• menu.
    @State private var notResponding = NotRespondingModel.forRooms()
    @State private var showsDismissedAlerts = false
    /// The page as it was when the Usage tab covered it (P3d, F50): behind another screen, it doesn't follow
    /// every value the home's accessories report.
    @State private var coveredPage: Page?
    @State private var showUnassignedAccessories = false
    /// The Arrange Rooms editing session; nil when not arranging.
    @State private var arranging: RoomArrangeSession?
    @State private var draggedCard: RoomCardKey?
    @State private var dropTarget: ArrangeTarget?
    @State private var cardFrames: [RoomCardKey: CGRect] = [:]
    @State private var zoneFrames: [RoomZoneKey: CGRect] = [:]
    @State private var showsSortAreas = false
    /// Move to Area: the card whose list of areas shows, the cards whose move HomeKit hasn't
    /// confirmed yet (with the area's name), and a move that failed.
    @State private var choosingArea: RoomCardKey?
    @State private var pendingMoves: [RoomCardKey: String] = [:]
    /// By area or by template (F61), and the templates chosen by hand.
    @AppStorage(RoomGrouping.key) private var grouping = RoomGrouping.area
    @State private var templates: RoomTemplateChoices
    @State private var moveFailure: MoveFailure?
    private let arrangeSpace = "arrange-rooms"

    init(source: Source, tabs: HomeTabs? = nil) {
        self.source = source
        self.tabs = tabs
        let defaults: UserDefaults? = if case .live = source { .standard } else { nil }
        _templates = State(initialValue: RoomTemplateChoices(defaults: defaults))
    }

    private let pageInset: CGFloat = 18
    private let pageWidthLimit: CGFloat = 1520

    private var areas: [RoomArea] {
        switch source {
        case .sample: SampleHomeStore.areas
        case .live(let home): home.areas
        }
    }

    private var inventoryColumns: [GridItem] {
        [GridItem(typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 290),
                  spacing: 12, alignment: .topLeading)]
    }

    private var shortcutSizing: RoomShortcutSizing { .init(diameter: min(shortcutDiameter, 74)) }

    private func store(for roomID: String) -> (any HomeStore)? { source.store(for: roomID) }

    private var isSample: Bool {
        if case .sample = source { return true }
        return false
    }

    private var cameraViewer: RoomCameraViewer {
        switch source {
        case .sample: sampleCameraViewer
        case .live(let home): home.cameraViewer
        }
    }

    private func cameraRequest(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        switch source {
        case .sample: SampleCameraRequest()
        case .live(let home): home.cameraRequest(for: camera, in: roomID)
        }
    }

    private func cameraStill(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        switch source {
        case .sample: SampleCameraRequest()
        case .live(let home): home.cameraStill(for: camera, in: roomID)
        }
    }

    private func cameraCard(_ room: RoomSnapshot, areaID: String?) -> RoomCameraViewer.Card {
        .init(screenID: cameraScreenID, roomID: room.id, areaID: areaID)
    }

    private func roomName(for room: RoomSnapshot) -> String {
        if case .live = source, unassigned?.id == room.id { return String(localized: "Unassigned Devices") }
        return room.name
    }

    /// The room's camera area: its latest still while closed, the feed while open.
    @ViewBuilder private func cameraPanel(for room: RoomSnapshot, card: RoomCameraViewer.Card) -> some View {
        if !room.cameras.isEmpty {
            RoomCameraPanel(card: card, session: cameraViewer.session(for: card), cameras: room.cameras,
                            roomName: roomName(for: room), viewer: cameraViewer,
                            makeStill: { cameraStill(for: $0, in: room.id) }) { camera in
                cameraViewer.open(camera, in: card) { cameraRequest(for: $0, in: room.id) }
            }
        }
    }

    @ViewBuilder private func cameraShortcut(for room: RoomSnapshot, card: RoomCameraViewer.Card, store: (any HomeStore)?) -> some View {
        if !room.cameras.isEmpty {
            RoomCameraShortcut(roomID: room.id, roomName: roomName(for: room),
                               expanded: cameraViewer.session(for: card) != nil,
                               settings: store?.cameraAccessorySettings(room.cameras) ?? []) {
                guard scenePhase == .active else { return }
                cameraViewer.toggle(in: card, cameras: room.cameras) { cameraRequest(for: $0, in: room.id) }
            }
        }
    }

    /// Every room card with a camera, in page order, for Show All Cameras.
    private func cameraEntries(_ sections: [RoomArea.Section], stores: [String: any HomeStore]) -> [RoomCameraViewer.Entry] {
        var cards: [(RoomSnapshot, String?)] = sections.flatMap { section in
            section.rooms.filter { stores[$0.id] != nil }.map { ($0, section.id) }
        }
        if let room = unassigned { cards.append((room, nil)) }
        return cards.filter { !$0.0.cameras.isEmpty }.map { room, areaID in
            let roomID = room.id
            return .init(card: cameraCard(room, areaID: areaID), cameras: room.cameras) {
                cameraRequest(for: $0, in: roomID)
            }
        }
    }

    /// Each area's rooms in Home's order, or each template's (F61).
    private var homeSections: [RoomArea.Section] { sections(of: rooms) }

    private func sections(of rooms: [RoomSnapshot]) -> [RoomArea.Section] {
        switch grouping {
        case .area: return RoomArea.sections(rooms: rooms, areas: areas)
        case .template:
            let bedrooms = bedrooms(in: rooms) ?? templates.bedrooms
            return RoomTemplateGroup.sections(rooms: rooms) { templates.chosen[$0.id] ?? automaticTemplate(for: $0, bedrooms: bedrooms) }
        }
    }

    /// The rooms with a bedtime scene; nil until that's known.
    private func bedrooms(in rooms: [RoomSnapshot]) -> Set<String>? {
        guard let bedtimes = library?.knownBedtimes, !rooms.isEmpty else { return nil }
        return Set(rooms.filter { bedtimes.scene(in: UsageID.room($0.name)) != nil }.map(\.id))
    }

    private func automaticTemplate(for room: RoomSnapshot, bedrooms: Set<String>) -> RoomTemplateGroup {
        .automatic(for: room, hasBedtime: bedrooms.contains(room.id), hasBridgeTV: StandardSetStore.shared.bridgeTVs.contains(room.name)) {
            RoomArrangement.arrange(room, RoomLightsEditing.choices(of: RoomLightsEditing.find(room.id, in: allSaved))).lights.count(where: \.roomLightByDefault)
        }
    }

    /// The saved places of the grouping that shows: the other one's are left as they are (G6).
    private var shownPositions: [RoomPosition] { savedPositions.filter { grouping.owns($0.areaID) } }
    private var shownPlacements: [RoomPlacement] { savedPlacements.filter { grouping.owns($0.areaID) } }
    private var shownAreaPositions: [AreaPosition] { savedAreaPositions.filter { grouping.owns($0.areaID) } }

    /// The page has other cards then, so open feeds and lists close.
    private func groupingChanged() {
        cameraViewer.close(on: cameraScreenID)
        shownPresence = nil
        choosingArea = nil
        cardFrames = [:]
        zoneFrames = [:]
    }

    /// Each area's saved slots (area key → room ID → slot): a v5 order, then 10b's columns.
    private var savedSlots: [String: [String: RoomColumns.Slot]] {
        RoomOrder.slots(positions: shownPositions.map { ($0.areaID, $0.roomID, $0.position) },
                        placements: shownPlacements.map { ($0.areaID, $0.roomID, $0.column, $0.position) })
    }

    /// Area keys in Home's order.
    private var homeAreaOrder: [String] { homeSections.map { RoomOrder.key($0.id) } }

    /// The areas' saved order (F4): sorted areas first, then the rest in Home's order.
    private var savedAreaOrder: [String] { savedAreaOrder(homeAreaOrder) }

    private func savedAreaOrder(_ homeAreaOrder: [String]) -> [String] {
        let positions = Dictionary(shownAreaPositions.map { ($0.areaID, $0.position) }, uniquingKeysWith: { first, _ in first })
        return RoomOrder.ordered(homeAreaOrder, positions: positions)
    }

    /// What one pass of the page shows (32, S2), worked out once: before, `rooms` (with the
    /// media bridge's merging) ran again for each value below and the vacuums once per card.
    private struct Page {
        var rooms: [RoomSnapshot]
        var homeSections: [RoomArea.Section]
        var homeAreaOrder: [String]
        var savedSlots: [String: [String: RoomColumns.Slot]]
        /// Each area's rooms in page order (F1, F4), and the areas in their order.
        var sections: [RoomArea.Section]
        var vacuumSources: [RoomVacuumSource]
        /// Every room, the unassigned devices too, and each room's doors and locks (35).
        var homeRooms: [RoomSnapshot] = []
        var doorLockPairs: [String: [String: String]] = [:]
        /// Which devices each room shows from others (F53).
        var sharedDevices: [String: [String]] = [:]
        /// Each room's store. Finding one reads the home's rooms, so the page would follow every
        /// value in them even while it's covered.
        var stores: [String: any HomeStore] = [:]
        var unassigned: RoomSnapshot?

        func doorLocks(for room: RoomSnapshot) -> RoomDoorLocks {
            DoorLocks.forRoom(room, rooms: homeRooms, pairs: doorLockPairs, shared: sharedDevices)
        }
    }

    /// The page's sections: the editing session's order while arranging, else what's saved, with
    /// rooms and areas not yet arranged in Home's order. The layout places the rooms in their columns.
    private func page() -> Page {
        let rooms = self.rooms
        let homeSections = sections(of: rooms)
        let homeAreaOrder = homeSections.map { RoomOrder.key($0.id) }
        let savedSlots = self.savedSlots
        let order = arranging.map { $0.areaOrder } ?? savedAreaOrder(homeAreaOrder)
        let slots = arranging.map { $0.slots } ?? savedSlots
        let sections = Self.arranged(homeSections, order: order, slots: slots)
        let unassigned: RoomSnapshot? = if case .live(let home) = source { home.unassigned } else { nil }
        return Page(rooms: rooms, homeSections: homeSections, homeAreaOrder: homeAreaOrder, savedSlots: savedSlots,
                    sections: sections,
                    vacuumSources: RoomVacuumSource.inRooms(rooms + [unassigned].compactMap { $0 }, storeFor: store(for:)),
                    homeRooms: rooms + [unassigned].compactMap { $0 },
                    doorLockPairs: DoorLocks.pairs(allSaved.map { ($0.roomID, $0.doorLocks) }), sharedDevices: RoomLightsEditing.shared(allSaved),
                    stores: Dictionary((rooms + [unassigned].compactMap { $0 }).compactMap { room in store(for: room.id).map { (room.id, $0) } },
                                       uniquingKeysWith: { first, _ in first }),
                    unassigned: unassigned)
    }

    /// Home's areas and their rooms, in the order given.
    static func arranged(_ home: [RoomArea.Section], order: [String], slots: [String: [String: RoomColumns.Slot]]) -> [RoomArea.Section] {
        let sections = Dictionary(home.map { (RoomOrder.key($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        return RoomOrder.ordered(home.map { RoomOrder.key($0.id) }, following: order).compactMap { sections[$0] }.map { section in
            let rooms = Dictionary(section.rooms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let order = RoomColumns.reading(section.rooms.map(\.id), slots: slots[RoomOrder.key(section.id)] ?? [:])
            return RoomArea.Section(area: section.area, rooms: order.compactMap { rooms[$0] })
        }
    }

    /// Every room once, in the areas' saved order, whatever the page is grouped by (F61, G7).
    static func byArea(_ rooms: [RoomSnapshot], areas: [RoomArea], positions: [RoomPosition], placements: [RoomPlacement],
                       areaPositions: [AreaPosition]) -> [RoomSnapshot] {
        let home = RoomArea.sections(rooms: rooms, areas: areas)
        let slots = RoomOrder.slots(positions: positions.map { ($0.areaID, $0.roomID, $0.position) },
                                    placements: placements.map { ($0.areaID, $0.roomID, $0.column, $0.position) })
        let order = Dictionary(areaPositions.map { ($0.areaID, $0.position) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return arranged(home, order: RoomOrder.ordered(home.map { RoomOrder.key($0.id) }, positions: order), slots: slots)
            .flatMap(\.rooms).filter { seen.insert($0.id).inserted }
    }

    private static func roomIDs(_ sections: [RoomArea.Section]) -> [String: [String]] {
        Dictionary(sections.map { (RoomOrder.key($0.id), $0.rooms.map(\.id)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Arrange Rooms… (E2): open feeds and popovers close, and the cards become movable.
    private func startArranging() {
        cameraViewer.close(on: cameraScreenID)
        shownLights = nil
        shownPresence = nil
        withAnimation(.snappy) {
            arranging = RoomArrangeSession(homeOrders: Self.roomIDs(homeSections), homeAreaOrder: homeAreaOrder,
                                           slots: savedSlots, areaOrder: savedAreaOrder,
                                           spacing: RoomShortcutSizing.cardSpacing)
        }
    }

    /// Done saves the session's columns and area order (E5, F4); Cancel (`save: false`) drops
    /// this session's moves.
    private func endArranging(save: Bool) {
        if save, var session = arranging {
            let current = Self.roomIDs(homeSections)
            session.update(home: current, areas: homeAreaOrder)
            RoomOrderStore.save(session, current: current, positions: shownPositions, placements: shownPlacements,
                                areas: shownAreaPositions, in: modelContext)
        }
        showsSortAreas = false
        withAnimation(.snappy) {
            arranging = nil
            draggedCard = nil
            dropTarget = nil
        }
        cardFrames = [:]
        zoneFrames = [:]
    }

    /// The cards' heights in an area, as last laid out, for placing rooms never placed as the
    /// layout does.
    private func heights(in area: String) -> [String: CGFloat] {
        Dictionary(cardFrames.filter { $0.key.area == area }.map { ($0.key.room, $0.value.height) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// An area's columns now, while arranging: its three-column arrangement, and the columns shown.
    private func columns(in area: String, rooms: [String], shown: Int) -> AreaColumns {
        guard let arranging else { return AreaColumns(arranged: [], shown: [], shownCount: shown) }
        let heights = heights(in: area)
        return AreaColumns(arranged: arranging.columns(in: area, rooms: rooms, heights: heights),
                           shown: RoomColumns.shownColumns(rooms, slots: arranging.slots[area] ?? [:], heights: heights,
                                                           shown: shown, spacing: arranging.spacing),
                           shownCount: RoomColumns.shownCount(shown))
    }

    private func columns(in area: String, shown: Int) -> AreaColumns {
        let rooms = page().sections.first(where: { RoomOrder.key($0.id) == area })?.rooms.map(\.id) ?? []
        return columns(in: area, rooms: rooms, shown: shown)
    }

    /// What's under the finger in `card`'s area (F2): another card, else a column's drop zone.
    private func dropTarget(for card: RoomCardKey, at location: CGPoint?) -> ArrangeTarget? {
        guard let location else { return nil }
        if let room = cardFrames.first(where: { key, frame in
            key.area == card.area && key != card && frame.contains(location)
        })?.key {
            return .room(room)
        }
        return zoneFrames.first { key, frame in key.area == card.area && frame.contains(location) }.map { .zone($0.key) }
    }

    /// `canMove`: the three columns show, so rooms can move.
    private func dragChanged(_ card: RoomCardKey, at location: CGPoint?, canMove: Bool) {
        guard canMove else { return clearDrag(card) }
        if draggedCard != card { draggedCard = card }
        let target = dropTarget(for: card, at: location)
        if dropTarget != target { dropTarget = target }
    }

    /// A card dropped on another in its area takes that card's spot in its column; dropped on a
    /// column's drop zone it goes to the very bottom of that column (F2); anywhere else it goes
    /// back. Nothing moves unless the three columns show.
    private func dragEnded(_ card: RoomCardKey, at location: CGPoint?, canMove: Bool) {
        if canMove {
            let heights = heights(in: card.area)
            withAnimation(.snappy) {
                switch dropTarget(for: card, at: location) {
                case .room(let target): arranging?.move(card.room, onto: target.room, in: card.area, heights: heights)
                case .zone(let zone): arranging?.move(card.room, toColumn: zone.column, in: card.area, heights: heights)
                case nil: break
                }
            }
        }
        clearDrag(card)
    }

    /// The screen narrowed below three columns while arranging (the iPad turned to portrait): a
    /// drag in progress ends without a drop and the zones go; moves already made stay.
    private func roomMovesChanged(_ canMove: Bool) {
        guard !canMove else { return }
        draggedCard = nil
        dropTarget = nil
        zoneFrames = [:]
    }

    /// A drag that ended without a drop (the system cancelled it): nothing moves.
    private func clearDrag(_ card: RoomCardKey) {
        guard draggedCard == card else { return }
        draggedCard = nil
        dropTarget = nil
    }

    /// The home changed while arranging: the session takes in added and removed rooms and areas,
    /// and a drag whose card left the page ends, so scrolling comes back.
    private func homeChanged(_ current: [String: [String]]) {
        guard arranging != nil else { return }
        arranging?.update(home: current, areas: homeAreaOrder)
        cardFrames = cardFrames.filter { current[$0.key.area]?.contains($0.key.room) ?? false }
        zoneFrames = zoneFrames.filter { current[$0.key.area] != nil }
        if let card = draggedCard, !(current[card.area]?.contains(card.room) ?? false) {
            draggedCard = nil
            dropTarget = nil
        } else if let target = dropTarget, !target.isIn(current) {
            dropTarget = nil
        }
    }

    /// VoiceOver's moves (F5): Move Earlier and Later, within a column and then across to the
    /// neighbouring one, and Move to Column N, with the new place read out.
    private func move(_ card: RoomCardKey, _ move: ArrangeableCard.Move, name: String, shown: Int) {
        let heights = heights(in: card.area)
        withAnimation(.snappy) {
            switch move {
            case .earlier: arranging?.moveEarlier(card.room, in: card.area, heights: heights)
            case .later: arranging?.moveLater(card.room, in: card.area, heights: heights)
            case .toColumn(let column): arranging?.move(card.room, toColumn: column, in: card.area, heights: heights)
            }
        }
        guard let place = columns(in: card.area, shown: shown).placeText(card.room) else { return }
        AccessibilityNotification.Announcement(String(localized: "\(name), \(place)")).post()
    }

    private func arrangeCard(_ room: RoomSnapshot, area: String, columns: AreaColumns) -> ArrangeableCard {
        let key = RoomCardKey(area: area, room: room.id)
        let arranged = columns.arranged
        // Rooms move only where the three columns show: elsewhere no drag
        // and no VoiceOver moves.
        let canMove = RoomColumns.canMoveRooms(shown: columns.shownCount)
        var moves: [ArrangeableCard.Move] = []
        if canMove {
            if RoomColumns.canMoveEarlier(room.id, in: arranged) { moves.append(.earlier) }
            if RoomColumns.canMoveLater(room.id, in: arranged) { moves.append(.later) }
            let column = RoomColumns.find(room.id, in: arranged)?.column
            moves += arranged.indices.filter { $0 != column }.map { .toColumn($0) }
        }
        let shown = columns.shownCount
        return ArrangeableCard(
            editing: arranging != nil, canMove: canMove, name: room.name,
            place: columns.placeText(room.id) ?? "",
            moves: moves, isTarget: dropTarget == .room(key), space: arrangeSpace,
            onFrame: { cardFrames[key] = $0 },
            onDrag: { dragChanged(key, at: $0, canMove: canMove) },
            onDrop: { dragEnded(key, at: $0, canMove: canMove) },
            onCancel: { clearDrag(key) },
            onMove: { move(key, $0, name: room.name, shown: shown) })
    }

    /// A column's drop zone while arranging (F2).
    private func dropZone(_ zone: RoomZoneKey) -> some View {
        RoomDropZone(isTarget: dropTarget == .zone(zone))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(arrangeSpace)) } action: { zoneFrames[zone] = $0 }
            .onDisappear { zoneFrames[zone] = nil }
    }

    /// The Sort Areas list's rows (F4), in the session's order.
    private func sortAreas(_ session: RoomArrangeSession) -> [SortAreasList.Area] {
        let names = Dictionary(homeSections.map { section in
            (RoomOrder.key(section.id), section.area?.name ?? String(localized: "Other Rooms"))
        }, uniquingKeysWith: { first, _ in first })
        return session.areaOrder.compactMap { key in names[key].map { SortAreasList.Area(id: key, name: $0) } }
    }

    private var rooms: [RoomSnapshot] {
        #if DEBUG
        source.rooms(mediaBridge)
        #else
        source.rooms()
        #endif
    }

    private func previewsNowPlaying(_ device: Device) -> Bool {
        #if DEBUG
        isSample && (device.id == "media-bridge:sample-tv"
            && ProcessInfo.processInfo.arguments.contains("-sampleNowPlaying")
            // `-samplePurifier "<name>"`: that purifier's popover (17).
            || device.kind == .purifier && UserDefaults.standard.string(forKey: "samplePurifier") == device.name
            // `-sampleFan "<name>"`: that fan's popover (18).
            || device.kind == .fan && UserDefaults.standard.string(forKey: "sampleFan") == device.name
            // `-sampleHumidifier "<name>"`: that humidifier's popover (22).
            || device.kind == .humidifier && UserDefaults.standard.string(forKey: "sampleHumidifier") == device.name)
        #else
        false
        #endif
    }

    private func roomScreen(_ destination: RoomDestination) -> some View {
        RoomScreenDestination(source: source, destination: destination)
    }

    /// Goes to a suggestion's room with its card open (P4, S13).
    private var suggestionOpener: OpenSuggestion {
        let suggestions = suggestions, lights = $shownLights, house = $showHouse, room = $suggestedRoom
        return OpenSuggestion(suggestions) { id, name, show in
            lights.wrappedValue = nil
            house.wrappedValue = false
            show()
            room.wrappedValue = RoomDestination(id: id, name: name)
        }
    }

    /// The tap that starts the house's run, or opens the one there is (W1, Q1, Q5).
    private func suggestForHouse() {
        if let house, let suggestions, house.phase == .idle {
            house.start(.init(source: source, context: modelContext, library: library, suggestions: suggestions))
        }
        showHouse = true
    }

    /// Goes to the room, with an automation open or a new one started, from a remote's ••• (27).
    private func automationRequester(_ destination: RoomDestination) -> RequestAutomation {
        let room = $suggestedRoom
        return RequestAutomation { request in
            var destination = destination
            destination.request = request
            room.wrappedValue = destination
        }
    }

    /// The device types no card shows, for Other Device Types.
    fileprivate static func inventory(rooms: [RoomSnapshot], unassigned: RoomSnapshot?,
                                      allSaved: [RoomLights]) -> [DeviceTypeInventory.Entry] {
        var shown: Set<DeviceInventory.DeviceType> = []
        var examples: [DeviceInventory.Discovered] = []
        for room in rooms {
            let choices = RoomLightsEditing.choices(of: RoomLightsEditing.find(room.id, in: allSaved))
            let arranged = RoomArrangement.arrange(room, choices)
            shown.formUnion(DeviceInventory.cardTypes(in: arranged))
            shown.formUnion(room.sensors.filter { $0.kind.isPresence }.map { .sensor($0.kind) })
            if arranged.scenes.contains(where: { choices.isVacuum($0.id) }) {
                shown.insert(.category(.cleaning))
            }
            examples += DeviceInventory.examples(in: room, choices: choices, arranged: arranged)
        }
        if let unassigned {
            let choices = RoomLightsEditing.choices(of: RoomLightsEditing.find(unassigned.id, in: allSaved))
            examples += DeviceInventory.examples(in: unassigned, choices: choices,
                                                  arranged: RoomArrangement.arrange(unassigned, choices))
        }
        let remaining = DeviceInventory.undisplayed(examples, shown: shown)
        return DeviceInventory.Category.allCases.flatMap { category in
            remaining.filter { $0.category == category }.map { DeviceTypeInventory.Entry(device: $0) }
        }
    }

    private func roomsScrollView(viewportWidth: CGFloat, page: Page) -> some View {
        let contentWidth = max(0, min(viewportWidth, pageWidthLimit) - 2 * pageInset)
        let columnCount = shortcutSizing.roomColumns(in: contentWidth, accessibilitySize: typeSize.isAccessibilitySize)
        let _ = ViewSignposts.roomsGrid()
        return ScrollView {
            let sections = page.sections
            VStack(alignment: .leading, spacing: 24) {
                if sections.isEmpty {
                    emptyRooms
                } else {
                    ForEach(sections) { section in
                        let key = RoomOrder.key(section.id)
                        let columns = columns(in: key, rooms: section.rooms.map(\.id), shown: columnCount)
                        let slots = (arranging?.slots ?? page.savedSlots)[key] ?? [:]
                        VStack(alignment: .leading, spacing: 8) {
                            if let name = section.area?.name {
                                heading(Text(name))
                            } else if sections.count > 1 {
                                heading(Text("Other Rooms"))
                            }
                            RoomColumnsLayout(columns: columnCount, spacing: RoomShortcutSizing.cardSpacing) {
                                ForEach(section.rooms, id: \.id) { room in
                                    roomTile(room, store: page.stores[room.id], areaID: section.id, vacuumSources: page.vacuumSources,
                                             doorLocks: page.doorLocks(for: room))
                                        .modifier(arrangeCard(room, area: key, columns: columns))
                                        .roomColumnsItem(.room(slots[room.id]))
                                }
                                if arranging != nil, RoomColumns.canMoveRooms(shown: columnCount) {
                                    // One zone at the very bottom of each of the three columns.
                                    ForEach(0..<RoomColumns.count, id: \.self) { column in
                                        dropZone(RoomZoneKey(area: key, column: column))
                                            .roomColumnsItem(.zone(column))
                                    }
                                }
                            }
                        }
                        // The dragged card draws over the areas below its own.
                        .zIndex(draggedCard?.area == key ? 1 : 0)
                    }
                }

                if case .live(let home) = source, let room = page.unassigned {
                    let unassignedStore = page.stores[room.id] ?? home.store(for: room.id)
                    let existing = RoomLightsEditing.find(room.id, in: allSaved)
                    let choices = RoomLightsEditing.choices(of: existing)
                    // A lock combined with a door elsewhere shows inside that door (35).
                    let hiddenLocks = page.doorLocks(for: room).hiddenLockIDs
                    let fixtures = RoomArrangement.fixtures(
                        in: room, arranged: RoomArrangement.arrange(room, choices), choices: choices,
                        saved: RoomLightsEditing.state(of: existing)).filter { !hiddenLocks.contains($0.id) }
                    if !fixtures.isEmpty || !room.cameras.isEmpty || !unassignedStore.accessorySettings.isEmpty {
                        let card = cameraCard(room, areaID: nil)
                        RoomFixtureCard(title: "Unassigned Devices") {
                            cameraPanel(for: room, card: card)
                            cameraShortcut(for: room, card: card, store: unassignedStore)
                            ForEach(fixtures) { fixture in
                                RoomFixtureControl(fixture: fixture, store: unassignedStore)
                            }
                            if !unassignedStore.accessorySettings.isEmpty {
                                Button("Accessories…", systemImage: "slider.horizontal.3") {
                                    showUnassignedAccessories = true
                                }
                            }
                        }
                        // Automations › in their popovers, as in a room's card (31).
                        .environment(\.deviceRoom, DeviceRoomContext.make(room: room, existing: existing,
                                                                          store: unassignedStore, writes: writes,
                                                                          context: modelContext))
                        .onScrollVisibilityChange(threshold: 0.01) { visible in
                            if visible { cameraViewer.resume(card) } else { cameraViewer.leave(card) }
                        }
                        .allowsHitTesting(arranging == nil)
                        .accessibilityHidden(arranging != nil)
                    }
                }

                OtherDeviceTypes(rooms: page.rooms, unassigned: page.unassigned, allSaved: allSaved, columns: inventoryColumns)
                    .equatable()
            }
            .coordinateSpace(.named(arrangeSpace))
            .padding(.horizontal, pageInset)
            .padding(.vertical, 12)
            .frame(maxWidth: pageWidthLimit)
            .frame(maxWidth: .infinity)
        }
        .scrollDisabled(draggedCard != nil)
        .onScrollPhaseChange { _, phase in rowsQueue.isScrolling = phase != .idle }
        .onChange(of: RoomColumns.canMoveRooms(shown: columnCount)) { _, canMove in roomMovesChanged(canMove) }
        #if DEBUG
        .modifier(SampleAutoScroll(stores: sampleStores))
        #endif
    }

    #if DEBUG
    private var sampleStores: [SampleHomeStore] {
        if case .sample(let stores) = source { return stores }
        return []
    }
    #endif

    private var unassigned: RoomSnapshot? {
        if let coveredPage { return coveredPage.unassigned }
        if case .live(let home) = source { return home.unassigned }
        return nil
    }

    private var showsUsage: Bool { tabs?.selected == .usage }

    var body: some View {
        let page = coveredPage ?? page()
        GeometryReader { geometry in
            roomsScrollView(viewportWidth: geometry.size.width, page: page)
        }
        .background { roomRows(page) }
        .background { notRespondingWatch(page) }
        .environment(\.openSuggestion, suggestionOpener)
        // The rooms a vacuum's areas can be linked to, in its popover (26b).
        .environment(\.vacuumHome, VacuumHome(rooms: page.rooms, unassigned: page.unassigned))
        .background(Theme.ground)
        .navigationTitle("Rooms")
        .toolbar {
            if let arranging {
                arrangingToolbar(arranging)
            } else {
                pageToolbar(cameraEntries(page.sections, stores: page.stores), isEmpty: page.homeSections.isEmpty)
            }
        }
        .alert("Couldn't Move Room", isPresented: Binding(
            get: { moveFailure != nil },
            set: { if !$0 { moveFailure = nil } }
        ), presenting: moveFailure) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
        .sheet(isPresented: $showSettings) {
            if case .live(let home) = source {
                SettingsSheet(store: home, home: home)
            }
        }
        .sheet(isPresented: $showTemplates) { templatesPage(page) }
        .onChange(of: grouping) { _, _ in groupingChanged() }
        // Kept for the next launch, before the bedtimes are known. By area nothing asks for them.
        .onChange(of: grouping == .template ? bedrooms(in: page.rooms) : nil, initial: true) { _, known in if let known { templates.keep(bedrooms: known) } }
        .onChange(of: arranging != nil, initial: true) { _, isArranging in tabs?.isArranging = isArranging }
        .onChange(of: showsUsage) { _, isShown in
            coveredPage = isShown ? page : nil
            if isShown { cameraViewer.cover(cameraScreenID) }
        }
        .sheet(isPresented: $showUnassignedAccessories) {
            if case .live(let home) = source, let room = home.unassigned {
                RoomAccessoryList(store: home.store(for: room.id))
            }
        }
        .navigationDestination(for: RoomDestination.self) { destination in
            roomScreen(destination)
        }
        // A suggestion's room (P4, S13), from the count on its card or a light's popover.
        .navigationDestination(item: $suggestedRoom) { roomScreen($0) }
        .sheet(item: $shownLights) { room in
            if let store = store(for: room.id) {
                RoomLightDetails(store: store, roomID: room.id, roomName: room.name, writes: writes)
                    .environment(\.openSuggestion, suggestionOpener)
            }
        }
        .sheet(isPresented: $showHouse) {
            SuggestionHousePage(place: .sheet) { showHouse = false }
                .suggestionSheet()
                .environment(\.openSuggestion, suggestionOpener)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cameraViewer.close(on: cameraScreenID) } else { lookAgain() }
        }
        .task { for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged).map({ _ in () }) { lookAgain() } }
        .onChange(of: Self.roomIDs(page.homeSections)) { _, current in homeChanged(current) }
        // Zones HomeKit renames or reorders change Home's area order without changing any
        // area's rooms; Reset then uses the order as it is now.
        .onChange(of: page.homeAreaOrder) { _, _ in homeChanged(Self.roomIDs(homeSections)) }
        .onAppear {
            cameraViewer.uncover(cameraScreenID)
            // A scroll that was under way as the page went isn't any more.
            rowsQueue.isScrolling = false
            lookAgain()
        }
        .onDisappear {
            // Behind the Usage tab it's kept as it is, with its cameras stopped (P3d).
            if showsUsage { cameraViewer.cover(cameraScreenID) } else { cameraViewer.close(on: cameraScreenID) }
            // Leaving the page any other way than Done drops the session's moves, as Cancel does.
            if arranging != nil { endArranging(save: false) }
        }
        #if DEBUG
        .task { await applySampleArrangeArguments() }
        .task { await openSampleHouse() }
        .task {
            guard isSample, SampleTemplates.page != nil, AppRole.current == .setup else { return }
            try? await Task.sleep(for: .seconds(1))
            showTemplates = true
        }
        .task {
            guard isSample, SampleNotResponding.state == .dismissed, AppRole.current == .setup, SampleNotResponding.opens(.list) else { return }
            try? await Task.sleep(for: .seconds(1))
            showsDismissedAlerts = true
        }
        .homeUsageStep { if case .open = $0 { tabs?.selected = .usage } }
        #endif
    }

    // MARK: Suggestions on the cards (F43)

    /// Each room once, however many areas it's in.
    @ViewBuilder private func roomRows(_ page: Page) -> some View {
        if AppRole.current == .setup {
            ForEach(page.rooms, id: \.id) { room in
                if let store = page.stores[room.id] {
                    RoomRowsWatch(room: room, store: store, allSaved: allSaved, queue: rowsQueue, place: place, today: today, isActive: scenePhase != .background)
                        .equatable()
                }
            }
        }
    }

    // MARK: Templates (F3.38)

    private func templatesPage(_ page: Page) -> some View {
        let bedrooms = bedrooms(in: page.rooms) ?? templates.bedrooms, looks = StandardSetStore.shared.looks
        var seen: Set<String> = []
        let rooms = page.sections.flatMap(\.rooms).filter { seen.insert($0.id).inserted }.map { room in
            TemplateRoom(id: room.id, name: room.name, look: looks[room.id] ?? TemplateLook(room, page: TemplatePage(automaticTemplate(for: room, bedrooms: bedrooms))),
                         count: RoomSuggestionsButton.count(in: room.id, sharing: page.doorLocks(for: room).sharing, suggestions))
        }
        #if DEBUG
        let first = SampleTemplates.page ?? .home, open = SampleTemplates.open
        #else
        let first = TemplatePage.home, open: TemplatesPage.Opened? = nil
        #endif
        return TemplatesPage(store: StandardSetStore.shared.templates, rooms: rooms, hasThermostat: page.rooms.contains { !$0.thermostats.isEmpty }, page: first, open: open) { room in
            showTemplates = false
            suggestedRoom = RoomDestination(id: room.id, name: room.name)
        }
    }

    // MARK: Not Responding (P3g)

    @ViewBuilder private func notRespondingWatch(_ page: Page) -> some View {
        if AppRole.current == .setup {
            NotRespondingWatch(model: notResponding, quiet: quietDevices(page), isLoaded: isHomeLoaded, isActive: scenePhase != .background, queue: rowsQueue)
        }
    }

    private var isHomeLoaded: Bool {
        if case .live(let home) = source { return home.access == .ready && !home.rooms.isEmpty }
        return true
    }

    /// Every device that doesn't respond now, once, in the areas' order (F61, G7). The sample home has none unless asked.
    private func quietDevices(_ page: Page) -> [QuietDevice] {
        #if DEBUG
        if isSample { return SampleNotResponding.state?.devices(in: page.rooms.map { ($0.id, $0.name) }) ?? [] }
        #endif
        guard !isSample else { return [] }
        // By template the areas' order is only worked out when there's a device to list.
        let rooms = if grouping == .area { page.sections.flatMap(\.rooms) } else if page.rooms.contains(where: { $0.accessoryIdentities.contains { !$0.reachable } }) {
            Self.byArea(page.rooms, areas: areas, positions: savedPositions, placements: savedPlacements, areaPositions: savedAreaPositions)
        } else { [RoomSnapshot]() }
        var seen: Set<UUID> = []
        return (rooms + [page.unassigned].compactMap(\.self)).flatMap { room in
            room.accessoryIdentities.filter { !$0.reachable && seen.insert($0.id).inserted }.map {
                QuietDevice(id: $0.id, name: $0.name, roomID: room.id, roomName: roomName(for: room), symbol: $0.symbol ?? "sensor.fill",
                            since: $0.unreachableSince, opensRoom: room.id != page.unassigned?.id)
            }
        }
    }

    private func openRoom(of device: QuietDevice) {
        showsDismissedAlerts = false
        suggestedRoom = RoomDestination(id: device.roomID, name: device.roomName)
    }

    /// The day, and the place that Home Usage may have saved since.
    private func lookAgain() {
        let now = Calendar.current.startOfDay(for: .now), saved = StandardRoom.place(page().stores.values.first)
        if today != now { today = now }
        if place != saved { place = saved }
    }

    #if DEBUG
    private static var openedSampleHouse = false

    /// `-sampleSuggestHouse` (W1): Suggest Changes for the whole sample home.
    private func openSampleHouse() async {
        // `-sampleOpenFirst "<name>"`: what a tap on that room's count does (F43), once it has one.
        if isSample, let name = UserDefaults.standard.string(forKey: "sampleOpenFirst"), let room = page().rooms.first(where: { $0.name == name }) {
            for _ in 0..<60 where RoomSuggestionsButton.count(in: room.id, suggestions) == 0 { try? await Task.sleep(for: .milliseconds(250)) }
            // The recording's rows come a little later.
            try? await Task.sleep(for: .seconds(2))
            guard !Self.openedSampleHouse else { return }
            Self.openedSampleHouse = true
            return suggestionOpener.openFirst(room.id, room.name)
        }
        guard isSample, SampleSuggestions.opensHouse, AppRole.current == .setup, !Self.openedSampleHouse else { return }
        Self.openedSampleHouse = true
        suggestForHouse()
        guard SampleSuggestions.houseState == .stopped, let house else { return }
        for await phase in Observations({ house.phase }) {
            if case .checking(_, let number, _) = phase, number > 1 { return house.stop() }
        }
    }

    private static var appliedSampleArrangeArguments = false

    /// Sample home only, for screenshots without touch: `-sampleArrangeOutdoors` arranges
    /// Outdoors as Courtyard and Terrace stacked, Patio beside them and the third column blank,
    /// through Arrange Rooms and Done; `-sampleArranging` opens Arrange Rooms, and
    /// `-sampleSortAreas` also opens Sort Areas.
    private func applySampleArrangeArguments() async {
        let arguments = ProcessInfo.processInfo.arguments
        // Once per launch, not on every return to the page.
        guard isSample, arranging == nil, !Self.appliedSampleArrangeArguments else { return }
        Self.appliedSampleArrangeArguments = true
        // `-sampleHomeUsage` (P3d, F50): the Usage tab, on the page `HomeUsageOpening` reads.
        if arguments.contains("-sampleHomeUsage") { tabs?.selected = .usage }
        if arguments.contains("-sampleArrangeOutdoors"),
           let outdoors = homeSections.first(where: { $0.area?.name == "Outdoors" }) {
            let key = RoomOrder.key(outdoors.id)
            let ids = Dictionary(outdoors.rooms.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
            startArranging()
            if let terrace = ids["Terrace"], let patio = ids["Patio"] {
                arranging?.move(terrace, toColumn: 0, in: key, heights: [:])
                arranging?.move(patio, toColumn: 1, in: key, heights: [:])
            }
            endArranging(save: true)
        }
        if arguments.contains("-sampleArranging") {
            startArranging()
            guard arguments.contains("-sampleSortAreas") else { return }
            // The popover needs its button in the bottom bar first.
            try? await Task.sleep(for: .seconds(1))
            showsSortAreas = true
        }
    }
    #endif

    @ToolbarContentBuilder private func pageToolbar(_ entries: [RoomCameraViewer.Entry], isEmpty: Bool) -> some ToolbarContent {
        if !entries.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                if cameraViewer.showsAll {
                    Button("Hide All Cameras", systemImage: "video.slash") { cameraViewer.hideAll() }
                } else {
                    Button("Show All Cameras", systemImage: "video") {
                        guard scenePhase == .active else { return }
                        cameraViewer.showAll(entries)
                    }
                }
            }
        }
        if notResponding.entry == .icon {
            ToolbarItem(placement: .primaryAction) {
                NotRespondingButton(model: notResponding, open: openRoom(of:))
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Menu("Group By", systemImage: "square.grid.2x2") {
                    Picker("Group By", selection: $grouping) {
                        ForEach(RoomGrouping.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Button("Arrange Rooms…", systemImage: "rectangle.3.group") { startArranging() }
                    .disabled(isEmpty)
                if AppRole.current == .setup {
                    Button("Templates…", systemImage: "slider.horizontal.3") { showTemplates = true }
                        .disabled(isEmpty)
                }
                if notResponding.entry == .menu {
                    Button("Dismissed Alerts", systemImage: "bell.slash") { showsDismissedAlerts = true }
                }
                if case .live = source {
                    Button("Show in Home", systemImage: "house") { openURL(HomeLinks.homeApp) }
                    Button("Settings…", systemImage: "gearshape") { showSettings = true }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .popover(isPresented: $showsDismissedAlerts) {
                DismissedAlertsPage(model: notResponding, open: openRoom(of:))
                    .onChange(of: notResponding.dismissed.isEmpty) { _, isEmpty in if isEmpty { showsDismissedAlerts = false } }
            }
        }
    }

    /// While arranging (E2, F4): Cancel at the top left drops this session's moves, Done at the
    /// top right saves them, and at the bottom center Sort Areas opens the areas' list and Reset
    /// puts Home's room and area order back (saved on Done).
    @ToolbarContentBuilder private func arrangingToolbar(_ session: RoomArrangeSession) -> some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", systemImage: "xmark", role: .cancel) { endArranging(save: false) }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done", systemImage: "checkmark", role: .confirm) { endArranging(save: true) }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button(grouping == .area ? "Sort Areas" : "Sort Templates") { showsSortAreas = true }
                .disabled(session.areaOrder.count < 2)
                .popover(isPresented: $showsSortAreas) {
                    SortAreasList(title: grouping == .area ? "Sort Areas" : "Sort Templates", areas: sortAreas(session)) { source, destination in
                        withAnimation(.snappy) { arranging?.moveAreas(fromOffsets: source, toOffset: destination) }
                    } moveBy: { area, offset in
                        withAnimation(.snappy) { arranging?.moveArea(area, by: offset) }
                    }
                }
        }
        ToolbarSpacer(.fixed, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button("Reset to Home's Order") {
                withAnimation(.snappy) { arranging?.resetToHomeOrder() }
            }
            .disabled(session.isInHomeOrder)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
    }

    private func heading(_ text: Text) -> some View {
        text.font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func roomTile(_ room: RoomSnapshot, store: (any HomeStore)?, areaID: String?, vacuumSources: [RoomVacuumSource],
                                       doorLocks: RoomDoorLocks) -> some View {
        if let store {
            let destination = RoomDestination(id: room.id, name: room.name)
            let camera = cameraCard(room, areaID: areaID)
            let cardKey = RoomCardKey(area: RoomOrder.key(areaID), room: room.id)
            RoomCard(room: room, store: store, existing: RoomLightsEditing.find(room.id, in: allSaved),
                     cleaningMapping: cleaningMappings.first { $0.roomID == room.id },
                     destination: destination, writes: writes, camera: camera, cameraViewer: cameraViewer,
                     cameraName: roomName(for: room), cameraRequest: { cameraRequest(for: $0, in: room.id) },
                     cameraStill: { cameraStill(for: $0, in: room.id) },
                     vacuumSources: vacuumSources, sizing: shortcutSizing,
                     showsPresence: Binding(
                        get: { shownPresence == destination },
                        set: { if $0 { shownPresence = destination } else if shownPresence == destination { shownPresence = nil } }),
                     showLights: { shownLights = destination },
                     previewsNowPlaying: previewsNowPlaying,
                     move: RoomCardMove(
                        destinations: moveDestinations(for: room.id, from: areaID), pending: pendingMoves[cardKey],
                        enabled: arranging == nil,
                        choosing: Binding(
                            get: { choosingArea == cardKey },
                            set: { if $0 { choosingArea = cardKey } else if choosingArea == cardKey { choosingArea = nil } }),
                        perform: { move(room, from: areaID, to: $0, camera: camera) },
                        template: templateChoice(for: room, in: areaID, camera: camera)),
                     doorLocks: doorLocks, storeForRoom: { self.store(for: $0) })
            .equatable()
            .environment(\.requestAutomation, automationRequester(destination))
        }
    }

    // MARK: Change Template (F61)

    /// The card's list of templates, in place of Move to Area. Only this app changes (G4).
    private func templateChoice(for room: RoomSnapshot, in areaID: String?, camera: RoomCameraViewer.Card) -> RoomCardTemplate? {
        guard grouping == .template, let shown = areaID.flatMap(RoomTemplateGroup.init(areaID:)) else { return nil }
        return RoomCardTemplate(chosen: templates.chosen[room.id]) { template in
            choosingArea = nil
            guard template != templates.chosen[room.id] else { return }
            let new = template ?? automaticTemplate(for: room, bedrooms: bedrooms(in: rooms) ?? templates.bedrooms)
            if new != shown {
                // As after Move to Area: it's placed there like a room never placed.
                cameraViewer.close(in: camera)
                RoomOrderStore.roomMoved(room.id, areas: [shown.areaID, new.areaID], positions: savedPositions, placements: savedPlacements, in: modelContext)
            }
            withAnimation(.snappy) { templates.choose(template, for: room.id) }
        }
    }

    // MARK: Move to Area

    /// Where a room shown in `areaID` can move: HomeKit zones, so only in the real home.
    private func moveDestinations(for roomID: String, from areaID: String?) -> [RoomArea?] {
        guard case .live = source, grouping == .area, unassigned?.id != roomID else { return [] }
        return RoomMove.destinations(for: roomID, from: areaID, areas: areas)
    }

    /// Moves the room in HomeKit. The card stays in its area, marked as moving, until HomeKit
    /// confirms; then the room's saved spots in both areas are cleared, so it joins the new area
    /// like a room never placed (first empty column, else the shortest).
    private func move(_ room: RoomSnapshot, from areaID: String?, to area: RoomArea?, camera: RoomCameraViewer.Card) {
        guard case .live(let home) = source else { return }
        let key = RoomCardKey(area: RoomOrder.key(areaID), room: room.id)
        let target = area?.name ?? String(localized: "No Area")
        let from = areas.first { $0.id == areaID }?.name ?? String(localized: "No Area")
        pendingMoves[key] = target
        Task {
            let outcome = await home.moveRoom(room.id, from: areaID, to: area?.id)
            pendingMoves[key] = nil
            switch outcome {
            case .moved:
                // The card in the old area goes away; so does its feed.
                cameraViewer.close(in: camera)
                RoomOrderStore.roomMoved(room.id, areas: [key.area, RoomOrder.key(area?.id)],
                                         positions: savedPositions, placements: savedPlacements, in: modelContext)
            case .failed:
                moveFailure = MoveFailure(message: String(localized:
                    "HomeKit didn't move \(room.name) to \(target). It's still in \(from)."))
            case .partlyMoved:
                RoomOrderStore.roomMoved(room.id, areas: [RoomOrder.key(area?.id)],
                                         positions: savedPositions, placements: savedPlacements, in: modelContext)
                moveFailure = MoveFailure(message: String(localized:
                    "HomeKit only partly moved \(room.name) to \(target). Check its area in the Home app."))
            }
        }
    }

    private struct MoveFailure: Identifiable {
        let id = UUID()
        let message: String
    }

    @ViewBuilder private var emptyRooms: some View {
        if case .live(let home) = source {
            switch home.homeAccess {
            case .waiting:
                ProgressView().frame(maxWidth: .infinity)
            case .denied:
                ContentUnavailableView("No Home Access", systemImage: "house.slash",
                                       description: Text("Allow Home App in Settings › Privacy & Security › HomeKit."))
            case .noHome:
                ContentUnavailableView("No Home", systemImage: "house",
                                       description: Text("Set up a home in the Home app first."))
            case .ready, .noRoom:
                ContentUnavailableView("No Rooms", systemImage: "square.dashed",
                                       description: Text("Add rooms in the Home app to see them here."))
            }
        }
    }

}

#if DEBUG
/// `-sampleAutoScroll` (debug, with `-sampleHome`; 32, S1): 3 s after Rooms appears, scrolls to
/// the end and back five times, 3 s each way, for scroll profiles that can be repeated. With
/// `-sampleTicks` too, a sample room's reading arrives again every 1.5 s while it scrolls, as
/// the real home's updates do.
private struct SampleAutoScroll: ViewModifier {
    private static let scrolls = ProcessInfo.processInfo.arguments.contains("-sampleAutoScroll")
        || holds
    /// `-sampleScrollHold`: scroll to the end once and stay, to measure the page with the top
    /// cards off the screen (32, S2).
    private static let holds = ProcessInfo.processInfo.arguments.contains("-sampleScrollHold")
    private static let ticks = ProcessInfo.processInfo.arguments.contains("-sampleTicks")
    let stores: [SampleHomeStore]
    @State private var position = ScrollPosition(edge: .top)

    func body(content: Content) -> some View {
        if Self.scrolls {
            content
                .scrollPosition($position)
                .task {
                    try? await Task.sleep(for: .seconds(3))
                    if Self.holds {
                        position.scrollTo(edge: .bottom)
                        return
                    }
                    for _ in 0..<5 {
                        withAnimation(.linear(duration: 3)) { position.scrollTo(edge: .bottom) }
                        try? await Task.sleep(for: .seconds(3.5))
                        withAnimation(.linear(duration: 3)) { position.scrollTo(edge: .top) }
                        try? await Task.sleep(for: .seconds(3.5))
                    }
                }
                .task {
                    guard Self.ticks else { return }
                    let ticking = stores.filter { $0.room?.sensors.isEmpty == false }
                    guard !ticking.isEmpty else { return }
                    try? await Task.sleep(for: .seconds(3))
                    for index in 0..<24 {
                        try? await Task.sleep(for: .seconds(1.5))
                        ticking[index % ticking.count].sampleTick()
                    }
                }
        } else {
            content
        }
    }
}
#endif

/// Other Device Types: what the home has that no card shows (32, S2: its own view, so it's
/// worked out again only when the rooms or their saved choices change, not on every pass of the
/// page). The saved choices are compared by identity: a change inside one is read by this view's
/// own body, which observes it.
private struct OtherDeviceTypes: View, Equatable {
    let rooms: [RoomSnapshot]
    let unassigned: RoomSnapshot?
    let allSaved: [RoomLights]
    let columns: [GridItem]

    static func == (a: Self, b: Self) -> Bool {
        a.rooms == b.rooms && a.unassigned == b.unassigned && a.columns == b.columns
            && a.allSaved.map(ObjectIdentifier.init) == b.allSaved.map(ObjectIdentifier.init)
    }

    var body: some View {
        let inventory = RoomsScreen.inventory(rooms: rooms, unassigned: unassigned, allSaved: allSaved)
        if !inventory.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Other Device Types")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(inventory) { entry in
                        DeviceTypeInventory(entry: entry)
                    }
                }
            }
        }
    }
}

/// A room card in one area: a room in two zones has a card in each.
private struct RoomCardKey: Hashable {
    let area: String
    let room: String
}

/// An area's columns while arranging: the three-column arrangement moves work on, and the columns
/// on screen that VoiceOver reads.
private struct AreaColumns {
    let arranged: [[String]]
    let shown: [[String]]
    let shownCount: Int

    /// "Column 2, 1 of 3" where the three columns show; elsewhere the place in the shown column,
    /// "2 of 5".
    func placeText(_ room: String) -> String? {
        guard let place = RoomColumns.find(room, in: shown) else { return nil }
        let count = shown[place.column].count
        return shownCount == RoomColumns.count
            ? String(localized: "Column \(place.column + 1), \(place.index + 1) of \(count)")
            : String(localized: "\(place.index + 1) of \(count)")
    }
}

/// A column's drop zone in one area (10b, F2), shown only with three columns.
private struct RoomZoneKey: Hashable {
    let area: String
    let column: Int
}

/// What a dragged card is over: another card in its area, or one of its area's drop zones.
private enum ArrangeTarget: Hashable {
    case room(RoomCardKey)
    case zone(RoomZoneKey)

    /// Still on the page, given each area's rooms.
    func isIn(_ current: [String: [String]]) -> Bool {
        switch self {
        case .room(let key): current[key.area]?.contains(key.room) ?? false
        case .zone(let key): current[key.area] != nil
        }
    }
}

/// The end of a column while arranging (10b, F2): a dashed accent outline with "Drop Here", filled
/// while a card is over it. A room dropped here goes to the bottom of the column. VoiceOver moves
/// rooms with each card's Move to Column actions instead.
private struct RoomDropZone: View {
    let isTarget: Bool

    @ScaledMetric(relativeTo: .subheadline) private var height = 64.0
    private let corner: CGFloat = 16

    var body: some View {
        Text("Drop Here")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity, minHeight: height)
            .background {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Theme.accent.opacity(isTarget ? 0.12 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(isTarget ? 1 : 0.5),
                                  style: StrokeStyle(lineWidth: 2, dash: isTarget ? [] : [6, 5]))
            }
            .animation(.snappy, value: isTarget)
            .accessibilityHidden(true)
    }
}

/// Sort Areas (10b, F4): the areas in a native list with drag handles; the page follows live.
/// VoiceOver gets Move Up and Move Down on each area.
private struct SortAreasList: View {
    struct Area: Identifiable, Equatable {
        let id: String
        let name: String
    }

    let title: LocalizedStringKey
    let areas: [Area]
    let move: (IndexSet, Int) -> Void
    let moveBy: (String, Int) -> Void

    @ScaledMetric(relativeTo: .body) private var rowHeight = 44.0

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .padding(.top, 16)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            List {
                ForEach(Array(areas.enumerated()), id: \.element.id) { index, area in
                    Text(area.name)
                        .accessibilityActions {
                            if index > 0 {
                                Button("Move Up") { moveBy(area.id, -1) }
                            }
                            if index < areas.count - 1 {
                                Button("Move Down") { moveBy(area.id, 1) }
                            }
                        }
                }
                .onMove(perform: move)
                .listRowBackground(Color.clear)
                .listSectionSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
        .frame(width: 300, height: min(CGFloat(areas.count) * (rowHeight + 1) + rowHeight + 32, 480))
        .presentationCompactAdaptation(.popover)
    }
}

/// A room card while arranging (E2–E4, F2, F5): its controls and feed stop responding, it's
/// marked as movable, and a long press lifts it to drag onto another card or a drop zone in its
/// area. VoiceOver reads it as one element with its column and place, and its moves. With fewer
/// than three columns (`canMove` false) it keeps the same look but doesn't lift or offer moves.
private struct ArrangeableCard: ViewModifier {
    enum Move: Hashable {
        case earlier
        case later
        case toColumn(Int)
    }

    let editing: Bool
    /// The three columns show, so the card can be dragged.
    let canMove: Bool
    let name: String
    /// "Column 2, 1 of 3".
    let place: String
    /// The moves that change something, for VoiceOver.
    let moves: [Move]
    let isTarget: Bool
    let space: String
    let onFrame: (CGRect) -> Void
    /// The finger's place in the page while lifted; nil before it moves.
    let onDrag: (CGPoint?) -> Void
    /// The finger lifted, at this place in the page.
    let onDrop: (CGPoint?) -> Void
    /// The lift ended without a drop (the system cancelled the drag).
    let onCancel: () -> Void
    let onMove: (Move) -> Void

    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var lift: CGSize?
    private let corner: CGFloat = 16

    private var drag: some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(space)))
            .updating($lift) { value, state, _ in
                if case .second(true, let drag) = value { state = drag?.translation ?? .zero }
            }
            .onChanged { value in
                if case .second(true, let drag) = value { onDrag(drag?.location) }
            }
            .onEnded { value in
                if case .second(true, let drag) = value { onDrop(drag?.location) }
            }
    }

    func body(content: Content) -> some View {
        let lifted = lift != nil
        content
            .allowsHitTesting(!editing)
            .accessibilityHidden(editing)
            .overlay {
                if editing {
                    ZStack {
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1.5)
                        if isTarget {
                            RoundedRectangle(cornerRadius: corner + 4, style: .continuous)
                                .stroke(Theme.accent, lineWidth: 2)
                                .padding(-4)
                        }
                    }
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if editing {
                    Color.clear
                        .contentShape(.rect(cornerRadius: corner))
                        .gesture(drag, isEnabled: canMove)
                        .accessibilityElement()
                        .accessibilityLabel(name)
                        .accessibilityValue(Text(place))
                        .accessibilityHint(canMove ? Text("Long press and drag onto another room or the end of a column to move it") : Text(verbatim: ""))
                        .accessibilityActions {
                            ForEach(moves, id: \.self) { move in
                                Button(Self.title(move)) { onMove(move) }
                            }
                        }
                }
            }
            .scaleEffect(lifted ? 1.03 : 1)
            .shadow(color: .black.opacity(lifted ? 0.18 : 0), radius: 16, y: 10)
            .offset(lift ?? .zero)
            .animation(.snappy, value: lifted)
            // The card's place without the drag offset, for finding the card under the finger.
            .background {
                if editing {
                    Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { onFrame($0) }
                }
            }
            .onChange(of: lifted) { _, now in
                // A drag the system cancelled ends here, without a drop; after a drop this
                // finds nothing left to clear.
                if !now { onCancel() }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: lifted) { _, now in now }
            .zIndex(lifted ? 1 : 0)
    }

    private static func title(_ move: Move) -> LocalizedStringKey {
        switch move {
        case .earlier: "Move Earlier"
        case .later: "Move Later"
        case .toColumn(let column): "Move to Column \(column + 1)"
        }
    }
}

private struct RoundRoomSymbol: View {
    let image: String
    let color: Color
    let background: Color

    @ScaledMetric private var size = 34.0

    var body: some View {
        Image(systemName: image)
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(color)
            .frame(width: min(size, 52), height: min(size, 52))
            .background(background, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct DeviceTypeInventory: View {
    struct Entry: Identifiable {
        let device: DeviceInventory.Discovered

        var id: DeviceInventory.DeviceType { device.deviceType }
        var category: DeviceInventory.Category { device.category }

        var name: String {
            switch device.deviceType {
            case .sensor(let kind):
                return kind.name
            case .accessory(.purifier): return String(localized: "Air Purifiers")
            case .accessory(.fan): return String(localized: "Fans")
            case .accessory(.humidifier): return String(localized: "Humidifiers")
            case .accessory(.television): return String(localized: "TVs")
            case .accessory(.speaker): return String(localized: "Speakers")
            default:
                switch category {
                case .air: return String(localized: "Air")
                case .media: return String(localized: "TV & Audio")
                case .cleaning: return String(localized: "Cleaning")
                case .sensors: return String(localized: "Sensors")
                case .switches: return String(localized: "Switches & Remotes")
                case .cameras: return String(localized: "Cameras")
                }
            }
        }

        var symbol: String {
            switch category {
            case .air: "fan"
            case .media: "tv"
            case .cleaning: "robotic.vacuum"
            case .sensors: "sensor"
            case .switches: "switch.programmable"
            case .cameras: "video"
            }
        }

        var color: Color {
            switch category {
            case .air: Theme.air
            case .media: Theme.media
            default: Theme.chipText
            }
        }

        var background: Color {
            switch category {
            case .air: Theme.airTint
            case .media: Theme.mediaTint
            default: Theme.off
            }
        }
    }

    let entry: Entry

    var body: some View {
        HStack(spacing: 12) {
            RoundRoomSymbol(image: entry.symbol, color: entry.color, background: entry.background)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.body.weight(.medium))
                Text(entry.device.name).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .groupCard()
        .accessibilityElement(children: .combine)
    }
}
