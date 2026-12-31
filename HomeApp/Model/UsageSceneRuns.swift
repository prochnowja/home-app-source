import Foundation

// When scenes run (F23a). HomeKit keeps a last run time for each scene and says nothing when it
// changes, so the Mac's `UsageRecorder` looks at them. Apple doesn't document whether that time
// changes for a run by Siri, an automation or another device, so a change that looks like a scene is
// kept apart, as a likely run. Pure, so it's tested without HomeKit.

/// One time a scene ran, in whole seconds since 1970.
nonisolated struct UsageSceneRun: Hashable, Sendable {
    var at: Int
    /// Worked out from the room matching the scene, not from HomeKit's time.
    var isLikely = false

    /// A likely run this close to one HomeKit has a time for is that one.
    static let same = 300
    /// How old a run may be when it's first seen and still be saved.
    static let oldest: TimeInterval = 90 * 24 * 3600

    var date: Date { Date(timeIntervalSince1970: TimeInterval(at)) }
}

nonisolated extension UsageEvent {
    /// What a `scene` line says when it's about the scene itself, not a device: HomeKit's own time
    /// for a run, or a likely one. `after` is when it ran, and there's no `service`, so an app from
    /// before F23a passes over the line.
    static let ran = "ran", likelyRan = "likely"

    static func sceneRun(_ scene: String, ran: Date, isLikely: Bool = false, at now: Date) -> UsageEvent {
        var event = UsageEvent(kind: .scene, at: now, what: isLikely ? likelyRan : Self.ran)
        event.after = ran
        event.scene = scene
        return event
    }
}

/// The last run time seen of each scene, by its key, so each new one is logged once. Kept across
/// launches on the Mac.
nonisolated struct UsageSceneRuns: Codable, Equatable, Sendable {
    private(set) var seen: [String: Date] = [:]

    /// Lines for the times that are new. A time is never made up: a scene that ran several times
    /// between two looks, or while the recorder was off, has only its last.
    mutating func look(_ scenes: [(scene: String, ran: Date)], at now: Date) -> [UsageEvent] {
        var events: [UsageEvent] = []
        // In order, so two scenes with one name don't take turns being new.
        for (scene, ran) in scenes.sorted(by: { ($0.ran, $0.scene) < ($1.ran, $1.scene) }) {
            // A clock that's ahead: it's looked at again once its time has come.
            guard ran <= now, seen[scene].map({ ran > $0 }) ?? true else { continue }
            seen[scene] = ran
            events.append(.sceneRun(scene, ran: ran, at: now))
        }
        return events
    }
}

/// Notices when a scene's values all come to match at once (B2, for every scene since F3e). Someone
/// switching things off one by one, or a value only a re-read found, is never taken for the scene.
nonisolated struct UsageRunWatch: Sendable {
    struct Field: Hashable, Sendable {
        var service: String
        var what: String
    }

    /// A scene that may have run.
    struct Candidate: Equatable, Sendable {
        var scene: String
        /// When the first of its values came to match.
        var at: Date
        /// The scenes that set all it does, or more. If one of them matches too, this one can't be
        /// told from it (F3e, L6).
        var within: [String] = []
    }

    /// Nothing the scene sets has changed for this long.
    static let quiet: TimeInterval = 10
    /// The values came to match within this long of each other.
    static let together: TimeInterval = 10
    /// How long a settled scene waits for a larger one that's still changing: a light that keeps
    /// changing color would hold it for good.
    static let longestWait: TimeInterval = 20
    /// Another scene that ran this close explains the change.
    static let explained: TimeInterval = 30
    /// One value on its own says nothing about a scene.
    static let fewest = 2

    /// What starts an automation, as far as it says who ran its scene (F3e, L10).
    enum Start: Equatable, Sendable {
        case button, time, sun
        /// Someone arriving or leaving, or a location.
        case people
        /// A sensor, a reading or another device changing.
        case device
        /// HomeKit doesn't say.
        case unknown
    }

    /// Whether a scene is watched (F3e, L1): not one this app keeps an automation's actions in, which
    /// the automation runs. By its name, since the Mac doesn't know which ones an iPad made.
    static func isWatched(_ name: String) -> Bool { SceneSelection.automationLabel(name) == name }

    /// Whether a run of a watched scene is saved, by what runs it (L10): `automations` has the starts
    /// of each one that does, turned off or not. A room emptying isn't someone running a scene, and a
    /// start HomeKit doesn't give may be that. One that's a room's bedtime or Good Morning scene, or
    /// named like a morning one, is saved whatever runs it.
    static func isSaved(_ name: String, automations: [[Start]], isTagged: Bool) -> Bool {
        if isTagged || StandardRoom.saysMorning(name) { return true }
        return automations.allSatisfy { starts in !starts.isEmpty && !starts.contains { $0 == .device || $0 == .unknown } }
    }

    /// Each watched scene's key and what it sets. One that sets fewer than two values is left out.
    var scenes: [String: [Field: Double]] = [:] {
        didSet {
            scenes = scenes.filter { $0.value.count >= Self.fewest }
            arrivals = arrivals.filter { scenes[$0.key] == oldValue[$0.key] }
            lastChange = lastChange.filter { arrivals[$0.key] != nil }
            larger = scenes.keys.reduce(into: [:]) { larger, scene in
                larger[scene] = scenes.keys.filter { $0 != scene && isPart(scene, of: $0) }.sorted()
            }
        }
    }
    /// For each scene, those that set all it does, or more.
    private var larger: [String: [String]] = [:]
    private var arrivals: [String: [Field: Date]] = [:]
    private var lastChange: [String: Date] = [:]

    mutating func note(_ event: UsageEvent) {
        if event.kind == .gap, event.accessory == nil { forget() }
        guard event.kind == .change, let service = event.service, let what = event.what, let new = event.new else { return }
        let field = Field(service: service, what: what)
        for (scene, values) in scenes {
            guard let target = values[field] else { continue }
            func matches(_ value: Double?) -> Bool { SceneMatch.matches(target: target, current: value, value: Self.kind(what)) }
            if !matches(new) {
                arrivals[scene]?[field] = nil
            } else if event.how != .reread, event.old != nil, !matches(event.old) {
                arrivals[scene, default: [:]][field] = event.at
            }
            if arrivals[scene]?.isEmpty == true { arrivals[scene] = nil }
            lastChange[scene] = arrivals[scene] == nil ? nil : event.at
        }
    }

    /// When the next scene may have settled; nil with nothing to wait for.
    var next: Date? { lastChange.keys.compactMap(settles).min() }

    /// Once nothing it sets has changed for a while, and nothing a larger scene sets that may be the
    /// one that's running.
    private func settles(_ scene: String) -> Date? {
        guard let own = lastChange[scene] else { return nil }
        let last = (larger[scene] ?? []).compactMap { lastChange[$0] }.max().map { max(own, $0) } ?? own
        return min(last, own.addingTimeInterval(Self.longestWait)).addingTimeInterval(Self.quiet)
    }

    /// The scenes that have settled and whose values came together. Each is looked at once; whether
    /// all of the scene matches is asked after this.
    mutating func settled(at now: Date) -> [Candidate] {
        let due = lastChange.keys.filter { settles($0).map { $0 <= now } ?? false }.sorted()
        return due.compactMap { scene in
            lastChange[scene] = nil
            return arrivals.removeValue(forKey: scene).flatMap(Self.cameTogether).map { Candidate(scene: scene, at: $0, within: larger[scene] ?? []) }
        }
    }

    /// The ones that ran: everything they set matches, and no larger scene does. Of two that set the
    /// same, neither, and one that can't be told may be the one that ran. Each scene is asked about once.
    @MainActor static func ran(_ candidates: [Candidate], matches: (_ scene: String) async -> Bool?) async -> [Candidate] {
        var answers: [String: Bool?] = [:], ran: [Candidate] = []
        func answer(_ scene: String) async -> Bool? {
            if let known = answers[scene] { return known }
            let answer = await matches(scene)
            answers[scene] = .some(answer)
            return answer
        }
        candidates: for candidate in candidates {
            guard await answer(candidate.scene) == true else { continue }
            for other in candidate.within where await answer(other) != false { continue candidates }
            ran.append(candidate)
        }
        return ran
    }

    /// Asks once more, a moment later, when it can't be told: a device can miss one read (F3e, L9).
    @MainActor static func askingTwice(pause: Duration = .seconds(3), _ ask: () async -> Bool?) async -> Bool? {
        if let answer = await ask() { return answer }
        do { try await Task.sleep(for: pause) } catch { return nil }
        return await ask()
    }

    /// When the first came to match, if there are enough and they came together.
    private static func cameTogether(_ arrivals: [Field: Date]) -> Date? {
        guard arrivals.count >= fewest, let first = arrivals.values.min(), let last = arrivals.values.max(),
              last.timeIntervalSince(first) <= together else { return nil }
        return first
    }

    /// Whether the other scene sets everything this one does, to values that count as the same.
    private func isPart(_ scene: String, of other: String) -> Bool {
        guard let values = scenes[scene], let others = scenes[other] else { return false }
        return values.allSatisfy { field, target in SceneMatch.isSame(target, others[field], value: Self.kind(field.what)) }
    }

    /// Whether a scene HomeKit has a time for ran about then: it did this, so nothing's guessed.
    static func isExplained(_ at: Date, by runs: [Date]) -> Bool { runs.contains { abs($0.timeIntervalSince(at)) <= explained } }

    mutating func forget() {
        arrivals = [:]
        lastChange = [:]
    }

    private static func kind(_ what: String) -> SceneMatch.Value {
        switch what {
        case "brightness": .brightness
        case "hue": .hue
        case "saturation": .saturation
        case "colorTemperature": .colorTemperature
        default: .other
        }
    }
}

/// Which scene is each room's bedtime scene (B4), by hashed names: HomeKit gives each of a person's
/// devices its own IDs. The Mac, iPad and iPhone can each change it, so every room keeps when it was
/// changed and the latest one stands.
nonisolated struct UsageBedtimes: Codable, Equatable, Sendable {
    static let version = 1

    /// What a scene is for in a room. One can't be both (F3c, N1).
    enum Role: String, CaseIterable, Sendable { case bedtime, morning }

    struct Choice: Codable, Equatable, Sendable {
        /// The room's Good Morning scene (F3c, N1), with its own time of change; `scene` is nil once
        /// it's turned off.
        struct Morning: Codable, Equatable, Sendable {
            var scene: String?
            var at: Int
            /// As the bedtime scene's own.
            var names: [String]?
        }

        /// The bedtime set by hand (W3, K19), with its own time of change, so moving the tag and
        /// setting the time on two devices both stand.
        struct SetTime: Codable, Equatable, Sendable {
            /// Minutes since midnight; nil once it's taken away.
            var minutes: Int?
            var at: Int
        }

        /// Nil once it's turned off.
        var scene: String?
        var at: Int
        /// Optional, and the version stays 1: a version from before W3 reads the record without it.
        /// One of those that writes the record drops it, and `merged` puts it back from any device
        /// that still has it.
        var time: SetTime?
        /// Optional like the time, and for the same reason: a version from before F3c drops it when it
        /// writes the record, and `merged` puts it back.
        var morning: Morning?
        /// The names the scene had since it was chosen, by their keys, the present one last (F3c, N4):
        /// more than one says the choice followed a rename. Empty when the name alone doesn't say which
        /// scene it was, since another had it before. Optional for the same reason: nil from a version
        /// before F3c, or once one of those dropped it, until `merged` puts it back.
        var names: [String]?

        private var isMoved: Bool { (names?.count ?? 0) > 1 }
        private var isMorningMoved: Bool { (morning?.names?.count ?? 0) > 1 }

        /// Which of the two a scene is that's both: one that followed a rename has today's name, and else
        /// the later choice stands. Two scenes that swapped names are both for a while, when only one of
        /// the choices could follow, so the other is left out here and still kept.
        fileprivate var isMorningFirst: Bool {
            guard let morning else { return false }
            return isMoved == isMorningMoved ? morning.at > at : isMorningMoved
        }

        /// A scene that two devices made both is what was chosen last.
        fileprivate mutating func settle() {
            guard let scene, let morning, morning.scene == scene, !isMoved, !isMorningMoved else { return }
            if morning.at > at { self.scene = nil } else { self.morning?.scene = nil }
        }
    }

    var version = Self.version
    private(set) var rooms: [String: Choice] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Written by another version")
        }
        rooms = try fields.decode([String: Choice].self, forKey: .rooms)
    }

    func scene(in room: String) -> String? {
        guard let choice = rooms[room], let scene = choice.scene else { return nil }
        return choice.morning?.scene == scene && choice.isMorningFirst ? nil : scene
    }
    /// The one chosen as the room's Good Morning scene; nil where its name decides (F3c, N1).
    func morning(in room: String) -> String? {
        guard let choice = rooms[room], let scene = choice.morning?.scene else { return nil }
        return choice.scene == scene && !choice.isMorningFirst ? nil : scene
    }

    /// Every choice there is, for what follows a renamed scene (F3c, N4).
    var tags: [SceneLedger.Tag] {
        rooms.flatMap { room, choice in
            [choice.scene.map { SceneLedger.Tag(room: room, role: .bedtime, key: $0, at: choice.at, names: choice.names) },
             choice.morning.flatMap { morning in morning.scene.map { SceneLedger.Tag(room: room, role: .morning, key: $0, at: morning.at, names: morning.names) } }].compactMap(\.self)
        }
    }

    /// A room has one: choosing another moves it. `names`: see `Choice.names`.
    mutating func set(_ scene: String?, in room: String, at now: Date, names: [String]? = nil) {
        // Always later than the choice it replaces, whatever the clocks say.
        rooms[room] = Choice(scene: scene, at: max(Int(now.timeIntervalSince1970), rooms[room].map { $0.at + 1 } ?? .min), time: rooms[room]?.time,
                             morning: rooms[room]?.morning, names: scene == nil ? nil : names)
        // It was the other one until now.
        if scene != nil, rooms[room]?.morning?.scene == scene { setMorning(nil, in: room, at: now) }
    }

    /// The same for its Good Morning scene (F3c, N1).
    mutating func setMorning(_ scene: String?, in room: String, at now: Date, names: [String]? = nil) {
        // A room without a bedtime scene never chose one, which any choice comes after.
        var choice = rooms[room] ?? Choice(scene: nil, at: 0)
        choice.morning = .init(scene: scene, at: max(Int(now.timeIntervalSince1970), choice.morning.map { $0.at + 1 } ?? .min), names: scene == nil ? nil : names)
        rooms[room] = choice
        if scene != nil, choice.scene == scene { set(nil, in: room, at: now) }
    }

    /// Choices whose scene has another name now, or nil for one that's gone (F3c, N4). All at once, so
    /// two that swapped names don't take each other's place on the way. The set time stays.
    /// Only just later than the choice itself: every device that follows it writes the same, and what
    /// someone chose since then, on any device, still comes after.
    mutating func move(_ moves: [SceneLedger.Tag: String?]) {
        for (tag, key) in moves {
            guard var choice = rooms[tag.room] else { continue }
            let names = key.map { tag.trail + [$0] }
            switch tag.role {
            case .bedtime where choice.scene == tag.key && choice.at == tag.at:
                (choice.scene, choice.at, choice.names) = (key, tag.at + 1, names)
            case .morning where choice.morning?.scene == tag.key && choice.morning?.at == tag.at:
                choice.morning = .init(scene: key, at: tag.at + 1, names: names)
            default: continue
            }
            rooms[tag.room] = choice
        }
    }

    /// The bedtime set by hand (W3, K19): from 5 PM to 5:59 AM, anything else is none.
    func time(in room: String) -> TimeOfDay? {
        guard let minutes = rooms[room]?.time?.minutes, RoomBedtime.isPossible(minutes) else { return nil }
        return TimeOfDay(hour: minutes / 60, minute: minutes % 60)
    }

    /// Sets it, or with nil takes it away. A room without a tagged scene has none to set.
    mutating func setTime(_ time: TimeOfDay?, in room: String, at now: Date) {
        guard var choice = rooms[room] else { return }
        choice.time = .init(minutes: time?.minutes, at: max(Int(now.timeIntervalSince1970), choice.time.map { $0.at + 1 } ?? .min))
        rooms[room] = choice
    }

    /// The later choice of each room, and the later time set by hand, each by itself; the same
    /// whichever side asks. A copy without a time, as an older version writes it, takes the other's.
    func merged(with other: Self) -> Self {
        var result = self
        /// Of two that are the same choice, the names either has.
        func names(_ a: [String]?, _ b: [String]?) -> [String]? {
            [a, b].compactMap(\.self).max { ($0.count, $0.joined(separator: " ")) < ($1.count, $1.joined(separator: " ")) }
        }
        result.rooms.merge(other.rooms) { a, b in
            var later = (a.at, a.scene ?? "") >= (b.at, b.scene ?? "") ? a : b
            later.time = [a.time, b.time].compactMap(\.self).max { ($0.at, $0.minutes ?? -1) < ($1.at, $1.minutes ?? -1) }
            later.morning = [a.morning, b.morning].compactMap(\.self).max { ($0.at, $0.scene ?? "") < ($1.at, $1.scene ?? "") }
            if a.at == b.at, a.scene == b.scene { later.names = names(a.names, b.names) }
            if let one = a.morning, let two = b.morning, one.at == two.at, one.scene == two.scene { later.morning?.names = names(one.names, two.names) }
            later.settle()
            return later
        }
        return result
    }

    /// The scene to offer first in a room without one (B5): by its name, else HomeKit's own Good
    /// Night. It's only offered, never tagged.
    static func offered(_ scenes: [RoomScene]) -> RoomScene? {
        func named(_ words: String...) -> RoomScene? {
            scenes.first { scene in words.contains { UsageServiceIdentity.normalized(scene.name).contains($0) } }
        }
        return named("bedtime") ?? named("good night", "goodnight") ?? scenes.first { $0.kind == .sleep }
            ?? scenes.first { $0.name.lowercased().split { !$0.isLetter }.contains("sleep") }
    }

    /// The scene to offer first as the Good Morning one (F3c, N1): the one its name makes it now.
    static func offeredMorning(_ scenes: [RoomScene], bedtime: String?) -> RoomScene? {
        scenes.first { StandardRoom.saysMorning($0.name) && $0.kind != .sleep && UsageID.scene($0.name) != bedtime }
    }
}

/// A scene's runs as its page shows them (B6).
nonisolated struct SceneRunList: Equatable, Sendable {
    struct Day: Equatable, Identifiable, Sendable {
        var id: Date
        /// "Today", "Last night", "Tuesday".
        var name: String
        /// "8:12 PM", with "likely" where it is, or how many when there are more than two.
        var times: String
    }

    static let days = 7

    private(set) var last: UsageSceneRun?
    private(set) var rows: [Day] = []
    private(set) var hasLikely = false
    private let now: Date
    private let calendar: Calendar

    /// `lastRun` is this device's own time for it, which can be newer than what the Mac has sent. `days`: how
    /// far back its rows go.
    init(_ recorded: [UsageSceneRun], lastRun: Date?, now: Date = .now, calendar: Calendar = .current, days: Int = Self.days) {
        self.now = now
        self.calendar = calendar
        var runs = recorded.filter { $0.date <= now }
        if let lastRun, lastRun <= now {
            let own = UsageSceneRun(at: Int(lastRun.timeIntervalSince1970.rounded(.down)))
            // The app notes a run it makes itself a moment before HomeKit does.
            if !runs.contains(where: { !$0.isLikely && abs($0.at - own.at) <= 60 }) {
                runs.removeAll { $0.isLikely && abs($0.at - own.at) <= UsageSceneRun.same }
                runs.append(own)
            }
        }
        runs.sort { $0.at > $1.at }
        last = runs.first
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: 1 - days, to: today) else { return }
        let shown = runs.filter { $0.date >= first }
        hasLikely = shown.contains(where: \.isLikely) || last?.isLikely == true
        rows = Dictionary(grouping: shown) { calendar.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }.map { day, runs in
            let isNight = runs.allSatisfy { self.isLastNight($0.date) }
            return Day(id: day, name: isNight ? String(localized: "Last night") : name(day), times: times(runs))
        }
    }

    /// "Last night, 8:12 PM"; nil when it's never known to have run.
    var lastText: String? {
        guard let last else { return nil }
        let day = isLastNight(last.date) ? String(localized: "Last night") : name(calendar.startOfDay(for: last.date))
        let text = "\(day), \(time(last.date))"
        return last.isLikely ? String(localized: "\(text), likely") : text
    }

    /// From 6 PM yesterday until midnight.
    private func isLastNight(_ date: Date) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) else { return false }
        return calendar.component(.hour, from: date) >= 18
    }

    private func name(_ day: Date) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return String(localized: "Today") }
        let back = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if back == 1 { return String(localized: "Yesterday") }
        return back < Self.days ? day.formatted(style.weekday(.wide)) : day.formatted(style.month(.abbreviated).day())
    }

    private func times(_ runs: [UsageSceneRun]) -> String {
        guard runs.count <= 2 else {
            let likely = runs.count(where: \.isLikely)
            return likely == 0 ? String(localized: "\(runs.count) times") : String(localized: "\(runs.count) times, \(likely) likely")
        }
        return runs.reversed().map { $0.isLikely ? String(localized: "\(time($0.date)) likely") : time($0.date) }.formatted(.list(type: .and, width: .narrow))
    }

    private func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }

    private var style: Date.FormatStyle { Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone) }
}
