import Foundation
import SwiftData

/// What a page reads: who the devices are, their spans, and when the recorder was last seen.
nonisolated struct UsageSnapshot: Sendable {
    var directory = UsageDirectory()
    var history = UsageHistory([])
    var heartbeat = UsageHeartbeat()
    /// When automations were added or changed (F31).
    var automations = UsageAutomations()
    /// The history and what came after the days shown, only for when something left open was closed
    /// (F21): nothing else may count it. Nil when the history already has it.
    var untilNow: UsageHistory?
    /// More days than are shown, only for what was left on before a change (F50). Nil when the history is enough.
    var longer: UsageHistory?

    var isEmpty: Bool { directory.devices.isEmpty }
}

/// How the import of the log is doing: counts only.
nonisolated struct UsageImportStatus: Codable, Equatable, Sendable {
    /// Lines read since the import began, and those that couldn't be (a crash can cut one short).
    var lines = 0
    var unreadable = 0
    /// Bytes at the ends of the log files not read yet.
    var waiting = 0
    /// Devices that share their room, name and type with another, so they can't be matched.
    var duplicates = 0
    var through: Date?
}

/// The usage records in the app's store, off the main thread (P3). On the Mac it turns the log into
/// them; elsewhere it holds what came from iCloud.
@ModelActor
actor UsageStore {
    static let directoryName = "directory", heartbeatName = "heartbeat", automationsName = "automations"
    /// Each room's bedtime scene (F23a), the automations this app made (F3.14), what switches show as,
    /// with their relays (F50), the changes someone marked (F47), and what was changed in the room templates
    /// (F3.38): the records every device can change.
    static let bedtimesName = "bedtimes", madeName = "made", shownName = "shown", changesName = "changes", templatesName = "templates"
    static let sharedNames = [bedtimesName, madeName, shownName, changesName, templatesName]
    static func blockName(_ index: Int) -> String { "block-\(index)" }
    static func dayName(_ day: UsageDate, _ calendar: Calendar) -> String { "day-" + day.name(calendar) }

    /// How long spans are kept; the daily totals stay. Home Usage compares 90 full days ending
    /// yesterday with the 90 before them (P3d), so it's two more than 180: today,
    /// and a clock change or what was already on when the first day began.
    static let keep: TimeInterval = 182 * 24 * 3600

    // MARK: Importing the log (the Mac only)

    /// Where the import got to. Saved in the same step as the blocks, so a line is counted once
    /// whatever happens in between. Without it (or from another version) the import starts over
    /// and makes the same records again.
    private struct Place: Codable {
        static let version = 1
        var version = Self.version
        var compactor = UsageCompactor()
        /// How far into each log file it has read.
        var offsets: [String: Int] = [:]
        /// The blocks this import wrote. One left from before it started over isn't added to.
        var blocks: Set<Int> = []
        /// Blocks changed since their day's totals were made.
        var untotaled: Set<Int> = []
        var status = UsageImportStatus()
    }

    /// Whether the blocks have been read through since the app opened.
    private var checked = false

    /// Reads what's new in the log files, never changing them. The live recorder's lines come this
    /// way too: it writes the log, then this reads it.
    /// `outage` is how the recorder's last re-read went, for the heartbeat (P3g).
    func importLogs(home: URL, media: URL, identities: [UsageServiceIdentity], outage: UsageOutage.Report? = nil, calendar: Calendar = .current, now: Date = .now,
                    chunk: Int = 1 << 20) throws -> UsageImportStatus {
        var place = (try? progress("import").map { try UsagePayload.decode(Place.self, from: $0) }) ?? Place()
        if place.version != Place.version { place = Place() }
        if !checked {
            // The log can make a damaged block again, but only the whole log: from part of it, a
            // block could come out with less than it had.
            if place.blocks.contains(where: { isUnreadable(Self.blockName($0)) }), Self.isWhole(place.offsets, home: home, media: media) {
                place = Place()
            }
            checked = true
        }
        var blocks = stored(place.blocks)

        func save() throws {
            place.compactor.extend(in: &blocks)
            for index in blocks.changed { try put(Self.blockName(index), blocks.block(index)) }
            place.untotaled.formUnion(blocks.changed)
            place.blocks.formUnion(blocks.changed)
            try setProgress("import", try UsagePayload.encode(place))
            try modelContext.save()
            blocks = stored(place.blocks)
        }

        place.status.waiting = 0
        for (folder, prefix) in [(home, "events-"), (media, "media-")] {
            for url in Self.logs(in: folder, prefix) {
                while let (lines, end) = try Self.read(url, from: place.offsets[url.lastPathComponent] ?? 0, chunk: chunk) {
                    let decoder = UsageLogFile.decoder
                    for line in lines {
                        if prefix == "events-", let event = try? decoder.decode(UsageEvent.self, from: line) {
                            // How a re-read went, or the hub: read, but not part of what's imported (P3g).
                            guard !event.kind.isCheck else { continue }
                            place.compactor.add(event, to: &blocks)
                        } else if prefix == "media-", let event = try? decoder.decode(UsageMediaLine.self, from: line) {
                            place.compactor.add(event, to: &blocks)
                        } else {
                            place.status.unreadable += 1
                        }
                        place.status.lines += 1
                    }
                    place.offsets[url.lastPathComponent] = end
                    try save()
                }
                place.status.waiting += max(0, Self.size(url) - (place.offsets[url.lastPathComponent] ?? 0))
            }
        }

        // A day's totals are made once it's over; until then its blocks say more.
        let through = [place.compactor.homeThrough, place.compactor.mediaThrough].compactMap(\.self).max()
        if let through {
            let end = Int(through.timeIntervalSince1970)
            for day in UsageDate.days(of: place.untotaled, calendar: calendar) where day.range.upperBound <= end {
                // Totals without one of its blocks would be too low; what's stored stays.
                guard !day.blocks.contains(where: { isUnreadable(Self.blockName($0)) }) else { continue }
                let history = UsageHistory(day.blocks.filter(place.blocks.contains).compactMap { decoded(UsageBlock.self, Self.blockName($0)) })
                // A scene's run is all it has: the recorder was off, so there's nothing to add up.
                guard history.blocks.contains(where: { !$0.pieces.isEmpty || !$0.averages.isEmpty }) else { continue }
                try put(Self.dayName(day, calendar), UsageDay.make(day, from: history))
            }
            let today = UsageDate(containing: through, calendar: calendar).range.lowerBound
            place.untotaled = place.untotaled.filter { ($0 + 1) * UsageBlock.seconds > today }
            try put(Self.heartbeatName, UsageHeartbeat(home: place.compactor.homeThrough, media: place.compactor.mediaThrough, asked: outage?.asked,
                                                          quiet: outage?.quiet, since: outage?.since, hub: outage?.hub))
        }
        var directory = decoded(UsageDirectory.self, Self.directoryName) ?? UsageDirectory()
        if !identities.isEmpty {
            directory.update(with: identities)
            try put(Self.directoryName, directory)
        }
        for index in place.blocks where Double((index + 1) * UsageBlock.seconds) < now.timeIntervalSince1970 - Self.keep {
            try remove(Self.blockName(index))
            place.blocks.remove(index)
            place.untotaled.remove(index)
        }
        place.status.duplicates = directory.duplicateCount
        place.status.through = through
        try setProgress("import", try UsagePayload.encode(place))
        try modelContext.save()
        return place.status
    }

    /// The Mac: the home's automations as they are now, compared with the last time (F31). What it
    /// compares stays on the Mac; the times go in one record, which is only sent when it changes.
    func look(at look: AutomationLook, calendar: Calendar = .current, now: Date = .now) throws {
        let state = Self.automationsState(look.home)
        let saved = try progress(state).flatMap { try? UsagePayload.decode(AutomationChanges.self, from: $0) }
        var changes: AutomationChanges
        if let saved, saved.version == AutomationChanges.version {
            changes = saved
            changes.update(look, now: now, calendar: calendar, keep: Self.keep)
        } else {
            // Nothing to save until there are some.
            guard !look.items.isEmpty else { return }
            changes = AutomationChanges(look, now: now, calendar: calendar)
        }
        if changes != saved { try setProgress(state, try UsagePayload.encode(changes)) }
        try put(Self.automationsName, changes.shared)
        try modelContext.save()
    }

    /// Kept for each home, so one that's gone for a moment is still known when it's back.
    static func automationsState(_ home: String) -> String { "\(automationsName)-\(UsageID.home(home))" }

    /// The blocks written so far, read back as they're needed.
    private func stored(_ written: Set<Int>) -> UsageBlocks {
        UsageBlocks(oldest: written.min()) { index in
            let name = Self.blockName(index)
            guard written.contains(index) else { return .none }
            if let block = self.decoded(UsageBlock.self, name) { return .block(block) }
            return self.isUnreadable(name) ? .unreadable : .none
        }
    }

    private func isUnreadable(_ name: String) -> Bool {
        guard name.hasPrefix("block-"), let payload = record(name)?.payload, !payload.isEmpty else { return false }
        return (try? UsagePayload.decode(UsageBlock.self, from: payload)) == nil
    }

    /// Whether every log file it read is still there, as long as it was.
    private static func isWhole(_ offsets: [String: Int], home: URL, media: URL) -> Bool {
        offsets.allSatisfy { name, offset in size((name.hasPrefix("media-") ? media : home).appending(path: name)) >= offset }
    }

    private static func logs(in folder: URL, _ prefix: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

    /// The next whole lines from `offset`, and where they end; nil when there's none. A line still
    /// being written has no end yet, so it's left for the next time.
    private static func read(_ url: URL, from offset: Int, chunk: Int) throws -> (lines: [Data], end: Int)? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.seekToEnd() > UInt64(offset) else { return nil }
        try file.seek(toOffset: UInt64(offset))
        var data = Data()
        while let more = try file.read(upToCount: chunk), !more.isEmpty {
            data += more
            if let last = data.lastIndex(of: UInt8(ascii: "\n")) {
                return (data[...last].split(separator: UInt8(ascii: "\n")).map { Data($0) }, offset + last + 1)
            }
        }
        return nil
    }

    // MARK: Bedtime scenes (F23a)

    func bedtimes() -> UsageBedtimes { decoded(UsageBedtimes.self, Self.bedtimesName) ?? UsageBedtimes() }

    func has(_ name: String) -> Bool { record(name) != nil }

    /// What there is to say which rooms have a bedtime scene (W3, K18).
    enum StoredBedtimes: Equatable, Sendable {
        case tags(UsageBedtimes)
        /// From a newer version of the app.
        case unreadable
        /// `hasAsked`: iCloud has answered once, so there really are none.
        case none(hasAsked: Bool)

        /// Whether a room without one really has none. Before iCloud's first answer there may be some
        /// there, unless there's no iCloud here to ask, or nothing left in it.
        func isKnown(_ status: UsageSyncStatus) -> Bool {
            switch self {
            case .tags: true
            case .unreadable: false
            case .none(let hasAsked): hasAsked || [.notSetUp, .noAccount, .deletedByUser].contains(status)
            }
        }
    }

    /// The second came with F3.14, the third with F50, and the others with F47 and F3.38: an app that asked before
    /// it was updated asks once more.
    private static let askedKey = "bedtimesAsked", madeAskedKey = "madeAsked", shownAskedKey = "shownAsked", changesAskedKey = "changesAsked", templatesAskedKey = "templatesAsked"
    private static let askedKeys = [askedKey, madeAskedKey, shownAskedKey, changesAskedKey, templatesAskedKey]

    func storedBedtimes() -> StoredBedtimes {
        if isNewerBedtimes { return .unreadable }
        return decoded(UsageBedtimes.self, Self.bedtimesName).map(StoredBedtimes.tags) ?? .none(hasAsked: value(Self.askedKey) != nil)
    }

    /// iCloud has answered, whatever it had. Kept until what came from it is cleared.
    func askedForShared() throws {
        for key in Self.askedKeys where value(key) == nil { try setProgress(key, Data([1])) }
        try settleMade()
        try settleChanges()
        try modelContext.save()
    }

    /// Changes one room's and marks the record for sending. False when what's stored is from a
    /// newer version of the app: it isn't written over.
    func setBedtime(_ scene: String?, in room: String, now: Date = .now, names: [String]? = nil) throws -> Bool {
        try changeBedtimes { $0.set(scene, in: room, at: now, names: names) }
    }

    /// The same for the time set by hand (W3, K19).
    func setBedtimeTime(_ time: TimeOfDay?, in room: String, now: Date = .now) throws -> Bool {
        try changeBedtimes { $0.setTime(time, in: room, at: now) }
    }

    /// The same for the Good Morning scene (F3c, N1).
    func setMorning(_ scene: String?, in room: String, now: Date = .now, names: [String]? = nil) throws -> Bool {
        try changeBedtimes { $0.setMorning(scene, in: room, at: now, names: names) }
    }

    /// Choices that follow their renamed scenes (F3c, N4).
    func moveBedtimes(_ moves: [SceneLedger.Tag: String?]) throws -> Bool {
        try changeBedtimes { $0.move(moves) }
    }

    private func changeBedtimes(_ change: (inout UsageBedtimes) -> Void) throws -> Bool {
        guard !isNewerBedtimes else { return false }
        var bedtimes = bedtimes()
        change(&bedtimes)
        try put(Self.bedtimesName, bedtimes)
        try modelContext.save()
        return true
    }

    private var isNewerBedtimes: Bool {
        guard let payload = record(Self.bedtimesName)?.payload, !payload.isEmpty else { return false }
        return (try? UsagePayload.decode(UsageBedtimes.self, from: payload)) == nil
    }

    // MARK: The automations this app made (F3.14)

    private static let ownMadeKey = "madeHere"

    /// This device's own part, which stays here.
    private struct OwnMade: Codable, Equatable {
        var known: [String: MadeKeeper.Known] = [:]
        var attached: [String: String] = [:]
        /// Nil as an earlier version wrote it (F3o).
        var partners: [String: MadeKeeper.Known]?
        /// What was said here, until iCloud has it: it can come before iCloud answers, and outlasts a sign-out.
        var waiting = MadeAutomations()
    }

    private var ownMade: OwnMade {
        value(Self.ownMadeKey).flatMap { try? JSONDecoder().decode(OwnMade.self, from: $0) } ?? OwnMade()
    }

    func made() -> MadeAutomations { decoded(MadeAutomations.self, Self.madeName) ?? MadeAutomations() }

    /// What's shared and what this device knows of it. Nothing is shared until iCloud has answered, nor
    /// while it's from a newer version of the app.
    func storedMade() -> MadeKeeper {
        let own = ownMade
        return MadeKeeper(shared: canChangeMade ? made().merged(with: own.waiting) : nil, known: own.known, attached: own.attached, partners: own.partners ?? [:])
    }

    /// Keeps what changed here, and adds it to whatever is there by now, marked for sending when that says
    /// something new. False when it isn't known what's there, or it's from a newer version: it isn't written
    /// over, and the change waits.
    func changeMade(_ change: MadeKeeper.Change) throws -> Bool {
        var own = ownMade
        (own.known, own.attached, own.waiting) = (change.known, change.attached, own.waiting.merged(with: change.shared))
        own.partners = change.partners.isEmpty ? nil : change.partners
        try setProgress(Self.ownMadeKey, try JSONEncoder().encode(own))
        try settleMade()
        try modelContext.save()
        return canChangeMade
    }

    private var canChangeMade: Bool {
        if let payload = record(Self.madeName)?.payload, !payload.isEmpty { return (try? UsagePayload.decode(MadeAutomations.self, from: payload)) != nil }
        return value(Self.madeAskedKey) != nil
    }

    /// Puts what's waiting into the record, and lets go of it once iCloud has all of it.
    private func settleMade() throws {
        var own = ownMade
        guard !own.waiting.entries.isEmpty, canChangeMade else { return }
        try put(Self.madeName, made().merged(with: own.waiting))
        guard record(Self.madeName)?.needsSending == false else { return }
        own.waiting = MadeAutomations()
        try setProgress(Self.ownMadeKey, try JSONEncoder().encode(own))
    }

    // MARK: What switches show as, and their relays (F50, E9)

    private static let ownShownKey = "shownHere", unsentShownKey = "shownUnsent"

    func shown() -> UsageShown { decoded(UsageShown.self, Self.shownName) ?? UsageShown() }

    /// Whether iCloud has answered what the other devices chose, in a way this version can read.
    var knowsShown: Bool {
        if let payload = record(Self.shownName)?.payload, !payload.isEmpty { return (try? UsagePayload.decode(UsageShown.self, from: payload)) != nil }
        return value(Self.shownAskedKey) != nil
    }

    /// Adds what was chosen here to the record, marked for sending when that says something new, and gives
    /// what was chosen elsewhere. Nil until it's known what's there, and which device is which.
    func settleShown(_ services: [ShownKeeper.Service], identities: [UsageServiceIdentity], now: Date = .now) throws -> [ShownKeeper.Change]? {
        guard knowsShown, let directory = decoded(UsageDirectory.self, Self.directoryName) else { return nil }
        let before = value(Self.ownShownKey).flatMap { try? JSONDecoder().decode(ShownKeeper.self, from: $0) } ?? ShownKeeper()
        var keeper = before, shown = shown()
        // Chosen here before signing out, and never sent.
        if let unsent = value(Self.unsentShownKey) {
            if let unsent = try? UsagePayload.decode(UsageShown.self, from: unsent) { shown = shown.merged(with: unsent) }
            try setProgress(Self.unsentShownKey, nil)
        }
        let changes = keeper.settle(services, keys: UsageKeys(identities), directory: directory, shown: &shown, now: now)
        if shown != self.shown() { try put(Self.shownName, shown) }
        if keeper != before { try setProgress(Self.ownShownKey, try JSONEncoder().encode(keeper)) }
        if modelContext.hasChanges { try modelContext.save() }
        return changes
    }

    // MARK: The changes someone marked (F47)

    private static let unsentChangesKey = "changesUnsent"

    func changes() -> UsageMarkedChanges { decoded(UsageMarkedChanges.self, Self.changesName) ?? UsageMarkedChanges() }

    /// Whether iCloud has answered what the other devices marked, in a way this version can read.
    var knowsChanges: Bool {
        if let payload = record(Self.changesName)?.payload, !payload.isEmpty { return !isNewerChanges }
        return value(Self.changesAskedKey) != nil
    }

    /// Adds, changes or deletes some and marks the record for sending. False when what's stored is from a
    /// newer version of the app: it isn't written over.
    func changeMarked(_ change: @Sendable (inout UsageMarkedChanges) -> Void) throws -> Bool {
        guard !isNewerChanges else { return false }
        var changes = changes()
        change(&changes)
        if changes != self.changes() { try put(Self.changesName, changes) }
        try modelContext.save()
        return true
    }

    private var isNewerChanges: Bool {
        guard let payload = record(Self.changesName)?.payload, !payload.isEmpty else { return false }
        return (try? UsagePayload.decode(UsageMarkedChanges.self, from: payload)) == nil
    }

    /// Marked here before signing out, and never sent: they wait for iCloud's answer. Those of two such times
    /// are put together.
    private func keepUnsent(_ payload: Data) throws {
        guard var unsent = try? UsagePayload.decode(UsageMarkedChanges.self, from: payload) else { return }
        if let earlier = unsentChanges { unsent = unsent.merged(with: earlier) }
        try setProgress(Self.unsentChangesKey, try UsagePayload.encode(unsent))
    }

    private var unsentChanges: UsageMarkedChanges? { value(Self.unsentChangesKey).flatMap { try? UsagePayload.decode(UsageMarkedChanges.self, from: $0) } }

    private func settleChanges() throws {
        guard let unsent = unsentChanges, knowsChanges else { return }
        let all = changes().merged(with: unsent)
        if all != changes() { try put(Self.changesName, all) }
        try setProgress(Self.unsentChangesKey, nil)
    }

    /// Who the devices are, for marking one.
    func directory() -> UsageDirectory { decoded(UsageDirectory.self, Self.directoryName) ?? UsageDirectory() }

    // MARK: What was changed in the room templates (F3.38, E11)

    func templates() -> RoomTemplates { decoded(RoomTemplates.self, Self.templatesName) ?? RoomTemplates() }

    /// Whether iCloud has answered what the other devices changed, in a way this version can read.
    var knowsTemplates: Bool {
        if let payload = record(Self.templatesName)?.payload, !payload.isEmpty { return (try? UsagePayload.decode(RoomTemplates.self, from: payload)) != nil }
        return value(Self.templatesAskedKey) != nil
    }

    /// This device's changes with every other's. Nothing is kept here for sending until it's known what's there, nor
    /// over a newer version's: this device's own file has all of it, and passes it on again the next time.
    /// `isNew`: the others don't have some of it yet.
    func settleTemplates(_ mine: RoomTemplates) throws -> (all: RoomTemplates, isNew: Bool)? {
        guard knowsTemplates else { return nil }
        let now = templates(), all = now.merged(with: mine)
        if all != now {
            try put(Self.templatesName, all)
            try modelContext.save()
        }
        return (all, all != now)
    }

    // MARK: Records every device can change

    /// iCloud's copy of one, put together with this device's. What only this device has still needs
    /// sending.
    func mergeShared(_ incoming: Incoming) throws {
        try merge(incoming)
        try settleMade()
        try settleChanges()
        try modelContext.save()
    }

    private func merge(_ incoming: Incoming) throws {
        switch incoming.name {
        case Self.bedtimesName: merge(incoming) { (theirs: UsageBedtimes) in theirs.merged(with: bedtimes()) }
        case Self.madeName: merge(incoming) { (theirs: MadeAutomations) in theirs.merged(with: made()) }
        case Self.shownName: merge(incoming) { (theirs: UsageShown) in theirs.merged(with: shown()) }
        case Self.changesName:
            // A newer version's can't be put together with what wasn't sent, which waits until this one can read it.
            if let own = record(Self.changesName), own.needsSending, !own.payload.isEmpty, (try? UsagePayload.decode(UsageMarkedChanges.self, from: incoming.payload)) == nil { try keepUnsent(own.payload) }
            merge(incoming) { (theirs: UsageMarkedChanges) in theirs.merged(with: changes()) }
        case Self.templatesName: merge(incoming) { (theirs: RoomTemplates) in theirs.merged(with: templates()) }
        default: break
        }
    }

    private func merge<Value: Codable & Equatable>(_ incoming: Incoming, _ merged: (Value) -> Value) {
        // Before the record has iCloud's payload.
        let theirs = try? UsagePayload.decode(Value.self, from: incoming.payload), all = theirs.map(merged)
        let record = record(incoming.name) ?? insert(incoming.name)
        record.systemFields = incoming.systemFields
        if let all, all != theirs, let payload = try? UsagePayload.encode(all) {
            record.payload = payload
            record.needsSending = true
            return
        }
        record.payload = incoming.payload
        record.needsSending = false
    }

    // MARK: Reading

    /// What the pages show: these blocks, and everything else.
    func snapshot(_ blocks: ClosedRange<Int>) -> UsageSnapshot {
        UsageSnapshot(directory: decoded(UsageDirectory.self, Self.directoryName) ?? UsageDirectory(),
                      history: UsageHistory(blocks.compactMap { decoded(UsageBlock.self, Self.blockName($0)) }),
                      heartbeat: decoded(UsageHeartbeat.self, Self.heartbeatName) ?? UsageHeartbeat())
    }

    /// Nil when no recorder has ever sent one.
    func heartbeat() -> UsageHeartbeat? { decoded(UsageHeartbeat.self, Self.heartbeatName) }

    func day(_ name: String) -> UsageDay? { decoded(UsageDay.self, name) }

    /// These records as they're stored, in one step, to be read off this actor (P3d).
    func payloads(_ wanted: Set<String>) -> [String: Data] {
        var fetch = FetchDescriptor<UsageRecord>()
        fetch.propertiesToFetch = [\.name]
        return ((try? modelContext.fetch(fetch)) ?? []).reduce(into: [:]) { result, record in
            if wanted.contains(record.name), !record.payload.isEmpty { result[record.name] = record.payload }
        }
    }

    /// Every finished day's record, by name, oldest first.
    func dayNames() -> [String] {
        var fetch = FetchDescriptor<UsageRecord>()
        fetch.propertiesToFetch = [\.name]
        return ((try? modelContext.fetch(fetch)) ?? []).map(\.name).filter { $0.hasPrefix("day-") }.sorted()
    }

    /// The oldest block there is; they go after `keep`.
    func firstBlock() -> Int? {
        var fetch = FetchDescriptor<UsageRecord>()
        fetch.propertiesToFetch = [\.name]
        return ((try? modelContext.fetch(fetch)) ?? []).map(\.name).filter { $0.hasPrefix("block-") }.compactMap { Int($0.dropFirst(6)) }.min()
    }

    var names: [String] { ((try? modelContext.fetch(FetchDescriptor<UsageRecord>())) ?? []).filter { !$0.payload.isEmpty }.map(\.name).sorted() }

    func payload(_ name: String) -> Data? { record(name)?.payload }

    // MARK: Syncing

    struct Outgoing: Sendable {
        var payload: Data
        var systemFields: Data?
    }

    /// What iCloud doesn't have yet. The heartbeat goes last: it says the rest is there.
    func pending() -> (saves: [String], deletes: [String]) {
        let records = (try? modelContext.fetch(FetchDescriptor<UsageRecord>(predicate: #Predicate { $0.needsSending }))) ?? []
        let saves = records.filter { !$0.payload.isEmpty }.map(\.name)
        return (saves.sorted { ($0 == Self.heartbeatName ? 1 : 0, $0) < ($1 == Self.heartbeatName ? 1 : 0, $1) },
                records.filter(\.payload.isEmpty).map(\.name).sorted())
    }

    func outgoing(_ names: [String]) -> [String: Outgoing] {
        names.reduce(into: [:]) { result, name in
            guard let record = record(name), !record.payload.isEmpty else { return }
            result[name] = Outgoing(payload: record.payload, systemFields: record.systemFields)
        }
    }

    /// iCloud has `payload` now. When it changed here meanwhile, it still needs sending.
    func sent(_ name: String, payload: Data?, systemFields: Data) throws {
        guard let record = record(name) else { return }
        record.systemFields = systemFields
        if record.payload == payload { record.needsSending = false }
        if name == Self.madeName { try settleMade() }
        try modelContext.save()
    }

    /// iCloud has another copy, or (nil) none any more: this Mac's is the right one, sent again on top.
    func keepOurs(_ name: String, systemFields: Data?) throws {
        guard let record = record(name) else { return }
        record.systemFields = systemFields
        record.needsSending = true
        try modelContext.save()
    }

    func deleted(_ names: [String]) throws {
        for name in names { if let record = record(name) { modelContext.delete(record) } }
        try modelContext.save()
    }

    /// iCloud has nothing of this Mac's any more (another account, or its zone is gone).
    func sendAll() throws {
        for record in try modelContext.fetch(FetchDescriptor<UsageRecord>()) {
            record.systemFields = nil
            if record.payload.isEmpty { modelContext.delete(record) } else { record.needsSending = true }
        }
        try modelContext.save()
    }

    struct Incoming: Sendable {
        var name: String
        var payload: Data
        var systemFields: Data
    }

    func received(_ records: [Incoming], deleted: [String]) throws {
        for incoming in records {
            guard !Self.sharedNames.contains(incoming.name) else {
                try merge(incoming)
                continue
            }
            let record = record(incoming.name) ?? insert(incoming.name)
            record.payload = incoming.payload
            record.systemFields = incoming.systemFields
            record.needsSending = false
        }
        for name in deleted { if let record = record(name) { modelContext.delete(record) } }
        try settleMade()
        try settleChanges()
        try modelContext.save()
    }

    /// Drops what came from iCloud: signed out, another account, or deleted there. A Mac that
    /// recorded before and does again reads its whole log back in. What it knows about its own
    /// automations by their IDs didn't come from there, so that stays, with what iCloud hasn't yet (F3.14).
    func clear() throws {
        if let shown = record(Self.shownName), shown.needsSending, !shown.payload.isEmpty { try setProgress(Self.unsentShownKey, shown.payload) }
        if let changes = record(Self.changesName), changes.needsSending, !changes.payload.isEmpty { try keepUnsent(changes.payload) }
        for record in try modelContext.fetch(FetchDescriptor<UsageRecord>()) { modelContext.delete(record) }
        try setProgress("import", nil)
        for key in Self.askedKeys { try setProgress(key, nil) }
        try modelContext.save()
    }

    func value(_ name: String) -> Data? { try? progress(name) }

    func setValue(_ name: String, _ value: Data?) throws {
        try setProgress(name, value)
        try modelContext.save()
    }

    // MARK: Records

    private func record(_ name: String) -> UsageRecord? {
        try? modelContext.fetch(FetchDescriptor<UsageRecord>(predicate: #Predicate { $0.name == name })).first
    }

    private func insert(_ name: String) -> UsageRecord {
        let record = UsageRecord(name: name)
        modelContext.insert(record)
        return record
    }

    private func decoded<Value: Decodable>(_ type: Value.Type, _ name: String) -> Value? {
        guard let payload = record(name)?.payload, !payload.isEmpty else { return nil }
        return try? UsagePayload.decode(type, from: payload)
    }

    /// The same content is the same bytes, so nothing's sent again without a change.
    private func put(_ name: String, _ value: some Encodable) throws {
        let payload = try UsagePayload.encode(value)
        let record = record(name) ?? insert(name)
        guard record.payload != payload else { return }
        record.payload = payload
        record.needsSending = true
    }

    /// Stays as a mark until iCloud's copy is gone too.
    private func remove(_ name: String) throws {
        guard let record = record(name) else { return }
        if record.systemFields == nil {
            modelContext.delete(record)
        } else {
            record.payload = Data()
            record.needsSending = true
        }
    }

    private func progress(_ name: String) throws -> Data? {
        try modelContext.fetch(FetchDescriptor<UsageProgress>(predicate: #Predicate { $0.name == name })).first?.value
    }

    private func setProgress(_ name: String, _ value: Data?) throws {
        let existing = try modelContext.fetch(FetchDescriptor<UsageProgress>(predicate: #Predicate { $0.name == name })).first
        guard let value else {
            if let existing { modelContext.delete(existing) }
            return
        }
        let progress = existing ?? UsageProgress(name: name)
        if existing == nil { modelContext.insert(progress) }
        progress.value = value
    }
}
