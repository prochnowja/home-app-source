import Foundation

// F3.29 - Timeline Tweaks, T6 and T7: what a closed row says about its automation, as short bullets: when it
// may run, then what it does. Made from the automation by code, so it's the same words every time and on
// every device; the sentence Apple Intelligence wrote is on the open row.
nonisolated enum AutomationBullets {
    /// What the row's card or its place on the line has said already.
    struct Said: OptionSet, Sendable {
        let rawValue: Int
        /// What starts it.
        static let start = Said(rawValue: 1)
        /// The hours it runs.
        static let hours = Said(rawValue: 2)
    }

    /// The most that a closed row shows.
    static let most = 4

    /// Those that are shown, and how many more there are, for "2 More". In a room that only senses motion one more
    /// fits, so when its lights go off isn't what's left out (F30, M4).
    static func short(_ bullets: [String], isByMotion: Bool = false) -> (shown: [String], more: Int) {
        let most = isByMotion ? most + 1 : most
        return (Array(bullets.prefix(most)), max(bullets.count - most, 0))
    }

    /// `starts`: what starts it, where that's a device with a name (F3.29, T18). `isByMotion`: in a room that
    /// only senses motion, a Turn Off After counts from the last of it (F30, M4).
    static func all(_ draft: AutomationDraft, said: Said, starts: String? = nil, isByMotion: Bool = false, _ vocabulary: AutomationVocabulary) -> [String] {
        [starts ?? start(draft, said, vocabulary).map(capitalized)].compactMap(\.self) + only(draft, said, vocabulary) + does(draft, isByMotion && draft.startsWithMotion(vocabulary), vocabulary)
    }

    // MARK: When it may run

    /// An offset from the sun is said beside its time too: the time is only today's.
    private static func start(_ draft: AutomationDraft, _ said: Said, _ vocabulary: AutomationVocabulary) -> String? {
        if case .sun(_, let offset) = draft.start, offset != 0 { return SuggestionText.start(draft.start, vocabulary) }
        // One stands for the other: it only runs then if no one's there, so its card's time alone says too little (F3.36, V9).
        if case .time(let time) = draft.start, checksVacant(draft, vocabulary) { return String(localized: "at \(SuggestionText.time(time)), if the room is vacant") }
        // By one of several sensors, the time and the sensor are said apart.
        let isOneMore = if case .time = draft.start { draft.conditions.contains { if case .vacant = $0 { true } else { false } } } else { false }
        guard !said.contains(.start) || isOneMore else { return nil }
        if case .unknown(let why) = draft.start, [AutomationMapping.unreadableStart, AutomationMapping.unseenStart].contains(why) { return why }
        return SuggestionText.start(draft.start, vocabulary)
    }

    /// It starts at a time, and only if the room, by its only occupancy sensor, is vacant (F3.36, V9).
    private static func checksVacant(_ draft: AutomationDraft, _ vocabulary: AutomationVocabulary) -> Bool {
        guard case .time = draft.start else { return false }
        let sensors = vocabulary.presence.filter { $0.kind == .occupancy }.map(\.id)
        return sensors.count == 1 && draft.conditions.contains(.vacant(sensorID: sensors[0]))
    }

    private static func only(_ draft: AutomationDraft, _ said: Said, _ vocabulary: AutomationVocabulary) -> [String] {
        // First, so it's never among the ones left out (F3c, N13).
        var all = AutomationText.unreadCondition(draft).map { [$0.trimmingCharacters(in: ["."])] } ?? []
        if !said.contains(.hours), let hours = hours(draft.conditions) { all.append(hours) }
        let isTimed = checksVacant(draft, vocabulary)
        all += draft.conditions.compactMap { condition in
            switch condition {
            case .between, .outside, .setInHome: return nil
            case .dark(true):
                // Always so then.
                if case .sun(.sunset, let offset) = draft.start, offset >= 0 { return nil }
                return String(localized: "Only after sunset")
            case .dark(false): return String(localized: "Only in daylight")
            case .anyoneHome(let isHome): return isHome ? String(localized: "Only if someone’s home") : String(localized: "Only if no one’s home")
            case .reading(let id, let above, let value, let orEqual) where vocabulary.sensor(id)?.kind == .lightLevel:
                let lux = value.formatted(.number.precision(.fractionLength(0)))
                return switch (above, orEqual) {
                case (false, false): String(localized: "Only below \(lux) lux")
                case (false, true): String(localized: "Only at or below \(lux) lux")
                case (true, false): String(localized: "Only above \(lux) lux")
                case (true, true): String(localized: "Only at or above \(lux) lux")
                }
            // Of the room itself it's Occupied (F3n, O7).
            case .someoneHere(let id) where vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id]:
                return String(localized: "Only if the room is occupied")
            case .vacant(let id) where vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id]:
                // Said with its time (F3.36, V9).
                return isTimed ? nil : String(localized: "Only if the room is vacant")
            case .noMotion(let id) where vocabulary.presence.filter({ $0.kind == .motion }).map(\.id) == [id]:
                return String(localized: "Only if there’s no motion")
            // Its name only says something where there's another.
            case .television(_, let on) where vocabulary.televisions.count < 2:
                return on ? String(localized: "Only if the TV is on") : String(localized: "Only if the TV is off")
            case .reading, .contact, .someoneHere, .vacant, .noMotion, .television:
                // Without the device it's "a sensor" or "the TV" already.
                let text = AutomationText.condition(condition, vocabulary)
                return String(localized: "Only if \(["a ", "the "].contains(where: text.hasPrefix) ? text : StandardRoom.the([text]).inSentence)")
            case .days(let days): return self.days(days)
            }
        }
        return all
    }

    /// "6:30 AM to 12:30 PM, 3 PM to 8 PM": every stretch it can run, never the break itself (F3.18). Nil for any hour.
    static func hours(_ conditions: [AutomationDraft.Condition]) -> String? {
        let shown = OnlyIf(conditions)
        // A break that doesn't divide the hours is taken off them.
        let isPlain = !shown.others.contains { conditions[$0].isBreak } && conditions.count(where: \.isHours) < 2
        let minutes = isPlain ? [] : DayStretch.minutes(conditions)
        if !isPlain, minutes.isEmpty { return String(localized: "Never runs, since its hours leave no time") }
        let stretches = !isPlain ? SuggestionHours.stretches(minutes) : shown.stretches.isEmpty ? [SuggestionHours(conditions)].compactMap(\.self) : shown.stretches
        return stretches.isEmpty ? nil : stretches.map { SuggestionText.hours($0) }.joined(separator: ", ")
    }

    private static func days(_ days: Set<Int>) -> String? {
        switch days {
        case Set(1...7): nil
        case Set(2...6): String(localized: "Only on weekdays")
        case [1, 7]: String(localized: "Only on weekends")
        default: String(localized: "Only on \(SuggestionText.list(days.sorted().compactMap { Calendar.current.weekdaySymbols.indices.contains($0 - 1) ? Calendar.current.weekdaySymbols[$0 - 1] : nil }))")
        }
    }

    // MARK: What it does

    /// The lights first, those that do the same together; then the rest, one by one.
    private static func does(_ draft: AutomationDraft, _ fromMotion: Bool, _ vocabulary: AutomationVocabulary) -> [String] {
        var lights: [(state: String, names: [String], isOff: Bool)] = [], others: [String] = []
        for step in draft.steps {
            let target = vocabulary.target(step.channelID), name = target?.name ?? String(localized: "A device")
            guard let target, (target.shownAs ?? target.kind) == .light, step.on != nil || step.level != nil else {
                others.append(step.mode == .auto && step.on != false ? String(localized: "\(name) on Auto") : capitalized(AutomationText.step(step, vocabulary)))
                continue
            }
            let state = step.on == false ? String(localized: "off") : step.level.map { String(localized: "at \($0)%") } ?? String(localized: "on")
            if let index = lights.firstIndex(where: { $0.state == state }) { lights[index].names.append(name) } else { lights.append((state, [name], step.on == false)) }
        }
        let grouped = lights.map { group in
            group.isOff && group.names.count > 2 ? String(localized: "\(group.names.count) lights off") : "\(SuggestionText.list(group.names)) \(group.state)"
        }
        // What a scene sets can be more than this app reads.
        let scene = draft.steps.isEmpty ? draft.lockedScene.map { [String(localized: "Runs \($0)")] } ?? [] : []
        return scene + grouped + others + (draft.turnOffAfterMinutes.map { [fromMotion ? String(localized: "Off \($0) min after the last motion") : String(localized: "Turns off after \($0) min")] } ?? [])
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}
