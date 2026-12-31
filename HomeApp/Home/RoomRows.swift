import SwiftData
import SwiftUI

// F43 - Suggestion Counts on Rooms: a room's rows, worked out the same way for its own list and for
// the count on its card, so the two never differ (C1).

/// What a room's rows go by. The whole home is only read again when one of these changes, never for a
/// reading (C3).
struct StandardKey: Equatable {
    var firstLights: [Int]
    var automations: [RoomAutomation]
    var sensors: [String]
    var devices: [String]
    /// A TV that Apple Home gains or loses changes what the main lights can go by (F3.21).
    var televisions: [String]
    /// One that Apple Home doesn't have, whether or not the Mac answers now (F3l, O1).
    var hasOtherTV: Bool
    var choices: RoomChoices
    var saved: SavedState
    var pauses: [AutomationPauses]
    var standard: StandardRoomChoices
    var suggestions: [UUID]
    var isLoaded: Bool
    var isWriting: Bool
    var revision: Int
    var bedtimes: UsageBedtimes?
    var scenes: [String]
    var usualMorning: BedroomMorning?
    var use: RoomDayUse?
    /// The shades, and the day and place for its sunset (F3.19).
    var shades: [String]
    var place: HomeUsagePlace?
    var today: Date
    /// Its locks and garage doors, with what else their rows go by (F3.32): what every bedtime can come from,
    /// the bedroom that was chosen, and which locks other rooms show too. Empty in a room without any.
    var locks: [String]
    var bedrooms: [RoomAutomation]
    var lockBedroom: String?
    var shared: Set<String>
    /// What was changed in the templates (F3.38).
    var templates: RoomTemplates

    /// Nil where a room has no rows: for who doesn't change automations, and without an occupancy or motion sensor, a lock or a garage door (G1; F30, M1; F3.32, W3).
    static func make(_ room: RoomSnapshot, store: any HomeStore, existing: RoomLights?, allSaved: [RoomLights], bedtimes: UsageBedtimes?, suggestions: SuggestionStore?,
                     place: HomeUsagePlace?, today: Date, standard: StandardSetStore = .shared, role: AppRole = .current) -> StandardKey? {
        let locks = StandardRoom.locks(room)
        let templates = standard.templates.now, hasTypes = StandardRoom.hasOutsideTypes(room, templates)
        guard role == .setup, StandardRoom.sensesPeople(room) || !locks.isEmpty || hasTypes else { return nil }
        let tagged = locks.isEmpty && !hasTypes ? [] : store.homeRooms.filter { one in bedtimes?.scene(in: UsageID.room(one.name)) != nil }
        return StandardKey(firstLights: standard.firstLights[room.id] ?? [], automations: room.automations, sensors: room.sensors.map { "\($0.id) \($0.kind)" },
                           devices: (room.lights + room.air).flatMap(\.channels).map { "\($0.id) \($0.name)" },
                           televisions: room.televisions.map { "\($0.id) \($0.name)" },
                           hasOtherTV: standard.bridgeTVs.contains(room.name) || room.media.contains { $0.kind == .television },
                           choices: RoomLightsEditing.choices(of: existing), saved: RoomLightsEditing.state(of: existing),
                           pauses: allSaved.map { RoomLightsEditing.pauses(of: $0) }, standard: standard.choices(in: room.id),
                           suggestions: suggestions?.suggestions(in: room.id, role: role).filter(\.isOpen).map(\.id) ?? [],
                           isLoaded: store.access == .ready && store.triggerIDs != nil, isWriting: standard.writing[room.id] != nil, revision: standard.revision,
                           bedtimes: bedtimes, scenes: (room.scenes + room.automationScenes).map { "\($0.id) \($0.name)" },
                           usualMorning: standard.usualMornings[room.id], use: standard.uses[room.id],
                           shades: StandardRoom.shades(room).map { "\($0.id) \($0.name)" }, place: place, today: today,
                           locks: locks.map { "\($0.id) \($0.name)" }, bedrooms: tagged.flatMap(\.automations), lockBedroom: locks.isEmpty && !hasTypes ? nil : standard.lockBedroom,
                           shared: locks.isEmpty ? [] : RoomLightsEditing.sharedElsewhere(from: room, rooms: store.homeRooms, all: allSaved), templates: templates)
    }
}

extension StandardRoom {
    /// Where the home is, as Home Usage saved it. It's never asked for here (T4). `store` is any of the
    /// home's rooms, or nil until it has loaded: Rooms asks as it appears, before that.
    static func place(_ store: (any HomeStore)?, saved: HomeUsagePlaceStore = HomeUsagePlaceStore()) -> HomeUsagePlace? {
        #if DEBUG
        if SampleLivingRoom.state != nil || SampleMotionRoom.state != nil { return .sample }
        #endif
        return store is SampleHomeStore ? nil : saved.place
    }

    /// Today's sunrise and sunset there.
    static func sun(_ store: any HomeStore, _ place: HomeUsagePlace?) -> BedroomDay.Sun? {
        #if DEBUG
        if SampleBedroom.state != nil { return SampleBedroom.sun }
        if SampleLivingRoom.state != nil { return SampleLivingRoom.sun }
        if SampleMotionRoom.state != nil { return SampleMotionRoom.sun }
        #endif
        guard !(store is SampleHomeStore), let place else { return nil }
        return BedroomDay.Sun(place, on: .now, calendar: .current)
    }

    /// The rows that wait, as the list shows them without what's changed on an open one, and the
    /// suggestions they cover.
    @concurrent
    nonisolated func waiting(_ suggestions: [Suggestion]) async -> (rows: [StandardPlan], covered: Set<UUID>, look: TemplateLook?) { (rows(), covered(suggestions), look) }
}

extension StandardSetStore {
    /// The room as it reads now, with everything read from the recording so far.
    func read(_ store: any HomeStore, bedtimes: UsageBedtimes?, place: HomeUsagePlace?, in context: ModelContext, role: AppRole = .current) -> StandardRoom? {
        guard let room = store.room?.id else { return nil }
        var read = StandardRoom.read(store, choices: choices(in: room), bedtimes: bedtimes, firstLights: firstLights[room] ?? [], usualMorning: usualMornings[room],
                                     use: uses[room], sun: StandardRoom.sun(store, place), lockBedroom: lockBedroom, templates: templates.now, in: context, role: role)
        if let name = read?.room.name { read?.hasBridgeTV = bridgeTVs.contains(name) }
        return read
    }

    /// The same, with its devices noted, for the rows that wait there.
    func look(_ store: any HomeStore, bedtimes: UsageBedtimes?, place: HomeUsagePlace?, in context: ModelContext, role: AppRole = .current) -> StandardRoom? {
        guard var read = read(store, bedtimes: bedtimes, place: place, in: context, role: role) else { return nil }
        // A room with only a lock has no first look at its devices yet (F3.32).
        if !read.isOnlyLocks { note(read, access: store.access, isLoaded: store.triggerIDs != nil) }
        read.choices = choices(in: read.room.id)
        return read
    }
}

// MARK: From the recording (C2)

/// What a room's rows need from the recording.
nonisolated struct RoomUseWant: Equatable, Sendable {
    /// When its Good Morning scene is usually run (F3b, R3); nil where nothing asks.
    var morning: RoomScene?
    var isAlone = false
    var request: RoomUseRequest
    var place: HomeUsagePlace?
    var revision: Int
    var names: Int
    var today: Date

    /// Whether only the recording went on since.
    func isLater(than old: RoomUseWant?) -> Bool {
        guard var old else { return false }
        (old.revision, old.names) = (revision, names)
        return old == self
    }

    static func == (a: RoomUseWant, b: RoomUseWant) -> Bool {
        // A run of the scene changes when it last ran, which isn't what's asked.
        a.morning?.id == b.morning?.id && a.morning?.name == b.morning?.name && a.isAlone == b.isAlone && a.request == b.request && a.place == b.place
            && a.revision == b.revision && a.names == b.names && a.today == b.today
    }
}

extension StandardRoom {
    /// Nil until its bedtime scene is known, and without an occupancy or motion sensor. A room without a day along
    /// a timeline asks too, for whether its sensor ever detects anyone (F46).
    func want(_ usage: UsageLibrary, place: HomeUsagePlace?, today: Date) -> RoomUseWant? {
        guard night != .unknown, Self.sensesPeople(room) else { return nil }
        let morning = isBedroom ? morningScene : nil
        return RoomUseWant(morning: morning, isAlone: morning.map(home.isAlone) ?? false, request: RoomUseRequest(room, self), place: place,
                           revision: usage.revision, names: usage.namesRevision, today: today)
    }
}

/// Reads the recording for every room on Rooms at once, off the main thread: once they're all known, and
/// again when more is recorded.
@MainActor final class RoomUseReader {
    /// How long it waits for the other rooms, and between readings only because more was recorded.
    var gathers = 0.5, rests = 120.0
    private(set) var readings = 0

    private var wanted: [String: RoomUseWant] = [:]
    private var done: [String: RoomUseWant] = [:]
    private var timer: Task<Void, Never>?
    private var isReading = false
    private var last: ContinuousClock.Instant?

    func want(_ want: RoomUseWant, in room: String, _ library: UsageLibrary, _ standard: StandardSetStore) {
        guard (wanted[room] ?? done[room]) != want else { return }
        wanted[room] = want
        schedule(library, standard)
    }

    private func schedule(_ library: UsageLibrary, _ standard: StandardSetStore) {
        guard !isReading, !wanted.isEmpty else { return }
        var wait = gathers
        if let last, wanted.allSatisfy({ $1.isLater(than: done[$0]) }) { wait = max(wait, rests - (ContinuousClock.now - last) / .seconds(1)) }
        timer?.cancel()
        timer = Task {
            guard (try? await Task.sleep(for: .seconds(wait))) != nil, !Task.isCancelled else { return }
            await read(library, standard)
        }
    }

    private func read(_ library: UsageLibrary, _ standard: StandardSetStore) async {
        let batch = wanted
        (wanted, isReading) = ([:], true)
        readings += 1
        let found = await library.roomUses(batch, now: .now)
        // Until something is recorded there's no reason to wait for more.
        last = found == nil ? nil : .now
        for (room, want) in batch where wanted[room] == nil {
            done[room] = want
            standard.setUse(found?[room]?.use ?? RoomDayUse(), in: room)
            standard.setUsualMorning(found?[room]?.morning, in: room)
        }
        isReading = false
        schedule(library, standard)
    }
}

// MARK: On Rooms

/// Works the rooms out one at a time with a rest between, and none while the page scrolls (C3).
@MainActor final class RoomRowsQueue {
    var isScrolling = false
    let reader = RoomUseReader()
    private var last: Task<Void, Never>?

    func turn() async {
        let before = last
        let turn = Task {
            await before?.value
            repeat { try? await Task.sleep(for: .milliseconds(40)) } while isScrolling
        }
        last = turn
        await turn.value
    }
}

/// Keeps one room's count as its own list would have it, while Rooms shows. It draws nothing.
struct RoomRowsWatch: View, Equatable {
    let room: RoomSnapshot
    let store: any HomeStore
    let allSaved: [RoomLights]
    let queue: RoomRowsQueue
    let place: HomeUsagePlace?
    let today: Date
    let isActive: Bool

    @Environment(\.modelContext) private var context
    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    private let standard = StandardSetStore.shared

    nonisolated static func == (a: RoomRowsWatch, b: RoomRowsWatch) -> Bool {
        MainActor.assumeIsolated {
            a.room == b.room && a.allSaved.elementsEqual(b.allSaved, by: ===) && a.place == b.place && a.today == b.today && a.isActive == b.isActive
        }
    }

    private struct Look: Equatable {
        var key: StandardKey?
        var isActive: Bool
        var revision: Int?
        var names: Int?
    }

    var body: some View {
        let key = StandardKey.make(room, store: store, existing: RoomLightsEditing.find(room.id, in: allSaved), allSaved: allSaved, bedtimes: usage?.knownBedtimes,
                                   suggestions: suggestions, place: place, today: today)
        // It starts again each time Rooms comes back too, for what changed in the home that a room can't tell.
        Color.clear
            .accessibilityHidden(true)
            .task(id: Look(key: key, isActive: isActive, revision: usage?.revision, names: usage?.namesRevision)) { await work(key) }
    }

    private func work(_ key: StandardKey?) async {
        guard isActive else { return }
        // Once the bedtime scenes are read, rooms with a day have other rows.
        if key?.isLoaded == true, key?.bedtimes == nil { try? await Task.sleep(for: .seconds(5)) }
        guard !Task.isCancelled else { return }
        await queue.turn()
        // Midway through a write the home is neither as it was nor as it will be.
        guard !Task.isCancelled, standard.writing[room.id] == nil else { return }
        guard key != nil, let read = standard.look(store, bedtimes: usage?.knownBedtimes, place: place, in: context) else {
            standard.setRows([], in: room.id)
            standard.setLook(nil, in: room.id)
            suggestions?.setCovered([], in: room.id)
            return
        }
        let waiting = await read.waiting(suggestions?.suggestions(in: room.id) ?? [])
        guard !Task.isCancelled, standard.writing[room.id] == nil else { return }
        suggestions?.setCovered(waiting.covered, in: room.id)
        standard.setRows(waiting.rows, in: room.id)
        standard.setLook(waiting.look, in: room.id)
        #if DEBUG
        if room.name == SampleLivingRoom.roomName, let use = SampleLivingRoom.use { return standard.setUse(use, in: room.id) }
        if room.name == SampleMotionRoom.roomName, let use = SampleMotionRoom.use { return standard.setUse(use, in: room.id) }
        #endif
        if !read.isOnlyLocks, let usage, let want = read.want(usage, place: place, today: today) { queue.reader.want(want, in: room.id, usage, standard) }
    }
}

/// Which rows wait in a room's list, in the order it shows them, for the tap on its count (C4).
struct WaitingRowsKey: PreferenceKey {
    static let defaultValue: [AutomationList.RowID] = []
    static func reduce(value: inout [AutomationList.RowID], nextValue: () -> [AutomationList.RowID]) { value += nextValue() }
}
