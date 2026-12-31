import SwiftData
import SwiftUI

/// One room (12 - Room Automations and Builder; 30 - Automations in the Right Column): on a wide
/// screen the home view's card for the room on the left and its Automations on the right, the
/// list scrolling over "Describe a new automation…" pinned at the bottom; on a narrow one the card
/// then the list, with the field pinned at the bottom of the screen.
struct RoomScreen: View {
    let store: any HomeStore
    /// The room's name to show while it loads or when it's missing.
    let roomName: String
    let roomsOverview: HomeKitStore?
    let managesPause: Bool
    let vacuumSources: [RoomVacuumSource]
    let settingsHome: HomeKitStore?
    let presentedMedia: [Device]?
    /// The whole home, for Home Usage with this room picked (P3d, H13).
    let usageSource: RoomsScreen.Source?

    #if DEBUG
    @Environment(MediaBridgeClient.self) private var mediaBridge: MediaBridgeClient?
    #endif
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query private var allSaved: [RoomLights]
    @Query private var cleaningMappings: [RoomCleaningMapping]
    @Query private var summaries: [AutomationSummary]
    @State private var showSettings = false
    @State private var showUsage = false
    /// Only `-sampleSuggestRoom` opens it: Suggest Changes has left the menu (F43, C5).
    @State private var showSuggest = false
    /// The suggestions waiting in the list, in its order (F43, C4).
    @State private var waitingRows: [AutomationList.RowID] = []
    @State private var showDismissed = false
    @State private var asksReset = false
    /// Another room's suggestion, tapped on the house's page (W1).
    @State private var suggestedRoom: RoomDestination?
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @State private var showRooms = false
    @State private var showCleaning = false
    @State private var showLights = false
    @State private var showAccessories = false
    /// New Scene in a room without a scene button (29).
    @State private var sceneEditor: SceneEditorModel?
    @State private var showsPresence = false
    @State private var wide = false
    @State private var writes = RoomLightWrites()
    @State private var localCameraViewer = RoomCameraViewer()
    @State private var cameraScreenID = UUID()
    @State private var builder: AutomationBuilder
    @State private var sampleWriter: SampleAutomationWriter?
    @FocusState private var promptFocused: Bool
    @ScaledMetric(relativeTo: .body) private var shortcutDiameter = 58.0
    @Environment(\.scenePhase) private var scenePhase

    /// The sample draft to open (`-sampleDraft`, or a preview).
    private let sampleDraft: String?

    init(store: any HomeStore, roomName: String, roomsOverview: HomeKitStore? = nil, managesPause: Bool = true,
         vacuumSources: [RoomVacuumSource] = [], settingsHome: HomeKitStore? = nil, presentedMedia: [Device]? = nil,
         usageSource: RoomsScreen.Source? = nil,
         request: AutomationRequest? = nil,
         sampleDraft: String? = UserDefaults.standard.string(forKey: "sampleDraft")) {
        self.sampleDraft = sampleDraft
        self.store = store
        self.roomName = roomName
        self.roomsOverview = roomsOverview
        self.managesPause = managesPause
        self.vacuumSources = vacuumSources
        self.settingsHome = settingsHome
        self.presentedMedia = presentedMedia
        self.usageSource = usageSource
        // The sample home never asks Apple Intelligence: its stand-in answers (A10).
        let sample = store is SampleHomeStore ? SampleAutomationWriter() : nil
        _sampleWriter = State(initialValue: sample)
        let builder = AutomationBuilder(writer: sample ?? FoundationModelsWriter())
        // What a remote's ••• asked for in Rooms (27).
        builder.request = request
        _builder = State(initialValue: builder)
    }

    var body: some View {
        content
            .environment(\.vacuumHome, vacuumHome)
            .background(Theme.ground)
            .navigationTitle(store.room?.name ?? roomName)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { menu }
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheet(store: store, home: settingsHome ?? roomsOverview)
            }
            .navigationDestination(isPresented: $showUsage) {
                if let usageSource, let room = store.room {
                    HomeUsageView(source: usageSource, room: HomeUsageRoom(id: room.id, name: room.name))
                }
            }
            .sheet(isPresented: $showSuggest) { suggestSheet }
            .sheet(isPresented: $showDismissed) {
                if let room = store.room { DismissedSuggestions(roomID: room.id, sharing: doorLocks(room).sharing) }
            }
            .alert("Reset Suggestions?", isPresented: $asksReset) {
                Button("Reset", role: .destructive) {
                    if let room = store.room { withAnimation(.snappy) { StandardSetStore.shared.reset(room.id, sharing: doorLocks(room).sharing) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Everything you dismissed, left out or set differently in this room is suggested again. Your automations stay as they are.")
            }
            .sheet(isPresented: $showLights) {
                if let room = store.room {
                    RoomLightDetails(store: store, roomID: room.id, roomName: room.name, writes: writes)
                        .environment(\.openAutomation, automationOpener(room))
                        .environment(\.openSuggestion, suggestionOpener)
                }
            }
            .sheet(isPresented: $showCleaning) {
                if let room = store.room {
                    RoomCleaningSetup(room: room, mapping: cleaningMapping, sources: availableVacuums)
                }
            }
            .sheet(isPresented: $showAccessories) {
                RoomAccessoryList(store: store)
            }
            .sheet(item: $sceneEditor) { editor in
                if let room = store.room {
                    SceneEditor(model: editor, room: room, store: store, vocabulary: vocabulary(room),
                                isVacuum: { RoomLightsEditing.choices(of: existing).isVacuum($0) })
                }
            }
            .navigationDestination(item: $suggestedRoom) { destination in
                if let usageSource { RoomScreenDestination(source: usageSource, destination: destination) }
            }
            .navigationDestination(isPresented: $showRooms) {
                if let roomsOverview { RoomsScreen(source: .live(roomsOverview)) }
            }
            .background {
                if managesPause, let existing {
                    RoomPauseUpdates(store: store, saved: existing)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cameraViewer.close(on: cameraScreenID) }
            }
            .onAppear { cameraViewer.uncover(cameraScreenID) }
            .onChange(of: showUsage) { _, isShown in if isShown { cameraViewer.cover(cameraScreenID) } }
            .onDisappear {
                // The line after a change is for as long as the room is open (W2a, H7).
                if let room = store.room {
                    StandardSetStore.shared.leave(room.id)
                    for owner in doorLocks(room).sharing.keys { StandardSetStore.shared.leaveShared(owner) }
                    suggestions?.leave(room.id)
                }
                // Behind Home Usage its cameras stop, and stay open (P3d).
                if showUsage { cameraViewer.cover(cameraScreenID) } else { cameraViewer.close(on: cameraScreenID) }
            }
            #if DEBUG
            .task {
                openSampleDraft()
                // `-sampleLights`: the room's lights, for screenshots of their popovers (12d).
                if store is SampleHomeStore, ProcessInfo.processInfo.arguments.contains("-sampleLights") { showLights = true }
                // `-room` with `-sampleHomeUsage`: Home Usage as the room's menu opens it (P3d, H13).
                if store is SampleHomeStore, UserDefaults.standard.string(forKey: "room") != nil, HomeUsageAccess.isShown(),
                   ProcessInfo.processInfo.arguments.contains("-sampleHomeUsage") { showUsage = true }
                // `-sampleSceneEditor new` in a room without a scene button, as its menu opens it (29).
                if store is SampleHomeStore, let room = store.room, room.offersNewScene(), SampleSceneEditor.request(in: room) == .new {
                    sceneEditor = SceneEditorModel(newIn: vocabulary(room))
                }
                // `-sampleSuggestRoom`: Suggest Changes as the room's menu opens it (P4).
                if store is SampleHomeStore, AppRole.current == .setup, SampleSuggestions.opensRoomRun { showSuggest = true }
            }
            #endif
    }

    private var home: HomeKitStore? { settingsHome ?? roomsOverview }

    private var cameraViewer: RoomCameraViewer { home?.cameraViewer ?? localCameraViewer }

    private func cameraRequest(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        if store is SampleHomeStore { return SampleCameraRequest() }
        return home?.cameraRequest(for: camera, in: roomID)
    }

    /// On device, unless the Setup role turned on Private Cloud (A9).
    private var modelChoice: AutomationModelChoice { AutomationSettings.choice() }

    private var existing: RoomLights? {
        store.room.flatMap { RoomLightsEditing.find($0.id, in: allSaved) }
    }

    /// The room's doors and locks (35), and other rooms' that it shows too (F53), from every room.
    private func doorLocks(_ room: RoomSnapshot) -> RoomDoorLocks {
        let rooms = home.map { $0.rooms + [$0.unassigned].compactMap { $0 } } ?? store.homeRooms
        return DoorLocks.forRoom(room, rooms: rooms, pairs: DoorLocks.pairs(allSaved.map { ($0.roomID, $0.doorLocks) }), shared: RoomLightsEditing.shared(allSaved))
    }

    /// The rooms of the other rooms' locks it shows, whose rows and automations for them are in its list (F53, S5).
    private func lockOwners(_ locks: RoomDoorLocks) -> [LockOwner] {
        locks.sharing.sorted { $0.key < $1.key }.compactMap { id, locks in
            guard let store = storeForRoom(id), let room = store.room else { return nil }
            let existing = RoomLightsEditing.find(id, in: allSaved)
            return LockOwner(room: room, store: store, existing: existing, vocabulary: AutomationVocabulary(room: room, existing: existing), locks: locks)
        }
    }

    /// Another room's store, for a door's lock in that room (35).
    private func storeForRoom(_ roomID: String) -> (any HomeStore)? {
        if roomID == store.room?.id { return store }
        if let sample = store as? SampleHomeStore { return sample.siblings.first { $0.room?.id == roomID } }
        return home?.store(for: roomID)
    }

    /// The rooms a vacuum's areas can be linked to, in its popover (26b).
    private var vacuumHome: VacuumHome {
        if let home { return VacuumHome(rooms: home.rooms, unassigned: home.unassigned) }
        if case .sample(let stores) = usageSource { return VacuumHome(rooms: stores.compactMap(\.room)) }
        return VacuumHome(rooms: [store.room].compactMap { $0 })
    }

    private var cleaningMapping: RoomCleaningMapping? {
        cleaningMappings.first { $0.roomID == store.room?.id }
    }

    private var availableVacuums: [RoomVacuumSource] {
        if let home = roomsOverview {
            return RoomVacuumSource.inRooms(home.rooms + [home.unassigned].compactMap { $0 }, storeFor: home.store(for:))
        }
        if !vacuumSources.isEmpty { return vacuumSources }
        return RoomVacuumSource.inRooms([store.room].compactMap { $0 }) { _ in store }
    }

    @ViewBuilder private var content: some View {
        switch store.access {
        case .waiting:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .denied:
            ContentUnavailableView {
                Label("No Home Access", systemImage: "house.slash")
            } description: {
                Text("To allow it, open Settings › Privacy & Security › HomeKit and turn on Home App.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        case .noHome:
            ContentUnavailableView("No Home", systemImage: "house",
                                   description: Text("Set up a home in the Home app first."))
        case .noRoom(let name):
            ContentUnavailableView("No Room Named \(name)", systemImage: "square.dashed",
                                   description: Text("Check the room's name in the Home app."))
        case .ready:
            if let room = store.room {
                roomView(room)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func displayedMedia(in room: RoomSnapshot) -> [Device] {
        #if DEBUG
        if let home, let mediaBridge, mediaBridge.enabled {
            let rooms = MediaBridgeRooms.merging(mediaBridge.devices, into: home.rooms, connected: mediaBridge.connected)
            return rooms.first { $0.id == room.id }?.media ?? room.media
        }
        #endif
        return presentedMedia ?? room.media
    }

    /// The room's readings, with the HomePods' from the Mac where there is no live reading (20).
    /// Only the card shows them; automations still offer only HomeKit's sensors.
    private func displayedSensors(in room: RoomSnapshot) -> [SensorReading] {
        #if DEBUG
        if let home, let mediaBridge, mediaBridge.enabled {
            return MediaBridgeClimateRooms.adding(mediaBridge.climate, to: room, among: home.rooms, now: .now).sensors
        }
        #endif
        return room.sensors
    }

    private func cameraStill(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        if store is SampleHomeStore { return SampleCameraRequest() }
        return home?.cameraStill(for: camera, in: roomID)
    }

    private func vocabulary(_ room: RoomSnapshot) -> AutomationVocabulary {
        AutomationVocabulary(room: room, existing: existing)
    }

    private func roomView(_ source: RoomSnapshot) -> some View {
        var snapshot = source
        snapshot.media = displayedMedia(in: source)
        snapshot.sensors = displayedSensors(in: source)
        let room = snapshot
        let vocabulary = vocabulary(source), doorLocks = doorLocks(room), owners = lockOwners(doorLocks)
        /// The owner with an automation only it has.
        func owner(of automation: String) -> LockOwner? {
            source.automations.contains { $0.id == automation } ? nil : owners.first { $0.room.automations.contains { $0.id == automation } }
        }
        let card = RoomCard(
            room: room, store: store, existing: existing, cleaningMapping: cleaningMapping, destination: nil,
            writes: writes, camera: .init(screenID: cameraScreenID, roomID: room.id, areaID: nil), cameraViewer: cameraViewer,
            cameraRequest: { cameraRequest(for: $0, in: room.id) },
            cameraStill: { cameraStill(for: $0, in: room.id) }, vacuumSources: availableVacuums,
            sizing: .init(diameter: min(shortcutDiameter, 74)), showsPresence: $showsPresence,
            showLights: { showLights = true }, previewsNowPlaying: previewsNowPlaying, showsTitle: false,
            doorLocks: doorLocks, storeForRoom: storeForRoom)
        let automations = RoomAutomationsSection(
            room: source, store: store, existing: existing, summaries: summaries, vocabulary: vocabulary,
            builder: builder, choice: modelChoice,
            overlapping: builder.draft.map { draft in
                let its = draft.triggerID.flatMap { owner(of: $0) }
                return Set(AutomationChecks.overlaps(draft, others: its?.room.automations ?? source.automations, in: its?.vocabulary ?? vocabulary).flatMap(\.related))
            } ?? [],
            owners: owners,
            open: { automation in
                builder.open(automation, stored: summaries.first { $0.triggerID == automation.id },
                             vocabulary: owner(of: automation.id)?.vocabulary ?? vocabulary, choice: modelChoice, context: context)
            })
        let bar = AutomationPromptBar(builder: builder, room: source, vocabulary: vocabulary, choice: modelChoice,
                                      promptFocused: $promptFocused)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Theme.ground)
            // A hairline over the list scrolling under it.
            .overlay(alignment: .top) { Rectangle().fill(Theme.rowDivider).frame(height: 0.5) }

        return Group {
            if wide {
                // Two columns (30, A1): the room card alone on the left, with the space under it
                // left empty; on the right the Automations list scrolls, with the field pinned under it.
                // Half and half, with or without a camera; no divider (30c).
                HStack(alignment: .top, spacing: 0) {
                    TitledScrollView {
                        card.padding(16)
                    }
                    .frame(maxWidth: .infinity)
                    automationsScroll { automations.padding(16) }
                        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
                        .frame(maxWidth: .infinity)
                }
            } else {
                automationsScroll {
                    VStack(alignment: .leading, spacing: 20) { card; automations }
                        .padding(16)
                }
                .defaultScrollAnchor(Self.startsAtBuilder ? .bottom : nil)
                .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > 900 } action: { wide = $0 }
        // A device's Automations page opens one in the builder (31).
        .environment(\.openAutomation, automationOpener(source))
        .environment(\.requestAutomation, automationRequester)
        .environment(\.openSuggestion, suggestionOpener)
        // Summaries for automations that have none for what they do now (changed in Home, or
        // saved before), written once each while the room is open (A8). Keyed on the automations
        // only, so storing a summary doesn't cancel and restart the run (m4).
        .task(id: automationDescriptions(source, vocabulary)) {
            await AutomationSummaries.refresh(source.automations, stored: summaries, vocabulary: vocabulary,
                                              writer: builder.writer, choice: modelChoice, context: context)
        }
    }

    /// Opens an automation from a device's Automations page in the builder (31), closing the
    /// Lights sheet first if it came from there.
    private func automationOpener(_ room: RoomSnapshot) -> OpenAutomation {
        // Read and used on the main actor only, where the closure runs.
        nonisolated(unsafe) let stored = summaries
        nonisolated(unsafe) let modelContext = context
        let builder = builder
        let vocabulary = vocabulary(room)
        let choice = modelChoice
        let lightsShown = $showLights
        return OpenAutomation { automation in
            lightsShown.wrappedValue = false
            builder.open(automation, stored: stored.first { $0.triggerID == automation.id },
                         vocabulary: vocabulary, choice: choice, context: modelContext)
        }
    }

    /// A remote's ••• opens an automation or starts one in the list here (27).
    private var automationRequester: RequestAutomation {
        let builder = builder
        return RequestAutomation(isEnabled: !builder.saving && builder.phase != .building && suggestions?.isWritingHome != true) { request in
            builder.request = request
        }
    }

    /// Suggest Changes for the room's lights, one after another (P4, S1a).
    @ViewBuilder private var suggestSheet: some View {
        if let room = store.room,
           let request = DeviceRoomContext.make(room: room, existing: existing, store: store, writes: writes, context: context).suggestions() {
            SuggestionPage(request: request, place: .sheet) { showSuggest = false }
                .suggestionSheet()
                .environment(\.openSuggestion, suggestionOpener)
        } else {
            ContentUnavailableView("No Lights", systemImage: "lightbulb.slash")
                .presentationDetents([.medium])
        }
    }

    /// Shows a suggestion's card in the list here, closing what it was tapped in (P4, S13). One for
    /// another room, from the house's page, opens that room; Back returns here (W1, Q17).
    private var suggestionOpener: OpenSuggestion {
        let suggestions = suggestions, lightsShown = $showLights, suggestShown = $showSuggest, other = $suggestedRoom
        let here = store.room?.id, canOpenOthers = usageSource != nil
        return OpenSuggestion(suggestions) { id, name, show in
            lightsShown.wrappedValue = false
            suggestShown.wrappedValue = false
            withAnimation(.snappy) { show() }
            if canOpenOthers, id != here { other.wrappedValue = RoomDestination(id: id, name: name) }
        }
    }

    /// What the list scrolls to: the open row, a new draft, or the building placeholder. The
    /// phase is part of it, so a Build's draft replacing its placeholder (the same row) scrolls too.
    private struct ScrollTarget: Equatable {
        var row: AutomationList.RowID?
        var phase: AutomationBuilder.Phase
    }

    private struct FirstRow: Equatable {
        var isAsked: Bool
        var row: AutomationList.RowID?
    }

    /// The list's scroll view: the open row, a new draft, or the building placeholder scrolls into
    /// view when it appears (30, A6, A8).
    private func automationsScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let row = builder.phase == .building ? AutomationList.RowID.draft : AutomationList.openRow(builder.draft)
        let target = ScrollTarget(row: row, phase: builder.phase)
        let content = content()
        return ScrollViewReader { proxy in
            TitledScrollView { content }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: target) { _, target in scroll(proxy, to: target.row) }
                // A new scroll view (the iPad turned, so the columns changed) finds the open row too.
                .onAppear { scroll(proxy, to: target.row) }
                // A suggestion opened from its page or Home Usage (P4). Marked
                // done only once it scrolled: a room that opens in two columns first lays out in
                // one, and that scroll view goes away.
                .task(id: suggestions?.scrollsTo) {
                    guard let room = store.room, let suggestions, let id = suggestions.scroll(in: room.id) else { return }
                    // After the card has its height, and after the open row's own scroll.
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(AutomationList.RowID.suggestion(id), anchor: .top) }
                    suggestions.didScroll()
                }
                // The same for a row about its fans (W3, K17).
                .task(id: store.room.flatMap { StandardSetStore.shared.scrollsTo[$0.id] }) {
                    guard let room = store.room, let row = StandardSetStore.shared.scrollsTo[room.id] else { return }
                    if case .sceneTime = row {
                        // A room that just opened has its scenes on the day only once their runs are read (F3.34).
                        for _ in 0..<20 where StandardSetStore.shared.handRuns[room.id] == nil && !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(AutomationList.RowID.standard(row), anchor: .top) }
                    StandardSetStore.shared.didScroll(in: room.id)
                }
                .onPreferenceChange(WaitingRowsKey.self) { [$waitingRows] rows in $waitingRows.wrappedValue = rows }
                // The count on its card was tapped (F43, C4): the first one, once the list has it.
                .task(id: FirstRow(isAsked: StandardSetStore.shared.showsFirst == store.room?.id, row: waitingRows.first)) {
                    guard let room = store.room?.id, StandardSetStore.shared.showsFirst == room, let first = waitingRows.first else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(first, anchor: .top) }
                    StandardSetStore.shared.didShowFirst()
                }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to row: AutomationList.RowID?) {
        guard let row else { return }
        Task {
            // After the row has its new height.
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation { proxy.scrollTo(row, anchor: .top) }
        }
    }

    /// Each automation's ID and description; the summary refresh runs again when they change.
    private func automationDescriptions(_ room: RoomSnapshot, _ vocabulary: AutomationVocabulary) -> [String] {
        room.automations.compactMap { automation in
            automation.draft.map { automation.id + " " + AutomationText.describe($0, in: vocabulary) }
        }
    }

    private func previewsNowPlaying(_ device: Device) -> Bool {
        #if DEBUG
        store is SampleHomeStore && (device.id == "media-bridge:sample-tv"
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

    #if DEBUG
    /// `-sampleDraft <state>` with `-sampleHome`: opens the builder in one state for screenshots,
    /// without Apple Intelligence (A10). overlaps (the mockup's draft: Overlaps and Ready),
    /// notResponding, cantSave, unavailable, building, edit (Room Empty opened in the list),
    /// blank (the sparkle with an empty field, 30).
    private func openSampleDraft() {
        guard let sampleWriter, let raw = sampleDraft,
              let kind = SampleHomeStore.SampleDraft(rawValue: raw), let room = store.room else { return }
        let vocabulary = vocabulary(room)
        let line = "\(AutomationModelChoice.privateCloud.label) · 2.1 s"
        switch kind {
        case .overlaps, .notResponding, .cantSave, .ambient, .fan, .humidifier:
            guard let draft = SampleHomeStore.sampleDraft(kind) else { return }
            let prompts: [SampleHomeStore.SampleDraft: String] = [
                .overlaps: "When the room empties at night, turn off the lamps, closet light and TV",
                .notResponding: "At 9 PM, turn on the humidifier and set the purifier low",
                .cantSave: "When the room has been empty for 10 minutes, turn off the TV",
                .ambient: "When someone comes in after dark, turn on the lamps for a warm ambient feeling",
                .fan: "At sunset, turn on the ceiling fan, oscillating",
                .humidifier: "When the kitchen drops below 40% humidity, run the humidifier at 55%, quietly",
            ]
            builder.show(draft, prompt: prompts[kind] ?? "", modelLine: line)
            builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, waits: false)
        case .unavailable:
            sampleWriter.unavailable = true
            builder.prompt = "When someone comes in after dark, turn on the lamps"
            builder.build(vocabulary: vocabulary, automations: room.automations, choice: .onDevice)
        case .building:
            sampleWriter.delay = .seconds(3600)
            builder.prompt = "When someone comes in after dark, turn on the lamps"
            builder.build(vocabulary: vocabulary, automations: room.automations, choice: .onDevice)
        case .blank:
            builder.prompt = ""
            builder.startBlank()
        case .edit:
            if let automation = room.automations.first(where: { $0.id == SampleHomeStore.sampleDraft(.edit)?.triggerID }) {
                builder.open(automation, stored: summaries.first { $0.triggerID == automation.id },
                             vocabulary: vocabulary, choice: .onDevice, context: context)
            }
        }
    }
    #endif

    private var menu: some View {
        Menu {
            #if DEBUG
            if let roomsOverview, roomsOverview.homeAccess == .ready {
                Button("Rooms", systemImage: "square.grid.2x2") { showRooms = true }
            }
            #endif
            if let room = store.room, store.access == .ready {
                roomMenu(room)
                if usageSource != nil { HomeUsageMenuButton { showUsage = true } }
                let sharing = doorLocks(room).sharing
                if AppRole.current == .setup, !StandardSetStore.shared.dismissed(in: room.id, sharing: sharing).isEmpty {
                    Button("Dismissed Suggestions", systemImage: "arrow.uturn.backward") { showDismissed = true }
                }
                if AppRole.current == .setup, StandardRoom.canHaveAnswers(room, sharing: sharing, templates: StandardSetStore.shared.templates.now) {
                    Button("Reset Suggestions…", systemImage: "arrow.counterclockwise") { asksReset = true }
                        .disabled(!StandardSetStore.shared.canReset(room.id, sharing: sharing))
                }
            }
            Button("Show in Home", systemImage: "house") { openURL(HomeLinks.homeApp) }
            Divider()
            Button("Settings…", systemImage: "gearshape") { showSettings = true }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    @ViewBuilder private func roomMenu(_ room: RoomSnapshot) -> some View {
        let existing = self.existing
        let choices = RoomLightsEditing.choices(of: existing)
        let arranged = RoomArrangement.arrange(room, choices)
        Section {
            if !store.accessorySettings.isEmpty {
                Button("Accessories…", systemImage: "slider.horizontal.3") { showAccessories = true }
            }
            if cleaningMapping != nil || !availableVacuums.isEmpty {
                Button("Cleaning Areas…", systemImage: "robotic.vacuum") { showCleaning = true }
            }
            if !room.homeScenes.isEmpty {
                let parts = RoomParts.now(room, usage)
                Menu("Scenes", systemImage: RoomScene.defaultSymbol) {
                    ForEach(room.homeScenes) { scene in
                        let own = room.scenes.contains { $0.id == scene.id }
                        Toggle(AccentNames.shown(scene.name), systemImage: SceneIcons.shared.symbol(for: scene, isVacuum: choices.isVacuum(scene.id), part: parts.part(of: scene)), isOn: Binding(
                            get: { own || choices.pinnedSceneIDs.contains(scene.id) },
                            set: { RoomLightsEditing.setPinned(scene.id, $0, roomID: room.id, existing: existing, in: context) }))
                        // A scene that changes this room is always shown.
                        .disabled(own)
                    }
                    // HomeKit can't tell a vacuum's scene, so each pinned scene can be marked by
                    // hand (C3), with the scene's name under the item.
                    let pinned = room.homeScenes.filter { choices.pinnedSceneIDs.contains($0.id) }
                    if !pinned.isEmpty {
                        Section {
                            ForEach(pinned) { scene in
                                Toggle(isOn: Binding(
                                    get: { choices.isVacuum(scene.id) },
                                    set: { RoomLightsEditing.setVacuum(scene.id, $0, roomID: room.id, existing: existing, in: context) })) {
                                    Label("Vacuum Symbol", systemImage: "robotic.vacuum.fill")
                                    Text(AccentNames.shown(scene.name))
                                }
                            }
                        }
                    }
                }
            }
            if room.offersNewScene() {
                Button("New Scene…", systemImage: "plus") { sceneEditor = SceneEditorModel(newIn: vocabulary(room)) }
            }
            if !arranged.hidden.isEmpty {
                Menu("Hidden Devices (\(arranged.hidden.count))", systemImage: "eye.slash") {
                    ForEach(arranged.hidden) { device in
                        Button("Unhide \(device.name)", systemImage: "eye") {
                            RoomLightsEditing.setHidden(device.channelIDs, false, roomID: room.id, existing: existing, in: context)
                        }
                    }
                }
            }
            let hiddenScenes = AppRole.current == .setup ? room.scenes.filter { StandardSetStore.shared.choices(in: room.id).hiddenScenes.contains($0.id) } : []
            if !hiddenScenes.isEmpty {
                Menu("Hidden Scenes (\(hiddenScenes.count))", systemImage: "eye.slash") {
                    ForEach(hiddenScenes) { scene in
                        Button("Unhide \(AccentNames.shown(scene.name))", systemImage: "eye") { StandardSetStore.shared.setSceneHidden(false, scene.id, in: room.id) }
                    }
                }
            }
            if !arranged.lights.isEmpty {
                Button("Save Current Lights as Room Lights", systemImage: "square.and.arrow.down") {
                    RoomLightsEditing.saveCurrent(arranged.lights, roomID: room.id, existing: existing, in: context)
                }
            }
        }
        if !room.automations.isEmpty {
            Section { pauseAll(room, existing: existing) }
        }
    }

    /// Pause All with its three times, disabled while nothing of the room's own is running;
    /// while the room is paused, Resume All with until when (34, from the Automations header).
    /// An automation that also acts in other rooms is left alone (C4).
    @ViewBuilder private func pauseAll(_ room: RoomSnapshot, existing: RoomLights?) -> some View {
        if let existing, let until = existing.pausedUntil, !existing.pausedTriggerIDs.isEmpty {
            Button {
                Task { await AutomationPause.resume(store: store, existing: existing, context: context) }
            } label: {
                Label("Resume All", systemImage: "play.fill")
                Text("Paused until \(until.formatted(date: .omitted, time: .shortened))")
            }
        } else {
            Menu {
                PauseChoices { choice in
                    Task { await AutomationPause.pause(choice, store: store, existing: existing, context: context) }
                }
            } label: {
                Label("Pause All", systemImage: "pause.fill")
                Text("This room's automations")
            }
            .disabled(AutomationLogic.toPause(room.automations).isEmpty)
        }
    }
}

#if DEBUG
// 30: the Automations column in each state, on the sample home: nothing open, Room Empty open
// (the others folded), a Build draft, a blank draft. Landscape for the iPad, portrait for the iPhone.
#Preview("Sample Draft, iPad Landscape", traits: .landscapeLeft) {
    RoomScreenPreview(draft: "overlaps")
}

#Preview("Nothing Open, iPad Landscape", traits: .landscapeLeft) {
    RoomScreenPreview(draft: nil)
}

#Preview("One Open, iPad Landscape", traits: .landscapeLeft) {
    RoomScreenPreview(draft: "edit")
}

#Preview("Blank Draft, iPad Landscape", traits: .landscapeLeft) {
    RoomScreenPreview(draft: "blank")
}

#Preview("Nothing Open, iPhone") {
    RoomScreenPreview(draft: nil)
}

#Preview("One Open, iPhone") {
    RoomScreenPreview(draft: "edit")
}

#Preview("Sample Draft, iPhone") {
    RoomScreenPreview(draft: "overlaps")
}

#Preview("Blank Draft, iPhone") {
    RoomScreenPreview(draft: "blank")
}

private struct RoomScreenPreview: View {
    let draft: String?

    var body: some View {
        NavigationStack {
            RoomScreen(store: SampleHomeStore(), roomName: "Bedroom", sampleDraft: draft)
        }
        .modelContainer(HomeData.container(inMemory: true))
    }
}
#endif

extension RoomScreen {
    /// `-sampleScrollToBuilder` with `-sampleHome`: the room opens scrolled to the end of the
    /// Automations list, for screenshots.
    static var startsAtBuilder: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains("-sampleScrollToBuilder")
        #else
        false
        #endif
    }
}
