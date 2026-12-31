import Foundation
import os

// 32 - Faster Home Updates: the rules that keep `HomeKitStore` from rebuilding on every HomeKit
// callback, in small types with no HomeKit in them so they can be tested on their own.

/// What's waiting to be rebuilt: some accessories, the whole home, or a reload of the home's
/// structure first. A bigger kind absorbs a smaller one (a pending full rebuild covers any
/// accessory), and every accessory marked before a flush is in it.
nonisolated struct RebuildCoalescer<ID: Hashable & Sendable>: Sendable {
    enum Work: Equatable, Sendable {
        /// Rebuild the rooms these accessories are in, and the rooms their scenes reach.
        case partial(Set<ID>)
        /// Rebuild every room.
        case full
        /// Read the home's rooms and accessories again (`reload`), which rebuilds every room.
        case reload
    }

    private(set) var pending: Work?

    /// Marks one accessory. True when nothing was waiting before, so a flush needs scheduling.
    @discardableResult
    mutating func mark(_ id: ID) -> Bool {
        add(.partial([id]))
    }

    @discardableResult
    mutating func markFull() -> Bool {
        add(.full)
    }

    @discardableResult
    mutating func markReload() -> Bool {
        add(.reload)
    }

    /// What to rebuild now; nothing waits after it.
    mutating func take() -> Work? {
        defer { pending = nil }
        return pending
    }

    /// Drops everything waiting (the home went away, or a reload has just been done).
    mutating func reset() {
        pending = nil
    }

    /// A full rebuild was just done outside the scheduler: it covers any accessory and any
    /// full rebuild waiting, but not a reload.
    mutating func fullRebuildDone() {
        if pending != .reload { pending = nil }
    }

    private mutating func add(_ work: Work) -> Bool {
        let wasEmpty = pending == nil
        pending = switch (pending, work) {
        case (nil, _): work
        case (.reload, _), (_, .reload): .reload
        case (.full, _), (_, .full): .full
        case (.partial(let ids), .partial(let more)): .partial(ids.union(more))
        }
        return wasEmpty
    }
}

/// Runs the coalescer's work once, `delay` after the first mark since the last flush (A1): a
/// burst of callbacks inside that window becomes one rebuild. It doesn't wait for the burst to
/// end, so a steady stream of updates still shows within `delay`.
final class RebuildScheduler<ID: Hashable & Sendable> {
    typealias Work = RebuildCoalescer<ID>.Work

    var onFlush: ((Work) -> Void)?
    private var coalescer = RebuildCoalescer<ID>()
    private let delay: Duration
    private var task: Task<Void, Never>?
    /// Tells a flush scheduled before a reset from the one scheduled after it.
    private var generation = 0

    init(delay: Duration = .milliseconds(100)) {
        self.delay = delay
    }

    var pending: Work? { coalescer.pending }

    func mark(_ id: ID) {
        if coalescer.mark(id) { schedule() }
    }

    func markFull() {
        if coalescer.markFull() { schedule() }
    }

    func markReload() {
        if coalescer.markReload() { schedule() }
    }

    /// Drops what's waiting; nothing flushes until the next mark.
    func reset() {
        coalescer.reset()
        cancel()
    }

    /// A full rebuild was just done directly (after one of the app's own writes).
    func fullRebuildDone() {
        coalescer.fullRebuildDone()
        if coalescer.pending == nil { cancel() }
    }

    /// Waits for the scheduled flush, if there is one (for tests).
    func settle() async {
        await task?.value
    }

    private func schedule() {
        generation &+= 1
        let generation = generation
        let delay = delay
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.task = nil
            guard let work = self.coalescer.take() else { return }
            self.onFlush?(work)
        }
    }

    private func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
    }
}

/// Each room's automations, kept between rebuilds (A3): reading them from HomeKit's triggers
/// was over half of every rebuild, and they change only when the home's automations, scenes or
/// rooms do, never with a value. An entry is used only for the same room with the same
/// accessories and the same context: the time zone and language an automation's time is
/// formatted with, and which automations are on.
nonisolated struct RoomAutomationCache<Entry: Sendable>: Sendable {
    /// Something that happened in the home.
    enum Change: CaseIterable, Sendable {
        /// A characteristic's value (a notification or a read).
        case value
        case reachability
        case cameraProfiles
        /// An accessory's or a service's name, shown in an automation's actions and its start.
        case name
        /// An automation added, removed, renamed, turned on or off, or changed.
        case trigger
        /// A scene or an automation's actions added, removed, renamed or changed.
        case actionSet
        case serviceGroup
        /// The action sets this app made for its automations (`recordedActionSetIDs`).
        case recordedActionSets
        /// Rooms or accessories added, removed or moved, or an accessory's services (`reload`).
        case membership
        /// This app changed an automation or a scene (`setEnabled`, `saveAutomation`, a matched
        /// scene, the purifier cleanup), which HomeKit doesn't report back to it.
        case ownChange
        case zone

        /// Whether it can change what a room's automations read as.
        var invalidates: Bool {
            switch self {
            case .value, .reachability, .cameraProfiles, .zone: false
            case .name, .trigger, .actionSet, .serviceGroup, .recordedActionSets, .membership, .ownChange: true
            }
        }
    }

    private struct Stored: Sendable {
        var accessories: Set<UUID>
        var context: String
        var entry: Entry
    }

    private var entries: [String: Stored] = [:]

    var count: Int { entries.count }

    func entry(room: String, accessories: Set<UUID>, context: String) -> Entry? {
        guard let stored = entries[room], stored.accessories == accessories, stored.context == context else { return nil }
        return stored.entry
    }

    mutating func store(_ entry: Entry, room: String, accessories: Set<UUID>, context: String) {
        entries[room] = Stored(accessories: accessories, context: context, entry: entry)
    }

    mutating func note(_ change: Change) {
        if change.invalidates { entries.removeAll() }
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    /// What an automation's time is formatted with.
    static var currentContext: String {
        "\(TimeZone.current.identifier)|\(Locale.current.identifier)|\(Calendar.current.identifier)"
    }
}

/// The re-read after a launch or a return to the app (A7): from `refresh()` until the first
/// rebuild after the last read has come back. Counts only.
nonisolated struct ReadBurst: Sendable {
    private(set) var isActive = false
    private(set) var outstanding = 0
    private(set) var reads = 0
    private(set) var rebuilds = 0
    /// Tells reads from before a reset from later ones.
    private(set) var generation = 0

    mutating func begin() {
        isActive = true
        reads = 0
        rebuilds = 0
    }

    /// A read was sent; returns its generation, for `readFinished`.
    mutating func readStarted() -> Int {
        outstanding += 1
        reads += 1
        return generation
    }

    mutating func readFinished(generation: Int) {
        guard generation == self.generation, outstanding > 0 else { return }
        outstanding -= 1
    }

    /// A rebuild ran. True when the burst ends with it: every read is back.
    mutating func rebuilt() -> Bool {
        guard isActive else { return false }
        rebuilds += 1
        guard outstanding == 0 else { return false }
        isActive = false
        return true
    }

    /// The home went away: its reads no longer count, and the burst ends.
    mutating func reset() {
        generation &+= 1
        outstanding = 0
        isActive = false
    }
}

/// The store's signposts (A7), for Instruments' os_signpost track: each rebuild, with how many
/// rooms it rebuilt, and the re-read burst, with how many reads and rebuilds it took. Counts only.
enum StoreSignposts {
    nonisolated static let signposter = OSSignposter(subsystem: Bundle.main.bundleIdentifier ?? "HomeApp", category: "Store")
}

/// Counts view body evaluations as os_signpost events (32, S1), Debug only: the Rooms grid and
/// each room card, so a scroll profile shows what re-evaluates and how often.
enum ViewSignposts {
    #if DEBUG
    nonisolated private static let signposter = OSSignposter(subsystem: Bundle.main.bundleIdentifier ?? "HomeApp", category: "Views")
    #endif

    static func roomsGrid() {
        #if DEBUG
        signposter.emitEvent("Rooms Grid")
        HomeUsageProfile.body("Rooms")
        #endif
    }

    static func roomCard() {
        #if DEBUG
        signposter.emitEvent("Room Card")
        HomeUsageProfile.body("Room Card")
        #endif
    }
}
