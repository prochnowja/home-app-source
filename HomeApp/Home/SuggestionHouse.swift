import Foundation
import Observation
import SwiftData
import UIKit

/// A room the house's run may check. Its request is made again just before it's checked, so it's
/// the room as it is then, with the choices saved for it.
struct SuggestionHouseRoom {
    let id: String
    /// What the room's own Suggest Changes would run; nil for a room without lights.
    let request: @MainActor () -> SuggestionRequest?
}

/// Suggest Changes for the whole house (W1): its rooms one after another, each run as its own
/// Suggest Changes is. It lives above the pages, so closing one doesn't stop it (Q3), and it's
/// what makes sure only one run goes at a time (Q6). Like a room's run, it has nothing to write
/// to the home with.
@Observable
final class SuggestionHouse {
    enum Phase: Equatable {
        case idle
        case reading
        /// "Kitchen, 2 of 10".
        case checking(room: String, number: Int, of: Int)
        case finished
        case stopped
        /// Why it can't run, or why it ended partway.
        case unavailable(String)
        case noUsage(UsageEmpty)
    }

    struct Room: Identifiable {
        enum State: Equatable {
            case waiting, checking, checked
            /// The run ended first.
            case notChecked
            case skipped(String)
        }

        let id: String
        let name: String
        var state = State.waiting
        /// What it found, once checked.
        var runner: SuggestionRunner?
    }

    /// What a run goes by, kept for Run Again.
    struct Job {
        /// Every room, in Rooms' order.
        let rooms: @MainActor () -> [SuggestionHouseRoom]
        let library: UsageLibrary?
        let suggestions: SuggestionStore
        var choice: @MainActor () -> AutomationModelChoice = { AutomationSettings.choice() }
        var prompt: @MainActor () -> SuggestionPrompt.Instructions = { SuggestionPromptSettings.current() }
        var now: @MainActor () -> Date = { .now }
    }

    private(set) var phase = Phase.idle { didSet { updateAwake() } }
    /// Those it checks, in order, then those it skips.
    private(set) var rooms: [Room] = []
    /// A room's or light's own runs that are going.
    private var ownRuns: Set<UUID> = []
    private var isActive = true
    /// The app has been in the background since the room being checked began.
    @ObservationIgnored private var wasAway = false
    @ObservationIgnored private var job: Job?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .reading, .checking: true
        case .idle, .finished, .stopped, .unavailable, .noUsage: false
        }
    }

    /// The runner of the room it's on, for which light that is.
    var current: SuggestionRunner? { rooms.first { $0.state == .checking }?.runner }

    // MARK: One run at a time (Q6)

    var hasOwnRun: Bool { !ownRuns.isEmpty }

    /// A room's or light's own run; false, without running, while the house is being checked.
    /// Closing its page, which cancels this, gives the turn back at once, whenever the model notices.
    func ownRun(_ run: () async -> Void) async -> Bool {
        guard !isRunning else { return false }
        let id = UUID()
        ownRuns.insert(id)
        await withTaskCancellationHandler(operation: run) {
            Task { @MainActor in self.ownRuns.remove(id) }
        }
        ownRuns.remove(id)
        return true
    }

    // MARK: Staying awake (Q7)

    /// How many of its pages show: an iPad can have one in each window.
    @ObservationIgnored private var pages = 0 { didSet { updateAwake() } }
    @ObservationIgnored private var isAwake = false
    @ObservationIgnored var setAwake: (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 }

    func pageAppeared() { pages += 1 }
    func pageDisappeared() { pages = max(0, pages - 1) }

    /// Only while a page shows a run that's going.
    private func updateAwake() {
        guard isAwake != (pages > 0 && isRunning) else { return }
        isAwake.toggle()
        setAwake(isAwake)
    }

    // MARK: Starting and stopping

    /// Only from a tap (Q2). False when it can't start: it's going already, or a room's own run is.
    @discardableResult
    func start(_ job: Job, role: AppRole = .current) -> Bool {
        guard role == .setup, !isRunning, !hasOwnRun else { return false }
        self.job = job
        phase = .reading
        rooms = []
        // One that was stopped may still be finding that out.
        let last = task
        task = Task {
            await last?.value
            guard !Task.isCancelled else { return }
            await perform(job)
        }
        return true
    }

    @discardableResult
    func runAgain(role: AppRole = .current) -> Bool { job.map { start($0, role: role) } ?? false }

    /// Finished rooms keep their results; the one it's on keeps nothing new (Q4).
    func stop() {
        guard isRunning else { return }
        task?.cancel()
        end(.stopped)
    }

    private func end(_ phase: Phase) {
        for index in rooms.indices {
            switch rooms[index].state {
            // Its suggestions were put away just before this.
            case .checking where rooms[index].runner?.phase == .finished: rooms[index].state = .checked
            case .checking, .waiting: rooms[index].state = .notChecked
            case .checked, .notChecked, .skipped: break
            }
        }
        self.phase = phase
    }

    /// Whether the app is on screen. Nothing new is asked while it isn't (Q2, Q7).
    func setActive(_ active: Bool) {
        if !active { wasAway = true }
        if isActive != active { isActive = active }
    }

    /// For tests: until the run has ended.
    func finish() async { await task?.value }

    // MARK: The run

    private func perform(_ job: Job) async {
        let suggestions = job.suggestions, writer = suggestions.makeWriter(), choice = job.choice(), prompt = job.prompt(), now = job.now()
        let listed = job.rooms(), all = listed.compactMap { room in room.request().map { (room: room, request: $0) } }
        guard let first = all.first else {
            return end(.unavailable(listed.isEmpty ? String(localized: "Apple Home hasn’t loaded its rooms yet. Try again soon.")
                : String(localized: "There are no lights in this home.")))
        }
        guard first.request.home() != nil else {
            return end(.unavailable(String(localized: "Apple Home hasn’t loaded its automations yet. Try again soon.")))
        }
        /// Why Apple Intelligence can't answer now (Q13).
        func unavailable() -> String? {
            if case .failure(let unavailable) = ModelRoute.plan(choice, state: writer.state) { unavailable.reason } else { nil }
        }
        if let why = unavailable() { return end(.unavailable(why)) }

        await job.library?.refresh()
        guard !Task.isCancelled else { return }
        let devices = all.flatMap(\.request.devices)
        let answer = await job.library?.suggestionUses(devices, now: now) ?? .empty(.notSetUp)
        guard !Task.isCancelled else { return }
        let uses: [String: SuggestionLightUse]
        switch answer {
        case .empty(let reason): return end(.noUsage(reason))
        case .uses(let found): uses = found
        }

        let order = SuggestionHouseOrder.make(all.map { _, request in
            .init(id: request.room.id, hasSensor: request.room.sensors.contains { $0.kind == .occupancy }, lights: request.lights.map(\.id), fans: request.fans.map(\.id))
        }, uses: uses)
        let byID = Dictionary(all.map { ($0.request.room.id, $0) }, uniquingKeysWith: { first, _ in first })
        let queue = order.check.compactMap { byID[$0] }
        rooms = queue.map { Room(id: $0.request.room.id, name: $0.request.room.name) }
            + order.skip.compactMap { skip in byID[skip.id].map { Room(id: skip.id, name: $0.request.room.name, state: .skipped(skip.why.text)) } }

        for (index, item) in queue.enumerated() {
            phase = .checking(room: rooms[index].name, number: index + 1, of: queue.count)
            rooms[index].state = .checking
            var tries: [SuggestionRunner.Again: Int] = [.wasAway: 1, .homeChanged: 2]
            while true {
                await untilReady(suggestions)
                guard !Task.isCancelled else { return }
                if let why = unavailable() { return end(.unavailable(why)) }
                guard let request = item.room.request() else {
                    rooms[index].state = .skipped(String(localized: "No lights any more"))
                    break
                }
                // Its lights or fans were changed since the usage was read: that's read again, for it alone.
                var roomUses = uses
                if !Set(request.devices).isSubset(of: devices) {
                    if case .uses(let found) = await job.library?.suggestionUses(request.devices, now: now) { roomUses = found }
                    guard !Task.isCancelled else { return }
                }
                let runner = SuggestionRunner()
                rooms[index].runner = runner
                wasAway = !isActive
                let mayRepeat = tries[.wasAway] != 0, checksHome = tries[.homeChanged] != 0
                await runner.run(request, library: job.library, suggestions: suggestions, writer: writer, choice: choice, prompt: prompt, now: now,
                                 turn: SuggestionQueueTurn(uses: roomUses, wasAway: { [weak self] in mayRepeat && self?.wasAway == true },
                                                           untilSettled: { [weak self] in await self?.untilReady(suggestions) },
                                                           checksHome: checksHome))
                guard !Task.isCancelled else { return }
                if let again = runner.again {
                    tries[again, default: 1] -= 1
                    continue
                }
                rooms[index].state = .checked
                // It stopped being available partway (Q13).
                if runner.hasFailedAnswer, let why = unavailable() { return end(.unavailable(why)) }
                break
            }
        }
        end(.finished)
    }

    /// On screen, and nothing being written to the home by a card or the editor.
    private func untilReady(_ suggestions: SuggestionStore) async {
        for await isReady in Observations({ self.isActive && !suggestions.isBusy }) where isReady { return }
    }

    // MARK: What it found

    /// Those of a room's still to be looked at. One made or put away since isn't counted, as the
    /// sparkles don't.
    static func waiting(_ runner: SuggestionRunner, _ suggestions: SuggestionStore?) -> [Suggestion] {
        guard let suggestions else { return runner.results }
        return runner.results.compactMap { suggestions[$0.id] }.filter { $0.isOpen && !suggestions.isCovered($0) }
    }

    /// The same for the rows about its fans (W3, K17): added, dismissed or not found any more, one is gone.
    static func waitingRows(_ runner: SuggestionRunner, _ standard: StandardSetStore = .shared) -> [StandardPlan] {
        guard let room = runner.rows.first?.roomID else { return [] }
        let found = Set(runner.rows.map(\.row))
        return (standard.found[room] ?? []).filter { found.contains($0.row) }
    }

    /// "6 suggestions in 4 rooms" (Q16).
    func summary(_ suggestions: SuggestionStore?, _ standard: StandardSetStore = .shared) -> String {
        let checked = rooms.filter { $0.state == .checked }.compactMap(\.runner)
        let counts = checked.map { Self.waiting($0, suggestions).count + Self.waitingRows($0, standard).count }.filter { $0 > 0 }, count = counts.reduce(0, +)
        guard count > 0 else {
            return checked.isEmpty ? String(localized: "No rooms to check")
                : checked.allSatisfy({ $0.results.isEmpty && $0.rows.isEmpty }) ? String(localized: "No suggestions") : String(localized: "No suggestions left")
        }
        let first = count == 1 ? String(localized: "1 suggestion") : String(localized: "\(count) suggestions")
        return counts.count == 1 ? String(localized: "\(first) in 1 room") : String(localized: "\(first) in \(counts.count) rooms")
    }

    /// Each model's time over the whole run.
    var modelLine: String? { SuggestionRunner.modelLine(rooms.compactMap(\.runner).flatMap(\.times)) }
    var usedEditedPrompt: Bool { rooms.contains { $0.runner?.usedEditedPrompt == true } }

    /// Every checked room's text under its name, then the rest and why (Q18).
    var copyText: String? {
        guard !isRunning, !rooms.isEmpty else { return nil }
        let checked = rooms.filter { $0.state == .checked }.compactMap { room in room.runner.map { "\(room.name.localizedUppercase)\n\n\($0.fullText)" } }
        let rest = rooms.compactMap { room -> String? in
            switch room.state {
            case .skipped(let why): "- \(room.name): \(why)"
            case .notChecked: "- \(room.name): \(String(localized: "Not checked"))"
            case .waiting, .checking, .checked: nil
            }
        }
        return (checked + (rest.isEmpty ? [] : ["NOT CHECKED\n" + rest.joined(separator: "\n")])).joined(separator: "\n\n\n")
    }
}

extension SuggestionRunner {
    /// Copy's text, and what the page says beside it.
    var fullText: String {
        var parts = [copyText].compactMap(\.self)
        switch phase {
        case .unavailable(let why): parts.append(why)
        case .finished: if results.isEmpty, rows.isEmpty, hasLooked, causes.isEmpty { parts.append(String(localized: "Nothing to change.")) }
        // The queue read the usage before any room, so a room never has none.
        case .reading, .asking, .stopped, .noUsage: break
        }
        parts += causes.map { String(localized: "\($0) No change passed the checks.") }
        parts += failures.map { "\($0.light): \($0.why)" }
        if !skipped.isEmpty { parts.append(String(localized: "Hardly on in the empty room: \(SuggestionText.list(skipped))")) }
        return parts.joined(separator: "\n\n")
    }
}

extension SuggestionHouse.Job {
    /// The whole home as Rooms shows it. Each room's request is the one its own ••• menu makes (Q12).
    init(source: RoomsScreen.Source, context: ModelContext, library: UsageLibrary?, suggestions: SuggestionStore) {
        self.init(rooms: {
            source.arrangedRooms(in: context).map { room in
                SuggestionHouseRoom(id: room.id) {
                    guard let store = source.store(for: room.id), let room = store.room else { return nil }
                    let existing = RoomLightsEditing.find(room.id, in: RoomLightsEditing.all(in: context))
                    return DeviceRoomContext.make(room: room, existing: existing, store: store, writes: RoomLightWrites(), context: context).suggestions()
                }
            }
        }, library: library, suggestions: suggestions)
    }
}
