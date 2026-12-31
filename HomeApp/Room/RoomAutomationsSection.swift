import SwiftData
import SwiftUI

/// The room's Automations (12, A3; 30; 34): "Automations" (Pause All is in the room's ••• menu),
/// then the automations grouped by what starts them, each group its own card, each row with its
/// icon, what it does in short bullets (F3.29) and its Play, Pause and Stop; paused and stopped rows are
/// grayed. Tapping a row opens it in place as the editor, one at a time; while one
/// is open the others fold to one line (option B). A new draft (Build, or blank)
/// opens at the end, after the groups, marked Draft. Each row carries its `AutomationList.RowID`
/// so the screen can scroll the open one into view.
///
/// A lock another room shows too (F53) has its rows and automations in both lists. They're the lock's own
/// room's, so everything here about one goes through that room's `LockOwner`.
struct RoomAutomationsSection: View {
    let room: RoomSnapshot
    let store: any HomeStore
    let existing: RoomLights?
    let summaries: [AutomationSummary]
    let vocabulary: AutomationVocabulary
    let builder: AutomationBuilder
    let choice: AutomationModelChoice
    /// The automations the open draft overlaps, marked in the list.
    var overlapping: Set<String> = []
    /// The other rooms whose locks this one shows too (F53).
    var owners: [LockOwner] = []
    let open: (RoomAutomation) -> Void

    @Environment(\.modelContext) private var context
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    /// Its room's bedtime scene, for its fans (W3, K18).
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    /// Every room's record: an automation listed in several rooms shows its own pause in each (34).
    @Query private var allSaved: [RoomLights]
    /// A tap that would close the open row while it has unsaved work, waiting on the dialog.
    @State private var pending: Pending?

    @ScaledMetric private var iconScale = 1.0

    /// What a tap meant while another row was open.
    private enum Pending {
        /// On which side of the day's breaks (F3f, X9).
        case open(RoomAutomation, side: Int = 0)
        /// The editor there is, with a suggestion's change filled in (P4, T2).
        case fill(RoomAutomation, AutomationDraft)
        case show(AutomationDraft)
        /// A suggestion's change to the automation that's open, which closes first.
        case write(() -> Void)
        case collapse
        /// A new one at the time that was held on the timeline: built from these words, or blank (F3.29, T11).
        case new(AutomationDraft.Start, words: String?)
    }

    /// Rows don't open or close while a save or a Build runs. Play, Pause and Stop still work, but
    /// not on the automation a suggestion's card is writing.
    private var rowsLocked: Bool { builder.saving || builder.phase == .building || suggestions?.isWritingHome == true }

    /// The side of the day's breaks its open row is on, where the same automation is on both (F3f, X9).
    @State private var openSide = 0

    // MARK: The standard set (W2a): purple rows in their groups

    private let standard = StandardSetStore.shared
    /// The room as the rows see it, read when something they go by changes; nil where there are none (G1).
    @State private var standardRoom: StandardRoom?
    @State private var plans: [StandardPlan] = []
    /// Why a vacant automation's purifier can't be on Auto, by automation (F3d, P3).
    @State private var whyNotAuto: [String: String] = [:]
    /// The stopped automations that a standard one does all of now (H4).
    @State private var replaced: [String: StandardKind] = [:]
    /// Those left to the Home app, which get Change in Home (H11).
    @State private var leftToHome: Set<String> = []

    /// What the rows go by, and what's changed on an open one: this room's, then the owners'.
    private struct RowsKey: Equatable {
        var rooms: [StandardKey?]
        var tweaks: [[StandardRow: StandardTweak]]
        var locks: [Set<String>]
    }

    private var standardKey: RowsKey {
        let all = [here] + owners
        return RowsKey(rooms: all.map(key), tweaks: all.map { standard.tweaks[$0.id] ?? [:] }, locks: all.map(\.locks))
    }

    private func key(_ owner: LockOwner) -> StandardKey? {
        StandardKey.make(owner.room, store: owner.store, existing: owner.existing, allSaved: allSaved, bedtimes: usage?.knownBedtimes, suggestions: suggestions, place: place,
                         today: Calendar.current.startOfDay(for: .now))
    }

    private func readStandard() -> StandardRoom? { readStandard(here) }
    private func readStandard(_ owner: LockOwner) -> StandardRoom? { standard.read(owner.store, bedtimes: usage?.knownBedtimes, place: place, in: context) }

    /// Unless it's read only for its locks, which is no reason to suggest or mark anything else there (F3.32, W3).
    private var fullRoom: StandardRoom? { standardRoom?.full }

    // MARK: Another room's locks (F53, S5)

    /// The owners' rows about the locks shown here, and those rooms as the rows see them.
    @State private var lockPlans: [StandardPlan] = []
    @State private var lockRooms: [String: StandardRoom] = [:]

    private var here: LockOwner { LockOwner(room: room, store: store, existing: existing, vocabulary: vocabulary) }
    /// This room's rows, then the owners'.
    private var allPlans: [StandardPlan] { plans + lockPlans }
    /// This room's automations, then the owners' that lock up a lock shown here. Each is there once.
    private var automations: [RoomAutomation] { room.automations + borrowed }

    private var borrowed: [RoomAutomation] {
        guard !owners.isEmpty else { return [] }
        var seen = Set(room.automations.map(\.id))
        return owners.flatMap { owner in
            let known = standard.choices(in: owner.id).standard
            return owner.room.automations.filter { automation in
                automation.draft?.steps.contains { owner.locks.contains($0.channelID) } == true
                    && StandardKind.of(automation.id, automation.draft, in: owner.room.name, known: known)?.lockUp != nil && seen.insert(automation.id).inserted
            }
        }
    }

    /// The room it's in: this one, unless only an owner has it.
    private func owner(of room: String) -> LockOwner { owners.first { $0.id == room } ?? here }
    private func owner(of automation: RoomAutomation) -> LockOwner {
        guard !owners.isEmpty, !room.automations.contains(where: { $0.id == automation.id }) else { return here }
        return owners.first { $0.room.automations.contains { $0.id == automation.id } } ?? here
    }
    private func owner(of result: StandardResult) -> LockOwner { owners.first { standard.results[$0.id]?.contains { $0.id == result.id } == true } ?? here }

    /// Folds the open row in each of them but one.
    private func fold(except room: String? = nil) { for owner in [here] + owners where owner.id != room { standard.fold(owner.id) } }

    // MARK: A bedroom's day (F3a)

    /// The room along its day, for every role; nil where it isn't a bedroom (T1).
    @State private var day: BedroomDay?
    /// What each automation is for (F3g, S11).
    @State private var parts = RoomParts()
    /// The Good Morning scene that's run by hand, and any the room has, by ID (F3b, R1).
    @State private var handScene: String?
    @State private var morningScene: String?
    /// The other scenes nothing runs, at their usual time or under Available Scenes (F3.17).
    @State private var handScenes: [HandScene] = []
    /// It has a day and no bedtime (F3g, S1).
    /// Those in their device's popover instead (F3c, N7).
    @State private var elsewhere: Set<String> = []
    /// What starts those that a device does, by automation (F3.29, T18).
    @State private var startNames: [String: String] = [:]
    /// What's said while the room's bedtime isn't known, and when its scene is usually run (F3c, N5, N6).
    @State private var notice: BedtimeNotice?
    @State private var usualNight: BedroomNight?
    @State private var noticePage: RoomScenesPopover.Page = .list
    @State private var showsNoticeScene = false
    /// The scene whose row its page is open from (F3.34).
    @State private var shownScene: String?
    /// The editor that page asked for, opened once it has closed (29).
    @State private var askedScene: SceneEditorModel?
    @State private var sceneEditor: SceneEditorModel?
    /// The automation being deleted, and why the last one wasn't (F3b, R16).
    @State private var deleting: String?
    @State private var notDeleted: (id: String, why: String)?
    /// Goes up when the date does, for its sunrise and sunset.
    @State private var dayChanges = 0

    private struct DayKey: Equatable {
        var automations: [RoomAutomation]
        var sensors: [String]
        var bedtimes: UsageBedtimes?
        var known: [String: StandardKind]
        var pauses: [AutomationPauses]
        var isLoaded: Bool
        var revision: Int
        var dayChanges: Int
        var scenes: [String]
        var usualMorning: BedroomMorning?
        var use: RoomDayUse?
        var choices: RoomChoices
        var saved: SavedState
        var isDismissed: Bool
        var breaks: [StandardBreak]
        var hiddenScenes: Set<String>
        var handRuns: [String: HandSceneRuns]?
        /// So the days it says agree with the runs it lists.
        var lastRuns: [Date?]
        /// Another room's automation can be the one that runs a scene here.
        var triggers: Set<String>?
    }

    private var dayKey: DayKey {
        DayKey(automations: automations, sensors: room.sensors.map { "\($0.id) \($0.kind)" }, bedtimes: usage?.knownBedtimes,
               known: standard.choices(in: room.id).standard, pauses: allSaved.map { RoomLightsEditing.pauses(of: $0) },
               isLoaded: store.access == .ready && store.triggerIDs != nil, revision: standard.revision, dayChanges: dayChanges,
               scenes: (room.scenes + room.automationScenes).map { "\($0.id) \($0.name)" }, usualMorning: standard.usualMornings[room.id], use: standard.uses[room.id],
               choices: RoomLightsEditing.choices(of: existing), saved: RoomLightsEditing.state(of: existing),
               isDismissed: standard.choices(in: room.id).dismissedBedtime, breaks: standard.choices(in: room.id).breaks,
               hiddenScenes: standard.choices(in: room.id).hiddenScenes, handRuns: standard.handRuns[room.id], lastRuns: room.scenes.map(\.lastRun), triggers: store.triggerIDs)
    }

    private func workOutDay() {
        let now = StandardRoom.sensesPeople(room) ? store.homeAutomations() : nil, canHaveDay = StandardRoom.canHaveDay(room, in: now, usage?.knownBedtimes)
        parts = .now(room, usage, home: canHaveDay ? now : nil)
        guard canHaveDay, let bedtimes = usage?.knownBedtimes, let home = now?.marking(allSaved.map { RoomLightsEditing.pauses(of: $0) }) else {
            (day, handScene, morningScene, elsewhere, notice) = (nil, nil, nil, [], nil)
            (handScenes, startNames) = ([], [:])
            return
        }
        let isLoaded = store.access == .ready && store.triggerIDs != nil
        notice = isLoaded ? BedtimeNotice.of(room, in: home, bedtimes, isDismissed: standard.choices(in: room.id).dismissedBedtime, role: .current) : nil
        let listed = DeviceAutomations.inPopovers(of: room, choices: RoomLightsEditing.choices(of: existing), saved: RoomLightsEditing.state(of: existing))
        let key = UsageID.room(room.name)
        var room = StandardRoom(room: room, home: home, lights: [], vocabulary: vocabulary, choices: standard.choices(in: room.id), night: RoomNight.of(room, in: home, bedtimes),
                                usualMorning: standard.usualMornings[room.id], bedtimeKey: bedtimes.scene(in: key), morningKey: bedtimes.morning(in: key))
        room.use = standard.uses[room.room.id]
        room.templates = standard.templates.now
        #if DEBUG
        if SampleStandardSet.state != nil { room.usesTemplate = false }
        #endif
        let runs = standard.handRuns[room.room.id]
        let borrowed = borrowed
        // Until the runs are read once nobody knows where they go.
        handScenes = room.handScenes
        day = room.day(sun: room.hasDay ? sun : nil, scenes: handScenes.compactMap { scene in runs?[scene.id]?.usual.map { (scene.id, $0) } })?.adding(borrowed)
        // A shared room's Good Morning scene is one of its scenes, no part of its day (F3g).
        handScene = room.isBedroom ? room.handScene(room.items)?.id : nil
        morningScene = room.isBedroom ? room.morningScene?.id : nil
        elsewhere = room.elsewhere(listed)
        let devices = Set(day?.stops(in: .devices).flatMap(\.automations).map(\.id) ?? [])
        startNames = Dictionary(home.automations.filter { devices.contains($0.id) }.compactMap { one in DeviceStarts.text(one, in: home).map { (one.id, $0) } }) { first, _ in first }
    }

    /// One of those is on the timeline all the same while it's open, or has something under it.
    private var keptHere: Set<String> {
        let under = room.automations.map(\.id).filter { id in
            overlapping.contains(id) || !results(under: id).isEmpty || plans.contains { $0.under == id }
                || shownSuggestions.contains { AutomationList.place(of: $0, room.automations) == .under(id) }
        }
        return Set(under + [builder.draft?.triggerID, deleting, notDeleted?.id].compactMap(\.self))
    }

    /// When the tagged bedtime scene is usually run, read while it has no time (F3c, N6).
    private struct NightKey: Equatable {
        var scene: String
        var name: String
        var revision: Int?
        var names: Int?
        var dayChanges: Int
    }

    private var nightKey: NightKey? {
        guard let notice, notice.isTagged else { return nil }
        return NightKey(scene: notice.scene.id, name: notice.scene.name, revision: usage?.revision, names: usage?.namesRevision, dayChanges: dayChanges)
    }

    private func noticeLine(_ notice: BedtimeNotice) -> some View {
        BedtimeNoticeLine(notice: notice, usual: notice.isTagged ? usualNight : nil) {
            noticePage = .scene(notice.scene.id)
            showsNoticeScene = true
        } use: { night in
            withAnimation(.snappy) { usage?.setBedtimeTime(night.time, in: UsageID.room(room.name)) }
        } dismiss: {
            withAnimation(.snappy) { standard.change(room.id) { $0.dismissedBedtime = true } }
        }
        .popover(isPresented: $showsNoticeScene) { scenesPopover { showsNoticeScene = false } }
    }

    /// The scene selector's pages, from the bedtime notice or a scene's row (F3.34).
    private func scenesPopover(close: @escaping () -> Void) -> some View {
        RoomScenesPopover(room: room, store: store, isVacuum: { RoomLightsEditing.choices(of: existing).isVacuum($0) }, shownID: nil, page: $noticePage, close: close,
                          edit: { request throws(SceneEditorModel.Unavailable) in
            askedScene = try .open(request, store: store, vocabulary: vocabulary, room: room, usage: usage)
            close()
        })
        .popoverContent(width: 320, fitsHeight: false)
        .onDisappear {
            if let askedScene { sceneEditor = askedScene }
            askedScene = nil
        }
    }

    private func showScene(_ id: String) {
        noticePage = .scene(id)
        shownScene = id
    }

    /// Its page can take its row away, as Bedtime Scene does, and shouldn't come back with it.
    private func forgetScene(_ id: String) { if shownScene == id { shownScene = nil } }

    private func isShown(_ id: String) -> Binding<Bool> {
        Binding(get: { shownScene == id }, set: { if !$0, shownScene == id { shownScene = nil } })
    }

    /// Today's, at the place Home Usage saved. It's never asked for here (T4).
    private var sun: BedroomDay.Sun? { StandardRoom.sun(store, place) }

    /// When the first light came on in the last week, for the time Good Morning starts at (T7).
    private struct MorningKey: Equatable {
        var lights: [SuggestionLight]
        var revision: Int?
    }

    private var morningKey: MorningKey? {
        guard AppRole.current == .setup, let fullRoom, fullRoom.isBedroom, fullRoom.mornings(fullRoom.items).isEmpty else { return nil }
        return MorningKey(lights: fullRoom.lights, revision: usage?.revision)
    }

    /// When the Good Morning scene is usually run, read once a visit and when more is recorded (F3b, R3).
    private struct UsualKey: Equatable {
        var scene: String
        var name: String
        var revision: Int?
        var names: Int?
        var dayChanges: Int
    }

    private var usualKey: UsualKey? {
        morningScene.map { id in UsualKey(scene: id, name: room.scenes.first { $0.id == id }?.name ?? "", revision: usage?.revision, names: usage?.namesRevision, dayChanges: dayChanges) }
    }

    /// When the scenes run by hand ran, the same way (F3.17, H2).
    private struct HandKey: Equatable {
        var scenes: [HandScene]
        var revision: Int?
        var names: Int?
        var dayChanges: Int
    }

    private var handKey: HandKey? {
        handScenes.isEmpty ? nil : HandKey(scenes: handScenes, revision: usage?.revision, names: usage?.namesRevision, dayChanges: dayChanges)
    }

    /// When a room with a day is usually in use, read once a visit and when more is recorded (F3g, S4). The
    /// times are for everyone; what its lights did is only for the rows, and all a bedroom uses (F3k).
    private struct UseKey: Equatable {
        var request: RoomUseRequest
        var place: HomeUsagePlace?
        var revision: Int?
        var dayChanges: Int
    }

    private var useKey: UseKey? {
        // A bedroom only needs it for its rows (F3k), and a room without a day for whether its sensor works (F46).
        guard usage != nil, day.map({ $0.bedtime == nil }) == true || fullRoom.map({ $0.night != .unknown }) == true else { return nil }
        return UseKey(request: RoomUseRequest(room, fullRoom), place: place, revision: usage?.revision, dayChanges: dayChanges)
    }

    private var place: HomeUsagePlace? { StandardRoom.place(store) }

    private func workOutRows() {
        // Midway through a write the home is neither as it was nor as it will be.
        guard ([here] + owners).allSatisfy({ standard.writing[$0.id] == nil }) else { return }
        /// The room and its rows, which the card on Rooms counts.
        func look(_ owner: LockOwner) -> (room: StandardRoom?, plans: [StandardPlan]) {
            let now = key(owner) == nil ? nil : standard.look(owner.store, bedtimes: usage?.knownBedtimes, place: place, in: context)
            let tweaks = standard.tweaks[owner.id] ?? [:], plans = now?.rows(tweaks) ?? []
            // As they are without what's changed on an open one.
            standard.setRows(tweaks.isEmpty ? plans : now?.rows() ?? [], in: owner.id)
            standard.setDismissed(now?.dismissedRows() ?? [], in: owner.id)
            return (now, plans)
        }
        (lockPlans, lockRooms) = ([], [:])
        for owner in owners {
            let (now, plans) = look(owner)
            lockRooms[owner.id] = now
            lockPlans += plans.filter { $0.isAbout(owner.locks) }
        }
        (standardRoom, plans) = look(here)
        let now = fullRoom, items = now?.items ?? []
        whyNotAuto = now?.whyNotAuto(plans) ?? [:]
        replaced = Dictionary(items.compactMap { item in now?.replacement(for: item, items).map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
        leftToHome = Set(items.filter { now?.isLeftToHome($0) == true }.map(\.id))
        suggestions?.setCovered(now?.covered(roomSuggestions) ?? [], in: room.id)
    }

    /// The one that's open. All are folded while the editor is.
    private func openRow(in room: String) -> StandardRow? { builder.draft != nil || builder.phase == .building ? nil : standard.opened[room] }

    /// One purple row, or opened in place (H5).
    @ViewBuilder private func purple(_ plan: StandardPlan) -> some View {
        let id = plan.roomID == room.id ? AutomationList.RowID.standard(plan.row) : .shared(plan.roomID, plan.row)
        purpleRow(plan)
            .id(id)
            .preference(key: WaitingRowsKey.self, value: plan.tweak.isAsked ? [] : [id])
    }

    @ViewBuilder private func purpleRow(_ plan: StandardPlan) -> some View {
        let isWriting = standard.writing[plan.roomID] == plan.row
        if plan.row == openRow(in: plan.roomID) {
            StandardRowCard(plan: plan, vocabulary: owner(of: plan.roomID).vocabulary, isWriting: isWriting, canWrite: suggestions?.isBusy == false && !rowsLocked,
                            tweak: { standard.tweak(plan.row, in: plan.roomID, $0) }, make: { make(plan) },
                            fold: { withAnimation(.snappy) { standard.fold(plan.roomID) } }, dismiss: { dismiss(plan) },
                            editScene: { request throws(SceneEditorModel.Unavailable) in
                                sceneEditor = try .open(request, store: store, vocabulary: vocabulary, room: room, usage: usage)
                            })
        } else {
            PurpleRow(title: plan.title, detail: plan.lockDetail(isOnTimeline: day != nil), about: about(plan), isEnabled: !rowsLocked, canAdd: suggestions?.isBusy == false,
                      addsNow: plan.addsAsShown, isAdding: isWriting) {
                let open = {
                    withAnimation(.snappy) {
                        suggestions?.opened = nil
                        fold(except: plan.roomID)
                        standard.open(plan.row, in: plan.roomID)
                    }
                }
                // The editor closes first, and asks if there's work in it.
                if builder.draft == nil { open() } else { request(.write(open)) }
            } add: {
                if builder.draft == nil { add(plan) } else { request(.write { add(plan) }) }
            } dismiss: {
                dismiss(plan)
            }
        }
    }

    /// The convert rows all have the same title, so VoiceOver adds whose it is.
    private func about(_ plan: StandardPlan) -> String? { if case .convert = plan.row { plan.changes.first?.name } else { plan.leftOn } }

    /// Something else is being changed, so the line after the last one goes (H7).
    private func finishPlain() {
        for owner in [here] + owners { standard.finishPlain(in: owner.id) }
        suggestions?.finishPlain(in: room.id)
    }

    private func dismiss(_ plan: StandardPlan) {
        withAnimation(.snappy) {
            finishPlain()
            standard.dismiss(plan)
            // It's locked now, so nothing suggests changing it (H11).
            if case .convert(let id) = plan.row { suggestions?.forget(automations: [id]) }
        }
    }

    // MARK: What a row came to (H7)

    private var results: [StandardResult] {
        (standardRoom == nil ? [] : standard.results[room.id] ?? []) + owners.flatMap { owner in (standard.results[owner.id] ?? []).filter { !owner.locks.isDisjoint(with: $0.locks) } }
    }

    /// Those under this automation.
    private func results(under id: String) -> [StandardResult] { results.filter { $0.under == id } }

    /// Those for this group with no automation listed to be under; with nil, those with no group.
    private func results(endOf group: RoomAutomation.Group?) -> [StandardResult] {
        results.filter { result in result.group == group && !result.isUnderOne(of: automations) }
    }

    private func line(_ result: StandardResult) -> some View {
        let room = owner(of: result).id
        // The open editor would save over it.
        let undo = {
            let undo = { undoRow(result) }
            if let id = builder.draft?.triggerID, result.undo?.ids.contains(id) == true { request(.write(undo)) } else if !rowsLocked { undo() }
        }
        return ChangeLine(title: result.title, lines: result.lines, isCareful: result.isCareful,
                          isWriting: standard.writing[room] != nil && standard.writing[room] == result.row,
                          canWrite: suggestions?.isBusy == false && !rowsLocked, undo: result.undo == nil ? nil : undo,
                          dismiss: result.isPlain ? nil : { withAnimation(.snappy) { standard.finish(result.id, in: room) } })
    }

    private func make(_ plan: StandardPlan) {
        guard let suggestions, !rowsLocked else { return }
        finishPlain()
        let owner = owner(of: plan.roomID)
        Task { await standard.make(plan, in: owner.store, suggestions: suggestions, read: { readStandard(owner) }, record: record) {
            RoomLightsEditing.forgetPaused($0, existing: owner.existing, in: context)
        } }
    }

    /// Add on the folded row (W3): what `make` does, or the row opened for what to know first.
    private func add(_ plan: StandardPlan) {
        guard let suggestions, !rowsLocked else { return }
        let owner = owner(of: plan.roomID)
        // The row opens instead where there's something to know first, and only one is open.
        if !plan.addsNow(in: owner.store) { fold(except: plan.roomID) }
        Task { await standard.add(plan, in: owner.store, suggestions: suggestions, read: { readStandard(owner) }, record: record) {
            RoomLightsEditing.forgetPaused($0, existing: owner.existing, in: context)
        } }
    }

    private func undoRow(_ result: StandardResult) {
        guard let suggestions else { return }
        let owner = owner(of: result)
        Task { await standard.undo(result.id, of: owner.id, in: owner.store, suggestions: suggestions, read: { readStandard(owner) }, record: record) }
    }

    /// As the builder notes the actions it made (M1).
    private func record(_ triggerID: String, _ actionSetID: String) {
        AutomationSummaries.store(nil, fingerprint: nil, actionSetID: actionSetID, for: triggerID, in: context)
    }

    /// The room it's in, as the rows see it. In a room with only a lock, just for one that locks up (F3.32, W4).
    private func rowsRoom(_ automation: RoomAutomation) -> StandardRoom? {
        let owner = owner(of: automation), read = owner.id == room.id ? standardRoom : lockRooms[owner.id]
        return read.flatMap { $0.isOnlyLocks && !$0.isOutside && kind(automation)?.lockUp == nil ? nil : $0 }
    }

    private func lock(_ automation: RoomAutomation) -> StandardLock? { rowsRoom(automation)?.lock(automation) }

    private func setLocked(_ locked: Bool, _ automation: RoomAutomation) {
        withAnimation(.snappy) {
            finishPlain()
            standard.setLocked(locked, automation.id, in: owner(of: automation).id)
            // Nothing suggests changing it now, the cards there are included (G6).
            if locked { suggestions?.forget(automations: [automation.id]) }
        }
    }

    /// The lock in a row's touch and hold menu (G8).
    @ViewBuilder private func lockMenu(_ automation: RoomAutomation) -> some View {
        switch lock(automation) {
        case .fixed(let why)?:
            Section(why) { Button("Locked", systemImage: "lock.fill") {}.disabled(true) }
        case .locked?:
            Button("Unlock", systemImage: "lock.open") { setLocked(false, automation) }.disabled(rowsLocked)
        case .unlocked?:
            Button("Lock", systemImage: "lock") { setLocked(true, automation) }.disabled(rowsLocked)
        case nil:
            EmptyView()
        }
    }

    private func lockRow(_ automation: RoomAutomation) -> AutomationLockRow? {
        lock(automation).map { lock in
            AutomationLockRow(lock: lock, isHomeMade: rowsRoom(automation)?.home.automations.first { $0.id == automation.id }?.hasHomeActions == true,
                              isEnabled: !rowsLocked) { setLocked($0, automation) }
        }
    }

    // MARK: Delete Automation (F3b, R14 to R16)

    private func deleteRow(_ automation: RoomAutomation) -> DeleteAutomationRow? {
        guard AppRole.current == .setup, suggestions != nil else { return nil }
        return DeleteAutomationRow(deletion: { deletion(automation) }, isEnabled: !rowsLocked && suggestions?.isBusy == false && standard.writing[owner(of: automation).id] == nil,
                                   isDeleting: deleting == automation.id, failure: notDeleted.flatMap { $0.id == automation.id ? $0.why : nil }, delete: delete)
    }

    private func deletion(_ automation: RoomAutomation) -> AutomationDeletion {
        AutomationDeletion(automation, in: owner(of: automation).room, home: store.homeAutomations()?.marking(allSaved.map { RoomLightsEditing.pauses(of: $0) }),
                           bedtimes: day == nil ? nil : usage?.knownBedtimes)
    }

    private func delete(_ deletion: AutomationDeletion) {
        guard let suggestions, !rowsLocked, deleting == nil else { return }
        (deleting, notDeleted) = (deletion.id, nil)
        let actionSetID = summaries.first { $0.triggerID == deletion.id }?.actionSetID
        let owner = automations.first { $0.id == deletion.id }.map { self.owner(of: $0) } ?? here
        Task {
            let why = await standard.delete(deletion, of: owner.room, in: owner.store, actionSetID: actionSetID?.isEmpty == false ? actionSetID : nil, suggestions: suggestions) {
                RoomLightsEditing.forgetPaused($0, existing: owner.existing, in: context)
            }
            deleting = nil
            withAnimation(.snappy) {
                if let why { notDeleted = (deletion.id, why) } else if builder.draft?.triggerID == deletion.id { builder.discard() }
            }
        }
    }

    // MARK: A break in the day (F3f)

    @State private var hold: BedroomHold?
    /// What New Automation asked for, done once it has closed, since that can ask something first (F3.29, T11).
    @State private var asked: (start: AutomationDraft.Start, words: String?)?
    /// The break whose popover is open, and why the last Play or Stop of one did nothing.
    @State private var openBreak: String?
    @State private var breakFailure: (id: String, lines: [String])?

    private var canWriteBreak: Bool { !rowsLocked && suggestions?.isBusy == false && standard.writing[room.id] == nil }

    private func breakEditor(_ old: StandardRoom.DayBreak?, from: TimeOfDay, to: TimeOfDay) -> some View {
        BreakEditor(old: old, from: from, to: to, choices: fullRoom?.breakChoices(for: old?.value) ?? [], useTwo: old.flatMap { fullRoom?.useTwo($0) }, plan: { fullRoom?.breakPlan($0) },
                    save: { await saveBreak($0).lines }, close: { (hold, openBreak) = (nil, nil) })
    }

    /// What a hold on the timeline opens (F3.29, T9).
    private func holdEditor(_ hold: BedroomHold, _ pauses: [StandardBreak]) -> some View {
        let new = fullRoom?.wakingHours.map { StandardBreak.new(at: hold.minute, day: $0, besides: pauses) }
        #if DEBUG
        let startsOnBreak = SampleBedroom.state == .addBreak
        #else
        let startsOnBreak = false
        #endif
        func ask(_ words: String?) { (asked, self.hold) = ((hold.start, words), nil) }
        return NewAutomationPopover(start: SuggestionText.start(hold.start, vocabulary), isEnabled: !rowsLocked, startsOnBreak: startsOnBreak, startBlank: { ask(nil) }, build: { ask($0) },
                                    breakEditor: new.map { breakEditor(nil, from: $0.from, to: $0.to) })
            .popoverContent(width: 340, fitsHeight: false)
            .onDisappear {
                if let asked { request(.new(asked.start, words: asked.words)) }
                asked = nil
            }
    }

    private func breakCard(_ pause: StandardRoom.DayBreak) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            BreakCard(pause: pause, isWriting: standard.writing[room.id]?.edit?.old?.id == pause.id, isEnabled: canWriteBreak,
                      open: fullRoom?.isBedroom == true ? { openBreak = pause.id } : nil,
                      play: { change(pause, isOn: true) }, stop: { change(pause, isOn: false) })
                .popover(isPresented: Binding(get: { openBreak == pause.id }, set: { if !$0 { openBreak = nil } })) {
                    breakEditor(pause, from: pause.value.from, to: pause.value.to).popoverContent(width: 340, fitsHeight: false)
                }
            if let breakFailure, breakFailure.id == pause.id {
                ChangeLine(title: String(localized: "Not Changed"), lines: breakFailure.lines, isCareful: true, dismiss: { withAnimation(.snappy) { self.breakFailure = nil } })
            }
        }
    }

    private func change(_ pause: StandardRoom.DayBreak, isOn: Bool) {
        breakFailure = nil
        Task {
            let (lines, isListed) = await saveBreak(BreakEdit(old: pause.value, new: pause.value, isOn: isOn))
            if !lines.isEmpty, !isListed { withAnimation(.snappy) { breakFailure = (pause.id, lines) } }
        }
    }

    /// Writes it, all of it or none. What went wrong, and whether that's in the list too, as it is when
    /// something may have stayed changed.
    private func saveBreak(_ edit: BreakEdit) async -> (lines: [String], isListed: Bool) {
        guard let suggestions, canWriteBreak else { return ([String(localized: "Something else is being changed. Try again in a moment.")], false) }
        guard let plan = readStandard()?.breakPlan(edit) else { return ([String(localized: "The room’s automations changed since this was shown. Look at it again.")], false) }
        if let problem = plan.problem { return ([problem], false) }
        // The open editor would save over it.
        if let id = builder.draft?.triggerID, let open = plan.changes.first(where: { $0.id == id }) {
            return ([String(localized: "\(open.name) is open for changes. Close it first.")], false)
        }
        let before = Set((standard.results[room.id] ?? []).map(\.id))
        suggestions.finishPlain(in: room.id)
        await standard.make(plan, in: store, suggestions: suggestions, read: readStandard, record: record)
        guard let result = standard.results[room.id]?.last(where: { !before.contains($0.id) && $0.isCareful }) else { return ([], false) }
        if result.state == .unchanged { standard.finish(result.id, in: room.id) }
        return (result.lines, result.state != .unchanged)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Automations")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 2)
            if let existing, let until = existing.pausedUntil, !existing.pausedTriggerIDs.isEmpty {
                PausedLine(until: until) {
                    Task { await AutomationPause.resume(store: store, existing: existing, context: context) }
                }
            }
            // A bedtime does nothing for a sensor that never detects anyone.
            if let silent = fullRoom?.silentNotice {
                SilentSensorLine(text: silent) { withAnimation(.snappy) { standard.change(room.id) { $0.dismissedSilence = true } } }
            } else if let notice, fullRoom?.isSilent != true { noticeLine(notice) }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(results(endOf: nil)) { line($0) }
                loose
                if let day {
                    timeline(day.leavingOut(elsewhere, except: keptHere))
                    runByHand(day)
                    otherTriggers(day.leavingOut(elsewhere, except: keptHere))
                } else { groups }
                tail
            }
        }
        // Here rather than on what asked for it, which can go once the scene is saved.
        .sheet(item: $sceneEditor) {
            SceneEditor(model: $0, room: room, store: store, vocabulary: vocabulary, isVacuum: { RoomLightsEditing.choices(of: existing).isVacuum($0) })
        }
        .onChange(of: dayKey, initial: true) { workOutDay() }
        .task { for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged).map({ _ in () }) { dayChanges += 1 } }
        .onChange(of: standardKey, initial: true) { workOutRows() }
        #if DEBUG
        .task {
            guard [.addBreak, .newAutomation].contains(SampleBedroom.state), (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            hold = .usual(y: 330)
        }
        #endif
        .task(id: morningKey) {
            guard let key = morningKey, let usage else { return }
            let minutes = await usage.firstLights(key.lights.map { SuggestionDevice(id: $0.id, subject: $0.subject) }, now: .now)
            guard !Task.isCancelled else { return }
            standard.setFirstLights(minutes, in: room.id)
        }
        .task(id: usualKey) {
            guard usualKey != nil, let usage else { return }
            await standard.readMorning(of: room, in: store.homeAutomations(), usage: usage)
        }
        .task(id: handKey) {
            guard let key = handKey, let usage else { return }
            let runs = await usage.handRuns(of: key.scenes, now: .now)
            guard !Task.isCancelled else { return }
            standard.setHandRuns(runs, in: room.id)
        }
        #if DEBUG
        .task {
            // `-sampleOpenAutomation "<name>"` with `-sampleHome`: once it's there, for screenshots.
            guard ProcessInfo.processInfo.arguments.contains("-sampleHome"), let name = UserDefaults.standard.string(forKey: "sampleOpenAutomation") else { return }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                guard let automation = store.room?.automations.first(where: { $0.name == name }), standard.writing[room.id] == nil else { continue }
                if builder.draft?.triggerID == automation.id { return }
                openHere(automation, side: 0)
            }
        }
        #endif
        .task(id: useKey) {
            guard let key = useKey, let usage else { return }
            #if DEBUG
            if room.name == SampleLivingRoom.roomName, let use = SampleLivingRoom.use { return standard.setUse(use, in: room.id) }
            if let use = SampleBedroom.use { return standard.setUse(use, in: room.id) }
            if room.name == SampleMotionRoom.roomName, let use = SampleMotionRoom.use { return standard.setUse(use, in: room.id) }
            #endif
            let use = await usage.roomUse(key.request, place: key.place, now: .now)
            guard !Task.isCancelled else { return }
            standard.setUse(use, in: room.id)
        }
        .task(id: nightKey) {
            guard nightKey != nil, let scene = notice?.scene, let usage else { return usualNight = nil }
            let night = await usage.usualBedtime(scene, isAlone: store.homeAutomations()?.isAlone(scene) == true, now: .now)
            guard !Task.isCancelled else { return }
            usualNight = night
        }
        .onChange(of: builder.saving) { _, isSaving in if isSaving { finishPlain() } }
        // One at a time (H5).
        .onChange(of: suggestions?.opened) { _, id in if id != nil { fold() } }
        .onChange(of: builder.draft?.triggerID) { _, id in if id == nil { openSide = 0 } }
        .onChange(of: builder.draft != nil) { _, isOpen in
            if isOpen, let opened = suggestions?.opened, suggestions?[opened]?.roomID == room.id { suggestions?.opened = nil }
        }
        // While Build works on a draft its row is folded as well (F3c, N9).
        .onChange(of: builder.draft != nil || builder.phase == .building) { _, isOpen in if isOpen { for owner in [here] + owners { standard.editorOpened(in: owner.id) } } }
        .onChange(of: suggestions?.writing) { _, id in if id != nil { for owner in [here] + owners { standard.finishPlain(in: owner.id) } } }
        .onChange(of: RequestKey(request: builder.request, locked: rowsLocked), initial: true) { takeRequest() }
        .confirmationDialog(builder.draft?.triggerID == nil ? "Discard Draft?" : "Discard Changes?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { action in
            Button("Discard", role: .destructive) {
                pending = nil
                perform(action)
            }
            Button("Cancel", role: .cancel) { pending = nil }
        }
    }

    private struct RequestKey: Equatable {
        var request: AutomationRequest?
        var locked: Bool
    }

    /// A remote's ••• opens an automation or starts one here (27), once the rows can open.
    private func takeRequest() {
        guard let asked = builder.request, !rowsLocked else { return }
        builder.request = nil
        switch asked {
        case .open(let id):
            guard builder.draft?.triggerID != id, let automation = room.automations.first(where: { $0.id == id && $0.draft != nil }) else { return }
            request(.open(automation))
        case .add(let buttonID, let press):
            request(.show(.starting(buttonID: buttonID, press: press)))
        case .setTime(let scene, let usual):
            askTime {
                standard.askSceneTime(scene, usual: usual, in: room.id)
                standard.show(.sceneTime(scene), in: room.id)
            }
        case .morningTime(let scene):
            askTime {
                standard.askGoodMorning(scene, in: room.id)
                standard.show(.goodMorning, in: room.id)
            }
        }
    }

    /// Opening another row or collapsing the open one: asks first when the open row has something
    /// to lose (a new draft, or changes to an opened automation); otherwise does it at once.
    private func request(_ action: Pending) {
        guard !rowsLocked else { return }
        if builder.hasUnsavedWork {
            pending = action
        } else {
            perform(action)
        }
    }

    private func perform(_ action: Pending) {
        switch action {
        case .open(let automation, let side):
            openSide = side
            open(automation)
        case .fill(let automation, let draft):
            openSide = 0
            open(automation)
            builder.fill(draft)
        case .show(let draft): builder.show(draft, prompt: builder.prompt, modelLine: nil)
        case .write(let write):
            builder.discard()
            write()
        case .collapse: builder.discard()
        case .new(let start, let words):
            builder.discard()
            guard let words else { return builder.startBlank(at: start) }
            builder.prompt = words
            builder.build(vocabulary: vocabulary, automations: room.automations, choice: choice, at: start)
        }
    }

    // MARK: Suggestions (P4)

    private var roomSuggestions: [Suggestion] { suggestions?.suggestions(in: room.id) ?? [] }
    /// Without those a setup row or a standard automation covers (H9).
    private var shownSuggestions: [Suggestion] { suggestions?.shown(in: room.id) ?? [] }

    /// What has no group: a scene's change, or an automation's that isn't in this list (H3).
    @ViewBuilder private var loose: some View {
        let shown = AutomationList.looseSuggestions(shownSuggestions, room.automations)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Suggestions")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(shown) { item($0, for: nil) }
            }
        }
    }

    /// Everything under an automation's row: the line after a change, its purple rows, and the
    /// suggestions that change it (H1).
    @ViewBuilder private func under(_ automation: RoomAutomation) -> some View {
        let results = results(under: automation.id), rows = allPlans.filter { $0.under == automation.id }
        let shown = shownSuggestions.filter { AutomationList.place(of: $0, room.automations) == .under(automation.id) }
        let why = whyNotAuto[automation.id]
        if !results.isEmpty || !rows.isEmpty || !shown.isEmpty || why != nil {
            VStack(spacing: 8) {
                if let why {
                    // In line with the row's text.
                    Text(why)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 4 + 42 * iconScale)
                        .padding(.trailing, 4)
                }
                ForEach(results) { line($0) }
                ForEach(rows, id: \.listID) { purple($0) }
                ForEach(shown) { item($0, for: automation) }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
    }

    /// What's at the end of a group's card: the rows that would make an automation in it, each with
    /// the list's line above it (H22), and what's said about one that isn't there.
    private struct End: Identifiable {
        enum Kind { case plan(StandardPlan), suggestion(Suggestion), result(StandardResult) }
        var id: String
        var kind: Kind
    }

    private func end(of group: RoomAutomation.Group) -> [End] {
        allPlans.filter { $0.group == group && $0.under == nil }.map { End(id: $0.listID, kind: .plan($0)) }
            + shownSuggestions.filter { AutomationList.place(of: $0, room.automations) == .end(group) }.map { End(id: $0.id.uuidString, kind: .suggestion($0)) }
            + results(endOf: group).map { End(id: $0.id.uuidString, kind: .result($0)) }
    }

    private func item(_ suggestion: Suggestion, for automation: RoomAutomation?) -> some View {
        SuggestionListItem(suggestion: suggestion, home: store, edit: edit(suggestion, automation), write: { write in
            // The open editor would save over it, so it closes first, and asks if there's work in it.
            if let id = suggestion.automationID ?? suggestion.outcome?.undo?.triggerID, builder.draft?.triggerID == id { request(.write(write)) } else if !rowsLocked { write() }
        }, isEnabled: !rowsLocked, opening: { open in if builder.draft == nil { open() } else { request(.write(open)) } })
        .id(AutomationList.RowID.suggestion(suggestion.id))
        .preference(key: WaitingRowsKey.self, value: suggestion.isOpen ? [.suggestion(suggestion.id)] : [])
    }

    /// Open in Editor: the editor there is, filled in as the card stands. It asks before anything
    /// unsaved is lost.
    private func edit(_ suggestion: Suggestion, _ automation: RoomAutomation?) -> (() -> Void)? {
        guard let draft = suggestion.draft, draft.opensInEditor else { return nil }
        if draft.isNew { return draft.automation(from: nil).map { new in { request(.show(new)) } } }
        guard let automation, let filled = draft.automation(from: automation.draft) else { return nil }
        return { request(.fill(automation, filled)) }
    }

    private func kind(_ automation: RoomAutomation) -> StandardKind? {
        let owner = owner(of: automation)
        return StandardKind.of(automation.id, automation.draft, in: owner.room.name, known: standard.choices(in: owner.id).standard)
    }

    @ViewBuilder private var groups: some View {
        // The room's one automation for its lights comes first in its group, then the one for its fans.
        let groups = StandardRoom.groups(automations, isSecond: { kind($0) == .fansOff }, isFirst: { [.lightsOff, .lightsOn].contains(kind($0)) })
            .map { (group: $0.group, automations: $0.automations, end: end(of: $0.group)) }
            .filter { !$0.automations.isEmpty || !$0.end.isEmpty }
        if groups.isEmpty, builder.draft == nil, builder.phase != .building {
            Text("None yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .groupCard()
        } else {
            ForEach(groups, id: \.group) { group, members, end in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .accessibilityAddTraits(.isHeader)
                    cards(members, end, said: group == .someoneHere || group == .empty ? .start : [])
                }
            }
        }
    }

    /// A card without a title, and the dashed rows that aren't in it: one on its own is on the page, not in a card
    /// around it, and so is one that locks up, beside the card (F3.32, W5). A row with a time goes above a card that
    /// starts later.
    private func cards(_ members: [RoomAutomation], _ end: [End], said: AutomationBullets.Said) -> some View {
        let alone = members.isEmpty ? end : end.filter { lockPlace($0) != nil }, inside = members.isEmpty ? [] : end.filter { lockPlace($0) == nil }
        let start: Int? = if case .time(let time)? = members.first?.draft?.start { time.minutes } else { nil }
        func isFirst(_ item: End) -> Bool {
            guard let start, case .plan(let plan) = item.kind, let time = plan.time else { return false }
            return time.minutes < start
        }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(alone.filter(isFirst)) { onPage($0) }
            if !members.isEmpty { card(members, inside, said: said) }
            ForEach(alone.filter { !isFirst($0) }) { onPage($0) }
        }
    }

    /// A dashed row without a card around it. What one came to, or an AI suggestion, is in a card like any other.
    @ViewBuilder private func onPage(_ item: End) -> some View {
        if case .plan(let plan) = item.kind {
            purple(plan).background(Theme.surface, in: .rect(cornerRadius: PurpleCard.corner, style: .continuous))
        } else { card([], [item], said: .start) }
    }

    /// One card of automations, with what's at its end. A bedroom's have their title in them, and say
    /// so when there's nothing (F3a). `hours`: when they run, beside the title (F3.29, T2, T4); `spoken`: what
    /// VoiceOver says for both; `sides`: which of its places this is for each; `said`: what the bullets needn't say.
    private func card(title: LocalizedStringKey? = nil, hours: String? = nil, spoken: String? = nil, blank: BedroomBlank? = nil, byHand: MorningSceneRow? = nil, sides: [String: Int] = [:], _ members: [RoomAutomation], _ end: [End],
                      said: AutomationBullets.Said) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                CardTitle(title: title, hours: hours)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(spoken.map { Text(verbatim: $0) } ?? Text(title))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 3)
            }
            if let byHand { byHand.popover(isPresented: isShown(byHand.scene.id)) { scenesPopover { shownScene = nil }.onDisappear { forgetScene(byHand.scene.id) } } } else if members.isEmpty, end.isEmpty { blank }
            ForEach(Array(members.enumerated()), id: \.element.id) { index, automation in
                let side = sides[automation.id] ?? 0
                if index > 0 { Divider().overlay(Theme.rowDivider) }
                row(automation, said: said, side: side)
                    // The one that's open is the one to scroll to.
                    .id(side == (builder.draft?.triggerID == automation.id ? openSide : 0) ? AutomationList.RowID.automation(automation.id) : .again(automation.id, side))
                // What there is to do about it is said once.
                if side == 0 { under(automation) }
            }
            ForEach(Array(end.enumerated()), id: \.element.id) { index, item in
                if index > 0 || !members.isEmpty || byHand != nil { Divider().overlay(Theme.rowDivider) }
                Group {
                    switch item.kind {
                    case .plan(let plan): purple(plan)
                    case .suggestion(let suggestion): self.item(suggestion, for: nil)
                    case .result(let result): line(result)
                    }
                }
                .padding(10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .groupCard()
    }

    /// The room's automations along its day (F3a, T2), each once.
    private func timeline(_ day: BedroomDay) -> some View {
        // What's at the end of the groups that have no part of the day: Good Morning's own, and the rest.
        let rest = [RoomAutomation.Group.time, .buttons, .other].flatMap(end)
        func isMorning(_ end: End) -> Bool {
            switch end.kind {
            case .plan(let plan): plan.row == .goodMorning || plan.row == .startDay
            case .result(let result): result.row == .goodMorning || result.row == .startDay
            case .suggestion: false
            }
        }
        /// The one at dusk's, the shades' or the lights left on, which have a place on the line (F3g, S8; F3.19, D2; F30, M8).
        func placed(_ end: End) -> StandardRow? {
            let row = switch end.kind {
            case .plan(let plan): plan.row
            case .result(let result): result.row
            case .suggestion: StandardRow?.none
            }
            return row == .dusk || row == .closeShade || row == .lightsLeftOn || row == .types(.sunset) ? row : nil
        }
        let (placedDay, parts) = day.placing(Set(rest.compactMap(placed)), plans)
        // The ones that lock up at a time stand at it, and what one came to where its row is (F3.32, W2).
        let day = placedDay.placing(locks: rest.compactMap { end in
            guard case .plan(let plan) = end.kind, let place = lockPlace(end), !place.isLeaving else { return nil }
            return (id: place.id, time: plan.time)
        })
        func locking(at id: String) -> [End] { rest.filter { lockPlace($0).map { !$0.isLeaving && $0.id == id } == true } }
        /// Those have their place there, or under Other Triggers.
        func isLockPlaced(_ end: End) -> Bool {
            guard let place = lockPlace(end) else { return false }
            return place.isLeaving || day.stops.contains { $0.part == .lock(place.id) }
        }
        /// In the order their automations have there (F3n, O1).
        func waiting(at part: BedroomDay.Part) -> [End] {
            [StandardRow.closeShade, .dusk, .types(.sunset), .lightsLeftOn].filter { parts[$0] == part }.flatMap { row in rest.filter { placed($0) == row } }
        }
        // A motion sensor doesn't say that a room is occupied or empty (F30, M3).
        let isByMotion = day.ends?.isByMotion == true
        // What waits for motion to stop makes no card by itself.
        let hasStops = !isByMotion || day.stops.contains { $0.part == .empty }
        let (occupied, vacant) = (end(of: .someoneHere), hasStops ? end(of: .empty) : [])
        let others = rest.filter { end in !isLockPlaced(end) && !isMorning(end) && placed(end).flatMap { parts[$0] } == nil && !isUnderHandScene(end) } + (hasStops ? [] : end(of: .empty))
        var shown = day.leavingOutEmpty(except: Set([occupied.isEmpty ? nil : .someoneHere, vacant.isEmpty ? nil : .empty].compactMap(\.self)))
        if !others.isEmpty, !shown.stops.contains(where: { $0.part == .other }) { shown.stops.append(.init(part: .other)) }
        // Something can wait for motion where nothing starts with it yet (F30, M3).
        if isByMotion, !occupied.isEmpty, !shown.stops.contains(where: { $0.part == .someoneHere }) {
            shown.stops.insert(.init(part: .someoneHere), at: shown.stops.firstIndex { $0.section == .allDay } ?? shown.stops.count)
        }
        if let start = heldStart { shown = shown.placing(start) }
        let pauses = day.stops.compactMap(\.pause?.value)
        // The one at Vacant's start is in its card, but runs once, not for those hours (F3.36).
        let playing = Set(automations.filter { running($0) && kind($0) != .vacantAtStart }.map(\.id))
        return BedroomTimeline(day: shown, playing: playing, canHold: AppRole.current == .setup && (hold != nil || !rowsLocked), hold: $hold) { stop in
            switch stop.part {
            case .goodMorning:
                card(blank: BedroomBlank(systemImage: "sun.horizon", title: "No Good Morning", text: String(localized: "The day starts at \(SuggestionText.time(day.wakeUp.time)).")),
                     byHand: stop.automations.isEmpty ? morningRow : nil, stop.automations, rest.filter(isMorning), said: .start)
            case .someoneHere:
                card(title: isByMotion ? "When There’s Motion" : "When Occupied", blank: BedroomBlank(systemImage: "figure.walk", title: "Nothing Yet", text: isByMotion ? String(localized: "Nothing runs when there’s motion.") : String(localized: "Nothing runs when someone comes in.")), stop.automations, occupied, said: .start)
            case .empty:
                card(title: isByMotion ? "When Motion Stops" : "When Vacant", blank: BedroomBlank(systemImage: "figure.walk.departure", title: "Nothing Yet", text: isByMotion ? String(localized: "Nothing runs when motion stops.") : String(localized: "Nothing runs when the room is empty.")), stop.automations, vacant, said: .start)
            case .stretch(let stretch):
                card(title: isByMotion ? stretch.isOccupied ? "When There’s Motion" : "When Motion Stops" : stretch.isOccupied ? "When Occupied" : "When Vacant", hours: stretch.text,
                     spoken: "\(isByMotion ? stretch.isOccupied ? String(localized: "When There’s Motion") : String(localized: "When Motion Stops") : stretch.isOccupied ? String(localized: "When Occupied") : String(localized: "When Vacant")), \(SuggestionText.hours(SuggestionHours(from: stretch.from, to: stretch.to)))",
                     sides: stop.sides, stop.automations, [], said: [.start, .hours])
            case .bedtime:
                card(blank: BedroomBlank(systemImage: "bed.double", title: "Bedtime", text: String(localized: "Set by hand. No automation runs it.")), stop.automations, [], said: .start)
            case .firstOccupied:
                card(blank: BedroomBlank(systemImage: isByMotion ? "figure.walk.motion" : "door.left.hand.open", title: isByMotion ? "First Motion" : "First Occupied", text: day.ends?.firstText ?? ""), [], [], said: .start)
            case .lastOccupied:
                card(blank: BedroomBlank(systemImage: "moon", title: isByMotion ? "Last Motion" : "Last Occupied", text: day.ends?.lastText ?? ""), [], [], said: .start)
            case .dusk, .shade, .leftOn: cards(stop.automations, waiting(at: stop.part), said: .start)
            case .lock(let id): cards([], locking(at: id), said: .start)
            case .at: card(stop.automations, [], said: .start)
            case .scene(let id): handCard(handScenes.filter { $0.id == id })
            // After the scenes.
            case .devices: EmptyView()
            case .other: card(title: "Other", stop.automations, others, said: [])
            case .pause: if let pause = stop.pause { breakCard(pause) }
            case .draft: newDraft
            case .sun(let sun):
                card(title: sun == .sunrise ? "Sunrise" : "Sunset", spoken: [sun.title, stop.time.map(SuggestionText.time)].compactMap(\.self).joined(separator: ", "),
                     stop.automations, waiting(at: stop.part), said: .start)
            }
        } editor: { holdEditor($0, pauses) }
        // The open row comes along when its place goes.
        .onChange(of: builder.draft?.triggerID.map { day.count(of: $0) } ?? 0) { _, count in openSide = min(openSide, max(count - 1, 0)) }
    }

    /// When the draft that's on the timeline starts, or the one being built there (F3.29, T11); nil without one.
    private var heldStart: AutomationDraft.Start? {
        guard day != nil, let held = builder.held else { return nil }
        if builder.phase == .building { return held }
        return builder.draft.flatMap { $0.triggerID == nil ? $0.start : nil }
    }

    /// The placeholder while it's built, then the draft, open.
    @ViewBuilder private var newDraft: some View {
        if builder.phase == .building { BuildingCard(choice: choice).id(AutomationList.RowID.draft) } else {
            editor(automation: nil)
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
                .groupCard()
                .id(AutomationList.RowID.draft)
        }
    }

    // MARK: Scenes run by hand (F3.17)

    /// Those without a usual time, at the end (H3). Nothing until their runs are read once.
    @ViewBuilder private func runByHand(_ day: BedroomDay) -> some View {
        let waiting = handScenes.filter { scene in
            standard.handRuns[room.id]?[scene.id] != nil && !day.stops.contains { $0.part == .scene(scene.id) }
        }
        if !waiting.isEmpty {
            RailGroup(title: "Available Scenes", color: Theme.scenesLine) { handCard(waiting) }
        }
    }

    /// What another device starts, here or in another room, or something this app can't see (F3.29, T16), and
    /// what everyone leaving does, with its rows (F3.33, W1).
    @ViewBuilder private func otherTriggers(_ day: BedroomDay) -> some View {
        let started = day.stops.first { $0.part == .devices }?.automations ?? [], waiting = end(of: .other).filter { lockPlace($0)?.isLeaving == true }
        if !started.isEmpty || !waiting.isEmpty {
            RailGroup(title: "Other Triggers", color: Theme.devicesLine) { cards(started, waiting, said: []) }
        }
    }

    /// Whose place a row about locking up has, or what one came to: its own on the line, or under Other
    /// Triggers. Nil for any other.
    private func lockPlace(_ end: End) -> (id: String, isLeaving: Bool)? {
        let (row, room): (StandardRow?, String) = switch end.kind {
        case .plan(let plan): (plan.row, plan.roomID)
        case .result(let result): (result.row, owner(of: result).id)
        case .suggestion: (nil, "")
        }
        guard let row, row.isForLocks || row == .types(.bedtime) else { return nil }
        let isLeaving = if case .lockUp(let up) = row { up.isLeaving } else { false }
        return (StandardPlan.listID(row, in: room), isLeaving)
    }

    private func handCard(_ scenes: [HandScene]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                if index > 0 { Divider().overlay(Theme.rowDivider) }
                handRow(scene)
                ForEach(end(of: .time).filter { self.scene(of: $0) == scene.id }) { item in
                    Divider().overlay(Theme.rowDivider)
                    Group {
                        switch item.kind {
                        case .plan(let plan): purple(plan)
                        case .suggestion(let suggestion): self.item(suggestion, for: nil)
                        case .result(let result): line(result)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .groupCard()
    }

    /// The scene a set time is for, or was.
    private func scene(of end: End) -> String? {
        switch end.kind {
        case .plan(let plan): plan.row.sceneID
        case .result(let result): result.row?.sceneID
        case .suggestion: nil
        }
    }

    /// Under its scene's own row, while that's there.
    private func isUnderHandScene(_ end: End) -> Bool {
        guard let id = scene(of: end) else { return false }
        return handScenes.contains { $0.id == id } && standard.handRuns[room.id]?[id] != nil
    }

    @ViewBuilder private func handRow(_ hand: HandScene) -> some View {
        if let scene = room.scenes.first(where: { $0.id == hand.id }), let runs = standard.handRuns[room.id]?[hand.id] {
            HandSceneRow(scene: scene, hand: hand, runs: runs, isVacuum: RoomLightsEditing.choices(of: existing).isVacuum(hand.id), part: parts.part(of: scene),
                         showsRecord: HomeUsageAccess.isShown(), run: { await store.run(scene) }, showDetails: { showScene(scene.id) })
                .popover(isPresented: isShown(scene.id)) { scenesPopover { shownScene = nil }.onDisappear { forgetScene(scene.id) } }
                #if DEBUG
                .task { if SampleLivingRoom.state == .sceneOpen, scene.id == SampleLivingRoom.watching { showScene(scene.id) } }
                #endif
        }
    }

    /// The editor closes first, and asks if there's work in it.
    private func askTime(_ show: @escaping () -> Void) {
        let ask = {
            withAnimation(.snappy) {
                suggestions?.opened = nil
                show()
            }
        }
        if builder.draft == nil { ask() } else { request(.write(ask)) }
    }

    /// The Good Morning scene to run by hand, as it is now (F3b, R1).
    private var morningRow: MorningSceneRow? {
        guard let scene = room.scenes.first(where: { $0.id == handScene }) else { return nil }
        let usual = standard.usualMornings[room.id]
        return MorningSceneRow(scene: scene, isVacuum: RoomLightsEditing.choices(of: existing).isVacuum(scene.id), usual: usual?.sceneID == scene.id ? usual : nil,
                               run: { await store.run(scene) }, showDetails: { showScene(scene.id) })
    }

    private func shownName(_ automation: RoomAutomation) -> String {
        let owner = owner(of: automation), known = standard.choices(in: owner.id).standard
        return day?.shownName(automation, in: owner.room.name, known: known) ?? StandardKind.shownName(automation, in: owner.room.name, known: known)
    }

    /// How a row's icon looks: by what it's for in the room, unless one was picked.
    private func look(_ automation: RoomAutomation) -> (symbol: String, color: Color, tint: Color) {
        let part = part(automation), color = part?.color ?? .standard
        return (AutomationIcons.shared.symbol(for: automation, part: part), color.color, color.tint)
    }

    /// What it's for in the room, by its place in the day too (F3g, S11).
    private func part(_ automation: RoomAutomation) -> RoomPart? {
        if let part = parts.part(of: automation) { return part }
        // Another room's isn't among this room's (F53).
        if let kind = kind(automation), kind.lockUp != nil { return RoomPart(kind, onlyFans: false) }
        return switch day?.stops.first(where: { $0.automations.contains { $0.id == automation.id } })?.part {
        case .goodMorning?: .goodMorning
        case .bedtime?: .bedtime
        default: nil
        }
    }

    /// After the groups: the model's notice, the building placeholder, or the new draft open.
    @ViewBuilder private var tail: some View {
        if let notice = builder.notice {
            CheckLine(symbol: "sparkles", label: String(localized: "Apple Intelligence"), color: Theme.ai, text: notice)
                .padding(14)
                .groupCard()
        }
        // One that was held is on the line (F3.29, T11).
        if heldStart != nil { EmptyView() } else if builder.phase == .building {
            BuildingCard(choice: choice)
                .id(AutomationList.RowID.draft)
        } else if let end = AutomationList.endRow(automations, draft: builder.draft) {
            // A new draft, or an opened automation no longer in the list (removed in Home).
            editor(automation: nil)
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
                .groupCard()
                .id(end)
        }
    }

    @ViewBuilder private func row(_ automation: RoomAutomation, said: AutomationBullets.Said, side: Int) -> some View {
        switch AutomationList.look(of: .automation(automation.id), draft: builder.draft) {
        case .open where side == openSide:
            editor(automation: automation)
        case .summary:
            closedRow(automation, said: said, side: side)
        case .open, .folded:
            foldedRow(automation, side: side)
        }
    }

    private func editor(automation: RoomAutomation?) -> AutomationEditor {
        let owner = automation.map { self.owner(of: $0) } ?? here
        return AutomationEditor(builder: builder, room: owner.room, store: owner.store, existing: owner.existing, vocabulary: owner.vocabulary,
                         choice: choice, automation: automation, startName: automation.flatMap { startNames[$0.id] }, part: automation.flatMap(part), pauses: pauses(owner), canCollapse: !rowsLocked, collapse: { request(.collapse) }, lockRow: automation.flatMap(lockRow),
                         deleteRow: automation.flatMap(deleteRow), isMotionRoom: day?.ends?.isByMotion == true, shutDoor: automation.flatMap { fullRoom?.shutDoorStory($0.id) })
    }

    /// Opens it on this side. The same one open on the other comes over, with what's changed on it.
    private func openHere(_ automation: RoomAutomation, side: Int) {
        if builder.draft?.triggerID == automation.id { withAnimation(.snappy) { openSide = side } } else { request(.open(automation, side: side)) }
    }

    /// Whether it's on (Play): a paused or stopped row is grayed (34).
    private func running(_ automation: RoomAutomation) -> Bool {
        AutomationLogic.state(of: automation, pauses: pauses(owner(of: automation))) == .running
    }

    /// The room's pauses, with each automation's own from every room (34).
    private func pauses(_ owner: LockOwner) -> AutomationPauses { RoomLightsEditing.pauses(of: owner.existing, all: allSaved) }

    /// Nothing open: icon, name, and Play, Pause and Stop (no chevron, 30b), then what it does in bullets, the
    /// row's full width (F3.29, T6). The icon only opens the row; its picker is on the open row's icon (34).
    private func closedRow(_ automation: RoomAutomation, said: AutomationBullets.Said, side: Int) -> some View {
        let look = look(automation), running = running(automation), isHomes = leftToHome.contains(automation.id)
        // "When Everyone Leaves" is in its name already (F3.33, W5).
        let said = kind(automation)?.lockUp?.isLeaving == true ? said.union(.start) : said
        let text = insteadOfBullets(automation), bullets = text == nil ? automation.draft.map { AutomationBullets.all($0, said: said, starts: startNames[automation.id], isByMotion: day?.ends?.isByMotion == true, owner(of: automation).vocabulary) } ?? [] : []
        let isOpenable = automation.draft != nil && !rowsLocked
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { openHere(automation, side: side) } label: {
                    HStack(spacing: 10) {
                        IconSquare(systemImage: look.symbol, color: look.color, tint: look.tint, active: running, size: 32)
                        name(automation, running: running, lineLimit: nil)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!isOpenable)
                // All of them, however many are shown.
                .accessibilityValue(Text(verbatim: ([text].compactMap(\.self) + bullets + (automation.alsoElsewhere ? [String(localized: "Other Rooms")] : [])).joined(separator: ", ")))
                .accessibilityHint("Opens it to change")
                controls(automation, size: 32)
            }
            if text != nil || !bullets.isEmpty || automation.alsoElsewhere {
                Button { openHere(automation, side: side) } label: {
                    BulletLines(text: text, bullets: bullets, isByMotion: day?.ends?.isByMotion == true, isElsewhere: automation.alsoElsewhere).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!isOpenable)
                .padding(.leading, 42 * iconScale)
                .padding(.top, 2)
                .accessibilityHidden(true)
            }
            if isHomes { ChangeInHome().padding(.leading, 42 * iconScale) }
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, isHomes ? 0 : 9)
        .contentShape(.contextMenuPreview, .rect)
        .contextMenu { lockMenu(automation) }
    }

    /// What a row says in place of its bullets: that another does this now, or that this app can't see what
    /// starts it (F3.29, T8). Nil for one with bullets.
    private func insteadOfBullets(_ automation: RoomAutomation) -> String? {
        let text = replaced[automation.id].map { $0.isBedrooms ? String(localized: "Part of \($0.shortName) now.") : String(localized: "\($0.shortName) does this now.") }
            ?? (automation.draft?.hasUnseenStart == true ? AutomationMapping.unseenStart : automation.draft == nil ? automation.whenText : nil)
        return text.map { [$0, AutomationText.unreadCondition(automation.draft)].compactMap(\.self).joined(separator: " ") }
    }

    /// Another row open (option B): a small icon, the name on one line, Play, Pause and Stop.
    private func foldedRow(_ automation: RoomAutomation, side: Int) -> some View {
        let running = running(automation), look = look(automation)
        return HStack(spacing: 10) {
            Button { openHere(automation, side: side) } label: {
                HStack(spacing: 10) {
                    IconSquare(systemImage: look.symbol, color: look.color, tint: look.tint, active: running, size: 24)
                    name(automation, running: running, lineLimit: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(automation.draft == nil || rowsLocked)
            .accessibilityHint("Opens it to change")
            controls(automation, size: 24)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(overlapping.contains(automation.id) ? Theme.warningBackground.opacity(0.5) : .clear)
        .contentShape(.contextMenuPreview, .rect)
        .contextMenu { lockMenu(automation) }
    }

    /// Play, Pause and Stop, or a warning on one without a start this app can see (F3g, N6).
    @ViewBuilder private func controls(_ automation: RoomAutomation, size: CGFloat) -> some View {
        if automation.draft?.hasUnseenStart == true { UnseenStartMark(size: size) } else {
            let owner = owner(of: automation)
            AutomationControls(automation: automation, store: owner.store, existing: owner.existing, pauses: pauses(owner), changing: finishPlain)
        }
    }

    /// The name, with the overlap mark while a draft overlaps it; in secondary gray while paused
    /// or stopped (34). One line in a folded row; wrapping beside Play, Pause and Stop otherwise.
    private func name(_ automation: RoomAutomation, running: Bool, lineLimit: Int?) -> some View {
        let name = shownName(automation), isLocked = lock(automation)?.isLocked == true
        // Where the name wraps, the lock goes after its last word, so it takes no width from the lines above.
        let isInline = isLocked && lineLimit == nil
        let title = isInline ? Text("\(Text(name))\u{00A0}\(Text(Image(systemName: "lock.fill")).font(.caption2).foregroundStyle(.secondary))") : Text(name)
        return HStack(spacing: 5) {
            title
                .font(.subheadline.weight(.medium))
                .foregroundStyle(running ? .primary : .secondary)
                .lineLimit(lineLimit)
                .accessibilityLabel(isInline ? Text("\(name), Locked") : Text(name))
            if isLocked, !isInline {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Locked"))
            }
            if overlapping.contains(automation.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                    .accessibilityLabel(Text("Overlaps the draft"))
            }
        }
    }
}

/// A room with the locks of its that another room shows too (F53). What's about them is kept, read and written
/// there, whichever room it's done in.
struct LockOwner: Identifiable {
    let room: RoomSnapshot
    let store: any HomeStore
    let existing: RoomLights?
    let vocabulary: AutomationVocabulary
    /// By ID: those the other room shows.
    var locks: Set<String> = []

    var id: String { room.id }
}

/// A card's title, with its hours at the trailing edge, or under it where both don't fit (F3.29, T2, T4).
private struct CardTitle: View {
    let title: LocalizedStringKey
    let hours: String?

    var body: some View {
        let title = Text(title).font(.subheadline.weight(.semibold))
        if let hours {
            let hours = Text(hours).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title
                    Spacer(minLength: 0)
                    hours
                }
                VStack(alignment: .leading, spacing: 1) {
                    title
                    hours
                }
            }
        } else { title }
    }
}

/// What a closed row says: its bullets, four at most (five where there's only motion, F30), or the one thing there is instead (F3.29, T6 to T8). For one
/// that also acts outside this room, a house and "Other Rooms" at the end (C4): Pause All and Resume All leave it alone.
private struct BulletLines: View {
    let text: String?
    let bullets: [String]
    let isByMotion: Bool
    let isElsewhere: Bool

    var body: some View {
        let (shown, more) = AutomationBullets.short(bullets, isByMotion: isByMotion)
        VStack(alignment: .leading, spacing: 2) {
            if let text { Text(text) }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, bullet in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "•")
                    Text(bullet)
                }
            }
            if more > 0 { Text("\(more) More").foregroundStyle(Theme.accent) }
            if isElsewhere { Text("\(Image(systemName: "house")) Other Rooms") }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Draft" on a new draft's row.
struct DraftMark: View {
    var body: some View {
        Text("Draft")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.ai)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.aiTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// While the room's automations are paused, one line says until when, with Resume (A12).
struct PausedLine: View {
    let until: Date
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Label(text, systemImage: "pause.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.warning)
            Spacer(minLength: 8)
            Button("Resume", action: resume)
                .font(.subheadline.weight(.semibold))
                .tint(Theme.accent)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var text: String {
        let time = until.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(until) { return String(localized: "Automations paused until \(time)") }
        if calendar.isDateInTomorrow(until) { return String(localized: "Automations paused until tomorrow at \(time)") }
        return String(localized: "Automations paused until \(until.formatted(date: .abbreviated, time: .shortened))")
    }
}
