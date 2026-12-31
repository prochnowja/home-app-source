import CloudKit
import Foundation

/// How usage syncing is doing, for Settings and the Usage page.
nonisolated enum UsageSyncStatus: Equatable, Sendable {
    /// This build isn't signed for the app's iCloud container (the simulator, an unsigned build).
    case notSetUp
    /// No iCloud account on this device.
    case noAccount
    case waiting
    case upToDate(Date)
    case storageFull
    /// Someone deleted the app's data in iCloud's settings, so it isn't uploaded again until asked.
    case deletedByUser
    case failed
}

/// What to do about a record iCloud refused, as rules. Network trouble, limits and a busy zone
/// aren't here: the engine tries those again itself.
nonisolated enum UsageSyncFix: Equatable, Sendable {
    /// iCloud has another version: only the Mac writes, so its own goes on top. For a shared record the
    /// two are put together.
    case keepOurs
    /// The zone is gone: make it and send everything.
    case makeZone
    /// The record is gone: send it as a new one.
    case sendAsNew
    case storageFull
    case deletedByUser
    /// It stays marked as not sent, and goes again with the next pass over the log.
    case later

    init(_ code: CKError.Code) {
        self = switch code {
        case .serverRecordChanged: .keepOurs
        case .zoneNotFound: .makeZone
        case .unknownItem: .sendAsNew
        case .quotaExceeded: .storageFull
        case .userDeletedZone: .deletedByUser
        default: .later
        }
    }
}

/// Something that happened to the account or to the zone in iCloud.
nonisolated enum UsageSyncChange: CaseIterable, Sendable {
    case signedIn, signedOut, switchedAccounts
    /// The app's data was deleted in iCloud's settings.
    case deletedByUser
    /// The zone went some other way, or was never made.
    case zoneGone
    /// Someone asked for it to be sent again after deleting it.
    case resumed
}

/// What a device does about a change, as rules: `UsageSync` only carries them out.
nonisolated struct UsageSyncSteps: Equatable, Sendable {
    /// Drops what's here: it came from iCloud.
    var clears = false
    /// Everything goes again, as new.
    var sendsAll = false
    var makesZone = false
    /// Nothing is sent until iCloud has said what happened there.
    var asksFirst = false
    /// Stops sending until asked (true), or starts again (false).
    var pauses: Bool?
    var status: UsageSyncStatus?

    static func make(_ change: UsageSyncChange, role: UsageSync.Role, paused: Bool) -> Self {
        switch (role, change) {
        case (.reader, .signedIn): Self(status: .waiting)
        case (.reader, .signedOut): Self(clears: true, status: .noAccount)
        case (.reader, .switchedAccounts), (.reader, .deletedByUser), (.reader, .zoneGone): Self(clears: true, status: .waiting)
        case (.reader, .resumed): Self()
        // The Mac's records are its own, kept for the next account to sign in here.
        case (.writer, .signedOut): Self(sendsAll: true, status: .noAccount)
        // A new account's iCloud has nothing of the Mac's yet.
        case (.writer, .signedIn), (.writer, .switchedAccounts):
            paused ? Self() : Self(sendsAll: true, asksFirst: true, status: .waiting)
        case (.writer, .deletedByUser): Self(pauses: true, status: .deletedByUser)
        case (.writer, .zoneGone): paused ? Self() : Self(sendsAll: true, makesZone: true)
        case (.writer, .resumed): paused ? Self(sendsAll: true, makesZone: true, pauses: false, status: .waiting) : Self()
        }
    }
}

/// Copies usage from the Mac that records it to the family's own iCloud, and from there to this
/// person's iPad and iPhone (P3, V1). Private database, its own zone, and what's in a record is
/// encrypted (`encryptedValues`). The Mac only writes and the others only read, so two devices
/// never disagree about a record. Each room's bedtime scene (F23a), the automations this app made (F3.14),
/// what switches show as, with their relays (F50), and marked changes (F47) are the exceptions (`UsageStore.sharedNames`): any of
/// them can change those, and their copies are put together part by part. A version from before one of them
/// passes over it.
actor UsageSync: CKSyncEngineDelegate {
    enum Role: Sendable { case writer, reader }

    static let zoneID = CKRecordZone.ID(zoneName: "Usage")
    static let recordType = "Usage"
    static let payloadKey = "payload"
    static let pausedKey = "paused"
    private static let engineKey = "engine"

    private let store: UsageStore
    private let role: Role
    /// No status when it's as before.
    private let changed: @Sendable (_ status: UsageSyncStatus?, _ hasNewData: Bool) async -> Void
    private var engine: CKSyncEngine?
    private var container: CKContainer?
    private var paused = false
    /// Nothing is sent until iCloud has answered once since the app opened: the data may have
    /// been deleted in iCloud's settings while it was closed, and sending would put it back.
    private var hasAsked = false
    /// When the Mac last asked, to hear of a bedtime scene set on another device.
    private var lastAsked: Date?
    private static let askInterval: TimeInterval = 15 * 60
    /// The Mac has looked once for what was shared before it was updated.
    private var hasLooked = false
    /// Tries again while something shared from here hasn't been sent.
    private var retry: Task<Void, Never>?
    private static let retryInterval: Duration = .seconds(5 * 60)
    /// How many times the engine has finished asking, whether or not that worked.
    private var fetches = 0

    /// One time the engine asks for what's new, from its first event to its last (P3e).
    struct Pass: Equatable, Sendable {
        var began: Date
        /// The usage zone was fetched to its end.
        var hasZone = false
        /// Something in it couldn't be fetched, or isn't saved.
        var failed = false
    }
    private var pass: Pass?
    private(set) var lastPass: Pass?
    /// What iCloud sent that couldn't be saved. The engine won't bring it again, so it's kept to try again,
    /// and until it's in, nothing counts as an answer.
    private var unsaved: [(records: [UsageStore.Incoming], deleted: [String])] = []
    /// The engine's place after those, saved once they are: the app closing before that has it bring them again.
    private var heldState: Data?
    private let save: @Sendable (_ records: [UsageStore.Incoming], _ deleted: [String]) async throws -> Void
    /// iCloud was asked at that time, and all it had then is saved here.
    private let answered: @Sendable (_ asked: Date) async -> Void

    /// `save` is in place of the store's own, in a test.
    init(store: UsageStore, role: Role, save: (@Sendable ([UsageStore.Incoming], [String]) async throws -> Void)? = nil,
         answered: @escaping @Sendable (Date) async -> Void = { _ in }, changed: @escaping @Sendable (UsageSyncStatus?, Bool) async -> Void) {
        self.store = store
        self.role = role
        self.save = save ?? { try await store.received($0, deleted: $1) }
        self.answered = answered
        self.changed = changed
    }

    /// Does nothing in a build that isn't signed for the container: making one would stop the app.
    func start() async {
        guard engine == nil else { return }
        guard AppEntitlements.hasContainer(AppEntitlements.usageContainer) else { return await changed(.notSetUp, false) }
        let saved = await store.value(Self.engineKey).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        paused = await store.value(Self.pausedKey) != nil
        guard engine == nil else { return }
        let container = CKContainer(identifier: AppEntitlements.usageContainer)
        self.container = container
        let engine = CKSyncEngine(.init(database: container.privateCloudDatabase, stateSerialization: saved, delegate: self))
        self.engine = engine
        // What was waiting when the app closed; `send` adds it back from the store.
        dropPending()
        await changed(paused ? .deletedByUser : .waiting, false)
        await checkAccount()
        // Changed here before the app closed, and not sent.
        if role == .reader, await hasUnsent { await sendShared() }
    }

    private func checkAccount() async {
        guard let status = try? await container?.accountStatus() else { return }
        if status == .noAccount || status == .restricted { await changed(.noAccount, false) }
    }

    /// The Mac: sends what the last pass over the log changed.
    func send() async {
        guard role == .writer, !paused, let engine else { return }
        if !hasAsked {
            // A deletion it hears about here has paused it by the time this returns.
            guard await ask(), !paused else { return }
            hasAsked = true
            lastAsked = .now
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        } else if lastAsked.map({ -$0.timeIntervalSinceNow >= Self.askInterval }) ?? true {
            lastAsked = .now
            _ = await ask()
            guard !paused, hasAsked else { return }
        }
        if !hasLooked { await findShared() }
        await sendWaiting()
    }

    private func sendWaiting() async {
        guard let engine else { return }
        await enqueue()
        do { try await engine.sendChanges() } catch { await report(error) }
    }

    /// The Mac doesn't have one of them yet: it may have been shared before the Mac was updated, and the
    /// engine won't bring a record it has passed again.
    private func findShared() async {
        guard let database = container?.privateCloudDatabase else { return }
        for name in UsageStore.sharedNames where await !store.has(name) {
            do {
                if let incoming = Self.incoming(try await database.record(for: Self.id(name))) {
                    try await store.mergeShared(incoming)
                    await changed(nil, true)
                }
            } catch {
                // There never was one. Anything else is tried again with the next pass over the log.
                guard (error as? CKError)?.code == .unknownItem else { return await report(error) }
            }
        }
        hasLooked = true
        await asked()
        await changed(nil, false)
    }

    /// iCloud answered, so a room without a bedtime scene has none (W3), and what this app made (F3.14) and
    /// what switches show as (F50) can be noted.
    private func asked() async {
        do { try await store.askedForShared() } catch { Log.debug("usage sync: couldn't save that iCloud answered") }
    }

    /// Something every device can change was changed here. What can't be sent now is tried again every 5
    /// minutes while the app runs, and when it opens. The Mac sends what's waiting every 5 minutes anyway.
    func sendShared() async {
        guard role == .reader else { return await send() }
        _ = await fetch()
        guard await hasUnsent, retry == nil else { return }
        retry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.retryInterval) } catch { return }
                guard await self?.stillUnsent() == true else { return }
            }
        }
    }

    var hasUnsent: Bool { get async { await store.pending().saves.contains(where: UsageStore.sharedNames.contains) } }
    var isRetrying: Bool { retry != nil }

    private func stillUnsent() async -> Bool {
        if await hasUnsent { _ = await fetch() }
        guard await !hasUnsent else { return true }
        retry = nil
        return false
    }

    /// The others: asks for what's new. False when iCloud didn't answer, or not all it sent is saved.
    func fetch() async -> Bool {
        guard role == .reader, await ask(), let lastPass else { return false }
        hasAsked = true
        await asked()
        await answered(lastPass.began)
        await changed(.upToDate(.now), false)
        if await store.pending().saves.contains(where: isSent) { await sendWaiting() }
        return true
    }

    /// After the data was deleted in iCloud's settings: uploads it again, only when asked.
    func resume() async {
        // Asks while it's still paused, so hearing of the same deletion late doesn't pause it again.
        guard paused, await ask() else { return }
        hasAsked = true
        do { try await happened(.resumed) } catch { return await failed("couldn't resume") }
        await send()
    }

    /// Asks iCloud what has changed, and returns once that's been dealt with. Without an account the
    /// engine can return without asking, which isn't an answer.
    private func ask() async -> Bool {
        guard let engine else { return false }
        let before = fetches, asked = Date.now
        // The engine doesn't start another pass while it's in one, such as its own that began while the app was
        // away. That one doesn't say what's there now, so the others ask once more.
        for _ in 0..<2 {
            do { try await engine.fetchChanges() } catch {
                await report(error)
                return false
            }
            if role == .writer { break }
            if let worked = Self.worked(lastPass, asked: asked) { return worked }
        }
        if fetches == before { await checkAccount() }
        return role == .writer && fetches != before
    }

    /// Whether the last pass answers what was asked then; nil when it began before that.
    static func worked(_ pass: Pass?, asked: Date) -> Bool? {
        guard let pass, pass.began >= asked else { return nil }
        return !pass.failed
    }

    // MARK: A pass (P3e)

    func passBegan(at now: Date = .now) async {
        pass = Pass(began: now)
        await saveFetched()
    }

    /// The Mac's records, on a device that only shows them.
    func fetched(_ records: [UsageStore.Incoming], deleted: [String]) async {
        unsaved.append((records, deleted))
        await saveFetched()
    }

    func zoneEnded(failed: Bool) {
        if failed { pass?.failed = true } else { pass?.hasZone = true }
    }

    /// It ends after a failure too. When it was asked for, `ask` hears whether it worked. The engine's own
    /// says nothing of a failure before it got to the zone, so it's an answer only with that fetched.
    func passEnded(wasAsked: Bool) async {
        fetches += 1
        guard var ended = pass else { return }
        pass = nil
        if !unsaved.isEmpty { ended.failed = true }
        lastPass = ended
        guard role == .reader, !wasAsked, ended.hasZone, !ended.failed else { return }
        await asked()
        await answered(ended.began)
        await changed(.upToDate(.now), false)
    }

    /// In the order they came.
    private func saveFetched() async {
        guard !unsaved.isEmpty else { return }
        do {
            while let first = unsaved.first {
                try await save(first.records, first.deleted)
                // It may have been cleared meanwhile.
                if !unsaved.isEmpty { unsaved.removeFirst() }
                await changed(nil, true)
            }
            if let heldState { try await store.setValue(Self.engineKey, heldState) }
            heldState = nil
        } catch { await failed("couldn't save") }
    }

    func saveState(_ state: Data) async throws {
        if unsaved.isEmpty { try await store.setValue(Self.engineKey, state) } else { heldState = state }
    }

    /// Carries out what `UsageSyncSteps` says to do.
    func happened(_ change: UsageSyncChange) async throws {
        let steps = UsageSyncSteps.make(change, role: role, paused: paused)
        if let pauses = steps.pauses {
            paused = pauses
            try await store.setValue(Self.pausedKey, pauses ? Data([1]) : nil)
            if pauses { dropPending() }
        }
        if steps.asksFirst { hasAsked = false }
        if steps.clears {
            unsaved = []
            try await store.clear()
        }
        if steps.sendsAll { try await store.sendAll() }
        if steps.makesZone {
            engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            await enqueue()
        }
        if steps.status != nil || steps.clears { await changed(steps.status, steps.clears) }
    }

    private func dropPending() {
        guard let engine else { return }
        engine.state.remove(pendingRecordZoneChanges: engine.state.pendingRecordZoneChanges)
        engine.state.remove(pendingDatabaseChanges: engine.state.pendingDatabaseChanges)
    }

    private func enqueue() async {
        guard !paused, let engine else { return }
        let (saves, deletes) = await store.pending()
        engine.state.add(pendingRecordZoneChanges: saves.filter(isSent).map { .saveRecord(Self.id($0)) }
            + (role == .writer ? deletes : []).map { .deleteRecord(Self.id($0)) })
    }

    /// Whether this device sends a record: the Mac all of them, the others only the shared ones.
    nonisolated func isSent(_ name: String) -> Bool { role == .writer || UsageStore.sharedNames.contains(name) }

    private func report(_ error: any Error) async {
        Log.debug("usage sync: \((error as? CKError).map { "CloudKit \($0.code.rawValue)" } ?? "failed")")
        if (error as? CKError)?.code == .notAuthenticated { await changed(.noAccount, false) }
    }

    private func failed(_ what: String) async {
        Log.debug("usage sync: \(what)")
        await changed(.failed, false)
    }

    private static func id(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    // MARK: Records

    /// The record for one of the store's, on top of iCloud's version of it when there is one.
    static func record(_ name: String, _ outgoing: UsageStore.Outgoing) -> CKRecord {
        let record = outgoing.systemFields.flatMap(record(systemFields:)) ?? CKRecord(recordType: recordType, recordID: id(name))
        record.encryptedValues[payloadKey] = outgoing.payload
        return record
    }

    static func incoming(_ record: CKRecord) -> UsageStore.Incoming? {
        guard record.recordType == recordType, let payload = record.encryptedValues[payloadKey] as? Data else { return nil }
        return .init(name: record.recordID.recordName, payload: payload, systemFields: systemFields(of: record))
    }

    static func systemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    private static func record(systemFields: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard syncEngine === engine else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                try await saveState(try JSONEncoder().encode(update.stateSerialization))
            case .accountChange(let change):
                switch change.changeType {
                case .signIn: try await happened(.signedIn)
                case .signOut: try await happened(.signedOut)
                case .switchAccounts: try await happened(.switchedAccounts)
                @unknown default: break
                }
            case .fetchedDatabaseChanges(let changes):
                if let gone = changes.deletions.first(where: { $0.zoneID == Self.zoneID }) {
                    try await happened(gone.reason == .purged ? .deletedByUser : .zoneGone)
                }
            case .fetchedRecordZoneChanges(let changes):
                // The Mac's own copy is always the right one, but for the shared ones.
                guard role == .reader else {
                    let shared = changes.modifications.map(\.record).filter { record in UsageStore.sharedNames.contains { Self.id($0) == record.recordID } }.compactMap(Self.incoming)
                    guard !shared.isEmpty else { return }
                    for incoming in shared { try await store.mergeShared(incoming) }
                    return await changed(nil, true)
                }
                await fetched(changes.modifications.compactMap { Self.incoming($0.record) }, deleted: changes.deletions.map(\.recordID.recordName))
            case .sentDatabaseChanges(let sent):
                if sent.failedZoneSaves.contains(where: { UsageSyncFix($0.error.code) == .deletedByUser }) { try await happened(.deletedByUser) }
            case .sentRecordZoneChanges(let sent):
                try await handle(sent)
            case .willFetchChanges:
                await passBegan()
            case .didFetchChanges(let fetched):
                await passEnded(wasAsked: fetched.context.reason == .manual)
            case .didFetchRecordZoneChanges(let fetched):
                if fetched.zoneID == Self.zoneID { zoneEnded(failed: fetched.error != nil) }
            case .willFetchRecordZoneChanges, .willSendChanges, .didSendChanges:
                break
            @unknown default:
                break
            }
        } catch {
            pass?.failed = true
            await failed("couldn't save")
        }
    }

    private func handle(_ sent: CKSyncEngine.Event.SentRecordZoneChanges) async throws {
        for record in sent.savedRecords {
            try await store.sent(record.recordID.recordName, payload: record.encryptedValues[Self.payloadKey] as? Data,
                                 systemFields: Self.systemFields(of: record))
        }
        // One that's already gone counts as deleted.
        try await store.deleted((sent.deletedRecordIDs + sent.failedRecordDeletes.filter { $0.value.code == .unknownItem }.keys).map(\.recordName))

        let isFull = try await refused(sent.failedRecordSaves.map { failure in
            Refusal(name: failure.record.recordID.recordName, code: failure.error.code,
                    systemFields: failure.error.serverRecord.map(Self.systemFields(of:)),
                    incoming: failure.error.serverRecord.flatMap(Self.incoming))
        })
        if paused { return }
        if isFull {
            await changed(.storageFull, false)
        } else if !sent.savedRecords.isEmpty {
            await changed(.upToDate(.now), false)
        }
    }

    struct Refusal: Sendable {
        var name: String
        var code: CKError.Code
        /// iCloud's own version, when it has another.
        var systemFields: Data?
        var incoming: UsageStore.Incoming?
    }

    /// Puts right what iCloud wouldn't take. True when its storage is full.
    func refused(_ refusals: [Refusal]) async throws -> Bool {
        let fixes = refusals.map { UsageSyncFix($0.code) }
        if fixes.contains(.deletedByUser) {
            // The others heard of it when they asked, and cleared then. What was shared since waits
            // until the Mac is asked to send everything again.
            guard role == .writer else { return false }
            try await happened(.deletedByUser)
            return false
        }
        for (refusal, fix) in zip(refusals, fixes) {
            switch fix {
            case .keepOurs:
                if UsageStore.sharedNames.contains(refusal.name), let incoming = refusal.incoming {
                    try await store.mergeShared(incoming)
                    await changed(nil, true)
                } else {
                    try await store.keepOurs(refusal.name, systemFields: refusal.systemFields)
                }
            case .sendAsNew: try await store.keepOurs(refusal.name, systemFields: nil)
            case .later: Log.debug("usage sync: a record wasn't saved, CloudKit \(refusal.code.rawValue)")
            case .makeZone, .storageFull, .deletedByUser: break
            }
        }
        if fixes.contains(.makeZone) {
            // Only the Mac makes the zone. Elsewhere what's shared waits, rather than being cleared.
            if role == .writer { try await happened(.zoneGone) }
        } else if fixes.contains(.keepOurs) || fixes.contains(.sendAsNew) {
            await enqueue()
        }
        return fixes.contains(.storageFull)
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine, hasAsked, !paused else { return nil }
        let changes = Array(syncEngine.state.pendingRecordZoneChanges.filter { change in
            guard context.options.scope.contains(change) else { return false }
            return switch change {
            case .saveRecord(let id): isSent(id.recordName)
            case .deleteRecord: role == .writer
            @unknown default: false
            }
        }.prefix(200))
        let names = changes.compactMap { change in if case .saveRecord(let id) = change { id.recordName } else { nil } }
        let records = await store.outgoing(names).reduce(into: [CKRecord.ID: CKRecord]()) { $0[Self.id($1.key)] = Self.record($1.key, $1.value) }
        // Deleted here since it was added.
        syncEngine.state.remove(pendingRecordZoneChanges: names.map(Self.id).filter { records[$0] == nil }.map { .saveRecord($0) })
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { records[$0] }
    }
}
