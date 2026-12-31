import Foundation

// F3.17 - Scenes You Run Yourself: a room's scenes that no automation runs, along its day at the time
// they usually run (H1 to H7). Pure: which scenes they are, when they run, and what's said about it.

/// One of them, with what doesn't come from the record.
nonisolated struct HandScene: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Everything it sets, in words; other rooms' devices as how many.
    var sets: [String]
    /// It sets something in another room too, so Run does more than what's here (H5).
    var alsoElsewhere = false
    /// No other scene in the home has its name; runs are kept by name.
    var isAlone = true
    /// It sets enough for the recorder to notice a run (`UsageRunWatch.fewest`).
    var canBeSeen = true
    /// As HomeKit has it, which can be newer than what the recorder has sent.
    var lastRun: Date?
}

/// When a scene that's run by hand runs, from the runs the recorder keeps (H2, H3).
nonisolated struct HandSceneRuns: Equatable, Sendable {
    enum Timing: Equatable, Sendable {
        /// At about this time, on so many of the last days.
        case usual(TimeOfDay, days: Int)
        /// On enough days, but too far apart to say a time.
        case different
        /// On too few days so far.
        case few(Int)
        /// None seen, though the recorder has seen others.
        case unseen
        /// The recorder has saved no scene's runs but a bedtime scene's, as before F3e (H11).
        case unwatched
        /// This device has no record at all.
        case unrecorded
        /// Another scene has the name.
        case sharesName
        /// It sets too little to be told from anything else.
        case tooSmall
    }

    var timing: Timing
    /// In those days, oldest first.
    var runs: [UsageSceneRun] = []

    /// How far back it looks, how many of the days have to have a run, and how far apart in minutes the
    /// times may be. A proposal, not measured (H7).
    static let lookBack = BedroomMorning.lookBack, leastDays = 3, widest = 3 * 60

    /// For a device without a record.
    static func unrecorded(_ scenes: [HandScene]) -> [String: HandSceneRuns] {
        Dictionary(scenes.map { ($0.id, HandSceneRuns(timing: .unrecorded)) }, uniquingKeysWith: { first, _ in first })
    }

    var usual: TimeOfDay? { if case .usual(let time, _) = timing { time } else { nil } }

    /// `days`: the ones it looks at. `isWatching`: the recorder has seen a scene like this run.
    static func of(_ scene: HandScene, _ recorded: [UsageSceneRun], days: [UsageDate], isWatching: Bool, now: Date, calendar: Calendar) -> HandSceneRuns {
        guard scene.isAlone else { return HandSceneRuns(timing: .sharesName) }
        func counts(_ run: UsageSceneRun) -> Bool { run.date <= now && days.contains { $0.range.contains(run.at) } }
        var runs = recorded.filter(counts)
        guard !runs.isEmpty || isWatching && scene.canBeSeen else { return HandSceneRuns(timing: scene.canBeSeen ? .unwatched : .tooSmall) }
        // Its own last run counts too, once, so the days agree with the runs that are listed.
        if let own = scene.lastRun.map({ UsageSceneRun(at: Int($0.timeIntervalSince1970.rounded(.down))) }), counts(own), !runs.contains(where: { abs($0.at - own.at) <= UsageSceneRun.same }) {
            runs = (runs + [own]).sorted { $0.at < $1.at }
        }
        guard let (time, ran) = usual(runs, calendar) else { return HandSceneRuns(timing: .unseen) }
        return HandSceneRuns(timing: ran < leastDays ? .few(ran) : time.map { .usual($0, days: min(ran, days.count)) } ?? .different, runs: runs)
    }

    /// The middle of the first run each day, nil when those are too far apart, and how many days it's from.
    /// A second run on a day says nothing about when it's usually run, so it doesn't count for either. Nor
    /// does one odd day, the one furthest from the rest, where enough others are close together without it.
    private static func usual(_ runs: [UsageSceneRun], _ calendar: Calendar) -> (time: TimeOfDay?, days: Int)? {
        guard let all = Days(runs, calendar) else { return nil }
        if let time = all.middle { return (time, all.firsts.count) }
        guard all.firsts.count > leastDays else { return (nil, all.firsts.count) }
        // Without its odd day the clock may turn over elsewhere, so it's worked out again.
        let rest = all.firsts.keys.sorted().compactMap { odd in Days(all.runs.filter { $0.key != odd }.flatMap(\.value), calendar) }
        guard let closest = rest.min(by: { $0.spread < $1.spread }), closest.firsts.count >= leastDays, let time = closest.middle else { return (nil, all.firsts.count) }
        return (time, closest.firsts.count)
    }

    /// The runs by day. The clock is a circle and the day turns over in its longest stretch without a run,
    /// so runs on both sides of midnight are one evening's and close together.
    private struct Days {
        var runs: [Date: [UsageSceneRun]] = [:]
        /// Each day's first, in minutes since the day turned over.
        var firsts: [Date: Int] = [:]
        private var turn: Int

        /// Nil without a run.
        init?(_ all: [UsageSceneRun], _ calendar: Calendar) {
            func minutes(_ run: UsageSceneRun) -> Int {
                let parts = calendar.dateComponents([.hour, .minute], from: run.date)
                return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
            let clock = Set(all.map(minutes)).sorted()
            guard let first = clock.first else { return nil }
            let gaps = zip(clock, clock.dropFirst() + [first + 1440]).map { (from: $0, length: $1 - $0) }
            guard let longest = gaps.max(by: { $0.length < $1.length }) else { return nil }
            // On a step of 5, as the middle is rounded to.
            turn = (longest.from + longest.length / 2) % 1440 / 5 * 5
            for run in all {
                let minutes = minutes(run), today = calendar.startOfDay(for: run.date)
                let day = minutes < turn ? calendar.date(byAdding: .day, value: -1, to: today) ?? today : today
                runs[day, default: []].append(run)
                firsts[day] = min(firsts[day] ?? .max, (minutes - turn + 1440) % 1440)
            }
        }

        var spread: Int { (firsts.values.max() ?? 0) - (firsts.values.min() ?? 0) }

        /// Nil when they're too far apart.
        var middle: TimeOfDay? {
            guard spread <= HandSceneRuns.widest, let middle = StandardRoom.middle(of: Array(firsts.values), least: 1) else { return nil }
            let time = (middle.minutes + turn) % 1440
            return TimeOfDay(hour: time / 60, minute: time % 60)
        }
    }

    // MARK: What it says

    /// Under its name. Why there's no time instead, where there isn't one (H11). What was recorded is only
    /// for who sees Home Usage; nil where there's nothing else to say.
    func text(showsRecord: Bool) -> String? {
        switch timing {
        case .usual(let time, let days):
            showsRecord ? String(localized: "Usually, \(days) of the last \(Self.lookBack) days") : String(localized: "Usually around \(SuggestionText.time(time))")
        case .different: String(localized: "At different times")
        case _ where !showsRecord: nil
        case .few(let days): days == 1 ? String(localized: "Ran on 1 day so far") : String(localized: "Ran on \(days) days so far")
        case .unseen: String(localized: "No runs seen yet")
        case .unwatched: String(localized: "The Mac hasn’t recorded scenes like this yet")
        case .unrecorded: String(localized: "Nothing recorded yet")
        case .sharesName: String(localized: "Another scene has this name, so their runs can’t be told apart")
        case .tooSmall: String(localized: "It sets only one thing, too little to tell when it runs")
        }
    }
}

nonisolated extension StandardRoom {
    /// The room's scenes to run by hand, in its own order; none where it has no timeline (H1, H5).
    /// Automations' own actions aren't among a room's scenes in the first place.
    var handScenes: [HandScene] {
        guard hasDay else { return [] }
        // Those with a place of their own on the day: a bedroom's Good Morning scene while it has its row
        // there (F3b, R1), and its bedtime scene. Anywhere else a Good Morning scene is one like the rest.
        let morning = isBedroom ? handScene(items)?.id : nil, here = home.services(in: room)
        return room.scenes.compactMap { scene in
            guard !choices.hiddenScenes.contains(scene.id), let read = home.scenes.first(where: { $0.id == scene.id }), isRunByHand(scene),
                  scene.id != morning, UsageID.scene(scene.name) != bedtimeKey, !isAutomations(scene.name) else { return nil }
            return HandScene(id: scene.id, name: scene.name, sets: read.says(vocabulary, here: here), alsoElsewhere: home.isWholeHouse(scene, from: room), isAlone: home.isAlone(scene), canBeSeen: read.canBeSeen, lastRun: scene.lastRun)
        }
    }

    /// No automation runs it, whichever room lists that one, nor holds a copy of its actions as the Home
    /// app makes. A button's press is someone running it. A start this app can't read may not be, so
    /// then it isn't said to be by hand.
    private func isRunByHand(_ scene: RoomScene) -> Bool {
        !home.automations.contains { !$0.allStarts.allSatisfy(\.isButton) && RoomNight.runs($0, scene, in: home) }
    }

    /// Named as this app names the scene with an automation's actions. One whose automation is gone, or that
    /// two run, is listed with the room's own.
    private func isAutomations(_ name: String) -> Bool {
        !UsageRunWatch.isWatched(name) || StandardKind.allCases.flatMap { $0.sceneNames(in: room.name) }.contains(name.replacing(#/ \d+$/#, with: ""))
    }

    /// Run at a Set Time… on one of them (H4): an automation that runs the scene as it is, like Good
    /// Morning's (F3b, R2). There only while it's asked for.
    func sceneTime(_ id: String, _ tweak: StandardTweak) -> StandardPlan? {
        guard handScenes.contains(where: { $0.id == id }), let scene = home.scenes.first(where: { $0.id == id }) else { return nil }
        var plan = plan(.sceneTime(id), .time, tweak)
        let time = tweak.time ?? Self.anyTime, at = SuggestionText.time(time)
        plan.time = time
        if tweak.time == nil { plan.notes = [String(localized: "Nothing says when it’s usually run, so \(at) is only a start.")] }
        plan.scene = .init(id: id, name: scene.name)
        let name = "\(room.name) - \(scene.name)", taken = home.automations.map(\.name) + home.scenes.map(\.name)
        var draft = AutomationDraft(name: SceneNames.candidates(exactly: name, taken: taken).first ?? name, start: .time(time), steps: scene.steps)
        draft.lockedScene = scene.name
        plan.new = draft
        plan.title = String(localized: "Run \(scene.name) at a Set Time")
        plan.lines = [.init(mark: .adds, text: String(localized: "Adds \(draft.name)"))]
        plan.say = [String(localized: "At \(at) every day, the scene \(scene.name) runs. The scene itself stays as it is.")]
        let elsewhere = SuggestionFacts.elsewhere(scene.steps, scene.alsoSets, here: home.services(in: room))
        if elsewhere > 0 { plan.say.append(String(localized: "It also sets \(SuggestionFacts.devicesElsewhere(elsewhere)).")) }
        // A lock or a door is always said.
        if !scene.securing.isEmpty { plan.say.append(String(localized: "It also sets \(SuggestionText.list(scene.securing.map(\.text))).")) }
        return plan
    }

    private static let anyTime = TimeOfDay(hour: 19, minute: 0)
}

nonisolated extension HomeAutomations.Scene {
    /// Everything it sets, in words, and that there's more where this app can't read all of it. What isn't
    /// `here` is only counted, but a lock or a door is always said.
    func says(_ vocabulary: AutomationVocabulary, here: Set<String>) -> [String] {
        let elsewhere = SuggestionFacts.elsewhere(steps, alsoSets, here: here)
        return steps.filter { here.contains($0.channelID) }.map { AutomationText.step($0, vocabulary) } + securing.map(\.text)
            + alsoSets.filter { here.contains($0.serviceID) }.map(\.text) + (elsewhere > 0 ? [SuggestionFacts.devicesElsewhere(elsewhere)] : [])
            + (hasUnread ? [String(localized: "something this app can’t read")] : [])
    }

    /// Whether it may set the two values the recorder needs (`UsageRunWatch`). No only when that's certain:
    /// what isn't a step here could be several.
    var canBeSeen: Bool {
        guard alsoSets.isEmpty, !steps.contains(where: { $0.other != nil }) else { return true }
        let values = steps.reduce(securing.count) { count, step in
            let color = switch step.color {
            case .color?: 2
            case .white?, .adaptive?: 1
            case nil: 0
            }
            return count + color + [step.on != nil, step.level != nil, step.mode != nil, step.swing != nil, step.reversed != nil, step.target != nil, step.mute != nil, step.position != nil].count { $0 }
        }
        return values >= UsageRunWatch.fewest
    }
}
