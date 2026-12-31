import CloudKit
import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// Marked changes and their record (F47, M2 to M4 and M13), with made-up devices.
@MainActor
struct MarkedChangesTests {
    nonisolated private static let mist = UsageID.home("mist"), other = UsageID.home("other")

    nonisolated private static func at(_ second: Double) -> Date { Date(timeIntervalSince1970: 1_770_000_000 + second) }

    nonisolated private static func change(_ id: String, _ day: Int, _ kind: MarkedChangeKind = .distilledWater, name: String? = nil, device: String = mist) -> MarkedChange {
        MarkedChange(id: id, device: device, day: day, kind: kind.rawValue, name: name, at: 0)
    }

    nonisolated private static func all(_ changes: [(MarkedChange, Double)]) -> UsageMarkedChanges {
        changes.reduce(into: UsageMarkedChanges()) { $0.set($1.0, at: at($1.1)) }
    }

    // MARK: What can be marked (M2, M3)

    @Test func eachKindOfDeviceHasItsOwnChoices() {
        #expect(MarkedChangeKind.choices(for: .humidifier).map(\.name) == ["Distilled Water", "Tap Water", "Cleaned", "Moved", "Other…"])
        #expect(MarkedChangeKind.choices(for: .purifier).map(\.name) == ["New Filter", "Cleaned", "Moved", "Other…"])
        #expect(MarkedChangeKind.choices(for: .light).isEmpty)
    }

    @Test func onlyOtherHasAName() {
        let changes = Self.all([(Self.change("a", 20270305, .other, name: "  Lid off  "), 0), (Self.change("b", 20270304, .cleaned, name: "Not kept"), 0), (Self.change("c", 20270303, .other, name: String(repeating: "x", count: 60)), 0),
                                (Self.change("d", 20270302, .other), 0)]).all
        #expect(changes.map(\.name) == ["Lid off", nil, String(repeating: "x", count: MarkedChange.longestName), nil])
        #expect(changes[0].title == "Lid off" && changes[1].title == "Cleaned" && changes[3].title == "Change")
        // One of a newer version's kinds still has a row.
        #expect(MarkedChange(id: "e", device: Self.mist, day: 20270301, kind: "polished", at: 0).title == "Change")
    }

    @Test func theDatesGoBackAsFarAsReadingsAndNotPastToday() {
        let calendar = HomeUsageTests.calendar(), days = MarkedChange.days(now: HomeUsageTests.date(3, 8, 23, 59), calendar: calendar)
        #expect(days.upperBound == HomeUsageTests.date(3, 8, 0))
        #expect(calendar.dateComponents([.day], from: days.lowerBound, to: days.upperBound).day == 182)
    }

    @Test func aDayIsTheSameOneInAnyZoneOrCalendar() throws {
        let home = HomeUsageTests.calendar(), away = HomeUsageTests.calendar("Pacific/Auckland")
        let day = MarkedChange.day(HomeUsageTests.date(3, 5, 23, 30), home)
        #expect(day == 20270305)
        #expect(MarkedChange.date(day, home) == HomeUsageTests.date(3, 5, 0))
        #expect(try away.dateComponents([.month, .day], from: #require(MarkedChange.date(day, away))) == DateComponents(month: 3, day: 5))
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = home.timeZone
        #expect(MarkedChange.day(HomeUsageTests.date(3, 5, 12), buddhist) == day && MarkedChange.date(day, buddhist) == HomeUsageTests.date(3, 5, 0))
        #expect(MarkedChange.date(20270230, home) == nil)
    }

    @Test func theyreNewestFirstAndEditedByThemselves() {
        var changes = Self.all([(Self.change("a", 20270301), 0), (Self.change("b", 20270305, .tapWater), 1), (Self.change("c", 20270305, .cleaned), 2), (Self.change("d", 20270304, device: Self.other), 3)])
        #expect(changes.all.map(\.id) == ["c", "b", "d", "a"])
        #expect(changes.of(Self.mist).map(\.id) == ["c", "b", "a"] && changes.of(Self.mist).first?.title == "Cleaned")
        // Another day for one, and only that one.
        changes.set(Self.change("a", 20270306), at: Self.at(10))
        #expect(changes.of(Self.mist).map(\.id) == ["a", "c", "b"] && changes.of(Self.other).map(\.day) == [20270304])
        changes.delete("a", at: Self.at(11))
        #expect(changes.of(Self.mist).map(\.id) == ["c", "b"] && changes.of(Self.other).count == 1)
    }

    // MARK: Two devices (M4)

    @Test func theLatestEditStandsWhicheverSideAsks() {
        let start = Self.all([(Self.change("a", 20270301), 0), (Self.change("b", 20270302), 0)])
        var pad = start, phone = start
        pad.set(Self.change("a", 20270303), at: Self.at(10))
        phone.set(Self.change("a", 20270304), at: Self.at(20))
        pad.set(Self.change("b", 20270305), at: Self.at(30))
        phone.set(Self.change("c", 20270306), at: Self.at(5))
        let both = pad.merged(with: phone)
        #expect(both == phone.merged(with: pad))
        #expect(Dictionary(uniqueKeysWithValues: both.all.map { ($0.id, $0.day) }) == ["a": 20270304, "b": 20270305, "c": 20270306])
        // A clock that's behind still makes a later edit.
        var late = both
        late.set(Self.change("a", 20270307), at: Self.at(-500))
        #expect(late.merged(with: both).all.first { $0.id == "a" }?.day == 20270307 && both.merged(with: late) == late)
        // The same second: both end up with the same one.
        var one = start, two = start
        one.set(Self.change("a", 20270310), at: Self.at(50))
        two.set(Self.change("a", 20270311), at: Self.at(50))
        #expect(one.merged(with: two) == two.merged(with: one))
    }

    @Test func aDeletedOneStaysDeleted() throws {
        let start = Self.all([(Self.change("a", 20270301, .other, name: "Lid off"), 0)])
        var pad = start, phone = start
        pad.delete("a", at: Self.at(10))
        // Not even by an edit elsewhere that came later, or by an older copy.
        phone.set(Self.change("a", 20270304), at: Self.at(20))
        #expect(pad.merged(with: phone).all.isEmpty && phone.merged(with: pad).all.isEmpty && pad.merged(with: phone) == phone.merged(with: pad))
        #expect(pad.merged(with: start) == pad && start.merged(with: pad) == pad)
        pad.set(Self.change("a", 20270305), at: Self.at(30))
        #expect(pad.all.isEmpty)
        // Its name and device went with it.
        let text = String(decoding: try JSONEncoder().encode(pad), as: UTF8.self)
        #expect(!text.contains("Lid") && !text.contains(Self.mist))
    }

    // MARK: The record (M4, M13)

    private func makeStore(_ container: ModelContainer = HomeData.container(inMemory: true)) async -> UsageStore {
        await Task.detached { UsageStore(modelContainer: container) }.value
    }

    private func incoming(_ value: some Encodable, _ name: String = UsageStore.changesName) throws -> UsageStore.Incoming {
        .init(name: name, payload: try UsagePayload.encode(value), systemFields: Data([1]))
    }

    @Test func itsSentWithOnlyTheNameAsText() async throws {
        let store = await makeStore()
        try await store.askedForShared()
        #expect(await store.knowsChanges)
        #expect(try await store.changeMarked { $0.set(Self.change("a", 20270301, .other, name: "Lid off"), at: Self.at(0)) })
        #expect(await store.pending().saves == [UsageStore.changesName])
        #expect(UsageSync(store: store, role: .reader) { _, _ in }.isSent(UsageStore.changesName))
        let payload = try #require(await store.payload(UsageStore.changesName))
        let text = String(decoding: try (payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
        #expect(text.contains("Lid off") && text.contains(Self.mist) && !text.contains("\"mist\""))
        // Nothing new isn't sent again.
        try await store.received([incoming(await store.changes())], deleted: [])
        #expect(await store.pending().saves.isEmpty)
        #expect(try await store.changeMarked { $0.delete("none", at: Self.at(5)) })
        #expect(await store.pending().saves.isEmpty)
    }

    @Test func twoDevicesCopiesArePutTogether() async throws {
        let store = await makeStore()
        _ = try await store.changeMarked { $0.set(Self.change("a", 20270301), at: Self.at(0)) }
        let sync = UsageSync(store: store, role: .reader) { _, _ in }
        let theirs = Self.all([(Self.change("b", 20270302), 0)])
        #expect(try await !sync.refused([.init(name: UsageStore.changesName, code: .serverRecordChanged, systemFields: Data([1]), incoming: incoming(theirs))]))
        #expect(await store.changes().all.map(\.id) == ["b", "a"])
        #expect(await store.pending().saves == [UsageStore.changesName])
        // Deleted there: gone here, and nothing to send once both are the same.
        var deleted = await store.changes()
        deleted.delete("a", at: Self.at(10))
        try await store.received([incoming(deleted)], deleted: [])
        #expect(await store.changes().all.map(\.id) == ["b"])
        #expect(await store.pending().saves.isEmpty)
        // An older copy doesn't bring it back, and is put right.
        try await store.received([incoming(theirs.merged(with: Self.all([(Self.change("a", 20270301), 0)])))], deleted: [])
        #expect(await store.changes().all.map(\.id) == ["b"])
        #expect(await store.pending().saves == [UsageStore.changesName])
    }

    /// A version from before F47 keeps a record it doesn't know as it came, and doesn't send it (M13). This
    /// one reads it, edits it and puts it together with iCloud's.
    @Test func oneAnOlderVersionReceivedIsRead() async throws {
        let container = HomeData.container(inMemory: true), context = ModelContext(container)
        let record = UsageRecord(name: UsageStore.changesName)
        record.payload = try UsagePayload.encode(Self.all([(Self.change("a", 20270301), 0)]))
        record.systemFields = Data([1])
        context.insert(record)
        // It asked for the shared ones it knew then.
        try context.save()
        let store = await makeStore(container)
        #expect(await store.knowsChanges)
        #expect(await store.changes().all.map(\.id) == ["a"])
        #expect(await store.pending().saves.isEmpty)
        try await store.received([incoming(Self.all([(Self.change("a", 20270303), 10), (Self.change("b", 20270302), 0)]))], deleted: [])
        #expect(await store.changes().all.map(\.day) == [20270303, 20270302])
        #expect(await store.pending().saves.isEmpty)
        #expect(try await store.changeMarked { $0.delete("b", at: Self.at(20)) })
        #expect(await store.changes().all.map(\.id) == ["a"])
        #expect(await store.pending().saves == [UsageStore.changesName])
    }

    /// The older version's side of that: it's kept as it came, and never sent back.
    @Test func aRecordThatIsntKnownIsntSent() async throws {
        let store = await makeStore(), later = "later"
        let payload = try UsagePayload.encode(Self.all([(Self.change("a", 20270301), 0)]))
        try await store.received([.init(name: later, payload: payload, systemFields: Data([1]))], deleted: [])
        #expect(await store.payload(later) == payload)
        #expect(await store.pending().saves.isEmpty)
        #expect(!UsageSync(store: store, role: .reader) { _, _ in }.isSent(later))
    }

    @Test func aNewerVersionsRecordIsntWrittenOver() async throws {
        let store = await makeStore()
        try await store.askedForShared()
        let newer = try incoming(UsageMarkedChanges(version: 2))
        try await store.received([newer], deleted: [])
        #expect(try await !store.changeMarked { $0.set(Self.change("a", 20270301), at: Self.at(0)) })
        #expect(await store.payload(UsageStore.changesName) == newer.payload)
        #expect(await !store.knowsChanges)
        #expect(await store.changes().isEmpty)
    }

    /// What wasn't sent waits until this version can read iCloud's again.
    @Test func aNewerVersionsRecordKeepsWhatWasntSent() async throws {
        let store = await makeStore(), newer = try incoming(UsageMarkedChanges(version: 2))
        _ = try await store.changeMarked { $0.set(Self.change("a", 20270301), at: Self.at(0)) }
        try await store.received([newer], deleted: [])
        #expect(await store.payload(UsageStore.changesName) == newer.payload)
        #expect(await store.pending().saves.isEmpty)
        // Also where sending it is refused for the newer one, and again.
        try await store.mergeShared(newer)
        try await store.received([incoming(Self.all([(Self.change("b", 20270302), 0)]))], deleted: [])
        #expect(await store.changes().all.map(\.id) == ["b", "a"])
        #expect(await store.pending().saves == [UsageStore.changesName])
    }

    /// Signed out before they were sent, they wait for iCloud's answer. What came from there goes.
    @Test func whatWasntSentIsKeptOverSigningOut() async throws {
        let store = await makeStore()
        try await store.received([incoming(Self.all([(Self.change("theirs", 20270301), 0)]))], deleted: [])
        try await store.clear()
        #expect(await store.changes().isEmpty)
        try await store.askedForShared()
        #expect(await store.changes().isEmpty)
        _ = try await store.changeMarked { $0.set(Self.change("a", 20270302), at: Self.at(0)) }
        try await store.clear()
        #expect(await store.changes().isEmpty)
        #expect(await !store.knowsChanges)
        _ = try await store.changeMarked { $0.set(Self.change("b", 20270303), at: Self.at(1)) }
        try await store.clear()
        try await store.received([incoming(Self.all([(Self.change("c", 20270304), 0)]))], deleted: [])
        #expect(await store.changes().all.map(\.id) == ["c", "b", "a"])
        #expect(await store.pending().saves == [UsageStore.changesName])
    }

    // MARK: Marking (M2, M3)

    @Test func eachDeviceItsAlsoOnHasItsOwn() async {
        let library = UsageLibrary(keys: UsageKeys()) { _, _ in UsageSnapshot() }
        library.mark([Self.change("a", 20270301), Self.change("b", 20270301, device: Self.other)], at: Self.at(0))
        #expect(library.marked.of(Self.mist).map(\.id) == ["a"] && library.marked.of(Self.other).map(\.id) == ["b"])
        library.mark([Self.change("a", 20270304)], at: Self.at(1))
        library.deleteMarked("b", at: Self.at(2))
        #expect(library.marked.of(Self.mist).map(\.day) == [20270304] && library.marked.of(Self.other).isEmpty)
    }

    @Test func theMacsIDIsFoundByTheServicesKey() async {
        let library = SampleUsage.library(), humidifier = "00000000-0000-0000-0000-000000000122"
        #expect(await library.markedDevices([humidifier], .humidifier) == [humidifier: UsageID.home(humidifier)])
        #expect(await library.markedDevices([humidifier], .purifier).isEmpty)
        #expect(await library.markedDevices([humidifier], .light).isEmpty)
        #expect(await library.markedDevices(["nothing"], .humidifier).isEmpty)
    }

    /// Only a humidifier or a purifier (M1).
    @Test func onlyAHumidifierOrPurifierHasChanges() throws {
        let store = SampleHomeStore(), rooms = store.homeRooms
        let bedroom = try #require(rooms.first { $0.name == "Bedroom" })
        let air = RoomArrangement.arrange(bedroom, RoomChoices()).air
        let kinds = air.compactMap { MarkableDevice($0, in: bedroom, choices: RoomChoices())?.kind }
        #expect(Set(kinds) == [.humidifier, .purifier])
        #expect(bedroom.lights.allSatisfy { MarkableDevice($0, in: bedroom, choices: RoomChoices()) == nil })
    }
}
