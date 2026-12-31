import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// F43 - Suggestion Counts on Rooms: a card's count is what the room's own list shows (C1), the recording
/// is read for every room at once (C2), and a reading works nothing out again (C3).
@MainActor
@Suite(.serialized)
struct RoomRowsTests {
    enum Which: String, CaseIterable { case bedroom, bedroomTV, living, split, tv, standard, leftOn }

    private static func store(_ which: Which) throws -> SampleHomeStore {
        switch which {
        case .bedroom: return SampleBedroom.store(.ready)
        case .bedroomTV:
            // Lights that wait for the dark, a main one among them, and a TV (F3.21, B1, B4).
            var room = SampleBedroom.room()
            room.id = "bedroom-tv-room"
            SampleBedroom.split(&room)
            SampleBedroom.withMainLight(&room)
            room.televisions = [SampleBedroom.television]
            let store = SampleHomeStore(room: room)
            store.sceneSteps = [SampleBedroom.scene: SampleBedroom.bedtimeSteps]
            return store
        case .living: return SampleHomeStore(room: SampleLivingRoom.room(try #require(SampleHomeStore.otherRooms().first { $0.name == SampleLivingRoom.roomName })))
        case .split:
            var room = SampleLivingRoom.room(try #require(SampleHomeStore.otherRooms().first { $0.name == SampleLivingRoom.roomName }))
            room.id = "split-room"
            return SampleHomeStore(room: SampleLivingRoom.withMainLight(room))
        case .tv:
            // Split before its TV was in Apple Home, which it is now (F3.21).
            var room = SampleLivingRoom.room(try #require(SampleHomeStore.otherRooms().first { $0.name == SampleLivingRoom.roomName }))
            room.id = "tv-room"
            room = SampleLivingRoom.withMainLight(room)
            let vocabulary = AutomationVocabulary(room: room)
            room.automations = SampleLivingRoom.splitDrafts.map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
            return SampleHomeStore(room: room)
        // A room with a day whose own recorded lights are left on, and nothing turns them off (F43, L5).
        case .leftOn:
            var room = try #require(SampleHomeStore().room)
            room.id = "left-on-room"
            (room.scenes, room.automationScenes, room.automations) = ([], [], [])
            return SampleHomeStore(room: room)
        case .standard: return SampleHomeStore()
        }
    }

    private static func bedtimes() -> UsageBedtimes {
        var bedtimes = UsageBedtimes()
        bedtimes.set(UsageID.scene("Bedtime"), in: UsageID.room("Bedroom"), at: .now)
        return bedtimes
    }

    private final class Seen { var rows: [AutomationList.RowID] = [] }

    private func show(_ view: some View, _ suggestions: SuggestionStore, _ library: UsageLibrary) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view.environment(suggestions).environment(library).modelContainer(HomeData.container(inMemory: true)))
        window.makeKeyAndVisible()
        return window
    }

    /// Once it has been the same for a second and a half.
    private func settled<Value: Equatable>(_ value: () -> Value) async throws -> Value {
        var last = value(), same = 0
        for _ in 0..<150 where same < 15 {
            try await Task.sleep(for: .milliseconds(100))
            let now = value()
            same = now == last ? same + 1 : 0
            last = now
        }
        return last
    }

    /// C1, C2: worked out on Rooms with no list open, it's what the list then shows, and opening the list
    /// doesn't change it.
    @Test(arguments: Which.allCases) func theCountIsWhatTheListShows(_ which: Which) async throws {
        let standard = StandardSetStore.shared, store = try Self.store(which), room = try #require(store.room)
        let library = SampleUsage.library(), suggestions = SuggestionStore(file: nil)
        if which == .bedroomTV { library.setBedtime(UsageID.scene("Bedtime"), in: UsageID.room("Bedroom")) }
        defer { standard.setRows([], in: room.id) }
        standard.setRows([], in: room.id)
        let today = Calendar.current.startOfDay(for: .now)
        let rooms = try show(RoomRowsWatch(room: room, store: store, allSaved: [], queue: RoomRowsQueue(), place: nil, today: today, isActive: true), suggestions, library)
        for _ in 0..<100 where standard.uses[room.id] == nil && standard.listed[room.id] == nil { try await Task.sleep(for: .milliseconds(50)) }
        let count = try await settled { standard.listed[room.id] ?? [] }
        rooms.isHidden = true
        rooms.rootViewController = nil

        let seen = Seen(), builder = AutomationBuilder(writer: FoundationModelsWriter())
        let list = try show(ScrollView {
            RoomAutomationsSection(room: room, store: store, existing: nil, summaries: [], vocabulary: AutomationVocabulary(room: room), builder: builder, choice: .onDevice) { _ in }
        }.onPreferenceChange(WaitingRowsKey.self) { rows in MainActor.assumeIsolated { seen.rows = rows } }, suggestions, library)
        defer { list.isHidden = true }
        let shown = try await settled { seen.rows }
        #expect(shown.count == count.count, "\(which): \(shown) \(count)")
        #expect(Set(shown) == Set(count.map { .standard($0) }))
        #expect(standard.listed[room.id] ?? [] == count)
        if which == .tv || which == .bedroomTV { #expect(count.contains(.goByTV)) }
        if which == .bedroomTV { #expect(count.contains(.splitLights)) }
        if which == .leftOn {
            #expect(count.contains(.oneVacant))
            #expect(standard.uses[room.id]?.leftOn.isEmpty == false)
        }
        if which != .standard { #expect(!count.isEmpty, "\(which) has nothing to compare") }
    }

    /// F53, S5: a room that shows another's lock lists that lock's rows, and has the owner's count for them.
    /// The owner's list has the same ones.
    @Test func aSharedLocksRowsAreInBothRooms() async throws {
        let standard = StandardSetStore.shared
        var hall = LockUpTests.hall(), den = LockUpTests.hall([])
        (hall.id, den.id, den.name) = ("shared-lock-hall", "shared-lock-den", "Den")
        let owner = SampleHomeStore(room: hall), store = SampleHomeStore(room: den)
        for one in [owner, store] { one.siblings = [owner, store] }
        defer { for id in [hall.id, den.id] { standard.setRows([], in: id) } }
        let library = SampleUsage.library(), suggestions = SuggestionStore(file: nil), sharing = [hall.id: Set(["entry-lock"])]
        func rows(_ room: RoomSnapshot, _ store: SampleHomeStore, _ owners: [LockOwner]) async throws -> [AutomationList.RowID] {
            let seen = Seen(), builder = AutomationBuilder(writer: FoundationModelsWriter())
            let list = try show(ScrollView {
                RoomAutomationsSection(room: room, store: store, existing: nil, summaries: [], vocabulary: AutomationVocabulary(room: room), builder: builder, choice: .onDevice, owners: owners) { _ in }
            }.onPreferenceChange(WaitingRowsKey.self) { rows in MainActor.assumeIsolated { seen.rows = rows } }, suggestions, library)
            defer { list.isHidden = true }
            return try await settled { seen.rows }
        }
        let shown = try await rows(den, store, [LockOwner(room: hall, store: owner, existing: nil, vocabulary: AutomationVocabulary(room: hall), locks: ["entry-lock"])])
        #expect(shown == [.shared(hall.id, .lockUp(.lockNight)), .shared(hall.id, .lockUp(.lockLeaving))])
        #expect(standard.count(in: den.id, sharing: sharing, role: .setup) == 2 && standard.count(in: den.id, role: .setup) == 0)
        // The same where it's combined with that room's door instead of picked, and in its own room showing that door.
        den.fixtures = [RoomFixture(id: "entry-door", name: "Entry Door", kind: .contact, reachable: true, state: 0)]
        func owners(_ room: RoomSnapshot, _ shared: [String: [String]]) -> [LockOwner] {
            DoorLocks.forRoom(room, rooms: [hall, den], pairs: [den.id: ["entry-door": "entry-lock"]], shared: shared).sharing.map { id, locks in
                LockOwner(room: id == hall.id ? hall : den, store: id == hall.id ? owner : store, existing: nil, vocabulary: AutomationVocabulary(room: hall), locks: locks)
            }
        }
        #expect(try await rows(den, SampleHomeStore(room: den), owners(den, [:])) == shown)
        #expect(try await rows(hall, owner, owners(hall, [hall.id: ["entry-lock"]])) == [.standard(.lockUp(.lockNight)), .standard(.lockUp(.lockLeaving))])
        #expect(try await rows(hall, owner, []) == [.standard(.lockUp(.lockNight)), .standard(.lockUp(.lockLeaving))])
    }

    /// C1: dismissed rows don't count, nor one that was asked for, and only Setup has a count.
    @Test func whatCounts() throws {
        let den = BedroomTemplateTests.Den(), rows = den.rows
        #expect(rows.count > 1)
        den.standard.setRows(rows, in: den.roomID)
        #expect(den.standard.count(in: den.roomID, role: .setup) == rows.count)
        #expect(den.standard.count(in: den.roomID, role: .everyday) == 0 && den.standard.count(in: den.roomID, role: .kid) == 0)
        den.standard.dismiss(rows[0])
        den.standard.setRows(den.rows, in: den.roomID)
        #expect(den.standard.count(in: den.roomID, role: .setup) == den.rows.count && !den.rows.contains { $0.row == rows[0].row })
        var asked = rows[1]
        asked.tweak.isAsked = true
        den.standard.setRows([asked], in: den.roomID)
        #expect(den.standard.count(in: den.roomID, role: .setup) == 0)
        den.standard.setRows([], in: den.roomID)
        #expect(den.standard.count(in: den.roomID, role: .setup) == 0)
    }

    /// C1: a bedroom's Go by the TV counts while it shows, not once it's dismissed or added (F3.21, B1, B6).
    @Test func aBedroomsTVRowCounts() async throws {
        let den = BedroomGoByTheTVTests.den(.mixed)
        func counted() -> [StandardRow] {
            den.standard.setRows(den.rows, in: den.roomID)
            #expect(den.standard.count(in: den.roomID, role: .setup) == den.rows.count)
            return den.standard.listed[den.roomID] ?? []
        }
        let with = counted(), without = with.filter { $0 != .goByTV }
        #expect(with.count == without.count + 1 && with.contains(.splitLights))
        den.standard.dismiss(try den.plan(.goByTV))
        #expect(counted() == without)
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .goByTV }))
        #expect(counted() == with)
        await den.make(try den.plan(.goByTV))
        // They can still be split, TV or not (F3.28, B3).
        #expect(counted() == without, "\(den.rows.map(\.row))")
        await den.undo()
        #expect(counted() == with)
    }

    /// C3: a new reading, or a light that's switched, leaves the key as it was; an automation doesn't.
    @Test func aReadingWorksNothingOutAgain() throws {
        let store = try Self.store(.bedroom), standard = StandardSetStore(file: nil), today = Calendar.current.startOfDay(for: .now)
        func key(_ room: RoomSnapshot, _ role: AppRole = .setup) -> StandardKey? {
            .make(room, store: store, existing: nil, allSaved: [], bedtimes: Self.bedtimes(), suggestions: nil, place: nil, today: today, standard: standard, role: role)
        }
        let room = try #require(store.room), before = try #require(key(room))
        var later = room
        for index in later.sensors.indices { later.sensors[index].value = (later.sensors[index].value ?? 0) + 1; later.sensors[index].updated = .now.addingTimeInterval(60) }
        for index in later.lights.indices { for channel in later.lights[index].channels.indices { later.lights[index].channels[channel].isOn.toggle() } }
        #expect(later != room && key(later) == before)
        later.automations.removeLast()
        #expect(key(later) != before)
        var gained = room
        gained.televisions = SampleLivingRoom.withMainLight(room).televisions
        #expect(!gained.televisions.isEmpty && key(gained) != before)
        // One that only the Mac knows, as it's heard of and as it goes (F3l, O1).
        var bareMedia = room
        bareMedia.media = []
        #expect(key(bareMedia)?.hasOtherTV == false)
        standard.setBridgeTVs([room.name])
        #expect(key(bareMedia)?.hasOtherTV == true)
        standard.setBridgeTVs([])
        #expect(key(room, .everyday) == nil)
        var bare = room
        bare.sensors.removeAll { $0.kind == .occupancy }
        #expect(key(bare) == nil)
        standard.writing[room.id] = .fansOff
        #expect(key(room) != before)
    }

    /// C2: every room from one load, the same as each by itself.
    @Test func roomsAreReadTogether() async throws {
        let library = SampleUsage.library(), standard = StandardSetStore(file: nil), reader = RoomUseReader(), today = Calendar.current.startOfDay(for: .now)
        let request = RoomUseRequest(sensors: [SampleLivingRoom.accessory], lights: [], hasLightSensor: true, limit: 20)
        var want = RoomUseWant(request: request, place: .sample, revision: library.revision, names: library.namesRevision, today: today)
        reader.gathers = 0.05
        reader.want(want, in: "a", library, standard)
        var other = want
        other.request.limit = 5
        reader.want(other, in: "b", library, standard)
        for _ in 0..<200 where standard.uses["b"] == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(reader.readings == 1)
        let alone = await library.roomUse(request, place: .sample, now: .now)
        #expect(alone.days > 0 && standard.uses["a"] == alone)
        // The same again reads nothing, and only more recorded waits its while.
        reader.want(want, in: "a", library, standard)
        want.revision += 1
        reader.want(want, in: "a", library, standard)
        try await Task.sleep(for: .milliseconds(300))
        #expect(reader.readings == 1)
        // Something else asked about the room doesn't wait.
        want.request.limit = 7
        reader.want(want, in: "a", library, standard)
        for _ in 0..<100 where reader.readings == 1 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(reader.readings == 2)
    }

    /// C2: Rooms appears before the home has loaded, and has the place by then, as a room's list will.
    @Test func thePlaceIsKnownBeforeTheHomeLoads() throws {
        let folder = URL.temporaryDirectory.appending(path: "RoomRowsPlace-\(UUID())", directoryHint: .isDirectory), saved = HomeUsagePlaceStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(StandardRoom.place(nil, saved: saved) == nil)
        saved.save(.sample)
        #expect(StandardRoom.place(nil, saved: saved) == .sample)
        #expect(StandardRoom.place(ReadOnlyHomeStore(room: BedroomTemplateTests.Den().home.room!, home: nil), saved: saved) == .sample)
        #expect(StandardRoom.place(try Self.store(.bedroom), saved: saved) == nil)
    }

    /// C3: nothing is worked out while the page scrolls.
    @Test func itWaitsForTheScroll() async throws {
        let queue = RoomRowsQueue()
        var turns = 0
        queue.isScrolling = true
        let turn = Task { await queue.turn(); turns += 1 }
        try await Task.sleep(for: .milliseconds(250))
        #expect(turns == 0)
        queue.isScrolling = false
        await turn.value
        #expect(turns == 1)
    }

    /// C4: the tap asks for the room at its first row, opens none, and leaving forgets it.
    @Test func theTapOpensTheRoomAtTheFirst() {
        let standard = StandardSetStore(file: nil)
        standard.open(.fansOff, in: "den")
        standard.showFirst(in: "den")
        #expect(standard.showsFirst == "den" && standard.opened["den"] == nil)
        standard.leave("hall")
        #expect(standard.showsFirst == "den")
        standard.leave("den")
        #expect(standard.showsFirst == nil)
        var went: (String, String)?
        OpenSuggestion(nil) { id, name, open in went = (id, name); open() }.openFirst("shared-den", "Den")
        #expect(went?.0 == "shared-den" && went?.1 == "Den" && StandardSetStore.shared.showsFirst == "shared-den")
        StandardSetStore.shared.didShowFirst()
        #expect(StandardSetStore.shared.showsFirst == nil)
    }
}
