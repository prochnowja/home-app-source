import Foundation
import Observation

/// Each room's choices for the standard set (W2a, G5): locks, dismissed rows and the devices it
/// knows, kept in a file on this device, left out of backups like the suggestions. Beside them, in
/// memory only: the row that's open, what's changed on it, and what the last ones came to.
@Observable
final class StandardSetStore {
    /// The app's own. The sample home's, and the tests' own copy of the app, stay in memory.
    static let shared: StandardSetStore = {
        let info = ProcessInfo.processInfo
        let isMadeUp = info.arguments.contains("-sampleHome") || info.environment["XCTestConfigurationFilePath"] != nil
        let templates = RoomTemplateStore(file: isMadeUp ? nil : RoomTemplateStore.defaultFile)
        #if DEBUG
        SampleTemplates.edit(templates)
        #endif
        return StandardSetStore(file: isMadeUp ? nil : defaultFile, templates: templates)
    }()

    static var defaultFile: URL { .applicationSupportDirectory.appending(path: "StandardSet/rooms.json") }

    private(set) var rooms: [String: StandardRoomChoices] = [:]
    private(set) var opened: [String: StandardRow] = [:]
    private(set) var tweaks: [String: [StandardRow: StandardTweak]] = [:]
    /// The rows that were dismissed, as the room's list last worked them out, for its ••• menu (H16).
    private(set) var dismissed: [String: [StandardPlan]] = [:]
    /// The rows about a fan's usage or bedtime that are waiting, by room (W3, K17), for Home Usage
    /// and the lists that open them.
    private(set) var found: [String: [StandardPlan]] = [:]
    /// Every row waiting in a room, as its list has them, for the count on its card (F43, C1).
    private(set) var listed: [String: [StandardRow]] = [:]
    /// Those about its locks and garage doors, waiting (F3.32), for the rooms that show one of them too (F53).
    private(set) var locking: [String: [StandardPlan]] = [:]
    /// What the Templates page says about each room (F3.38, E4).
    private(set) var looks: [String: TemplateLook] = [:]
    /// The room to open at its first waiting row (F43, C4).
    private(set) var showsFirst: String?
    /// The row to bring into view, once its room shows it (W3, K17).
    private(set) var scrollsTo: [String: StandardRow] = [:]
    /// What the last ones came to: one plain line at most, and whatever still needs a look (H7).
    private(set) var results: [String: [StandardResult]] = [:]
    /// The row being written, or undone, by room.
    var writing: [String: StandardRow] = [:]
    /// Goes up when a room has to be worked out again though its list looks the same.
    var revision = 0
    /// When the first light came on, by room, for each recorded day (F3a, T7). Never kept in the file.
    private(set) var firstLights: [String: [Int]] = [:]
    /// When each room's Good Morning scene is usually run (F3b, R3). Never kept in the file.
    private(set) var usualMornings: [String: BedroomMorning] = [:]
    /// When each shared room is usually in use (F3g, S4). Never kept in the file.
    private(set) var uses: [String: RoomDayUse] = [:]
    /// When each room's scenes that are run by hand ran, by scene (F3.17). Never kept in the file.
    private(set) var handRuns: [String: [String: HandSceneRuns]] = [:]
    /// The rooms with an Apple TV that the media bridge knows, by name (F3l, O1). `MediaBridgeAccess` keeps them.
    private(set) var bridgeTVs: Set<String> = []
    /// Every room's bedtime scene, for what reads a room without its views (F3a).
    @ObservationIgnored var bedtimes: UsageBedtimes?

    @ObservationIgnored private let file: URL?

    /// What was changed in the templates every room's rows go by (F3.38).
    let templates: RoomTemplateStore

    init(file: URL?, templates: RoomTemplateStore = RoomTemplateStore(file: nil)) {
        self.file = file
        self.templates = templates
        guard let file, let data = try? Data(contentsOf: file) else { return }
        rooms = (try? JSONDecoder().decode([String: StandardRoomChoices].self, from: data)) ?? [:]
        for (room, choices) in rooms {
            // The app closed in the middle of it, so what came of it isn't known.
            guard let names = choices.unfinished else { continue }
            results[room] = [StandardResult(state: .left, lines: [
                String(localized: "The app closed before this finished. Check \(SuggestionText.list(names)) in the Home app.")])]
        }
    }

    func choices(in room: String) -> StandardRoomChoices { rooms[room] ?? StandardRoomChoices() }

    func setFirstLights(_ minutes: [Int], in room: String) { if firstLights[room] ?? [] != minutes { firstLights[room] = minutes } }

    func setUsualMorning(_ morning: BedroomMorning?, in room: String) { if usualMornings[room] != morning { usualMornings[room] = morning } }

    func setUse(_ use: RoomDayUse?, in room: String) { if uses[room] != use { uses[room] = use } }

    func setBridgeTVs(_ rooms: Set<String>) { if bridgeTVs != rooms { bridgeTVs = rooms } }

    func setHandRuns(_ runs: [String: HandSceneRuns], in room: String) { if handRuns[room] != runs { handRuns[room] = runs } }

    /// Works it out from the recorded runs, for a room whose day is shown (F3b, R3).
    func readMorning(of room: RoomSnapshot, in home: HomeAutomations?, usage: UsageLibrary, now: Date = .now) async {
        guard let home, let scene = StandardRoom.morningScene(room, in: home, chosen: usage.bedtimes.morning(in: UsageID.room(room.name)),
                                                             bedtime: usage.bedtimes.scene(in: UsageID.room(room.name))),
              case .bedtime = RoomNight.of(room, in: home, usage.knownBedtimes) else { return setUsualMorning(nil, in: room.id) }
        // Runs are kept by name, so two scenes with the name can't be told apart.
        let morning = await usage.usualMorning(scene, isAlone: home.isAlone(scene), now: now)
        guard !Task.isCancelled else { return }
        setUsualMorning(morning, in: room.id)
    }

    func change(_ room: String, _ change: (inout StandardRoomChoices) -> Void) {
        var choices = choices(in: room)
        change(&choices)
        guard choices != self.choices(in: room) else { return }
        rooms[room] = choices
        save()
    }

    // MARK: Locking up (F3.32)

    /// Where what's kept for the whole home is, beside the rooms, whose keys are their IDs.
    static let home = "home"

    /// The bedroom whose bedtime every lock and garage row goes by, where several have one (L3).
    var lockBedroom: String? { rooms[Self.home]?.lockBedroom }

    /// Picked on a row: that one's bedtime again too, if its time had been picked by hand.
    func setLockBedroom(_ bedroom: String, for row: StandardRow, in room: String) {
        guard writing[room] == nil else { return }
        change(Self.home) { $0.lockBedroom = bedroom }
        tweak(row, in: room) { $0.time = nil }
    }

    // MARK: The rows (H5, H16)

    func open(_ row: StandardRow, in room: String) {
        forgetAsked(besides: row, in: room)
        opened[room] = row
    }

    func fold(_ room: String) {
        forgetAsked(in: room)
        opened[room] = nil
    }

    /// An automation opened for editing, which folds the open row. One that was only asked for goes
    /// (F3c, N9); any other is open again afterwards.
    func editorOpened(in room: String) {
        guard let row = opened[room], tweaks[room]?[row]?.isAsked == true, writing[room] == nil else { return }
        fold(room)
    }

    /// Run at a Set Time… on the Good Morning scene (F3b, R2): the row for its automation, open
    /// with that scene picked. It's there only while it's open.
    func askGoodMorning(_ scene: String, in room: String) {
        ask(.goodMorning, StandardTweak(scene: .existing(scene), isAsked: true), in: room)
    }

    /// The same on any other scene that's run by hand (F3.17, H4), from when it's usually run.
    func askSceneTime(_ scene: String, usual: TimeOfDay?, in room: String) {
        ask(.sceneTime(scene), StandardTweak(time: usual, isAsked: true), in: room)
    }

    private func ask(_ row: StandardRow, _ tweak: StandardTweak, in room: String) {
        forgetAsked(besides: row, in: room)
        tweaks[room, default: [:]][row] = tweak
        opened[room] = row
    }

    /// Off the room's timeline until it's shown again from the ••• menu (F3.17, H4).
    func setSceneHidden(_ hidden: Bool, _ scene: String, in room: String) {
        if hidden, opened[room] == .sceneTime(scene) { fold(room) }
        change(room) { if hidden { $0.hiddenScenes.insert(scene) } else { $0.hiddenScenes.remove(scene) } }
    }

    private func forgetAsked(besides row: StandardRow? = nil, in room: String) {
        for (asked, tweak) in tweaks[room] ?? [:] where asked != row && tweak.isAsked { tweaks[room]?[asked] = nil }
    }

    /// Tapped somewhere else, such as in a run's results: open, and scrolled to (W3, K17).
    func show(_ row: StandardRow, in room: String) {
        open(row, in: room)
        scrollsTo[room] = row
    }

    func didScroll(in room: String) { if scrollsTo[room] != nil { scrollsTo[room] = nil } }

    /// The rows a room's list shows, without what's changed on an open one.
    func setRows(_ plans: [StandardPlan], in room: String) {
        // One asked for from a scene's row was never waiting (F3b, R2).
        let rows = plans.filter { !$0.tweak.isAsked }.map(\.row), found = plans.filter(\.isFound)
        if listed[room] ?? [] != rows { listed[room] = rows }
        if self.found[room] ?? [] != found { self.found[room] = found }
        let locking = plans.filter(\.row.isForLocks)
        if self.locking[room] ?? [] != locking { self.locking[room] = locking }
    }

    func setLook(_ look: TemplateLook?, in room: String) { if looks[room] != look { looks[room] = look } }

    /// How many of them, for who may change automations. `sharing`: the other rooms' locks it shows too, by their
    /// own room, whose rows are in this room's list as well (F53, S5).
    func count(in room: String, sharing: [String: Set<String>] = [:], role: AppRole = .current) -> Int {
        guard role == .setup else { return 0 }
        return (listed[room]?.count ?? 0) + sharing.reduce(0) { $0 + (locking[$1.key] ?? []).count { $0.isAbout(sharing[$0.roomID] ?? []) } }
    }

    /// The dismissed rows a room's list can bring back, those about other rooms' locks last (F53, S5).
    func dismissed(in room: String, sharing: [String: Set<String>]) -> [StandardPlan] {
        (dismissed[room] ?? []) + sharing.sorted { $0.key < $1.key }.flatMap { owner, locks in (dismissed[owner] ?? []).filter { $0.isAbout(locks) } }
    }

    /// The count on its card was tapped (F43, C4): the room opens at the first one, which stays closed.
    func showFirst(in room: String) {
        fold(room)
        showsFirst = room
    }

    func didShowFirst() { if showsFirst != nil { showsFirst = nil } }

    /// The fan rows waiting in one room, or in all of them, for who may change automations.
    func waiting(in room: String? = nil, role: AppRole = .current) -> [StandardPlan] {
        guard role == .setup else { return [] }
        return room.map { found[$0] ?? [] } ?? found.values.flatMap(\.self).sorted { ($0.roomName, $0.roomID, $0.title) < ($1.roomName, $1.roomID, $1.title) }
    }

    /// What a run found for a room's fans (W3, K16). One without usage this time keeps what was found
    /// before; one that isn't in the room any more goes.
    func keepFans(_ new: [String: FanUse], of fans: [String], in room: String) {
        change(room) { $0.fans = $0.fans.filter { fans.contains($0.key) }.merging(new) { _, new in new } }
    }

    /// Off this room's list, until it's brought back. A conversion's automation is left to the
    /// Home app, which is a lock (H11).
    func dismiss(_ plan: StandardPlan) {
        let room = plan.roomID
        guard writing[room] == nil else { return }
        // One asked for from the scene's row was never waiting, so it's only closed (F3b, R2).
        if plan.tweak.isAsked { return fold(room) }
        if opened[room] == plan.row { opened[room] = nil }
        change(room) { choices in
            // The added device types in it are each remembered, so they don't come back as a row of their own (F3.38, E8).
            choices.leftAlone.formUnion(plan.typeKeys())
            switch plan.row {
            case .convert(let id): choices.locks[id] = true
            case .lightsOff, .lightsOn, .fansOff, .goodMorning, .darkLights, .quietPurifier, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .splitLights, .lockUp: choices.dismissed.formUnion([plan.row.setsUp].compactMap(\.self))
            // Lights a scene or a hand leaves on are each remembered, so another one still can be asked about (F3k, L5).
            case .oneVacant:
                choices.leftAlone.formUnion(plan.lightKeys)
                if !plan.isAboutLights { choices.dismissed.insert(.vacant) }
            case .matchHours: choices.dismissedMatch = uses[room]?.usual
            case .startDay: choices.dismissedDay = usualMornings[room]?.time.minutes
            case .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .types: choices.leftAlone.formUnion(plan.askKeys)
            case .dayBreak, .sceneTime: break
            case .add: choices.dismissedDevices.formUnion(plan.keys)
            case .fansLonger, .fansBedtime, .lockTime: choices.dismissedHours.formUnion([plan.hoursKey].compactMap(\.self))
            }
        }
    }

    func bringBack(_ plan: StandardPlan) {
        guard writing[plan.roomID] == nil else { return }
        change(plan.roomID) { choices in
            switch plan.row {
            case .convert(let id):
                choices.locks[id] = false
                choices.ownLocks.remove(id)
            case .lightsOff, .lightsOn, .fansOff, .goodMorning, .darkLights, .quietPurifier, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .splitLights, .lockUp: choices.dismissed.subtract([plan.row.setsUp].compactMap(\.self))
            case .oneVacant:
                choices.leftAlone.subtract(plan.lightKeys)
                if !plan.isAboutLights { choices.dismissed.remove(.vacant) }
            case .matchHours: choices.dismissedMatch = nil
            case .startDay: choices.dismissedDay = nil
            case .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .types: choices.leftAlone.subtract(plan.askKeys)
            case .dayBreak, .sceneTime: break
            case .add: choices.dismissedDevices.subtract(plan.keys)
            case .fansLonger, .fansBedtime, .lockTime: choices.dismissedHours.subtract([plan.hoursKey].compactMap(\.self))
            }
        }
    }

    // MARK: Reset Suggestions (F3.31)

    /// The automations left to the Home app by dismissing their row. That's a lock too, so the ones someone locked
    /// themselves, which the ••• menu lists as dismissed as well, are told apart by `ownLocks`.
    private func leftToHome(in room: String) -> [String] {
        let own = choices(in: room).ownLocks
        return (dismissed[room] ?? []).compactMap { if case .convert(let id) = $0.row, !own.contains(id) { id } else { nil } }
    }

    /// The lock and garage rows waiting in a room whose time was picked by hand (F3.32, W4). `locks`: only those about these.
    private func pickedTimes(in room: String, about locks: Set<String>? = nil) -> [StandardRow] {
        (locking[room] ?? []).filter { plan in tweaks[room]?[plan.row]?.time != nil && locks.map { plan.isAbout($0) } != false }.map(\.row)
    }

    /// `sharing`: the other rooms' locks it shows too, by their own room, whose answers are kept there (F53, S5).
    func canReset(_ room: String, sharing: [String: Set<String>] = [:]) -> Bool {
        guard writing[room] == nil, sharing.keys.allSatisfy({ writing[$0] == nil }) else { return false }
        return choices(in: room).hasAnswers || !leftToHome(in: room).isEmpty || !pickedTimes(in: room).isEmpty
            || sharing.contains { owner, locks in dismissed[owner]?.contains { $0.isAbout(locks) } == true || !pickedTimes(in: owner, about: locks).isEmpty }
    }

    /// Everything dismissed, left out or set to another value in this room is suggested again. Only what this app
    /// remembers changes, never an automation. The bedroom chosen for every lock in the home stays (F3.32, L3).
    func reset(_ room: String, sharing: [String: Set<String>] = [:]) {
        guard canReset(room, sharing: sharing) else { return }
        for (owner, locks) in sharing { resetLocks(locks, of: owner) }
        let left = leftToHome(in: room)
        fold(room)
        tweaks[room] = nil
        change(room) { choices in
            choices.forgetAnswers()
            for id in left { choices.locks[id] = false }
        }
        // Those someone locked themselves are still there.
        setDismissed((dismissed[room] ?? []).filter { if case .convert(let id) = $0.row { !left.contains(id) } else { false } }, in: room)
    }

    /// The rows about another room's locks, which are one row in every room that shows them (F53, S5). That room's
    /// other answers stay.
    private func resetLocks(_ locks: Set<String>, of owner: String) {
        let back = (dismissed[owner] ?? []).filter { $0.isAbout(locks) }
        let rows = Set((back + (locking[owner] ?? []).filter { $0.isAbout(locks) }).map(\.row))
        if let row = opened[owner], rows.contains(row) { fold(owner) }
        for row in rows { forgetTweaks(row, in: owner) }
        for plan in back { bringBack(plan) }
        setDismissed((dismissed[owner] ?? []).filter { !rows.contains($0.row) }, in: owner)
    }

    func setDismissed(_ plans: [StandardPlan], in room: String) {
        if dismissed[room] ?? [] != plans { dismissed[room] = plans }
    }

    func setLocked(_ locked: Bool, _ automationID: String, in room: String) {
        guard writing[room] == nil else { return }
        change(room) { choices in
            choices.locks[automationID] = locked
            if locked { choices.ownLocks.insert(automationID) } else { choices.ownLocks.remove(automationID) }
        }
    }

    func tweak(_ row: StandardRow, in room: String, _ change: (inout StandardTweak) -> Void) {
        guard writing[room] == nil else { return }
        var tweak = tweaks[room]?[row] ?? StandardTweak()
        change(&tweak)
        tweaks[room, default: [:]][row] = tweak
        // What a light is for is kept right away, whether or not the row is added (F3g, N3).
        if !tweak.roles.isEmpty, !tweak.roles.allSatisfy({ choices(in: room).lightRoles[$0] == $1 }) { self.change(room) { $0.lightRoles.merge(tweak.roles) { $1 } } }
    }

    /// What a light is for, picked in its own popover (F41, U8); nil goes back to Automatic. The same
    /// choice as the split row's, which an open row takes over too.
    func setLightRole(_ role: LightRole?, of light: String, in room: String) { setLightRole(role, of: [light], in: room) }

    /// The same for all of a group's lights at once, from Home Usage (F42, A3).
    func setLightRole(_ role: LightRole?, of lights: [String], in room: String) {
        for light in lights where tweaks[room]?[.splitLights]?.roles[light] != nil { tweaks[room]?[.splitLights]?.roles[light] = nil }
        change(room) { choices in for light in lights { choices.lightRoles[light] = role } }
    }

    func forgetTweaks(_ row: StandardRow, in room: String) { tweaks[room]?[row] = nil }

    // MARK: Which devices are known (H12, H15)

    /// What turns up this soon after the first look was there already, and the home was only still
    /// loading.
    static let settling: TimeInterval = 600

    /// Notes the devices of a room at its first look, and later the new ones its automations set
    /// already. Only from a home that has loaded, never from an empty room.
    func note(_ standard: StandardRoom, access: HomeAccess, isLoaded: Bool, now: Date = .now) {
        let room = standard.room, devices = StandardRoom.deviceIDs(room)
        guard access == .ready, isLoaded, !room.lights.isEmpty, !devices.isEmpty else { return }
        change(room.id) { choices in
            // Until the bedtimes are read it isn't known (F3k, L2).
            if standard.night != .unknown { choices.nightLights = standard.foundNightLights }
            guard let known = choices.known, let since = choices.knownSince else {
                (choices.known, choices.knownSince) = (devices, now)
                return
            }
            if (0..<Self.settling).contains(now.timeIntervalSince(since)) { choices.known = known.union(devices) }
            choices.handled.formUnion(standard.settled)
        }
    }

    // MARK: Deleting an automation (F3b, R14 to R16)

    /// Takes it out of the home, with a scene this app made only for it if the question said so. What else is kept about it
    /// here goes once it's gone; nil then. Otherwise why it's still there.
    func delete(_ deletion: AutomationDeletion, of room: RoomSnapshot, in home: any HomeStore, actionSetID: String?, role: AppRole = .current,
                suggestions: SuggestionStore, icons: AutomationIcons = .shared, forgetPaused: (String) -> Void) async -> String? {
        guard role == .setup, writing[room.id] == nil, suggestions.beginStep([deletion.id]) else { return String(localized: "Something else is being changed. Try again in a moment.") }
        defer { suggestions.endStep() }
        finishPlain(in: room.id)
        let automation = room.automations.first { $0.id == deletion.id }, group = automation?.group
        let result = deletion.takesScene ? await home.removeAutomation(triggerID: deletion.id, actionSetID: actionSetID) : await home.removeAutomationOnly(triggerID: deletion.id)
        // HomeKit can say no and have done it.
        let isThere = home.homeAutomations()?.automations.contains { $0.id == deletion.id }
        if case .failed(let why) = result, isThere != false { return why }
        if isThere == true { return String(localized: "It’s still in the home. Try again, or delete it in the Home app.") }
        forgetPaused(deletion.id)
        icons.set(nil, for: deletion.id)
        for id in rooms.keys {
            change(id) { choices in
                choices.locks[deletion.id] = nil
                choices.ownLocks.remove(deletion.id)
                choices.standard[deletion.id] = nil
                choices.lockTimes[deletion.id] = nil
            }
        }
        suggestions.forget(automations: [deletion.id])
        // Undo of an earlier step would look for it.
        for room in results.keys { results[room]?.removeAll { $0.undo?.ids.contains(deletion.id) == true } }
        if case .removed(let scene?) = result {
            add(StandardResult(group: group, locks: automation?.draft?.steps.filter { $0.secured != nil }.map(\.channelID) ?? [], state: .left, lines: [String(localized: "\(deletion.name) was deleted, but its scene \(scene) stayed. Remove it in the Home app.")]), in: room.id)
        }
        revision += 1
        return nil
    }

    // MARK: What the last ones came to (H7)

    func add(_ result: StandardResult, in room: String) { results[room, default: []].append(result) }

    func replace(_ result: StandardResult, in room: String) {
        guard let index = results[room]?.firstIndex(where: { $0.id == result.id }) else { return add(result, in: room) }
        results[room]?[index] = result
    }

    /// Its × was tapped.
    func finish(_ id: UUID, in room: String) {
        guard writing[room] == nil else { return }
        results[room]?.removeAll { $0.id == id }
        // The one kept from before a launch is that one.
        change(room) { $0.unfinished = nil }
    }

    /// Something else changed, or the room was left: the plain lines go, and their Undo.
    func finishPlain(in room: String) {
        guard results[room]?.isEmpty == false else { return }
        results[room]?.removeAll { $0.isPlain }
    }

    /// It's being tried again.
    func forgetRefusal(of row: StandardRow, in room: String) {
        guard results[room]?.isEmpty == false else { return }
        results[room]?.removeAll { $0.row == row && $0.state == .unchanged }
    }

    func leave(_ room: String) {
        guard writing[room] == nil else { return }
        fold(room)
        scrollsTo[room] = nil
        if showsFirst == room { showsFirst = nil }
        finishPlain(in: room)
    }

    /// The same for another room whose lock was in this one's list too (F53), unless that room is about to be shown.
    func leaveShared(_ room: String) {
        guard scrollsTo[room] == nil, showsFirst != room else { return }
        leave(room)
    }

    private func save() {
        guard let file else { return }
        do {
            var folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(rooms).write(to: file, options: .atomic)
        } catch {
            Log.debug("standard set: couldn't save")
        }
    }
}
