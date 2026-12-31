import SwiftData
import SwiftUI

// P3d - Home Usage, the Usage tab and from a room's ••• menu (F50):
// a screen of its own with an overview and a page for each kind of device, side by side where there's room.
// `HomeUsageReport` has every number; this only draws them.

/// Home Usage for a home, in its tab, or pushed from a room with that room picked (H13).
struct HomeUsageView: View {
    let source: RoomsScreen.Source
    /// Nil over a room.
    let tabs: HomeTabs?
    @State private var model: HomeUsageModel

    init(source: RoomsScreen.Source, room: HomeUsageRoom? = nil, tabs: HomeTabs? = nil) {
        self.source = source
        self.tabs = tabs
        _model = State(initialValue: HomeUsageModel(room: room, source: source, isTab: tabs != nil))
    }

    var body: some View {
        HomeUsagePage(model: model, place: .overview)
            .background {
                // Behind Rooms it doesn't follow the home.
                if tabs.map({ $0.selected == .usage }) ?? true { HomeUsageFollower(source: source, model: model).equatable() }
            }
    }
}

/// Follows the home while Home Usage is open. The home changes with every value an accessory
/// reports; the screen hears about it only when a device, a room, a choice or a scene's name did.
fileprivate struct HomeUsageFollower: View, Equatable {
    let source: RoomsScreen.Source
    let model: HomeUsageModel

    @Query private var allSaved: [RoomLights]
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @Environment(\.modelContext) private var context
    #if DEBUG
    @Environment(MediaBridgeClient.self) private var mediaBridge: MediaBridgeClient?
    #endif

    /// The home it's about doesn't change while the screen is open; what's in it is observed.
    static func == (a: Self, b: Self) -> Bool { a.model === b.model }

    /// Every room's devices, the unassigned ones too, as their cards show them.
    private var rooms: [RoomSnapshot] {
        #if DEBUG
        var rooms = source.rooms(mediaBridge)
        #else
        var rooms = source.rooms()
        #endif
        if case .live(let home) = source, var room = home.unassigned {
            room.name = String(localized: "Unassigned Devices")
            rooms.append(room)
        }
        return rooms
    }

    /// Each with the icon and color it has until one is chosen (F3g, S11).
    private func automations(_ rooms: [RoomSnapshot]) -> [HomeUsageAutomation] {
        HomeUsageAutomation.make(rooms) { room in
            let parts = RoomParts.now(room, usage)
            let known = StandardSetStore.shared.choices(in: room.id).standard, prefix = "\(room.name) - "
            return { automation in
                let part = parts.part(of: automation), name = StandardKind.shownName(automation, in: room.name, known: known)
                return (AutomationIcons.defaultSymbol(for: automation, part: part), part?.color, name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name)
            }
        }
    }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Follower")
        #endif
        let rooms = rooms
        let saved = Dictionary(allSaved.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
        let devices = HomeUsageDevice.make(rooms, choices: { RoomLightsEditing.choices(of: saved[$0]) }, saved: { RoomLightsEditing.state(of: saved[$0]) },
                                          roles: { StandardSetStore.shared.choices(in: $0).lightKinds })
        Color.clear
            .onChange(of: HomeUsageSensors.make(rooms), initial: true) { _, new in model.sensors = new }
            .onChange(of: devices, initial: true) { _, new in model.found(new) }
            .onChange(of: HomeUsagePatterns.Room.make(rooms, choices: { RoomLightsEditing.choices(of: saved[$0]) }, saved: { RoomLightsEditing.state(of: saved[$0]) }), initial: true) { _, new in model.patternRooms = new }
            .onChange(of: automations(rooms), initial: true) { _, new in model.automations = new }
            .onChange(of: UsageSceneNames.Scenes(rooms), initial: true) { _, new in model.scenes = UsageSceneNames(new) }
            .onChange(of: sleepKey(rooms), initial: true) { _, key in
                guard model.sleepKey != key else { return }
                (model.sleepKey, model.sleeps) = (key, sleeps(rooms, key))
            }
    }

    // MARK: When someone sleeps (F50, C8)

    /// What bedtime and wake-up go by, only for the rooms with a bedtime scene. Reading them goes through
    /// the whole home, so it's done again only for another one of these.
    fileprivate struct SleepKey: Equatable {
        struct Room: Equatable {
            var id: String
            var automations: [RoomAutomation]
            var scenes: [String]
            var morning: BedroomMorning?
        }

        var rooms: [Room]
        var bedtimes: UsageBedtimes?
    }

    private func sleepKey(_ rooms: [RoomSnapshot]) -> SleepKey {
        guard let bedtimes = usage?.knownBedtimes else { return SleepKey(rooms: []) }
        return SleepKey(rooms: rooms.filter { bedtimes.scene(in: UsageID.room($0.name)) != nil }.map { room in
            .init(id: room.id, automations: room.automations, scenes: (room.scenes + room.automationScenes).map { "\($0.id) \($0.name)" }, morning: StandardSetStore.shared.usualMornings[room.id])
        }, bedtimes: bedtimes)
    }

    private func sleeps(_ rooms: [RoomSnapshot], _ key: SleepKey) -> [String: HomeUsageSleep] {
        var sleeps: [String: HomeUsageSleep] = [:]
        for room in key.rooms {
            guard let store = source.store(for: room.id) else { continue }
            sleeps[room.id] = HomeUsageSleep.of(StandardSetStore.shared.read(store, bedtimes: key.bedtimes, place: nil, in: context))
        }
        return sleeps
    }
}

/// What Home Usage's pages share: what's picked, and the numbers for it.
@Observable
final class HomeUsageModel {
    /// The home, for the rooms its suggestions open (P4).
    @ObservationIgnored let source: RoomsScreen.Source?
    /// The whole home's; nil until they're first read.
    private(set) var devices: [HomeUsageDevice]?
    var scenes = UsageSceneNames()
    /// Each room's shades and lights, for its card (Room Patterns).
    var patternRooms: [HomeUsagePatterns.Room] = []
    /// The home's automations, for when they were added or changed (F31).
    var automations: [HomeUsageAutomation] = []
    /// When someone sleeps in a room with a bedtime (F50, C8).
    var sleeps: [String: HomeUsageSleep] = [:]
    /// What they were read for, so coming back to the tab doesn't read them again.
    @ObservationIgnored fileprivate var sleepKey: HomeUsageFollower.SleepKey?
    /// Whether it's the Usage tab, not a page over a room.
    @ObservationIgnored let isTab: Bool
    /// About where the home is, once someone asked for sunrise and sunset (R9).
    private(set) var place: HomeUsagePlace?
    enum PlaceState { case finding, denied, failed }
    private(set) var placeState: PlaceState?
    @ObservationIgnored private let locator = HomeUsageLocator()
    @ObservationIgnored private let isSample: Bool
    var range = HomeUsageOpening.current.range
    var selection: HomeUsageSelection {
        didSet {
            // Another kind beside the overview is another page, and another room has other icons (F34).
            if let old = oldValue.kind, old != selection.kind { readings.clear() }
            if selection.kind != nil, selection.kind != oldValue.kind { beside = nil }
            if selection.kind != oldValue.kind || selection.room?.id != oldValue.room?.id { besideMarked = nil }
            // All rooms' average has its own (F36). A launch argument's are for the room it opens.
            if oldValue.room?.id != selection.room?.id, !isOpeningRoom { readings.clearHours() }
        }
    }
    /// The kind whose page is open over the overview, where there's one column.
    var openKind: HomeUsageKind? {
        didSet { if oldValue == .air, openKind == nil, !isMovingBeside { leftAir() } }
    }
    /// What changed (F50): pushed over the overview where there's one column, with one of them over the
    /// list, or beside it.
    var openChanges: HomeUsageShownChanges?
    var openChange: String?
    var beside: HomeUsageShownChanges?
    /// The marked change in the Air page's place beside the overview (F47), and which readings it compares.
    var besideMarked: HomeUsageMarkedPlace?
    var markedSetting = HomeUsageOpening.current.markedSetting
    @ObservationIgnored private var isMovingBeside = false
    @ObservationIgnored private var isOpeningRoom = false
    /// The Air page's reading, and its first card's icons (F34). It goes when the page does.
    @ObservationIgnored let readings: HomeUsageReadingChoice
    /// The rooms with sensors for that page, whether or not the overview has them.
    var sensors: [HomeUsageSensors] = [] {
        didSet { openRoom() }
    }
    /// The types hidden from the card with all of them, for each room.
    var hidden: HomeUsageHidden
    /// The last that was worked out, and what for. It stays up until the next is ready.
    private(set) var answer: UsageLibrary.HomeAnswer?
    private var answered: (range: HomeUsageRange, room: String?)?
    @ObservationIgnored private var opening: HomeUsageOpening?

    init(room: HomeUsageRoom? = nil, source: RoomsScreen.Source? = nil, isTab: Bool = false, hidden: HomeUsageHidden? = nil, opening: HomeUsageOpening = .current) {
        self.source = source
        self.isTab = isTab
        let isSample = if case .sample = source { true } else { false }
        self.isSample = isSample
        self.hidden = hidden ?? HomeUsageHidden(isSample: isSample)
        readings = HomeUsageReadingChoice(opening)
        // The sample home is somewhere made up.
        if isSample { place = opening.showsSun ? Self.samplePlace : nil } else if source != nil { place = HomeUsagePlaceStore().place }
        self.opening = opening
        selection = HomeUsageSelection(room: room, kind: opening.kind, parts: opening.parts, lights: opening.lights, doors: opening.doors)
    }

    /// On the clock's own longitude, so its days are light at the usual hours.
    private static var samplePlace: HomeUsagePlace { .sample }

    /// From a tap only (R9).
    func findPlace() {
        guard placeState != .finding else { return }
        if isSample {
            place = Self.samplePlace
            return
        }
        placeState = .finding
        locator.find { [weak self] answer in
            guard let self else { return }
            switch answer {
            case .found(let found):
                HomeUsagePlaceStore().save(found)
                (place, placeState) = (found, nil)
            case .denied: placeState = .denied
            case .failed: placeState = .failed
            }
        }
    }

    /// The numbers on screen are for what was picked before.
    var isBehind: Bool { answered.map { $0.range != range || $0.room != selection.room?.id } ?? false }

    /// The room the numbers on screen are for; nil for all of them.
    var shownRoom: String? { answered?.room }

    func found(_ devices: [HomeUsageDevice]) {
        self.devices = devices
        openRoom()
    }

    /// A launch argument's room, by name.
    private func openRoom() {
        guard let name = opening?.room, selection.room == nil, let devices,
              let room = devices.first(where: { $0.room == name }).map({ HomeUsageRoom(id: $0.roomID, name: $0.room) }) ?? sensors.first(where: { $0.room.name == name })?.room
        else { return }
        isOpeningRoom = true
        defer { isOpeningRoom = false }
        _ = selection.pick(room, of: devices, open: nil)
        selection.parts = opening?.parts ?? [:]
        opening?.room = nil
    }

    /// The kind a launch argument opens, once.
    func takeOpeningKind() -> HomeUsageKind? {
        defer { opening?.kind = nil }
        return opening?.kind
    }

    /// The room's or the light's page a launch argument opens, once.
    func takeOpeningLight(_ report: HomeUsageReport) -> HomeUsageLightPlace? {
        guard let asked = opening else { return nil }
        opening?.light = nil
        opening?.lightRoom = nil
        let devices = report.usage.entries(.lights).map(\.device)
        if let device = devices.first(where: { $0.name == asked.light }) { return HomeUsageLightPlace(subject: .light(device)) }
        return devices.first { $0.room == asked.lightRoom }.map { HomeUsageLightPlace(subject: .room(HomeUsageRoom(id: $0.roomID, name: $0.room))) }
    }

    /// The room's Air page a launch argument opens, once, with the day picked.
    func takeOpeningAir(_ report: HomeUsageReport) -> HomeUsageAirPlace? {
        guard let name = opening?.airRoom, let room = report.usage.readings?.rooms.first(where: { $0.room.name == name })?.room else { return nil }
        let bar = opening?.bar
        opening?.airRoom = nil
        let bars = readings.shown(report.usage.readings?.available(in: room.id) ?? []).flatMap { report.air.days($0, room: room.id)?.bars } ?? []
        return HomeUsageAirPlace(room: room, day: bar.flatMap { bars.indices ~= $0 ? bars[$0].span.start : nil })
    }

    /// The change a launch argument opens, once.
    func takeOpeningChange() -> Int? {
        defer { opening?.change = nil }
        return opening?.change
    }

    /// The marked change a launch argument opens, once, of a room's (F47).
    func takeOpeningMarked(_ marked: [HomeUsageMarkedChange]) -> HomeUsageMarkedPlace? {
        guard let index = opening?.marked, marked.indices ~= index else { return nil }
        opening?.marked = nil
        return marked[index].place
    }

    /// The room stays picked from page to page; a page for a kind it doesn't have closes (H13).
    func pick(_ room: HomeUsageRoom?) {
        let isMeasured = room.map { room in sensors.contains { $0.room.id == room.id } || isListed(room) } ?? false
        if !selection.pick(room, of: devices ?? [], open: openKind, isMeasured: isMeasured) { openKind = nil }
    }

    /// Whether the Air page's list on screen has it.
    private func isListed(_ room: HomeUsageRoom) -> Bool {
        if case .report(let report) = answer { report.usage.readings?.rooms.contains { $0.room.id == room.id } == true } else { false }
    }

    /// Back on the overview, which has nothing for a room with only sensors (F34, Q4).
    private func leftAir() {
        readings.clear()
        guard let room = selection.room, devices?.contains(where: { $0.roomID == room.id }) == false else { return }
        pick(nil)
    }

    /// The page that's open goes beside the overview, and stays what it is.
    func moveBeside() {
        isMovingBeside = true
        openKind = nil
        isMovingBeside = false
    }

    // MARK: What changed (F50)

    /// What a tap on the chart opens: the list, or the only one there is; the Lights page without any (C5a).
    /// A second tap, with that beside the report, shows All Together again.
    func tapChart(_ report: HomeUsageReport, isWide: Bool) {
        guard !report.changes.rows.isEmpty else { return tapLights(isWide: isWide) }
        if isWide, let shown = shownChanges(report), shown == .list || report.changes.rows.count == 1 {
            beside = nil
        } else { show(!isWide && report.changes.rows.count == 1 ? .change(report.changes.rows[0].id) : .list, isWide: isWide) }
    }

    func show(_ changes: HomeUsageShownChanges, isWide: Bool) {
        guard isWide else { return openChanges = changes }
        selection.kind = nil
        beside = changes
    }

    func tapLights(isWide: Bool) {
        guard isWide else { return openKind = .lights }
        selection.kind = selection.kind == .lights ? nil : .lights
    }

    /// What's beside the report, as far as it's in these numbers. A list of one is that one.
    func shownChanges(_ report: HomeUsageReport) -> HomeUsageShownChanges? { selection.kind == nil ? beside.flatMap { $0.shown(in: report.changes) } : nil }

    /// The page that's open goes beside the overview.
    func moveChangesBeside() {
        guard let openChanges else { return }
        show(openChange.map(HomeUsageShownChanges.change) ?? openChanges, isWide: true)
        self.openChange = nil
        self.openChanges = nil
    }

    /// The overview alone, after a kind was beside it.
    func leaveBeside() {
        if selection.kind == .air, openKind == nil { leftAir() }
    }

    private var pickedSensors: [HomeUsageSensors] {
        guard let room = selection.room else { return sensors }
        return sensors.filter { $0.room.id == room.id }
    }

    /// What the numbers depend on. iCloud being asked isn't in it: only what that brings.
    struct Request: Equatable {
        var devices: [HomeUsageDevice]?
        var room: HomeUsagePatterns.Room?
        var automations: [HomeUsageAutomation]
        var sensors: [HomeUsageSensors]
        var sleeps: [String: HomeUsageSleep]
        var marked: UsageMarkedChanges
        var range: HomeUsageRange
        var revision: Int
        var late: [Bool]
        var empty: UsageEmpty?
    }

    func request(_ library: UsageLibrary?) -> Request {
        let report: HomeUsageReport? = if case .report(let report) = answer { report } else { nil }
        return Request(devices: devices.map(selection.devices), room: patternRoom, automations: automations, sensors: pickedSensors, sleeps: sleeps, marked: library?.marked ?? .init(), range: range, revision: library?.revision ?? 0,
                       late: report.flatMap { library?.isLate($0, now: .now) } ?? [], empty: report == nil ? library?.emptyReason(.now) : nil)
    }

    private var patternRoom: HomeUsagePatterns.Room? {
        selection.room.map { room in patternRooms.first { $0.id == room.id } ?? .init(id: room.id, shades: []) }
    }

    func load(_ library: UsageLibrary?) async {
        guard let devices else { return }
        let range = range, room = selection.room?.id
        let new = await library?.homeUsage(selection.devices(devices), range: range, room: patternRoom, automations: automations, sensors: pickedSensors, sleeps: sleeps) ?? .empty(.notSetUp)
        guard !Task.isCancelled else { return }
        // A sensor that was never recorded leaves nothing for the Air page, which closes as for any other kind (H13).
        if case .report(let report) = new, selection.settle(report), openKind == .air, !report.hasPage(.air) { openKind = nil }
        answer = new
        answered = (range, room)
    }
}

/// The list of what changed, or one of them.
enum HomeUsageShownChanges: Hashable {
    case list
    case change(String)

    /// Nil when nothing changed on the days shown.
    func shown(in changes: HomeUsageChanges) -> HomeUsageShownChanges? {
        if changes.rows.count == 1 { return .change(changes.rows[0].id) }
        if case .change(let id) = self, changes[id] != nil { return self }
        return changes.rows.isEmpty ? nil : .list
    }
}

/// The item in a room's ••• menu, for the Setup role only.
struct HomeUsageMenuButton: View {
    var role = AppRole.current
    let open: () -> Void

    var body: some View {
        if HomeUsageAccess.isShown(role: role) {
            Button("Home Usage", systemImage: "chart.bar", action: open)
        }
    }
}

extension EnvironmentValues {
    /// Off with one room picked, when every device is in it.
    @Entry var showsUsageRoom = true
}

/// The overview, with a kind or what changed beside it where there's room, or one of those as a page.
struct HomeUsagePage: View {
    enum Place: Hashable {
        case overview, kind(HomeUsageKind)
        case changes(HomeUsageShownChanges)
        /// Over the list.
        case change(String)
    }

    let model: HomeUsageModel
    let place: Place

    private var kind: HomeUsageKind? { if case .kind(let kind) = place { kind } else { nil } }
    private var isOverview: Bool { place == .overview }
    /// One change's page: it's the same on any range, and is in one room, so neither is picked there.
    private var change: String? {
        switch place {
        // One that's gone since shows the list instead.
        case .change(let id), .changes(.change(let id)):
            if case .report(let report) = model.answer, report.changes[id] == nil { nil } else { id }
        case .overview, .kind, .changes(.list): nil
        }
    }

    @Environment(UsageLibrary.self) private var library: UsageLibrary?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0
    @State private var openDevice: HomeUsageDevice?
    /// A room's lights or a light, from the Lights page.
    @State private var openLights: HomeUsageLightPlace?
    /// A room, from the Air page.
    @State private var openAir: HomeUsageAirPlace?
    /// A marked change, from the picked room's Air page (F47).
    @State private var openMarked: HomeUsageMarkedPlace?

    private var layout: HomeUsageLayout { HomeUsageLayout(width: width, isLargeText: typeSize.isAccessibilitySize) }
    private var title: String {
        switch place {
        case .overview: model.isTab ? String(localized: "Usage") : String(localized: "Home Usage")
        case .kind(let kind): kind.title
        case .change, .changes: change == nil ? HomeUsageKind.lights.title : String(localized: "Change")
        }
    }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Page")
        #endif
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 14) {
                if kind == .lights {
                    HomeUsageLightChoices(model: model, report: shownReport)
                } else if kind == .doors {
                    HomeUsageDoorChoices(model: model, report: shownReport)
                } else if kind == .air {
                    HomeUsageAirChoices(model: model, report: shownReport)
                } else if change == nil, !hasChoicesBeside {
                    Picker("Days", selection: $model.range) {
                        ForEach(HomeUsageRange.allCases, id: \.self) { Text("\($0.days) Days").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: layout.isWide ? 320 : .infinity)
                }
                content
            }
            .frame(maxWidth: layout.limit)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        #if DEBUG
        .defaultScrollAnchor(HomeUsageOpening.current.scroll.map { UnitPoint(x: 0.5, y: $0) })
        #endif
        .environment(\.showsUsageRoom, model.selection.room == nil)
        .background(Theme.ground)
        // The bar shows the button below; this names the screen for Back and VoiceOver.
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if change == nil {
                ToolbarItem(placement: .principal) {
                    HomeUsageRoomMenu(title: title, rooms: HomeUsageRoom.list(model.devices ?? [], picked: model.selection.room),
                                      picked: model.selection.room?.id, pick: model.pick)
                }
            }
        }
        .modifier(HomeUsageDestinations(model: model, place: place))
        .navigationDestination(item: $openDevice) {
            if $0.kind == .lights { HomeUsageLightPage(model: model, device: $0) } else { HomeUsageDevicePage(device: $0) }
        }
        .navigationDestination(item: $openLights) { HomeUsageLightDestination(model: model, place: $0) }
        .navigationDestination(item: $openAir) { HomeUsageAirRoomPage(model: model, place: $0) }
        .navigationDestination(item: $openMarked) { HomeUsageMarkedPage(model: model, place: $0) }
        .modifier(OpensSuggestedRooms(source: model.source))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Turned or resized: the kind that's open stays open, beside the overview.
        .onChange(of: layout.isWide) { _, isWide in
            if !isWide, isOverview { model.leaveBeside() }
            guard isWide, !isOverview else { return }
            if let kind { model.selection.kind = kind }
            // A device open over it stays; closing this would take it away too.
            guard openDevice == nil, openLights == nil, openAir == nil, openMarked == nil else { return }
            // The one over the list does this itself.
            if case .changes = place, model.openChange != nil { return }
            if kind != nil { model.moveBeside() } else { model.moveChangesBeside() }
        }
        #if DEBUG
        .task {
            guard isOverview, let opening = model.takeOpeningKind() else { return }
            // This screen has to be in first.
            try? await Task.sleep(for: .seconds(0.8))
            if !layout.isWide { model.openKind = opening }
        }
        .homeUsageStep { step in
            if case .lightRoom(false) = step { openLights = nil }
            if case .airRoom(false) = step { openAir = nil }
            guard isOverview else { return }
            if case .range(let picked) = step { model.range = picked }
            if case .changes(let shown) = step, case .report(let report) = model.answer {
                switch shown {
                case .list?: model.show(.list, isWide: layout.isWide)
                case .change?: if let first = report.changes.rows.first { model.show(.change(first.id), isWide: layout.isWide) }
                case nil: (model.beside, model.openChange, model.openChanges) = (nil, nil, nil)
                }
            }
            if case .kind(let picked) = step { if layout.isWide { model.selection.kind = picked } else { model.openKind = picked } }
        }
        #endif
        .modifier(LoadsHomeUsage(model: model))
        #if DEBUG
        .task(id: model.answer != nil) {
            // A room's or a light's page, by its name.
            if isOverview ? layout.isWide : kind == .lights, case .report(let report) = model.answer, let place = model.takeOpeningLight(report) {
                try? await Task.sleep(for: .seconds(0.8))
                openLights = place
            }
            if isOverview ? layout.isWide : kind == .air, case .report(let report) = model.answer, let place = model.takeOpeningAir(report) {
                try? await Task.sleep(for: .seconds(0.8))
                openAir = place
            }
            if isOverview ? layout.isWide : kind == .air, model.selection.room != nil, case .report(let report) = model.answer, report.usage.isRoom, let place = model.takeOpeningMarked(report.marked) {
                try? await Task.sleep(for: .seconds(1))
                open(place)
            }
            guard isOverview, case .report(let report) = model.answer, let opening = model.takeOpeningChange() else { return }
            // This screen has to be in first.
            try? await Task.sleep(for: .seconds(0.8))
            if opening > 0, report.changes.rows.count >= opening { model.show(.change(report.changes.rows[opening - 1].id), isWide: layout.isWide) } else { model.show(.list, isWide: layout.isWide) }
        }
        #endif
    }

    private var shownReport: HomeUsageReport? { if case .report(let report) = model.answer { report } else { nil } }

    /// With the lights, the doors or the air beside the overview, their own squircles pick the days (F50, E1).
    private var hasChoicesBeside: Bool {
        guard isOverview, layout.isWide, let report = shownReport else { return false }
        return report.empty() == nil ? [.lights, .doors, .air].contains(model.selection.shownKind(report)) : hasOnlyAir(report)
    }

    /// A room with only sensors has the Air page's cards, and nothing for the overview.
    private func hasOnlyAir(_ report: HomeUsageReport) -> Bool { report.empty() != nil && report.usage.readings != nil && model.selection.shownKind(report) == .air }

    /// Dimmed while the numbers are for an earlier pick, but never what picks them.
    @ViewBuilder private var content: some View {
        let behind = HomeUsageBehind(isBehind: model.isBehind)
        switch model.answer {
        case .report(let report) where isOverview && layout.isWide && hasOnlyAir(report):
            HStack(alignment: .top, spacing: HomeUsageLayout.gap) {
                Group { if let reason = report.empty() { message(Text(verbatim: HomeUsageText.empty(reason))) } }
                    .frame(width: layout.overview)
                    .modifier(behind)
                VStack(spacing: 14) {
                    airChoices(report)
                    cards(.air, report).modifier(behind)
                }
                .frame(maxWidth: .infinity)
            }
            recorder(report)
        case .report(let report) where report.empty(kind) != nil:
            // The same words on the overview and on a kind's page, which would have nothing on it.
            if let reason = report.empty(kind) { message(Text(verbatim: HomeUsageText.empty(reason))).modifier(behind) }
            recorder(report)
        case .report(let report):
            if let kind {
                cards(kind, report).modifier(behind)
            } else if !isOverview {
                changes(change.map(HomeUsageShownChanges.change) ?? .list, report).modifier(behind)
            } else if layout.isWide {
                // All of them on one clock until a kind or what changed is picked, and again when it's tapped again.
                let shown = model.selection.shownKind(report), beside = model.shownChanges(report)
                HStack(alignment: .top, spacing: HomeUsageLayout.gap) {
                    overview(report, selected: shown, hasChanges: beside != nil) {
                        // Over the Air page, a second tap shows that again (F47).
                        if $0 == shown, model.besideMarked != nil { model.besideMarked = nil } else { model.selection.kind = $0 == shown ? nil : $0 }
                    }
                        .frame(width: layout.overview)
                        .modifier(behind)
                    VStack(spacing: 14) {
                        if shown == .lights { HomeUsageLightChoices(model: model, report: report) }
                        if shown == .doors { HomeUsageDoorChoices(model: model, report: report) }
                        if shown == .air { airChoices(report) }
                        Group { if let shown { cards(shown, report) } else if let beside { changes(beside, report) } else { together(report) } }
                            .modifier(behind)
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                overview(report, selected: nil, hasChanges: false) { model.openKind = $0 }.modifier(behind)
                together(report).modifier(behind)
            }
            recorder(report)
        case .empty(let reason): message(Text(reason.text)).modifier(behind)
        case nil: ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    private func overview(_ report: HomeUsageReport, selected: HomeUsageKind?, hasChanges: Bool, openKind: @escaping (HomeUsageKind) -> Void) -> some View {
        let isWide = layout.isWide
        return HomeUsageOverview(report: report, selected: selected, hasChanges: hasChanges, room: model.selection.room?.id, isWide: isWide, openKind: openKind) { model.tapChart(report, isWide: isWide) } openChange: {
            model.show(.change($0), isWide: isWide)
        }
        .equatable()
    }

    /// The list, or one of them (F50).
    @ViewBuilder private func changes(_ shown: HomeUsageShownChanges, _ report: HomeUsageReport) -> some View {
        if case .change(let id) = shown, let change = report.changes[id] {
            HomeUsageChangeCards(changes: report.changes, change: change, place: model.place) { openDevice = $0 }
                // Its icons start over for another one.
                .id(id)
        } else {
            HomeUsageChangesCard(changes: report.changes, kind: .lights) { if layout.isWide { model.beside = .change($0) } else { model.openChange = $0 } }
        }
    }

    private func together(_ report: HomeUsageReport) -> some View {
        HomeUsageTogetherCard(report: report, room: model.shownRoom, labels: layout.labels, isWide: layout.isCardWide, model: model) { openDevice = $0 }
            .equatable()
            // Folded again for another room.
            .id(model.shownRoom ?? "")
    }

    private func lights(_ report: HomeUsageReport) -> some View {
        HomeUsageLightsCards(report: report, lights: report.hasBothLights ? model.selection.lights : .all, part: model.selection.lightPart(report), scenes: model.scenes,
                             squareHeight: layout.squareHeight) { openLights = $0 }
            .equatable()
            // No day is picked in another range or room.
            .id([String(report.usage.range.rawValue), model.shownRoom ?? ""])
    }

    /// The Air page's column has a marked change in its place while one is open there (F47).
    private var besideMarked: HomeUsageMarkedPlace? { isOverview && layout.isWide ? model.besideMarked : nil }

    @ViewBuilder private func airChoices(_ report: HomeUsageReport) -> some View {
        if let opened = besideMarked { HomeUsageMarkedChoices(model: model, change: report.marked(opened)) } else { HomeUsageAirChoices(model: model, report: report) }
    }

    private func open(_ place: HomeUsageMarkedPlace) { if isOverview, layout.isWide { model.besideMarked = place } else { openMarked = place } }

    private func air(_ report: HomeUsageReport, _ reading: HomeUsageReading) -> some View {
        HomeUsageAirCards(report: report, reading: reading, place: HomeUsageReadingsPlace(labels: layout.labels, height: layout.lineHeight, choice: model.readings),
                          squareHeight: layout.squareHeight) { openAir = $0 } openDevice: { openDevice = $0 } openMarked: { open($0) }
            .equatable()
            // No day is picked in another range or room.
            .id([String(report.usage.range.rawValue), model.shownRoom ?? ""])
    }

    @ViewBuilder private func cards(_ kind: HomeUsageKind, _ report: HomeUsageReport) -> some View {
        if kind == .lights {
            lights(report)
        } else if kind == .doors, let page = report.doors[model.selection.doors] ?? report.doors[.all] {
            HomeUsageDoorsCards(report: report, page: page, squareHeight: layout.squareHeight) { openDevice = $0 }
                .equatable()
                // Its list is folded again for another range or room.
                .id([kind.rawValue, String(report.usage.range.rawValue), model.shownRoom ?? ""])
        } else if kind == .air, let opened = besideMarked {
            HomeUsageMarkedCards(change: report.marked(opened), setting: model.markedSetting, calendar: report.usage.calendar, height: layout.lineHeight)
        } else if kind == .air, let reading = model.readings.shown(report.usage.readings?.available ?? []) {
            air(report, reading)
        } else if let pages = report.pages[kind] {
            HomeUsageKindCards(report: report, kind: kind, pages: pages, scenes: model.scenes, part: model.selection.parts[kind] ?? .all,
                               squareHeight: layout.squareHeight) { model.selection.parts[kind] = $0 } openDevice: { openDevice = $0 }
                .equatable()
                // Its list is folded again for another kind, range or room.
                .id([kind.rawValue, String(report.usage.range.rawValue), model.selection.room?.id ?? ""])
        }
    }

    private func recorder(_ report: HomeUsageReport) -> some View {
        UsageRecorderLine(freshness: .make(lastSeen: report.lastSeen(kind), heartbeat: report.heartbeat, fetch: library?.fetch, now: .now))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }

    private func message(_ text: Text) -> some View {
        text.font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .groupCard()
    }
}

/// How Home Usage uses a window's width (H1).
nonisolated struct HomeUsageLayout: Equatable {
    static let gap: CGFloat = 14
    /// The window's, or a column's in it.
    var width: CGFloat
    var isLargeText = false

    /// Both columns need room for their text.
    var isWide: Bool { width >= 680 && !isLargeText }
    /// The overview's column: 360 points, less in a narrow window so the kind has the most room.
    var overview: CGFloat { min(360, (width - 32) * 0.42) }
    /// Past this a row's name and number are too far apart.
    var limit: CGFloat { isWide ? 1240 : 700 }
    /// The names' column beside a row of 24 hours: a device's name on one line where there's room.
    var labels: CGFloat { isWide ? 128 : 84 }
    /// The card's own width has room for buttons beside its rows.
    var isCardWide: Bool {
        !isLargeText && (isWide ? min(width - 32, limit) - overview - Self.gap : min(width - 32, limit)) >= 620
    }
    /// The line over a room's rows of hours (F34), taller at the largest text, so the scale's numbers are apart.
    var lineHeight: CGFloat { isWide ? 150 : isLargeText ? 170 : 104 }
    var squareHeight: CGFloat { !isWide ? 18 : width >= 1000 ? 30 : 22 }
}

/// What's pushed over the overview, and a change over the list of them.
private struct HomeUsageDestinations: ViewModifier {
    let model: HomeUsageModel
    let place: HomeUsagePage.Place

    func body(content: Content) -> some View {
        @Bindable var model = model
        switch place {
        case .overview:
            content
                .navigationDestination(item: $model.openKind) { HomeUsagePage(model: model, place: .kind($0)) }
                .navigationDestination(item: $model.openChanges) { HomeUsagePage(model: model, place: .changes($0)) }
        case .changes:
            content.navigationDestination(item: $model.openChange) { HomeUsagePage(model: model, place: .change($0)) }
        case .kind, .change: content
        }
    }
}

/// Numbers for the last pick can't be taken for this one's.
struct HomeUsageBehind: ViewModifier {
    let isBehind: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isBehind ? 0.4 : 1)
            .allowsHitTesting(!isBehind)
            .accessibilityHidden(isBehind)
    }
}

/// Works out the numbers for what's picked, and again as newer use comes in, while a page is open.
struct LoadsHomeUsage: ViewModifier {
    let model: HomeUsageModel

    @Environment(UsageLibrary.self) private var library: UsageLibrary?

    func body(content: Content) -> some View {
        content
            .modifier(AsksForUsage())
            .task(id: model.request(library)) {
                // Midnight passes with it open too; the library works it out again only when it has to.
                while !Task.isCancelled {
                    await model.load(library)
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }
}

/// The Usage page the device's own popover has.
struct HomeUsageDevicePage: View {
    let device: HomeUsageDevice

    var body: some View {
        ScrollView {
            DeviceUsagePage(subject: device.subject, back: nil)
                .padding(14)
                .groupCard()
                .frame(maxWidth: 520)
                .padding(16)
                .frame(maxWidth: .infinity)
        }
        .background(Theme.ground)
        .navigationTitle(device.name)
        .navigationSubtitle(device.room)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Opens a suggestion's room over this screen, at its card (P4, S13), or an automation's (F31); Back returns here.
struct OpensSuggestedRooms: ViewModifier {
    let source: RoomsScreen.Source?

    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @State private var room: RoomDestination?

    func body(content: Content) -> some View {
        if let source {
            content
                .environment(\.openSuggestion, opener)
                .environment(\.openUsageAutomation, automationOpener(source))
                .navigationDestination(item: $room) { RoomScreenDestination(source: source, destination: $0) }
        } else { content }
    }

    private var opener: OpenSuggestion {
        let suggestions = suggestions, room = $room
        return OpenSuggestion(suggestions) { id, name, show in
            show()
            room.wrappedValue = RoomDestination(id: id, name: name)
        }
    }
}

private extension OpensSuggestedRooms {
    func automationOpener(_ source: RoomsScreen.Source) -> OpenUsageAutomation {
        let room = $room
        return OpenUsageAutomation(source: source) { automation in
            room.wrappedValue = RoomDestination(id: automation.room.id, name: automation.room.name, request: .open(automation.id))
        }
    }
}

/// The suggestions waiting, only while there are some (P4, S13).
private struct HomeUsageSuggestions: View {
    let room: String?

    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.openSuggestion) private var openSuggestion
    @Environment(\.showsUsageRoom) private var showsRoom

    var body: some View {
        let waiting = (suggestions?.suggestions ?? []).filter { $0.isOpen && suggestions?.isCovered($0) != true && (room == nil || $0.roomID == room) }
        // The rows about fans too (W3, K17).
        let rows = StandardSetStore.shared.waiting(in: room)
        if !waiting.isEmpty || !rows.isEmpty, HomeUsageAccess.isShown() {
            HomeUsageCard(title: "Suggestions") {
                ForEach(waiting) { suggestion in
                    if suggestion.id != waiting.first?.id { Divider().overlay(Theme.rowDivider) }
                    SuggestionResultRow(suggestion: suggestion, detail: showsRoom ? "\(suggestion.room) · \(suggestion.subtitle)" : suggestion.subtitle) {
                        openSuggestion?.open(suggestion)
                    }
                }
                ForEach(rows, id: \.listID) { plan in
                    if !waiting.isEmpty || plan.listID != rows.first?.listID { Divider().overlay(Theme.rowDivider) }
                    SuggestionResultRow(plan: plan, detail: showsRoom ? "\(plan.roomName) · \(plan.subtitle)" : plan.subtitle) {
                        openSuggestion?.openRow(plan)
                    }
                }
            }
        }
    }
}

/// The screen's title with the room under it, which opens the list of rooms (H13).
private struct HomeUsageRoomMenu: View {
    let title: String
    let rooms: [HomeUsageRoom]
    /// Nil for all of them.
    let picked: String?
    let pick: (HomeUsageRoom?) -> Void

    private var name: String { rooms.first { $0.id == picked }?.name ?? String(localized: "All Rooms") }

    var body: some View {
        Menu {
            Picker("Room", selection: Binding(get: { picked }, set: { id in pick(rooms.first { $0.id == id }) })) {
                Text("All Rooms").tag(String?.none)
                ForEach(rooms) { Text($0.name).tag(String?.some($0.id)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            VStack(spacing: 0) {
                Text(title).font(.headline).foregroundStyle(Color.primary)
                HStack(spacing: 3) {
                    Text(name)
                    Image(systemName: "chevron.down").imageScale(.small).fontWeight(.semibold)
                }
                .font(.footnote)
                .foregroundStyle(Theme.accent)
            }
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // As large as a bar's own title gets.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityLabel(Text(verbatim: "\(title), \(name)"))
        .accessibilityHint("Picks a room")
        .accessibilityAddTraits(.isHeader)
    }
}

/// What a launch argument opens, for screenshots of the sample home.
struct HomeUsageOpening {
    /// Without an argument too: enough days to see a difference.
    var range = HomeUsageRange.month
    /// By name.
    var room: String?
    var kind: HomeUsageKind?
    var parts: [HomeUsageKind: HomeUsagePart] = [:]
    /// The Lights page's main lights, secondary ones or all (F41).
    var lights = HomeUsageLights.main
    /// The Doors page's (F54).
    var doors = HomeUsageDoorChoice.all
    /// A weekday (0 is Monday) and an hour.
    var square: (weekday: Int, hour: Int)?
    /// In the trend (F31): the mark whose popover opens, or the bar that's picked (F50; the Air page's too, F63), counting from 0.
    var mark: Int?
    var bar: Int?
    /// The room whose lights' page opens, or the light whose own does, by name (F50).
    var lightRoom: String?
    var light: String?
    /// The type open in the card with all of them, and the hour picked there.
    var type: HomeUsageType?
    var hour: Int?
    /// Room Patterns: what Only When starts with, and sunrise and sunset showing.
    var when = HomeUsageWhen()
    var showsSun = false
    /// The Air page's readings (F34): the one shown, its icons, and the hour whose popover opens.
    var reading: HomeUsageReading?
    var readingStates: HomeUsageReadingStates = [:]
    var readingHour: Int?
    /// The room whose Air page opens from By Room, by name (F63).
    var airRoom: String?
    /// How far down the page starts, 0 to 1.
    var scroll: Double?
    /// What changed (F50): the list (0) or the change at that place in it, what its icons are on, and the hour whose popover opens.
    var change: Int?
    var changeFilter = HomeUsageChangeFilter()
    var changeHour: Int?
    /// The marked change on By Day whose page opens, counting from 0, and which readings it compares (F47).
    var marked: Int?
    var markedSetting: HomeUsageMarkedChange.Setting?

    static let current: HomeUsageOpening = {
        var opening = HomeUsageOpening()
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return opening }
        let defaults = UserDefaults.standard
        opening.range = HomeUsageRange(rawValue: defaults.integer(forKey: "sampleHomeUsageRange")) ?? opening.range
        opening.room = defaults.string(forKey: "sampleHomeUsageRoom")
        opening.kind = defaults.string(forKey: "sampleHomeUsageKind").flatMap(HomeUsageKind.init)
        if let kind = opening.kind, let part = defaults.string(forKey: "sampleHomeUsagePart") {
            opening.parts[kind] = switch part {
            case "occupied": .occupied
            case "vacant": .vacant
            case "speakers": .speakers
            case "purifiers": .purifiers
            case "fans": .fans
            case "humidifiers": .humidifiers
            case "all": .all
            default: .app(part)
            }
        }
        opening.lights = defaults.string(forKey: "sampleHomeUsageLights").flatMap(HomeUsageLights.init) ?? .main
        opening.doors = defaults.string(forKey: "sampleHomeUsageDoors").flatMap(HomeUsageDoorChoice.init) ?? .all
        let square = (defaults.string(forKey: "sampleHomeUsagePopover") ?? "").split(separator: ",").compactMap { Int($0) }
        if square.count == 2, 0..<7 ~= square[0], 0..<24 ~= square[1] { opening.square = (square[0], square[1]) }
        opening.mark = defaults.string(forKey: "sampleHomeUsageMark").flatMap(Int.init).map { $0 - 1 }
        opening.bar = defaults.string(forKey: "sampleHomeUsageBar").flatMap(Int.init).map { $0 - 1 }
        opening.lightRoom = defaults.string(forKey: "sampleHomeUsageLightRoom")
        opening.light = defaults.string(forKey: "sampleHomeUsageLight")
        opening.type = defaults.string(forKey: "sampleHomeUsageType").flatMap(HomeUsageType.init)
        opening.hour = defaults.string(forKey: "sampleHomeUsageHour").flatMap(Int.init).flatMap { 0..<24 ~= $0 ? $0 : nil }
        for word in (defaults.string(forKey: "sampleHomeUsageWhen") ?? "").split(separator: ",") {
            switch word {
            case "occupied": opening.when[.inUse] = .first
            case "vacant": opening.when[.inUse] = .second
            case "shut": opening.when[.shade] = .first
            case "open": opening.when[.shade] = .second
            case "bright": opening.when[.daylight] = .first
            case "dim": opening.when[.daylight] = .second
            case "on": opening.when[.lights] = .first
            case "off": opening.when[.lights] = .second
            case "daytime": opening.when[.sun] = .first
            case "dark": opening.when[.sun] = .second
            case "doorOpen": opening.when[.doors] = .first
            case "doorClosed": opening.when[.doors] = .second
            case "unlocked": opening.when[.locks] = .first
            case "locked": opening.when[.locks] = .second
            default: break
            }
        }
        opening.reading = defaults.string(forKey: "sampleHomeUsageReading").flatMap(HomeUsageReading.init)
        opening.readingHour = defaults.string(forKey: "sampleHomeUsageReadingHour").flatMap(Int.init).flatMap { 0..<24 ~= $0 ? $0 : nil }
        opening.airRoom = defaults.string(forKey: "sampleHomeUsageAirRoom")
        opening.scroll = defaults.string(forKey: "sampleHomeUsageScroll").flatMap(Double.init)
        for word in (defaults.string(forKey: "sampleHomeUsageReadingWhen") ?? "").split(separator: ",") {
            switch word {
            case "fanOn": opening.readingStates[.purifier] = true
            case "fanOff": opening.readingStates[.purifier] = false
            case "misting": opening.readingStates[.humidifier] = true
            case "notMisting": opening.readingStates[.humidifier] = false
            case "heating": opening.readingStates[.heating] = true
            case "notHeating": opening.readingStates[.heating] = false
            case "occupied": opening.readingStates[.inUse] = true
            case "vacant": opening.readingStates[.inUse] = false
            case "doorOpen": opening.readingStates[.door] = true
            case "doorClosed": opening.readingStates[.door] = false
            default: break
            }
        }
        opening.marked = defaults.string(forKey: "sampleHomeUsageMarked").flatMap(Int.init).map { $0 - 1 }
        opening.markedSetting = defaults.string(forKey: "sampleHomeUsageMarkedWhen").flatMap(HomeUsageMarkedChange.Setting.init)
        opening.change = defaults.string(forKey: "sampleHomeUsageChange").flatMap(Int.init)
        opening.changeHour = defaults.string(forKey: "sampleHomeUsageChangeHour").flatMap(Int.init).flatMap { 0..<24 ~= $0 ? $0 : nil }
        for word in (defaults.string(forKey: "sampleHomeUsageChangeWhen") ?? "").split(separator: ",") {
            switch word {
            case "weekdays": opening.changeFilter.days = .weekdays
            case "weekends": opening.changeFilter.days = .weekends
            case "dark": opening.changeFilter.hours = .dark
            case "daytime": opening.changeFilter.hours = .daytime
            default: break
            }
        }
        opening.showsSun = ProcessInfo.processInfo.arguments.contains("-sampleHomeUsageSun")
        #endif
        return opening
    }()
}

// MARK: Overview (H2)

struct HomeUsageOverview: View, Equatable {
    let report: HomeUsageReport
    /// The kind beside it, where both show, or what changed.
    let selected: HomeUsageKind?
    var hasChanges = false
    /// The room picked, for its suggestions (P4).
    var room: String?
    var isWide = false
    let openKind: (HomeUsageKind) -> Void
    /// A tap on the lights' chart (F50).
    let openChanges: () -> Void
    let openChange: (String) -> Void

    /// Drawn again only for other numbers.
    static func == (a: Self, b: Self) -> Bool {
        a.report.id == b.report.id && a.selected == b.selected && a.hasChanges == b.hasChanges && a.room == b.room && a.isWide == b.isWide
    }

    private var calendar: Calendar { report.usage.calendar }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Overview")
        #endif
        let lights = report.kinds.first { $0.kind == .lights }, trend = report.trend(.lights, report.hasBothLights ? .main : .all) ?? report.trend(.lights, .all)
        let air = report.air.card, rows = report.kinds.filter { (trend == nil || $0.kind != .lights) && (air == nil || $0.kind != .air) }
        // Only about the numbers here, which the air's card has none of.
        let note = report.missesHours((trend == nil ? [] : [.lights]) + rows.map(\.kind)) ? HomeUsageText.missesHours : nil
        VStack(spacing: 14) {
            HomeUsageSuggestions(room: room)
            if let lights, let trend {
                HomeUsageStoryCard(kind: lights, trend: trend, marks: report.trend(.lights, .all)?.marks ?? [], selection: hasChanges ? .changes : selected == .lights ? .kind : nil,
                                   range: report.usage.range, note: rows.isEmpty ? note : nil, calendar: calendar, openKind: { openKind(.lights) }, openChanges: openChanges, openChange: openChange)
            }
            if let air {
                HomeUsageAirCard(chart: air.chart, days: air.days, isSelected: selected == .air, range: report.usage.range, calendar: calendar) { openKind(.air) }
            }
            // A room with only a lock has nothing to list here.
            if !rows.isEmpty {
                HomeUsageCard(title: trend == nil && air == nil ? "By Kind" : "Also Used") {
                    ForEach(rows) { kind in
                        HomeUsageKindRow(kind: kind, isSelected: kind.kind == selected, isFirst: kind.id == rows.first?.id, calendar: calendar) {
                            openKind(kind.kind)
                        }
                    }
                    if let note { HomeUsageNote(text: note).padding(.bottom, 8) }
                }
            }
        }
    }
}

/// What a number leaves out.
struct HomeUsageNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A card with a title over its rows.
struct HomeUsageCard<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 9)
            Divider().overlay(Theme.rowDivider)
            content
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .groupCard()
    }
}

/// A device with its number on the right; it opens the device's Usage page.
struct HomeUsageDeviceRow<Extra: View>: View {
    let device: HomeUsageDevice
    let value: String
    /// Under the number.
    var small: String?
    /// The numbers for VoiceOver.
    let spoken: String
    /// Under the room.
    var note: String?
    var isFirst = false
    @ViewBuilder let extra: Extra
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.showsUsageRoom) private var showsRoom

    private var places: [String] { showsRoom ? [device.room] : [] }

    var body: some View {
        if !isFirst { Divider().overlay(Theme.rowDivider) }
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                let isLarge = typeSize.isAccessibilitySize
                let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(device.name).font(.subheadline.weight(.medium))
                        if showsRoom { Text(device.room).font(.footnote).foregroundStyle(.secondary) }
                        if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: isLarge ? .leading : .trailing, spacing: 0) {
                        Text(value).font(.subheadline)
                        if let small { Text(small).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(isLarge ? .leading : .trailing)
                    .monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
                extra
            }
            .padding(.vertical, 9)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: ([device.name] + places).joined(separator: ", ")))
        .accessibilityValue(Text(verbatim: [spoken, note].compactMap(\.self).joined(separator: ", ")))
        .accessibilityHint("Opens its usage")
        .accessibilityAction(.default, action)
    }
}

/// Main, Accent or Automatic for a light, by touch and hold (F42, A3): the same choice as Kind in its popover.
/// It reads the picks itself, since its row is drawn again only for other numbers.
struct LightKindMenu: ViewModifier {
    let device: HomeUsageDevice?

    func body(content: Content) -> some View {
        if let device, AppRole.current == .setup, !device.lightIDs.isEmpty {
            content
                .contentShape(.contextMenuPreview, .rect)
                .contextMenu {
                    let store = StandardSetStore.shared, kinds = LightKindPicks(device.lightIDs, store.choices(in: device.roomID).lightRoles)
                    ForEach(kinds.options, id: \.self) { option in
                        Toggle(option?.name ?? String(localized: "Automatic"), systemImage: LightRole.symbol(option), isOn: Binding(get: { kinds.isOn(option) }, set: { _ in
                            if !kinds.isOn(option) { store.setLightRole(option, of: device.lightIDs, in: device.roomID) }
                        }))
                    }
                }
        } else { content }
    }
}

private struct HomeUsageKindRow: View {
    let kind: HomeUsageReport.Kind
    let isSelected: Bool
    let isFirst: Bool
    let calendar: Calendar
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var glyph = 26.0

    private var amount: String { kind.perDay.map { HomeUsageText.amount($0, kind.kind) } ?? HomeUsageText.square(.notRecorded, kind.kind) }

    var body: some View {
        if !isFirst { Divider().overlay(Theme.rowDivider) }
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: kind.kind.symbol)
                    .foregroundStyle(kind.kind.color)
                    .frame(width: glyph)
                let isLarge = typeSize.isAccessibilitySize
                let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(kind.kind.title).font(.subheadline.weight(.medium))
                        Text(amount).font(.footnote).monospacedDigit()
                        if let change = kind.change {
                            Text(HomeUsageText.change(change, kind.kind)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                        }
                        if let secondary = kind.secondary {
                            Text(HomeUsageText.secondary(secondary)).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HomeUsageBars(bars: kind.bars, color: kind.kind.color)
                }
                if !isLarge {
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 14)
            .background(isSelected ? Theme.selection : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -14)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text(kind.kind.title))
        .accessibilityValue(Text(verbatim: spoken))
        .accessibilityHint(isSelected ? "Shows every type together" : "")
        .accessibilityCustomContent(kind.bars.first.map { $0.days.count > 1 || kind.bars.count == 13 } == true ? "Each week" : "Each day", Text(verbatim: spokenBars))
        .accessibilityAction(.default, action)
    }

    private var spoken: String {
        ([kind.perDay.map { HomeUsageText.spokenPerDay($0, kind.kind) } ?? amount]
            + [kind.change.map { HomeUsageText.spokenChange($0, kind.kind) }, kind.secondary.map(HomeUsageText.spokenSecondary)].compactMap(\.self))
            .joined(separator: ", ")
    }

    private var spokenBars: String {
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        return kind.bars.map { bar in
            let value = bar.value.map { HomeUsageText.spokenAmount($0, kind.kind) }
                ?? HomeUsageText.square(bar.isPending ? .pending : .notRecorded, kind.kind)
            return "\(bar.start.formatted(style)), \(value)"
        }.joined(separator: ". ")
    }
}

/// A bar for each day, or each week at 90 Days; hatched where it wasn't recorded.
private struct HomeUsageBars: View {
    let bars: [HomeUsageReport.Bar]
    let color: Color

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Bars")
        #endif
        let most = max(bars.compactMap(\.value).max() ?? 0, 1e-6)
        Canvas { context, size in
            let gap: CGFloat = bars.count > 13 ? 1 : 2, width = (size.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count)
            var missing: [CGRect] = []
            for (index, bar) in bars.enumerated() {
                let x = (width + gap) * CGFloat(index)
                if let value = bar.value {
                    let height = max(1, size.height * value / most)
                    context.fill(UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                        .path(in: CGRect(x: x, y: size.height - height, width: width, height: height)), with: .color(color))
                } else if !bar.isPending {
                    missing.append(CGRect(x: x, y: 0, width: width, height: size.height))
                }
            }
            context.hatch(missing, cornerRadius: 2)
        }
        .frame(width: 84, height: 30)
        .accessibilityHidden(true)
    }
}
