import Foundation

extension UsageLibrary {
    enum HomeAnswer: Sendable {
        case report(HomeUsageReport)
        /// Nothing at all to show, and why.
        case empty(UsageEmpty)
    }

    /// Home Usage for these devices, the whole home's or one room's (P3d). Reading and adding up are done off the main thread.
    func homeUsage(_ devices: [HomeUsageDevice], range: HomeUsageRange, room: HomeUsagePatterns.Room? = nil, automations: [HomeUsageAutomation] = [],
                   sensors: [HomeUsageSensors] = [], sleeps: [String: HomeUsageSleep] = [:], now: Date = .now) async -> HomeAnswer {
        let revision = revision, marked = marked, scope = HomeUsageLoader.Scope(devices: devices, range: range, room: room, automations: automations, sensors: sensors, sleeps: sleeps)
        func key(_ report: HomeUsageReport) -> HomeUsageLoader.Key {
            // By the home's midnight.
            let day = report.usage.calendar.startOfDay(for: now)
            return .init(revision: revision, day: day, late: isLate(report, now: now), marked: marked)
        }
        if let kept = homeReports[scope], kept.key == key(kept.report) { return .report(kept.report) }
        let loaded: HomeUsageLoader.Loaded
        let keys: UsageKeys
        if let sample = sampleSource {
            keys = sample.keys
            loaded = await HomeUsageLoader.sample(sample.snapshot, range: range, now: now, changes: true)
        } else {
            guard let store = await openStore() else { return .empty(emptyReason(now)) }
            keys = UsageKeys(identities())
            loaded = await HomeUsageLoader.load(store, range: range, marked: marked, now: now, current: .current)
        }
        guard !loaded.snapshot.isEmpty else { return .empty(emptyReason(now)) }
        // Something else was picked, or newer use came in, while it was read.
        if Task.isCancelled { return homeReports[scope].map { .report($0.report) } ?? .empty(emptyReason(now)) }
        let report = await HomeUsageLoader.report(devices, loaded, range: range, room: room, automations: automations, sensors: sensors, sleeps: sleeps, marked: marked, keys: keys, fetch: fetch, now: now,
                                                   kept: homeReports[scope]?.report)
        // Other rooms' stay while nothing new has come in, so going back to one is at once.
        homeReports = homeReports.filter { $0.value.key.revision == revision }
        homeReports[scope] = (key(report), report)
        return .report(report)
    }

    /// Whether each log's recorder has been quiet too long, which changes what an hour without
    /// anything means.
    func isLate(_ report: HomeUsageReport, now: Date) -> [Bool] {
        [report.heartbeat.home, report.heartbeat.media].map {
            if case .recorderLate = UsageFreshness.make(lastSeen: $0, heartbeat: report.heartbeat, fetch: fetch, now: now) { true } else { false }
        }
    }
}

/// Reads what Home Usage needs from the store and works it out, all off the main thread.
nonisolated enum HomeUsageLoader {
    /// What a report is about.
    struct Scope: Hashable {
        var devices: [HomeUsageDevice]
        var range: HomeUsageRange
        /// Nil for all rooms.
        var room: HomeUsagePatterns.Room?
        var automations: [HomeUsageAutomation] = []
        var sensors: [HomeUsageSensors] = []
        /// When someone sleeps in a room, by the room's ID (F50, C8).
        var sleeps: [String: HomeUsageSleep] = [:]
    }

    /// What a report was worked out from; the same again and it still holds.
    struct Key: Equatable {
        var revision: Int
        var day: Date
        var late: [Bool]
        var marked = UsageMarkedChanges()
    }

    struct Loaded: Sendable {
        var snapshot: UsageSnapshot
        /// The home's calendar.
        var calendar: Calendar
        /// The first day anything was recorded.
        var firstDay: Date?
    }

    @concurrent
    static func load(_ store: UsageStore, range: HomeUsageRange, marked: UsageMarkedChanges = .init(), now: Date, current: Calendar) async -> Loaded {
        // Today isn't shown, but what was left open last night may have been closed in it (F21, D6).
        // It's kept apart, so a device first recorded today doesn't change the days before.
        await load(store, current: current, through: now) { calendar, automations in
            // More for an automation's change than for a marked one (F47).
            HomeUsage.longerDays(range, automations, now: now, calendar: calendar) ?? HomeUsageMarkedChange.longerDays(range, marked, now: now, calendar: calendar)
        } days: { HomeUsage.days(range, now: now, calendar: $0) }
    }

    /// The days are picked by the home's calendar, which is worked out first. `longer`: more of them, only
    /// for the changes (F50).
    @concurrent
    static func load(_ store: UsageStore, current: Calendar, through: Date? = nil, longer: @Sendable (Calendar, UsageAutomations) -> [UsageDate]? = { _, _ in nil },
                     days: @Sendable (Calendar) -> [UsageDate]) async -> Loaded {
        let names = await store.dayNames()
        // The oldest days with something in them, and enough of the rest to know the home's clock.
        let some = Set(names.prefix(3) + stride(from: names.count - 1, through: 0, by: -14).map { names[$0] })
        let sampled = await decode(UsageDay.self, await store.payloads(some)).sorted { $0.key < $1.key }.map(\.value)
        let calendar = homeCalendar(sampled, current: current)

        let days = days(calendar)
        guard let first = days.first, let last = days.last else { return Loaded(snapshot: UsageSnapshot(), calendar: calendar) }
        // One block more, so what was already on when the first day began is known.
        let end = max(last.blocks.upperBound, through.map { UsageBlock.index(at: Int($0.timeIntervalSince1970)) } ?? 0)
        var snapshot = UsageSnapshot()
        let changed = await store.payloads([UsageStore.automationsName])[UsageStore.automationsName]
        snapshot.automations = changed.flatMap { try? UsagePayload.decode(UsageAutomations.self, from: $0) } ?? snapshot.automations
        let start = first.blocks.lowerBound - 1, longer = longer(calendar, snapshot.automations)?.first.map { min($0.blocks.lowerBound - 1, start) }
        let blocks = Set(((longer ?? start)...end).map(UsageStore.blockName))
        let stored = await store.payloads(blocks.union([UsageStore.directoryName, UsageStore.heartbeatName]))
        snapshot.directory = stored[UsageStore.directoryName].flatMap { try? UsagePayload.decode(UsageDirectory.self, from: $0) } ?? snapshot.directory
        snapshot.heartbeat = stored[UsageStore.heartbeatName].flatMap { try? UsagePayload.decode(UsageHeartbeat.self, from: $0) } ?? snapshot.heartbeat
        let all = Array(await decode(UsageBlock.self, stored.filter { blocks.contains($0.key) }).values)
        snapshot.history = UsageHistory(all.filter { (start...last.blocks.upperBound).contains($0.index) })
        if end > last.blocks.upperBound { snapshot.untilNow = UsageHistory(all.filter { $0.index >= start }) }
        if longer != nil { snapshot.longer = UsageHistory(all.filter { $0.index <= last.blocks.upperBound }) }
        var began = sampled.first { !$0.totals.isEmpty }.map { Date(timeIntervalSince1970: TimeInterval($0.start)) }
        // A day has totals once it's over, so on the first one only its blocks say it began.
        if began == nil, let first = await store.firstBlock() {
            let name = UsageStore.blockName(first)
            began = firstDay(await decode(UsageBlock.self, await store.payloads([name]))[name], calendar)
        }
        return Loaded(snapshot: snapshot, calendar: calendar, firstDay: began)
    }

    /// The day the first thing in the first block was recorded.
    private static func firstDay(_ block: UsageBlock?, _ calendar: Calendar) -> Date? {
        block?.pieces.values.flatMap(\.values).compactMap(\.first?.start).min().map {
            UsageDate(containing: Date(timeIntervalSince1970: TimeInterval($0)), calendar: calendar).start
        }
    }

    @concurrent
    static func sample(_ snapshot: @Sendable (Date, Int) -> UsageSnapshot, range: HomeUsageRange, now: Date, changes: Bool = false) async -> Loaded {
        var made = snapshot(now, 2 * range.days + 1)
        if changes, range == .week {
            let longer = snapshot(now, HomeUsage.changeDays + 1)
            made.longer = longer.history
            made.automations = longer.automations
        }
        let snapshot = made
        return Loaded(snapshot: snapshot, calendar: .current, firstDay: firstDay(snapshot.history.blocks.first { !$0.pieces.isEmpty }, .current))
    }

    @concurrent
    static func report(_ devices: [HomeUsageDevice], _ loaded: Loaded, range: HomeUsageRange, room: HomeUsagePatterns.Room? = nil, automations: [HomeUsageAutomation] = [],
                       sensors: [HomeUsageSensors] = [], sleeps: [String: HomeUsageSleep] = [:], marked: UsageMarkedChanges = .init(), keys: UsageKeys,
                       fetch: UsageFetch?, now: Date,
                       kept: HomeUsageReport? = nil) async -> HomeUsageReport {
        let usage = HomeUsage(devices, range: range, room: room, sensors: sensors, keys: keys, snapshot: loaded.snapshot, fetch: fetch, now: now, calendar: loaded.calendar)
        // The days read for a marked change alone aren't enough for an automation's (F47).
        let longer = HomeUsage.longerDays(range, loaded.snapshot.automations, now: now, calendar: loaded.calendar) == nil ? nil : HomeUsage.longer(devices, keys: keys, snapshot: loaded.snapshot, fetch: fetch, now: now, calendar: loaded.calendar)
        let changes = HomeUsageChanges(usage, longer: longer, sleeps: sleeps, automations: automations, marks: loaded.snapshot.automations)
        let report = HomeUsageReport(usage, kinds: Set(devices.map(\.kind)), heartbeat: loaded.snapshot.heartbeat, firstDay: loaded.firstDay, changes: changes,
                                     marked: HomeUsageMarkedChange.make(usage, marked, snapshot: loaded.snapshot))
        return kept?.updated(to: report) ?? report
    }

    /// One that can't be read is left out, so its time shows as not recorded.
    @concurrent
    private static func decode<Value: Decodable & Sendable>(_ type: Value.Type, _ stored: [String: Data]) async -> [String: Value] {
        let all = Array(stored), parts = min(max(ProcessInfo.processInfo.activeProcessorCount - 1, 1), max(all.count, 1))
        return await withTaskGroup(of: [(String, Value)].self) { group in
            for part in 0..<parts {
                group.addTask {
                    stride(from: part, to: all.count, by: parts).compactMap { index in
                        (try? UsagePayload.decode(type, from: all[index].value)).map { (all[index].key, $0) }
                    }
                }
            }
            var result: [String: Value] = [:]
            for await values in group { for (name, value) in values { result[name] = value } }
            return result
        }
    }

    /// The Mac at home made the daily totals from its own midnights, so they say which time zone
    /// the home is in: this device's, unless it's away. HomeKit doesn't say.
    static func homeCalendar(_ days: [UsageDay], current: Calendar) -> Calendar {
        func calendar(_ zone: TimeZone) -> Calendar {
            var calendar = current
            calendar.timeZone = zone
            return calendar
        }
        func fits(_ zone: TimeZone) -> Bool {
            let calendar = calendar(zone)
            return days.allSatisfy { UsageDate(containing: Date(timeIntervalSince1970: TimeInterval($0.start)), calendar: calendar).range == $0.start..<$0.end }
        }
        if fits(current.timeZone) { return current }
        return TimeZone.knownTimeZoneIdentifiers.lazy.compactMap(TimeZone.init(identifier:)).first(where: fits).map(calendar) ?? current
    }
}
