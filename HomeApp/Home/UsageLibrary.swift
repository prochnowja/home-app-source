import Foundation
import Observation
import SwiftData
import UIKit

/// Device usage for the pages that show it (P3). On the Mac that records, it brings the log into
/// the store and sends it to iCloud; on this person's other devices it fetches it from there. The
/// sample home's is made up (`SampleUsage`).
@Observable
final class UsageLibrary {
    private(set) var status: UsageSyncStatus = .waiting
    /// Goes up when there's something new to show.
    private(set) var revision = 0
    private(set) var imported: UsageImportStatus?
    private(set) var importFailed = false
    /// Each room's bedtime scene (F23a), as every device last had it.
    private(set) var bedtimes = UsageBedtimes()
    /// Whether they're known, so a room without one really has none (W3): until iCloud has answered
    /// once, and while they're from a newer version, nothing is said about a room's night.
    private(set) var hasBedtimes = false
    /// What a room's fans go by; nil until it's known (W3, K18).
    var knownBedtimes: UsageBedtimes? { hasBedtimes ? bedtimes : nil }
    /// What someone marked as changed on a humidifier or purifier (F47), as every device last had it.
    private(set) var marked = UsageMarkedChanges()
    /// How getting it from iCloud is going; nil on the Mac that records, and in the sample home.
    private(set) var fetch: UsageFetch? = UsageFetch(front: UsageFetch.away)
    /// Set on the Mac that records, whose own log says what's new.
    @ObservationIgnored var recordsHere = false { didSet { if recordsHere { fetch = nil } } }

    /// This device's own services, asked for when a page opens: names can change.
    @ObservationIgnored var identities: () -> [UsageServiceIdentity] = { [] }
    /// The home's automations now, for the Mac to see which changed (F31); nil until they've loaded.
    @ObservationIgnored var automations: () -> AutomationLook? = { nil }
    /// How the recorder's last re-read went (P3g); only on the Mac that records.
    @ObservationIgnored var outage: () -> UsageOutage.Report? = { nil }
    /// Hands the home what this app made on any device, each time that's read (F3.14).
    @ObservationIgnored var madeRead: (MadeKeeper) -> Void = { _ in }
    /// Changes to it on their way to the store, one after the other.
    @ObservationIgnored private var savingMade: Task<Void, Never>?
    @ObservationIgnored private var unsavedMade = 0
    /// Sending what was saved, apart from that, and whether more was saved meanwhile.
    @ObservationIgnored private var sendingMade: Task<Void, Never>?
    @ObservationIgnored private var hasMoreMade = false
    /// In place of iCloud, in a test.
    @ObservationIgnored var sending: (() async -> Void)?
    @ObservationIgnored var asking: (() async -> Bool)?
    /// Whether iCloud has said what's there, in a version this one can read.
    @ObservationIgnored private var hasMade = false
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var store: UsageStore?
    @ObservationIgnored private var sync: UsageSync?
    @ObservationIgnored private var isWriter = false
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var importing: Task<Void, Never>?
    @ObservationIgnored private var importAgain = false
    @ObservationIgnored private var cached: (key: String, snapshot: UsageSnapshot)?
    /// Home Usage's, for each range that has been open (P3d).
    @ObservationIgnored var homeReports: [HomeUsageLoader.Scope: (key: HomeUsageLoader.Key, report: HomeUsageReport)] = [:]
    @ObservationIgnored private var sample: (keys: UsageKeys, snapshot: @Sendable (Date, Int) -> UsageSnapshot)?

    /// The names each scene had on this device (F3c, N4), in a file that stays here and out of backups.
    @ObservationIgnored private(set) var ledger = SceneLedger()
    @ObservationIgnored private let ledgerFile: URL?
    /// The home's scenes as last seen, for choices that arrive later.
    @ObservationIgnored private var seenScenes: [RoomScene] = []
    /// Goes up when a scene has another name, came or went.
    private(set) var namesRevision = 0

    static var defaultLedgerFile: URL { .applicationSupportDirectory.appending(path: "SceneNames/names.json") }

    init(container: ModelContainer, ledgerFile: URL? = nil) {
        self.container = container
        self.ledgerFile = ledgerFile
        if let ledgerFile, let data = try? Data(contentsOf: ledgerFile) { ledger = (try? JSONDecoder().decode(SceneLedger.self, from: data)) ?? SceneLedger() }
    }

    /// The sample home's, for that many days ending today.
    init(keys: UsageKeys, snapshot: @escaping @Sendable (Date, Int) -> UsageSnapshot) {
        sample = (keys, snapshot)
        ledgerFile = nil
        status = .upToDate(.now)
        fetch = nil
        hasBedtimes = true
    }

    #if DEBUG
    /// As if iCloud had answered, for `-sampleHomeUsageProfile`.
    func sampleChecked(hasNewData: Bool) {
        guard sample != nil else { return }
        syncChanged(.upToDate(.now), hasNewData)
    }
    #endif

    // MARK: Running

    /// A device that only shows usage. The Mac that records calls `importLogs` instead.
    func startReading() {
        guard sample == nil, sync == nil else { return }
        followFront()
        starting = Task { await connect(as: .reader) }
        // iCloud says nothing by itself when there's nothing new, so it's asked once while the bedtime
        // scenes, what this app made (F3.14), what switches show as (F50), or what was marked (F47) aren't known. When it can't
        // be reached, the next page or run that asks finds out.
        Task {
            await starting?.value
            await loadBedtimes()
            let knowsTemplates = await store?.knowsTemplates == true
            if !hasBedtimes || !hasMade || !knowsShown || !knowsMarked || !knowsTemplates { _ = await sync?.fetch() }
        }
    }

    private func connect(as role: UsageSync.Role) async {
        guard let store = await openStore(), sync == nil || (role == .writer && !isWriter) else { return }
        let sync = UsageSync(store: store, role: role, answered: { [weak self] in await self?.answered($0) }, changed: { [weak self] status, hasNewData in
            await self?.syncChanged(status, hasNewData)
        })
        self.sync = sync
        isWriter = role == .writer
        await loadBedtimes()
        await loadMade()
        await loadShown()
        await loadMarked()
        await settleTemplates(sends: false)
        await sync.start()
    }

    // MARK: Bedtime scenes (F23a)

    private func loadBedtimes() async {
        guard let store else { return }
        let stored = await store.storedBedtimes(), tags = if case .tags(let tags) = stored { tags } else { UsageBedtimes() }
        if bedtimes != tags { bedtimes = tags }
        let isKnown = stored.isKnown(status)
        if hasBedtimes != isKnown { hasBedtimes = isKnown }
        let before = ledger
        followScenes(at: .now)
        if ledger != before { saveLedger() }
    }

    /// Makes a scene the room's bedtime scene, or with nil leaves the room without one. Only here and
    /// in this person's iCloud: nothing about the scene changes in HomeKit.
    /// `id` is that scene on this device, so the choice stays with it when it's renamed (F3c, N4).
    func setBedtime(_ scene: String?, in room: String, id: String? = nil) {
        let now = Date.now, names = names(scene, id)
        bedtimes.set(scene, in: room, at: now, names: names)
        note(id, .bedtime, in: room)
        saveBedtimes { try await $0.setBedtime(scene, in: room, now: now, names: names) }
    }

    /// Makes a scene the room's Good Morning scene, or with nil leaves it to the names (F3c, N1).
    func setMorning(_ scene: String?, in room: String, id: String? = nil) {
        let now = Date.now, names = names(scene, id)
        bedtimes.setMorning(scene, in: room, at: now, names: names)
        note(id, .morning, in: room)
        saveBedtimes { try await $0.setMorning(scene, in: room, now: now, names: names) }
    }

    /// What a choice says to the other devices about its name (F3c, N4).
    private func names(_ scene: String?, _ id: String?) -> [String]? {
        guard let scene else { return nil }
        return id.map { ledger.isOnlys($0, scene) } == true ? [scene] : []
    }

    private func note(_ id: String?, _ role: UsageBedtimes.Role, in room: String) {
        guard let id, let tag = bedtimes.tags.first(where: { $0.room == room && $0.role == role }) else { return }
        ledger.means(tag, id)
        saveLedger()
    }

    /// About to be renamed here, so the rooms that chose it by this name mean this one.
    func willRename(_ scene: RoomScene) {
        ledger.willRename(scene.id, UsageID.scene(scene.name), bedtimes.tags, at: .now)
        saveLedger()
    }

    /// How long the app is open before HomeKit's names are taken for the present ones, and how often
    /// they are after that.
    nonisolated static let confirming = (after: Duration.seconds(60), every: Duration.seconds(600))

    /// Follows the home's scenes for as long as their names and the app stay as they are (F3c, N4). A name
    /// that changed counts at once. One that's the same may be from before the app was put away, with a
    /// rename still on its way, so it counts only once the app was open for a while.
    func followNames(_ scenes: [RoomScene], isActive: Bool, after: Duration = confirming.after, every: Duration = confirming.every) async {
        sawScenes(scenes, isConfirmed: false)
        guard isActive else { return }
        var wait = after
        while (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled {
            sawScenes(scenes)
            wait = every
        }
    }

    /// The home's scenes, as `SceneLedger.look` takes them.
    func sawScenes(_ scenes: [RoomScene], at now: Date = .now, isConfirmed: Bool = true) {
        guard !scenes.isEmpty else { return }
        seenScenes = scenes
        if ledger.look(scenes.map { ($0.id, UsageID.scene($0.name)) }, at: now, isConfirmed: isConfirmed) { namesRevision += 1 }
        followScenes(at: now)
        saveLedger()
    }

    /// A room's Bedtime and Good Morning choices go with a scene that was renamed.
    private func followScenes(at now: Date) {
        guard hasBedtimes, !seenScenes.isEmpty else { return }
        let moves = ledger.follow(bedtimes.tags, at: now)
        guard !moves.isEmpty else { return }
        bedtimes.move(moves)
        saveBedtimes { try await $0.moveBedtimes(moves) }
    }

    private func saveLedger() {
        guard let ledgerFile else { return }
        do {
            var folder = ledgerFile.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try JSONEncoder().encode(ledger).write(to: ledgerFile, options: .atomic)
        } catch { Log.debug("usage: couldn't save the scenes' names") }
    }

    /// The room's bedtime, set by hand (W3, K19); nil takes it away. Kept beside the tag.
    func setBedtimeTime(_ time: TimeOfDay?, in room: String) {
        bedtimes.setTime(time, in: room, at: .now)
        saveBedtimes { try await $0.setBedtimeTime(time, in: room) }
    }

    private func saveBedtimes(_ save: @escaping (UsageStore) async throws -> Bool) {
        guard sample == nil else { return }
        Task {
            guard let store = await openStore() else { return }
            do {
                if try await !save(store) { Log.debug("usage: the bedtime scenes are from a newer version") }
            } catch { Log.debug("usage: couldn't save the bedtime scene") }
            // As it was saved, or as it was before when it couldn't be.
            await loadBedtimes()
            await sync?.sendShared()
        }
    }

    // MARK: The automations this app made (F3.14)

    private func loadMade() async {
        guard let store, unsavedMade == 0 else { return }
        let stored = await store.storedMade()
        // One noted meanwhile isn't in it: it's read again once that's saved.
        guard unsavedMade == 0 else { return }
        hasMade = stored.shared != nil
        madeRead(stored)
    }

    /// The home has something to note. It's already going by it.
    func saveMade(_ change: MadeKeeper.Change) {
        guard sample == nil else { return }
        unsavedMade += 1
        savingMade = Task { [before = savingMade] in
            await before?.value
            var isSaved: Bool?
            do { isSaved = try await openStore()?.changeMade(change) } catch { Log.debug("usage: couldn't save what this app made") }
            unsavedMade -= 1
            // Reading it back after a failed save would only have the home note the same again.
            guard let isSaved else { return }
            await loadMade()
            if isSaved, !change.shared.entries.isEmpty { sendMade() }
        }
    }

    /// On its own, so that what's noted next is saved without waiting for iCloud.
    private func sendMade() {
        hasMoreMade = true
        guard sendingMade == nil else { return }
        sendingMade = Task {
            while hasMoreMade {
                hasMoreMade = false
                if let sending { await sending() } else { await sync?.sendShared() }
            }
            sendingMade = nil
        }
    }

    // MARK: What switches show as, and their relays (F50, E9)

    /// Whether it's known what the other devices chose.
    private(set) var knowsShown = false
    @ObservationIgnored private var settlingShown: Task<Void, Never>?
    @ObservationIgnored private var settlesAgain = false

    private func loadShown() async {
        let knows = await store?.knowsShown == true
        if knowsShown != knows { knowsShown = knows }
    }

    /// Passes on what was changed in these rooms, and stores what was changed on another device in them.
    /// `rooms` has each service's room, by this device's IDs.
    func settleShown(_ rooms: @escaping () -> [String: String], in context: ModelContext) {
        guard sample == nil else { return }
        settlesAgain = true
        guard settlingShown == nil else { return }
        settlingShown = Task {
            while settlesAgain {
                settlesAgain = false
                guard let store = await openStore() else { break }
                let identities = identities(), services = RoomLightsEditing.shown(rooms(), in: context)
                guard !services.isEmpty else { break }
                do {
                    guard let changes = try await store.settleShown(services, identities: identities) else { break }
                    // Read back once more, so they aren't taken for this device's own.
                    if RoomLightsEditing.apply(changes, in: context) { settlesAgain = true }
                } catch {
                    Log.debug("usage: couldn't save what switches show as")
                    break
                }
            }
            settlingShown = nil
            if await sync?.hasUnsent == true { await sync?.sendShared() }
        }
    }

    // MARK: Marked changes (F47)

    /// Whether iCloud has said what the other devices marked.
    @ObservationIgnored private var knowsMarked = false
    /// Changes on their way to the store: what's read meanwhile doesn't have them yet.
    @ObservationIgnored private var unsavedMarks = 0
    @ObservationIgnored private var savingMarks: Task<Void, Never>?

    private func loadMarked() async {
        guard let store, unsavedMarks == 0 else { return }
        let stored = await store.changes()
        knowsMarked = await store.knowsChanges
        if unsavedMarks == 0, marked != stored { marked = stored }
    }

    /// Adds these, or changes the ones with their IDs. Only here and in this person's iCloud (M4).
    func mark(_ changes: [MarkedChange], at now: Date = .now) {
        saveMarked { all in for change in changes { all.set(change, at: now) } }
    }

    func deleteMarked(_ id: String, at now: Date = .now) {
        saveMarked { $0.delete(id, at: now) }
    }

    private func saveMarked(_ change: @escaping @Sendable (inout UsageMarkedChanges) -> Void) {
        change(&marked)
        guard sample == nil else { return }
        unsavedMarks += 1
        savingMarks = Task { [before = savingMarks] in
            await before?.value
            do {
                if try await openStore()?.changeMarked(change) == false { Log.debug("usage: the marked changes are from a newer version") }
            } catch { Log.debug("usage: couldn't save a marked change") }
            unsavedMarks -= 1
            // As it was saved, or as it was before when it couldn't be.
            await loadMarked()
            if unsavedMarks == 0 { await sync?.sendShared() }
        }
    }

    /// The recording Mac's ID for each of these services of this kind, for marking a change of it; one it
    /// doesn't know, or can't tell from another, isn't in it.
    func markedDevices(_ services: [String], _ kind: UsageSubject.Kind) async -> [String: String] {
        let kind: String? = switch kind { case .humidifier: "humidifier"; case .purifier: "purifier"; default: nil }
        guard let kind else { return [:] }
        if let sample { return await Self.markedDevices(services, kind, sample.keys) { sample.snapshot(.now, 1).directory } }
        guard let store = await openStore() else { return [:] }
        return await Self.markedDevices(services, kind, UsageKeys(identities())) { await store.directory() }
    }

    @concurrent
    nonisolated private static func markedDevices(_ services: [String], _ kind: String, _ keys: UsageKeys, _ directory: @Sendable () async -> UsageDirectory) async -> [String: String] {
        let directory = await directory()
        return services.reduce(into: [:]) { result, service in
            if case .found(let entry) = directory.match(service, in: keys), entry.kind == kind { result[service] = entry.id }
        }
    }

    // MARK: What was changed in the room templates (F3.38, E11)

    /// The changes on this device. `HomeAppApp` sets it on a device that has the page.
    @ObservationIgnored var templates: RoomTemplateStore?

    /// Something was changed here.
    func saveTemplates() { Task { await settleTemplates() } }

    /// Passes on what was changed here, and takes on what was changed on another device.
    func settleTemplates(sends: Bool = true) async {
        guard sample == nil, let templates, let store = await openStore() else { return }
        do {
            guard let settled = try await store.settleTemplates(templates.now) else { return }
            templates.take(settled.all)
            // Once for each change: the engine tries again by itself.
            guard sends, settled.isNew else { return }
            if let sending { await sending() } else { await sync?.sendShared() }
        } catch { Log.debug("usage: couldn't save what was changed in the templates") }
    }

    /// When a scene ran in the last week, under every name it had; nil while there's nothing recorded at all.
    func runs(of scene: RoomScene, now: Date = .now) async -> [UsageSceneRun]? {
        let range = weekBlocks(now)
        guard let range, let snapshot = await weekSnapshot(range, now), !snapshot.isEmpty else { return nil }
        return ledger.runs(of: scene.id, key: UsageID.scene(scene.name), snapshot.history.runs)
    }

    func syncChanged(_ status: UsageSyncStatus?, _ hasNewData: Bool) {
        if let status { self.status = status }
        if hasNewData { changed() }
        // While there are none, no account or an answer can say whether that's known (W3).
        if hasNewData || bedtimes == UsageBedtimes() { Task { await loadBedtimes() } }
        // It may have answered for the first time, or what was there may be gone.
        Task {
            await loadMade()
            await loadShown()
            await loadMarked()
            await settleTemplates()
        }
    }

    /// iCloud was asked then, by a page or by the engine itself, and all it had is saved. Being up to date
    /// isn't enough: that's also said after sending (P3e).
    func answered(_ asked: Date) async {
        let heartbeat = await openStore()?.heartbeat()
        guard fetch != nil, asked >= fetch?.lastSuccess ?? .distantPast else { return }
        fetch?.lastSuccess = asked
        fetch?.failed = false
        fetch?.heartbeat = heartbeat
    }

    // MARK: Coming to the front (P3e)

    /// Always true on the Mac that records, and in the sample home, which don't ask.
    var isInFront: Bool { fetch?.front != UsageFetch.away }

    private func followFront() {
        let center = NotificationCenter.default
        func follow(_ name: Notification.Name, _ act: @escaping @MainActor (UsageLibrary) -> Void) {
            // UIKit posts these on the main thread. This one lives as long as the app.
            _ = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            }
        }
        // Either can be the first the app hears as it opens.
        follow(UIApplication.willEnterForegroundNotification) { $0.cameToFront() }
        follow(UIApplication.didBecomeActiveNotification) { $0.cameToFront() }
        follow(UIApplication.didEnterBackgroundNotification) { $0.wentAway() }
    }

    func cameToFront(at now: Date = .now) {
        guard var fetch, !isInFront else { return }
        fetch.front = now
        // A failure from before says nothing about now, once it's time to ask again anyway.
        if now.timeIntervalSince(fetch.asked ?? .distantPast) >= UsageFetch.interval { fetch.failed = false }
        self.fetch = fetch
    }

    func wentAway() { fetch?.front = UsageFetch.away }

    private func changed() {
        cached = nil
        revision += 1
    }

    /// Made off the main thread, so its work stays there.
    func openStore() async -> UsageStore? {
        if let store { return store }
        guard let container else { return nil }
        let made = await Task.detached { UsageStore(modelContainer: container) }.value
        if store == nil { store = made }
        return store
    }

    /// The Mac: reads what the recorder and the media bridge have logged since the last time,
    /// then sends it.
    func importLogs(home: URL, media: URL) {
        guard sample == nil else { return }
        if !recordsHere { recordsHere = true }
        guard importing == nil else {
            importAgain = true
            return
        }
        importing = Task {
            repeat {
                importAgain = false
                await loadBedtimes()
                if let store = await openStore() {
                    // Before the import, whose end shows what's new.
                    if let look = automations() {
                        do { try await store.look(at: look) } catch { Log.debug("usage: couldn't save when automations changed") }
                    }
                    do {
                        imported = try await store.importLogs(home: home, media: media, identities: identities(), outage: outage())
                        importFailed = false
                        changed()
                        if let imported { Log.debug("usage: \(imported.lines) lines, \(imported.unreadable) unreadable, \(imported.waiting) bytes waiting, \(imported.duplicates) devices with a shared name") }
                    } catch {
                        importFailed = true
                        Log.debug("usage: couldn't import the log")
                    }
                    await connect(as: .writer)
                    await sync?.send()
                }
            } while importAgain
            importing = nil
        }
    }

    /// Uploads again after the data was deleted in iCloud's settings.
    func syncAgain() { Task { await sync?.resume() } }

    // MARK: Pages

    /// While a page is open: gets what's new from iCloud, when it's time to.
    func refresh() async {
        await starting?.value
        guard sync != nil || asking != nil, !isWriter, fetch?.isDue(.now) == true else { return }
        var began: Date
        repeat {
            began = .now
            fetch?.started = began
            fetch?.asked = began
            // Its own task: closing the page isn't a failure.
            let answered = await Task { if let asking { await asking() } else { await sync?.fetch() ?? false } }.value
            fetch?.started = nil
            fetch?.failed = !answered
            // The app was away for long meanwhile, so what came of that is old.
        } while fetch.map { isInFront && $0.front > began && !$0.hasAnswer && -began.timeIntervalSinceNow >= UsageFetch.interval } == true
        // A run goes by them right after this.
        await loadBedtimes()
    }

    /// How the Mac that records is doing (P3g); nil when none has ever sent anything here, and in the sample home.
    func recorderStatus(now: Date = .now) async -> RecorderStatus? {
        guard sample == nil, let store = await openStore() else { return nil }
        while true {
            let before = (revision, fetch)
            let heartbeat = await store.heartbeat()
            // Both from the same moment: neither changed while it was read (P3e).
            guard before == (revision, fetch) else { continue }
            return heartbeat.flatMap { .make($0, fetch: fetch, now: now) }
        }
    }

    enum Answer: Equatable {
        /// Today's and the week's pages.
        case pages(today: UsagePage, week: UsagePage, freshness: UsageFreshness)
        case unavailable(UsageProblem)
        /// Nothing at all to show, and why.
        case empty(UsageEmpty)
    }

    func pages(for subject: UsageSubject, now: Date = .now) async -> Answer {
        let calendar = Calendar.current
        guard let range = weekBlocks(now), let snapshot = await weekSnapshot(range, now), !snapshot.isEmpty else { return empty(now) }
        return await Self.make(subject, sample?.keys ?? UsageKeys(identities()), snapshot, fetch, now, calendar)
    }

    private func weekBlocks(_ now: Date) -> ClosedRange<Int>? {
        let days = UsageDate.last(7, endingWith: now, calendar: .current)
        guard let first = days.first, let last = days.last else { return nil }
        // One block more, so what was already on when the week began is known.
        return first.blocks.lowerBound - 1...last.blocks.upperBound
    }

    private func weekSnapshot(_ range: ClosedRange<Int>, _ now: Date) async -> UsageSnapshot? {
        // The sample home's is made for one moment.
        let key = "\(range.lowerBound)-\(range.upperBound)" + (sample == nil ? "" : " \(now)")
        if let cached, cached.key == key { return cached.snapshot }
        let snapshot: UsageSnapshot
        if let sample {
            snapshot = await Task.detached { sample.snapshot(now, 8) }.value
            cached = (key, snapshot)
        } else {
            guard let store = await openStore() else { return nil }
            let before = revision
            snapshot = await store.snapshot(range)
            if revision == before { cached = (key, snapshot) }
        }
        return snapshot
    }

    private func empty(_ now: Date) -> Answer { .empty(emptyReason(now)) }

    /// Why there's nothing at all to show.
    func emptyReason(_ now: Date) -> UsageEmpty { .make(status: status, fetch: fetch, now: now) }

    /// The sample home's made-up usage; nil in the real one.
    var sampleSource: (keys: UsageKeys, snapshot: @Sendable (Date, Int) -> UsageSnapshot)? { sample }

    @concurrent
    nonisolated private static func make(_ subject: UsageSubject, _ keys: UsageKeys, _ snapshot: UsageSnapshot, _ fetch: UsageFetch?, _ now: Date,
                                         _ calendar: Calendar) async -> Answer {
        do {
            let maker = try UsagePageMaker(subject: subject, keys: keys, directory: snapshot.directory, history: snapshot.history,
                                           heartbeat: snapshot.heartbeat, fetch: fetch, now: now, calendar: calendar)
            return .pages(today: maker.page(.today), week: maker.page(.week), freshness: maker.freshness)
        } catch {
            return .unavailable(error.problem)
        }
    }
}
