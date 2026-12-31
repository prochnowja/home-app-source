import SwiftData
import SwiftUI
import UIKit

@main
struct HomeAppApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: any HomeStore
    private let roomName: String
    private let opensNamedRoom: Bool
    private let container: ModelContainer
    /// Device usage (P3), for the Usage pages.
    @State private var usage: UsageLibrary
    /// What Suggest Changes found (P4), kept on this device only.
    @State private var suggestions: SuggestionStore
    /// Suggest Changes for the whole house (W1): here, so it goes on whatever page is open.
    @State private var house = SuggestionHouse()
    #if DEBUG
    @State private var mediaBridge: MediaBridgeClient?
    #endif
    private let sampleRooms: [SampleHomeStore]

    private var opensSampleRoom: Bool {
        #if DEBUG
        opensNamedRoom || UserDefaults.standard.string(forKey: "sampleDraft") != nil
        #else
        false
        #endif
    }

    init() {
        let defaults = UserDefaults.standard
        StaleDefaults.remove(from: defaults)
        #if DEBUG
        // `-room "Office"` picks another room while testing.
        roomName = defaults.string(forKey: "room") ?? "Bedroom"
        opensNamedRoom = ProcessInfo.processInfo.arguments.contains("-room")
        #else
        roomName = "Bedroom"
        opensNamedRoom = false
        #endif
        if ProcessInfo.processInfo.arguments.contains("-sampleHome") {
            // `-sampleHome`: the sample Rooms overview, with nothing saved to disk. `-sampleAccess
            // denied` shows the no-access screen.
            let access: HomeAccess = defaults.string(forKey: "sampleAccess") == "denied" ? .denied : .ready
            #if DEBUG
            let bedroom = SampleBedroom.state == nil ? SampleHomeStore(access: access) : SampleBedroom.store(access)
            #else
            let bedroom = SampleHomeStore(access: access)
            #endif
            _store = State(initialValue: bedroom)
            var otherRooms = SampleHomeStore.otherRooms()
            #if DEBUG
            if SampleSuggestions.opensHouse { otherRooms = SampleSuggestions.houseRooms(otherRooms) }
            if SampleLivingRoom.state != nil { otherRooms = otherRooms.map(SampleLivingRoom.room) }
            if SampleStandardSet.state != nil { otherRooms = otherRooms.map(SampleStandardSet.room) }
            if SampleMotionRoom.state != nil { otherRooms.append(SampleMotionRoom.room()) }
            if SampleLocks.state == .several { otherRooms.append(SampleLocks.guestRoom()) }
            otherRooms = otherRooms.map(SampleTelevision.room)
            if SampleLargeHome.isOn { otherRooms = SampleLargeHome.grow(otherRooms) }
            #endif
            sampleRooms = access == .ready ? [bedroom] + otherRooms.map { SampleHomeStore(room: $0) } : []
            for store in sampleRooms { store.siblings = sampleRooms }
            #if DEBUG
            // `-sampleStore`: keep the sample home's choices (such as Arrange Rooms) across
            // launches, in a file of its own, never the real home's store.
            if ProcessInfo.processInfo.arguments.contains("-sampleStore") {
                try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
                container = HomeData.container(url: .applicationSupportDirectory.appending(path: "SampleHome.store"))
            } else {
                container = HomeData.container(inMemory: true)
            }
            #else
            container = HomeData.container(inMemory: true)
            #endif
            let seeded = ((try? container.mainContext.fetchCount(FetchDescriptor<RoomLights>())) ?? 0) > 0
            if !seeded { Self.seedSampleChoices(bedroom: bedroom, in: container.mainContext) }
            let summarized = ((try? container.mainContext.fetchCount(FetchDescriptor<AutomationSummary>())) ?? 0) > 0
            if !summarized { for store in [bedroom] + sampleRooms.dropFirst() { Self.seedSampleSummaries(store, in: container.mainContext) } }
            // Scene symbols and colors as if chosen with Change Icon (16), in memory only.
            for (sceneID, symbol, color) in SampleHomeStore.sampleSceneIcons {
                SceneIcons.shared.setSymbol(symbol, for: sceneID)
                SceneIcons.shared.setColor(color, for: sceneID)
            }
            // Automation icons as if chosen in the icon picker (34), in memory only.
            for (triggerID, symbol) in SampleHomeStore.sampleAutomationIcons {
                AutomationIcons.shared.set(symbol, for: triggerID)
            }
            _usage = State(initialValue: SampleUsage.library())
            let suggestions = SuggestionStore(file: nil)
            suggestions.makeWriter = { SampleSuggestionWriter() }
            #if DEBUG
            if SampleSuggestions.opensHouse { suggestions.makeWriter = { SampleSuggestions.houseWriter() } }
            #endif
            _suggestions = State(initialValue: suggestions)
        } else {
            #if DEBUG
            _mediaBridge = State(initialValue: MediaBridgeClient())
            #endif
            let home = HomeKitStore(roomName: roomName)
            _store = State(initialValue: home)
            container = HomeData.container(inMemory: false)
            let isTested = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            let usage = UsageLibrary(container: container, ledgerFile: isTested ? nil : UsageLibrary.defaultLedgerFile)
            _usage = State(initialValue: usage)
            _suggestions = State(initialValue: SuggestionStore(file: SuggestionStore.defaultFile))
            Self.connect(usage, to: home)
            sampleRooms = []
        }
    }

    /// The Mac that records brings its log into the usage pages and iCloud; the others fetch it
    /// from there, and only where the pages show (Setup). Not in the tests' own copy of the app.
    private static func connect(_ usage: UsageLibrary, to home: HomeKitStore) {
        usage.identities = { [weak home] in home?.usageIdentities() ?? [] }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // What this app made on any of this person's devices (F3.14).
        usage.madeRead = { [weak home] in home?.madeRead($0) }
        home.madeChanged = { [weak usage] in usage?.saveMade($0) }
        // What was changed in the room templates (F3.38, E11).
        if AppRole.current == .setup {
            let templates = StandardSetStore.shared.templates
            usage.templates = templates
            templates.changed = { [weak usage] in usage?.saveTemplates() }
        }
        #if targetEnvironment(macCatalyst)
        usage.automations = { [weak home] in home?.automationLook() }
        usage.outage = { [weak home] in home?.usageRecorder.outageReport }
        home.usageRecorder.logged = { [weak usage] in
            usage?.importLogs(home: UsageRecorder.directory, media: UsageRecorder.mediaDirectory)
        }
        home.usageRecorder.taggedScenes = { [weak usage] in Set(usage?.bedtimes.tags.map(\.key) ?? []) }
        guard !home.usageRecorder.enabled else {
            usage.recordsHere = true
            return
        }
        #endif
        if AppRole.current == .setup { usage.startReading() }
    }

    /// As if chosen from the menus: the wall switch hidden, and the Vacuum scene pinned with "Use
    /// Vacuum Symbol" on.
    private static func seedSampleChoices(bedroom: SampleHomeStore, in context: ModelContext) {
        let choices = RoomLights(roomID: SampleHomeStore.sampleRoomID)
        choices.hiddenChannelIDs = SampleHomeStore.sampleHiddenChannelIDs
        choices.fanChannelIDs = SampleHomeStore.sampleFanChannelIDs
        // `-sampleSlide switch` (24): the wall switch's fan side shown as a Switch.
        if SampleHomeStore.SlideSample.chosen == .powerSwitch {
            choices.fanChannelIDs.removeAll { $0 == SampleHomeStore.ceilingFanID }
            choices.switchChannelIDs = [SampleHomeStore.ceilingFanID]
        }
        // The relay is hidden until it's added (31); `-sampleRelays` starts with it added, shown.
        if SampleHomeStore.sampleRelays {
            choices.relayPairs = SampleHomeStore.sampleRelayPairs
        } else {
            choices.hiddenChannelIDs += SampleHomeStore.sampleRelayChannelIDs
        }
        choices.excludedLightIDs = SampleHomeStore.sampleExcludedLightIDs
        choices.pinnedSceneIDs = SampleHomeStore.samplePinnedSceneIDs
        choices.vacuumSceneIDs = SampleHomeStore.sampleVacuumSceneIDs
        // `-samplePausedAutomation`: Bedtime paused on its own until 7 AM (34).
        if SampleHomeStore.samplePausedAutomation {
            choices.triggerPauses = [AutomationLogic.encodePause(SampleHomeStore.samplePausedTriggerID,
                                                                 until: AutomationLogic.pauseEnd(.tomorrowMorning, now: .now))]
        }
        #if DEBUG
        // `-sampleLocks shared` (F53): the Hall's Entry Lock in the Bedroom and the Living Room too.
        if SampleLocks.state?.isShared == true {
            choices.sharedDevices = [SampleHomeStore.entryLockID]
            if let living = bedroom.homeRooms.first(where: { $0.name == SampleLivingRoom.roomName }) {
                let shown = RoomLights(roomID: living.id)
                shown.sharedDevices = [SampleHomeStore.entryLockID]
                context.insert(shown)
            }
        }
        #endif
        context.insert(choices)
        // `-sampleContacts` (35): the Entry Door as a Door with its lock, the Chest Freezer as a Freezer.
        if SampleHomeStore.sampleContacts {
            let hall = RoomLights(roomID: SampleHomeStore.hallRoomID)
            hall.contactKinds = [ContactEntries.encode(SampleHomeStore.entryDoorID, ContactKind.door.rawValue)]
            hall.doorLocks = [ContactEntries.encode(SampleHomeStore.entryDoorID, SampleHomeStore.entryLockID)]
            context.insert(hall)
            let kitchen = RoomLights(roomID: SampleHomeStore.kitchenRoomID)
            kitchen.contactKinds = [ContactEntries.encode(SampleHomeStore.freezerID, ContactKind.freezer.rawValue)]
            context.insert(kitchen)
        }
        context.insert(RoomCleaningMapping(roomID: SampleHomeStore.sampleMappedRoomID,
                                           vacuumID: SampleHomeStore.sampleMappedVacuumID, areaIDs: [1]))
        if let room = bedroom.room {
            let arranged = RoomArrangement.arrange(room, RoomLightsEditing.choices(of: choices))
            let mainLights = RoomLightsLogic.included(arranged.lights, RoomLightsEditing.state(of: choices))
            RoomLightsEditing.saveCurrent(mainLights, roomID: room.id, existing: choices, in: context)
        }
    }

    /// The sample automations' summaries, as if each was written when it was saved; Lamps When
    /// Dark has none, so opening the room writes it (A8, A10).
    private static func seedSampleSummaries(_ store: SampleHomeStore, in context: ModelContext) {
        guard let room = store.room else { return }
        let vocabulary = AutomationVocabulary(room: room)
        for automation in room.automations {
            guard let draft = automation.draft, let text = SampleHomeStore.sampleSummaries[automation.id] else { continue }
            context.insert(AutomationSummary(triggerID: automation.id, text: text,
                                             fingerprint: AutomationText.describe(draft, in: vocabulary)))
        }
        try? context.save()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let home = store as? HomeKitStore {
                    if opensNamedRoom {
                        NavigationStack { RoomScreen(store: home, roomName: roomName, roomsOverview: home, managesPause: false, usageSource: .live(home)) }
                    } else {
                        HomeTabsView(source: .live(home))
                    }
                } else if sampleRooms.isEmpty {
                    NavigationStack { RoomScreen(store: store, roomName: roomName) }
                } else if opensSampleRoom, let room = sampleRooms.first(where: { $0.room?.name == roomName }) ?? sampleRooms.first {
                    // `-room` or `-sampleDraft` with `-sampleHome`: the sample room's own view.
                    NavigationStack { RoomScreen(store: room, roomName: roomName, usageSource: .sample(sampleRooms)) }
                } else {
                    HomeTabsView(source: .sample(sampleRooms))
                }
            }
            .background {
                if let home = store as? HomeKitStore {
                    HomePauseUpdates(home: home)
                    OwnedActionSetsSync(home: home)
                    ShownSync(home: home, usage: usage)
                }
            }
            #if DEBUG
            .modifier(SampleMatchCover())
            .modifier(SampleFanSymbolsCover())
            .environment(mediaBridge)
            .onChange(of: scenePhase, initial: true) { _, new in
                mediaBridge?.setForeground(new != .background)
            }
            .task { if HomeUsageProfile.isOn { await HomeUsageProfile.shared.run(rooms: sampleRooms, library: usage) } }
            .task {
                guard SampleStandardSet.state != nil, let store = sampleRooms.first(where: { $0.room?.name == SampleStandardSet.roomName }) else { return }
                await SampleStandardSet.start(store, suggestions: suggestions, usage: usage, context: container.mainContext)
            }
            .task {
                guard SampleLivingRoom.state != nil, let store = sampleRooms.first(where: { $0.room?.name == SampleLivingRoom.roomName }) else { return }
                await SampleLivingRoom.start(store, suggestions: suggestions, usage: usage, context: container.mainContext)
            }
            .task {
                guard SampleMotionRoom.state != nil, let store = sampleRooms.first(where: { $0.room?.name == SampleMotionRoom.roomName }) else { return }
                await SampleMotionRoom.start(store, suggestions: suggestions, usage: usage, context: container.mainContext)
            }
            .task {
                guard SampleBedroom.state != nil, let store = sampleRooms.first else { return }
                await SampleBedroom.start(store, suggestions: suggestions, usage: usage, context: container.mainContext)
            }
            .task {
                guard SampleLocks.state != nil, let store = sampleRooms.first(where: { $0.room?.name == SampleLocks.roomName }) else { return }
                await SampleLocks.start(store, suggestions: suggestions, usage: usage, context: container.mainContext)
            }
            .task {
                guard SampleSuggestions.startsWithResults, let bedroom = sampleRooms.first else { return }
                let saved = try? container.mainContext.fetch(FetchDescriptor<RoomLights>()).first { $0.roomID == SampleHomeStore.sampleRoomID }
                await SampleSuggestions.seed(suggestions, bedroom: bedroom, library: usage, choices: RoomLightsEditing.choices(of: saved ?? nil))
            }
            #endif
            .environment(usage)
            .environment(suggestions)
            .environment(house)
            .background { SceneNamesWatch(store: store, usage: usage) }
            .onChange(of: usage.knownBedtimes, initial: true) { _, bedtimes in StandardSetStore.shared.bedtimes = bedtimes }
            .onChange(of: scenePhase) { old, new in
                house.setActive(new != .background)
                if old == .background, new != .background { store.refresh() }
            }
        }
        .modelContainer(container)
    }
}

/// Passes on what switches show as, and their relays, to this person's other devices, and stores what they
/// chose (F50, E9): when either changes, once the home is there, and as the app comes to the front.
private struct ShownSync: View {
    let home: HomeKitStore
    let usage: UsageLibrary

    @Query private var saved: [RoomLights]
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    private struct Key: Equatable {
        var choices: [[String]]
        var rooms: Int
        /// Goes up as something comes from iCloud.
        var revision: Int
        var knows: Bool
        var isActive: Bool
    }

    var body: some View {
        let choices = saved.filter { !$0.fanChannelIDs.isEmpty || !$0.switchChannelIDs.isEmpty || !$0.relayPairs.isEmpty }
            .map { [$0.roomID] + $0.fanChannelIDs + ["|"] + $0.switchChannelIDs + ["|"] + $0.relayPairs }.sorted { $0[0] < $1[0] }
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: Key(choices: choices, rooms: home.rooms.count, revision: usage.revision, knows: usage.knowsShown, isActive: scenePhase == .active), initial: true) { _, key in
                guard key.rooms > 0, key.knows, key.isActive, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                usage.settleShown({ home.serviceRooms() }, in: context)
            }
    }
}

/// Tells the usage library the home's scenes when one is renamed, added or gone, and as the app comes
/// and goes (F3c, N4). A view of its own, so a change in a room doesn't work out the whole app again.
private struct SceneNamesWatch: View {
    let store: any HomeStore
    let usage: UsageLibrary

    @Environment(\.scenePhase) private var scenePhase

    private struct Key: Equatable {
        var scenes: [String]
        var phase: ScenePhase
    }

    var body: some View {
        let scenes = store.knownScenes
        Color.clear
            .accessibilityHidden(true)
            .task(id: Key(scenes: scenes.map { "\($0.id) \($0.name)" }, phase: scenePhase)) { await usage.followNames(scenes, isActive: scenePhase == .active) }
    }
}

#if DEBUG
/// `-sampleFanSymbols` (Debug, 18b, 18c): every fan symbol moving as it does on a fan that's on,
/// over a faint red still copy, so a screenshot shows which part of each symbol turns (only its
/// blades; the filled ceiling fans' drawn blades, 18c; or nothing).
private struct SampleFanSymbolsCover: ViewModifier {
    @State private var showing = ProcessInfo.processInfo.arguments.contains("-sampleFanSymbols")

    static var symbols: [String] {
        var all: [String] = []
        for symbol in LightIcons.fanOptions + DeviceSymbol.checkedFans where !all.contains(symbol) { all.append(symbol) }
        return all
    }

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $showing) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 16) {
                    ForEach(Self.symbols, id: \.self) { symbol in
                        VStack(spacing: 6) {
                            ZStack {
                                Image(systemName: symbol).foregroundStyle(.red.opacity(0.35))
                                DeviceSymbol(name: symbol, active: true, animates: true, spin: 0.35)
                                    .foregroundStyle(.primary.opacity(0.8))
                            }
                            .font(.system(size: 64, weight: .semibold))
                            .frame(height: 90)
                            Text(symbol).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
                        }
                    }
                }
                .padding()
                // The ceiling fans at the room card's size (18c): off, then on at a slow and a
                // fast speed, as on the card.
                HStack(spacing: 16) {
                    ForEach(Array(DeviceSymbol.ceilingFans.sorted()), id: \.self) { symbol in
                        ForEach([nil, 0.6, 2.0] as [Double?], id: \.self) { speed in
                            DeviceSymbol(name: symbol, active: speed != nil, animates: true, spin: speed ?? 1,
                                         lightOn: FanLightOverlay.hasLight(symbol) ? speed != nil : nil)
                                .font(.system(size: 74 * 0.39, weight: .semibold))
                                .foregroundStyle(speed != nil ? Theme.airGlyph : Color.secondary)
                                .frame(width: 74, height: 74)
                                .background(speed != nil ? Theme.airSquircle : Theme.off, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                    }
                }
                .padding()
                // The light-and-fan symbols with their light on (18b, item 5), framed, large and
                // at the room card's size.
                HStack(spacing: 24) {
                    ForEach(["fan.and.light.ceiling.fill", "fan.and.light.ceiling"], id: \.self) { symbol in
                        ForEach([64.0, 23.0], id: \.self) { size in
                            DeviceSymbol(name: symbol, lightOn: true)
                                .font(.system(size: size, weight: .semibold))
                                .foregroundStyle(Theme.airGlyph)
                                .border(.blue.opacity(0.3), width: 0.5)
                                .frame(width: size * 1.6, height: size * 1.6)
                                .background(Theme.airSquircle, in: RoundedRectangle(cornerRadius: size * 0.4, style: .continuous))
                        }
                    }
                }
                .padding()
            }
        }
    }
}

/// `-sampleMatch find|match|done` (Debug): Match Lights over the screen against the virtual wall,
/// run on its own up to that step, for screenshots without a camera.
private struct SampleMatchCover: ViewModifier {
    @State private var step = UserDefaults.standard.string(forKey: "sampleMatch").flatMap(MatchLightsScreen.AutoRun.init)

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding(get: { step != nil }, set: { if !$0 { step = nil } })) {
            if let step {
                MatchLightsScreen(makeSession: {
                    let wall = VirtualWallSource()
                    var timing = LightMatchSession.Timing(settleCamera: .milliseconds(300), settleFind: .milliseconds(400),
                                                          settleStep: .milliseconds(500), nudgeGap: .milliseconds(100))
                    // Slow enough to catch the match half way.
                    if step == .match { timing.settleStep = .seconds(4) }
                    return LightMatchSession(groupName: "Shelf Lights", symbol: "light.strip.2.fill", members: VirtualWall.sampleMembers(),
                                             saved: wall.wall.settings, source: wall,
                                             writer: LightMatchWriter(write: { await wall.write($0) }, saveScene: { _, _ in true }),
                                             timing: timing)
                }, autoRun: step)
                .onAppear(perform: turnLandscape)
            }
        }
    }

    /// `-sampleLandscape`: turns the screen to landscape for the iPad screenshots.
    private func turnLandscape() {
        guard ProcessInfo.processInfo.arguments.contains("-sampleLandscape"),
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
    }
}
#endif
