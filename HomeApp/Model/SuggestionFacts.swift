import Foundation

// P4 - Suggest Changes: the facts about one light (S4 to S6), found by code. The model gets only
// `text`; the checks and every number on a card come from here too.

/// A light a run can be about: one of the room's lights, a group's members each on their own.
nonisolated struct SuggestionLight: Identifiable, Hashable, Codable, Sendable {
    /// Its first service.
    var id: String
    var name: String
    /// Its services, a wall switch's relay included.
    var channelIDs: [String]
    var hasLevel: Bool
    /// For its usage.
    var subject: UsageSubject

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Nil for anything but one light: a group is asked about one member at a time. A plug is one too (F62):
    /// whether the room shows it as a light is up to `all` and `DeviceRoomContext.isLight`.
    static func make(_ device: Device, in room: RoomSnapshot, choices: RoomChoices) -> SuggestionLight? {
        guard device.kind == .light || device.kind == .outlet, device.memberCount == nil, let first = device.channels.first,
              let subject = UsageSubject.make(device, in: room, choices: choices) else { return nil }
        return SuggestionLight(id: first.id, name: device.name, channelIDs: subject.services,
                               hasLevel: device.channels.contains { $0.level != nil }, subject: subject)
    }

    /// The room's lights as its card shows them, in its order. A plug only when it's shown as one (F62), which
    /// `saved` has for those someone added by hand.
    static func all(in room: RoomSnapshot, choices: RoomChoices, saved: SavedState = SavedState(), isOutlet: (Device) -> Bool = { _ in false }) -> [SuggestionLight] {
        var seen: Set<String> = []
        return RoomArrangement.arrange(room, choices).lights.flatMap { device in
            device.memberCount == nil ? [device] : device.channels.map { Device.groupMember($0, reachable: device.reachable) }
        }
        .filter { !isOutlet($0) && RoomArrangement.isShownAsLight($0, saved) }
        .compactMap { make($0, in: room, choices: choices) }
        .filter { seen.insert($0.id).inserted }
    }
}

nonisolated struct SuggestionFacts: Equatable, Codable, Sendable {
    struct Automation: Equatable, Codable, Sendable, Identifiable {
        /// How often the room emptied inside and outside its hours, on the days it runs, and how
        /// many stretches began in the 15 minutes before they start. Nil where its hours follow the sun.
        struct Counts: Equatable, Codable, Sendable {
            var inside = 0
            var outside = 0
            /// On days it doesn't run, whatever the time: longer hours wouldn't change those.
            var otherDays = 0
            /// Nil when it runs at any hour.
            var justBefore: Int?
        }

        var id: String
        /// Its name, with a number after it when another has the same one.
        var name: String
        var isEnabled: Bool
        var draft: AutomationDraft
        /// False when HomeKit returned it without a start.
        var isReadable: Bool
        var startedByRoom: Bool
        var counts: Counts?
        /// Everything that starts it.
        var starts: [AutomationDraft.Start]
        var limits: [String] = []
        var alsoSets: [HomeAutomations.Other] = []
        var securing: [HomeAutomations.Securing] = []
        /// It has an action this app can't read, which could set any light.
        var hasUnread = false
        /// Off only because this app paused it, until then.
        var pausedUntil: Date?
        /// The automation saving there is takes it (T8): not one that also sets another room's
        /// devices, or has a part this app can't change.
        var isEditable = true
        /// Its actions are in a set only the Home app may change (T7).
        var hasHomeActions = false
        /// Its room leaves it alone (W2a, G6). Nil in a card kept from before there were locks.
        var isLocked: Bool?
        /// The bedroom's Vacant, which runs only while the door is open (F3.37). Nil as above.
        var waitsForDoor: Bool?
        /// The room's one automation for its lights, and the evening times its hours stay clear of
        /// (W2a, H10). Nil in a card kept from before there was one.
        var standard: StandardKind?
        var evenings: [TimeOfDay]?
        /// The other automation that runs its scene, which a change to its actions changes too (F3o).
        var sharedWith: String?

        init(_ automation: HomeAutomations.Automation, name: String, use: SuggestionUse, sensors: Set<String>, isEditable: Bool) {
            id = automation.id
            self.name = name
            isEnabled = automation.isEnabled
            draft = automation.draft
            isReadable = automation.hasStart
            startedByRoom = !automation.sensorIDs.isDisjoint(with: sensors)
            counts = SuggestionFacts.counts(automation.draft, use)
            starts = automation.allStarts
            limits = automation.limits
            alsoSets = automation.alsoSets
            securing = automation.securing
            hasUnread = automation.hasUnread
            pausedUntil = automation.pausedUntil
            self.isEditable = isEditable
            hasHomeActions = automation.hasHomeActions
            isLocked = automation.isLocked ? true : nil
            waitsForDoor = automation.waitsForDoor ? true : nil
            standard = automation.standard
            evenings = automation.evenings.isEmpty ? nil : automation.evenings
            sharedWith = automation.sharedWith
        }

        /// Why nothing may suggest changing it or turning it on: it's locked, or something this app
        /// can't read starts it, such as people leaving (W2a, G6, G29). Nil when a change may be suggested.
        var whyLeftAlone: String? {
            if !isReadable { return "couldn't be read" }
            if isLocked == true { return "is locked, so it's left as it is" }
            let isKnown = starts.allSatisfy { if case .unknown = $0 { false } else { true } }
            return isKnown ? nil : "starts from something this app can't read"
        }

        /// Its only-between-these-times condition; nil when it runs at any hour.
        var hours: SuggestionHours? { SuggestionHours(draft.conditions) }
        /// On, or off only for now.
        var isInUse: Bool { isEnabled || pausedUntil != nil }
        var isWhole: Bool { isReadable && !hasUnread }
    }

    struct Scene: Equatable, Codable, Sendable, Identifiable {
        var id: String
        var name: String
        var steps: [AutomationDraft.Step]
        /// Automations that run it, by ID.
        var runBy: [String]
        var alsoSets: [HomeAutomations.Other] = []
        var securing: [HomeAutomations.Securing] = []
        var hasUnread = false
    }

    /// How much of it goes in the text: the model on the device reads far less at once (S7).
    enum Detail: Int, CaseIterable, Codable, Sendable { case full, shorter, shortest }

    /// A stretch that began this soon before an automation's hours counts as just missed.
    static let justBefore = 15
    /// Shorter stretches are only added up (R3), and never count as missed: that's the time an
    /// automation takes, or someone passing through.
    static let leastStretch = 60

    var light: SuggestionLight
    var roomName: String
    var use: SuggestionUse
    var automations: [Automation]
    var scenes: [Scene]
    /// Automations that have nothing to do with the light or the room, but run one of the scenes,
    /// so a change to the scene changes them too.
    var runners: [Automation] = []
    /// The rest that couldn't be read, in part or at all. The model gets only how many (R1); the
    /// checks know that something in them may set the light.
    var unread: [Automation] = []
    var vocabulary: AutomationVocabulary
    /// What every automation in the home was called at the run, so a new one gets a name of its own.
    var takenNames: [String] = []
    /// The room's own occupancy sensor, for a new automation.
    var sensorID: String?
    /// Every sensor that tells whether someone's in the room.
    var roomSensorIDs: Set<String> = []
    /// The services in this room; what's set anywhere else is only counted (R2).
    var roomChannels: Set<String> = []
    /// Why the light was on in the empty room, as far as code can tell (R4).
    var cause = SuggestionCause()
    var detail = Detail.full
    /// What a shorter text leaves out, for the model and for Copy.
    var leftOut: [String] = []
    /// It never comes on as someone comes in (F3k, L3), or has the secondary lights' automation (L11). Nil
    /// in a card kept from before there were any.
    var isNightLight: Bool?
    var isSecondary: Bool?

    static func make(_ light: SuggestionLight, use: SuggestionUse, in room: RoomSnapshot, home: HomeAutomations) -> SuggestionFacts {
        let own = Set(light.channelIDs)
        let sensors = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id))
        // Those that set the light, or start from this room's sensor, whether or not they could be read.
        let relevant = home.automations.filter { automation in
            !automation.sensorIDs.isDisjoint(with: sensors) || automation.draft.steps.contains { own.contains($0.channelID) }
        }
        // The scenes that set it, those that set the room's other lights and not this one, and
        // those that can't be read in full.
        // A plug's are too where the room shows it as one (F62).
        let lights = Set(room.lights.flatMap { device in device.channels.map(\.id).filter { device.kind == .light || home.vocabulary.target($0)?.shown == .light } }).union(own)
        // Not the one an accent lights' automation shares: that's its own actions, changed as such (F3o).
        let near = home.scenes.filter { scene in
            !home.automations.contains { $0.sceneID == scene.id } && (scene.hasUnread || scene.steps.contains { lights.contains($0.channelID) })
        }
        let listed = Set(relevant.map(\.id)), running = Set(near.flatMap(\.runBy) + relevant.compactMap(\.sharedWith)).subtracting(listed)
        // One with a part that can't be read may set the light too.
        let unread = Set(home.automations.filter { !$0.hasStart || $0.hasUnread }.map(\.id)).subtracting(listed).subtracting(running)
        let all = relevant + home.automations.filter { running.contains($0.id) || unread.contains($0.id) }
        let here = own.union(home.roomServiceIDs).union(room.fixtures.map(\.id)).union(AutomationVocabulary(room: room).targets.map(\.id))
        // As this room's list reads it, which is what a save goes by.
        let inRoom = Dictionary(room.automations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func isEditable(_ automation: HomeAutomations.Automation) -> Bool {
            // One that locks up is never changed for a light's sake (F3.32).
            if !automation.securing.isEmpty { return false }
            if let draft = inRoom[automation.id]?.draft { return !draft.changesOtherRooms && draft.unsupported.isEmpty }
            return automation.draft.unsupported.isEmpty && automation.draft.steps.allSatisfy { here.contains($0.channelID) }
        }
        let automations = zip(all, unique(all.map(\.name))).map { automation, name in
            Automation(automation, name: name, use: use, sensors: sensors, isEditable: isEditable(automation))
        }
        let scenes = zip(near, unique(near.map(\.name))).map { scene, name in
            Scene(id: scene.id, name: name, steps: scene.steps, runBy: scene.runBy, alsoSets: scene.alsoSets, securing: scene.securing,
                  hasUnread: scene.hasUnread)
        }
        var facts = SuggestionFacts(light: light, roomName: room.name, use: use, automations: automations.filter { listed.contains($0.id) }, scenes: scenes,
                               runners: automations.filter { running.contains($0.id) }, unread: automations.filter { unread.contains($0.id) },
                               vocabulary: home.vocabulary, takenNames: home.automations.map(\.name),
                               sensorID: (room.sensors.first { $0.kind == .occupancy } ?? room.sensors.first { $0.kind.isPresence })?.id,
                               roomSensorIDs: sensors, roomChannels: here)
        if !home.nightLights.isDisjoint(with: own) { facts.isNightLight = true }
        if !home.secondaryLights.isDisjoint(with: own) { facts.isSecondary = true }
        facts.cause = SuggestionCause(facts)
        return facts
    }

    /// Whether the home still reads as it did for this light: its automations and scenes, in
    /// whatever order HomeKit gives them, and not what the devices are doing.
    func isCurrent(in room: RoomSnapshot, _ home: HomeAutomations) -> Bool {
        struct Look: Equatable {
            var reading: SuggestionReading
            var isInUse = true
            var hasHomeActions = false
            var runBy: Set<String> = []
        }
        func looks(_ facts: SuggestionFacts) -> [String: Look] {
            let automations = (facts.automations + facts.runners + facts.unread).map {
                ("automation " + $0.id, Look(reading: SuggestionReading($0), isInUse: $0.isInUse, hasHomeActions: $0.hasHomeActions))
            }
            let scenes = facts.scenes.map { scene in
                let actions = HomeAutomations.Automation(id: scene.id, name: scene.name, isEnabled: true,
                                                         draft: AutomationDraft(name: "", start: .unknown(""), steps: scene.steps),
                                                         alsoSets: scene.alsoSets, securing: scene.securing, hasUnread: scene.hasUnread)
                return ("scene " + scene.id, Look(reading: SuggestionReading(actions), runBy: Set(scene.runBy)))
            }
            return Dictionary(automations + scenes, uniquingKeysWith: { first, _ in first })
        }
        return looks(Self.make(light, use: use, in: room, home: home)) == looks(self)
    }

    /// An automation this app just changed, made or put back, in place of what the run read, so
    /// its own change isn't taken for someone else's (T6). `before`: as it was then; one that
    /// already read differently stays as the run had it. Nil for one that's new.
    mutating func adopt(_ automation: HomeAutomations.Automation, from before: SuggestionReading?) {
        func update(_ list: inout [Automation]) {
            guard let index = list.firstIndex(where: { $0.id == automation.id }), SuggestionReading(list[index]) == before else { return }
            list[index] = Automation(automation, name: list[index].name, use: use, sensors: roomSensorIDs, isEditable: list[index].isEditable)
        }
        // Another room's new automation needs a name of its own.
        if before == nil, !takenNames.contains(automation.name) { takenNames.append(automation.name) }
        update(&automations)
        update(&runners)
        update(&unread)
        guard !(automations + runners + unread).contains(where: { $0.id == automation.id }),
              step(automation.draft.steps) != nil || !automation.sensorIDs.isDisjoint(with: roomSensorIDs) else { return }
        let name = Self.unique((automations + runners + unread).map(\.name) + [automation.name]).last ?? automation.name
        automations.append(Automation(automation, name: name, use: use, sensors: roomSensorIDs, isEditable: true))
    }

    /// One it had made and took away again.
    mutating func forget(_ id: String, after reading: SuggestionReading) {
        automations.removeAll { $0.id == id && SuggestionReading($0) == reading }
        takenNames.removeAll { $0 == reading.name }
    }

    /// What this automation or scene does to the light.
    func step(_ steps: [AutomationDraft.Step]) -> AutomationDraft.Step? { steps.first { light.channelIDs.contains($0.channelID) } }

    /// Names that repeat get a number, so each choice the model has is one thing.
    static func unique(_ names: [String]) -> [String] {
        var taken = Set(names), seen: Set<String> = []
        return names.map { name in
            if seen.insert(name).inserted { return name }
            var n = 2
            while taken.contains("\(name) (\(n))") { n += 1 }
            taken.insert("\(name) (\(n))")
            seen.insert("\(name) (\(n))")
            return "\(name) (\(n))"
        }
    }

    /// Nil when its hours follow the sun, which can't be worked out from the clock.
    static func counts(_ draft: AutomationDraft, _ use: SuggestionUse) -> Automation.Counts? {
        guard !draft.conditions.contains(where: { if case .dark = $0 { true } else { false } }) else { return nil }
        let hours = SuggestionHours(draft.conditions), minutes = SuggestionHours.minutes(draft.conditions)
        let days = draft.conditions.compactMap { if case .days(let days) = $0 { days } else { nil } }.first
        func isItsDay(_ second: Int) -> Bool { days?.contains(use.weekday(second)) ?? true }
        let emptied = use.emptied.filter(isItsDay), inside = emptied.count { minutes.contains(use.minute($0)) }
        return .init(inside: inside, outside: emptied.count - inside, otherDays: use.emptied.count - emptied.count, justBefore: hours.map { hours in
            use.stretches.count { stretch in
                guard stretch.began != .unknown, isItsDay(stretch.range.lowerBound) else { return false }
                let before = (hours.from.minutes - use.minute(stretch.range.lowerBound) + 1440) % 1440
                return (1...justBefore).contains(before)
            }
        })
    }

    // MARK: Shorter

    /// The same facts with less in the text: this light's own automations and scenes first, and
    /// what's left out said. The checks still go by the whole facts.
    func shortened(_ detail: Detail) -> SuggestionFacts {
        guard detail != .full else { return self }
        var facts = self
        facts.detail = detail
        let isShortest = detail == .shortest
        // Those started here come after those that set it.
        let near = automations.filter { step($0.draft.steps) != nil } + automations.filter { step($0.draft.steps) == nil && $0.startedByRoom }
        facts.automations = Array(near.prefix(isShortest ? 6 : 15))
        facts.scenes = Array(scenes.filter { step($0.steps) != nil }.prefix(isShortest ? 3 : 8))
            + scenes.filter { step($0.steps) == nil && !$0.hasUnread }.prefix(isShortest ? 2 : 5)
        let missing = automations.filter { automation in !facts.automations.contains { $0.id == automation.id } }
        let unread = missing.count { !$0.isWhole }, rest = missing.count - unread
        if rest > 0 { facts.leftOut.append("\(rest) more automations that set this light or start from this room's sensor") }
        if unread > 0 { facts.leftOut.append("\(unread) automations with parts that couldn't be read") }
        let scenesOut = scenes.count - facts.scenes.count
        if scenesOut > 0 { facts.leftOut.append("\(scenesOut) more scenes") }
        if isShortest { facts.leftOut.append("what the automations and scenes do to other devices") }
        return facts
    }
}

/// When an automation may run, as two clock times; past midnight when `to` is earlier.
nonisolated struct SuggestionHours: Equatable, Hashable, Codable, Sendable {
    var from: TimeOfDay
    var to: TimeOfDay

    init(from: TimeOfDay, to: TimeOfDay) {
        self.from = from
        self.to = to
    }

    init?(_ conditions: [AutomationDraft.Condition]) {
        for case .between(let from, let to) in conditions {
            self.init(from: from, to: to)
            return
        }
        return nil
    }

    var isValid: Bool { from.isValid && to.isValid && from != to }
    var minutes: Set<Int> { AutomationChecks.minutes(from, to) }

    static let allDay = Set(0..<1440)

    /// Every minute of the day all the time conditions allow, a break not taken out (F3f, X13).
    static func minutes(_ conditions: [AutomationDraft.Condition]) -> Set<Int> {
        conditions.reduce(allDay) { left, condition in
            guard case .between(let from, let to) = condition else { return left }
            return left.intersection(AutomationChecks.minutes(from, to))
        }
    }

    /// These minutes as hours, in the order of the day; one past midnight is one.
    static func stretches(_ minutes: Set<Int>) -> [SuggestionHours] {
        guard minutes.count < allDay.count else { return [] }
        func time(_ minute: Int) -> TimeOfDay { TimeOfDay(hour: minute % 1440 / 60, minute: minute % 60) }
        return minutes.sorted().filter { !minutes.contains(($0 + 1439) % 1440) }.map { start in
            var end = start
            while minutes.contains(end % 1440) { end += 1 }
            return SuggestionHours(from: time(start), to: time(end))
        }
    }

    /// The shortest hours that hold both; nil, any hour, when only the whole day does.
    static func covering(_ a: SuggestionHours?, _ b: SuggestionHours?) -> SuggestionHours? {
        guard let a, let b else { return nil }
        let both = a.minutes.union(b.minutes)
        return [a, b, SuggestionHours(from: a.from, to: b.to), SuggestionHours(from: b.from, to: a.to)]
            .filter { $0.isValid && $0.minutes.isSuperset(of: both) }
            .min { $0.minutes.count < $1.minutes.count }
    }
}

// MARK: The text the model gets (S7)

nonisolated extension SuggestionFacts {
    /// Stretches past this many are added up instead, longest first.
    private var listed: Int {
        switch detail {
        case .full: 20
        case .shorter: 8
        case .shortest: 3
        }
    }

    /// Short and plain, with 24-hour times: the light's totals and stretches, the automations and
    /// the scenes. Never the log, and nothing about how other lights were used.
    var text: String {
        let level = light.hasLevel ? use.level.map { " Usually at \($0)%." } ?? "" : " On or off only."
        var lines = ["What the app found:"] + cause.lines(for: self).map { "- " + $0 }
        lines.append("Light: \(light.name), in \(roomName)." + level)
        if isNightLight == true { lines.append("It's a night light: it comes on with the bedtime scene and goes off in the morning, never because someone comes in.") }
        lines.append("Last \(SuggestionUse.days) days: \(UsageText.duration(use.recorded)) recorded. The other \(UsageText.duration(use.missing)) "
            + "wasn't recorded: nothing is known about it.")
        lines.append("On: \(split(use.on)).")
        lines.append("On while the room was empty: \(split(use.empty)).")
        let brief = use.stretches.filter { $0.range.count < Self.leastStretch }
        let known = use.stretches.filter { $0.range.count >= Self.leastStretch }.sorted { ($1.range.count, $0.range.lowerBound) < ($0.range.count, $1.range.lowerBound) }
        if !use.stretches.isEmpty {
            lines.append("Each time it was on in the empty room:")
            lines += known.prefix(listed).sorted { $0.range.lowerBound < $1.range.lowerBound }.map { "- " + stretch($0) }
            let rest = known.dropFirst(listed)
            if !rest.isEmpty { lines.append("- \(rest.count) shorter ones, \(UsageText.duration(rest.reduce(0) { $0 + $1.range.count })) in all") }
            if !brief.isEmpty {
                lines.append("- \(UsageText.times(brief.count)) for under a minute, \(UsageText.duration(brief.reduce(0) { $0 + $1.range.count })) in all")
            }
        }
        lines.append("The room emptied \(UsageText.times(use.emptied.count)).")
        lines.append(automations.isEmpty ? "No automation sets this light or starts from this room's sensor." : "Automations:")
        lines += automations.map { "- " + describe($0) }
        let unread = (runners + unread).count { !$0.isWhole }
        if unread > 0 {
            lines.append("\(unread) other automation\(unread == 1 ? "" : "s") in the home couldn't be read in full. Nothing this app can read there sets \(light.name).")
        }
        // Said of the light alone when others were left out.
        lines.append(!scenes.isEmpty ? "Scenes:" : leftOut.isEmpty ? "No scene sets this room's lights." : "No scene sets \(light.name).")
        lines += scenes.map { "- " + describe($0) }
        if !leftOut.isEmpty { lines.append("Left out to keep this short: \(leftOut.joined(separator: "; ")).") }
        return lines.joined(separator: "\n")
    }

    private func split(_ split: SuggestionUse.Split) -> String {
        "\(UsageText.duration(split.total)) (\(UsageText.duration(split.day)) from 06:00 to 22:00, \(UsageText.duration(split.night)) overnight)"
    }

    private func stretch(_ stretch: SuggestionUse.Stretch) -> String {
        let why = switch stretch.began {
        case .leftOn: "left on when the room emptied"
        case .turnedOn: "turned on while it was empty"
        case .unknown: "already on when recording began"
        }
        return "\(clock(stretch.range.lowerBound, day: true)) to \(clock(stretch.range.upperBound)) (\(UsageText.duration(stretch.range.count))), \(why)"
    }

    private func clock(_ second: Int, day: Bool = false) -> String {
        let minute = use.minute(second), time = TimeOfDay(hour: minute / 60, minute: minute % 60).fixed
        return day ? "\(Calendar(identifier: .gregorian).shortWeekdaySymbols[use.weekday(second) - 1]) \(time)" : time
    }

    /// "on", "off", or that this app paused it, which ends by itself.
    private func state(_ automation: Automation) -> String {
        if automation.isEnabled { return "on" }
        return automation.pausedUntil.map { "paused until \(clock(Int($0.timeIntervalSince1970), day: true)), then on again by itself" } ?? "off"
    }

    private func describe(_ automation: Automation) -> String {
        var parts = ["\"\(automation.name)\" (\(state(automation)))."]
        parts.append(automation.isReadable ? starts(automation.starts) : "Couldn't be read: HomeKit gave no start for it.")
        if automation.startedByRoom { parts.append("It starts from this room's sensor.") }
        // Every one, a condition this app can't read included.
        // "At or below" is told as it was before this app could read it (F3c, N10, N16).
        // Its hours are told without a break (F3f, X13).
        let conditions = automation.draft.conditions.filter { !$0.isBreak }.map { condition in
            if case .reading(_, _, _, true) = condition { AutomationText.condition(.setInHome(index: 0, fingerprint: ""), vocabulary) } else { AutomationText.condition(condition, vocabulary) }
        }
        if !conditions.isEmpty { parts.append("Only if \(conditions.joined(separator: ", and ")).") }
        if !automation.limits.isEmpty { parts.append("Also set in the Home app: \(automation.limits.joined(separator: ", ")).") }
        parts.append(actions(automation.draft.steps, automation.alsoSets, automation.securing, hasUnread: automation.hasUnread))
        if let scene = automation.draft.lockedScene { parts.append("Those are the scene \"\(scene)\".") }
        if let minutes = automation.draft.turnOffAfterMinutes { parts.append("Turn off after \(minutes) minutes.") }
        if automation.isReadable, automation.whyLeftAlone != nil { parts.append("Don't suggest changing it or turning it on.") }
        if automation.standard == .secondaryLights {
            parts.append("It's the room's one automation for its lamps and accents as someone comes in.")
        } else if let standard = automation.standard {
            parts.append("It's the room's one automation that turns lights \(standard.isOccupied ? "on when someone comes in" : "off when the room empties"): "
                + "add the light to it or change its hours, rather than suggesting a new one.")
        }
        // How often the room emptied says something only about one that can start at any time.
        let isTimed = automation.starts.allSatisfy { start in
            switch start {
            case .time, .sun, .button: true
            case .presence, .reading, .power, .lastPersonLeaves, .unknown: false
            }
        }
        if automation.isReadable, !isTimed { parts += count(automation) }
        return parts.joined(separator: " ")
    }

    private func starts(_ starts: [AutomationDraft.Start]) -> String {
        let texts = starts.map { start in
            if case .unknown(let kind) = start { kind.isEmpty ? "something this app can't show" : "\(kind), which this app can't show in full" } else {
                AutomationText.start(start, vocabulary)
            }
        }
        if texts.count > 1 { return "Starts when any one of these happens: \(texts.joined(separator: "; "))." }
        if case .unknown? = starts.first { return "Started by \(texts[0])." }
        return "When \(texts.first ?? "something happens")."
    }

    /// What it does to this light and the room's other devices, each lock and door wherever it is,
    /// and how many devices elsewhere (R2).
    private func actions(_ steps: [AutomationDraft.Step], _ alsoSets: [HomeAutomations.Other], _ securing: [HomeAutomations.Securing], hasUnread: Bool) -> String {
        let isShortest = detail == .shortest, own = Set(light.channelIDs)
        // A lock is said with the locks (F3.32).
        let steps = steps.filter { $0.secured == nil }
        var texts = steps.filter { own.contains($0.channelID) }.map(text)
        // At its shortest, only this light's step, and how much else there is.
        let rest = steps.filter { !own.contains($0.channelID) }, here = isShortest ? [] : roomChannels
        texts += rest.filter { here.contains($0.channelID) }.map(text) + alsoSets.filter { here.contains($0.serviceID) }.map(\.text) + securing.map(\.text)
        let others = Self.elsewhere(rest, alsoSets, here: here)
        if others > 0 {
            let count = isShortest ? "\(others) other device\(others == 1 ? "" : "s")" : Self.devicesElsewhere(others)
            texts.append(texts.isEmpty ? count : "and \(count)")
        }
        var parts = texts.isEmpty ? [] : ["Do: \(texts.joined(separator: ", "))."]
        if hasUnread { parts.append("It has parts that couldn't be read, such as a shortcut, which may set anything.") }
        if step(steps) == nil { parts.append(hasUnread ? "Nothing in it that this app can read sets \(light.name)." : "It doesn't set \(light.name).") }
        return parts.joined(separator: " ")
    }

    private func text(_ step: AutomationDraft.Step) -> String {
        // HomeKit's name for a purifier's child lock reads like a door's.
        let other = step.other?.replacing("Lock Physical Controls 1", with: "child lock on").replacing("Lock Physical Controls 0", with: "child lock off")
        return AutomationText.step(step, vocabulary) + (other.map { " (also \($0))" } ?? "")
    }

    /// How many devices it sets that aren't in the room.
    /// A lock isn't counted: it's always said by name.
    static func elsewhere(_ steps: [AutomationDraft.Step], _ alsoSets: [HomeAutomations.Other], here: Set<String>) -> Int {
        Set(steps.filter { $0.secured == nil }.map(\.channelID) + alsoSets.map(\.serviceID)).subtracting(here).count
    }

    static func devicesElsewhere(_ count: Int) -> String {
        count == 1 ? String(localized: "1 device in other rooms") : String(localized: "\(count) devices in other rooms")
    }

    private func count(_ automation: Automation) -> [String] {
        guard let counts = automation.counts else { return ["Its hours follow the sun, so they weren't counted."] }
        var parts: [String] = []
        let days = counts.otherDays > 0 ? " The room also emptied \(UsageText.times(counts.otherDays)) on days it doesn't run." : ""
        if automation.hours == nil {
            parts.append("It has no hours of its own." + days)
        } else {
            parts.append("The room emptied \(UsageText.times(counts.inside)) in its hours and \(UsageText.times(counts.outside)) outside them." + days)
        }
        if let missed = counts.justBefore, missed > 0 {
            parts.append("\(UsageText.times(missed)), the light was on in the empty room from the \(Self.justBefore) minutes before its hours start.")
        }
        let hasOthers = automation.draft.conditions.contains { condition in
            switch condition {
            case .between, .days, .dark, .outside: false
            case .anyoneHome, .reading, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: true
            }
        }
        if hasOthers { parts.append("Whether its other conditions held then isn't known.") }
        return parts
    }

    private func describe(_ scene: Scene) -> String {
        var parts = ["\"\(scene.name)\". " + actions(scene.steps, scene.alsoSets, scene.securing, hasUnread: scene.hasUnread)]
        // Those that aren't about this light or room are only counted (R1).
        let listed = automations.filter { scene.runBy.contains($0.id) }.map { "\"\($0.name)\" (\(state($0)))" }
        let others = scene.runBy.count - listed.count, off = runners.count { scene.runBy.contains($0.id) && !$0.isInUse }
        var runs = listed
        if others > 0 {
            runs.append("\(others) other automation\(others == 1 ? "" : "s")" + (off == 0 ? "" : off == others ? " (off)" : " (\(off) off)"))
        }
        parts.append(runs.isEmpty ? "No automation runs it." : "Run by \(runs.joined(separator: ", ")).")
        return parts.joined(separator: " ")
    }
}
