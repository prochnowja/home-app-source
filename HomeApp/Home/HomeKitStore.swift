import Foundation
import HomeKit
import Observation
import os
import Synchronization

/// The selected HomeKit home, shared by the overview and each room detail. Accessory
/// notifications keep the room snapshots current while the app is open.
@Observable
final class HomeKitStore: NSObject, HomeStore {
    private(set) var rooms: [RoomSnapshot] = []
    private(set) var areas: [RoomArea] = []
    private(set) var unassigned: RoomSnapshot?
    var homeRooms: [RoomSnapshot] { rooms }
    private(set) var homeAccess: HomeAccess = .waiting
    let cameraViewer = RoomCameraViewer()
    #if targetEnvironment(macCatalyst)
    /// The usage log, on the Mac mini only (P3).
    let usageRecorder = UsageRecorder()
    #endif
    var defaultRoomID: String?

    var access: HomeAccess {
        guard homeAccess == .ready else { return homeAccess }
        return room == nil ? .noRoom(roomName) : .ready
    }

    var room: RoomSnapshot? {
        defaultRoomID.flatMap { room(id: $0) }
    }

    func homeAutomations() -> HomeAutomations? { defaultRoomID.flatMap { homeAutomations(around: $0) } }
    func movesActions(saving draft: AutomationDraft) -> Bool { defaultRoomID.map { movesActions(saving: draft, roomID: $0) } ?? false }

    func room(id: String) -> RoomSnapshot? {
        if unassigned?.id == id { return unassigned }
        return rooms.first { $0.id == id }
    }

    /// Once the home has loaded, so none is missing only for now (F3c, N4). Every room lists all of
    /// the home's own, so they're taken from one; an automation's are only where it acts.
    var knownScenes: [RoomScene] {
        guard homeAccess == .ready, triggerIDs != nil else { return [] }
        let all = rooms + [unassigned].compactMap(\.self)
        var seen: Set<String> = []
        return ((all.first?.homeScenes ?? []) + all.flatMap(\.automationScenes)).filter { seen.insert($0.id).inserted }
    }

    func store(for roomID: String) -> any HomeStore {
        HomeKitRoomStore(home: self, roomID: roomID)
    }
    /// Set from the home's triggers once HomeKit has loaded the home (`homeManagerDidUpdateHomes`).
    private(set) var triggerIDs: Set<String>?

    @ObservationIgnored private let manager = HMHomeManager()
    @ObservationIgnored private let roomName: String
    @ObservationIgnored private var homesLoaded = false
    @ObservationIgnored private(set) var home: HMHome?
    /// The action sets this app made for automations (stored with their summaries, SchemaV7),
    /// each with the automation it was made for, set by `OwnedActionSetsSync`. Only these and those in
    /// `made`, when one automation runs them, are the app's to rename or change, and they aren't listed
    /// as scenes.
    @ObservationIgnored var recordedActionSets: [String: String] = [:] {
        didSet {
            guard recordedActionSets != oldValue else { return }
            automationCache.note(.recordedActionSets)
            rebuild()
        }
    }
    var recordedActionSetIDs: Set<String> { Set(recordedActionSets.keys) }
    /// The same for what this app made on this person's other devices (F3.14).
    @ObservationIgnored private var made = MadeKeeper()
    /// Something to keep and share about them.
    @ObservationIgnored var madeChanged: (MadeKeeper.Change) -> Void = { _ in }
    /// Hashed names, which are read with every rebuild.
    @ObservationIgnored private var madeNames: [[String]: MadeAutomations.Names] = [:]
    /// The once-only purifier action cleanup is running (17c).
    @ObservationIgnored var purifierCleanupRunning = false

    /// What's kept and shared about them, as it was just read. Until iCloud has answered it says nothing,
    /// and only what this device made is its own.
    func madeRead(_ read: MadeKeeper) {
        guard read != made else { return }
        made = read
        automationCache.note(.recordedActionSets)
        rebuild()
    }

    /// Notes what this device made and follows renames, so that what's read next is right at once.
    private func followMade(in home: HMHome) {
        guard let change = made.follow(madeSets(in: home), recorded: recordedActionSets, at: .now) else { return }
        automationCache.note(.recordedActionSets)
        madeChanged(change)
    }

    /// This app just made these.
    func noteMade(_ sets: [MadeKeeper.HomeSet]) {
        if let change = made.made(sets, at: .now) { madeChanged(change) }
    }

    /// The later automations of a break that this app made, renamed or took away (F3i).
    func noteLaters(_ now: Set<MadeAutomations.Names>, gone: Set<MadeAutomations.Names>) {
        if let change = made.madeLaters(now, gone: gone.subtracting(now), at: .now) { madeChanged(change) }
    }

    /// This app is about to have a new automation run a scene that was there: it stays someone's own.
    func attachMade(_ trigger: HMTrigger, to set: HMActionSet) {
        let set = MadeKeeper.HomeSet(id: set.uniqueIdentifier.uuidString, trigger: trigger.uniqueIdentifier.uuidString, names: .init(automation: trigger.name, scene: set.name))
        if let change = made.attach(set, at: .now) { madeChanged(change) }
    }

    /// This app took an automation away; `sets` as they were before.
    func forgetMade(_ triggerID: String, _ sets: [MadeKeeper.HomeSet]) {
        if let change = made.removed(triggerID, sets, at: .now) { madeChanged(change) }
    }

    /// The scenes its automations run, but for Apple Home's own kinds (A5).
    func madeSets(in home: HMHome) -> [MadeKeeper.HomeSet] {
        // The later ones of a break are the first's (F3i).
        let triggers = breakPairs(in: home).once(home.triggers) { $0.uniqueIdentifier.uuidString }.map { trigger in
            MadeKeeper.HomeTrigger(id: trigger.uniqueIdentifier.uuidString, name: trigger.name, scenes: trigger.actionSets.map {
                .init(id: $0.uniqueIdentifier.uuidString, name: $0.name, isUserDefined: $0.actionSetType == HMActionSetTypeUserDefined)
            })
        }
        return MadeKeeper.sets(of: triggers) { automation, scene in
            let key = [automation, scene], names = madeNames[key] ?? .init(automation: automation, scene: scene)
            madeNames[key] = names
            return names
        }
    }

    /// `recordedActionSetIDs` that exactly one of the home's automations runs, and those another of this
    /// person's devices made. The ones a break makes of one count as that one (F3i, Z4b).
    func ownedActionSetIDs(in home: HMHome) -> Set<String> {
        var counts: [String: Int] = [:]
        for trigger in breakPairs(in: home).once(home.triggers, { $0.uniqueIdentifier.uuidString }) {
            for set in trigger.actionSets { counts[set.uniqueIdentifier.uuidString, default: 0] += 1 }
        }
        return ActionSetOwnership.owned(recorded: recordedActionSetIDs, triggersPerSet: counts).union(made.owned(madeSets(in: home)))
    }

    /// The scenes two automations share and this app may change from either: a room's accent lights and its
    /// Lights at Dusk, both noted with it. By scene, those two (F3o).
    func sharedActionSets(in home: HMHome) -> [String: [String]] {
        made.pairs(madeSets(in: home), recorded: recordedActionSets).filter { _, ids in
            let triggers = ids.compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
            return triggers.count == 2 && SharedScene.isPair(Self.starts(of: triggers[0], in: home), Self.starts(of: triggers[1], in: home))
        }
    }

    /// The scenes a save of an automation may change. `ownedActionSetIDs` are those that belong to one, which
    /// the scene list hides and the Scene Editor refuses (F3o, Q8).
    func changeableActionSetIDs(in home: HMHome) -> Set<String> { ownedActionSetIDs(in: home).union(sharedActionSets(in: home).keys) }

    /// A second automation runs the first one's scene now; `leaving` is the one it had (F3o).
    func noteShared(_ set: MadeKeeper.HomeSet, with first: MadeKeeper.HomeSet, leaving: MadeKeeper.HomeSet?) {
        if let change = made.share(set, with: first, leaving: leaving, at: .now) { madeChanged(change) }
    }

    /// It has one of its own again; `set` is the one it shared.
    func noteUnshared(_ set: MadeKeeper.HomeSet) {
        if let change = made.unshare(set, at: .now) { madeChanged(change) }
    }

    /// The automations a break divides, as they were last read, and the names they were read by (F3i).
    @ObservationIgnored private var pairsRead: (names: [String], pairs: BreakPairs)?

    func breakPairs(in home: HMHome) -> BreakPairs {
        let names = home.triggers.flatMap { [$0.uniqueIdentifier.uuidString, $0.name] }
        if let pairsRead, pairsRead.names == names { return pairsRead.pairs }
        let pairs = readBreakPairs(in: home)
        pairsRead = (names, pairs)
        return pairs
    }

    /// Something about an automation may have changed.
    func forgetBreakPairs() { pairsRead = nil }

    /// When each characteristic's value last arrived (HomeKit doesn't keep it).
    @ObservationIgnored private var updated: [UUID: Date] = [:]
    /// White or color for each light that does both (16a), kept across launches on this device.
    @ObservationIgnored private var lightModes = LightModeTracker(seen: HomeKitStore.loadLightModes())
    /// When each accessory was seen to stop responding while the app was open.
    @ObservationIgnored private var unreachableSince: [UUID: Date] = [:]
    /// Each contact sensor's state as last seen, and when the app saw it change (35): only a
    /// change HomeKit reported while the app was open has a time; one found on a read (it changed
    /// while the app wasn't running) has none, so no open time is guessed.
    @ObservationIgnored private var stateSeen: [UUID: StateSeen] = [:]
    /// Which televisions answer (21e, T10).
    @ObservationIgnored var televisionAnswers = TelevisionAnswers()
    /// Accessories whose notifications are already on, so a reload doesn't ask again.
    @ObservationIgnored private var watched: Set<UUID> = []
    @ObservationIgnored private var thermostatWrites: Set<String> = []
    @ObservationIgnored private var fixtureWrites: Set<String> = []
    @ObservationIgnored private var accessoryRemovals: Set<UUID> = []
    /// When this app ran each scene (16), by action set ID.
    @ObservationIgnored var ranAt: [String: Date] = [:]
    @ObservationIgnored private let vacuumControls = MatterVacuums()
    /// HomeKit's callbacks, gathered into one rebuild about 100 ms after the first (32, A1).
    @ObservationIgnored private let scheduler = RebuildScheduler<UUID>()
    /// Each room's automations between rebuilds (32, A3).
    @ObservationIgnored private var automationCache = RoomAutomationCache<RoomAutomations>()
    /// The re-read after a launch or a return, for its signpost (32, A7).
    @ObservationIgnored private var readBurst = ReadBurst()
    @ObservationIgnored private var readBurstInterval: OSSignpostIntervalState?

    init(roomName: String) {
        self.roomName = roomName
        super.init()
        manager.delegate = self
        scheduler.onFlush = { [weak self] work in self?.flush(work) }
        #if targetEnvironment(macCatalyst)
        usageRecorder.shownScene = { [weak self] room, cameOn in await self?.shownSceneKey(in: room, cameOn: cameOn) }
        usageRecorder.matches = { [weak self] scene in await self?.sceneMatches(scene) }
        #endif
    }

    // MARK: Loading

    /// The home's services with the names that match them on another device (P3, V1b). Asked for
    /// as they're needed and never kept.
    func usageIdentities() -> [UsageServiceIdentity] {
        guard let home else { return [] }
        // The room for accessories in no room is named by HomeKit, in each device's own language.
        let noRoom = home.roomForEntireHome().uniqueIdentifier
        return home.accessories.flatMap { accessory in
            accessory.services.compactMap { service in
                let kind = UsageNames.device(service.serviceType)
                guard kind != "other" else { return nil }
                let room = accessory.room.flatMap { $0.uniqueIdentifier == noRoom ? nil : $0.name } ?? ""
                return UsageServiceIdentity(service: service.uniqueIdentifier.uuidString, accessory: accessory.uniqueIdentifier.uuidString,
                                            roomName: room, accessoryName: accessory.name, serviceName: service.name,
                                            type: service.serviceType, kind: kind)
            }
        }
    }

    /// The room of each of the home's services, for what's stored by room (F50, E9). Not one in no room.
    func serviceRooms() -> [String: String] {
        guard let home else { return [:] }
        let noRoom = home.roomForEntireHome().uniqueIdentifier
        return home.accessories.reduce(into: [:]) { rooms, accessory in
            guard let room = accessory.room?.uniqueIdentifier, room != noRoom else { return }
            for service in accessory.services where UsageNames.device(service.serviceType) != "other" { rooms[service.uniqueIdentifier.uuidString] = room.uuidString }
        }
    }

    private func reload() {
        let status = manager.authorizationStatus
        // A refusal can arrive as a status change alone, with no home update after it, so it's
        // checked before waiting for the homes.
        guard status.contains(.determined) else {
            reset(to: .waiting)
            return
        }
        guard status.contains(.authorized) else {
            reset(to: .denied)
            return
        }
        guard homesLoaded else {
            reset(to: .waiting)
            return
        }

        let match: (HMRoom) -> Bool = { $0.name.localizedCaseInsensitiveCompare(self.roomName) == .orderedSame }
        let currentHome = manager.homes.first { $0.uniqueIdentifier == self.home?.uniqueIdentifier }
        guard let home = currentHome ?? manager.homes.first(where: { $0.rooms.contains(where: match) }) ?? manager.homes.first else {
            reset(to: .noHome)
            return
        }
        if home.uniqueIdentifier != self.home?.uniqueIdentifier { reset(to: .waiting) }
        self.home = home
        home.delegate = self
        if !home.rooms.contains(where: { $0.uniqueIdentifier.uuidString == defaultRoomID }) {
            defaultRoomID = home.rooms.first(where: match)?.uniqueIdentifier.uuidString
        }

        let accessoryIDs = Set(home.accessories.map(\.uniqueIdentifier))
        watched.formIntersection(accessoryIDs)
        unreachableSince = unreachableSince.filter { accessoryIDs.contains($0.key) }
        for accessory in home.accessories {
            accessory.delegate = self
            if watched.insert(accessory.uniqueIdentifier).inserted {
                if !readBurst.isActive { beginReadBurst() }
                watch(accessory)
            }
        }
        // Rooms or accessories may have moved, so each room's automations are read again, and
        // this full rebuild covers anything that was waiting (A2, A3).
        automationCache.note(.membership)
        forgetBreakPairs()
        scheduler.reset()
        rebuild()
        homeAccess = .ready
        #if targetEnvironment(macCatalyst)
        // The Mac records; it doesn't change the home on its own, so no launch cleanup here (P3).
        usageRecorder.homeLoaded(home)
        #else
        cleanUpPurifierActionsIfNeeded()
        #endif
    }

    private func reset(to access: HomeAccess) {
        #if targetEnvironment(macCatalyst)
        usageRecorder.homeLost()
        #endif
        vacuumControls.reset()
        cameraViewer.close()
        cameraViewer.stills.clear()
        home = nil
        defaultRoomID = nil
        rooms = []
        areas = []
        unassigned = nil
        triggerIDs = nil
        updated = [:]
        unreachableSince = [:]
        stateSeen = [:]
        televisionAnswers = TelevisionAnswers()
        watched = []
        scheduler.reset()
        automationCache.removeAll()
        forgetBreakPairs()
        readBurst.reset()
        endReadBurst()
        homeAccess = access
    }

    /// Turns on notifications for every characteristic the screen shows, and reads each once so
    /// the screen starts from fresh values.
    private func watch(_ accessory: HMAccessory) {
        #if targetEnvironment(macCatalyst)
        defer { usageRecorder.readAgain(accessory) }
        #endif
        let accessoryID = accessory.uniqueIdentifier
        var types = Self.shownTypes
        if accessory.services.contains(where: { $0.serviceType == HMServiceTypeWindowCovering }) { types.formUnion(Self.shadeTypes) }
        if accessory.services.contains(where: { $0.serviceType == HMServiceTypeLockMechanism }) { types.formUnion(Self.lockTypes) }
        if accessory.services.contains(where: { $0.serviceType == HMServiceTypeStatelessProgrammableSwitch }) { types.formUnion(Self.remoteTypes) }
        watchTelevision(accessory)
        for service in accessory.services {
            for characteristic in service.characteristics where types.contains(characteristic.characteristicType.uppercased()) {
                let id = characteristic.uniqueIdentifier
                if characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
                    characteristic.enableNotification(true) { error in
                        if let error { Log.debug("notification not enabled: \(error.localizedDescription)") }
                    }
                }
                if characteristic.properties.contains(HMCharacteristicPropertyReadable) {
                    let generation = readBurst.readStarted()
                    characteristic.readValue { [weak self] error in
                        Task { @MainActor in
                            guard let self else { return }
                            if error == nil { self.updated[id] = .now }
                            self.readBurst.readFinished(generation: generation)
                            self.scheduler.mark(accessoryID)
                        }
                    }
                }
            }
        }
    }

    /// Also what the Mac's usage log records (P3).
    static let shownTypes: Set<String> = [
        HMCharacteristicTypePowerState, HMCharacteristicTypeActive, HMCharacteristicTypeBrightness,
        HMCharacteristicTypeRotationSpeed, HMCharacteristicTypeOccupancyDetected, HMCharacteristicTypeMotionDetected,
        HMCharacteristicTypeCurrentTemperature, HMCharacteristicTypeCurrentRelativeHumidity,
        HMCharacteristicTypeAirQuality, HMCharacteristicTypeCurrentLightLevel, HMCharacteristicTypePM2_5Density,
        // A purifier's mode, activity, filter and lock (17).
        HMCharacteristicTypeTargetAirPurifierState, HMCharacteristicTypeCurrentAirPurifierState,
        HMCharacteristicTypeFilterLifeLevel, HMCharacteristicTypeFilterChangeIndication, HMCharacteristicTypeLockPhysicalControls,
        // A fan's Auto / Manual, oscillation and direction (18).
        HMCharacteristicTypeTargetFanState, HMCharacteristicTypeSwingMode, HMCharacteristicTypeRotationDirection,
        // A humidifier's target, activity and mute (22).
        HMCharacteristicTypeHumidifierThreshold, HMCharacteristicTypeCurrentHumidifierDehumidifierState,
        HMCharacteristicTypeMute,
        HMCharacteristicTypeCurrentMediaState,
        HMCharacteristicTypeCurrentHeatingCooling, HMCharacteristicTypeTargetHeatingCooling,
        HMCharacteristicTypeTargetTemperature, HMCharacteristicTypeHeatingThreshold, HMCharacteristicTypeCoolingThreshold,
        HMCharacteristicTypeCurrentPosition, HMCharacteristicTypeTargetPosition,
        HMCharacteristicTypeCurrentDoorState, HMCharacteristicTypeTargetDoorState,
        HMCharacteristicTypeCurrentLockMechanismState, HMCharacteristicTypeTargetLockMechanismState,
        HMCharacteristicTypeContactState, HMCharacteristicTypeObstructionDetected,
        // A lock's last action, and a sensor's or lock's battery (35).
        HMCharacteristicTypeLockMechanismLastKnownAction, HMCharacteristicTypeBatteryLevel,
        // A light's color (14), and whether Adaptive Lighting is running.
        HMCharacteristicTypeHue, HMCharacteristicTypeSaturation, HMCharacteristicTypeColorTemperature,
        AdaptiveLighting.activeTransitionCountType,
    ]

    /// Watched only on an accessory with a shade (25), and kept out of `shownTypes` so the usage
    /// log records nothing new.
    static let shadeTypes: Set<String> = [HMCharacteristicTypePositionState, HMCharacteristicTypeStatusLowBattery]
    /// Watched only on an accessory with a lock (24), and kept out of `shownTypes` too.
    static let lockTypes: Set<String> = [HMCharacteristicTypeStatusLowBattery]
    /// Watched only on an accessory with buttons (27): its battery, and each button's place on it.
    static let remoteTypes: Set<String> = [HMCharacteristicTypeStatusLowBattery, HMCharacteristicTypeLabelIndex]

    /// The states the app times as it sees them change: a contact sensor's (35), a garage door's
    /// and a lock's (24).
    nonisolated static let timedTypes: Set<String> = [
        HMCharacteristicTypeContactState, HMCharacteristicTypeCurrentDoorState, HMCharacteristicTypeCurrentLockMechanismState,
    ]

    /// Reads every value again and makes sure notifications are on: on returning to the app,
    /// since nothing arrives while it's in the background.
    func refresh() {
        watched.removeAll()
        reload()
    }

    // MARK: The snapshot

    /// Rebuilds every room now. The app's own writes call this, so what they changed shows at
    /// once; HomeKit's callbacks go through `scheduler` instead (A1, A2).
    func rebuild() {
        guard let home else { return }
        let signposter = StoreSignposts.signposter
        let interval = signposter.beginInterval("Full Rebuild")
        followMade(in: home)
        let shared = sharedData(in: home)
        let wholeHome = home.roomForEntireHome()
        let homeTriggerIDs = Set(home.triggers.map(\.uniqueIdentifier.uuidString))
        if homeTriggerIDs != triggerIDs { triggerIDs = homeTriggerIDs }
        let next = home.rooms
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { snapshot($0, in: home, shared: shared) }
        if rooms != next { rooms = next }
        rebuildAreas()
        updateUnassigned(wholeHome, in: home, shared: shared)
        signposter.endInterval("Full Rebuild", interval, "\(next.count + 1) rooms")
        scheduler.fullRebuildDone()
        didRebuild()
    }

    /// After this app changed an automation or a scene itself (HomeKit doesn't report those
    /// back to it): each room's automations are read again, then every room is rebuilt (A3).
    func rebuildAfterOwnChange() {
        automationCache.note(.ownChange)
        forgetBreakPairs()
        rebuild()
    }

    /// One accessory changed: its rooms are rebuilt with the next flush (A1).
    private func scheduleRebuild(of accessoryID: UUID, after change: RoomAutomationCache<RoomAutomations>.Change) {
        automationCache.note(change)
        if change.invalidates { forgetBreakPairs() }
        scheduler.mark(accessoryID)
    }

    /// A value read on its own arrived: its rooms with the next flush.
    func rebuildSoon(_ accessoryID: UUID) { scheduler.mark(accessoryID) }

    /// The home's scenes, automations or groups changed: every room is rebuilt with the next
    /// flush, which replaces any partial one (A2).
    private func scheduleFull(_ change: RoomAutomationCache<RoomAutomations>.Change) {
        automationCache.note(change)
        if change.invalidates { forgetBreakPairs() }
        scheduler.markFull()
    }

    /// Rooms or accessories changed: the next flush reloads the home (A2).
    private func scheduleReload() {
        scheduler.markReload()
    }

    /// What the scheduler gathered: a reload, every room, or the rooms some accessories touch.
    private func flush(_ work: RebuildScheduler<UUID>.Work) {
        switch work {
        case .reload: reload()
        case .full: rebuild()
        case .partial(let accessoryIDs): rebuild(accessories: accessoryIDs)
        }
    }

    /// Rebuilds the rooms these accessories are in, and every room a scene that acts on one of
    /// them is listed in, since it can turn active or not there (16).
    private func rebuild(accessories accessoryIDs: Set<UUID>) {
        guard let home else { return }
        let dirty = home.accessories.filter { accessoryIDs.contains($0.uniqueIdentifier) }
        guard !dirty.isEmpty else { return }
        let signposter = StoreSignposts.signposter
        let interval = signposter.beginInterval("Partial Rebuild")
        let shared = sharedData(in: home)
        let wholeHome = home.roomForEntireHome()
        var roomIDs = Set(dirty.map { ($0.room ?? wholeHome).uniqueIdentifier })
        let dirtyIDs = Set(dirty.map(\.uniqueIdentifier))
        let reached = shared.listedSets
            .filter { !$0.touched.isDisjoint(with: dirtyIDs) }
            .reduce(into: Set<UUID>()) { $0.formUnion($1.touched) }
        if !reached.isEmpty {
            for accessory in home.accessories where reached.contains(accessory.uniqueIdentifier) {
                roomIDs.insert((accessory.room ?? wholeHome).uniqueIdentifier)
            }
        }
        var rebuilt = 0
        for room in home.rooms + [wholeHome] where roomIDs.contains(room.uniqueIdentifier) {
            if room.uniqueIdentifier == wholeHome.uniqueIdentifier {
                updateUnassigned(wholeHome, in: home, shared: shared)
                rebuilt += 1
            } else if let index = rooms.firstIndex(where: { $0.id == room.uniqueIdentifier.uuidString }) {
                let next = snapshot(room, in: home, shared: shared)
                if rooms[index] != next { rooms[index] = next }
                rebuilt += 1
            }
        }
        signposter.endInterval("Partial Rebuild", interval, "\(rebuilt) rooms, \(dirty.count) accessories")
        didRebuild()
    }

    private func didRebuild() {
        if readBurst.rebuilt() { endReadBurst() }
    }

    private func beginReadBurst() {
        readBurst.begin()
        let signposter = StoreSignposts.signposter
        readBurstInterval = signposter.beginInterval("Reload Burst", id: signposter.makeSignpostID())
    }

    private func endReadBurst() {
        guard let interval = readBurstInterval else { return }
        readBurstInterval = nil
        StoreSignposts.signposter.endInterval("Reload Burst", interval,
                                              "\(self.readBurst.reads) reads, \(self.readBurst.rebuilds) rebuilds")
    }

    private func rebuildAreas() {
        guard let home else { return }
        let next = home.zones.map { zone in
            RoomArea(id: zone.uniqueIdentifier.uuidString, name: zone.name,
                     roomIDs: Set(zone.rooms.map(\.uniqueIdentifier.uuidString)))
        }
        if areas != next { areas = next }
    }

    private func updateUnassigned(_ room: HMRoom, in home: HMHome, shared: SharedData) {
        let next = room.accessories.isEmpty ? nil : snapshot(room, in: home, shared: shared)
        if unassigned != next { unassigned = next }
    }

    private func snapshot(_ hmRoom: HMRoom, in home: HMHome, shared: SharedData) -> RoomSnapshot {
        let accessories = hmRoom.accessories.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var sensors: [SensorReading] = []
        var lights: [Device] = []
        var air: [Device] = []
        var media: [Device] = []
        var thermostats: [RoomThermostat] = []
        var fixtures: [RoomFixture] = []
        var inventory: [DeviceInventory.Discovered] = []
        var cameras: [RoomCamera] = []
        var buttons: [RoomButton] = []
        var televisions: [RoomTelevision] = []
        for accessory in accessories {
            let category = accessory.category.categoryType
            let isCamera = Self.isCamera(accessory)
            let viewable = (accessory.cameraProfiles ?? []).compactMap { profile -> (id: String, controls: RoomCamera.Controls)? in
                guard let controls = RoomCamera.Controls(live: profile.streamControl != nil, snapshot: profile.snapshotControl != nil)
                else { return nil }
                return (profile.uniqueIdentifier.uuidString, controls)
            }
            if isCamera && viewable.isEmpty { inventory.append(.init(category: .cameras, name: accessory.name)) }
            for (index, profile) in viewable.enumerated() {
                let name = viewable.count == 1 ? accessory.name : String(localized: "\(accessory.name) Camera \(index + 1)")
                cameras.append(.init(id: profile.id, name: name, controls: profile.controls, reachable: accessory.isReachable))
            }
            var lightChannels: [Channel] = [], airChannels: [Channel] = [], mediaChannels: [Channel] = []
            var lightKind = Device.Kind.light, airKind = Device.Kind.fan
            let televisionServices = accessory.services.filter { $0.serviceType == HMServiceTypeTelevision }
            let speakerServices = accessory.services.filter { $0.serviceType == HMServiceTypeSpeaker }
            let isAnothersOwn = Self.isAnothersOwn(category: category, isCamera: isCamera, serviceTypes: Set(accessory.services.map(\.serviceType)))
            let hardware = Device.MediaHardware(manufacturer: accessory.manufacturer, model: accessory.model)
            let mediaKind = Self.mediaKind(category: category, hardware: hardware, isCamera: isCamera,
                                           hasTVService: !televisionServices.isEmpty, hasSpeakerService: !speakerServices.isEmpty)
            // For a condition (F3g, N5), and the TV's squircle (21e).
            if Self.isTelevision(accessory) {
                televisions += televisionServices.compactMap { television($0, of: accessory) }
            }
            if Self.isRobotVacuum(accessory) {
                fixtures.append(.init(id: accessory.uniqueIdentifier.uuidString, name: accessory.name,
                                      kind: .vacuum, reachable: accessory.isReachable))
            }
            let accessoryButtons = Self.buttons(of: accessory)
            buttons += accessoryButtons
            // A camera's or doorbell's button isn't a remote (27).
            if Remote.isRemote(hasSwitch: accessory.services.contains(where: Self.isProgrammableSwitch), isCamera: isCamera,
                               isDoorbell: Self.isDoorbell(accessory)) {
                var fixture = RoomFixture(id: accessory.uniqueIdentifier.uuidString, name: accessory.name,
                                          kind: .button, reachable: accessory.isReachable)
                fixture.battery = Self.batteryLevel(of: accessory)
                fixture.lowBattery = Self.reportsLowBattery(accessory)
                fixture.buttonCount = accessoryButtons.count
                fixtures.append(fixture)
            }
            for service in accessory.services {
                if service.serviceType == HMServiceTypeThermostat {
                    thermostats.append(Self.thermostat(service, reachable: accessory.isReachable))
                    if let temperature = Self.characteristic(HMCharacteristicTypeCurrentTemperature, in: service) {
                        sensors.append(sensorReading(temperature, kind: .temperature, in: service, of: accessory))
                    }
                    continue
                }
                sensors += service.characteristics.compactMap { characteristic in
                    let kind: SensorReading.Kind
                    switch characteristic.characteristicType {
                    case HMCharacteristicTypeOccupancyDetected: kind = .occupancy
                    case HMCharacteristicTypeMotionDetected: kind = .motion
                    default: return nil
                    }
                    var reading = sensorReading(characteristic, kind: kind, in: service, of: accessory)
                    reading.isCameras = kind == .motion && (isCamera || Self.isDoorbell(accessory))
                    return reading
                }
                if let fields = Self.fixture(for: service, reachable: accessory.isReachable) {
                    var fixture = fields.fixture
                    // When it opened, closed or locked, where the app saw it (35, 24), and the part's battery.
                    if let current = fields.current, Self.timedTypes.contains(current.characteristicType), let state = fixture.state {
                        fixture.since = stateSince(current.uniqueIdentifier, state: state)
                    }
                    if [.contact, .lock, .shade].contains(fixture.kind) { fixture.battery = Self.batteryLevel(of: accessory) }
                    if [.lock, .shade].contains(fixture.kind) { fixture.lowBattery = Self.reportsLowBattery(accessory) }
                    if fixture.kind == .lock,
                       let action = Self.characteristic(HMCharacteristicTypeLockMechanismLastKnownAction, in: service) {
                        fixture.lockAction = (action.value as? NSNumber)?.intValue
                    }
                    fixtures.append(fixture)
                } else if service.serviceType != HMServiceTypeTelevision || mediaKind == .television,
                          let entry = Self.inventoryEntry(for: service, accessory: accessory) {
                    inventory.append(entry)
                }
                guard service.isUserInteractive else { continue }
                if let reading = sensorReading(service, of: accessory) {
                    sensors.append(reading)
                    continue
                }
                guard var channel = channel(service) else { continue }
                channel.hardware = LightHardware(isOutlet: service.serviceType == HMServiceTypeOutlet, isBulb: service.serviceType == HMServiceTypeLightbulb,
                                                 isAnothersOwn: isAnothersOwn, manufacturer: accessory.manufacturer, model: accessory.model)
                switch service.serviceType {
                case HMServiceTypeLightbulb:
                    // A light with only On (no Brightness or color) is an on/off channel, as a
                    // switch is: Show As and Add Relay offer it (31). It's still a light by default.
                    channel.canBeFan = Self.level(service) == nil && channel.color == nil
                    lightChannels.append(channel)
                case HMServiceTypeSwitch, HMServiceTypeOutlet:
                    // Every switch or outlet channel is listed with the lights; one HomeKit marks as
                    // powering a fan, or someone marked "Show as Fan", moves to Air (A3). Only one
                    // HomeKit marks as a light counts as a room light by default; any other may
                    // power a TV or a humidifier (M3 in the first build's review).
                    channel.canBeFan = true
                    channel.fanByAssociation = service.associatedServiceType == HMServiceTypeFan
                    channel.lightByDefault = service.associatedServiceType == HMServiceTypeLightbulb
                    if lightChannels.isEmpty, service.serviceType == HMServiceTypeOutlet { lightKind = .outlet }
                    lightChannels.append(channel)
                case HMServiceTypeFan, HMServiceTypeVentilationFan:
                    channel.fan = Self.fanState(service)
                    airChannels.append(channel)
                case HMServiceTypeAirPurifier:
                    if airChannels.isEmpty { airKind = .purifier }
                    channel.purifier = Self.purifierState(service, of: accessory)
                    airChannels.append(channel)
                case HMServiceTypeHumidifierDehumidifier:
                    if airChannels.isEmpty { airKind = .humidifier }
                    channel.humidifier = Self.humidifierState(service)
                    airChannels.append(channel)
                case HMServiceTypeTelevision:
                    if mediaKind == .television || category == HMAccessoryCategoryTypeAudioReceiver {
                        mediaChannels.append(channel)
                    }
                case HMServiceTypeSpeaker:
                    if mediaKind == .speaker { mediaChannels.append(channel) }
                default:
                    break
                }
            }
            let id = accessory.uniqueIdentifier
            let since = accessory.isReachable ? nil : unreachableSince[id]
            func device(_ kind: Device.Kind, _ channels: [Channel], _ suffix: String, name: String) -> Device {
                Device(id: id.uuidString + suffix, name: name, kind: kind, reachable: accessory.isReachable,
                       unreachableSince: since, channels: channels)
            }
            // An accessory with a light and a fan is a row in each card, so the ids differ. Its one
            // light then goes by the light's own name (a humidifier's night light).
            if !lightChannels.isEmpty {
                let ownName = lightChannels.count == 1 && !(airChannels.isEmpty && mediaChannels.isEmpty)
                var row = device(lightKind, lightChannels, "", name: ownName ? lightChannels[0].name : accessory.name)
                // A humidifier's night light stays out of Room Lights until someone adds it (22):
                // it's switched from the humidifier's popover, and keeps its row in Lights.
                if airKind == .humidifier, !airChannels.isEmpty { row.roomLightByDefault = false }
                lights.append(row)
            }
            if !airChannels.isEmpty { air.append(device(airKind, airChannels, "-air", name: accessory.name)) }
            if let mediaKind {
                var row = device(mediaKind, mediaChannels, "-media", name: accessory.name)
                row.mediaHardware = hardware
                if mediaKind == .television && !speakerServices.isEmpty { row.tvSpeakerSymbols = ["hifispeaker"] }
                row.mediaPlaying = Self.mediaPlaying(in: accessory.services)
                media.append(row)
            }
        }
        let roomAccessories = Set(accessories.map(\.uniqueIdentifier))
        let roomAutomations = automations(of: hmRoom, in: home, room: roomAccessories, objects: accessories, shared: shared)
        return RoomSnapshot(id: hmRoom.uniqueIdentifier.uuidString, name: hmRoom.name, sensors: sensors,
                                scenes: shared.scenes(touching: roomAccessories),
                                lights: lights, air: air, media: media, thermostats: thermostats, fixtures: fixtures,
                                lightGroups: lightGroups(in: home, room: roomAccessories),
                                automations: roomAutomations.automations,
                                watchingAutomations: roomAutomations.watching,
                                homeScenes: shared.homeScenes, automationScenes: shared.automationScenes(touching: roomAccessories),
                                discoveredTypes: inventory, cameras: cameras, buttons: buttons, televisions: televisions,
                                accessoryIdentities: accessories.map {
                                    RoomAccessoryIdentity(id: $0.uniqueIdentifier, name: $0.name, reachable: $0.isReachable,
                                                          unreachableSince: $0.isReachable ? nil : unreachableSince[$0.uniqueIdentifier],
                                                          symbol: $0.isReachable ? nil : Self.symbol(of: $0))
                                })
    }

    func cameraRequest(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        cameraProfile(camera, in: roomID).flatMap { HomeKitCameraRequest(profile: $0, mode: camera.mode) }
    }

    /// One still for a closed camera (7d).
    func cameraStill(for camera: RoomCamera, in roomID: String) -> (any RoomCameraRequest)? {
        cameraProfile(camera, in: roomID).flatMap { HomeKitCameraStill(profile: $0) }
    }

    private func cameraProfile(_ camera: RoomCamera, in roomID: String) -> HMCameraProfile? {
        guard let home, homeAccess == .ready, manager.authorizationStatus.contains(.authorized) else { return nil }
        let wholeHome = home.roomForEntireHome()
        let room = wholeHome.uniqueIdentifier.uuidString == roomID
            ? wholeHome : home.rooms.first { $0.uniqueIdentifier.uuidString == roomID }
        guard let room else { return nil }
        for accessory in room.accessories where accessory.isReachable {
            if let profile = accessory.cameraProfiles?.first(where: { $0.uniqueIdentifier.uuidString == camera.id }) {
                return profile
            }
        }
        return nil
    }

    private static func isCamera(_ accessory: HMAccessory) -> Bool {
        let category = accessory.category.categoryType
        return category == HMAccessoryCategoryTypeIPCamera || category == HMAccessoryCategoryTypeVideoDoorbell
            || accessory.cameraProfiles?.isEmpty == false
            || accessory.services.contains {
                $0.serviceType == HMServiceTypeCameraRTPStreamManagement || $0.serviceType == HMServiceTypeCameraControl
            }
    }

    /// An accessory's own symbol by what it is, for the Not Responding list (P3g): the first of these it has.
    private static let symbols: [(service: String, symbol: String)] = [
        (HMServiceTypeLockMechanism, "lock.fill"), (HMServiceTypeGarageDoorOpener, "door.garage.closed"), (HMServiceTypeThermostat, "thermometer.medium"),
        (HMServiceTypeAirPurifier, "air.purifier.fill"), (HMServiceTypeHumidifierDehumidifier, "humidifier.fill"), (HMServiceTypeFan, "fan.fill"),
        (HMServiceTypeVentilationFan, "fan.fill"), (HMServiceTypeWindowCovering, "blinds.horizontal.closed"), (HMServiceTypeTelevision, "tv.fill"),
        (HMServiceTypeLightbulb, "lightbulb.fill"), (HMServiceTypeOutlet, Device.outletSymbol), (HMServiceTypeSwitch, Device.switchSymbol),
        (HMServiceTypeSpeaker, "hifispeaker.fill"), (HMServiceTypeStatelessProgrammableSwitch, "button.programmable"),
    ]

    private static func symbol(of accessory: HMAccessory) -> String {
        if isCamera(accessory) { return "video.fill" }
        let services = Set(accessory.services.map(\.serviceType))
        if let known = symbols.first(where: { services.contains($0.service) }) { return known.symbol }
        if isRobotVacuum(accessory) { return "robotic.vacuum.fill" }
        return accessory.category.categoryType == HMAccessoryCategoryTypeBridge ? "wifi.router.fill" : "sensor.fill"
    }

    private static func isDoorbell(_ accessory: HMAccessory) -> Bool {
        accessory.services.contains { $0.serviceType == HMServiceTypeDoorbell }
    }

    /// An accessory's buttons in their order on it (27).
    private static func buttons(of accessory: HMAccessory) -> [RoomButton] {
        let services = accessory.services.filter { $0.serviceType == HMServiceTypeStatelessProgrammableSwitch }
        let names = services.map(\.name)
        return Remote.ordered(services.compactMap { service in
            guard let input = characteristic(HMCharacteristicTypeInputEvent, in: service) else { return nil }
            return RoomButton(id: input.uniqueIdentifier.uuidString,
                              name: services.count == 1 ? accessory.name : service.name,
                              reachable: accessory.isReachable,
                              accessoryID: accessory.uniqueIdentifier.uuidString,
                              serviceID: service.uniqueIdentifier.uuidString,
                              labelIndex: characteristic(HMCharacteristicTypeLabelIndex, in: service).flatMap { number($0.value) }.map { Int($0) },
                              ownName: Remote.ownName(service.name, accessory: accessory.name, all: names),
                              presses: Remote.presses(validValues: input.metadata?.validValues?.map(\.intValue)))
        })
    }

    static func isProgrammableSwitch(_ service: HMService) -> Bool {
        switch service.serviceType {
        case HMServiceTypeStatelessProgrammableSwitch, HMServiceTypeStatefulProgrammableSwitch: true
        default: false
        }
    }

    private static func isRobotVacuum(_ accessory: HMAccessory) -> Bool {
        isServiceFreeVacuum(name: accessory.name, model: accessory.model, serviceCount: accessory.services.count)
    }

    static func isServiceFreeVacuum(name: String, model: String?, serviceCount: Int) -> Bool {
        // HomeKit reports the same category for vacuums, lights, and switches. Service-free
        // accessories need an explicit vacuum label. Matter confirms capabilities before control.
        guard serviceCount == 0 else { return false }
        return [model, name].compactMap { $0 }.contains {
            $0.range(of: #"\bvacuum\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    private static func fixture(for service: HMService, reachable: Bool)
        -> (fixture: RoomFixture, current: HMCharacteristic?, target: HMCharacteristic?)? {
        let kind: RoomFixture.Kind
        let current: HMCharacteristic?
        let target: HMCharacteristic?
        switch service.serviceType {
        case HMServiceTypeWindowCovering:
            kind = .shade
            current = characteristic(HMCharacteristicTypeCurrentPosition, in: service)
            target = characteristic(HMCharacteristicTypeTargetPosition, in: service)
        case HMServiceTypeGarageDoorOpener:
            kind = .garageDoor
            current = characteristic(HMCharacteristicTypeCurrentDoorState, in: service)
            target = characteristic(HMCharacteristicTypeTargetDoorState, in: service)
        case HMServiceTypeLockMechanism:
            kind = .lock
            current = characteristic(HMCharacteristicTypeCurrentLockMechanismState, in: service)
            target = characteristic(HMCharacteristicTypeTargetLockMechanismState, in: service)
        case HMServiceTypeSwitch, HMServiceTypeOutlet:
            guard service.isUserInteractive, service.associatedServiceType != HMServiceTypeLightbulb,
                  service.associatedServiceType != HMServiceTypeFan, let power = power(service) else { return nil }
            kind = .outlet
            current = power
            target = power
        case HMServiceTypeContactSensor:
            kind = .contact
            current = characteristic(HMCharacteristicTypeContactState, in: service)
            target = nil
        default:
            return nil
        }
        let obstruction = characteristic(HMCharacteristicTypeObstructionDetected, in: service)
        var fixture = RoomFixture(id: service.uniqueIdentifier.uuidString, name: service.name, kind: kind,
                                  reachable: reachable, state: (current?.value as? NSNumber)?.intValue,
                                  target: (target?.value as? NSNumber)?.intValue,
                                  writable: service.isUserInteractive
                                      && target?.properties.contains(HMCharacteristicPropertyWritable) == true,
                                  obstructed: (obstruction?.value as? NSNumber)?.boolValue == true)
        if kind == .shade {
            let motion = characteristic(HMCharacteristicTypePositionState, in: service)?.value as? NSNumber
            switch motion.flatMap({ HMCharacteristicValuePositionState(rawValue: $0.intValue) }) {
            case .opening: fixture.motion = .opening
            case .closing: fixture.motion = .closing
            default: fixture.motion = nil
            }
            fixture.canHold = service.isUserInteractive && holdPosition(in: service) != nil
            fixture.positionStep = target?.metadata?.stepValue?.doubleValue
        }
        return (fixture, current, target)
    }

    /// The shade's HoldPosition, only where it can be written (25).
    private static func holdPosition(in service: HMService) -> HMCharacteristic? {
        characteristic(HMCharacteristicTypeHoldPosition, in: service)
            .flatMap { $0.properties.contains(HMCharacteristicPropertyWritable) ? $0 : nil }
    }

    /// Whether the accessory itself says its battery is low (25).
    private static func reportsLowBattery(_ accessory: HMAccessory) -> Bool {
        accessory.services.contains {
            (characteristic(HMCharacteristicTypeStatusLowBattery, in: $0)?.value as? NSNumber)?.intValue
                == HMCharacteristicValueBatteryStatus.low.rawValue
        }
    }

    /// The accessory's battery level, 0–100, from its battery service (35); nil without one.
    private static func batteryLevel(of accessory: HMAccessory) -> Int? {
        let level = accessory.services.lazy.filter { $0.serviceType == HMServiceTypeBattery }
            .compactMap { characteristic(HMCharacteristicTypeBatteryLevel, in: $0)?.value as? NSNumber }.first
        return level.map { min(max($0.intValue, 0), 100) }
    }

    /// A change HomeKit reports while the app is open (35), from a known state to another, is
    /// timed now. The rebuild that follows reads the same state, so it keeps the time.
    private func noteState(_ id: UUID, state: Int) {
        guard let seen = stateSeen[id], seen.state != state else { return }
        stateSeen[id] = StateSeen(state: state, since: .now)
    }

    /// After this app's own write: it moved the door or lock just now, so a new state is timed (24).
    private func noteTimed(_ characteristic: HMCharacteristic?) {
        guard let characteristic, Self.timedTypes.contains(characteristic.characteristicType),
              let state = (characteristic.value as? NSNumber)?.intValue else { return }
        noteState(characteristic.uniqueIdentifier, state: state)
    }

    /// When the app saw this contact sensor, garage door or lock reach `state` (35, 24). A state
    /// the snapshot finds that no report announced (the first read, or a change while the app wasn't running) has no time.
    private func stateSince(_ id: UUID, state: Int) -> Date? {
        if let seen = stateSeen[id], seen.state == state { return seen.since }
        stateSeen[id] = StateSeen(state: state, since: nil)
        return nil
    }

    /// Whether a light on the accessory is only part of it (F42, A2). A fan's isn't: it lights the room.
    static func isAnothersOwn(category: String, isCamera: Bool, serviceTypes: Set<String>) -> Bool {
        isCamera || [HMAccessoryCategoryTypeAirHumidifier, HMAccessoryCategoryTypeAirDehumidifier, HMAccessoryCategoryTypeAirPurifier].contains(category)
            || !serviceTypes.isDisjoint(with: [HMServiceTypeHumidifierDehumidifier, HMServiceTypeAirPurifier])
    }

    static func mediaKind(category: String, hardware: Device.MediaHardware?, isCamera: Bool,
                          hasTVService: Bool, hasSpeakerService: Bool) -> Device.Kind? {
        // The accessory's identity outranks incidental services and profiles.
        if hardware == .homePod || hardware == .homePodMini
            || category == HMAccessoryCategoryTypeSpeaker || category == HMAccessoryCategoryTypeAudioReceiver {
            return .speaker
        }
        if hardware == .appleTV { return .television }
        guard !isCamera else { return nil }
        if hasTVService || category == HMAccessoryCategoryTypeTelevision { return .television }
        return hasSpeakerService ? .speaker : nil
    }

    private static func mediaPlaying(in services: [HMService]) -> Bool? {
        let states = services.flatMap(\.characteristics).compactMap { characteristic -> HMCharacteristicValueCurrentMediaState? in
            guard characteristic.characteristicType == HMCharacteristicTypeCurrentMediaState,
                  let value = characteristic.value as? NSNumber else { return nil }
            return HMCharacteristicValueCurrentMediaState(rawValue: value.intValue)
        }
        if states.contains(.playing) { return true }
        return states.contains { $0 != .unknown } ? false : nil
    }

    private static func inventoryEntry(for service: HMService, accessory: HMAccessory) -> DeviceInventory.Discovered? {
        let category: DeviceInventory.Category
        let type: DeviceInventory.DeviceType
        switch service.serviceType {
        case HMServiceTypeAirQualitySensor, HMServiceTypeCarbonDioxideSensor, HMServiceTypeCarbonMonoxideSensor,
             HMServiceTypeHumiditySensor, HMServiceTypeLeakSensor, HMServiceTypeLightSensor,
             HMServiceTypeMotionSensor, HMServiceTypeOccupancySensor, HMServiceTypeSmokeSensor, HMServiceTypeTemperatureSensor:
            category = .sensors
            type = inventorySensorType(service.serviceType)
        case HMServiceTypeSwitch, HMServiceTypeOutlet:
            guard service.associatedServiceType != HMServiceTypeLightbulb,
                  service.associatedServiceType != HMServiceTypeFan else { return nil }
            category = .switches
            type = .service(service.serviceType)
        case HMServiceTypeThermostat, HMServiceTypeHeaterCooler:
            category = .air
            type = .service(service.serviceType)
        case HMServiceTypeFan, HMServiceTypeVentilationFan, HMServiceTypeAirPurifier, HMServiceTypeHumidifierDehumidifier:
            guard power(service) == nil || !service.isUserInteractive else { return nil }
            category = .air
            switch service.serviceType {
            case HMServiceTypeAirPurifier: type = .accessory(.purifier)
            case HMServiceTypeHumidifierDehumidifier: type = .accessory(.humidifier)
            default: type = .accessory(.fan)
            }
        case HMServiceTypeTelevision:
            guard power(service) == nil || !service.isUserInteractive else { return nil }
            category = .media
            type = .accessory(.television)
        default:
            return nil
        }
        let name = category == .media || category == .switches && power(service) == nil
            ? accessory.name : service.name
        return .init(category: category, name: name, channelID: service.uniqueIdentifier.uuidString, type: type)
    }

    private static func byName(_ a: RoomScene, _ b: RoomScene) -> Bool {
        a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    static func inventorySensorType(_ serviceType: String) -> DeviceInventory.DeviceType {
        switch serviceType {
        case HMServiceTypeMotionSensor: return .sensor(.motion)
        case HMServiceTypeOccupancySensor: return .sensor(.occupancy)
        default:
            return sensorCharacteristics.first { $0.service == serviceType }
                .map { .sensor($0.kind) } ?? .service(serviceType)
        }
    }

    private static let sensorCharacteristics: [(service: String, characteristic: String, kind: SensorReading.Kind)] = [
            (HMServiceTypeTemperatureSensor, HMCharacteristicTypeCurrentTemperature, .temperature),
            (HMServiceTypeHumiditySensor, HMCharacteristicTypeCurrentRelativeHumidity, .humidity),
            (HMServiceTypeAirQualitySensor, HMCharacteristicTypeAirQuality, .airQuality),
            (HMServiceTypeLightSensor, HMCharacteristicTypeCurrentLightLevel, .lightLevel),
    ]

    private func sensorReading(_ service: HMService, of accessory: HMAccessory) -> SensorReading? {
        guard let (_, type, kind) = Self.sensorCharacteristics.first(where: { $0.service == service.serviceType }),
              let characteristic = service.characteristics.first(where: { $0.characteristicType == type }) else { return nil }
        return sensorReading(characteristic, kind: kind, in: service, of: accessory)
    }

    private func sensorReading(_ characteristic: HMCharacteristic, kind: SensorReading.Kind,
                               in service: HMService, of accessory: HMAccessory) -> SensorReading {
        let pm25 = kind == .airQuality
            ? service.characteristics.first { $0.characteristicType == HMCharacteristicTypePM2_5Density }.flatMap { Self.number($0.value) }
            : nil
        return SensorReading(id: characteristic.uniqueIdentifier.uuidString, kind: kind,
                             value: Self.number(characteristic.value), sensorName: service.name,
                             updated: updated[characteristic.uniqueIdentifier], pm25: pm25,
                             accessoryReachable: accessory.isReachable,
                             accessoryID: accessory.uniqueIdentifier.uuidString)
    }

    /// A service that turns on and off, as a channel; nil when it has no on/off (a stateless
    /// switch), so it's left off the room (B8).
    private func channel(_ service: HMService) -> Channel? {
        guard let power = Self.power(service) else { return nil }
        let levelField = Self.level(service)
        let level = levelField.flatMap(Self.percent)
        let step = levelField?.metadata.flatMap {
            PurifierSpeed.percentStep(step: $0.stepValue?.doubleValue, minimum: $0.minimumValue?.doubleValue,
                                      maximum: $0.maximumValue?.doubleValue)
        }
        return Channel(id: service.uniqueIdentifier.uuidString, name: service.name,
                       isOn: (Self.number(power.value) ?? 0) != 0, level: level, color: color(service), levelStep: step)
    }

    /// A purifier's mode and activity from its own service; its lock from there too; its filter
    /// and air quality from the accessory's Filter Maintenance and Air Quality Sensor services
    /// (17). Each is nil when the purifier doesn't have it.
    static func purifierState(_ service: HMService, of accessory: HMAccessory) -> PurifierState {
        func value(_ type: String, in services: [HMService]) -> Double? {
            services.lazy.compactMap { characteristic(type, in: $0) }.first.flatMap { number($0.value) }
        }
        func has(_ type: String, in services: [HMService]) -> Bool {
            services.contains { characteristic(type, in: $0) != nil }
        }
        let own = [service]
        let filters = accessory.services.filter { $0.serviceType == HMServiceTypeFilterMaintenance }
        let sensors = accessory.services.filter { $0.serviceType == HMServiceTypeAirQualitySensor }
        var state = PurifierState()
        if has(HMCharacteristicTypeTargetAirPurifierState, in: own) {
            state.mode = PurifierMode(rawValue: Int(value(HMCharacteristicTypeTargetAirPurifierState, in: own) ?? 0)) ?? .manual
        }
        state.activity = value(HMCharacteristicTypeCurrentAirPurifierState, in: own).flatMap { PurifierState.Activity(rawValue: Int($0)) }
        if has(HMCharacteristicTypeLockPhysicalControls, in: own) {
            state.childLock = (value(HMCharacteristicTypeLockPhysicalControls, in: own) ?? 0) != 0
        }
        if has(HMCharacteristicTypeFilterLifeLevel, in: filters + own) {
            state.filterLife = value(HMCharacteristicTypeFilterLifeLevel, in: filters + own).map { Int($0.rounded()) } ?? 0
        }
        if has(HMCharacteristicTypeFilterChangeIndication, in: filters + own) {
            state.filterChange = (value(HMCharacteristicTypeFilterChangeIndication, in: filters + own) ?? 0) != 0
        }
        let filterServices: [HMService] = filters + own
        state.canResetFilter = filterServices.contains { service in
            characteristic(HMCharacteristicTypeFilterResetChangeIndication, in: service)
                .map { $0.properties.contains(HMCharacteristicPropertyWritable) } ?? false
        }
        if has(HMCharacteristicTypeAirQuality, in: sensors) {
            state.airQuality = value(HMCharacteristicTypeAirQuality, in: sensors).map { Int($0) } ?? 0
        }
        state.pm25 = value(HMCharacteristicTypePM2_5Density, in: sensors)
        return state
    }

    /// A fan's Auto / Manual, oscillation, direction and lock from its own service (18). Each is
    /// nil when the fan doesn't have it, so its control isn't shown.
    static func fanState(_ service: HMService) -> FanState {
        func value(_ type: String) -> Double?? {
            characteristic(type, in: service).map { number($0.value) }
        }
        var state = FanState()
        if let mode = value(HMCharacteristicTypeTargetFanState) {
            state.mode = PurifierMode(rawValue: Int(mode ?? 0)) ?? .manual
        }
        if let swing = value(HMCharacteristicTypeSwingMode) { state.swing = (swing ?? 0) != 0 }
        if let direction = value(HMCharacteristicTypeRotationDirection) {
            // Which way is Air Up is `FanDirection`'s (18b); no value reads as Air Down.
            state.reversed = direction.map { FanDirection.airUp(rawValue: Int($0)) } ?? false
        }
        if let lock = value(HMCharacteristicTypeLockPhysicalControls) { state.childLock = (lock ?? 0) != 0 }
        return state
    }

    /// A humidifier's target (with its metadata's range and step), humidity, activity, lock and
    /// mute from its own service (22). Each is nil when it doesn't have it.
    static func humidifierState(_ service: HMService) -> HumidifierState {
        func value(_ type: String) -> Double?? {
            characteristic(type, in: service).map { number($0.value) }
        }
        var state = HumidifierState()
        if let threshold = characteristic(HMCharacteristicTypeHumidifierThreshold, in: service) {
            let (range, step) = humidifierTargetLimits(threshold)
            state.targetRange = range
            state.targetStep = step
            state.target = number(threshold.value).map { min(max(Int($0.rounded()), range.lowerBound), range.upperBound) }
        }
        if let current = characteristic(HMCharacteristicTypeCurrentRelativeHumidity, in: service) {
            state.current = number(current.value).map { Int($0.rounded()) }
            state.currentID = current.uniqueIdentifier.uuidString
        }
        if let activity = value(HMCharacteristicTypeCurrentHumidifierDehumidifierState) {
            state.activity = activity.flatMap { HumidifierState.Activity(rawValue: Int($0)) }
        }
        if let lock = value(HMCharacteristicTypeLockPhysicalControls) { state.childLock = (lock ?? 0) != 0 }
        if let mute = value(HMCharacteristicTypeMute) { state.mute = (mute ?? 0) != 0 }
        return state
    }

    /// A humidifier's target range and step from the threshold's metadata (22): 0–100 in 1s
    /// without it, as some accessories have none.
    static func humidifierTargetLimits(_ characteristic: HMCharacteristic) -> (ClosedRange<Int>, Int) {
        let metadata = characteristic.metadata
        let low = metadata?.minimumValue.map { Int($0.doubleValue.rounded(.up)) } ?? 0
        let high = metadata?.maximumValue.map { Int($0.doubleValue.rounded(.down)) } ?? 100
        let step = metadata?.stepValue.map { max(1, Int($0.doubleValue.rounded())) } ?? 1
        let lower = min(max(low, 0), 100), upper = max(min(high, 100), lower)
        return (lower...upper, step)
    }

    static func isHumidifierService(_ service: HMService) -> Bool {
        service.serviceType == HMServiceTypeHumidifierDehumidifier
    }

    /// `lightColor`, with the white-or-color from what changed last (16a) for a light that does both.
    private func color(_ service: HMService) -> LightColor? {
        guard var color = Self.lightColor(service) else { return nil }
        guard color.supportsColor, color.supportsWhite else { return color }
        let before = lightModes.seen, inferred = color.mode
        color.mode = lightModes.mode(for: service.uniqueIdentifier.uuidString, inferred: color.mode,
                                     hue: color.hue, saturation: color.saturation, kelvin: color.kelvin)
        if lightModes.seen != before {
            Self.saveLightModes(lightModes.seen)
            Log.debug("light mode: \(color.mode) (values alone: \(inferred)), hue \(Int(color.hue)) saturation \(Int(color.saturation)) kelvin \(color.kelvin.map(String.init) ?? "none")")
        }
        return color
    }

    private static let lightModesKey = "lightModes"

    private static func loadLightModes() -> [String: LightModeTracker.Seen] {
        guard let data = UserDefaults.standard.data(forKey: lightModesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: LightModeTracker.Seen].self, from: data)) ?? [:]
    }

    private static func saveLightModes(_ seen: [String: LightModeTracker.Seen]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(seen), forKey: lightModesKey)
    }

    /// A light's color (14): Hue + Saturation for color, Color Temperature (its metadata's mireds)
    /// for whites, and Adaptive Lighting from its transition characteristics; nil when it has
    /// neither color nor white.
    static func lightColor(_ service: HMService) -> LightColor? {
        guard service.serviceType == HMServiceTypeLightbulb else { return nil }
        let hue = characteristic(HMCharacteristicTypeHue, in: service)
        let saturation = characteristic(HMCharacteristicTypeSaturation, in: service)
        let temperature = characteristic(HMCharacteristicTypeColorTemperature, in: service)
        let supportsColor = hue.map(isWritable) == true && saturation.map(isWritable) == true
        let range = temperature.flatMap { field -> ClosedRange<Int>? in
            guard isWritable(field) else { return nil }
            return LightColor.whiteRange(minimumMireds: field.metadata?.minimumValue?.doubleValue,
                                         maximumMireds: field.metadata?.maximumValue?.doubleValue)
        }
        guard supportsColor || range != nil else { return nil }
        let hueValue = number(hue?.value) ?? 0, saturationValue = number(saturation?.value) ?? 0
        let kelvin = number(temperature?.value).flatMap(LightColor.kelvin(mireds:))
        let adaptive = AdaptiveLighting.characteristics(in: service)
        let adaptiveOn = (adaptive.activeCount.flatMap { number($0.value) } ?? 0) > 0
        let mode = LightColor.inferMode(supportsColor: supportsColor, supportsWhite: range != nil, hue: hueValue,
                                        saturation: saturationValue, kelvin: kelvin, adaptiveOn: adaptiveOn)
        return LightColor(supportsColor: supportsColor, whiteRange: range, supportsAdaptive: adaptive.isSupported,
                          hue: hueValue, saturation: saturationValue, kelvin: kelvin, mode: mode)
    }

    private static func isWritable(_ characteristic: HMCharacteristic) -> Bool {
        characteristic.properties.contains(HMCharacteristicPropertyWritable)
    }

    static func power(_ service: HMService) -> HMCharacteristic? {
        service.characteristics.first { $0.characteristicType == HMCharacteristicTypePowerState }
            ?? service.characteristics.first { $0.characteristicType == HMCharacteristicTypeActive }
    }

    static func level(_ service: HMService) -> HMCharacteristic? {
        service.characteristics.first { $0.characteristicType == HMCharacteristicTypeBrightness }
            ?? service.characteristics.first { $0.characteristicType == HMCharacteristicTypeRotationSpeed }
    }

    /// A level characteristic's value as 0–100 of its own range (most already are).
    private static func percent(_ characteristic: HMCharacteristic) -> Int? {
        number(characteristic.value).map { percent($0, of: characteristic) }
    }

    /// A value of the characteristic (current, or one an automation writes) as 0–100 of its range.
    static func percent(_ value: Double, of characteristic: HMCharacteristic) -> Int {
        let low = characteristic.metadata?.minimumValue?.doubleValue ?? 0
        let high = characteristic.metadata?.maximumValue?.doubleValue ?? 100
        guard high > low else { return Int(value.rounded()) }
        return Int(((value - low) / (high - low) * 100).rounded())
    }

    static func number(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue
        default: nil
        }
    }

    /// What every room's snapshot shares, worked out once per rebuild (A4): the sets this app
    /// owns, and each of the home's action sets with the accessories it acts on and how it's
    /// listed, with its active state and last run.
    private struct SharedData {
        struct ActionSet {
            var id: String
            /// The accessories its writes act on.
            var touched: Set<UUID>
            /// As a scene; nil for an automation's own actions (trigger-owned, or the app's own).
            var scene: RoomScene?
            /// As one of the app's own "<automation> Actions" scenes (15g), for From Automations.
            var automationScene: RoomScene?
        }

        var owned: Set<String>
        /// The scenes two automations share, and which two (F3o).
        var shared: [String: [String]] = [:]
        /// The home's action sets, in HomeKit's order.
        var sets: [ActionSet]
        var homeScenes: [RoomScene]
        /// What `automationCache` entries are read with.
        var cacheContext: String

        /// The sets a room lists, as a scene or under From Automations.
        var listedSets: [ActionSet] {
            sets.filter { $0.scene != nil || $0.automationScene != nil }
        }

        /// The scenes with an action on one of this room's accessories (B3).
        func scenes(touching accessories: Set<UUID>) -> [RoomScene] {
            sets.compactMap { set in set.touched.isDisjoint(with: accessories) ? nil : set.scene }
                .sorted(by: HomeKitStore.byName)
        }

        /// The app's own "<automation> Actions" scenes (15g) with an action on one of this room's
        /// accessories, for the scene selector's From Automations (16).
        func automationScenes(touching accessories: Set<UUID>) -> [RoomScene] {
            sets.compactMap { set in set.touched.isDisjoint(with: accessories) ? nil : set.automationScene }
                .sorted(by: HomeKitStore.byName)
        }
    }

    private func sharedData(in home: HMHome) -> SharedData {
        let owned = ownedActionSetIDs(in: home)
        // By the set each automation runs, never by its name.
        var triggers: [String: [HMTrigger]] = [:]
        for trigger in breakPairs(in: home).once(home.triggers, { $0.uniqueIdentifier.uuidString }) {
            for set in trigger.actionSets { triggers[set.uniqueIdentifier.uuidString, default: []].append(trigger) }
        }
        let sets = home.actionSets.map { set -> SharedData.ActionSet in
            let id = set.uniqueIdentifier.uuidString
            let writes = set.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
            let touched = Set(writes.compactMap { $0.characteristic.service?.accessory?.uniqueIdentifier })
            let isScene = set.actionSetType != HMActionSetTypeTriggerOwned && !owned.contains(id)
            let isOwned = owned.contains(id)
            guard isScene || isOwned else { return .init(id: id, touched: touched) }
            let isActive = Self.isActive(writes), lastRun = lastRun(set)
            // Run by several, it's none of theirs in particular.
            let trigger = triggers[id].flatMap { $0.count == 1 ? $0[0] : nil }
            return .init(id: id, touched: touched,
                         scene: isScene ? scene(set, isActive: isActive, lastRun: lastRun) : nil,
                         automationScene: isOwned ? RoomScene(id: id, name: set.name, kind: .other,
                                                              isActive: isActive, lastRun: lastRun,
                                                              source: .init(triggerID: trigger?.uniqueIdentifier.uuidString,
                                                                            group: trigger.map { Self.group(of: $0).0 })) : nil)
        }
        // Which automations are on is part of the key too, so a trigger HomeKit turned off
        // without a callback (one that runs once) still shows as off.
        let enabled = home.triggers.map { "\($0.uniqueIdentifier.uuidString)\($0.isEnabled ? 1 : 0)" }.joined()
        let sharing = sharedActionSets(in: home)
        return SharedData(owned: owned, shared: sharing, sets: sets, homeScenes: sets.compactMap(\.scene).sorted(by: Self.byName),
                          cacheContext: RoomAutomationCache<RoomAutomations>.currentContext + "|" + enabled + "|" + sharing.keys.sorted().joined())
    }

    /// When a scene last ran: HomeKit's time, or the time this app ran it if that's later, since
    /// HomeKit may not have updated `lastExecutionDate` when the snapshot is rebuilt (16).
    private func lastRun(_ set: HMActionSet) -> Date? {
        let local = ranAt[set.uniqueIdentifier.uuidString]
        guard let recorded = set.lastExecutionDate else { return local }
        return max(recorded, local ?? recorded)
    }

    /// Every write in the set matches the characteristic's current value (16, A6), on a
    /// responding accessory. Actions that aren't writes (a shortcut) can't be checked and are
    /// left out; a set with no writes is never active.
    private static func isActive(_ writes: [HMCharacteristicWriteAction<NSCopying>]) -> Bool {
        SceneMatch.isActive(writes.map(matches))
    }

    private static func matches(_ write: HMCharacteristicWriteAction<NSCopying>) -> Bool {
        let characteristic = write.characteristic
        guard characteristic.service?.accessory?.isReachable == true else { return false }
        let value: SceneMatch.Value = switch characteristic.characteristicType {
        case HMCharacteristicTypeBrightness: .brightness
        case HMCharacteristicTypeHue: .hue
        case HMCharacteristicTypeSaturation: .saturation
        case HMCharacteristicTypeColorTemperature: .colorTemperature
        default: .other
        }
        if let target = number(write.targetValue) {
            return SceneMatch.matches(target: target, current: number(characteristic.value), value: value)
        }
        guard let target = write.targetValue as? NSObject, let current = characteristic.value as? NSObject else { return false }
        return target.isEqual(current)
    }

    #if targetEnvironment(macCatalyst)
    /// The key of the scene a room shows, for the usage log (P3d, H7): the scenes its selector
    /// lists, by the same rules. What they set is read from the accessories first, since HomeKit
    /// doesn't always report a light's color or a thermostat's target by itself; `UsageSceneReads`
    /// says which. Nil when it can't be told.
    func shownSceneKey(in roomID: String, cameOn: Date) async -> String? {
        func listed() -> [(id: String, scene: RoomScene)] {
            guard let home, let room = fixtureRoom(roomID, in: home) else { return [] }
            let accessories = Set(room.accessories.map(\.uniqueIdentifier))
            return sharedData(in: home).listedSets.filter { !$0.touched.isDisjoint(with: accessories) }
                .compactMap { set in (set.scene ?? set.automationScene).map { (set.id, $0) } }
        }
        guard let room = home.flatMap({ fixtureRoom(roomID, in: $0) }) else { return nil }
        let own = Set(room.accessories.map(\.uniqueIdentifier))
        let scenes = sceneActions(listed().map(\.id))
        let reads = await Self.read(scenes, own: own)
        // As the scenes are now: one that was changed meanwhile sets something that wasn't read.
        let now = listed()
        guard !now.isEmpty || scenes.isEmpty, !Task.isCancelled else { return nil }
        return UsageSceneCheck.key(zip(now, sceneActions(now.map(\.id))).map { ($0.scene, reads.isActive($1.map { Self.sceneWrite($0, own: own) })) }, cameOn: cameOn)
    }

    /// Whether everything a scene sets matches, read from its accessories (F23a, B2). Asked once more
    /// a moment later when it can't be told, since a device can miss one read (F3e).
    private func sceneMatches(_ id: UUID) async -> Bool? {
        let answer = await UsageRunWatch.askingTwice { await sceneMatchesNow(id) }
        if answer == nil {
            Log.debug(hasActionSet(id) ? "usage: a scene that may have run wasn't saved: a value couldn't be read, twice"
                : "usage: a scene that may have run wasn't saved: it's gone from the home")
        }
        return answer
    }

    private func hasActionSet(_ id: UUID) -> Bool { home?.actionSets.contains { $0.uniqueIdentifier == id } == true }

    private func sceneMatchesNow(_ id: UUID) async -> Bool? {
        let scenes = sceneActions([id.uuidString])
        let own = Set(scenes.joined().compactMap { $0.characteristic.service?.accessory?.uniqueIdentifier })
        let reads = await Self.read(scenes, own: own)
        guard hasActionSet(id) else { return nil }
        return sceneActions([id.uuidString]).first.flatMap { reads.isActive($0.map { Self.sceneWrite($0, own: own) }) }
    }

    private func sceneActions(_ ids: [String]) -> [[HMCharacteristicWriteAction<NSCopying>]] {
        let sets = Dictionary((home?.actionSets ?? []).map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.map { sets[$0]?.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> } ?? [] }
    }

    private static func sceneWrite(_ action: HMCharacteristicWriteAction<NSCopying>, own: Set<UUID>) -> UsageSceneReads.Write {
        let field = action.characteristic, service = field.service, accessory = service?.accessory
        let isLock = service?.serviceType == HMServiceTypeLockMechanism
        let isOwn = accessory.map { own.contains($0.uniqueIdentifier) } ?? false
        return .init(field: field.uniqueIdentifier, place: isLock ? .lock : isOwn ? .room : .elsewhere,
                     isReadable: accessory?.isReachable == true && field.properties.contains(HMCharacteristicPropertyReadable),
                     matches: matches(action))
    }

    /// Reads what `UsageSceneReads` asks for, a few at a time.
    private static func read(_ scenes: [[HMCharacteristicWriteAction<NSCopying>]], own: Set<UUID>) async -> UsageSceneReads {
        let fields = Dictionary(scenes.joined().map { ($0.characteristic.uniqueIdentifier, $0.characteristic) }, uniquingKeysWith: { first, _ in first })
        var reads = UsageSceneReads()
        while true {
            let next = reads.next(scenes.map { $0.map { sceneWrite($0, own: own) } })
            guard !next.isEmpty, !Task.isCancelled else { break }
            await withTaskGroup(of: (UUID, Bool).self) { group in
                for id in next {
                    guard let field = fields[id] else { reads.note(id, answered: false); continue }
                    group.addTask { (id, await read(field, timeout: writeTimeout)) }
                }
                for await (id, answered) in group { reads.note(id, answered: answered) }
            }
        }
        return reads
    }

    /// One read, given up on after `timeout`, as `write` is.
    nonisolated private static func read(_ characteristic: HMCharacteristic, timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once()
            characteristic.readValue { error in
                if once.claim() { continuation.resume(returning: error == nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(timeout.components.seconds)) {
                if once.claim() { continuation.resume(returning: false) }
            }
        }
    }
    #endif

    /// An action set as a scene. An automation's own actions aren't a scene anyone named:
    /// trigger-owned sets, and the sets this app made for its automations (`owned`, m1), so
    /// `sharedData` makes no scene of them. HomeKit has no robot vacuum category, so a vacuum
    /// scene is marked by hand ("Use Vacuum Symbol", C3), never from here.
    private func scene(_ set: HMActionSet, isActive: Bool, lastRun: Date?) -> RoomScene {
        let kind: RoomScene.Kind = switch set.actionSetType {
        case HMActionSetTypeWakeUp: .wakeUp
        case HMActionSetTypeSleep: .sleep
        case HMActionSetTypeHomeDeparture: .leave
        case HMActionSetTypeHomeArrival: .arrive
        default: .other
        }
        return RoomScene(id: set.uniqueIdentifier.uuidString, name: set.name, kind: kind, isActive: isActive, lastRun: lastRun)
    }

    /// Service groups whose members are all in this room (A4); the arrangement makes each one row.
    private func lightGroups(in home: HMHome, room accessories: Set<UUID>) -> [LightGroup] {
        home.serviceGroups.compactMap { group in
            let inRoom = group.services.allSatisfy { service in
                service.accessory.map { accessories.contains($0.uniqueIdentifier) } ?? false
            }
            guard inRoom, group.services.count >= 2 else { return nil }
            return LightGroup(id: group.uniqueIdentifier.uuidString, name: group.name,
                              channelIDs: group.services.map(\.uniqueIdentifier.uuidString))
        }
    }

    // MARK: Automations (A11, A12)

    /// A room's automations, and those watching its devices, as the snapshot shows them.
    nonisolated struct RoomAutomations: Sendable {
        var automations: [RoomAutomation]
        var watching: [RoomAutomation]
    }

    /// The room's automations from `automationCache`, read from HomeKit only when the room has
    /// none there for its accessories (32, A3). Nothing in them reads a value (see the item's
    /// A3 notes), so a value update keeps them.
    private func automations(of hmRoom: HMRoom, in home: HMHome, room accessories: Set<UUID>, objects: [HMAccessory],
                             shared: SharedData) -> RoomAutomations {
        let roomID = hmRoom.uniqueIdentifier.uuidString
        if let cached = automationCache.entry(room: roomID, accessories: accessories, context: shared.cacheContext) {
            return cached
        }
        let read = RoomAutomations(automations: automations(in: home, room: accessories, objects: objects, owned: shared.owned, sharing: shared.shared),
                                   watching: watchingAutomations(in: home, room: accessories))
        automationCache.store(read, room: roomID, accessories: accessories, context: shared.cacheContext)
        return read
    }

    /// The home's automations with an action on one of this room's accessories, read only: only
    /// `setEnabled` ever changes one. Each notes whether it also acts outside the room (C4).
    private func automations(in home: HMHome, room accessories: Set<UUID>, objects: [HMAccessory],
                             owned: Set<String>, sharing: [String: [String]]) -> [RoomAutomation] {
        let changeable = owned.union(sharing.keys)
        let room = Set(accessories.map(\.uuidString))
        let purifiers = Self.purifierIDs(in: objects)
        let airQuality = Self.airQualityIDs(in: objects)
        let purifierModes = Self.purifierModeIDs(in: objects), pairs = breakPairs(in: home)
        return pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }.compactMap { trigger -> RoomAutomation? in
            var actions: [AutomationAction] = []
            // Every action's accessory, nil where there's none to place (a shortcut).
            var targets: [String?] = []
            for set in trigger.actionSets {
                for action in set.actions {
                    guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
                        targets.append(nil)
                        continue
                    }
                    let characteristic = write.characteristic
                    targets.append(characteristic.service?.accessory?.uniqueIdentifier.uuidString)
                    guard let service = characteristic.service, let accessory = service.accessory,
                          accessories.contains(accessory.uniqueIdentifier) else { continue }
                    let channelID = service.uniqueIdentifier.uuidString
                    let index = actions.firstIndex { $0.channelID == channelID } ?? {
                        actions.append(AutomationAction(channelID: channelID, targetName: service.name))
                        return actions.count - 1
                    }()
                    let value = Self.number(write.targetValue)
                    switch characteristic.characteristicType {
                    case HMCharacteristicTypePowerState, HMCharacteristicTypeActive:
                        actions[index].on = (value ?? 0) != 0
                    case HMCharacteristicTypeBrightness, HMCharacteristicTypeRotationSpeed:
                        actions[index].level = value.map { Self.percent($0, of: characteristic) }
                    default:
                        let detail = "\(characteristic.localizedDescription) \(write.targetValue)"
                        actions[index].detail = [actions[index].detail, detail].compactMap(\.self).joined(separator: ", ")
                    }
                }
            }
            guard !actions.isEmpty else { return nil }
            // A purifier's speed without a power is on at that speed (17b).
            for index in actions.indices where actions[index].on == nil && purifiers.contains(actions[index].channelID)
                && (actions[index].level ?? 0) > 0 {
                actions[index].on = true
            }
            let (group, when) = Self.group(of: trigger)
            let id = trigger.uniqueIdentifier.uuidString
            let draft = AutomationMapping.draft(from: Self.plan(of: trigger, room: objects, ownedSets: changeable), triggerID: id,
                                                airQuality: airQuality, purifiers: purifiers, purifierModes: purifierModes)
            return RoomAutomation(id: id, name: trigger.name, isEnabled: isOn(trigger, pairs, in: home),
                                  group: group, whenText: when, actions: actions,
                                  alsoElsewhere: !AutomationLogic.isRoomOnly(targets: targets, room: room),
                                  draft: pairs.groups[id]?.whole(draft) ?? draft, form: pairs.form(of: id),
                                  sharedWith: trigger.actionSets.count == 1 ? sharing[trigger.actionSets[0].uniqueIdentifier.uuidString]?.first { $0 != id } : nil,
                                  usedChannelIDs: Self.watchedServiceIDs(of: trigger, in: accessories),
                                  buttonStart: buttonStart(of: trigger, in: accessories))
        }
    }

    /// The home's automations with no action on this room's accessories whose start or
    /// conditions use one of them (a relay turning on starts something elsewhere), for a device's
    /// Automations page (31). Read only, like the rest.
    private func watchingAutomations(in home: HMHome, room accessories: Set<UUID>) -> [RoomAutomation] {
        let pairs = breakPairs(in: home)
        return pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }.compactMap { trigger -> RoomAutomation? in
            let used = Self.watchedServiceIDs(of: trigger, in: accessories)
            guard !used.isEmpty else { return nil }
            let actsHere = trigger.actionSets.contains { set in
                set.actions.contains { action in
                    guard let write = action as? HMCharacteristicWriteAction<NSCopying>,
                          let accessory = write.characteristic.service?.accessory else { return false }
                    return accessories.contains(accessory.uniqueIdentifier)
                }
            }
            guard !actsHere else { return nil }
            let (group, when) = Self.group(of: trigger)
            return RoomAutomation(id: trigger.uniqueIdentifier.uuidString, name: trigger.name, isEnabled: isOn(trigger, pairs, in: home),
                                  group: group, whenText: when, actions: [], alsoElsewhere: true, draft: nil,
                                  usedChannelIDs: used, buttonStart: buttonStart(of: trigger, in: accessories))
        }
    }

    /// One that a break divides is on while any part of it is, so Stop always reaches all of it (F3i, Z7).
    func isOn(_ trigger: HMTrigger, _ pairs: BreakPairs, in home: HMHome) -> Bool {
        guard let group = pairs.groups[trigger.uniqueIdentifier.uuidString] else { return trigger.isEnabled }
        return home.triggers.contains { group.ids.contains($0.uniqueIdentifier.uuidString) && $0.isEnabled }
    }

    /// Which section of the Automations sheet an automation goes in, and what starts it briefly.
    private static func group(of trigger: HMTrigger) -> (RoomAutomation.Group, String?) {
        if let timer = trigger as? HMTimerTrigger {
            return (.time, timer.fireDate.formatted(date: .omitted, time: .shortened))
        }
        guard let trigger = trigger as? HMEventTrigger else { return (.other, nil) }
        let wait = (trigger.events + trigger.endEvents).compactMap { ($0 as? HMDurationEvent)?.duration }.first
        for event in trigger.events {
            if let sun = event as? HMSignificantTimeEvent {
                return (.time, sun.significantEvent == .sunset ? String(localized: "Sunset") : String(localized: "Sunrise"))
            }
            if let calendar = event as? HMCalendarEvent {
                let time = Calendar.current.date(from: calendar.fireDateComponents)
                return (.time, time?.formatted(date: .omitted, time: .shortened))
            }
            if let change = event as? HMCharacteristicEvent<NSCopying> {
                let characteristic = change.characteristic
                switch characteristic.characteristicType {
                case HMCharacteristicTypeOccupancyDetected, HMCharacteristicTypeMotionDetected:
                    if number(change.triggerValue) == 0 {
                        let after = wait.map { Duration.seconds($0).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) }
                        return (.empty, after)
                    }
                    return (.someoneHere, characteristic.service?.name)
                case HMCharacteristicTypeInputEvent:
                    return (.buttons, characteristic.service?.accessory?.name)
                default:
                    break
                }
            }
        }
        return (.other, nil)
    }

    // MARK: Writing

    private static let thermostatTargets: [RoomThermostat.Target: String] = [
        .temperature: HMCharacteristicTypeTargetTemperature,
        .heating: HMCharacteristicTypeHeatingThreshold,
        .cooling: HMCharacteristicTypeCoolingThreshold,
    ]

    static func characteristic(_ type: String, in service: HMService) -> HMCharacteristic? {
        service.characteristics.first { $0.characteristicType == type }
    }

    private static func thermostat(_ service: HMService, reachable: Bool) -> RoomThermostat {
        let modeCharacteristic = characteristic(HMCharacteristicTypeTargetHeatingCooling, in: service)
        let mode = (modeCharacteristic?.value as? NSNumber).flatMap { RoomThermostat.Mode(rawValue: $0.intValue) }
        let activity = (characteristic(HMCharacteristicTypeCurrentHeatingCooling, in: service)?.value as? NSNumber)
            .flatMap { RoomThermostat.Mode(rawValue: $0.intValue) }
        let modeWritable = modeCharacteristic?.properties.contains(HMCharacteristicPropertyWritable) == true
        let modes = modeCharacteristic?.metadata?.validValues?.compactMap { RoomThermostat.Mode(rawValue: $0.intValue) }
        var snapshot = RoomThermostat(id: service.uniqueIdentifier.uuidString, name: service.name, reachable: reachable,
                                      mode: mode, activity: activity,
                                      availableModes: modeWritable ? modes ?? RoomThermostat.Mode.allCases : [],
                                      currentTemperature: number(characteristic(HMCharacteristicTypeCurrentTemperature, in: service)?.value))
        for (target, type) in thermostatTargets {
            guard let field = characteristic(type, in: service), let value = number(field.value), value.isFinite else { continue }
            let low = field.metadata?.minimumValue?.doubleValue
            let high = field.metadata?.maximumValue?.doubleValue
            let bounds = low.flatMap { lower in
                high.flatMap { upper in lower.isFinite && upper.isFinite && lower <= upper ? lower...upper : nil }
            }
            let step = field.metadata?.stepValue?.doubleValue ?? 0.5
            snapshot.targets[target] = .init(celsius: value, bounds: bounds,
                                             step: step.isFinite && step > 0 ? step : 0.5,
                                             writable: field.properties.contains(HMCharacteristicPropertyWritable))
        }
        return snapshot
    }

    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool {
        guard let defaultRoomID else { return false }
        return await updateThermostat(id, change: change, roomID: defaultRoomID)
    }

    fileprivate func updateThermostat(_ id: String, change: RoomThermostat.Change, roomID: String) async -> Bool {
        guard let room = home?.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }),
              let service = room.accessories.lazy.filter(\.isReachable).flatMap(\.services).first(where: {
                  $0.uniqueIdentifier.uuidString == id && $0.serviceType == HMServiceTypeThermostat
              }), thermostatWrites.insert(id).inserted else { return false }
        defer { thermostatWrites.remove(id) }
        let thermostat = Self.thermostat(service, reachable: true)
        let type: String
        let value: NSNumber
        switch change {
        case .mode(let mode):
            guard thermostat.availableModes.contains(mode) else { return false }
            type = HMCharacteristicTypeTargetHeatingCooling
            value = NSNumber(value: mode.rawValue)
        case .target(let target, let requested):
            guard requested.isFinite, let setpoint = thermostat.targets[target], let fieldType = Self.thermostatTargets[target] else { return false }
            let fitted = setpoint.fitted(requested)
            guard thermostat.permits(target, value: fitted) else { return false }
            type = fieldType
            value = NSNumber(value: fitted)
        }
        guard let field = Self.characteristic(type, in: service) else { return false }
        let succeeded = await Self.write(value, to: field, timeout: Self.writeTimeout)
        rebuild()
        if succeeded {
            var refresh = [type, HMCharacteristicTypeCurrentHeatingCooling]
            if case .mode = change {
                refresh += Array(Self.thermostatTargets.values)
            }
            let reads = refresh.compactMap { Self.characteristic($0, in: service) }
                .filter { $0.properties.contains(HMCharacteristicPropertyReadable) }
                .map { characteristic in
                    Task { await Self.refreshThermostatValue(characteristic, timeout: Self.writeTimeout) }
                }
            for read in reads { await read.value }
            rebuild()
        }
        return succeeded
    }

    nonisolated private static func refreshThermostatValue(_ field: HMCharacteristic, timeout: Duration) async {
        await withCheckedContinuation { continuation in
            let once = Once()
            field.readValue { _ in
                if once.claim() { continuation.resume() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(timeout.components.seconds)) {
                if once.claim() { continuation.resume() }
            }
        }
    }

    func updateFixture(_ id: String, target: Int) async -> Bool {
        guard let defaultRoomID else { return false }
        return await updateFixture(id, target: target, roomID: defaultRoomID)
    }

    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum? {
        guard let defaultRoomID else { return nil }
        return await vacuumStatus(id, roomID: defaultRoomID)
    }

    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool {
        guard let defaultRoomID else { return false }
        return await sendVacuumCommand(command, to: id, roomID: defaultRoomID)
    }

    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult {
        guard let defaultRoomID else { return .unavailable }
        return await cleanVacuumAreas(areaIDs, with: id, roomID: defaultRoomID)
    }

    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool {
        guard let defaultRoomID else { return false }
        return await setVacuumCleaningType(type, for: id, roomID: defaultRoomID)
    }

    fileprivate func vacuumStatus(_ id: String, roomID: String) async -> RoomFixture.Vacuum? {
        guard let home, homeAccess == .ready,
              let node = vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID else { return nil }
        let status = await vacuumControls.status(in: home, nodeID: node)
        guard self.home?.uniqueIdentifier == home.uniqueIdentifier,
              vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID == node else { return nil }
        return status
    }

    fileprivate func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String,
                                       roomID: String) async -> Bool {
        guard let home, homeAccess == .ready,
              let node = vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID,
              fixtureWrites.insert(id).inserted else { return false }
        defer { fixtureWrites.remove(id) }
        return await vacuumControls.send(command, in: home, nodeID: node) {
            self.homeAccess == .ready && self.home?.uniqueIdentifier == home.uniqueIdentifier
                && self.vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID == node
        }
    }

    fileprivate func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String,
                                     roomID: String) async -> RoomFixture.Vacuum.AreaCleaningResult {
        guard let home, homeAccess == .ready,
              let node = vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID,
              fixtureWrites.insert(id).inserted else { return .unavailable }
        defer { fixtureWrites.remove(id) }
        return await vacuumControls.clean(areaIDs, in: home, nodeID: node) {
            self.homeAccess == .ready && self.home?.uniqueIdentifier == home.uniqueIdentifier
                && self.vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID == node
        }
    }

    fileprivate func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String,
                                           roomID: String) async -> Bool {
        guard let home, homeAccess == .ready,
              let node = vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID,
              fixtureWrites.insert(id).inserted else { return false }
        defer { fixtureWrites.remove(id) }
        return await vacuumControls.setCleaningType(type, in: home, nodeID: node) {
            self.homeAccess == .ready && self.home?.uniqueIdentifier == home.uniqueIdentifier
                && self.vacuumAccessory(id, roomID: roomID, in: home)?.matterNodeID == node
        }
    }

    func fixtureRoom(_ roomID: String, in home: HMHome) -> HMRoom? {
        let wholeHome = home.roomForEntireHome()
        return roomID == wholeHome.uniqueIdentifier.uuidString
            ? wholeHome : home.rooms.first { $0.uniqueIdentifier.uuidString == roomID }
    }

    private func vacuumAccessory(_ id: String, roomID: String, in home: HMHome) -> HMAccessory? {
        fixtureRoom(roomID, in: home)?.accessories.first {
            $0.uniqueIdentifier.uuidString == id && Self.isRobotVacuum($0)
        }
    }

    fileprivate func updateFixture(_ id: String, target: Int, roomID: String) async -> Bool {
        guard let home, homeAccess == .ready,
              let room = fixtureRoom(roomID, in: home),
              let service = room.accessories.lazy.filter(\.isReachable).flatMap(\.services).first(where: {
                  $0.uniqueIdentifier.uuidString == id
              }),
              let (fixture, current, field) = Self.fixture(for: service, reachable: true),
              let field, fixture.permits(target),
              let value = Self.fixtureTarget(target, kind: fixture.kind, field: field),
              fixture.permits(value.intValue), fixtureWrites.insert(id).inserted else { return false }
        defer { fixtureWrites.remove(id) }

        let succeeded = await Self.write(value, to: field, timeout: Self.writeTimeout)
        noteTimed(current)
        rebuild()
        if succeeded {
            // A shade's motion too, so it shows as moving (25).
            let motion = fixture.kind == .shade ? Self.characteristic(HMCharacteristicTypePositionState, in: service) : nil
            readAgain([current, field, motion])
        }
        return succeeded
    }

    /// After a write, each value once more, with a rebuild as it arrives.
    private func readAgain(_ fields: [HMCharacteristic?]) {
        var seen: Set<UUID> = []
        for changed in fields.compactMap({ $0 }) where seen.insert(changed.uniqueIdentifier).inserted
            && changed.properties.contains(HMCharacteristicPropertyReadable) {
            Task { [weak self] in
                try? await changed.readValue()
                self?.noteTimed(changed)
                self?.rebuild()
            }
        }
    }

    func holdFixture(_ id: String) async -> Bool {
        guard let defaultRoomID else { return false }
        return await holdFixture(id, roomID: defaultRoomID)
    }

    /// Stop (25). It doesn't wait for a position write that's still out: stopping comes first.
    fileprivate func holdFixture(_ id: String, roomID: String) async -> Bool {
        guard let home, homeAccess == .ready,
              let room = fixtureRoom(roomID, in: home),
              let service = room.accessories.lazy.filter(\.isReachable).flatMap(\.services).first(where: {
                  $0.uniqueIdentifier.uuidString == id
              }),
              let (fixture, current, target) = Self.fixture(for: service, reachable: true),
              fixture.kind == .shade, fixture.canHold, let hold = Self.holdPosition(in: service) else { return false }
        let succeeded = await Self.write(NSNumber(value: true), to: hold, timeout: Self.writeTimeout)
        rebuild()
        if succeeded { readAgain([current, target, Self.characteristic(HMCharacteristicTypePositionState, in: service)]) }
        return succeeded
    }

    private static func fixtureTarget(_ requested: Int, kind: RoomFixture.Kind, field: HMCharacteristic) -> NSNumber? {
        let metadata = field.metadata
        var value = Double(requested)
        let low = metadata?.minimumValue?.doubleValue ?? 0
        let high = metadata?.maximumValue?.doubleValue ?? (kind == .shade ? 100 : 1)
        guard low.isFinite, high.isFinite, low <= high else { return nil }
        if kind == .shade {
            if let step = metadata?.stepValue?.doubleValue, step.isFinite, step > 0 {
                value = low + ((value - low) / step).rounded() * step
            }
            value = min(max(value, low), high).rounded()
        }
        guard value.isFinite, (0...100).contains(value), (low...high).contains(value),
              metadata?.validValues?.contains(where: { $0.doubleValue == value }) != false else { return nil }
        if field.characteristicType == HMCharacteristicTypePowerState {
            return NSNumber(value: value == 1)
        }
        return NSNumber(value: Int(value))
    }

    func testAdaptive(channelID: String) async -> String {
        await testAdaptive(channelID: channelID, roomID: defaultRoomID)
    }

    func write(_ writes: [ChannelWrite]) async -> [String] {
        guard let defaultRoomID else { return writes.isEmpty ? [] : [String(localized: "Room unavailable")] }
        return await write(writes, roomID: defaultRoomID)
    }

    fileprivate func write(_ writes: [ChannelWrite], roomID: String) async -> [String] {
        guard let room = home?.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }) else {
            return writes.isEmpty ? [] : [String(localized: "Room unavailable")]
        }
        var services: [String: (HMService, String)] = [:]
        for accessory in room.accessories {
            for service in accessory.services { services[service.uniqueIdentifier.uuidString] = (service, accessory.name) }
        }
        // Each service's values in order, level first, so a light turned on comes up at its new
        // brightness rather than flashing its old one; the services themselves all at once.
        var jobs: [(name: String, steps: [(HMCharacteristic, NSNumber)], logged: Bool)] = []
        var hasMissingChannel = false
        for write in writes {
            guard let (service, name) = services[write.channelID] else {
                hasMissingChannel = true
                continue
            }
            // A purifier's own order (17b): Active first only when it's off, Manual before its
            // speed, and never Active after the speed.
            if service.serviceType == HMServiceTypeAirPurifier {
                let steps = Self.purifierSteps(write, service: service)
                if !steps.isEmpty { jobs.append((name, steps, true)) }
                continue
            }
            // A humidifier's own order (22, as 17b): only what changed while it's on.
            if Self.isHumidifierService(service) {
                let steps = Self.humidifierSteps(write, service: service)
                if !steps.isEmpty { jobs.append((name, steps, true)) }
                continue
            }
            // A fan's own order (18, as 17b): only what changed while it's on.
            if Self.isFanService(service) {
                let steps = Self.fanSteps(write, service: service)
                if !steps.isEmpty { jobs.append((name, steps, true)) }
                continue
            }
            var steps: [(HMCharacteristic, NSNumber)] = []
            if let level = write.level, let characteristic = Self.level(service) {
                steps.append((characteristic, Self.fitted(level, to: characteristic)))
            }
            // A color or white (14) before power, like the level. Either ends Adaptive Lighting,
            // as it does in Home. Adaptive itself isn't written here (see `testAdaptive`).
            steps += Self.colorSteps(write.color, service: service)
            if let color = write.color { lightModes.wrote(color, to: write.channelID) }
            if let on = write.on, let characteristic = Self.power(service) {
                let value = characteristic.characteristicType == HMCharacteristicTypePowerState
                    ? NSNumber(value: on) : NSNumber(value: on ? 1 : 0)
                steps.append((characteristic, value))
            }
            if !steps.isEmpty { jobs.append((name, steps, false)) }
        }
        let timeout = Self.writeTimeout
        var failed = await withTaskGroup(of: String?.self) { group in
            for job in jobs {
                let steps = job.steps, logged = job.logged
                group.addTask {
                    for (characteristic, value) in steps {
                        let ok = await Self.write(value, to: characteristic, timeout: timeout)
                        if logged {
                            let type = Self.purifierFieldName(characteristic.characteristicType)
                            Log.setupDebug("air write \(type) = \(value) \(ok ? "done" : "failed") at \(PurifierLog.time())")
                        }
                        guard ok else { return job.name }
                    }
                    return nil
                }
            }
            var failed: Set<String> = []
            for await name in group { if let name { failed.insert(name) } }
            return failed
        }
        if hasMissingChannel { failed.insert(String(localized: "Device no longer in this room")) }
        Log.debug("wrote \(jobs.count) services, \(failed.count) accessories didn't respond")
        rebuild()
        // Some purifiers switch mode or speed on their own after a write: read them again now and
        // once more after 2 s, when they've settled (17, 17b).
        // A fan too (18): some ignore a direction while running, or change speed on their own.
        // A humidifier too (22): one may switch on with a target, or reset its target when switched on.
        for write in writes where write.purifierMode != nil || write.level != nil || write.on != nil
            || write.swing != nil || write.reversed != nil || write.childLock != nil || write.target != nil || write.mute != nil {
            guard let (service, _) = services[write.channelID],
                  service.serviceType == HMServiceTypeAirPurifier || Self.isFanService(service) || Self.isHumidifierService(service),
                  let accessory = service.accessory else { continue }
            reread(service, of: accessory, label: "now")
            let serviceID = service.uniqueIdentifier
            Task { [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                guard let self, let accessory = self.knownAccessory(accessory.uniqueIdentifier),
                      let service = accessory.services.first(where: { $0.uniqueIdentifier == serviceID }) else { return }
                self.reread(service, of: accessory, label: "after 2 s")
            }
        }
        return failed.sorted()
    }

    func knownAccessory(_ id: UUID) -> HMAccessory? {
        home?.accessories.first { $0.uniqueIdentifier == id }
    }

    /// How long after a purifier write it's read again, once it has settled (17b).
    static let settleDelay: Duration = .seconds(2)

    /// A purifier write's characteristics in the order `PurifierLogic.writeOrder` gives (17, 17b),
    /// using its `Active` as last read; a value it doesn't have is left out.
    static func purifierSteps(_ write: ChannelWrite, service: HMService) -> [(HMCharacteristic, NSNumber)] {
        guard service.serviceType == HMServiceTypeAirPurifier else { return [] }
        let active = characteristic(HMCharacteristicTypeActive, in: service) ?? power(service)
        let isActive = active.flatMap { number($0.value) }.map { $0 != 0 }
        var steps: [(HMCharacteristic, NSNumber)] = []
        for part in PurifierLogic.writeOrder(write, isActive: isActive) {
            switch part {
            case .active(let on):
                if let active { steps.append((active, NSNumber(value: on ? 1 : 0))) }
            case .mode(let mode):
                if let field = characteristic(HMCharacteristicTypeTargetAirPurifierState, in: service) {
                    steps.append((field, NSNumber(value: mode.rawValue)))
                }
            case .childLock(let lock):
                if let field = characteristic(HMCharacteristicTypeLockPhysicalControls, in: service) {
                    steps.append((field, NSNumber(value: lock ? 1 : 0)))
                }
            case .resetFilter:
                guard let accessory = service.accessory else { continue }
                let filters = accessory.services.filter { $0.serviceType == HMServiceTypeFilterMaintenance } + [service]
                if let field = filters.lazy.compactMap({ characteristic(HMCharacteristicTypeFilterResetChangeIndication, in: $0) }).first {
                    steps.append((field, NSNumber(value: 1)))
                }
            case .speed(let percent):
                if let field = level(service) { steps.append((field, fitted(percent, to: field))) }
            }
        }
        return steps
    }

    static func isFanService(_ service: HMService) -> Bool {
        service.serviceType == HMServiceTypeFan || service.serviceType == HMServiceTypeVentilationFan
    }

    /// A fan write's characteristics in the order `FanLogic.writeOrder` gives (18), using its
    /// `Active` (or `PowerState`) as last read; a value it doesn't have is left out.
    static func fanSteps(_ write: ChannelWrite, service: HMService) -> [(HMCharacteristic, NSNumber)] {
        guard isFanService(service) else { return [] }
        let active = power(service)
        let isActive = active.flatMap { number($0.value) }.map { $0 != 0 }
        var steps: [(HMCharacteristic, NSNumber)] = []
        func add(_ type: String, _ value: Int) {
            if let field = characteristic(type, in: service) { steps.append((field, NSNumber(value: value))) }
        }
        for part in FanLogic.writeOrder(write, isActive: isActive) {
            switch part {
            case .active(let on):
                guard let active else { continue }
                let value = active.characteristicType == HMCharacteristicTypePowerState ? NSNumber(value: on) : NSNumber(value: on ? 1 : 0)
                steps.append((active, value))
            case .mode(let mode): add(HMCharacteristicTypeTargetFanState, mode.rawValue)
            case .swing(let on): add(HMCharacteristicTypeSwingMode, on ? 1 : 0)
            case .direction(let reversed):
                add(HMCharacteristicTypeRotationDirection, FanDirection.rawValue(airUp: reversed))
            case .childLock(let lock): add(HMCharacteristicTypeLockPhysicalControls, lock ? 1 : 0)
            case .speed(let percent):
                if let field = level(service) { steps.append((field, fitted(percent, to: field))) }
            }
        }
        return steps
    }

    /// A humidifier write's characteristics in the order `HumidifierLogic.writeOrder` gives (22),
    /// using its `Active` as last read; a value it doesn't have is left out.
    static func humidifierSteps(_ write: ChannelWrite, service: HMService) -> [(HMCharacteristic, NSNumber)] {
        guard isHumidifierService(service) else { return [] }
        let active = power(service)
        let isActive = active.flatMap { number($0.value) }.map { $0 != 0 }
        var steps: [(HMCharacteristic, NSNumber)] = []
        for part in HumidifierLogic.writeOrder(write, isActive: isActive) {
            switch part {
            case .active(let on):
                guard let active else { continue }
                let value = active.characteristicType == HMCharacteristicTypePowerState ? NSNumber(value: on) : NSNumber(value: on ? 1 : 0)
                steps.append((active, value))
            case .childLock(let lock):
                if let field = characteristic(HMCharacteristicTypeLockPhysicalControls, in: service) {
                    steps.append((field, NSNumber(value: lock ? 1 : 0)))
                }
            case .mute(let mute):
                if let field = characteristic(HMCharacteristicTypeMute, in: service) { steps.append((field, NSNumber(value: mute))) }
            case .target(let target):
                if let field = characteristic(HMCharacteristicTypeHumidifierThreshold, in: service) {
                    let (range, step) = humidifierTargetLimits(field)
                    steps.append((field, NSNumber(value: HumidifierLogic.fittedTarget(target, range: range, step: step))))
                }
            case .speed(let percent):
                if let field = characteristic(HMCharacteristicTypeRotationSpeed, in: service) {
                    steps.append((field, fitted(percent, to: field)))
                }
            }
        }
        return steps
    }

    /// A purifier characteristic's plain name for the debug log (17b): its type, never its name in the home.
    nonisolated static func purifierFieldName(_ type: String) -> String {
        switch type {
        case HMCharacteristicTypeActive: "Active"
        case HMCharacteristicTypeTargetAirPurifierState: "TargetAirPurifierState"
        case HMCharacteristicTypeCurrentAirPurifierState: "CurrentAirPurifierState"
        case HMCharacteristicTypeRotationSpeed: "RotationSpeed"
        case HMCharacteristicTypeLockPhysicalControls: "LockPhysicalControls"
        case HMCharacteristicTypeFilterResetChangeIndication: "FilterResetChangeIndication"
        case HMCharacteristicTypePowerState: "PowerState"
        case HMCharacteristicTypeTargetFanState: "TargetFanState"
        case HMCharacteristicTypeSwingMode: "SwingMode"
        case HMCharacteristicTypeRotationDirection: "RotationDirection"
        case HMCharacteristicTypeHumidifierThreshold: "RelativeHumidityHumidifierThreshold"
        case HMCharacteristicTypeCurrentHumidifierDehumidifierState: "CurrentHumidifierDehumidifierState"
        case HMCharacteristicTypeCurrentRelativeHumidity: "CurrentRelativeHumidity"
        case HMCharacteristicTypeMute: "Mute"
        default: "other"
        }
    }

    /// Reads a purifier's mode, activity, speed and power again, and shows what it reports.
    /// `label` says which read it is in the debug log ("now", "after 2 s").
    func reread(_ service: HMService, of accessory: HMAccessory, label: String) {
        let types = [HMCharacteristicTypeTargetAirPurifierState, HMCharacteristicTypeCurrentAirPurifierState,
                     HMCharacteristicTypeRotationSpeed, HMCharacteristicTypeActive,
                     // A fan's (18).
                     HMCharacteristicTypePowerState, HMCharacteristicTypeTargetFanState, HMCharacteristicTypeSwingMode,
                     HMCharacteristicTypeRotationDirection, HMCharacteristicTypeLockPhysicalControls,
                     // A humidifier's (22).
                     HMCharacteristicTypeHumidifierThreshold, HMCharacteristicTypeCurrentHumidifierDehumidifierState,
                     HMCharacteristicTypeCurrentRelativeHumidity, HMCharacteristicTypeMute]
        let accessoryID = accessory.uniqueIdentifier
        for characteristic in service.characteristics where types.contains(characteristic.characteristicType)
            && characteristic.properties.contains(HMCharacteristicPropertyReadable) {
            let id = characteristic.uniqueIdentifier
            let type = Self.purifierFieldName(characteristic.characteristicType)
            characteristic.readValue { [weak self] error in
                Task { @MainActor in
                    guard let self else { return }
                    if error == nil { self.updated[id] = .now }
                    let value = self.knownAccessory(accessoryID)?.services.lazy.flatMap(\.characteristics)
                        .first { $0.uniqueIdentifier == id }.flatMap { Self.number($0.value) }
                    Log.setupDebug("air read (\(label)) \(type) = \(value.map { String(describing: $0) } ?? "none") "
                                   + "\(error == nil ? "done" : "failed") at \(PurifierLog.time())")
                    self.scheduler.mark(accessoryID)
                }
            }
        }
    }

    /// The values a color or white sets: hue then saturation, or the white in mireds inside the
    /// characteristic's own range.
    static func colorSteps(_ choice: LightColorChoice?, service: HMService) -> [(HMCharacteristic, NSNumber)] {
        switch choice {
        case let .color(hue, saturation):
            guard let hueField = characteristic(HMCharacteristicTypeHue, in: service),
                  let saturationField = characteristic(HMCharacteristicTypeSaturation, in: service) else { return [] }
            return [(hueField, NSNumber(value: min(max(hue, 0), 360))), (saturationField, NSNumber(value: min(max(saturation, 0), 100)))]
        case let .white(kelvin):
            guard let field = characteristic(HMCharacteristicTypeColorTemperature, in: service) else { return [] }
            let mireds = LightColor.mireds(kelvin: kelvin, low: field.metadata?.minimumValue?.doubleValue ?? 140,
                                           high: field.metadata?.maximumValue?.doubleValue ?? 500)
            return [(field, NSNumber(value: mireds))]
        case .adaptive, nil:
            return []
        }
    }

    /// A 0–100 level fitted to the characteristic's own range and step (a purifier's speed may go
    /// in steps of 25), so the accessory doesn't reject it.
    static func fitted(_ level: Int, to characteristic: HMCharacteristic) -> NSNumber {
        guard let metadata = characteristic.metadata else { return NSNumber(value: level) }
        let low = metadata.minimumValue?.doubleValue ?? 0
        let high = metadata.maximumValue?.doubleValue ?? 100
        var value = low + (high - low) * Double(level) / 100
        if let step = metadata.stepValue?.doubleValue, step > 0 {
            value = low + ((value - low) / step).rounded() * step
        }
        value = min(max(value, low), high)
        // Keep a low level from rounding down to 0, which reads as off.
        if level > 0, value <= low, let step = metadata.stepValue?.doubleValue, step > 0, low + step <= high { value = low + step }
        return NSNumber(value: Int(value.rounded()))
    }

    /// One write, given up on after `timeout` (an unreachable accessory can take far longer to
    /// fail). Whichever comes first resumes the continuation; the other is ignored.
    nonisolated static func write(_ value: NSNumber, to characteristic: HMCharacteristic, timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once()
            characteristic.writeValue(value) { error in
                #if targetEnvironment(macCatalyst)
                if error == nil {
                    let number = value.doubleValue, date = Date.now
                    Task { @MainActor in UsageRecorder.current?.wrote(number, to: characteristic, at: date) }
                }
                #endif
                if once.claim() { continuation.resume(returning: error == nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(timeout.components.seconds)) {
                if once.claim() { continuation.resume(returning: false) }
            }
        }
    }

    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool {
        guard let defaultRoomID else { return false }
        return await saveScene(named: name, writes: writes, roomID: defaultRoomID)
    }

    /// Match Lights (15): the scene "<Group> Matched" with each light's power, level and color,
    /// level and color before power as in `write`. An existing scene of that name (not an
    /// automation's own set) has its actions replaced.
    fileprivate func saveScene(named name: String, writes: [ChannelWrite], roomID: String) async -> Bool {
        guard let home, let room = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }) else { return false }
        var services: [String: HMService] = [:]
        for accessory in room.accessories {
            for service in accessory.services { services[service.uniqueIdentifier.uuidString] = service }
        }
        var actions: [(HMCharacteristic, NSNumber)] = []
        for write in writes {
            guard let service = services[write.channelID] else { return false }
            if write.on != false, let level = write.level, let characteristic = Self.level(service) {
                actions.append((characteristic, Self.fitted(level, to: characteristic)))
            }
            if write.on != false { actions += Self.colorSteps(write.color, service: service) }
            if let on = write.on, let characteristic = Self.power(service) {
                let value = characteristic.characteristicType == HMCharacteristicTypePowerState
                    ? NSNumber(value: on) : NSNumber(value: on ? 1 : 0)
                actions.append((characteristic, value))
            }
        }
        guard !actions.isEmpty else { return false }
        do {
            let set: HMActionSet
            if let existing = home.actionSets.first(where: { $0.name == name && $0.actionSetType != HMActionSetTypeTriggerOwned }) {
                set = existing
                for action in set.actions { try await set.removeAction(action) }
            } else {
                set = try await home.addActionSet(named: name)
            }
            for (characteristic, value) in actions {
                try await set.addAction(Self.setAction(characteristic, to: value as NSCopying))
            }
            Log.debug("saved a matched scene with \(actions.count) actions")
            rebuildAfterOwnChange()
            return true
        } catch {
            Log.debug("matched scene not saved: \(error.localizedDescription)")
            return false
        }
    }

    func run(_ scene: RoomScene) async -> Bool {
        guard let set = home?.actionSets.first(where: { $0.uniqueIdentifier.uuidString == scene.id }), let home else { return false }
        let ok = await withCheckedContinuation { continuation in
            home.executeActionSet(set) { error in continuation.resume(returning: error == nil) }
        }
        // The selector's room shows the run at once, even when no value changes (16).
        if ok { ranAt[scene.id] = .now }
        rebuild()
        return ok
    }

    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate {
        guard let home else { return .missing }
        forgetBreakPairs()
        let parts = breakPairs(in: home).ids(of: triggerID).compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
        guard let trigger = parts.first else { return .missing }
        let ok = if parts.count > 1 { await turnParts(parts, on: on, in: home) } else {
            await withCheckedContinuation { continuation in
                trigger.enable(on) { error in continuation.resume(returning: error == nil) }
            }
        }
        Log.debug("automation \(on ? "on" : "off"): \(ok ? "done" : "failed")")
        rebuildAfterOwnChange()
        return ok ? .done : .failed
    }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult { await saveAutomation(draft, enable: enable, form: nil) }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm?) async -> AutomationSaveResult {
        guard let defaultRoomID else { return .failed(String(localized: "Room unavailable")) }
        return await saveAutomation(draft, enable: enable, form: form, roomID: defaultRoomID)
    }

    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult {
        guard let defaultRoomID else { return .failed(String(localized: "Room unavailable")) }
        return await saveAutomation(draft, running: sceneID, roomID: defaultRoomID)
    }

    var automationNames: [String: String]? {
        guard let home, triggerIDs != nil else { return nil }
        return Dictionary(breakPairs(in: home).once(home.triggers) { $0.uniqueIdentifier.uuidString }.map { ($0.uniqueIdentifier.uuidString, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Move to Area

    /// Moves a room from the area its card is shown in (`from`, nil for No Area) to `to` (nil for
    /// No Area) in HomeKit, undoing the first write if the second fails, then reads the zones
    /// again. HomeKit doesn't tell this app about its own changes, so the page follows from here.
    func moveRoom(_ roomID: String, from: String?, to: String?) async -> RoomMove.Outcome {
        guard let home, let room = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }) else {
            return .failed
        }
        let zones = Dictionary(home.zones.map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let outcome = await RoomMove.run(RoomMove.steps(room: roomID, from: from, to: to)) { step in
            let (zoneID, adding) = switch step {
            case .add(_, let zone): (zone, true)
            case .remove(_, let zone): (zone, false)
            }
            guard let zone = zones[zoneID] else { return false }
            let error: (any Error)? = await withCheckedContinuation { continuation in
                if adding {
                    zone.addRoom(room) { continuation.resume(returning: $0) }
                } else {
                    zone.removeRoom(room) { continuation.resume(returning: $0) }
                }
            }
            if let error { Log.debug("zone \(adding ? "add" : "remove") failed: \(error.localizedDescription)") }
            return error == nil
        }
        Log.debug("move to area: \(outcome)")
        rebuildAreas()
        return outcome
    }

    // MARK: Accessory removal

    private enum AccessoryRemovalError: LocalizedError {
        case unavailable
        case inProgress

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "This accessory is no longer available for removal from this room.")
            case .inProgress: String(localized: "Apple Home is already removing this accessory.")
            }
        }
    }

    private func permitsAccessoryRemoval(in home: HMHome) -> Bool {
        homeAccess == .ready && manager.authorizationStatus.contains(.authorized) && AppRole.current == .setup
            && home.homeAccessControl(for: home.currentUser).isAdministrator
    }

    func accessoryRemoval(for reference: AccessoryReference) -> AccessoryRemoval? {
        guard let defaultRoomID else { return nil }
        return accessoryRemoval(for: reference, roomID: defaultRoomID)
    }

    var accessorySettings: [AccessoryRemoval] {
        guard let defaultRoomID else { return [] }
        return accessorySettings(in: defaultRoomID)
    }

    fileprivate func accessorySettings(in roomID: String) -> [AccessoryRemoval] {
        guard let home, permitsAccessoryRemoval(in: home),
              let room = fixtureRoom(roomID, in: home),
              let identities = self.room(id: roomID)?.accessoryIdentities else { return [] }
        let paired = Dictionary(uniqueKeysWithValues: room.accessories.map { ($0.uniqueIdentifier, $0) })
        return identities.compactMap { identity in
            paired[identity.id].map { accessorySettings($0, homeID: home.uniqueIdentifier, roomID: roomID) }
        }
    }

    fileprivate func accessoryRemoval(for reference: AccessoryReference, roomID: String) -> AccessoryRemoval? {
        guard let home, permitsAccessoryRemoval(in: home),
              let room = fixtureRoom(roomID, in: home) else { return nil }
        let matches = room.accessories.filter { accessory in
            switch reference {
            case .accessory(let id): accessory.uniqueIdentifier.uuidString == id
            case .service(let id): accessory.services.contains { $0.uniqueIdentifier.uuidString == id }
            case .cameraProfile(let id): (accessory.cameraProfiles ?? []).contains { $0.uniqueIdentifier.uuidString == id }
            }
        }
        guard matches.count == 1, let accessory = matches.first else { return nil }
        return accessorySettings(accessory, homeID: home.uniqueIdentifier, roomID: roomID)
    }

    private static func isBridgeHost(_ accessory: HMAccessory) -> Bool {
        accessory.category.categoryType == HMAccessoryCategoryTypeBridge
            || accessory.uniqueIdentifiersForBridgedAccessories != nil
    }

    private func accessorySettings(_ accessory: HMAccessory, homeID: UUID, roomID: String) -> AccessoryRemoval {
        let id = accessory.uniqueIdentifier
        let name = accessory.name
        let option: AccessoryRemoval.Option
        if accessory.isBridged {
            option = .bridged
        } else if Self.isBridgeHost(accessory) {
            option = .bridge
        } else {
            option = .remove { [weak self] in
                guard let self else { throw AccessoryRemovalError.unavailable }
                try await self.removeAccessory(id, named: name, homeID: homeID, roomID: roomID)
            }
        }
        return AccessoryRemoval(id: id, name: name, model: accessory.model,
                                reachable: accessory.isReachable, option: option)
    }

    private func removeAccessory(_ id: UUID, named name: String, homeID: UUID, roomID: String) async throws {
        guard let home, home.uniqueIdentifier == homeID, permitsAccessoryRemoval(in: home),
              let room = fixtureRoom(roomID, in: home),
              let accessory = room.accessories.first(where: { $0.uniqueIdentifier == id && $0.name == name }),
              !accessory.isBridged, !Self.isBridgeHost(accessory) else {
            throw AccessoryRemovalError.unavailable
        }
        guard accessoryRemovals.insert(id).inserted else { throw AccessoryRemovalError.inProgress }
        defer { accessoryRemovals.remove(id) }
        try await home.removeAccessory(accessory)
        reload()
    }

    // MARK: Export (B11, debug)

    func exportAccessoryList() throws -> URL {
        guard let home else { throw CocoaError(.fileNoSuchFile) }
        // The whole-home room is named after nothing in particular, but it's relabeled anyway so
        // the file can't carry the home's name.
        let wholeHome = home.roomForEntireHome()
        let rooms = ([wholeHome] + home.rooms).map { room in
            ExportRoom(name: room == wholeHome ? "No Room" : room.name, accessories: room.accessories.map { accessory in
                // Keep camera capabilities in the inventory and leave viewing and sensor activity in HomeKit.
                let includeValues = !Self.isCamera(accessory)
                return ExportAccessory(
                    name: accessory.name, manufacturer: accessory.manufacturer, model: accessory.model,
                    category: accessory.category.categoryType,
                    reachable: accessory.isReachable,
                    services: accessory.services.map { service in
                        ExportService(name: service.name, type: service.serviceType, associatedType: service.associatedServiceType,
                                      characteristics: service.characteristics.map { c in
                                          ExportCharacteristic(type: c.characteristicType,
                                                               value: includeValues ? c.value.map { "\($0)" } : nil)
                                      })
                    })
            })
        }
        let url = URL.documentsDirectory.appending(path: "accessories.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rooms).write(to: url, options: .atomic)
        return url
    }
}

/// Gives a detail screen a fixed room identity while sharing one HomeKit manager and its delegates.
@Observable
private final class HomeKitRoomStore: HomeStore {
    private let home: HomeKitStore
    private let roomID: String
    private let roomName: String

    init(home: HomeKitStore, roomID: String) {
        self.home = home
        self.roomID = roomID
        roomName = home.room(id: roomID)?.name ?? String(localized: "Room")
    }

    var room: RoomSnapshot? { home.room(id: roomID) }
    var homeRooms: [RoomSnapshot] { home.rooms }

    var access: HomeAccess {
        guard home.homeAccess == .ready else { return home.homeAccess }
        return room == nil ? .noRoom(roomName) : .ready
    }

    var triggerIDs: Set<String>? { home.triggerIDs }

    func write(_ writes: [ChannelWrite]) async -> [String] { await home.write(writes, roomID: roomID) }
    func accessoryRemoval(for reference: AccessoryReference) -> AccessoryRemoval? {
        home.accessoryRemoval(for: reference, roomID: roomID)
    }
    var accessorySettings: [AccessoryRemoval] { home.accessorySettings(in: roomID) }
    func testAdaptive(channelID: String) async -> String { await home.testAdaptive(channelID: channelID, roomID: roomID) }
    func saveScene(named name: String, writes: [ChannelWrite]) async -> Bool {
        await home.saveScene(named: name, writes: writes, roomID: roomID)
    }
    var knownScenes: [RoomScene] { home.knownScenes }
    func renameScene(_ id: String, to name: String) async -> String? { await home.renameScene(id, to: name) }
    func sceneReading(_ id: String) -> SceneReading? { home.sceneReading(id, roomID: roomID) }
    func saveScene(_ save: SceneSave) async -> SceneSaveResult { await home.saveScene(save, roomID: roomID) }
    func deleteScene(_ id: String) async -> String? { await home.deleteScene(id) }
    func diagnoseSave(triggerID: String) async -> String? { await home.diagnoseSave(triggerID: triggerID) }
    func homeAutomations() -> HomeAutomations? { home.homeAutomations(around: roomID) }
    func movesActions(saving draft: AutomationDraft) -> Bool { home.movesActions(saving: draft, roomID: roomID) }
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval {
        await home.removeAutomation(triggerID: triggerID, actionSetID: actionSetID)
    }
    func updateThermostat(_ id: String, change: RoomThermostat.Change) async -> Bool {
        await home.updateThermostat(id, change: change, roomID: roomID)
    }
    func updateFixture(_ id: String, target: Int) async -> Bool {
        await home.updateFixture(id, target: target, roomID: roomID)
    }
    func holdFixture(_ id: String) async -> Bool { await home.holdFixture(id, roomID: roomID) }
    func setTelevision(_ id: String, _ change: TelevisionChange) async -> Bool { await home.setTelevision(id, change, roomID: roomID) }
    func readTelevision(_ id: String) { home.readTelevision(id, roomID: roomID) }
    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum? {
        await home.vacuumStatus(id, roomID: roomID)
    }
    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool {
        await home.sendVacuumCommand(command, to: id, roomID: roomID)
    }
    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult {
        await home.cleanVacuumAreas(areaIDs, with: id, roomID: roomID)
    }
    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool {
        await home.setVacuumCleaningType(type, for: id, roomID: roomID)
    }
    func refresh() { home.refresh() }
    func exportAccessoryList() throws -> URL { try home.exportAccessoryList() }

    func run(_ scene: RoomScene) async -> Bool {
        guard let room, (room.homeScenes + room.automationScenes).contains(where: { $0.id == scene.id }) else { return false }
        return await home.run(scene)
    }

    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate {
        guard room != nil else { return .failed }
        return await home.setEnabled(on, triggerID: triggerID)
    }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool) async -> AutomationSaveResult {
        await home.saveAutomation(draft, enable: enable, roomID: roomID)
    }

    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm?) async -> AutomationSaveResult {
        await home.saveAutomation(draft, enable: enable, form: form, roomID: roomID)
    }

    func saveAutomation(_ draft: AutomationDraft, running sceneID: String) async -> AutomationSaveResult {
        await home.saveAutomation(draft, running: sceneID, roomID: roomID)
    }

    func saveAutomation(_ draft: AutomationDraft, sharing share: SceneShare, form: BreakForm?) async -> AutomationSaveResult {
        await home.saveAutomation(draft, enable: true, form: form, sharing: share, roomID: roomID)
    }
    func removeAutomation(triggerID: String, unsharing share: SceneShare) async -> AutomationRemoval { await home.removeAutomation(triggerID: triggerID, unsharing: share) }
    func shareScene(_ share: SceneShare, with triggerID: String) async -> AutomationSaveResult { await home.shareScene(share, with: triggerID) }
    func unshareScene(_ share: SceneShare, from triggerID: String, draft: AutomationDraft) async -> AutomationSaveResult {
        await home.unshareScene(share, from: triggerID, draft: draft, roomID: roomID)
    }
    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval { await home.removeAutomationOnly(triggerID: triggerID) }
    func takeOut(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult { await home.takeOut(steps, triggerID: triggerID) }
    func putBack(_ steps: [AutomationDraft.Step], triggerID: String) async -> AutomationSaveResult { await home.putBack(steps, triggerID: triggerID) }

    var automationNames: [String: String]? { home.automationNames }
    func runAutomation(triggerID: String) async -> AutomationRunResult {
        await home.runAutomation(triggerID: triggerID, roomID: roomID)
    }
}

// MARK: Delegates

// HomeKit calls these on the main queue, but the protocols aren't main-actor, so each hops to
// the main actor rather than assuming it.

extension HomeKitStore: HMHomeManagerDelegate {
    nonisolated func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        Task { @MainActor in
            self.homesLoaded = true
            // The first load shows the home at once; a later update joins whatever is waiting.
            if self.home == nil { self.reload() } else { self.scheduleReload() }
        }
    }

    nonisolated func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        Task { @MainActor in self.reload() }
    }
}

// Structure callbacks go through the scheduler like values do (A2): a reload for rooms and
// accessories, a full rebuild for scenes, automations and groups, which also drop each room's
// automations (A3). Zones only change the areas, which are cheap to read.
extension HomeKitStore: HMHomeDelegate {
    nonisolated func home(_ home: HMHome, didAdd accessory: HMAccessory) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didRemove accessory: HMAccessory) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didUpdate room: HMRoom, for accessory: HMAccessory) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didAdd room: HMRoom) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didRemove room: HMRoom) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didUpdateNameFor room: HMRoom) { Task { @MainActor in self.scheduleReload() } }
    nonisolated func home(_ home: HMHome, didAdd zone: HMZone) { Task { @MainActor in self.rebuildAreas() } }
    nonisolated func home(_ home: HMHome, didRemove zone: HMZone) { Task { @MainActor in self.rebuildAreas() } }
    nonisolated func home(_ home: HMHome, didUpdateNameFor zone: HMZone) { Task { @MainActor in self.rebuildAreas() } }
    nonisolated func home(_ home: HMHome, didAdd room: HMRoom, to zone: HMZone) { Task { @MainActor in self.rebuildAreas() } }
    nonisolated func home(_ home: HMHome, didRemove room: HMRoom, from zone: HMZone) { Task { @MainActor in self.rebuildAreas() } }
    nonisolated func home(_ home: HMHome, didAdd actionSet: HMActionSet) { Task { @MainActor in self.scheduleFull(.actionSet) } }
    nonisolated func home(_ home: HMHome, didRemove actionSet: HMActionSet) { Task { @MainActor in self.scheduleFull(.actionSet) } }
    nonisolated func home(_ home: HMHome, didUpdateActionsFor actionSet: HMActionSet) { Task { @MainActor in self.scheduleFull(.actionSet) } }
    nonisolated func home(_ home: HMHome, didUpdateNameFor actionSet: HMActionSet) { Task { @MainActor in self.scheduleFull(.actionSet) } }
    nonisolated func home(_ home: HMHome, didAdd trigger: HMTrigger) { Task { @MainActor in self.scheduleFull(.trigger) } }
    nonisolated func home(_ home: HMHome, didRemove trigger: HMTrigger) { Task { @MainActor in self.scheduleFull(.trigger) } }
    nonisolated func home(_ home: HMHome, didUpdateNameFor trigger: HMTrigger) { Task { @MainActor in self.scheduleFull(.trigger) } }
    nonisolated func home(_ home: HMHome, didUpdate trigger: HMTrigger) { Task { @MainActor in self.scheduleFull(.trigger) } }
    nonisolated func home(_ home: HMHome, didAdd group: HMServiceGroup) { Task { @MainActor in self.scheduleFull(.serviceGroup) } }
    nonisolated func home(_ home: HMHome, didRemove group: HMServiceGroup) { Task { @MainActor in self.scheduleFull(.serviceGroup) } }
    nonisolated func home(_ home: HMHome, didUpdateNameFor group: HMServiceGroup) { Task { @MainActor in self.scheduleFull(.serviceGroup) } }
    nonisolated func home(_ home: HMHome, didAdd service: HMService, to group: HMServiceGroup) { Task { @MainActor in self.scheduleFull(.serviceGroup) } }
    nonisolated func home(_ home: HMHome, didRemove service: HMService, from group: HMServiceGroup) { Task { @MainActor in self.scheduleFull(.serviceGroup) } }

    #if targetEnvironment(macCatalyst)
    // Only the recorder's log uses it (P3g).
    nonisolated func home(_ home: HMHome, didUpdate homeHubState: HMHomeHubState) {
        let id = home.uniqueIdentifier
        let date = Date.now
        Task { @MainActor in self.usageRecorder.hubChanged(homeHubState, home: id, at: date) }
    }
    #endif
}

// Values, reachability, names and camera profiles mark their accessory; what each callback
// carries is recorded at once, and one rebuild follows about 100 ms later (A1).
extension HomeKitStore: HMAccessoryDelegate {
    nonisolated func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        let id = characteristic.uniqueIdentifier
        let accessoryID = accessory.uniqueIdentifier
        let isTelevisionPower = service.serviceType == HMServiceTypeTelevision && characteristic.characteristicType == HMCharacteristicTypeActive
        let television = isTelevisionPower ? service.uniqueIdentifier : nil
        let timedState = HomeKitStore.timedTypes.contains(characteristic.characteristicType)
            ? (characteristic.value as? NSNumber)?.intValue : nil
        Task { @MainActor in
            self.updated[id] = .now
            if let television { self.televisionAnswers.heard(television, isPower: true, at: .now) }
            if let timedState { self.noteState(id, state: timedState) }
            self.scheduleRebuild(of: accessoryID, after: .value)
        }
        #if targetEnvironment(macCatalyst)
        guard let value = (characteristic.value as? NSNumber)?.doubleValue else { return }
        let date = Date.now
        let notifications = UsageRecorder.notifications(characteristic)
        Task { @MainActor in
            guard let source = UsageRecorder.source(accessory, service, characteristic) else { return }
            self.usageRecorder.changed(value, source: source, characteristic: id, notifications: notifications, at: date)
        }
        #endif
    }

    nonisolated func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        let id = accessory.uniqueIdentifier
        let reachable = accessory.isReachable
        Task { @MainActor in
            self.unreachableSince[id] = reachable ? nil : .now
            self.scheduleRebuild(of: id, after: .reachability)
            if let service = Self.televisionService(of: accessory) {
                if reachable { self.readTelevision(service, of: accessory) } else { self.televisionAnswers.lost(service.uniqueIdentifier) }
            }
        }
        #if targetEnvironment(macCatalyst)
        let room = accessory.room?.uniqueIdentifier
        let date = Date.now
        Task { @MainActor in self.usageRecorder.reachabilityChanged(id, room: room, reachable: reachable, at: date) }
        #endif
    }

    nonisolated func accessoryDidUpdateName(_ accessory: HMAccessory) {
        let id = accessory.uniqueIdentifier
        Task { @MainActor in self.scheduleRebuild(of: id, after: .name) }
    }

    nonisolated func accessory(_ accessory: HMAccessory, didUpdateNameFor service: HMService) {
        let id = accessory.uniqueIdentifier
        Task { @MainActor in self.scheduleRebuild(of: id, after: .name) }
    }

    nonisolated func accessory(_ accessory: HMAccessory, didAdd profile: HMAccessoryProfile) {
        guard profile is HMCameraProfile else { return }
        let id = accessory.uniqueIdentifier
        Task { @MainActor in self.scheduleRebuild(of: id, after: .cameraProfiles) }
    }

    nonisolated func accessory(_ accessory: HMAccessory, didRemove profile: HMAccessoryProfile) {
        guard profile is HMCameraProfile else { return }
        let id = accessory.uniqueIdentifier
        Task { @MainActor in self.scheduleRebuild(of: id, after: .cameraProfiles) }
    }

    nonisolated func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        let id = accessory.uniqueIdentifier
        Task { @MainActor in
            self.watched.remove(id)
            self.scheduleReload()
        }
    }
}

/// A contact sensor's, garage door's or lock's state as the app last saw it, and since when, if it saw the change (35).
nonisolated private struct StateSeen {
    var state: Int
    var since: Date?
}

/// Lets exactly one of two racing callbacks through.
nonisolated private final class Once: Sendable {
    private let done = Mutex(false)

    func claim() -> Bool {
        done.withLock { done in
            defer { done = true }
            return !done
        }
    }
}

// MARK: The exported list's shape (no home name or address).

nonisolated private struct ExportRoom: Encodable {
    var name: String
    var accessories: [ExportAccessory]
}

nonisolated private struct ExportAccessory: Encodable {
    var name: String
    var manufacturer: String?
    var model: String?
    var category: String
    var reachable: Bool
    var services: [ExportService]
}

nonisolated private struct ExportService: Encodable {
    var name: String
    var type: String
    var associatedType: String?
    var characteristics: [ExportCharacteristic]
}

nonisolated private struct ExportCharacteristic: Encodable {
    var type: String
    var value: String?
}
