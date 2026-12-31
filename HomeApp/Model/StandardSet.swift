import Foundation

// W2a - Standard Set: what a room with an occupancy sensor can have, a row at a time, worked out
// by code from the automations it has now. Pure: `StandardSetStore` keeps the choices, and
// `StandardSetMaker` is the only place a row reaches the home. The rows, new devices and what they
// cover are in `StandardRows`.

/// One automation of the standard set: its name in HomeKit, and here (G14, G19, G22).
nonisolated enum StandardKind: String, Codable, CaseIterable, Sendable {
    case lightsOff, lightsOn, airOccupied, airEmpty
    /// The room's fans, off when it empties (W3).
    case fansOff
    /// A bedroom's, along its day (F3a, T12): the scene at wake-up, the lights once it's dark, the
    /// air while someone's there, and everything off when it's empty.
    case goodMorning, darkLights, occupied, vacant
    /// The same scene as Vacant, once as its hours start, if the room is vacant by then (F3.36): see `VacantAtStart`.
    case vacantAtStart
    /// The lights at sunset, for whoever is there already (F3g, S8; F3m).
    case dusk
    /// A shared room's lamps and accents, apart from its main lights (F3g, N2).
    case secondaryLights
    /// The room's shades, closed at sunset or at a set time (F3.19).
    case closeShade
    /// The lights that are still on long after the last motion, off at a set time (F30, M9).
    case lightsLeftOn
    /// The room's locks locked and its garage doors closed, at the bedtime and as the last person leaves
    /// (F3.32, F3.33): see `LockUp`.
    case lockNight, garageNight, lockLeaving, garageLeaving
    /// Outdoor lights off at the bedtime the locks go by (F3.38, E8).
    case lightsBedtime

    var lockUp: LockUp? { LockUp.allCases.first { $0.kind == self } }

    /// Whether it starts when someone comes in, or when the room empties. Good Morning, the
    /// one at dusk and the one for the shades start at a time.
    var isOccupied: Bool { [.lightsOn, .airOccupied, .darkLights, .occupied, .secondaryLights].contains(self) }

    /// One of a bedroom's (F3a), which show short only in its timeline.
    var isBedrooms: Bool { [.goodMorning, .darkLights, .occupied, .vacant, .vacantAtStart, .dusk, .secondaryLights, .closeShade, .lightsLeftOn, .lightsBedtime].contains(self) }

    /// The room's sensor starts it.
    private var isByPresence: Bool { ![.goodMorning, .vacantAtStart, .dusk, .closeShade, .lightsLeftOn, .lightsBedtime].contains(self) && lockUp == nil }

    /// `isSeveral`: a room with more than one shade has one for them all (F3.19, D2).
    private func ending(isSeveral: Bool = false) -> String {
        switch self {
        case .lightsOff: "Turn Off Lights When Empty"
        case .lightsOn: "Turn On Lights When Occupied"
        case .airOccupied: "Fan and Air When Occupied"
        case .airEmpty: "Fan and Air When Empty"
        case .fansOff: "Turn Off Fans When Empty"
        case .goodMorning: "At Wake-Up"
        case .darkLights: "When Occupied and Dark"
        case .occupied: "When Occupied"
        case .vacant: "When Vacant"
        case .vacantAtStart: "Vacant at Day Start"
        case .dusk: "At Dusk"
        // "When Occupied" is the one for the air.
        case .secondaryLights: "Accent Lights When Occupied"
        case .closeShade: isSeveral ? "Close Shades" : "Close Shade"
        case .lightsLeftOn: "Turn Off Lights Left On"
        case .lockNight: "Lock Up at Night"
        case .garageNight: "Close Garage at Night"
        case .lockLeaving: "Lock Up When Everyone Leaves"
        case .garageLeaving: "Close Garage When Everyone Leaves"
        case .lightsBedtime: "Turn Off Lights at Bedtime"
        }
    }

    /// What it was called before, which one made then still is in Apple Home (F42, A1).
    private var formerEnding: String? { self == .secondaryLights ? "Secondary Lights When Occupied" : nil }
    /// In a room with only a motion sensor, which never says that it's occupied (F3.35).
    private var motionEnding: String? { self == .darkLights ? "When Motion and Dark" : nil }
    private var endings: [String] { [ending(), ending(isSeveral: true), formerEnding, motionEnding].compactMap(\.self) }

    /// Every name this app gives its scene in this room, or gave it.
    func sceneNames(in room: String) -> [String] {
        [sceneName(in: room), sceneName(in: room, isSeveral: true), self == .secondaryLights ? "\(room) Secondary Lights" : nil, sceneNameByMotion(in: room)].compactMap(\.self)
    }

    /// The names of the one motion starts, and of its scene (F3.35).
    func nameByMotion(in room: String) -> String? { motionEnding.map { "\(room) - \($0)" } }
    func sceneNameByMotion(in room: String) -> String? { self == .darkLights ? "\(room) Motion Lights" : nil }

    /// What the scene with a bedroom one's actions is called, beside the others in the Home app (T12).
    func sceneName(in room: String, isSeveral: Bool = false) -> String? {
        switch self {
        case .goodMorning: "\(room) Good Morning"
        case .darkLights: "\(room) Occupied Lights"
        case .occupied: "\(room) Occupied Air"
        case .vacant: "\(room) Vacant"
        case .dusk: "\(room) Dusk Lights"
        case .secondaryLights: "\(room) Accent Lights"
        // HomeKit would call "Den Close Shade" the automation's own name.
        case .closeShade: isSeveral ? "\(room) Shades Closed" : "\(room) Shade Closed"
        case .lightsLeftOn: "\(room) Late Lights Off"
        // Not close to the automation's own name either.
        case .lockNight: "\(room) Locked for the Night"
        case .garageNight: "\(room) Door Closed for the Night"
        case .lockLeaving: "\(room) Locked While Away"
        case .garageLeaving: "\(room) Door Closed While Away"
        case .lightsBedtime: "\(room) Lights Off for the Night"
        // It runs Vacant's (F3.36, V2).
        case .lightsOff, .lightsOn, .airOccupied, .airEmpty, .fansOff, .vacantAtStart: nil
        }
    }

    var shortName: String {
        switch self {
        case .lightsOff: String(localized: "Turn Off Lights")
        case .lightsOn: String(localized: "Turn On Lights")
        case .airOccupied, .airEmpty: String(localized: "Fan and Air")
        case .fansOff: String(localized: "Turn Off Fans")
        case .goodMorning: String(localized: "Good Morning")
        case .darkLights: String(localized: "Lights")
        case .occupied: String(localized: "Air")
        case .vacant: String(localized: "Everything")
        case .vacantAtStart: String(localized: "Vacant at Day Start")
        case .dusk: String(localized: "Lights at Dusk")
        case .secondaryLights: String(localized: "Accent Lights")
        case .closeShade: String(localized: "Close Shade")
        case .lightsLeftOn: String(localized: "Turn Off Lights Left On")
        case .lockNight, .garageNight, .lockLeaving, .garageLeaving: lockUp?.title ?? ""
        case .lightsBedtime: String(localized: "Lights at Bedtime")
        }
    }

    /// The rooms' one automation for a job: it comes first in its group and shows its hours.
    var isMain: Bool { self == .lightsOff || self == .lightsOn || self == .fansOff }

    /// The one for the lights, as they come on or go off.
    static func lights(on: Bool) -> StandardKind { on ? .lightsOn : .lightsOff }

    /// "Den - Turn Off Lights When Empty". Not translated, so every device knows it by its name.
    func name(in room: String, isSeveral: Bool = false) -> String { "\(room) - \(ending(isSeveral: isSeveral))" }

    /// Whether it's called what this app calls it there.
    private func isNamed(_ name: String, in room: String) -> Bool { endings.contains { "\(room) - \($0)" == name } }

    /// Which one this is: by its ID as kept here, or its exact name for this room.
    static func of(_ id: String, _ draft: AutomationDraft?, in room: String, known: [String: StandardKind]) -> StandardKind? {
        guard let draft else { return nil }
        // At any time of day, and before the ones a time is for otherwise (F3.32).
        if let lock = LockUp.allCases.first(where: { (known[id] == $0.kind || $0.kind.isNamed(draft.name, in: room)) && $0.isDone(by: draft) }) { return lock.kind }
        let isShades = known[id] == .closeShade || closeShade.isNamed(draft.name, in: room), isDusk = known[id] == .dusk || dusk.isNamed(draft.name, in: room)
        if case .time(let time) = draft.start {
            // At any time it's given, and never the room's wake-up (F3.36, V10, V11).
            if known[id] == .vacantAtStart || vacantAtStart.isNamed(draft.name, in: room) { return .vacantAtStart }
            // At whatever time was picked (F3.38).
            if known[id] == .lightsBedtime || lightsBedtime.isNamed(draft.name, in: room) { return .lightsBedtime }
            // The last motion can be close to midnight (F30, M8).
            if known[id] == .lightsLeftOn || lightsLeftOn.isNamed(draft.name, in: room) { return .lightsLeftOn }
            // Moved from sunset to a set time, it's still that one (F3m, M9).
            guard time.minutes < BedroomDay.noon else { return isShades ? .closeShade : isDusk ? .dusk : nil }
            return known[id] == .goodMorning || draft.name == goodMorning.name(in: room) ? .goodMorning : nil
        }
        if case .sun(.sunset, _) = draft.start { return isShades ? .closeShade : isDusk ? .dusk : nil }
        guard case .presence(_, let detected, _) = draft.start else { return nil }
        if let kind = known[id], kind.isByPresence, kind.isOccupied == detected { return kind }
        return allCases.first { $0.isByPresence && $0.isOccupied == detected && $0.isNamed(draft.name, in: room) }
    }

    /// What the room's lists call it. One that was given a name of someone's own keeps that. A
    /// bedroom's own names are short only in its timeline, under the titles they go with (F3a, T13).
    /// `isSplit`: the room's accent lights have one of their own (F3g, N2).
    static func shownName(_ automation: RoomAutomation, in room: String, known: [String: StandardKind], isTimeline: Bool = false, isSplit: Bool = false) -> String {
        guard let kind = of(automation.id, automation.draft, in: room, known: known), isTimeline || !kind.isBedrooms,
              let ending = kind.endings.first(where: { automation.name.hasSuffix(" - \($0)") }) else { return AccentNames.shown(automation.name) }
        if ending != kind.ending(), ending == kind.ending(isSeveral: true) { return String(localized: "Close Shades") }
        if isSplit, kind == .darkLights { return (automation.draft?.steps.count ?? 0) > 1 ? String(localized: "Main Lights") : String(localized: "Main Light") }
        return kind.shortName
    }
}

nonisolated extension StandardKind {
    /// The hours a lights or fans one runs and what else has to hold, for its line in a device's popover (G14; W3, K13; F3h, Y5): "6 AM to 10 PM, below 20 lux, only if the Door is open". With a
    /// break it's each stretch it runs (F3.18). A condition this app can't read has its own line. Nil for the rest.
    static func shownHours(_ automation: RoomAutomation, in room: String, known: [String: StandardKind], _ vocabulary: AutomationVocabulary) -> String? {
        guard let draft = automation.draft, let kind = of(automation.id, draft, in: room, known: known) else { return nil }
        // While it closes them and nothing else, its title has said it (F3.19).
        if kind == .closeShade, draft.conditions.isEmpty, draft.steps.allSatisfy({ $0.position == 0 }) {
            if case .time(let time) = draft.start { return String(localized: "At \(SuggestionText.time(time))") }
            if case .sun(.sunset, 0) = draft.start { return String(localized: "At sunset") }
        }
        // As with those, for one at its time every day (F3.32).
        if kind.lockUp != nil, draft.conditions.isEmpty, case .time(let time) = draft.start { return String(localized: "At \(SuggestionText.time(time))") }
        guard kind.isMain else { return nil }
        return hoursText(draft, SuggestionText.stretches(draft.conditions) ?? String(localized: "Any hour"), vocabulary)
    }

    private static func hoursText(_ draft: AutomationDraft, _ hours: String, _ vocabulary: AutomationVocabulary) -> String {
        var parts = [hours], only: [String] = []
        for condition in OnlyIf(draft.conditions).others.map({ draft.conditions[$0] }) {
            switch condition {
            case .between, .setInHome: break
            case .outside(let from, let to): parts.append(SuggestionText.notDuring(from, to))
            case .dark(true): parts.append(String(localized: "after sunset"))
            case .reading(let id, false, let lux, let orEqual) where vocabulary.sensor(id)?.kind == .lightLevel:
                let lux = lux.formatted(.number.precision(.fractionLength(0)))
                parts.append(orEqual ? String(localized: "at or below \(lux) lux") : String(localized: "below \(lux) lux"))
            case .someoneHere(let id) where vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id]:
                only.append(String(localized: "the room is occupied"))
            case .vacant(let id) where vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id]:
                only.append(String(localized: "the room is vacant"))
            case .noMotion(let id) where vocabulary.presence.filter({ $0.kind == .motion }).map(\.id) == [id]:
                only.append(String(localized: "there’s no motion"))
            case .contact, .television, .someoneHere, .vacant, .noMotion, .reading:
                // Without the device it's "a sensor" or "the TV" already.
                let text = AutomationText.condition(condition, vocabulary)
                only.append(["a ", "the "].contains(where: text.hasPrefix) ? text : StandardRoom.the([text]).inSentence)
            case .dark, .anyoneHome, .days: only.append(AutomationText.condition(condition, vocabulary))
            }
        }
        if !only.isEmpty { parts.append(String(localized: "only if \(SuggestionText.list(only))")) }
        return parts.joined(separator: ", ")
    }
}

/// What's kept for a room on this device (G5).
nonisolated struct StandardRoomChoices: Codable, Equatable, Sendable {
    /// Someone's own choice, by automation; the rest go by what starts them. A Convert row that's
    /// dismissed is one locked here (H11).
    var locks: [String: Bool] = [:]
    /// Those locked with their own lock, not by dismissing a Convert row, which Reset Suggestions keeps (F3.31, N4).
    /// A lock from before this was kept isn't here.
    var ownLocks: Set<String> = []
    /// The setup rows that were dismissed.
    var dismissed: Set<StandardKind> = []
    /// The ones this device set up, by trigger ID.
    var standard: [String: StandardKind] = [:]
    /// What a write that hasn't finished is about, by name. Found in the file, the app closed in
    /// the middle of it.
    var unfinished: [String]?
    /// Every device and service there was at the first look, by ID (H12). Nil before there was one.
    var known: Set<String>?
    /// When that was.
    var knownSince: Date?
    /// New devices there's nothing more to say about: added, left out, or set by the automation
    /// already. By `StandardRoom.key`.
    var handled: Set<String> = []
    /// Those whose Add was dismissed.
    var dismissedDevices: Set<String> = []
    /// What the last run found for each fan, by its first service (W3, K16).
    var fans: [String: FanUse] = [:]
    /// The rows for Turn Off Fans' hours that were dismissed (W3), by `StandardPlan.hoursKey`.
    var dismissedHours: Set<String> = []
    /// When Good Morning was usually run as Start the Day was dismissed, in minutes since midnight
    /// (F3b, R6). It's asked again only once that has moved.
    var dismissedDay: Int?
    /// What isn't asked about again (F3c): a light to move into the one for the dark, a purifier to set to
    /// Auto, a humidifier to run only at night, one left out as the room empties. By `StandardAsk.key`.
    var leftAlone: Set<String> = []
    /// The line about a missing bedtime was dismissed (F3c, N5).
    var dismissedBedtime = false
    /// The line about a sensor that never detects anyone was (F46).
    var dismissedSilence = false
    /// When a shared room was usually first and last used as Match the Hours was dismissed, in minutes
    /// since midnight (F3g, S7). It's asked again only once one of them has moved.
    var dismissedMatch: [Int]?
    /// The breaks in its day made or changed on this device (F3f, X11). Whether one is on is HomeKit's to say.
    var breaks: [StandardBreak] = []
    /// Those of them that were stopped here, by ID. Any other that HomeKit no longer has was deleted or
    /// changed on another device, so it isn't shown.
    var stoppedBreaks: Set<String> = []
    /// What someone said a light is for, by the light (F3g, N3). The rest go by `LightRole.decide`.
    var lightRoles: [String: LightRole] = [:]
    /// Those its automations and bedtime scene say are night lights, as the room was last worked out, for
    /// what reads a light without them (F3k, L1): its popover and Home Usage.
    var nightLights: Set<String> = []
    /// The scenes to run by hand that were hidden from its timeline, by ID (F3.17, H4).
    var hiddenScenes: Set<String> = []
    /// Which bedroom's bedtime the ones that lock up at night got their time from, and which time, by trigger ID
    /// (F3.32, L4). None for a time picked by hand.
    var lockTimes: [String: LockTime] = [:]
    /// The bedroom chosen for them, by its room's ID, where several have a bedtime (L3). Kept once for the
    /// home, under `StandardSetStore.home`.
    var lockBedroom: String?

    init() {}

    /// Round 1's file has steps that no longer are, and lacks what came since (H17).
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        locks = try values.decodeIfPresent([String: Bool].self, forKey: .locks) ?? [:]
        ownLocks = try values.decodeIfPresent(Set<String>.self, forKey: .ownLocks) ?? []
        dismissed = Set(try (values.decodeIfPresent([String].self, forKey: .dismissed) ?? []).compactMap(StandardKind.init))
        // A kind from a later version is left out, rather than the whole file being forgotten.
        standard = (try values.decodeIfPresent([String: String].self, forKey: .standard) ?? [:]).compactMapValues(StandardKind.init)
        unfinished = try values.decodeIfPresent([String].self, forKey: .unfinished)
        known = try values.decodeIfPresent(Set<String>.self, forKey: .known)
        knownSince = try values.decodeIfPresent(Date.self, forKey: .knownSince)
        handled = try values.decodeIfPresent(Set<String>.self, forKey: .handled) ?? []
        dismissedDevices = try values.decodeIfPresent(Set<String>.self, forKey: .dismissedDevices) ?? []
        fans = try values.decodeIfPresent([String: FanUse].self, forKey: .fans) ?? [:]
        dismissedHours = try values.decodeIfPresent(Set<String>.self, forKey: .dismissedHours) ?? []
        dismissedDay = try values.decodeIfPresent(Int.self, forKey: .dismissedDay)
        leftAlone = try values.decodeIfPresent(Set<String>.self, forKey: .leftAlone) ?? []
        dismissedBedtime = try values.decodeIfPresent(Bool.self, forKey: .dismissedBedtime) ?? false
        dismissedSilence = try values.decodeIfPresent(Bool.self, forKey: .dismissedSilence) ?? false
        dismissedMatch = try values.decodeIfPresent([Int].self, forKey: .dismissedMatch)
        breaks = try values.decodeIfPresent([StandardBreak].self, forKey: .breaks) ?? []
        stoppedBreaks = try values.decodeIfPresent(Set<String>.self, forKey: .stoppedBreaks) ?? []
        lightRoles = (try values.decodeIfPresent([String: String].self, forKey: .lightRoles) ?? [:]).compactMapValues(LightRole.init)
        nightLights = try values.decodeIfPresent(Set<String>.self, forKey: .nightLights) ?? []
        hiddenScenes = try values.decodeIfPresent(Set<String>.self, forKey: .hiddenScenes) ?? []
        lockTimes = try values.decodeIfPresent([String: LockTime].self, forKey: .lockTimes) ?? [:]
        lockBedroom = try values.decodeIfPresent(String.self, forKey: .lockBedroom)
    }
}

nonisolated extension StandardRoomChoices {
    /// Whether anything was dismissed, left out or set to another value, for Reset Suggestions (F3.31).
    var hasAnswers: Bool {
        !dismissed.isEmpty || !dismissedDevices.isEmpty || !dismissedHours.isEmpty || !leftAlone.isEmpty || dismissedDay != nil || dismissedMatch != nil || dismissedSilence
    }

    /// Asks about all of it again. What a light is for, the locks, breaks and hidden scenes are settings, so they
    /// stay, and so does the answer that the room has no bedtime, which its whole timeline goes by.
    mutating func forgetAnswers() {
        (dismissed, dismissedDevices, dismissedHours, leftAlone) = ([], [], [], [])
        (dismissedDay, dismissedMatch, dismissedSilence) = (nil, nil, false)
    }

    /// What each light is for where that's more than its color says: someone's own choice, else a night light.
    var lightKinds: [String: LightRole] { Dictionary(nightLights.map { ($0, .nightLight) }) { first, _ in first }.merging(lightRoles) { $1 } }
}

/// What a bedroom's row asks about one device, for what's kept when it's left out (F3c).
nonisolated enum StandardAsk: String, Sendable {
    /// Into the automation for the dark (N12).
    case dark
    /// On Auto instead of a speed (N15).
    case auto
    /// Part of what happens when the room is empty (N14).
    case vacant
    /// Only at night, out of the automations for the day (F3d, P4).
    case night
    /// Only while the door is open, by automation (F3f, X5).
    case door
    /// Vacant only while the door is open, by automation (F3.37, K3).
    case vacantDoor
    /// By the light level, not sunset, by automation (F3h, Y4).
    case light
    /// Not as someone comes in, by light (F3k, L3).
    case nightLight
    /// With the accent lights, not the main ones, by light (F42, A6).
    case accent
    /// By the TV, by automation (F3.21).
    case tv
    /// One scene for the accent lights and Lights at Dusk, by the latter (F3o).
    case oneScene
    /// One way a bedroom's lights differ from the template, by `BedroomTemplate.Difference` (F3.28).
    case template
    /// A device type that was added to the template, for each part of the day by itself (F3.38, E8).
    case typeOccupied, typeSunset, typeVacant, typeBedtime

    func key(_ device: String) -> String { "\(rawValue)/\(device)" }
}

/// Whether the steps and Suggest Changes leave an automation alone (G6, G7).
nonisolated enum StandardLock: Equatable, Sendable {
    case unlocked
    /// Someone can unlock it.
    case locked
    /// It can't be changed here, and why.
    case fixed(String)

    var isLocked: Bool { self != .unlocked }

    /// `occupancy`: the sensors that say whether someone's in the room (`StandardRoom.presence`).
    /// `onlyHours`: for a change to its hours or conditions, which leaves its actions alone, so it doesn't
    /// matter whose scene they are (F3.14, A1, A2).
    static func of(_ automation: RoomAutomation, occupancy: Set<String>, choices: StandardRoomChoices, onlyHours: Bool = false) -> StandardLock {
        guard let draft = automation.draft else { return .fixed(String(localized: "This app can’t read it.")) }
        if automation.alsoElsewhere || draft.changesOtherRooms { return .fixed(String(localized: "It also acts in other rooms.")) }
        if !onlyHours, let scene = draft.lockedScene { return .fixed(String(localized: "It runs the scene \(scene), which this app didn’t make.")) }
        // What starts it comes first, whatever else it has (F3b, R18).
        for text in [AutomationMapping.unreadableStart, AutomationMapping.unseenStart] where draft.start == .unknown(text) {
            return .fixed("\(text).")
        }
        if !draft.unsupported.isEmpty { return .fixed(String(localized: "It has parts this app can’t change: \(SuggestionText.list(draft.unsupported)).")) }
        if case .unknown = draft.start { return .fixed("\(AutomationMapping.unreadableStart).") }
        if let choice = choices.locks[automation.id] { return choice ? .locked : .unlocked }
        // One that locks a door is left alone, whatever starts it (F3.32, E4).
        if draft.steps.contains(where: { $0.secured != nil }) { return .locked }
        if case .presence(let sensor, _, _) = draft.start, occupancy.contains(sensor) { return .unlocked }
        // A break or the door holds off the one at dusk too (F3m, M6).
        if onlyHours, choices.standard[automation.id] == .dusk { return .unlocked }
        return .locked
    }
}

nonisolated extension HomeAutomations {
    /// With those this room leaves alone marked, for Suggest Changes (G6). One the room doesn't
    /// list acts only somewhere else, so it's left alone too. A room without an occupancy sensor
    /// has no locks to change, so nothing is locked there (G1), unless it goes by its motion (F30). The standard ones are marked too,
    /// with the evening times they aren't stretched past (H10).
    /// In a bedroom (F3a) an unlocked one that runs as the room empties takes a light too, whatever
    /// it's called, so no second one is suggested. `bedtimes` say which rooms those are.
    /// `shown` and `saved`: what the room shows its devices as, and which are its lights (F62).
    func locking(in room: RoomSnapshot, _ choices: StandardRoomChoices, bedtimes: UsageBedtimes? = nil, shown: RoomChoices = RoomChoices(), saved: SavedState = SavedState()) -> HomeAutomations {
        showing(room, shown, saved).locked(in: room, choices, bedtimes: bedtimes, lights: SuggestionLight.all(in: room, choices: shown, saved: saved),
                                            doors: StandardRoom.doors(AutomationVocabulary(room: room), shown))
    }

    private func locked(in room: RoomSnapshot, _ choices: StandardRoomChoices, bedtimes: UsageBedtimes?, lights: [SuggestionLight], doors: [AutomationVocabulary.Contact]) -> HomeAutomations {
        let night = RoomNight.of(room, in: self, bedtimes), bedtime = night.bedtime, key = UsageID.room(room.name)
        var own = StandardRoom(room: room, home: self, lights: lights, vocabulary: vocabulary, choices: choices, night: night,
                               bedtimeKey: bedtimes?.scene(in: key), morningKey: bedtimes?.morning(in: key))
        own.doors = doors
        guard !StandardRoom.occupancy(room).isEmpty else {
            var home = self
            home.nightLights = own.nightChannels
            // One that only senses motion has them too, but no standard ones (F30, M11).
            guard own.isMotionRoom else { return home }
            let motion = StandardRoom.motion(room), listed = Dictionary(room.automations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for index in home.automations.indices {
                home.automations[index].isLocked = listed[home.automations[index].id].map { StandardLock.of($0, occupancy: motion, choices: choices).isLocked } ?? true
            }
            return home
        }
        let isShared = StandardRoom.isShared(room, in: self, night: night, morningKey: bedtimes?.morning(in: UsageID.room(room.name)), isDismissed: choices.dismissedBedtime)
        let occupancy = StandardRoom.presence(room, hasDay: bedtime != nil || isShared)
        let listed = Dictionary(room.automations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var home = self
        home.nightLights = own.nightChannels
        for index in home.automations.indices {
            let automation = home.automations[index]
            home.automations[index].isLocked = listed[automation.id].map { StandardLock.of($0, occupancy: occupancy, choices: choices).isLocked } ?? true
            guard case .presence(let sensor, _, _) = automation.draft.start, occupancy.contains(sensor),
                  let kind = StandardKind.of(automation.id, automation.draft, in: room.name, known: choices.standard) else { continue }
            // Its hours keep to bedtime, which the model isn't told, and it's only for fans (W3, K20).
            if kind == .fansOff { home.automations[index].isLocked = true }
            guard kind == .lightsOff || kind == .lightsOn else { continue }
            home.automations[index].standard = kind
            if kind == .lightsOff { home.automations[index].evenings = evenings(for: Set(automation.draft.steps.map(\.channelID))) }
        }
        guard bedtime != nil || isShared else { return home }
        // Its Vacant that leaves the lights on behind a shut door does so on purpose (F3.37).
        if let id = own.waitsForDoor, let index = home.automations.firstIndex(where: { $0.id == id }) { home.automations[index].waitsForDoor = true }
        // A bedroom's secondary lights have one of their own, which a suggestion for them goes to (F3k, L11).
        if bedtime != nil, let index = home.automations.firstIndex(where: { StandardKind.of($0.id, $0.draft, in: room.name, known: choices.standard) == .secondaryLights && listed[$0.id] != nil }) {
            home.automations[index].standard = .secondaryLights
            // One that's still with the main lights belongs there until someone moves it (F42, A6).
            let its = Set(home.automations[index].draft.steps.map(\.channelID))
            let mains = Set(home.automations.filter { automation in
                (automation.isEnabled || automation.pausedUntil != nil) && StandardKind.of(automation.id, automation.draft, in: room.name, known: choices.standard) == .darkLights
            }.flatMap { $0.draft.steps.filter { $0.turnsOn == true }.map(\.channelID) }).subtracting(its)
            home.secondaryLights = Set(own.lights.filter { own.role(of: $0, isAutomated: true).role == .secondary && mains.isDisjoint(with: $0.channelIDs) }.flatMap(\.channelIDs))
        }
        for on in [true, false] where !home.automations.contains(where: { $0.standard == .lights(on: on) }) {
            func kind(_ automation: Automation) -> StandardKind? { StandardKind.of(automation.id, automation.draft, in: room.name, known: choices.standard) }
            let able = home.automations.indices.filter { index in
                let automation = home.automations[index]
                guard case .presence(let sensor, on, _) = automation.draft.start, occupancy.contains(sensor) else { return false }
                return automation.isLocked == false && (automation.isEnabled || automation.pausedUntil != nil)
            }
            let named = able.first { kind(home.automations[$0]) == (on ? .darkLights : .vacant) }
            // Any that runs as it empties can turn a light off too; only the one for the lights turns one on.
            guard let index = named ?? (on ? nil : able.max { home.automations[$0].draft.steps.count < home.automations[$1].draft.steps.count }) else { continue }
            home.automations[index].standard = .lights(on: on)
            // Its hours end at bedtime, where there is one.
            if !on { home.automations[index].evenings = evenings(for: Set(home.automations[index].draft.steps.map(\.channelID))) + [bedtime?.time].compactMap(\.self) }
        }
        return home
    }

    /// When an automation at a set time after 5 PM turns any of these on.
    private func evenings(for channels: Set<String>) -> [TimeOfDay] {
        automations.filter { ($0.isEnabled || $0.pausedUntil != nil) && $0.draft.steps.contains { channels.contains($0.channelID) && $0.turnsOn == true } }
            .flatMap(\.allStarts)
            .compactMap { if case .time(let time) = $0, time.minutes >= StandardRoom.evening { time } else { nil } }
    }
}

/// What's changed on a row before the tap: its lights or devices, and its hours.
nonisolated struct StandardTweak: Equatable, Sendable {
    /// Included or left out, other than as the row starts.
    var lights: [String: Bool] = [:]
    /// How bright a new light comes on, in percent, picked on the row (F49, B4).
    var levels: [String: Int] = [:]
    var hours: SuggestionHours?

    // A bedroom's rows (F3a).
    enum Scene: Equatable, Sendable { case existing(String), new }
    /// What Good Morning runs, and when. The shades close at the template's time without one (F3.19, D5; F3.38).
    var scene: Scene?
    var time: TimeOfDay?
    /// Sunset was picked for the shades, whatever the template says.
    var isAtSunset = false
    /// How dark it has to be, in lux.
    var lux: Double?
    /// Picked where the room has no light sensor.
    var isAfterSunset = false
    /// The purifier's speed, in percent.
    var speed: Int?
    /// Run at a Set Time… was tapped on a scene's row (F3b, R2; F3.17, H4).
    var isAsked = false
    /// What a light is for, changed on the row (F3g, N3), and whether the secondary ones wait for the dark (N2).
    var roles: [String: LightRole] = [:]
    var secondaryInDark: Bool?
    /// How long after sunset the one at dusk checks, in minutes (F3m, M4).
    var sunsetOffset: Int?
    /// How long after the last motion the lights go off, in minutes (F3.35).
    var turnOffAfter: Int?
}

/// Everything one row would do, as it's said and as it's written (G23).
nonisolated struct StandardPlan: Equatable, Sendable, Identifiable {
    /// A light, or on an Add row any device.
    struct Light: Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        var isIncluded: Bool
        /// "Floor Lamp at 65%".
        var text: String
        /// A fan that was left on (W3, K5), or a light (F43, L1).
        var isLeftOn = false
        /// A purifier or humidifier, part of what happens when the room is empty (F3c, N14; F3d, P5).
        var isAir = false
        /// The bedtime or the morning scene turns it on, and it's asked about by itself (F3k, L5).
        var isFromScene = false
        /// What it's for in a shared room, why, and whether it can be left out (F3g, N3).
        var role: LightRole?
        var why: String?
        var canLeaveOut = true
        /// How bright it comes on, for a new one whose level can be picked here (F49, B4), or one that gets the
        /// template's (F3.28). Nil for one that keeps what it has.
        var level: Int?
        /// "now 70%", beside a level that changes (F3.28, B5).
        var now: String?
        /// Nothing turns it off when the room is empty, whatever turns it on (F3.28, B14).
        var isRest = false
        /// Its type was added to the template, for this part of the day (F3.38, E8), and whether it's a plug.
        var part: TemplatePart?
        var isPlug = false
    }

    /// An automation there is that it changes.
    struct Change: Equatable, Identifiable, Sendable {
        enum Kind: Equatable, Sendable {
            /// Only its actions' place changes (H11).
            case move
            case takeOut(count: Int)
            /// Nothing left to do. Its actions stay as they are (G18).
            case turnOff
            /// New devices go in (H14).
            case add
            /// Only its hours change (W3, K14, K22).
            case hours
            /// Its name, hours and actions may all change; the plan's lines say how (F3a).
            case edit
            /// Only these shades' steps go out of it. Whatever else it does, in any room, stays as HomeKit
            /// has it, also what no step here shows (F3.19, D3, D4).
            case takeShade([AutomationDraft.Step])
            /// Only the time it starts at changes (F3.32, L4).
            case time
            /// It runs the accent lights' scene from then on, and its own is deleted (F3o). Neither is written.
            case share
        }

        var id: String
        var name: String
        var kind: Kind
        /// What's saved, and whether it's on after.
        var draft: AutomationDraft
        var isOn = true
        /// How its breaks are kept after, where that's what's asked for (F3i).
        var form: BreakForm?
    }

    /// One that does some of this and is left as it is, with why.
    struct Kept: Equatable, Identifiable, Sendable {
        var id: String
        var name: String
        var why: String
    }

    var row: StandardRow
    /// The group whose card it's in, and the automation it's under; nil at the card's end (H1).
    var group: RoomAutomation.Group
    var under: String?
    var roomID: String
    var roomName: String
    var tweak = StandardTweak()
    var title = ""
    /// One or two sentences on what will happen (H5).
    var say: [String] = []
    /// The automation it adds.
    var new: AutomationDraft?
    var lights: [Light] = []
    var hours: SuggestionHours?
    /// Why these hours can't be used, though they're valid (W3, K20).
    var problem: String?
    /// Where the hours came from, and what they mean.
    var notes: [String] = []
    /// What changes for a light that this can't keep as it was (F42, A11). It can be made all the same, once it's been read.
    var warnings: [String] = []
    /// In the order they're written: what's turned off comes last (G25).
    var changes: [Change] = []
    var kept: [Kept] = []
    /// How each automation it's about read when this was worked out (G24).
    var basis: [String: SuggestionReading] = [:]
    /// Devices set to what a new step gets today, which isn't the automations' business.
    var defaults: Set<String> = []
    /// For the page a run ends on: "Ceiling Fan, 6 AM to 8:10 PM" (W3, K17).
    var subtitle = ""
    /// It's about a fan's usage or bedtime, so it counts as a suggestion (W3, K17).
    var isFound = false
    /// What a dismissed row for hours is kept by: one for another bedtime is another row (W3).
    var hoursKey: String?

    // A bedroom's rows (F3a).
    struct Scene: Equatable, Identifiable, Sendable {
        var id: String
        var name: String
    }
    /// One thing that changes in the home.
    struct Line: Equatable, Sendable {
        enum Mark: Equatable, Sendable { case adds, removes, changes }
        var mark: Mark
        var text: String
    }
    /// It's in a bedroom's timeline, a move to a scene included.
    var isBedrooms = false
    /// When Good Morning runs.
    var time: TimeOfDay?
    /// The scene that's there already which the new automation runs, as it is. Nil when it gets one.
    var scene: Scene?
    /// The accent lights' scene that the new automation, or the one it changes, runs too (F3o).
    var share: SceneShare?
    /// What can be picked instead, and whether a new one can.
    var scenes: [Scene] = []
    var offersNewScene = false
    /// Nil where the room has no light sensor.
    var lux: Double?
    /// How long after the last motion its lights go off, in minutes; nil on any other row (F3.35).
    var turnOffAfter: Int?
    var speed: Int?
    /// Whether the secondary lights wait for the dark; nil on any other row (F3g, N2).
    var secondaryInDark: Bool?
    /// It's there only for lights a scene or a hand leaves on, so dismissing it is about those (F3k, L5; F43, L4).
    var isAboutLights = false
    /// The night lights the Good Morning scene leaves on, with its link to Edit Scene (F3k, L6).
    var morning: MorningNote?
    /// Whether the shades close at sunset; nil on any other row (F3.19, D5).
    var isAtSunset: Bool?
    /// How long after sunset it checks, in minutes; nil on any other row (F3m, M4).
    var sunsetOffset: Int?
    /// The room's one door, which it can wait for (F3.36, V4), as its chip says it.
    struct Door: Equatable, Sendable {
        var id: String
        var text: String
        var isIncluded: Bool
    }
    var door: Door?
    /// How often the lights went out on someone in the last 7 days, and the latest times, as they're shown (F3.37, K7).
    struct Seen: Equatable, Sendable {
        struct Time: Equatable, Sendable {
            var when: String
            var after: String
        }
        var count: Int
        var span: String
        var latest: [Time]
    }
    var seen: Seen?
    /// How many TVs the main light goes by (N5).
    var televisions = 0
    /// Everything it changes, in words.
    var lines: [Line] = []
    /// What its + does to the automations there are, in one line, while it's closed (F3b, R8).
    var closed: String?
    /// "Left on 4 times, 2 h 10 min", for VoiceOver while it's closed: it isn't shown there (F43, L2).
    var leftOn: String?
    /// What each automation it changes is from then on.
    var kinds: [String: StandardKind] = [:]
    /// What the automation the added types get is (F3.38).
    var typeKind: StandardKind?
    /// Those left as they are only until another row is done (F3f, X6), and the one Go by the TV is about (F3.21).
    var waits: Set<String> = []
    /// The locks and garage doors it's about (F3.32), the bedtimes it can go by, and the bedroom its time came
    /// from: nil for a time picked by hand, and while there's a choice to make (L3).
    var locks: [String] = []
    var bedtimes: [LockBedtime] = []
    var bedroom: LockBedtime?
    /// What's kept about where the time came from, once it's added (L4).
    var link: LockTime?

    var id: StandardRow { row }
    /// Its own among every room's.
    var listID: String { "\(roomID)/\(row)" }
    /// For someone coming in, rather than for the room emptying.
    var isOccupied: Bool { group == .someoneHere }

    var isReady: Bool {
        switch row {
        case .convert: !changes.isEmpty
        case .add: !changes.isEmpty && lights.contains(where: \.isIncluded)
        case .lightsOff, .lightsOn, .fansOff: new?.steps.isEmpty == false && hours?.isValid != false && problem == nil
        case .fansLonger, .fansBedtime: !changes.isEmpty && hours?.isValid != false && problem == nil
        case .matchHours: !changes.isEmpty && hours?.isValid != false && problem == nil
        case .dusk, .closeShade, .lightsLeftOn, .lockUp, .vacantAtStart: new?.steps.isEmpty == false && problem == nil
        case .splitLights: new?.steps.isEmpty == false && !changes.isEmpty && hours?.isValid != false && problem == nil
        case .startDay: !changes.isEmpty && time != nil && problem == nil
        case .sceneTime: scene != nil && problem == nil
        case .goodMorning: problem == nil && (scene != nil || new?.steps.isEmpty == false)
        // One that's this app's already only changes how dark it has to be (F3g, S6).
        case .darkLights: (new?.steps.isEmpty == false || new == nil && !changes.isEmpty) && hours?.isValid != false && problem == nil && (lux != nil || tweak.isAfterSunset)
        case .quietPurifier, .oneVacant, .types: (new?.steps.isEmpty == false || !changes.isEmpty) && hours?.isValid != false && problem == nil
        case .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .lockTime: !changes.isEmpty && problem == nil
        // One that's stopped changes only what's kept here.
        case .dayBreak: problem == nil
        }
    }

    /// It adds a light at a level that's worked out here, which is seen before it's added (F49, B4).
    var hasNewLevel: Bool { lights.contains { $0.isIncluded && $0.level != nil } }

    /// What was changed on it, with the level each new light was shown at, so that's the one it gets
    /// though the light was dimmed or turned off since (F49, B4).
    var shownTweak: StandardTweak {
        var tweak = tweak
        for light in lights { if let level = light.level { tweak.levels[light.id] = level } }
        return tweak
    }

    /// Whether the home still reads as it did for this. A light dimmed since isn't a change to it.
    func matches(_ other: StandardPlan) -> Bool {
        func plain(_ plan: StandardPlan) -> StandardPlan {
            var plan = plan
            let defaults = plan.defaults
            func plain(_ steps: [AutomationDraft.Step]) -> [AutomationDraft.Step] {
                steps.map { defaults.contains($0.channelID) ? .init(channelID: $0.channelID, on: $0.on) : $0 }
            }
            (plan.title, plan.say, plan.subtitle, plan.leftOn) = ("", [], "", nil)
            plan.tweak.levels = [:]
            // More can have been recorded since (F3.37).
            if plan.row == .vacantDoor { (plan.seen, plan.closed, plan.notes) = (nil, nil, []) }
            if let new = plan.new { plan.new?.steps = plain(new.steps) }
            for index in plan.changes.indices { plan.changes[index].draft.steps = plain(plan.changes[index].draft.steps) }
            for index in plan.lights.indices where defaults.contains(plan.lights[index].id) { (plan.lights[index].text, plan.lights[index].level) = ("", nil) }
            return plan
        }
        return plain(self) == plain(other)
    }
}

/// A room as the rows see it: its own list, the home's reading of the same automations, and what
/// was chosen here.
nonisolated struct StandardRoom: Equatable, Sendable {
    var room: RoomSnapshot
    var home: HomeAutomations
    /// The lights its card shows.
    var lights: [SuggestionLight]
    /// The room's, with what each device is shown as.
    var vocabulary: AutomationVocabulary
    /// Home-made ones whose actions any save would move, a new name included.
    var alwaysMoves: Set<String> = []
    var choices = StandardRoomChoices()
    /// The fans its card shows (W3, K1).
    var fans: [SuggestionFan] = []
    /// When its night starts, for its fans (W3, K20). Until that's known no fan row shows.
    var night = RoomNight.unknown
    /// When the first light came on, for each day that recorded one: minutes since midnight (F3a, T7).
    var firstLights: [Int] = []
    /// When its Good Morning scene is usually run, once enough days say (F3b, R3).
    var usualMorning: BedroomMorning?
    /// The room's Bedtime and Good Morning choices, by the keys they're kept under (F3c, N1).
    var bedtimeKey: String?
    var morningKey: String?
    /// When a shared room is usually in use, once that's read (F3g, S4).
    var use: RoomDayUse?
    /// A bedroom, or a shared room, shows its template's rows (F3a; F3g). Off only in W3's tests, for its own rows' bedtime limits.
    var usesTemplate = true
    /// Its contact sensors that aren't shown as a Freezer or a Window (F3f, X5).
    var doors: [AutomationVocabulary.Contact] = []
    /// Today's sunrise and sunset, where a place is saved: what's before sunset by the clock (F3.19, D2).
    var sun: BedroomDay.Sun?
    /// The media bridge has an Apple TV here, which HomeKit doesn't list (F3l, O1).
    var hasBridgeTV = false
    /// Its locks and garage doors (F3.32), every bedroom's bedtime, nil until those are read, and the bedroom
    /// that was chosen (L3).
    var locks: [Lockable] = []
    var lockBedtimes: [LockBedtime]?
    var chosenBedroom: String?
    /// It has nothing for the other rows to go by, such as lights or a sensor, so only the lock rows are there (W3).
    var isOnlyLocks = false
    /// What was changed in the templates (F3.38), and whether it's outdoors or the garage, whose template is its own (E6).
    var templates = RoomTemplates()
    var isOutside = false
    /// The room for everything but the lock rows: nil when it was read only for those.
    var full: StandardRoom? { isOnlyLocks ? nil : self }

    struct Item: Identifiable, Sendable {
        var listed: RoomAutomation
        var now: HomeAutomations.Automation
        var draft: AutomationDraft
        var lock: StandardLock
        /// The same for a change to only its hours or conditions (F3.14).
        var hoursLock: StandardLock
        var kind: StandardKind?

        var id: String { now.id }
        var name: String { now.name }
        var hours: SuggestionHours? { SuggestionHours(draft.conditions) }
        /// On, or off only until this app turns it back on.
        var isInUse: Bool { now.isEnabled || now.pausedUntil != nil }
    }

    static func occupancy(_ room: RoomSnapshot) -> Set<String> { Set(room.sensors.filter { $0.kind == .occupancy }.map(\.id)) }

    /// The sensors that say whether someone's in the room. In a bedroom a motion sensor counts too when
    /// the same accessory reports occupancy (F3c, N11); one that reports only motion never does.
    static func presence(_ room: RoomSnapshot, hasDay: Bool) -> Set<String> {
        let occupancy = occupancy(room)
        guard hasDay else { return occupancy }
        let both = Set(room.sensors.filter { $0.kind == .occupancy }.compactMap(\.accessoryID))
        return occupancy.union(room.sensors.filter { $0.kind == .motion && $0.accessoryID.map(both.contains) == true }.map(\.id))
    }

    /// Where there's only motion, that's what starts its automations (F30, M3).
    var presence: Set<String> { isMotionRoom ? Self.motion(room) : Self.presence(room, hasDay: hasDay) }

    /// Whether a start's sensor is this one, or in a bedroom another reading of its accessory (N11).
    func isSame(_ start: String, _ sensor: String) -> Bool {
        if start == sensor { return true }
        guard hasDay, presence.isSuperset(of: [start, sensor]) else { return false }
        func accessory(_ id: String) -> String? { room.sensors.first { $0.id == id }?.accessoryID }
        return accessory(start) != nil && accessory(start) == accessory(sensor)
    }

    /// Whether it starts from motion rather than occupancy, by the accessory that reports both (N11).
    func startsFromMotion(_ item: Item) -> Bool {
        guard case .presence(let id, _, _) = item.draft.start else { return false }
        return room.sensors.contains { $0.id == id && $0.kind == .motion }
    }

    /// Where the steps show (G1).
    static func isShown(_ room: RoomSnapshot, lights: [SuggestionLight], role: AppRole = .current) -> Bool {
        role == .setup && !lights.isEmpty && sensesPeople(room)
    }

    func lock(_ automation: RoomAutomation) -> StandardLock { StandardLock.of(automation, occupancy: presence, choices: choices) }

    var items: [Item] {
        let now = Dictionary(home.automations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return room.automations.compactMap { listed in
            guard let automation = now[listed.id], let draft = listed.draft else { return nil }
            return Item(listed: listed, now: automation, draft: draft, lock: lock(listed),
                        hoursLock: StandardLock.of(listed, occupancy: presence, choices: choices, onlyHours: true),
                        kind: StandardKind.of(listed.id, draft, in: room.name, known: choices.standard))
        }
        .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// The occupancy sensor, or in a motion room the motion sensor, most of the room's automations go by, the first when none does.
    var sensorID: String? {
        let presence = isMotionRoom ? Self.motion(room) : Self.occupancy(room), sensors = room.sensors.map(\.id).filter(presence.contains)
        let uses = room.automations.reduce(into: [String: Int]()) { uses, automation in
            guard case .presence(let id, _, _)? = automation.draft?.start else { return }
            for sensor in sensors where isSame(id, sensor) { uses[sensor, default: 0] += 1 }
        }
        guard let most = sensors.map({ uses[$0] ?? 0 }).max() else { return nil }
        return sensors.first { (uses[$0] ?? 0) == most }
    }

    // MARK: Convert to Scene (H11)

    /// Its actions are where only the Home app can change them.
    func needsConverting(_ item: Item) -> Bool { item.now.hasHomeActions || alwaysMoves.contains(item.id) }

    /// One that a Convert row is for, unless it's locked. One that's stopped or paused has nothing
    /// to manage now; its actions can stay where they are.
    func canConvert(_ item: Item) -> Bool { needsConverting(item) && item.now.isEnabled && !item.draft.steps.isEmpty }

    func convert(_ item: Item, _ items: [Item]) -> StandardPlan {
        var plan = StandardPlan(row: .convert(item.id), group: item.listed.group, under: item.id, roomID: room.id, roomName: room.name)
        plan.title = String(localized: "Convert to Scene")
        plan.say = [String(localized: "\(item.name) was made in the Home app. Apple only lets this app change what it does once its actions are in a scene.")]
        var draft = item.draft
        draft.sceneName = sceneName(item, items)
        plan.changes = [.init(id: item.id, name: item.name, kind: .move, draft: draft)]
        plan.basis = basis([item])
        return plan
    }

    /// "Den Occupied", "Den Vacant", or after the automation where the room has several.
    func sceneName(_ item: Item, _ items: [Item]) -> String {
        if case .presence(_, let detected, _) = item.draft.start {
            let same = items.filter { other in
                guard case .presence(_, detected, _) = other.draft.start else { return false }
                return other.now.hasHomeActions && other.isInUse
            }
            if same.count == 1 { return freeSceneName(detected ? String(localized: "\(room.name) Occupied") : String(localized: "\(room.name) Vacant")) }
        }
        return freeSceneName(String(localized: "\(item.name) Actions"))
    }

    /// The first name HomeKit wouldn't call similar to one there is, as a save picks it.
    func freeSceneName(_ name: String) -> String {
        let taken = home.automations.flatMap { [$0.name, $0.draft.sceneName].compactMap(\.self) } + home.scenes.map(\.name) + vocabulary.targets.map(\.name) + [room.name]
        return SceneNames.candidates(exactly: name, taken: taken).first ?? name
    }

    // MARK: Turn Off Lights, Turn On Lights (G14 to G21)

    /// What a new one runs between when there's nothing to go by.
    static let usualHours = SuggestionHours(from: TimeOfDay(hour: 6, minute: 0), to: TimeOfDay(hour: 22, minute: 0))
    static let evening = 17 * 60
    /// An automation's steps for these devices, set this way.
    func steps(_ draft: AutomationDraft, on: Bool, _ channels: Set<String>) -> [AutomationDraft.Step] {
        draft.steps.filter { channels.contains($0.channelID) && $0.turnsOn == on }
    }

    /// As the new one would set it.
    static func plain(_ step: AutomationDraft.Step, on: Bool) -> AutomationDraft.Step {
        AutomationDraft.Step(channelID: step.channelID, on: on, level: on ? step.level : nil, color: on ? step.color : nil)
    }

    static func isLight(_ condition: AutomationDraft.Condition) -> Bool {
        switch condition {
        case .dark, .reading: true
        case .between, .anyoneHome, .days, .outside, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: false
        }
    }

    struct Source {
        /// Those it takes lights or fans from, the longest hours first.
        var items: [Item] = []
        var kept: [StandardPlan.Kept] = []
        /// Everything read to decide.
        var read: [Item] = []
        var hours: SuggestionHours?
        var light: [AutomationDraft.Condition] = []
        /// The breaks and the door they all have, which a new one for them keeps (F3f, X13).
        var holds: [AutomationDraft.Condition] = []
    }

    /// Why one that turns lights on or off, or fans off, with the same sensor is left as it is; nil
    /// when they can be taken out of it (G15, G21, G27; W3, K11).
    func whyKept(_ item: Item, for kind: StandardKind, _ channels: Set<String>) -> String? {
        let on = kind.isOccupied, isFans = kind == .fansOff
        if case .fixed(let why) = item.lock {
            return isFans ? String(localized: "Left as it is, so it also changes these fans. \(why)") : String(localized: "Left as it is, so it also changes these lights. \(why)")
        }
        if item.lock.isLocked { return isFans ? String(localized: "Locked, so it also changes these fans.") : String(localized: "Locked, so it also changes these lights.") }
        if !item.now.isEnabled { return paused(item) }
        let conditions = item.draft.conditions
        let isPlain = conditions.allSatisfy { condition in
            switch condition {
            case .between: true
            // Only a bedroom's rows know a break or a door (F3f, X13); other rooms are offered what they were.
            case .outside: hasDay
            case .contact, .television: on && hasDay
            case .dark(let dark): on && dark
            // "At or below" only in a bedroom: other rooms are offered what they were before it could be
            // read (F3c, N10, N16).
            case .reading(let id, let above, _, let orEqual): on && !above && vocabulary.sensor(id)?.kind == .lightLevel && (!orEqual || hasDay)
            case .anyoneHome, .days, .someoneHere, .vacant, .noMotion, .setInHome: false
            }
        }
        guard isPlain, conditions.count(where: \.isHours) <= 1, item.now.limits.isEmpty else {
            return String(localized: "Left as it is, because it has other conditions.")
        }
        if item.draft.turnOffAfterMinutes != nil { return String(localized: "Left as it is, because it has a Turn Off After.") }
        if steps(item.draft, on: on, channels).contains(where: { $0.other != nil }) {
            return isFans ? String(localized: "Left as it is, because it sets something on a fan that this app can’t move.")
                : String(localized: "Left as it is, because it sets something on a light that this app can’t move.")
        }
        return nil
    }

    func paused(_ item: Item) -> String {
        guard let until = item.now.pausedUntil else { return String(localized: "Left as it is while it’s paused.") }
        return String(localized: "Paused until \(until.formatted(date: .omitted, time: .shortened)), so it’s left as it is.")
    }

    /// Whether these have the same breaks and door (F3f, X13).
    static func keepsSame(_ a: [AutomationDraft.Condition], _ b: [AutomationDraft.Condition]) -> Bool {
        let a = a.filter(\.isKept), b = b.filter(\.isKept)
        return a.allSatisfy(b.contains) && b.allSatisfy(a.contains)
    }

    /// Whether two sets of hours touch or overlap. Any hour overlaps everything.
    static func meet(_ a: SuggestionHours?, _ b: SuggestionHours?) -> Bool {
        guard let a, let b else { return true }
        return a.to == b.from || b.to == a.from || !a.minutes.isDisjoint(with: b.minutes)
    }

    /// The automations a new one for this job takes these devices from: lights (G15), or fans (W3, K11).
    func source(for kind: StandardKind, sensor: String, _ channels: Set<String>, _ items: [Item]) -> Source {
        let on = kind.isOccupied
        var source = Source()
        source.read = items.filter { item in
            guard item.kind != kind, item.isInUse, case .presence(let start, on, _) = item.draft.start, isSame(start, sensor) else { return false }
            return !steps(item.draft, on: on, channels).isEmpty
        }
        var rest: [Item] = []
        for item in source.read {
            if let why = whyKept(item, for: kind, channels) { source.kept.append(.init(id: item.id, name: item.name, why: why)) } else { rest.append(item) }
        }
        func length(_ item: Item) -> Int { item.hours?.minutes.count ?? SuggestionHours.allDay.count }
        rest.sort { (-length($0), $0.name, $0.id) < (-length($1), $1.name, $1.id) }
        guard let longest = rest.first else { return source }
        rest.removeFirst()
        source.items = [longest]
        source.hours = longest.hours
        source.light = longest.draft.conditions.filter(Self.isLight)
        source.holds = longest.draft.conditions.filter(\.isKept)
        /// Why it can't join the ones there are, its hours apart.
        func differs(_ item: Item) -> String? {
            let light = item.draft.conditions.filter(Self.isLight)
            if !light.isEmpty, !source.light.isEmpty, !(light.allSatisfy(source.light.contains) && source.light.allSatisfy(light.contains)) {
                return String(localized: "Left as it is, because it goes by a different light level.")
            }
            if !Self.keepsSame(item.draft.conditions, source.holds) { return String(localized: "Left as it is, because its break or door is different.") }
            let mine = steps(item.draft, on: on, channels).map { Self.plain($0, on: on) }
            let theirs = source.items.flatMap { steps($0.draft, on: on, channels) }.map { Self.plain($0, on: on) }
            return mine.contains { step in theirs.contains { $0.channelID == step.channelID && $0 != step } }
                ? String(localized: "Left as it is, because it turns these lights on differently.") : nil
        }
        while let index = rest.firstIndex(where: { Self.meet($0.hours, source.hours) && differs($0) == nil }) {
            let item = rest.remove(at: index)
            source.hours = SuggestionHours.covering(source.hours, item.hours)
            if source.light.isEmpty { source.light = item.draft.conditions.filter(Self.isLight) }
            source.items.append(item)
        }
        source.kept += rest.map { .init(id: $0.id, name: $0.name, why: differs($0) ?? String(localized: "Left as it is, because it runs at other hours.")) }
        return source
    }

    func lights(on: Bool, _ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        let kind = StandardKind.lights(on: on)
        // Never a night light as someone comes in (F3k, L3).
        let lights = on ? comeOnLights : lacks(.lightsOff) ? [] : self.lights
        guard !lights.isEmpty, let sensor = sensorID, !items.contains(where: { $0.kind == kind }) else { return nil }
        let source = source(for: kind, sensor: sensor, Set(lights.flatMap(\.channelIDs)), items)
        var plan = StandardPlan(row: on ? .lightsOn : .lightsOff, group: on ? .someoneHere : .empty, roomID: room.id, roomName: room.name, tweak: tweak)

        // The lights (G17, G19): as those it takes from set them, else off, or on as a new step is.
        var taken: [String: AutomationDraft.Step] = [:]
        for item in source.items {
            for step in steps(item.draft, on: on, Set(lights.flatMap(\.channelIDs))) where taken[step.channelID] == nil { taken[step.channelID] = Self.plain(step, on: on) }
        }
        var added: [AutomationDraft.Step] = []
        for light in lights {
            var own = light.channelIDs.compactMap { taken[$0] }
            let isTaken = !own.isEmpty, isIncluded = tweak.lights[light.id] ?? isTaken
            if !isTaken {
                own = [usual(light, on: on, tweak)]
                plan.defaults.formUnion([light.id])
            }
            if isIncluded { added += own }
            let level = own.compactMap(\.level).first
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: !on ? String(localized: "\(light.name) off") : level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on"),
                                     level: isTaken ? nil : level))
        }
        let included = lights.filter { light in plan.lights.contains { $0.id == light.id && $0.isIncluded } }

        // Its hours (G16).
        let names = source.items.map(\.name)
        var hours = source.items.isEmpty ? Self.usualHours : source.hours, cut: Item?
        if source.items.isEmpty {
            plan.notes.append(String(localized: "Nothing does this now, so these hours are only a start."))
        } else if hours == nil {
            plan.notes.append(String(localized: "It runs at any hour, as \(SuggestionText.list(source.items.filter { $0.hours == nil }.map(\.name).isEmpty ? names : source.items.filter { $0.hours == nil }.map(\.name))) does now."))
        } else {
            plan.notes.append(names.count == 1 ? String(localized: "The hours are the ones \(names[0]) has now.")
                : String(localized: "The hours go from the earliest start to the latest end of \(SuggestionText.list(names))."))
        }
        if !on, let now = hours {
            let theirs = Set(included.flatMap(\.channelIDs))
            func time(_ item: Item) -> TimeOfDay? { if case .time(let time) = item.draft.start { time } else { nil } }
            cut = items.filter { item in
                guard item.isInUse, let time = time(item), time.minutes >= Self.evening, time != now.from, now.minutes.contains(time.minutes) else { return false }
                return !steps(item.draft, on: true, theirs).isEmpty
            }.min { a, b in
                func after(_ item: Item) -> Int { ((time(item)?.minutes ?? 0) - now.from.minutes + 1440) % 1440 }
                return after(a) < after(b)
            }
            if let cut, let time = time(cut) {
                hours = SuggestionHours(from: now.from, to: time)
                plan.notes.append(String(localized: "They end at \(SuggestionText.time(time)), when \(cut.name) turns lights on."))
            }
        }
        if let own = tweak.hours {
            hours = own
            plan.notes = []
        }
        plan.hours = hours

        // The new automation, on after dark for lights coming on (G20).
        let light: [AutomationDraft.Condition] = !on ? [] : source.light.isEmpty ? [.dark(true)] : source.light
        if on, source.items.contains(where: { $0.draft.conditions.allSatisfy { !Self.isLight($0) } }) {
            plan.notes.append(String(localized: "The lights no longer come on in daylight."))
        }
        plan.new = AutomationDraft(name: kind.name(in: room.name), start: .presence(sensorID: sensor, detected: on),
                                   conditions: (hours.map { [.between($0.from, $0.to)] } ?? []) + light + source.holds, steps: added)

        // What it takes them out of (G15, G18).
        plan.changes = takingOut(included.map(\.channelIDs), on: on, of: source.items)
        plan.kept = source.kept
        plan.basis = basis(source.read + [cut].compactMap(\.self))
        (plan.title, plan.say) = words(on: on, plan, source.items, light)
        return plan
    }

    /// These devices, by their services, out of these automations: one with nothing left is turned
    /// off, last, with its actions as they are (G18, G25).
    func takingOut(_ devices: [[String]], on: Bool, of items: [Item]) -> [StandardPlan.Change] {
        let channels = Set(devices.flatMap(\.self))
        var changes: [StandardPlan.Change] = [], emptied: [StandardPlan.Change] = []
        for item in items {
            let out = steps(item.draft, on: on, channels)
            guard !out.isEmpty else { continue }
            var draft = item.draft
            draft.steps.removeAll { out.contains($0) }
            guard !draft.steps.isEmpty else {
                emptied.append(.init(id: item.id, name: item.name, kind: .turnOff, draft: item.draft, isOn: false))
                continue
            }
            let count = devices.count { device in out.contains { device.contains($0.channelID) } }
            changes.append(.init(id: item.id, name: item.name, kind: .takeOut(count: count), draft: draft))
        }
        // One that runs the same scene as one that's turned off would go on doing it by itself (F3o).
        for change in emptied {
            guard let item = items.first(where: { $0.id == change.id }), let other = self.items.first(where: { $0.id == item.now.sharedWith && $0.isInUse }),
                  !emptied.contains(where: { $0.id == other.id }) else { continue }
            emptied.append(.init(id: other.id, name: other.name, kind: .turnOff, draft: other.draft, isOn: false))
        }
        return changes + emptied
    }

    /// How bright a light comes on when nothing says (F49, B1).
    static let usualLevel = 70

    /// Off, or on at the color a new step gets today and a level that's always said, if it has one: the
    /// one picked on the row, the light's own while it's on, what the home sets it to elsewhere, or the
    /// one it reports while off (F49). A dimmer that's off can report 0%, which says nothing. In a bedroom it's the
    /// template's for a main or an accent light, whatever it's at (F3.28, B15), and in an interior room (F3.30, I11).
    func usual(_ light: SuggestionLight, on: Bool, _ tweak: StandardTweak) -> AutomationDraft.Step {
        guard on, var target = vocabulary.target(light.id) else { return .init(channelID: light.id, on: on) }
        let reported = target.level.flatMap { (1...100).contains($0) ? $0 : nil }, isLit = target.isOn && target.reachable
        target.isOn = true
        var step = AutomationOptions.currentStep(target)
        // A picked or shown one stays, also when the light stops saying it has one: the save says so then,
        // rather than only turning it on.
        step.level = tweak.levels[light.id] ?? (!target.hasLevel ? nil : isBedroom || isInterior ? templateLevel(for: light) : editedLevel(templateRole(of: light, isAutomated: true).role) ?? (isLit ? reported : nil) ?? levelElsewhere(light) ?? reported ?? Self.usualLevel)
        return Self.plain(step, on: true)
    }

    /// The level most of the home's automations and scenes turn this light on at, the brightest of those
    /// that are as common (F49, B2). The bedtime scene is left out: it's dim on purpose.
    private func levelElsewhere(_ light: SuggestionLight) -> Int? {
        let channels = Set(light.channelIDs), bedtime = Set(bedtimeScenes.map(\.id))
        func level(_ steps: [AutomationDraft.Step]) -> Int? {
            steps.first { channels.contains($0.channelID) && $0.turnsOn == true && (1...100).contains($0.level ?? 0) }?.level
        }
        // A stopped automation says nothing, nor does a scene that only stopped ones run.
        let running = home.automations.filter { $0.isEnabled || $0.pausedUntil != nil }, inUse = Set(running.map(\.id)), known = Set(home.automations.map(\.id))
        // A scene counts once, however many automations run it, and they don't count for it again.
        let setting = home.scenes.filter { level($0.steps) != nil || bedtime.contains($0.id) }, counted = Set(setting.flatMap(\.runBy))
        let scenes = setting.filter { scene in
            !bedtime.contains(scene.id) && (scene.runBy.isEmpty || scene.runBy.contains { inUse.contains($0) || !known.contains($0) })
        }
        let levels = scenes.compactMap { level($0.steps) } + running.filter { !counted.contains($0.id) }.compactMap { level($0.draft.steps) }
        return Dictionary(levels.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }

    private func words(on: Bool, _ plan: StandardPlan, _ from: [Item], _ light: [AutomationDraft.Condition]) -> (String, [String]) {
        let names = plan.lights.filter(\.isIncluded).map(\.name), who = Self.the(names), isOne = names.count == 1
        guard on else {
            let title = from.count > 1 ? String(localized: "Turn Off Lights in One Automation") : String(localized: "Turn Off Lights When Empty")
            let hours = plan.hours.map { SuggestionText.hours($0) } ?? String(localized: "at any hour")
            if names.isEmpty { return (title, [String(localized: "This gives the room one automation that turns its lights off when it’s empty. Choose the lights under What Changes.")]) }
            return (title, [isOne ? String(localized: "\(who) turns off when it’s empty, \(hours).") : String(localized: "\(who) turn off when it’s empty, \(hours).")])
        }
        let isSunset = light.contains(.dark(true))
        let title = isSunset ? String(localized: "Turn On Lights After Sunset") : String(localized: "Turn On Lights When Dark")
        let dark = isSunset ? String(localized: "after sunset") : String(localized: "when it’s dark")
        let when = plan.hours.map { "\(dark), \(SuggestionText.hours($0))" } ?? dark
        if names.isEmpty { return (title, [String(localized: "This gives the room one automation that turns its lights on when someone comes in \(when). Choose the lights under What Changes.")]) }
        let bright = from.count { $0.draft.conditions.allSatisfy { !Self.isLight($0) } }
        guard bright > 0 else {
            return (title, [isOne ? String(localized: "\(who) comes on \(when), in an automation of its own.") : String(localized: "\(who) come on \(when), in an automation of their own.")])
        }
        let now = isOne ? String(localized: "Now it comes on in daylight too.")
            : bright == from.count ? String(localized: "Now they come on in daylight too.") : String(localized: "Now some come on in daylight too.")
        return (title, [isOne ? String(localized: "\(who) comes on only \(when).") : String(localized: "\(who) come on only \(when)."), now])
    }

    /// "The Floor Lamp and Light Strip". A name with an owner in it goes without.
    static func the(_ names: [String]) -> String {
        let all = SuggestionText.list(names)
        guard let first = names.first, !first.hasPrefix("The "), !first.contains("’s "), !first.contains("'s ") else { return all }
        return String(localized: "The \(all)")
    }

    func basis(_ items: [Item]) -> [String: SuggestionReading] {
        Dictionary(items.map { ($0.id, SuggestionReading($0.now)) }, uniquingKeysWith: { first, _ in first })
    }
}
