import CloudKit
import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// P3 - Usage Recording, Round 2: importing the log (V1a), matching devices (V1b) and the rules of
/// syncing (V1). Made-up homes only, and no iCloud.
@MainActor
struct UsageStoreTests {
    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Two days of a made-up lamp, with a sensor and a gap.
    private var events: [UsageEvent] {
        var events = [UsageEvent(kind: .baseline, at: start, accessory: "A", service: "S", room: "R", device: "light", what: "power", new: 0)]
        for minute in stride(from: 0.0, through: 2 * 24 * 60, by: 5) {
            events.append(UsageEvent(kind: .heartbeat, at: at(minute)))
            if Int(minute) % 180 == 60 {
                events.append(UsageEvent(kind: .change, at: at(minute + 1), accessory: "A", service: "S", room: "R", device: "light", what: "power",
                                         old: 0, new: 1, how: .notification))
                events.append(UsageEvent(kind: .change, at: at(minute + 4), accessory: "A", service: "S", room: "R", device: "light", what: "power",
                                         old: 1, new: 0, how: .notification))
            }
            events.append(UsageEvent(kind: .average, at: at(minute + 5), accessory: "B", service: "T", room: "R", device: "temperatureSensor",
                                     what: "temperature", new: 21 + minute / 1000, from: at(minute), to: at(minute + 5), samples: 2))
        }
        events.append(UsageEvent(kind: .gap, at: at(2900), from: at(2885), to: at(2900)))
        events.append(UsageEvent(kind: .baseline, at: at(2901), accessory: "A", service: "S", room: "R", device: "light", what: "power", new: 1))
        return events
    }

    private struct Folders {
        let root = FileManager.default.temporaryDirectory.appending(path: "UsageStoreTests-\(UUID().uuidString)")
        var home: URL { root.appending(path: "home") }
        var media: URL { root.appending(path: "media") }
    }

    /// Made off the main actor, as the app does: a store made on it does all its work there, which
    /// holds up the tests running beside these.
    private func makeStore(_ container: ModelContainer = HomeData.container(inMemory: true)) async -> UsageStore {
        await Task.detached { UsageStore(modelContainer: container) }.value
    }

    private func records(_ store: UsageStore) async -> [String: Data] {
        var records: [String: Data] = [:]
        for name in await store.names { records[name] = await store.payload(name) }
        return records
    }

    private func identity(_ name: String = "Lamp", service: String = "S", room: String = "Den") -> UsageServiceIdentity {
        UsageServiceIdentity(service: service, accessory: "A", roomName: room, accessoryName: name, serviceName: name, type: "light-type", kind: "light")
    }

    // MARK: Import

    @Test func importingInPiecesAndAgainMakesTheSameRecords() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        var file = try UsageLogFile(directory: folders.home)
        file.calendar = calendar
        let all = events
        try FileManager.default.createDirectory(at: folders.media, withIntermediateDirectories: true)

        // As it's written: a few lines at a time, read after each.
        let live = await makeStore()
        for from in stride(from: 0, to: all.count, by: 97) {
            try file.append(Array(all[from..<min(from + 97, all.count)]))
            _ = try await live.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        }
        // All at once, and in small steps.
        let whole = await makeStore()
        let status = try await whole.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        let stepped = await makeStore()
        _ = try await stepped.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000), chunk: 700)
        #expect(status.lines == all.count && status.unreadable == 0 && status.waiting == 0)
        let expected = await records(whole)
        #expect(await records(live) == expected)
        #expect(await records(stepped) == expected)

        // Nothing new: nothing read, nothing to send.
        for name in await whole.names { try await whole.sent(name, payload: expected[name], systemFields: Data([1])) }
        let again = try await whole.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        #expect(again.lines == status.lines)
        #expect(await whole.pending().saves.isEmpty)

        // Lost its place: reads it all again, into the same records rather than on top of them.
        try await whole.setValue("import", nil)
        _ = try await whole.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        #expect(await records(whole) == expected)
    }

    /// How each re-read went, and the hub's changes, are in the log only (P3g, E3).
    @Test func linesAboutRereadsAndTheHubDontChangeWhatsImported() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        // They come after each heartbeat, in the time that wasn't recorded, and last of all.
        let checked = events.flatMap { event in
            guard event.kind == .heartbeat || event.kind == .gap else { return [event] }
            return [event, UsageEvent(kind: .reread, at: event.at.addingTimeInterval(110), asked: 3, answered: 2, failed: 1, skipped: 1,
                                      errors: ["HMErrorDomain 4": 2], timedOut: 1, hub: .connected),
                    UsageEvent(kind: .hub, at: event.at.addingTimeInterval(130), hub: .disconnected)]
        } + [UsageEvent(kind: .hub, at: at(2950), hub: .connected)]
        #expect(checked.count > events.count + 1000)
        var results: [(status: UsageImportStatus, records: [String: Data])] = []
        for (name, lines) in [("plain", events), ("checked", checked)] {
            let folder = folders.root.appending(path: name)
            var file = try UsageLogFile(directory: folder)
            file.calendar = calendar
            try file.append(lines)
            let store = await makeStore()
            let status = try await store.importLogs(home: folder, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
            results.append((status, await records(store)))
        }
        #expect(results[0].status == results[1].status && results[1].status.unreadable == 0)
        #expect(results[0].records == results[1].records && !results[0].records.isEmpty)
    }

    @Test func aLineStillBeingWrittenWaitsAndOneCutShortIsCounted() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        var file = try UsageLogFile(directory: folders.home)
        file.calendar = calendar
        try file.append([events[0]])
        let handle = try FileHandle(forWritingTo: file.url(for: start))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"at":"20"#.utf8))
        try handle.close()
        let store = await makeStore()
        func pass() async throws -> UsageImportStatus {
            try await store.importLogs(home: folders.home, media: folders.media, identities: [], calendar: calendar, now: at(1))
        }
        let first = try await pass()
        #expect(first.lines == 1 && first.waiting == 9)
        // The recorder starts its next line on its own, which ends the one cut short.
        try file.append([UsageEvent(kind: .heartbeat, at: at(1))])
        let before = try Data(contentsOf: file.url(for: start))
        let second = try await pass()
        #expect(second.lines == 3 && second.unreadable == 1 && second.waiting == 0)
        // The log itself is never changed.
        #expect(try Data(contentsOf: file.url(for: start)) == before)
    }

    @Test func aFinishedDayGetsItsTotalsAndOldSpansGo() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        var file = try UsageLogFile(directory: folders.home)
        file.calendar = calendar
        try file.append(events)
        let store = await makeStore()
        func pass(_ now: Date) async throws { _ = try await store.importLogs(home: folders.home, media: folders.media, identities: [], calendar: calendar, now: now) }
        try await pass(at(3000))
        let days = await store.names.filter { $0.hasPrefix("day-") }
        // The last day isn't over yet.
        let last = "day-" + UsageDate(containing: at(2901), calendar: calendar).name(calendar)
        #expect(!days.isEmpty && !days.contains(last))
        let totals = await store.day(days[1])?.totals[UsageID.home("S")]?["on"]
        #expect(totals?.seconds == 8 * 180 && totals?.count == 8 && totals?.recorded == 24 * 3600)

        // One that iCloud has is marked for deleting there; one it never had just goes.
        let blocks = await store.names.filter { $0.hasPrefix("block-") }
        try await store.sent(blocks[0], payload: nil, systemFields: Data([1]))
        try await pass(at(3000).addingTimeInterval(UsageStore.keep + 24 * 3600))
        #expect(await store.names.filter { $0.hasPrefix("block-") }.isEmpty)
        #expect(await store.pending().deletes == [blocks[0]])
        #expect(await store.names.filter { $0.hasPrefix("day-") } == days)
    }

    @Test func recordingAgainAfterItWasClearedReadsTheWholeLogBack() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        var file = try UsageLogFile(directory: folders.home)
        file.calendar = calendar
        let all = events
        try file.append(Array(all.dropLast(2)))
        let store = await makeStore()
        func pass(_ store: UsageStore) async throws {
            _ = try await store.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        }
        try await pass(store)
        try await store.clear()
        #expect(await store.names.isEmpty)
        try file.append(Array(all.suffix(2)))
        try await pass(store)
        let fresh = await makeStore()
        try await pass(fresh)
        #expect(await records(store) == records(fresh))
    }

    @Test func aDamagedBlockIsMadeAgainFromTheLogOrLeftAlone() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        var file = try UsageLogFile(directory: folders.home)
        file.calendar = calendar
        let all = events
        try file.append(Array(all.dropLast(2)))
        let container = HomeData.container(inMemory: true), damaged = Data([1, 2, 3])
        func pass(_ store: UsageStore) async throws {
            _ = try await store.importLogs(home: folders.home, media: folders.media, identities: [identity()], calendar: calendar, now: at(3000))
        }
        let first = await makeStore(container)
        try await pass(first)
        let good = await records(first)
        let last = try #require(good.keys.filter { $0.hasPrefix("block-") }.max())
        let day = try #require(good.keys.filter { $0.hasPrefix("day-") }.min())
        try await first.received([.init(name: last, payload: damaged, systemFields: Data([1]))], deleted: [])

        // The next launch, with the whole log: as it was.
        let second = await makeStore(container)
        try await pass(second)
        #expect(await records(second) == good)

        // Again, but the log is shorter than what was read from it: what's stored stays, even when
        // more lines come for the same block, and so do the totals.
        try await second.received([.init(name: last, payload: damaged, systemFields: Data([1]))], deleted: [])
        let name = file.url(for: start)
        try FileManager.default.moveItem(at: name, to: folders.root.appending(path: "gone"))
        try file.append(Array(all.suffix(2)))
        let third = await makeStore(container)
        try await pass(third)
        #expect(await third.payload(last) == damaged)
        #expect(await third.payload(day) == good[day])
    }

    // MARK: Matching (V1b)

    private func entry(_ match: UsageDirectory.Match) -> UsageDirectory.Entry? { if case .found(let entry) = match { entry } else { nil } }

    @Test func theSameDeviceMatchesByRoomNameAndTypeWhateverItsID() {
        var directory = UsageDirectory()
        directory.update(with: [identity(service: "mac-1")])
        // Another device's IDs, a stray space, another case and a decomposed accent.
        let here = UsageKeys([identity(" lamp ", service: "pad-1", room: "DEN")])
        #expect(entry(directory.match("pad-1", in: here))?.id == UsageID.home("mac-1"))
        #expect(UsageServiceIdentity.normalized("Cafe\u{301}  Lamp") == UsageServiceIdentity.normalized("caf\u{E9} lamp"))
        #expect(directory.match("pad-1", in: UsageKeys([identity("Other", service: "pad-1")])) == .missing)
    }

    @Test func aRenameOrMoveKeepsTheHistory() {
        var directory = UsageDirectory()
        directory.update(with: [identity(service: "mac-1")])
        directory.update(with: [identity("Reading Lamp", service: "mac-1", room: "Loft")])
        let here = UsageKeys([identity("Reading Lamp", service: "pad-1", room: "Loft")])
        #expect(entry(directory.match("pad-1", in: here))?.id == UsageID.home("mac-1"))
        #expect(directory.devices.count == 1)
        // The old name is free for another device, and one that's gone doesn't clash with it.
        #expect(directory.match("pad-2", in: UsageKeys([identity(service: "pad-2")])) == .missing)
        directory.update(with: [identity("Reading Lamp", service: "mac-9", room: "Loft")])
        #expect(entry(directory.match("pad-1", in: here))?.id == UsageID.home("mac-9"))
        #expect(directory.devices.count == 2 && directory.duplicateCount == 0)
    }

    @Test func aSharedNameOnEitherSideMatchesNeither() {
        var twins = UsageDirectory()
        twins.update(with: [identity(service: "mac-1"), identity(service: "mac-2")])
        #expect(twins.match("pad-1", in: UsageKeys([identity(service: "pad-1")])) == .duplicate)
        #expect(twins.duplicateCount == 2)
        var one = UsageDirectory()
        one.update(with: [identity(service: "mac-1")])
        #expect(one.match("pad-1", in: UsageKeys([identity(service: "pad-1"), identity(service: "pad-2")])) == .duplicate)
    }

    @Test func noNameOrPlainIDIsInWhatSyncs() async throws {
        let folders = Folders()
        defer { try? FileManager.default.removeItem(at: folders.root) }
        try UsageLogFile(directory: folders.home).append(events.map { event in
            var event = event
            if event.service == "S" { event.service = "SERVICE-UUID-1"; event.accessory = "ACCESSORY-UUID-1"; event.room = "ROOM-UUID-1" }
            return event
        })
        let store = await makeStore()
        _ = try await store.importLogs(home: folders.home, media: folders.media,
                                       identities: [identity("Secret Lamp", service: "SERVICE-UUID-1", room: "Secret Room")], calendar: calendar, now: at(3000))
        let records = await records(store)
        #expect(records.count > 5)
        for (name, payload) in records {
            #expect(name.wholeMatch(of: /block-\d+|day-\d{4}-\d\d-\d\d|directory|heartbeat/) != nil)
            let text = String(decoding: try (payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
            for word in ["Secret", "secret", "UUID"] { #expect(!text.contains(word)) }
        }
    }

    // MARK: Syncing (V1)

    @Test func whatICloudRefusedIsPutRight() {
        #expect(UsageSyncFix(.serverRecordChanged) == .keepOurs)
        #expect(UsageSyncFix(.unknownItem) == .sendAsNew)
        #expect(UsageSyncFix(.zoneNotFound) == .makeZone)
        #expect(UsageSyncFix(.quotaExceeded) == .storageFull)
        // Deleted in iCloud's settings: never uploaded again on its own.
        #expect(UsageSyncFix(.userDeletedZone) == .deletedByUser)
        #expect(UsageSyncFix(.networkFailure) == .later)
    }

    /// What a sync said, in order.
    private actor Said {
        var statuses: [UsageSyncStatus?] = []
        var newData = 0
        func add(_ status: UsageSyncStatus?, _ hasNewData: Bool) {
            statuses.append(status)
            if hasNewData { newData += 1 }
        }
    }

    /// A sync with no iCloud behind it, over a store with one record iCloud already has.
    private func sync(_ role: UsageSync.Role) async throws -> (sync: UsageSync, store: UsageStore, said: Said) {
        let store = await makeStore(), said = Said()
        try await store.received([.init(name: "block-1", payload: Data([1]), systemFields: Data([9]))], deleted: [])
        return (UsageSync(store: store, role: role) { await said.add($0, $1) }, store, said)
    }

    @Test func aConflictSendsTheMacsOwnAgain() async throws {
        let (sync, store, _) = try await sync(.writer)
        #expect(try await !sync.refused([.init(name: "block-1", code: .serverRecordChanged, systemFields: Data([5]))]))
        // On top of iCloud's version, with its own content.
        #expect(await store.pending().saves == ["block-1"])
        #expect(await store.outgoing(["block-1"])["block-1"]?.systemFields == Data([5]))
        #expect(await store.payload("block-1") == Data([1]))
        // Gone there: sent as a new one.
        #expect(try await !sync.refused([.init(name: "block-1", code: .unknownItem)]))
        #expect(await store.outgoing(["block-1"])["block-1"]?.systemFields == nil)
        #expect(try await sync.refused([.init(name: "block-1", code: .quotaExceeded)]))
    }

    @Test func anotherAccountGetsItAllFromTheMacAndClearsTheOthers() async throws {
        let mac = try await sync(.writer)
        try await mac.sync.happened(.switchedAccounts)
        #expect(await mac.store.pending().saves == ["block-1"])
        #expect(await mac.store.outgoing(["block-1"])["block-1"]?.systemFields == nil)
        #expect(await mac.said.statuses == [.waiting])
        // It asks what's in the new account before it sends.
        #expect(UsageSyncSteps.make(.switchedAccounts, role: .writer, paused: false).asksFirst)
        #expect(UsageSyncSteps.make(.signedIn, role: .writer, paused: false).asksFirst)

        let pad = try await sync(.reader)
        try await pad.sync.happened(.signedOut)
        #expect(await pad.store.names.isEmpty)
        #expect(await pad.said.statuses == [.noAccount])
        #expect(await pad.said.newData == 1)
    }

    @Test func aZoneThatWentIsMadeAgainUnlessSomeoneDeletedIt() async throws {
        let lost = try await sync(.writer)
        #expect(try await !lost.sync.refused([.init(name: "block-1", code: .zoneNotFound)]))
        #expect(await lost.store.pending().saves == ["block-1"])
        #expect(await lost.store.value(UsageSync.pausedKey) == nil)
        #expect(UsageSyncSteps.make(.zoneGone, role: .writer, paused: false) == UsageSyncSteps(sendsAll: true, makesZone: true))

        let deleted = try await sync(.writer)
        // Whatever else was refused with it.
        _ = try await deleted.sync.refused([.init(name: "block-1", code: .serverRecordChanged), .init(name: "block-2", code: .userDeletedZone)])
        #expect(await deleted.said.statuses == [.deletedByUser])
        #expect(await deleted.store.value(UsageSync.pausedKey) != nil)
        #expect(await deleted.store.pending().saves.isEmpty)

        let pad = try await sync(.reader)
        try await pad.sync.happened(.deletedByUser)
        #expect(await pad.store.names.isEmpty)
        #expect(await pad.store.value(UsageSync.pausedKey) == nil)
    }

    @Test func aPausedMacSendsNothingUntilAsked() async throws {
        for change in UsageSyncChange.allCases where ![.deletedByUser, .signedOut, .resumed].contains(change) {
            #expect(UsageSyncSteps.make(change, role: .writer, paused: true) == UsageSyncSteps())
        }
        let (sync, store, said) = try await sync(.writer)
        // Not paused: nothing to resume.
        try await sync.happened(.resumed)
        #expect(await store.pending().saves.isEmpty)
        try await sync.happened(.deletedByUser)
        try await sync.happened(.zoneGone)
        #expect(await store.pending().saves.isEmpty)
        #expect(await store.value(UsageSync.pausedKey) != nil)
        try await sync.happened(.resumed)
        #expect(await store.value(UsageSync.pausedKey) == nil)
        #expect(await store.pending().saves == ["block-1"])
        #expect(await said.statuses == [.deletedByUser, .waiting])
        #expect(UsageSyncSteps.make(.resumed, role: .writer, paused: true).makesZone)
    }

    @Test func aRecordChangedWhileItWasSentIsSentAgain() async throws {
        let store = await makeStore()
        try await store.received([.init(name: "block-1", payload: Data([1]), systemFields: Data([9]))], deleted: [])
        #expect(await store.pending().saves.isEmpty)
        try await store.keepOurs("block-1", systemFields: Data([2]))
        try await store.sent("block-1", payload: Data([0]), systemFields: Data([3]))
        #expect(await store.pending().saves == ["block-1"])
        try await store.sent("block-1", payload: Data([1]), systemFields: Data([4]))
        #expect(await store.pending().saves.isEmpty)
        #expect(await store.outgoing(["block-1"])["block-1"]?.systemFields == Data([4]))
        // Another account: everything goes again, as new.
        try await store.sendAll()
        #expect(await store.pending().saves == ["block-1"])
        #expect(await store.outgoing(["block-1"])["block-1"]?.systemFields == nil)
        try await store.received([], deleted: ["block-1"])
        #expect(await store.names.isEmpty)
    }

    @Test func aRecordsPayloadIsEncryptedAndComesBack() throws {
        let record = UsageSync.record("block-7", .init(payload: Data([1, 2, 3]), systemFields: nil))
        #expect(record.recordID.recordName == "block-7" && record.recordID.zoneID == UsageSync.zoneID)
        // Only in `encryptedValues`; no plain field.
        #expect(record.encryptedValues[UsageSync.payloadKey] as? Data == Data([1, 2, 3]))
        #expect(record[UsageSync.payloadKey] == nil)
        let incoming = try #require(UsageSync.incoming(record))
        #expect(incoming.name == "block-7" && incoming.payload == Data([1, 2, 3]))
        let again = UsageSync.record("block-7", .init(payload: Data([4]), systemFields: incoming.systemFields))
        #expect(again.recordID == record.recordID && again.recordType == UsageSync.recordType)
    }

    // MARK: The entitlement check

    @Test func aBuildThatIsntSignedForICloudNeverSyncs() async {
        #expect(!AppEntitlements.hasContainer(AppEntitlements.usageContainer))
        #expect(AppEntitlements.containers(in: Data()).isEmpty)
        #expect(AppEntitlements.containers(in: Data(repeating: 0xFF, count: 200)).isEmpty)
        let store = await makeStore()
        let status = await withCheckedContinuation { continuation in
            let sync = UsageSync(store: store, role: .reader) { status, _ in continuation.resume(returning: status) }
            Task { await sync.start() }
        }
        #expect(status == .notSetUp)
    }

    @Test func theContainersAreReadFromTheSignature() throws {
        func big(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        func little(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func program(_ entitlements: [String: Any]) throws -> Data {
            let list = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            // A header with one load command, for a signature that holds one blob.
            var data = [0xFEED_FACF, 0, 0, 2, 1, 16, 0, 0].map(little).reduce(Data(), +)
            data += [0x1D, 16, 48, 0].map(little).reduce(Data(), +)
            data += [0xFADE_0CC0, 0, 1, 5, 20].map(big).reduce(Data(), +)
            return data + big(0xFADE_7171) + big(UInt32(list.count + 8)) + list
        }
        let id = AppEntitlements.usageContainer, containers = "com.apple.developer.icloud-container-identifiers"
        #expect(try AppEntitlements.containers(in: program([containers: [id], "com.apple.developer.icloud-services": ["CloudKit"]])) == [id])
        #expect(try AppEntitlements.containers(in: program([containers: [id]])).isEmpty)
        #expect(try AppEntitlements.containers(in: program(["com.apple.developer.homekit": true])).isEmpty)
    }
}
