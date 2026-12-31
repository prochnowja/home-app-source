import Foundation

// P4 - Suggest Changes: one suggestion as its card shows it (S12), made once when a run finishes
// and kept as it is. Every number in it was worked out from the facts (S11).

nonisolated struct Suggestion: Codable, Equatable, Sendable, Identifiable {
    struct Light: Codable, Equatable, Sendable {
        var id: String
        var name: String
    }

    enum Kind: String, Codable, Sendable { case light, hours, scene }

    /// What changes in one automation or scene.
    struct Change: Codable, Equatable, Sendable, Identifiable {
        enum Tag: String, Codable, Sendable { case new, scene }

        /// What the card does with one of the lines: the light it's for, and the blue chip in it (T2).
        struct Mark: Codable, Equatable, Sendable {
            enum Chip: Codable, Equatable, Sendable { case hours(SuggestionHours), level(Int) }
            var line: Int
            /// Nil for its hours.
            var light: String?
            var chip: Chip?
            /// The part of the line that's the chip.
            var chipText = ""
            var isIncluded = true
        }

        var name: String
        var tag: Tag?
        var lines: [String]
        var marks: [Mark] = []
        var id: String { name + (tag?.rawValue ?? "") }
    }

    /// An automation's hours under the strip.
    struct Bar: Codable, Equatable, Sendable, Identifiable {
        var label: String
        /// Minutes since midnight, in one or two pieces.
        var pieces: [Range<Int>]
        /// As it would be, not as it is.
        var isNew: Bool
        var spoken: String
        var id: String { label }
    }

    var id = UUID()
    var date: Date
    var roomID: String
    var room: String
    var lights: [Light]
    var kind: Kind
    var title: String
    /// Under the title in a list: "9 h on in the empty room".
    var subtitle: String
    /// Seconds on in the empty room for each hour of the day, the lights' together.
    var hours: [Int]
    var bars: [Bar]
    var why: [String]
    var changes: [Change]
    var checks: [SuggestionCheck]
    /// The automation it changes, whose row it goes under; nil for a scene or a new one.
    var automationID: String?
    /// For Copy (S16).
    var copyText: String
    /// Each light's own, when several were joined, so running one light again replaces only its part.
    var parts: [Suggestion] = []
    /// What it was made from, to work it out again after a tweak (T3). Nil only in one an earlier
    /// build saved, which could hold two automations' changes.
    var draft: SuggestionDraft?
    /// What came of making it, while the card still has to say so (T5, T9).
    var outcome: SuggestionOutcome?
    /// What there is to know before making it (T3a).
    var cautions: [String] = []
    /// The lights it would turn on as someone comes in, or off as the room empties: a light in one
    /// card's `turnsOn` and another's `turnsOff` makes them go together (T0c).
    var turnsOn: Set<String> = []
    var turnsOff: Set<String> = []
    /// The other card, and the sentence in Why that's about it.
    var partnerID: UUID?
    var partnerLine: Int?

    /// Still waiting for someone to decide (T9).
    var isOpen: Bool { outcome?.isSettled != true }
    /// Made just as asked, with nothing more to say: a line with Undo (W2a, H7).
    var isPlainlyMade: Bool { outcome?.state == .made && outcome?.isCareful == false }
    /// There's more to read than that it was made, so its line stays until it's dismissed.
    var saysMore: Bool { (outcome?.lines.count ?? 0) > 1 }
    /// Made, and being undone now.
    var isBeingUndone: Bool { outcome?.state == .making && outcome?.undo != nil }

    /// The busiest hour, and by how much each one is tinted.
    var tints: [Double] {
        let most = max(hours.max() ?? 0, 1)
        return hours.map { Double($0) / Double(most) }
    }
}

/// What a run knew and got for one light, for Copy (S16).
nonisolated struct SuggestionRecord: Equatable, Sendable {
    var light: String
    var facts: String
    var answer: String
    var modelLine: String
    var dropped: [String]
    /// What code changed in the answer (R10, R11).
    var changed: [String] = []
    /// What the model didn't get, to fit in what it can read at once.
    var leftOut: [String] = []

    var text: String {
        ["FACTS", facts, "", "LEFT OUT", list(leftOut), "", "ANSWER (\(modelLine))", answer, "", "DROPPED", list(dropped), "",
         "CHANGED BY THE APP", list(changed)].joined(separator: "\n")
    }

    /// The instructions, when they were edited (R16): once for everything a run's Copy has.
    static func promptText(_ prompt: SuggestionPrompt.Instructions) -> [String] {
        prompt.isEdited ? ["EDITED PROMPT", prompt.text, ""] : []
    }

    private func list(_ lines: [String]) -> String { lines.isEmpty ? "Nothing" : lines.map { "- " + $0 }.joined(separator: "\n") }
}

nonisolated extension Suggestion {
    /// The card as plain text for Copy, worded as it is on screen (S16, R14).
    var cardText: String {
        var lines = [title, "\(room), \(date.formatted(date: .abbreviated, time: .shortened))", "", "WHY"] + why + ["", "CHANGES"]
        lines += changes.flatMap { change in
            ["\(change.name)\(change.tag.map { " (\($0.rawValue))" } ?? "")"] + change.lines.enumerated().map { index, line in
                "- \(line)\(change.marks.contains { $0.line == index && !$0.isIncluded } ? " (left out)" : "")"
            }
        }
        if let cannot = draft?.cannot { lines.append(cannot) }
        lines += ["", "CHECKED"] + checks.map { "\($0.isGood ? "OK" : "CAREFUL"): \($0.text)" }
        if let outcome { lines += ["", "RESULT"] + outcome.lines }
        return lines.joined(separator: "\n")
    }

    /// The finished cards for every light's plans, joined where they make the same change (S1a).
    static func make(_ plans: [SuggestionPlan], records: [String: SuggestionRecord], roomID: String, room: String, date: Date,
                     prompt: SuggestionPrompt.Instructions = .original) -> [Suggestion] {
        let groups = SuggestionPlan.joined(plans)
        let cards = zip(groups, twins(groups.map(SuggestionPlan.merge))).map { group, plan in
            var whole = card(plan, records, roomID, room, date, prompt)
            if group.count > 1 {
                whole.parts = group.map { part in
                    var part = part
                    part.twin = plan.twin
                    return card(part, records, roomID, room, date, prompt)
                }
            }
            return whole
        }
        return cards.map { $0.related(to: cards) }
    }

    /// New automations for the same lights that differ only by their hours (R11), numbered.
    private static func twins(_ plans: [SuggestionPlan]) -> [SuggestionPlan] {
        func key(_ plan: SuggestionPlan) -> String? {
            guard case .new(let start, _?, let settings)? = plan.changes.first else { return nil }
            return "\(start) \(settings.map { "\($0.light) \($0.on)" }.sorted())"
        }
        let keys = plans.map(key)
        return plans.indices.map { index in
            var plan = plans[index]
            if let key = keys[index], keys.count(where: { $0 == key }) > 1 { plan.twin = keys[...index].count { $0 == key } }
            return plan
        }
    }

    private static func card(_ plan: SuggestionPlan, _ records: [String: SuggestionRecord], _ roomID: String, _ room: String, _ date: Date,
                             _ prompt: SuggestionPrompt.Instructions) -> Suggestion {
        let kind: Kind = plan.changes.contains { !$0.settings.isEmpty && !$0.isScene } ? .light : plan.changes.contains(where: \.isScene) ? .scene : .hours
        let subtitle = plan.lights.count > 1 ? SuggestionText.list(plan.lights.map(\.name))
            : String(localized: "\(UsageText.duration(plan.facts[0].use.empty.total)) on in the empty room")
        var suggestion = Suggestion(date: date, roomID: roomID, room: room, lights: plan.lights.map { .init(id: $0.id, name: $0.name) }, kind: kind, title: "",
                                    subtitle: subtitle,
                                    hours: (0..<24).map { hour in plan.facts.reduce(0) { $0 + $1.use.hours[hour] } }, bars: [],
                                    why: [], changes: [], checks: [], automationID: plan.changes.lazy.compactMap(\.automationID).first,
                                    copyText: "")
        suggestion.draft = SuggestionDraft(plan, record: (SuggestionRecord.promptText(prompt) + plan.lights.compactMap { records[$0.id]?.text })
            .joined(separator: "\n"))
        suggestion.turnsOn = plan.turned(on: true)
        suggestion.turnsOff = plan.turned(on: false)
        suggestion.refresh()
        return suggestion
    }

    /// The title, change, checks and bars for what's on the card now, by the same code as when the
    /// run made it (T3), and Why beside the room's other cards.
    mutating func refresh(beside others: [Suggestion] = []) {
        guard let draft else { return }
        let plan = draft.plan
        title = SuggestionText.title(plan)
        changes = SuggestionText.changes(draft.wholePlan, included: Set(draft.included.map(\.id)))
        checks = draft.isReady || draft.cannot != nil ? SuggestionChecks.lines(plan) : []
        cautions = draft.cautions
        bars = SuggestionText.bars(plan, filling: SuggestionText.filled(draft.suggestedPlan))
        self = related(to: others)
    }

    /// With Why, and the card that goes with it (T0c).
    func related(to others: [Suggestion]) -> Suggestion {
        guard let draft else { return self }
        var new = self
        // Once it's made or left changed, it goes on saying why it was.
        guard isOpen || why.isEmpty else {
            if let line = partnerLine, partnerID.map({ id in !others.contains { $0.id == id } }) ?? true {
                if turnsOn.isEmpty, new.why.indices.contains(line) { new.why.remove(at: line) }
                (new.partnerID, new.partnerLine) = (nil, nil)
            }
            new.copyText = [new.cardText, "", draft.record].joined(separator: "\n")
            return new
        }
        let on = others.first { $0.id != id && $0.roomID == roomID && !$0.turnsOn.isDisjoint(with: turnsOff) }
        let offs = others.filter { $0.id != id && $0.roomID == roomID && !$0.turnsOff.isDisjoint(with: turnsOn) }
        if turnsOn.isEmpty {
            new.why = SuggestionText.why(draft.suggestedPlan)
            new.partnerID = nil
            new.partnerLine = nil
            if let on, on.isOpen {
                new.partnerID = on.id
                new.partnerLine = new.why.count
                new.why.append(SuggestionText.hasPartner(on.changes.first, lights: draft.included.count))
            }
        } else {
            let text = SuggestionText.whyOn(draft.plan, offs: offs.compactMap(\.changes.first))
            new.why = text
            new.partnerID = offs.first?.id
            new.partnerLine = offs.isEmpty ? nil : text.count - 1
        }
        new.copyText = [new.cardText, "", draft.record].joined(separator: "\n")
        return new
    }

    /// Its other lights' cards, as they were joined, with what was tweaked on it.
    func without(_ lights: Set<String>) -> [Suggestion] {
        guard let draft else { return parts.filter { part in !part.lights.contains { lights.contains($0.id) } } }
        return parts.filter { part in !part.lights.contains { lights.contains($0.id) } }.map { part in
            var part = part
            part.draft = part.draft?.tweaked(as: draft)
            return part
        }
    }
}

nonisolated extension SuggestionChange {
    var isScene: Bool { if case .scene = self { true } else { false } }
}

// MARK: Words

nonisolated enum SuggestionText {
    static func list(_ names: [String]) -> String { AutomationChecks.list(names) }

    /// "8 AM", "8:30 AM", or "08:00" on a 24-hour clock.
    static func time(_ time: TimeOfDay) -> String {
        // Any day will do: a fixed time zone keeps the clocks from changing on it.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        guard let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: time.hour, minute: time.minute)) else { return time.fixed }
        let twelve = [.oneToTwelve, .zeroToEleven].contains(Locale.current.hourCycle)
        var style = twelve && time.minute == 0 ? Date.FormatStyle().hour() : Date.FormatStyle().hour().minute()
        style.timeZone = .gmt
        return date.formatted(style)
    }

    static func hours(_ hours: SuggestionHours?) -> String {
        hours.map { String(localized: "\(time($0.from)) to \(time($0.to))") } ?? String(localized: "any hour")
    }

    /// When these conditions let it run: its hours, or each stretch a break leaves of them, "6 AM to 11 AM and
    /// 3 PM to 10 PM" (F3.18, V6). Nil for any hour.
    static func stretches(_ conditions: [AutomationDraft.Condition]) -> String? {
        let shown = OnlyIf(conditions).stretches
        return shown.isEmpty ? SuggestionHours(conditions).map { hours($0) } : list(shown.map { hours($0) })
    }

    /// A break that doesn't divide the hours: "not from 6 AM to 7 AM".
    static func notDuring(_ from: TimeOfDay, _ to: TimeOfDay) -> String { String(localized: "not from \(hours(SuggestionHours(from: from, to: to)))") }

    static var nightHours: String { String(localized: "\(time(SuggestionNight.from)) and \(time(SuggestionNight.to))") }

    /// "when Motion Sensor detects someone", "at 10:30 PM", with everything that keeps it from
    /// running every time.
    static func when(_ automation: SuggestionPlan.After, _ vocabulary: AutomationVocabulary) -> String {
        let starts = automation.starts.map { start($0, vocabulary) }.joined(separator: String(localized: " or "))
        return ([starts] + limits(automation, vocabulary)).joined(separator: ", ")
    }

    /// Each thing that can keep an automation from running, or from lasting, when it's started:
    /// its Only Ifs, one this app can't read included, what Home keeps it to, Turn Off After and a pause.
    static func limits(_ automation: SuggestionPlan.After, _ vocabulary: AutomationVocabulary) -> [String] {
        let shown = OnlyIf(automation.conditions)
        var limits = shown.stretches.isEmpty ? [] : [String(localized: "from \(list(shown.stretches.map { hours($0) }))")]
        for condition in shown.others.map({ automation.conditions[$0] }) {
            let text = switch condition {
            case .between(let from, let to): String(localized: "from \(hours(SuggestionHours(from: from, to: to)))")
            case .dark(let dark): self.dark(dark)
            case .anyoneHome(let home): home ? String(localized: "only while someone’s home") : String(localized: "only while no one’s home")
            case .days(let days): String(localized: "only on \(list(days.sorted().map { Calendar.current.weekdaySymbols[$0 - 1] }))")
            case .outside(let from, let to): notDuring(from, to)
            case .reading, .contact, .someoneHere, .vacant, .noMotion, .television: String(localized: "only if \(AutomationText.condition(condition, vocabulary))")
            case .setInHome: String(localized: "only if a condition set in the Home app holds")
            }
            if !limits.contains(text) { limits.append(text) }
        }
        if !automation.limits.isEmpty { limits.append(String(localized: "as set in the Home app (\(automation.limits.joined(separator: ", ")))")) }
        if let minutes = automation.turnOffAfter { limits.append(String(localized: "for \(minutes) min")) }
        if automation.isPaused { limits.append(String(localized: "once it’s no longer paused")) }
        return limits
    }

    static func dark(_ dark: Bool) -> String { dark ? String(localized: "when it’s dark") : String(localized: "in daylight") }

    /// "Runs at 6 AM to 9 PM, now 8 AM to 9 PM", with the sun it follows where it does.
    static func newHours(_ automation: SuggestionFacts.Automation, _ hours: SuggestionHours?, _ vocabulary: AutomationVocabulary) -> String {
        let sun = automation.draft.conditions.compactMap { if case .dark(let dark) = $0 { self.dark(dark) } else { nil } }
        if case .sun = automation.draft.start {
            // At sunset whatever its hours are: they only say which days that's allowed.
            func runs(_ hours: SuggestionHours?) -> String {
                ([start(automation.draft.start, vocabulary)] + (hours.map { [String(localized: "from \(self.hours($0))")] } ?? []) + sun).joined(separator: ", ")
            }
            return String(localized: "Runs \(runs(hours)); now \(runs(automation.hours))")
        }
        func runs(_ hours: SuggestionHours?) -> String { ([self.hours(hours)] + sun).joined(separator: ", ") }
        return sun.isEmpty ? String(localized: "Runs at \(runs(hours)), now \(runs(automation.hours))")
            : String(localized: "Runs at \(runs(hours)); now \(runs(automation.hours))")
    }

    static func start(_ start: AutomationDraft.Start, _ vocabulary: AutomationVocabulary) -> String {
        switch start {
        case .time(let time): String(localized: "at \(self.time(time))")
        case .sun(let sun, let offset):
            switch (sun, offset) {
            case (.sunrise, 0): String(localized: "at sunrise")
            case (.sunset, 0): String(localized: "at sunset")
            case (.sunrise, _): offset < 0 ? String(localized: "\(-offset) min before sunrise") : String(localized: "\(offset) min after sunrise")
            case (.sunset, _): offset < 0 ? String(localized: "\(-offset) min before sunset") : String(localized: "\(offset) min after sunset")
            }
        case .presence, .reading, .button, .power, .lastPersonLeaves: String(localized: "when \(AutomationText.start(start, vocabulary))")
        case .unknown(let kind):
            kind.isEmpty ? String(localized: "when something this app can’t show starts it") : String(localized: "when started by \(kind)")
        }
    }

    private static func title(_ start: AutomationDraft.Start) -> String? {
        switch start {
        case .presence(_, true, _): String(localized: "When Someone Comes In")
        case .presence(_, false, _): String(localized: "When Empty")
        case .time(let time): String(localized: "at \(self.time(time))")
        case .sun(.sunrise, _): String(localized: "Around Sunrise")
        case .sun(.sunset, _): String(localized: "Around Sunset")
        case .lastPersonLeaves: String(localized: "When Everyone Leaves")
        case .reading, .button, .power, .unknown: nil
        }
    }

    /// The card's one change (T0d), for the lights that are included (T3b), short and plain, in
    /// title case: "Turn Off Night Light When Vacant". The one title there is, on the card, its row,
    /// the results, Home Usage and Copy.
    static func title(_ plan: SuggestionPlan) -> String {
        let name = list(plan.lights.map(\.name))
        func turn(_ on: Bool, _ rest: String) -> String {
            on ? String(localized: "Turn On \(name) \(rest)") : String(localized: "Turn Off \(name) \(rest)")
        }
        func title(_ start: AutomationDraft.Start) -> String? {
            // As the room's cards say it (F3n, O7). A new automation's name in Apple Home stays as it was.
            switch start {
            case .presence(_, true, _): String(localized: "When Occupied")
            case .presence(_, false, _): String(localized: "When Vacant")
            default: Self.title(start)
            }
        }
        // What it does to the light says more than an automation's hours.
        if let change = plan.changes.first(where: { !$0.settings.isEmpty && !$0.isScene }) {
            let on = change.settings.contains { $0.on }
            switch change {
            case .new(let start, let hours, _):
                let title = title(start).map { turn(on, $0) } ?? turn(on, String(localized: "Automatically"))
                return plan.twin > 0 ? String(localized: "\(title), \(self.hours(hours))") : title
            case .add(let id, _):
                let automation = plan.automation(id)
                return automation.flatMap { title($0.draft.start) }.map { turn(on, $0) }
                    ?? turn(on, String(localized: "with \(automation?.name ?? "")"))
            case .hours, .turnOn, .scene: break
            }
        }
        if case .hours(let id, let hours)? = plan.changes.first(where: { if case .hours = $0 { true } else { false } }), let automation = plan.automation(id) {
            // It may turn one of the lights on and another off.
            let ways = Set(plan.facts.compactMap { $0.step(automation.draft.steps)?.turnsOn }), on = ways.contains(true)
            guard let before = automation.hours, let hours else { return String(localized: "Run \(automation.name) at \(hours == nil ? String(localized: "Any Hour") : self.hours(hours))") }
            let added = ways.count == 1 ? hours.minutes.subtracting(before.minutes) : []
            if !added.isEmpty, before.to == hours.to { return turn(on, String(localized: "Before \(time(before.from))")) }
            if !added.isEmpty, before.from == hours.from { return turn(on, String(localized: "After \(time(before.to))")) }
            return String(localized: "Change When \(automation.name) Runs")
        }
        if case .scene(let id, _)? = plan.changes.first(where: \.isScene) { return String(localized: "Add \(name) to \(plan.scene(id)?.name ?? "")") }
        return String(localized: "Turn On the \(plan.automation(plan.changes.first?.automationID)?.name ?? "") Automation")
    }

    /// What a new automation is called, on the card and in the home: "Night Light Off When Empty".
    /// Letters, numbers, spaces and apostrophes only, which is all HomeKit takes in a name.
    static func newName(_ plan: SuggestionPlan, _ start: AutomationDraft.Start, _ settings: [SuggestionChange.Setting]) -> String {
        let names = plan.lights.map(\.name), lights = names.count > 2 ? String(localized: "\(names.count) Lights") : list(names)
        let on = settings.contains { $0.on }
        var when = title(start)
        if case .time = start { when = when.map { String($0.map { $0.isLetter || $0.isNumber ? $0 : " " }) } }
        let name = [String(localized: on ? "\(lights) On" : "\(lights) Off"), when].compactMap(\.self).joined(separator: " ")
        // The card says their hours; the name stays as it is when those are tweaked. Numbered past
        // the ones the home had at the run, which HomeKit wouldn't take again.
        let taken = Set(plan.facts.flatMap(\.takenNames).map { $0.lowercased() })
        var number = 0, free = 0
        while free < max(plan.twin, 1) {
            number += 1
            if !taken.contains((number > 1 ? "\(name) \(number)" : name).lowercased()) { free += 1 }
        }
        return number > 1 ? "\(name) \(number)" : name
    }

    // MARK: Why (T0b)

    /// Why the light should go off, or the hours change: from the facts as the run had them, in one
    /// or two sentences, and only about this card's change.
    static func why(_ plan: SuggestionPlan) -> [String] {
        (missed(plan).map { [$0] } ?? [use(plan)]) + (plan.notes.isEmpty ? [cause(plan)].compactMap(\.self) : plan.notes)
    }

    /// "It was on in the empty room for 16 h 20 min, in 48 h of recording."
    private static func use(_ plan: SuggestionPlan) -> String {
        let recorded = plan.facts.map(\.use.recorded), least = UsageText.duration(recorded.min() ?? 0), most = UsageText.duration(recorded.max() ?? 0)
        let span = least == most ? most : String(localized: "\(least) to \(most)")
        let on = plan.facts.filter { $0.use.empty.total > 0 }
        guard !on.isEmpty else {
            return plan.lights.count == 1 ? String(localized: "It wasn’t on in the empty room in \(span) of recording.")
                : String(localized: "They weren’t on in the empty room in \(span) of recording.")
        }
        guard plan.lights.count > 1 else {
            return String(localized: "It was on in the empty room for \(UsageText.duration(on[0].use.empty.total)), in \(span) of recording.")
        }
        let each = list(on.map { String(localized: "\($0.light.name) for \(UsageText.duration($0.use.empty.total))") })
        return String(localized: "On in the empty room: \(each), in \(span) of recording.")
    }

    /// For longer hours, or a new automation at the hours another misses: how often it was left on
    /// then, a trip out once however many of the lights were on (F3b, R11). Nil for anything else.
    private static func missed(_ plan: SuggestionPlan) -> String? {
        for change in plan.changes {
            let source: SuggestionFacts.Automation?, new: SuggestionHours?
            switch change {
            case .hours(let id, let hours):
                (source, new) = (plan.automation(id), hours)
            case .new(_, let hours?, _): (source, new) = (filled(plan), hours)
            case .new, .add, .turnOn, .scene: continue
            }
            guard let source, let now = source.hours else { continue }
            // Every trip it would have fixed, each once, as the cause counts them; the bar only
            // leaves out the short ones (F3b, R10, R11).
            let left = plan.fixes.all, seconds = left.reduce(0) { $0 + $1.count }
            guard !left.isEmpty else { continue }
            let times = plan.lights.count == 1 ? String(localized: "It was left on \(UsageText.times(left.count))")
                : String(localized: "They were left on \(UsageText.times(left.count))")
            let when = switch (new?.to == now.from || new?.to == now.to, new?.from == now.to || new?.from == now.from) {
            case (true, false): String(localized: "before \(source.name) starts at \(time(now.from))")
            case (false, true): String(localized: "after \(source.name) ends at \(time(now.to))")
            default: String(localized: "outside \(source.name)’s hours")
            }
            return String(localized: "\(times) \(when), for \(UsageText.duration(seconds)) in all.")
        }
        return nil
    }

    /// The automation a new one fills in for: it turns the light off as the room empties too, but
    /// at other hours, or it's the one whose hours couldn't change for this (R11).
    static func filled(_ plan: SuggestionPlan) -> SuggestionFacts.Automation? {
        guard case .new(_, let hours?, let settings)? = plan.changes.first, !settings.isEmpty, settings.allSatisfy({ !$0.on }) else { return nil }
        if let fills = plan.automation(plan.fills) { return fills }
        let others = plan.facts.flatMap(\.cause.offs).filter { $0.hours?.minutes.isDisjoint(with: hours.minutes) == true }
        return others.first { $0.hours?.from == hours.to || $0.hours?.to == hours.from } ?? others.first
    }

    /// Whether anything turns it off when the room empties (R4), as the run found it.
    private static func cause(_ plan: SuggestionPlan) -> String? {
        let it = plan.lights.count == 1 ? String(localized: "it") : String(localized: "them")
        if case .turnOn(let id)? = plan.changes.first(where: { if case .turnOn = $0 { true } else { false } }), let automation = plan.automation(id) {
            return String(localized: "\(automation.name) is turned off.")
        }
        let offs = plan.facts.flatMap(\.cause.offs)
        if let off = filled(plan) ?? offs.first {
            return off.hours.map { String(localized: "\(off.name) turns \(it) off then, but only from \(hours($0)).") }
                ?? (off.draft.conditions.isEmpty && off.limits.isEmpty ? String(localized: "\(off.name) turns \(it) off when the room empties.")
                    : String(localized: "\(off.name) turns \(it) off then, but only when its conditions hold."))
        }
        return isAllRead(plan) ? String(localized: "No automation turns \(it) off then.")
            : String(localized: "No automation this app can read turns \(it) off then.")
    }

    private static func isAllRead(_ plan: SuggestionPlan) -> Bool {
        plan.facts.allSatisfy { facts in (facts.automations + facts.runners + facts.unread).allSatisfy { !$0.isInUse || $0.isWhole } }
    }

    /// Why the light should come on again (T0b), and what its off card did since (T0c). `offs`:
    /// what changes on the cards that turn it off.
    static func whyOn(_ plan: SuggestionPlan, offs: [Suggestion.Change]) -> [String] {
        let isOne = plan.lights.count == 1
        let these = isOne ? String(localized: "this light") : String(localized: "these lights")
        // The run found nothing that turns it off, so whatever does now is its off card's.
        let now = plan.lights.compactMap { plan.turnsOffNow($0) }
        func unique(_ names: [String]) -> [String] { names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        if now.count == plan.lights.count {
            let names = unique(now), it = isOne ? String(localized: "it") : String(localized: "them")
            let nothing = isAllRead(plan) ? String(localized: "nothing turns \(it) back on") : String(localized: "nothing this app can read turns \(it) back on")
            return [names.count == 1 ? String(localized: "\(names[0]) now turns \(these) off, and \(nothing).")
                : String(localized: "\(list(names)) now turn \(these) off, and \(nothing).")]
        }
        var lines = [isAllRead(plan) ? String(localized: "Nothing turns \(these) on today.")
            : String(localized: "Nothing this app can read turns \(these) on today.")]
        let names = unique(offs.map { $0.tag == .new ? String(localized: "the new automation") : $0.name })
        if !names.isEmpty {
            let all = list(names)
            let back = switch (names.count == 1, isOne) {
            case (true, true): String(localized: "If \(all) starts turning it off, this brings it back.")
            case (true, false): String(localized: "If \(all) starts turning them off, this brings them back.")
            case (false, true): String(localized: "If \(all) start turning it off, this brings it back.")
            case (false, false): String(localized: "If \(all) start turning them off, this brings them back.")
            }
            lines.append(back)
        }
        return lines
    }

    /// The off card's sentence about its on card, while that's open (T0c).
    static func hasPartner(_ on: Suggestion.Change?, lights: Int) -> String {
        let it = lights == 1 ? String(localized: "it") : String(localized: "them")
        guard let on, on.tag == nil else { return String(localized: "There’s also a suggestion to turn \(it) back on.") }
        return String(localized: "\(on.name) has a suggestion to turn \(it) back on.")
    }

    // MARK: The change

    /// What changes, line by line. `included`: the lights that aren't left out (T1); nil for all.
    static func changes(_ plan: SuggestionPlan, included: Set<String>? = nil) -> [Suggestion.Change] {
        typealias Mark = Suggestion.Change.Mark
        var changes: [Suggestion.Change] = []
        func add(_ name: String, _ tag: Suggestion.Change.Tag?, _ lines: [(text: String, mark: Mark?)]) {
            let index = changes.firstIndex { $0.name == name && $0.tag == tag } ?? {
                changes.append(.init(name: name, tag: tag, lines: []))
                return changes.count - 1
            }()
            for line in lines {
                if var mark = line.mark {
                    mark.line = changes[index].lines.count
                    changes[index].marks.append(mark)
                }
                changes[index].lines.append(line.text)
            }
        }
        func hourMark(_ hours: SuggestionHours?) -> Mark? { hours.map { Mark(line: 0, chip: .hours($0), chipText: self.hours($0)) } }
        func lines(_ settings: [SuggestionChange.Setting]) -> [(text: String, mark: Mark?)] {
            settings.compactMap { setting in
                guard let name = plan.light(setting.light)?.name else { return nil }
                var mark = Mark(line: 0, light: setting.light, isIncluded: included?.contains(setting.light) ?? true)
                guard setting.on else { return (String(localized: "\(name) off"), mark) }
                guard let level = setting.level else { return (String(localized: "\(name) on"), mark) }
                mark.chip = .level(level)
                mark.chipText = String(localized: "on at \(level)%")
                return (String(localized: "\(name) on at \(level)%"), mark)
            }
        }
        // Named for the lights that would be in it.
        var named = plan
        if let included, !included.isEmpty { named.facts = plan.facts.filter { included.contains($0.light.id) } }
        for change in plan.changes {
            switch change {
            case .add(let id, let settings): add(plan.automation(id)?.name ?? "", nil, lines(settings))
            case .hours(let id, let hours):
                guard let automation = plan.automation(id) else { continue }
                add(automation.name, nil, [(newHours(automation, hours, plan.vocabulary), hourMark(hours))])
            case .turnOn(let id): add(plan.automation(id)?.name ?? "", nil, [(String(localized: "Turned on"), nil)])
            case .new(let start, let hours, let settings):
                let when = sentence(self.start(start, plan.vocabulary)) + (hours.map { ", " + self.hours($0) } ?? "")
                add(newName(named, start, settings), .new, [(when, hourMark(hours))] + lines(settings))
            case .scene(let id, let settings): add(plan.scene(id)?.name ?? "", .scene, lines(settings))
            }
        }
        return changes
    }

    private static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// The hours of each automation it changes that can start at any time of day; one that starts
    /// at a set time has none.
    /// The lines under the strip (T0b): this card's own automation, and for a new one the one
    /// whose hours it fills in for, so the gap shows. `filling`: that one, as the run suggested it,
    /// so it stays put while the new one's hours are tweaked.
    static func bars(_ plan: SuggestionPlan, filling: SuggestionFacts.Automation?) -> [Suggestion.Bar] {
        var bars: [Suggestion.Bar] = []
        func add(_ label: String, _ hours: SuggestionHours?, isNew: Bool) {
            let pieces: [Range<Int>] = if let hours {
                hours.from < hours.to ? [hours.from.minutes..<hours.to.minutes] : [0..<hours.to.minutes, hours.from.minutes..<1440].filter { !$0.isEmpty }
            } else { [0..<1440] }
            guard !bars.contains(where: { $0.label == label }) else { return }
            bars.append(.init(label: label, pieces: pieces, isNew: isNew, spoken: self.hours(hours)))
        }
        func hasHours(_ start: AutomationDraft.Start, _ conditions: [AutomationDraft.Condition]) -> Bool {
            if conditions.contains(where: { if case .dark = $0 { true } else { false } }) { return false }
            return switch start {
            case .presence, .reading, .button: true
            case .time, .sun, .power, .lastPersonLeaves, .unknown: false
            }
        }
        for change in plan.changes {
            if case .new(let start, let hours, let settings) = change {
                guard hasHours(start, []) else { continue }
                add(String(localized: "\(newName(plan, start, settings)) would run"), hours, isNew: true)
                if let filled = filling.map({ plan.automation($0.id) ?? $0 }), hasHours(filled.draft.start, filled.draft.conditions) {
                    add(String(localized: "\(filled.name) runs"), filled.hours, isNew: false)
                }
            } else if let automation = plan.automation(change.automationID), hasHours(automation.draft.start, automation.draft.conditions) {
                add(String(localized: "\(automation.name) runs"), automation.hours, isNew: false)
                if case .hours(_, let hours) = change { add(String(localized: "\(automation.name) would run"), hours, isNew: true) }
            }
        }
        return bars
    }
}
