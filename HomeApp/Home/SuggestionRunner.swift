import Foundation
import Observation

/// What a run is about: one light, or a room's lights one after another (S1a).
struct SuggestionRequest {
    let room: RoomSnapshot
    let lights: [SuggestionLight]
    let isRoom: Bool
    /// Reads the home's automations and scenes. The run gets only this, so it has nothing to write
    /// with (S15).
    let home: @MainActor () -> HomeAutomations?
    /// The room's fans, checked by code alone after the lights (W3, K2, K3). Only for a room's own
    /// run or the house's, never a light's.
    var fans: [SuggestionFan] = []
    /// Keeps what was found for them with the room's choices on this device, and gives the room as
    /// it then is, for its rows. Nothing in the home changes.
    var keepFans: @MainActor ([String: FanUse], UsageBedtimes?) -> StandardRoom? = { _, _ in nil }
    /// From wake-up to bedtime, in a room whose bedtime is known: no suggested hours go outside it
    /// (F3b, R12).
    var day: @MainActor (UsageBedtimes?) -> SuggestionHours? = { _ in nil }
    /// Works out when the room's Good Morning scene is usually run, which `day` goes by (F3b, R4).
    var readMorning: @MainActor (UsageLibrary) async -> Void = { _ in }

    /// Everything whose usage it goes by.
    var devices: [SuggestionDevice] { lights.map { .init(id: $0.id, subject: $0.subject) } + fans.map { .init(id: $0.id, subject: $0.subject) } }
}

/// A light or a fan, as its usage is looked up.
nonisolated struct SuggestionDevice: Hashable, Sendable {
    var id: String
    var subject: UsageSubject

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What the whole house's queue gives each room's run (W1); a room's or light's own run has none,
/// and goes the same way otherwise (Q12).
struct SuggestionQueueTurn {
    /// The usage, read once for every room (Q9).
    let uses: [String: SuggestionLightUse]
    /// The app has been in the background since this room began, so a request that failed may have
    /// failed for that (Q7).
    var wasAway: @MainActor () -> Bool = { false }
    /// Waits while the app is away, or a card or the editor is writing to the home.
    var untilSettled: @MainActor () async -> Void = {}
    /// Whether a change made in the home meanwhile means asking again (Q9).
    var checksHome = true
}

/// One run of Suggest Changes (P4): reads the usage, automations and scenes, asks the model about
/// each light, checks what it says, and only then puts the suggestions away. Cancelling its task at
/// any point keeps nothing, and leaves the older suggestions as they were (S2).
@Observable
final class SuggestionRunner {
    enum Phase: Equatable {
        case reading
        /// Which light it's on, for a room's: "Closet Light, 2 of 5".
        case asking(light: String, number: Int, of: Int)
        case finished
        /// Why it can't run, or couldn't.
        case unavailable(String)
        /// Usage can't be reached, or there's none.
        case noUsage(UsageEmpty)
        case stopped
    }

    /// What it read (S3).
    struct Sources: Equatable {
        var usage: String?
        var home: String?
        /// Automations HomeKit returned without a start, and automations and scenes with a part that
        /// couldn't be read. Those that aren't about the lights are only counted (R1).
        var unread: [String] = []
    }

    /// Why a room in the house's queue has to be run again, with nothing kept this time (W1).
    enum Again: Error { case wasAway, homeChanged }

    /// A light it couldn't do, and why.
    struct Failure: Equatable, Identifiable {
        var light: String
        var why: String
        var id: String { light }
    }

    private(set) var phase = Phase.reading
    private(set) var sources = Sources()
    private(set) var results: [Suggestion] = []
    private(set) var failures: [Failure] = []
    /// Lights hardly on in the empty room, which the model wasn't asked about.
    private(set) var skipped: [String] = []
    /// Why each light was left on, where no change passed the checks (R12).
    private(set) var causes: [String] = []
    /// For one light's own run, that it wasn't left on enough to be worth a change, and how long it
    /// was (F3b, R13).
    private(set) var notWorth: String?
    /// What was found for each fan, and the rows its room has for them (W3, K17).
    private(set) var fans: [StandardRoom.FanFinding] = []
    private(set) var rows: [StandardPlan] = []
    private(set) var modelLine: String?
    /// How long each answer took, for the house's own line.
    private(set) var times: [(route: ModelRoute, seconds: Double)] = []
    /// A light's request failed, rather than its usage missing.
    private(set) var hasFailedAnswer = false
    private(set) var again: Again?
    /// It went by a prompt edited in Settings (R16).
    private(set) var usedEditedPrompt = false
    /// Everything it knew and got, for Copy when there's no card (S16).
    private(set) var copyText: String?
    /// Whether it got to look at any light, so finding nothing means something.
    private(set) var hasLooked = false
    @ObservationIgnored private var hasStarted = false

    /// Runs once: a page that comes back on screen shows what it found.
    func run(_ request: SuggestionRequest, library: UsageLibrary?, suggestions: SuggestionStore, writer: any SuggestionWriter,
             choice: AutomationModelChoice, prompt: SuggestionPrompt.Instructions = SuggestionPromptSettings.current(), now: Date = .now,
             turn: SuggestionQueueTurn? = nil) async {
        guard !hasStarted else { return }
        hasStarted = true
        do {
            phase = try await perform(request, library, suggestions, writer, choice, prompt, now, turn)
        } catch {
            // Cancelled, or to be run again: nothing was kept.
            again = error as? Again
            (times, hasFailedAnswer) = ([], false)
            (results, failures, skipped, causes, modelLine, copyText, usedEditedPrompt) = ([], [], [], [], nil, nil, false)
            (fans, rows, notWorth) = ([], [], nil)
            phase = .stopped
        }
    }

    private func perform(_ request: SuggestionRequest, _ library: UsageLibrary?, _ suggestions: SuggestionStore, _ writer: any SuggestionWriter,
                         _ choice: AutomationModelChoice, _ prompt: SuggestionPrompt.Instructions, _ now: Date,
                         _ turn: SuggestionQueueTurn?) async throws -> Phase {
        let room = request.room
        guard !request.lights.isEmpty else { return .unavailable(String(localized: "There are no lights in this room.")) }
        guard room.sensors.contains(where: { $0.kind == .occupancy }) else {
            return .unavailable(String(localized: "This room has no occupancy sensor, so there’s no telling when it’s empty."))
        }
        // Every light would look left on in an empty room (F46).
        guard StandardSetStore.shared.uses[room.id]?.silentDays == nil else {
            return .unavailable(String(localized: "This room’s occupancy sensor hasn’t detected anyone, so there’s no telling when it’s empty."))
        }
        guard let home = request.home() else { return .unavailable(String(localized: "Apple Home hasn’t loaded its automations yet. Try again soon.")) }
        if case .failure(let unavailable) = ModelRoute.plan(choice, state: writer.state) { return .unavailable(unavailable.reason) }

        let uses: [String: SuggestionLightUse]
        if let turn {
            if let library { await request.readMorning(library) }
            try Task.checkCancellation()
            uses = turn.uses
        } else {
            await library?.refresh()
            try Task.checkCancellation()
            if let library { await request.readMorning(library) }
            let answer = await library?.suggestionUses(request.devices, now: now) ?? .empty(.notSetUp)
            try Task.checkCancellation()
            switch answer {
            case .empty(let reason): return .noUsage(reason)
            case .uses(let found): uses = found
            }
        }

        // What it read, and the lights it can ask about.
        var facts: [SuggestionFacts] = [], recorded: [Int] = [], unusable: Set<String> = []
        for light in request.lights {
            switch uses[light.id] {
            case .use(let use):
                recorded.append(use.recorded)
                if use.isLongEnough {
                    facts.append(.make(light, use: use, in: room, home: home))
                } else {
                    fail(light, String(localized: "Only \(UsageText.duration(use.recorded)) recorded. It takes 24 h."))
                    unusable.insert(light.id)
                }
            case .problem(let problem):
                fail(light, problem)
                unusable.insert(light.id)
            case nil:
                fail(light, String(localized: "Nothing recorded for it yet."))
                unusable.insert(light.id)
            }
        }
        // The fans it can go by (W3, K4).
        var fanUses: [String: FanUse] = [:], fanProblems: [String: String] = [:]
        for fan in request.fans {
            switch uses[fan.id] {
            case .use(let use):
                recorded.append(use.recorded)
                fanUses[fan.id] = FanUse(use)
            case .problem(let problem): fanProblems[fan.id] = problem
            case nil: fanProblems[fan.id] = String(localized: "Nothing recorded for it yet.")
            }
        }
        let checkable = request.fans.filter { fanUses[$0.id]?.isLongEnough == true }, total = facts.count + checkable.count
        sources.usage = Self.usageText(recorded)
        guard !facts.isEmpty || !checkable.isEmpty else {
            // One light, or all of them for the same reason: that's why, once.
            let reasons = Set(failures.map(\.why))
            guard reasons.count == 1, let why = reasons.first else { return .finished }
            failures = []
            return .unavailable(why)
        }
        let automations = Dictionary(facts.flatMap(\.automations).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scenes = Set(facts.flatMap { $0.scenes.map(\.id) })
        sources.home = Self.homeText(automations: automations.count, scenes: scenes.count)
        let unreadScenes = Dictionary(facts.flatMap(\.scenes).filter(\.hasUnread).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        sources.unread = automations.values.filter { !$0.isReadable }.map(\.name).sorted()
            + (automations.values.filter { $0.isReadable && $0.hasUnread }.map(\.name) + unreadScenes.values).sorted().map { String(localized: "\($0), in part") }
        // Any light will do: what's about none of them differs only by what's about the others.
        let elsewhere = Dictionary(facts.flatMap { $0.runners + $0.unread }.filter { !$0.isWhole && automations[$0.id] == nil }.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first }).count
        if elsewhere > 0 {
            sources.unread.append(elsewhere == 1 ? String(localized: "1 other automation") : String(localized: "\(elsewhere) other automations"))
        }

        var plans: [SuggestionPlan] = [], records: [String: SuggestionRecord] = [:], order: [String] = []
        for (index, light) in facts.enumerated() {
            if request.isRoom, light.use.empty.total < SuggestionUse.leastEmpty {
                skipped.append(light.light.name)
                continue
            }
            // Nothing new is asked while the app is away (Q7).
            await turn?.untilSettled()
            try Task.checkCancellation()
            phase = .asking(light: light.light.name, number: index + 1, of: total)
            do {
                let (json, sent, route, seconds) = try await ask(writer, light, prompt.text, choice, turn)
                try Task.checkCancellation()
                let read = try SuggestionReader.read(json, light)
                times.append((route, seconds))
                records[light.light.id] = SuggestionRecord(light: light.light.name, facts: sent.text, answer: json, modelLine: route.line(seconds: seconds),
                                                           dropped: read.dropped, changed: read.changed, leftOut: sent.leftOut)
                order.append(light.light.id)
                plans += read.proposals.map { SuggestionPlan(changes: $0.changes, facts: [light], notes: $0.notes, fills: $0.fills) }
                if read.proposals.isEmpty, !read.dropped.isEmpty, light.cause.isFound { causes.append(light.cause.text(light.light.name)) }
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if error is Again { throw error }
                hasFailedAnswer = true
                // With a prompt longer than the app's own, that's the part to shorten (R16).
                let isPrompt = prompt.isEdited && prompt.text.count > SuggestionPrompt.original.count
                fail(light.light, error is SuggestionTooLong
                    ? isPrompt ? Self.promptTooLong : String(localized: "This home’s automations and scenes are more than Apple Intelligence can read at once, even shortened.")
                    : String(localized: "Apple Intelligence couldn’t answer."))
                unusable.insert(light.light.id)
            }
        }
        try Task.checkCancellation()
        if !request.isRoom, let failure = failures.first {
            failures = []
            return .unavailable(failure.why)
        }
        if let turn {
            await turn.untilSettled()
            try Task.checkCancellation()
            if let now = request.home() {
                // A card made since the home was read would leave these suggestions out of date (Q9).
                if turn.checksHome, !facts.allSatisfy({ $0.isCurrent(in: room, now) }) { throw Again.homeChanged }
                // One made in another room only took a name.
                for plan in plans.indices {
                    for index in plans[plan].facts.indices { plans[plan].facts[index].takenNames = now.automations.map(\.name) }
                }
            }
        }
        for (index, fan) in checkable.enumerated() { phase = .asking(light: fan.name, number: facts.count + index + 1, of: total) }
        // Answers to every light it asked about failing isn't the same as nothing to change.
        hasLooked = !order.isEmpty || skipped.count == facts.count
        modelLine = Self.modelLine(times)
        usedEditedPrompt = prompt.isEdited && !order.isEmpty
        // What a bedroom's day leaves of them (F3b, R12), then what's worth making (R10).
        var isCut = false
        if let day = request.day(library?.knownBedtimes) {
            plans = plans.compactMap { plan in
                if let kept = plan.kept(to: day) { return kept }
                isCut = true
                for light in plan.lights { records[light.id]?.dropped.append("\(SuggestionText.title(plan)): its hours are outside the room’s day, \(SuggestionText.hours(day)).") }
                return nil
            }
        }
        let worth = SuggestionPlan.worthMaking(plans)
        for plan in worth.dropped {
            for light in plan.lights { records[light.id]?.dropped.append(Self.notWorthText(plan)) }
        }
        plans = worth.kept
        if !request.isRoom, plans.isEmpty, let light = facts.first,
           isCut || !worth.dropped.isEmpty || light.cause.isCounted && !light.leftOnUncovered.isEnough {
            notWorth = Self.notWorthText(light)
            // Without a count they say what the total can't.
            if light.cause.isCounted { causes = [] }
        }
        results = Suggestion.make(plans, records: records, roomID: room.id, room: room.name, date: now, prompt: prompt)
        // The cards first, checks included (R14), then what each light's came from.
        let promptText = SuggestionRecord.promptText(prompt)
        copyText = order.isEmpty ? nil : (results.map(\.cardText) + (promptText.isEmpty ? [] : [promptText.dropLast().joined(separator: "\n")])
            + order.compactMap { id in records[id].map { "\($0.light)\n\n\($0.text)" } }).joined(separator: "\n\n")
        suggestions.replace(request.lights.map(\.id), in: room.id, isRoom: request.isRoom, keeping: unusable, with: results)
        if !request.fans.isEmpty {
            let standard = request.keepFans(fanUses, library?.knownBedtimes)
            fans = standard?.fanFindings(missing: fanProblems) ?? []
            rows = standard?.rows().filter(\.isFound) ?? []
            copyText = [copyText, Self.fanText(fans, rows)].compactMap(\.self).joined(separator: "\n\n")
        }
        return .finished
    }

    private func fail(_ light: SuggestionLight, _ why: String) { failures.append(Failure(light: light.name, why: why)) }

    /// Private Cloud first, and on device once if it can't answer (S7), as the automation builder
    /// does. Whichever it is gets the most of the facts it can read at once, and what it got comes
    /// back with the answer.
    private func ask(_ writer: any SuggestionWriter, _ facts: SuggestionFacts, _ instructions: String,
                     _ choice: AutomationModelChoice, _ turn: SuggestionQueueTurn?) async throws -> (String, SuggestionFacts, ModelRoute, Double) {
        let route = try ModelRoute.plan(choice, state: writer.state).get()
        let clock = ContinuousClock()
        func timed(_ route: ModelRoute) async throws -> (String, SuggestionFacts, ModelRoute, Double) {
            let start = clock.now
            for detail in SuggestionFacts.Detail.allCases {
                let sent = facts.shortened(detail)
                guard await writer.fits(sent, instructions: instructions, choice: route.choice) else { continue }
                try Task.checkCancellation()
                do {
                    let json = try await writer.answer(sent, instructions: instructions, choice: route.choice)
                    return (json, sent, route, (clock.now - start) / .seconds(1))
                } catch is SuggestionTooLong {
                    continue
                }
            }
            throw SuggestionTooLong()
        }
        do {
            return try await timed(route)
        } catch {
            try checkAway(error, turn)
            guard !Task.isCancelled, let other = route.fallback(after: error, state: writer.state) else { throw error }
            do {
                return try await timed(other)
            } catch {
                try checkAway(error, turn)
                throw error
            }
        }
    }

    /// A request that failed while the app was away is asked again on return, with the rest of its
    /// room, before settling for the other model (Q7).
    private func checkAway(_ error: any Error, _ turn: SuggestionQueueTurn?) throws {
        guard !Task.isCancelled, !(error is SuggestionTooLong), turn?.wasAway() == true else { return }
        throw Again.wasAway
    }

    // MARK: Words

    /// "Nothing worth changing. Night Light was left on 2 times in the last week, 4 min in all."
    private static func notWorthText(_ facts: SuggestionFacts) -> String {
        let left = facts.missed(outside: []), seconds = left.reduce(0) { $0 + $1.range.count }
        guard !left.isEmpty else {
            let empty = facts.use.empty.total
            guard empty >= LeftOnBar.leastTime else { return String(localized: "Nothing worth changing. \(facts.light.name) wasn’t left on in the last week.") }
            return String(localized: "Nothing worth changing. \(facts.light.name) wasn’t left on as the room emptied, but it was on in the empty room for \(UsageText.duration(empty)) in the last week.")
        }
        return String(localized: "Nothing worth changing. \(facts.light.name) was left on \(UsageText.times(left.count)) in the last week, \(UsageText.duration(seconds)) in all.")
    }

    /// Why one was left out, for the copied record.
    private static func notWorthText(_ plan: SuggestionPlan) -> String {
        guard plan.turnsLightsOff else { return "\(SuggestionText.title(plan)): it goes with one that turns the light off, which was left out." }
        let left = plan.fixes
        return "\(SuggestionText.title(plan)): not worth it. It would have helped \(UsageText.times(left.count)), \(UsageText.duration(left.seconds)) in all."
    }

    /// What was found for each fan and why it has no row, then the rows, for Copy (W3, K17).
    static func fanText(_ fans: [StandardRoom.FanFinding], _ rows: [StandardPlan]) -> String? {
        guard !fans.isEmpty || !rows.isEmpty else { return nil }
        let found = fans.map { "- \($0.name): " + [$0.found, $0.why ?? String(localized: "It’s in a suggestion.")].filter { !$0.isEmpty }.joined(separator: " ") }
        return ([String(localized: "FANS")] + found + rows.map { "\n\($0.title)\n\($0.say.joined(separator: " "))\n\($0.subtitle)" }).joined(separator: "\n")
    }

    static var promptTooLong: String {
        String(localized: "Your edited Suggestion Prompt is too long for Apple Intelligence to read along with this home’s facts. Shorten or reset it in Settings.")
    }

    /// "37 h of usage", or "24 h to 37 h of usage" when a room's lights differ. Never more than there is.
    static func usageText(_ recorded: [Int]) -> String? {
        guard let least = recorded.min(), let most = recorded.max() else { return nil }
        func text(_ seconds: Int) -> String { seconds < 3600 ? UsageText.duration(seconds) : String(localized: "\(seconds / 3600) h") }
        return text(least) == text(most) ? String(localized: "\(text(most)) of usage") : String(localized: "\(text(least)) to \(text(most)) of usage")
    }

    static func homeText(automations: Int, scenes: Int) -> String {
        let first = automations == 1 ? String(localized: "1 automation") : String(localized: "\(automations) automations")
        let second = scenes == 1 ? String(localized: "1 scene") : String(localized: "\(scenes) scenes")
        return String(localized: "\(first) and \(second)")
    }

    /// Each model's time added up, one line for each that answered.
    static func modelLine(_ lines: [(route: ModelRoute, seconds: Double)]) -> String? {
        var totals: [(route: ModelRoute, seconds: Double)] = []
        for line in lines {
            if let index = totals.firstIndex(where: { $0.route == line.route }) { totals[index].seconds += line.seconds } else { totals.append(line) }
        }
        return totals.isEmpty ? nil : totals.map { $0.route.line(seconds: $0.seconds) }.joined(separator: ", ")
    }
}

/// One light's use, or why there's none.
nonisolated enum SuggestionLightUse: Equatable, Sendable {
    case use(SuggestionUse)
    case problem(String)
}

extension UsageLibrary {
    enum SuggestionAnswer: Sendable {
        case uses([String: SuggestionLightUse])
        case empty(UsageEmpty)
    }

    /// The last 7 days for these lights and fans, today included, by the home's own clock (S4). Read and
    /// worked out off the main thread.
    func suggestionUses(_ devices: [SuggestionDevice], now: Date) async -> SuggestionAnswer {
        let loaded: HomeUsageLoader.Loaded, keys: UsageKeys
        if let sample = sampleSource {
            keys = sample.keys
            loaded = await HomeUsageLoader.sample(sample.snapshot, range: .week, now: now)
        } else {
            guard let store = await openStore() else { return .empty(emptyReason(now)) }
            keys = UsageKeys(identities())
            loaded = await HomeUsageLoader.load(store, current: .current) { UsageDate.last(SuggestionUse.days, endingWith: now, calendar: $0) }
        }
        guard !loaded.snapshot.isEmpty else { return .empty(emptyReason(now)) }
        return .uses(await HomeUsageLoader.suggestionUses(devices, loaded, keys: keys, now: now))
    }
}

extension UsageLibrary {
    /// When the first of these lights came on in the morning, for each of the last 7 days that says
    /// (F3a, T7). Empty without usage on this device. Nothing is kept or sent.
    func firstLights(_ lights: [SuggestionDevice], now: Date) async -> [Int] {
        let loaded: HomeUsageLoader.Loaded, keys: UsageKeys
        if let sample = sampleSource {
            keys = sample.keys
            loaded = await HomeUsageLoader.sample(sample.snapshot, range: .week, now: now)
        } else {
            guard let store = await openStore() else { return [] }
            keys = UsageKeys(identities())
            loaded = await HomeUsageLoader.load(store, current: .current) { UsageDate.last(SuggestionUse.days, endingWith: now, calendar: $0) }
        }
        guard !loaded.snapshot.isEmpty else { return [] }
        return await HomeUsageLoader.firstLights(lights, loaded, keys: keys, now: now)
    }
}

extension UsageLibrary {
    /// When a room's Good Morning scene is usually run (F3b, R3), from the last 28 days. Nil without
    /// enough of them, or when two scenes share the name, since runs are kept by name.
    func usualMorning(_ scene: RoomScene, isAlone: Bool, now: Date) async -> BedroomMorning? {
        guard isAlone, let loaded = await loadForRuns(now) else { return nil }
        return await HomeUsageLoader.usualMorning(scene, loaded, ledger, now: now)
    }

    /// When a room's bedtime scene is usually run (F3c, N6), the same way.
    func usualBedtime(_ scene: RoomScene, isAlone: Bool, now: Date) async -> BedroomNight? {
        guard isAlone, let loaded = await loadForRuns(now) else { return nil }
        return await HomeUsageLoader.usualBedtime(scene, loaded, ledger, now: now)
    }

    /// When these scenes, which are run by hand, ran (F3.17), the same way, by ID.
    func handRuns(of scenes: [HandScene], now: Date) async -> [String: HandSceneRuns] {
        guard let loaded = await loadForRuns(now) else { return HandSceneRuns.unrecorded(scenes) }
        // A bedtime scene's runs were saved before F3e too, so they don't say the others are.
        let bedtimes = Set(bedtimes.tags.filter { $0.role == .bedtime }.flatMap { [$0.key] + ($0.names ?? []) })
        return await HomeUsageLoader.handRuns(scenes, loaded, ledger, bedtimes: bedtimes, now: now)
    }

    /// The last 28 days; nil with nothing recorded.
    private func loadForRuns(_ now: Date) async -> HomeUsageLoader.Loaded? {
        let loaded: HomeUsageLoader.Loaded
        if let sample = sampleSource {
            loaded = await HomeUsageLoader.sample(sample.snapshot, range: .month, now: now)
        } else {
            guard let store = await openStore() else { return nil }
            loaded = await HomeUsageLoader.load(store, current: .current) { UsageDate.last(BedroomMorning.lookBack, endingWith: now, calendar: $0) }
        }
        return loaded.snapshot.isEmpty ? nil : loaded
    }
}

nonisolated extension HomeUsageLoader {
    @concurrent
    static func usualMorning(_ scene: RoomScene, _ loaded: Loaded, _ ledger: SceneLedger, now: Date) async -> BedroomMorning? {
        BedroomMorning.usual(scene.id, ledger.runs(of: scene.id, key: UsageID.scene(scene.name), loaded.snapshot.history.runs),
                             days: UsageDate.last(BedroomMorning.lookBack, endingWith: now, calendar: loaded.calendar), calendar: loaded.calendar)
    }

    @concurrent
    static func usualBedtime(_ scene: RoomScene, _ loaded: Loaded, _ ledger: SceneLedger, now: Date) async -> BedroomNight? {
        BedroomNight.usual(ledger.runs(of: scene.id, key: UsageID.scene(scene.name), loaded.snapshot.history.runs), now: now, calendar: loaded.calendar)
    }

    @concurrent
    static func handRuns(_ scenes: [HandScene], _ loaded: Loaded, _ ledger: SceneLedger, bedtimes: Set<String>, now: Date) async -> [String: HandSceneRuns] {
        let history = loaded.snapshot.history, days = UsageDate.last(HandSceneRuns.lookBack, endingWith: now, calendar: loaded.calendar)
        let isWatching = history.hasLikelyRun(besides: bedtimes)
        return Dictionary(scenes.map { scene in
            (scene.id, HandSceneRuns.of(scene, ledger.runs(of: scene.id, key: UsageID.scene(scene.name), history.runs), days: days, isWatching: isWatching, now: now, calendar: loaded.calendar))
        }, uniquingKeysWith: { first, _ in first })
    }

    @concurrent
    static func firstLights(_ lights: [SuggestionDevice], _ loaded: Loaded, keys: UsageKeys, now: Date) async -> [Int] {
        let snapshot = loaded.snapshot
        let runs = lights.flatMap { light -> [UsageRun] in
            guard let maker = try? UsagePageMaker(subject: light.subject, keys: keys, directory: snapshot.directory, history: snapshot.history,
                                                  heartbeat: snapshot.heartbeat, now: now, calendar: loaded.calendar) else { return [] }
            return snapshot.history.activity(.on, of: maker.main).runs
        }
        return BedroomWakeUp.firstLights(runs, days: UsageDate.last(SuggestionUse.days, endingWith: now, calendar: loaded.calendar), calendar: loaded.calendar)
    }

    @concurrent
    static func suggestionUses(_ devices: [SuggestionDevice], _ loaded: Loaded, keys: UsageKeys, now: Date) async -> [String: SuggestionLightUse] {
        let snapshot = loaded.snapshot
        return devices.reduce(into: [:]) { result, device in
            do throws(UsagePageMaker.Unavailable) {
                let maker = try UsagePageMaker(subject: device.subject, keys: keys, directory: snapshot.directory, history: snapshot.history,
                                               heartbeat: snapshot.heartbeat, now: now, calendar: loaded.calendar)
                let use = SuggestionUse.make(maker.main, history: snapshot.history, now: now, lastSeen: maker.lastSeen, calendar: loaded.calendar)
                result[device.id] = use.map(SuggestionLightUse.use) ?? .problem(String(localized: "The room’s occupancy sensor has nothing recorded yet."))
            } catch {
                result[device.id] = switch error.problem {
                case .duplicate: .problem(String(localized: "Another device in this room has the same name, so its usage can’t be told apart."))
                case .notRecorded: .problem(String(localized: "Nothing recorded for it yet."))
                }
            }
        }
    }
}
