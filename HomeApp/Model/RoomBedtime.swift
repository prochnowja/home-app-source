import Foundation

// W3 - Fans Off When Empty: when a room's bedtime is (K18, K19), and with it when its night starts
// (K20). Pure, and worked out from the home each time it's asked, never from recorded runs (K23).

/// A room's bedtime, and what says so.
nonisolated struct RoomBedtime: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// The automation that runs the tagged scene, by name.
        case automation(String)
        case byHand
    }

    var time: TimeOfDay
    var source: Source

    static let earliest = 17 * 60

    /// From 5 PM to 5:59 AM: 6 AM is day again.
    static func isPossible(_ minutes: Int) -> Bool { (earliest..<1440).contains(minutes) || (0..<FanDay.start).contains(minutes) }

    /// "the bedtime from its automation".
    var phrase: String {
        switch source {
        case .automation: String(localized: "the bedtime from its automation")
        case .byHand: String(localized: "the bedtime set by hand")
        }
    }

    /// "Bedtime 8:10 PM, from its automation" (K19).
    var text: String {
        switch source {
        case .automation: String(localized: "Bedtime \(SuggestionText.time(time)), from its automation")
        case .byHand: String(localized: "Bedtime \(SuggestionText.time(time)), set by hand")
        }
    }
}

/// When it's night in a room, for its fans.
nonisolated enum RoomNight: Equatable, Sendable {
    /// The tagged scenes haven't been read yet, so nothing is said.
    case unknown
    /// No scene is tagged: 10 PM (K21).
    case usual
    case bedtime(RoomBedtime)
    /// A scene is tagged and has no bedtime. Nil when the scene isn't in the room any more.
    case unset(scene: String?)

    static func of(_ room: RoomSnapshot, in home: HomeAutomations, _ bedtimes: UsageBedtimes?) -> RoomNight {
        guard let bedtimes else { return .unknown }
        let key = UsageID.room(room.name)
        guard bedtimes.scene(in: key) != nil else { return .usual }
        let tagged = room.bedtimeScenes(bedtimes)
        guard let first = tagged.first else { return .unset(scene: nil) }
        // Two scenes with the name can't be told apart, so whichever is run first counts.
        if let found = tagged.compactMap({ automation(running: $0, in: home) }).min(by: { FanDay.since($0.time) < FanDay.since($1.time) }) { return .bedtime(found) }
        return bedtimes.time(in: key).map { .bedtime(.init(time: $0, source: .byHand)) } ?? .unset(scene: first.name)
    }

    /// The earliest clock time from 5 PM on that an automation in use runs the scene at (K18), on
    /// whatever days. One that starts at sunset, or as people leave, has none, and one that runs only
    /// once isn't the room's bedtime.
    static func automation(running scene: RoomScene, in home: HomeAutomations) -> RoomBedtime? {
        home.automations.filter { ($0.isEnabled || $0.pausedUntil != nil) && !$0.limits.contains(HomeAutomations.once) && runs($0, scene, in: home) }
            .flatMap { automation in
                automation.allStarts.compactMap { start -> RoomBedtime? in
                    guard case .time(let time) = start, RoomBedtime.isPossible(time.minutes) else { return nil }
                    return RoomBedtime(time: time, source: .automation(automation.name))
                }
            }
            .min { FanDay.since($0.time) < FanDay.since($1.time) }
    }

    /// Whether it names the scene, or certainly holds the same actions. The Home app copies a
    /// scene's actions into the automation, which then has nothing to say where they came from.
    static func runs(_ automation: HomeAutomations.Automation, _ scene: RoomScene, in home: HomeAutomations) -> Bool {
        if scene.source?.triggerID == automation.id || automation.draft.sceneName == scene.name || automation.draft.lockedScene == scene.name { return true }
        guard let read = home.scenes.first(where: { $0.id == scene.id }) else { return false }
        if read.runBy.contains(automation.id) { return true }
        // From several scenes, what one leaves another can change.
        guard home.scenes.count(where: { $0.runBy.contains(automation.id) }) < 2, automation.draft.turnOffAfterMinutes == nil,
              !read.hasUnread, !automation.hasUnread,
              // How an alarm is armed, or how far a door opens, isn't read, so those are never certain.
              (read.securing + automation.securing).allSatisfy({ $0.kind != .alarm && ($0.isSecured == true || $0.kind == .lock && $0.isSecured == false) }) else { return false }
        var actions = SuggestionReading(automation)
        // A scene's lock is only among what it secures, which is compared below (F3.32, L1).
        actions.steps.removeAll { $0.secured != nil }
        let theirs = SuggestionReading(HomeAutomations.Automation(id: "", name: "", isEnabled: true, draft: .init(name: "", start: .unknown(""), steps: read.steps),
                                                                  alsoSets: read.alsoSets, securing: read.securing))
        return !(theirs.steps.isEmpty && theirs.alsoSets.isEmpty && theirs.securing.isEmpty)
            && actions.steps.count == theirs.steps.count && zip(actions.steps, theirs.steps).allSatisfy { isSame($0, inScene: $1, home.vocabulary) }
            && actions.alsoSets == theirs.alsoSets && actions.securing == theirs.securing
    }

    /// An automation's purifier with only a speed is read as on at that speed, and as Manual where it
    /// has a mode (17b, 17c); a scene's is read as it's stored. So that's filled in here as well.
    private static func isSame(_ step: AutomationDraft.Step, inScene scene: AutomationDraft.Step, _ vocabulary: AutomationVocabulary) -> Bool {
        if step == scene { return true }
        guard vocabulary.target(scene.channelID)?.kind == .purifier, scene.on != false, (scene.level ?? 0) > 0 else { return false }
        var filled = scene
        filled.on = true
        if filled.mode == nil, step.mode == .manual { filled.mode = .manual }
        return step == filled
    }

    /// Minutes after 6 AM that it starts; nil while there's no telling.
    var start: Int? {
        switch self {
        case .unknown, .unset: nil
        case .usual: FanDay.since(SuggestionNight.from)
        case .bedtime(let bedtime): FanDay.since(bedtime.time)
        }
    }

    /// The one from an automation, which goes before one set by hand (K19).
    var automatic: RoomBedtime? { if case .bedtime(let bedtime) = self, case .automation = bedtime.source { bedtime } else { nil } }

    var bedtime: RoomBedtime? { if case .bedtime(let bedtime) = self { bedtime } else { nil } }
}

/// The day counted from 6 AM, where a night ends, so an evening and the hours after midnight are in
/// order.
nonisolated enum FanDay {
    static let start = 6 * 60

    static func since(_ minutes: Int) -> Int { (minutes - start + 1440) % 1440 }
    static func since(_ time: TimeOfDay) -> Int { since(time.minutes) }

    static func time(_ since: Int) -> TimeOfDay {
        let minutes = (since + start) % 1440
        return TimeOfDay(hour: minutes / 60, minute: minutes % 60)
    }

    static func hours(_ range: Range<Int>) -> SuggestionHours { SuggestionHours(from: time(range.lowerBound), to: time(range.upperBound)) }

    /// The minutes of these hours, any hour with nil.
    static func minutes(_ hours: SuggestionHours?) -> Set<Int> { Set((hours?.minutes ?? SuggestionHours.allDay).map(since)) }
}

nonisolated extension HomeAutomations {
    /// Whether no other scene has its name, as runs are kept by name.
    func isAlone(_ scene: RoomScene) -> Bool {
        let name = UsageServiceIdentity.normalized(scene.name)
        return scenes.count { UsageServiceIdentity.normalized($0.name) == name } == 1
    }
}

nonisolated extension HomeAutomations {
    /// The scene a room without a bedtime is asked about. A whole-house one, such as Good Night, isn't
    /// a shared room's bedtime (F3g, N1): only a room called a bedroom is still asked about it.
    func offeredBedtime(in room: RoomSnapshot, morningKey: String?) -> RoomScene? {
        let isBedroom = ["bedroom", "nursery"].contains { UsageServiceIdentity.normalized(room.name).contains($0) }
        return UsageBedtimes.offered(room.scenes.filter { UsageID.scene($0.name) != morningKey && (isBedroom || !isWholeHouse($0, from: room)) })
    }

    /// Whether the scene certainly sets something in another room too.
    func isWholeHouse(_ scene: RoomScene, from room: RoomSnapshot) -> Bool {
        guard let read = scenes.first(where: { $0.id == scene.id }) else { return false }
        return SuggestionFacts.elsewhere(read.steps, read.alsoSets, here: services(in: room)) > 0
            || read.securing.contains { lock in !room.fixtures.contains { $0.name == lock.name } }
    }

    /// Everything of the room's own that a scene can set.
    func services(in room: RoomSnapshot) -> Set<String> {
        roomServiceIDs.union(room.fixtures.map(\.id)).union(AutomationVocabulary(room: room).targets.map(\.id))
            .union(room.lights.flatMap { $0.channels.map(\.id) })
    }
}

/// What the top of a room's Automations list says while its bedtime isn't known (F3c, N5): what's
/// missing, and the scene whose page has it.
nonisolated struct BedtimeNotice: Equatable, Sendable {
    var scene: RoomScene
    /// It's the room's bedtime scene already, and only its time is missing.
    var isTagged: Bool

    /// Nil in a room without an occupancy sensor or a likely bedtime scene, once it was dismissed, and
    /// until the home and the choices are known.
    static func of(_ room: RoomSnapshot, in home: HomeAutomations?, _ bedtimes: UsageBedtimes?, isDismissed: Bool, role: AppRole) -> BedtimeNotice? {
        guard role == .setup, !isDismissed, let home, let bedtimes, !StandardRoom.occupancy(room).isEmpty else { return nil }
        switch RoomNight.of(room, in: home, bedtimes) {
        case .unknown, .bedtime: return nil
        case .usual, .unset:
            if let tagged = room.bedtimeScene(bedtimes) { return .init(scene: tagged, isTagged: true) }
            let morning = bedtimes.morning(in: UsageID.room(room.name))
            return home.offeredBedtime(in: room, morningKey: morning).map { .init(scene: $0, isTagged: false) }
        }
    }

    var text: String {
        isTagged ? String(localized: "\(scene.name) has no bedtime yet: nothing runs it at a set time.")
            : String(localized: "This room has no bedtime yet. Is \(scene.name) its bedtime scene?")
    }
}

nonisolated extension RoomSnapshot {
    /// The room's tagged bedtime scene; nil without one, or when it was renamed or deleted.
    func bedtimeScene(_ bedtimes: UsageBedtimes) -> RoomScene? { bedtimeScenes(bedtimes).first }

    /// The scene chosen as the room's Good Morning one (F3c, N1); nil without a choice.
    func morningScene(_ bedtimes: UsageBedtimes) -> RoomScene? {
        guard let key = bedtimes.morning(in: UsageID.room(name)) else { return nil }
        return (scenes + automationScenes).first { UsageID.scene($0.name) == key }
    }

    /// Whether a scene's page has the Good Morning switch: one of the room's own scenes, which the
    /// timeline can show. Not an automation's own actions, nor one pinned from another room. One that's
    /// chosen already keeps it, to turn it off.
    func offersMorning(_ scene: RoomScene, _ bedtimes: UsageBedtimes) -> Bool {
        scenes.contains { $0.id == scene.id } || bedtimes.morning(in: UsageID.room(name)) == UsageID.scene(scene.name)
    }

    /// Every scene of the room with that name.
    func bedtimeScenes(_ bedtimes: UsageBedtimes) -> [RoomScene] {
        guard let key = bedtimes.scene(in: UsageID.room(name)) else { return [] }
        return (scenes + automationScenes).filter { UsageID.scene($0.name) == key }
    }
}
