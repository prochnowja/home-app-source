import Foundation

// F3i - A Break as Two Automations: an automation with a break is two in HomeKit, one until the break and
// one after it, which run the same scene (Z3). Here is how they're named, read back together (Z5, Z6) and
// split again. The rest of the app sees one automation with a break. Pure; `HomeKitStore` reads and writes them.

/// How an automation's breaks are kept in HomeKit: those that divide it into automations of their own, by the
/// break's ID, with the label the later one's name has. Any other is a second window in its conditions (F3f, X1).
nonisolated struct BreakForm: Codable, Equatable, Hashable, Sendable {
    var labels: [String: String] = [:]

    /// One automation, whatever breaks it has.
    static let one = BreakForm()
    var ids: Set<String> { Set(labels.keys) }

    /// How `new` is kept once it's saved. `asked` says so; else it stays as it was, unless its hours or its
    /// breaks change: then every break that can be is an automation of its own (Z10).
    /// `old`: as it is, nil for a new one. `canPair`: its actions are in a scene that two can run. `divides`: it's
    /// in a bedroom with a timeline; anywhere else nothing more is divided than there is.
    static func saving(_ new: AutomationDraft, over old: AutomationDraft?, now: BreakForm, asked: BreakForm?, canPair: Bool, divides: Bool, label: (String) -> String?) -> BreakForm {
        guard canPair, !new.isTimer else { return .one }
        func times(_ draft: AutomationDraft) -> [AutomationDraft.Condition] { draft.conditions.filter { $0.isHours || $0.isBreak } }
        func isSame(_ a: [AutomationDraft.Condition], _ b: [AutomationDraft.Condition]) -> Bool { a.count == b.count && a.allSatisfy(b.contains) }
        let can = Set(BreakSplit(new.conditions).gaps.map(\.id)), form: BreakForm
        if let asked { form = asked } else if !divides { form = now } else if let old, isSame(times(old), times(new)) { form = now } else {
            form = BreakForm(labels: Dictionary(can.map { ($0, now.labels[$0] ?? label($0) ?? BreakNames.plain) }) { first, _ in first })
        }
        return BreakForm(labels: form.labels.filter { can.contains($0.key) })
    }
}

/// An automation's hours divided by its breaks.
nonisolated struct BreakSplit: Equatable, Sendable {
    struct Gap: Hashable, Sendable {
        var from: TimeOfDay
        var to: TimeOfDay
        /// As `StandardBreak.id`.
        var id: String { "\(from.minutes)-\(to.minutes)" }
        var condition: AutomationDraft.Condition { .outside(from, to) }
    }

    /// Before the first break, between them and after the last. One when nothing divides it: its hours, nil for any.
    private(set) var windows: [SuggestionHours?]
    /// The breaks between those, in the same order.
    private(set) var gaps: [Gap] = []
    /// The ones that aren't inside its hours, or are asked to stay: each part keeps them as they are.
    private(set) var kept: [Gap] = []

    init(_ conditions: [AutomationDraft.Condition], dividing: (String) -> Bool = { _ in true }) {
        let hours = conditions.filter(\.isHours), whole = SuggestionHours(conditions)
        let breaks = conditions.compactMap { if case .outside(let from, let to) = $0 { Gap(from: from, to: to) } else { nil } }
        windows = [whole]
        // Two sets of hours, or hours that end as they start, aren't this app's to divide.
        guard hours.count <= 1, whole?.isValid != false else {
            kept = breaks
            return
        }
        let start = whole?.from.minutes ?? 0, length = whole.map { ($0.to.minutes - $0.from.minutes + 1440) % 1440 } ?? 1440
        func place(_ gap: Gap) -> Int { (gap.from.minutes - start + 1440) % 1440 }
        func time(_ place: Int) -> TimeOfDay { StandardBreak.time((start + place) % 1440) }
        var parts: [SuggestionHours] = [], from = 0
        for gap in breaks.sorted(by: { place($0) < place($1) }) {
            let begins = place(gap), ends = begins + gap.to.minutes - gap.from.minutes
            guard gap.from.isValid, gap.to.isValid, gap.from < gap.to, dividing(gap.id), begins > from, ends < length else {
                kept.append(gap)
                continue
            }
            parts.append(SuggestionHours(from: time(from), to: time(begins)))
            gaps.append(gap)
            from = ends
        }
        if !gaps.isEmpty { windows = parts + [SuggestionHours(from: time(from), to: time(length))] }
    }

    /// The automation's draft as each part has it, the first's first.
    func parts(of draft: AutomationDraft) -> [AutomationDraft] {
        guard windows.count > 1 else { return [draft] }
        let others = draft.conditions.filter { !$0.isHours && !$0.isBreak }
        return windows.map { window in
            var part = draft
            part.conditions = (window.map { [.between($0.from, $0.to)] } ?? []) + others + kept.map(\.condition)
            return part
        }
    }

    /// Which of the parts there are takes each of these windows: the first the first, a later one the one that
    /// starts or ends with it, then any that's left. Nil for one to be made.
    static func matching(_ windows: [SuggestionHours?], to now: [SuggestionHours?]) -> [Int?] {
        var result: [Int?] = windows.indices.map { $0 == 0 && !now.isEmpty ? 0 : nil }
        var free = Array(now.indices.dropFirst())
        for fits in [{ $0?.from == $1?.from }, { $0?.to == $1?.to }, { _, _ in true }] as [(SuggestionHours?, SuggestionHours?) -> Bool] {
            for index in windows.indices.dropFirst() where result[index] == nil {
                guard let found = free.first(where: { fits(now[$0], windows[index]) }) else { continue }
                result[index] = found
                free.removeAll { $0 == found }
            }
        }
        return result
    }
}

/// An automation's Only If as it's shown (F3.18): a time for each stretch it runs where a break divides its
/// hours, in place of the hours and the break, then its other conditions.
nonisolated struct OnlyIf: Equatable, Sendable {
    /// In the order of its day; none where nothing divides it.
    let stretches: [SuggestionHours]
    /// The breaks between those.
    let gaps: [BreakSplit.Gap]
    /// The conditions shown as they are, by their place: all of them where nothing divides it, a break that doesn't too.
    let others: [Int]
    private let count: Int
    private let rest: [AutomationDraft.Condition]

    init(_ conditions: [AutomationDraft.Condition]) {
        let split = BreakSplit(conditions), breaks = split.gaps.map(\.condition)
        gaps = split.gaps
        stretches = breaks.isEmpty ? [] : split.windows.compactMap(\.self)
        others = conditions.indices.filter { breaks.isEmpty || !conditions[$0].isHours && !breaks.contains(conditions[$0]) }
        count = conditions.count
        rest = conditions.filter { !$0.isHours }
    }

    /// Whether only its hours' times are different in these: what's open to change them can stay open.
    func fits(_ conditions: [AutomationDraft.Condition]) -> Bool { conditions.count == count && conditions.filter { !$0.isHours } == rest }

    /// A stretch, with the day's own start and end as they are in these conditions now.
    func hours(_ index: Int, in conditions: [AutomationDraft.Condition]) -> SuggestionHours {
        var hours = stretches[index]
        guard let day = SuggestionHours(conditions) else { return hours }
        if index == 0 { hours.from = day.from }
        if index == stretches.count - 1 { hours.to = day.to }
        return hours
    }

    /// Whether a stretch starts or ends with the day's own hours, which can be changed there. Any other time is a
    /// break's edge, or midnight where it has no hours.
    func changesStart(_ index: Int, in conditions: [AutomationDraft.Condition]) -> Bool { index == 0 && conditions.contains(where: \.isHours) }
    func changesEnd(_ index: Int, in conditions: [AutomationDraft.Condition]) -> Bool { index == stretches.count - 1 && conditions.contains(where: \.isHours) }

    /// These conditions with the day's own hours changed.
    static func setting(from: TimeOfDay? = nil, to: TimeOfDay? = nil, in conditions: [AutomationDraft.Condition]) -> [AutomationDraft.Condition] {
        conditions.map { if case .between(let start, let end) = $0 { .between(from ?? start, to ?? end) } else { $0 } }
    }

    /// What can be taken away at a stretch, and what's taken: the hours where they start or end, and each break
    /// beside it. Never one with the other.
    struct Removal: Hashable, Sendable {
        var text: String
        var condition: AutomationDraft.Condition

        static func == (a: Self, b: Self) -> Bool { a.text == b.text && a.condition == b.condition }
        func hash(into hasher: inout Hasher) { hasher.combine(text) }
        func applied(to conditions: [AutomationDraft.Condition]) -> [AutomationDraft.Condition] { conditions.filter { $0 != condition } }
    }

    func removals(_ index: Int, in conditions: [AutomationDraft.Condition]) -> [Removal] {
        var removals: [Removal] = []
        if changesStart(index, in: conditions) || changesEnd(index, in: conditions), let day = SuggestionHours(conditions) {
            removals.append(.init(text: String(localized: "Remove Hours, \(SuggestionText.hours(day))"), condition: .between(day.from, day.to)))
        }
        return removals + [index - 1, index].filter(gaps.indices.contains).map { gaps[$0] }.map { gap in
            .init(text: String(localized: "Remove Break, \(SuggestionText.hours(SuggestionHours(from: gap.from, to: gap.to)))"), condition: gap.condition)
        }
    }
}

/// What a later part is called: "<the first's name>, After <label>" (Z3). The same rule names it and knows it
/// again, so it goes by nothing that only this device has.
nonisolated enum BreakNames {
    static let joint = ", After "
    /// HomeKit's longest name, and how much of it a label always gets.
    static let longest = 64, labelRoom = 24
    static let tries = 5
    /// For a label with nothing in it HomeKit takes, such as only emoji. Never translated: every device reads it.
    static let plain = "Break"

    /// A label as HomeKit takes it in a name: letters, digits, spaces, apostrophes and hyphens, with a letter or
    /// a digit at both ends. Without commas it can't look like a name's own ", After ".
    static func label(_ text: String) -> String {
        var kept = ""
        for character in text.precomposedStringWithCanonicalMapping {
            if ["'", "’", "‘"].contains(character) { kept += "'" } else if character == "-" || isPlain(character) { kept.append(character) } else { kept += " " }
        }
        let words = kept.split(separator: " ").joined(separator: " ")
        return trimmed(words).isEmpty ? plain : trimmed(words)
    }

    /// The later part's name. The first's is shortened when the two are too long together.
    static func name(_ first: String, _ text: String) -> String {
        let label = fitted(self.label(text), room(first))
        return fitted(first, longest - joint.utf16.count - label.utf16.count) + joint + label
    }

    /// That name, then with " 2" to " 5" after the label, but for any the home has something like already.
    static func candidates(_ first: String, _ text: String, taken: [String]) -> [String] {
        let used = Set(taken.map(SceneNames.key)), label = label(text)
        let all = [name(first, label)] + (2...(tries + 20)).map { number in
            let end = " \(number)"
            return name(first, fitted(label, room(first) - end.utf16.count) + end)
        }
        return Array(all.filter { !used.contains(SceneNames.key($0)) }.prefix(tries))
    }

    /// The label in a later part's name; nil for any other name.
    static func label(in name: String) -> String? {
        guard let joint = name.range(of: joint, options: .backwards), joint.lowerBound > name.startIndex, joint.upperBound < name.endIndex else { return nil }
        return String(name[joint.upperBound...])
    }

    /// Another automation has the name of a part of this one, so a break can't make it two.
    struct InTheWay: LocalizedError, Equatable {
        var name: String
        var errorDescription: String? {
            String(localized: "\(name) is in the way: it’s named as a part of this one, but isn’t. Rename or delete it in the Home app, then try again.")
        }
    }

    /// Whether `name` is what this app calls a later part of `first`.
    static func isLater(_ name: String, of first: String) -> Bool {
        label(in: name).map { self.name(first, $0) == name } ?? false
    }

    /// A short name leaves its label more room.
    private static func room(_ first: String) -> Int { max(labelRoom, longest - joint.utf16.count - first.utf16.count) }

    private static func isPlain(_ character: Character) -> Bool {
        character.unicodeScalars.enumerated().allSatisfy { index, scalar in
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
            case .nonspacingMark, .spacingMark: index > 0 && !scalar.properties.isVariationSelector
            default: false
            }
        }
    }

    private static func trimmed(_ text: String) -> String {
        guard let first = text.firstIndex(where: isPlain), let last = text.lastIndex(where: isPlain) else { return "" }
        return String(text[first...last])
    }

    /// As much of it as fits, in the units HomeKit's strings are counted in, ending in a letter or a digit.
    private static func fitted(_ text: String, _ length: Int) -> String {
        guard text.utf16.count > length else { return text }
        var kept = ""
        for character in text {
            guard kept.utf16.count + String(character).utf16.count <= length else { break }
            kept.append(character)
        }
        while let last = kept.last, !isPlain(last) { kept.removeLast() }
        return kept
    }
}

/// The home's automations with each divided one put back together (Z5). What doesn't match on everything
/// stays as separate automations.
nonisolated struct BreakPairs: Equatable, Sendable {
    /// One of the home's automations, read with all the home's devices: a start in another room has to be told
    /// from another one.
    struct Trigger: Equatable, Sendable {
        var id: String
        var name: String
        /// It starts by events and not by a timer, which can't have conditions.
        var isEvent = true
        var plan: TriggerPlan
        var scenes: [String]
        /// None of them is one of Apple Home's own kinds, or an automation's own actions.
        var hasPlainScenes = true
    }

    /// An automation and the ones after its breaks.
    struct Group: Equatable, Sendable {
        /// The first's first: that's the one the rest of the app knows it by.
        var ids: [String]
        /// All of it; nil for any hour.
        var hours: SuggestionHours?
        var windows: [SuggestionHours]
        /// The breaks between the parts, and those that every part leaves out besides.
        var gaps: [BreakSplit.Gap]
        var kept: [BreakSplit.Gap]
        var form: BreakForm

        var first: String { ids[0] }
        var laters: ArraySlice<String> { ids.dropFirst() }

        /// The first's draft as the whole automation's.
        func whole(_ draft: AutomationDraft) -> AutomationDraft {
            var whole = draft
            whole.conditions = (hours.map { [.between($0.from, $0.to)] } ?? []) + draft.conditions.filter { !$0.isHours && !$0.isBreak } + (gaps + kept).map(\.condition)
            return whole
        }
    }

    /// What `HomeKitStore.canonical` writes for something it can't tell from others like it.
    static let unread = "unread("

    /// By the first's ID.
    private(set) var groups: [String: Group] = [:]
    /// The first of each later part.
    private(set) var firsts: [String: String] = [:]

    init() {}

    /// `value` reads one, which is only asked for those whose names say they belong together.
    init(_ names: [(id: String, name: String)], value: (String) -> Trigger?) {
        var claims: [String: [String]] = [:]
        for later in names where later.name.contains(BreakNames.joint) {
            let found = names.filter { $0.id != later.id && BreakNames.isLater(later.name, of: $0.name) }.map(\.id)
            if !found.isEmpty { claims[later.id] = found }
        }
        guard !claims.isEmpty else { return }
        let read = Dictionary(Set(claims.keys).union(claims.values.joined()).compactMap { id in value(id).map { (id, $0) } }) { first, _ in first }
        // Names cut short can say two firsts; then the scene says which.
        for (later, found) in claims where found.count > 1 {
            var same = found.filter { read[$0] != nil && read[$0]?.scenes == read[later]?.scenes }
            // Two that share a scene start differently (F3o).
            if same.count > 1 { same = same.filter { read[$0]?.plan.events == read[later]?.plan.events } }
            if same.count == 1 { claims[later] = same }
        }
        func depth(_ name: String) -> Int { name.components(separatedBy: BreakNames.joint).count }
        for first in names.enumerated().sorted(by: { (depth($0.element.name), $0.offset) < (depth($1.element.name), $1.offset) }).map(\.element) where firsts[first.id] == nil {
            let laters = names.filter { claims[$0.id]?.contains(first.id) == true }
            guard !laters.isEmpty, laters.allSatisfy({ firsts[$0.id] == nil && groups[$0.id] == nil && claims[$0.id]?.count == 1 }),
                  let head = read[first.id], let group = Self.group(head, laters.compactMap { read[$0.id] }), group.ids.count == laters.count + 1 else { continue }
            groups[first.id] = group
            for later in group.laters { firsts[later] = first.id }
        }
    }

    func isLater(_ id: String) -> Bool { firsts[id] != nil }
    /// The ID the rest of the app knows it by.
    func first(of id: String) -> String { firsts[id] ?? id }
    /// Every automation HomeKit has for this one.
    func ids(of id: String) -> [String] { groups[first(of: id)]?.ids ?? [id] }
    /// Another automation that `name`'s breaks can't be told from: named as one of its parts, and part of nothing
    /// (Z5). Perhaps left by a save that didn't finish. `others`: without its own parts.
    func inTheWay(of name: String, among others: [(id: String, name: String)]) -> String? {
        others.first { first(of: $0.id) == $0.id && BreakNames.isLater($0.name, of: name) }?.name
    }
    func form(of id: String) -> BreakForm { groups[first(of: id)]?.form ?? .one }

    /// Each once: the later parts left out.
    func once<Value>(_ all: [Value], _ id: (Value) -> String) -> [Value] { firsts.isEmpty ? all : all.filter { !isLater(id($0)) } }

    // MARK: Whether they belong together

    /// When one part runs: its hours, and the breaks that are still in its conditions.
    private struct When {
        var hours: SuggestionHours
        var kept: Set<BreakSplit.Gap>
        /// The rest of what has to hold, without its place.
        var others: [String]
    }

    private static func when(_ plan: TriggerPlan) -> When? {
        let windows = AutomationBreaks.reading(plan.predicates.compactMap { if case .between(let from, let to) = $0 { .between(from, to) } else { nil } })
        guard windows.count(where: \.isHours) == 1, let hours = SuggestionHours(windows), hours.isValid, let others = meaning(plan.predicates) else { return nil }
        return When(hours: hours, kept: Set(windows.compactMap { if case .outside(let from, let to) = $0 { .init(from: from, to: to) } else { nil } }), others: others)
    }

    /// Everything but the hours, by what it says; nil when some of it can't be told from others like it.
    static func meaning(_ predicates: [TriggerPlan.Predicate]) -> [String]? {
        var all: [String] = []
        for predicate in predicates {
            switch predicate {
            case .between: continue
            case .preserved(_, let fingerprint):
                guard !fingerprint.contains(unread) else { return nil }
                all.append("kept \(fingerprint)")
            default: all.append("\(predicate)")
            }
        }
        return all.sorted()
    }

    private static func days(_ plan: TriggerPlan) -> Set<Int> { plan.weekdays.map(Set.init) ?? Set(1...7) }

    private static func group(_ first: Trigger, _ laters: [Trigger]) -> Group? {
        let all = [first] + laters, times = all.compactMap { when($0.plan) }
        guard times.count == all.count, all.allSatisfy({ one in
            one.isEvent && one.hasPlainScenes && !one.scenes.isEmpty && one.scenes.sorted() == first.scenes.sorted()
                && one.plan.unsupported.isEmpty && !one.plan.hasUnreadStart && !one.plan.events.isEmpty
                && one.plan.events == first.plan.events && one.plan.endEvents == first.plan.endEvents && days(one.plan) == days(first.plan)
        }), times.allSatisfy({ $0.kept == times[0].kept && $0.others == times[0].others }) else { return nil }

        // In the order of the day from where the first starts, with a break between neighbors.
        let start = times[0].hours.from.minutes
        func place(_ time: TimeOfDay) -> Int { (time.minutes - start + 1440) % 1440 }
        let order = [0] + times.indices.dropFirst().sorted { place(times[$0].hours.from) < place(times[$1].hours.from) }
        var gaps: [BreakSplit.Gap] = [], labels: [String: String] = [:], end = place(times[0].hours.to)
        for (before, after) in zip(order, order.dropFirst()) {
            let gap = BreakSplit.Gap(from: times[before].hours.to, to: times[after].hours.from), from = place(gap.to), to = place(times[after].hours.to)
            // Only the last can end where the first starts, and then it's the whole day.
            guard end > 0, from > end, to > from || to == 0 && after == order.last, gap.from < gap.to else { return nil }
            gaps.append(gap)
            labels[gap.id] = BreakNames.label(in: all[after].name)
            end = to
        }
        let whole = SuggestionHours(from: times[0].hours.from, to: times[order[order.count - 1]].hours.to)
        guard end > 0 || start == 0 else { return nil }
        return Group(ids: order.map { all[$0].id }, hours: end == 0 ? nil : whole, windows: order.map { times[$0].hours }, gaps: gaps,
                     kept: times[0].kept.sorted { $0.from < $1.from }, form: BreakForm(labels: labels))
    }
}

nonisolated extension BreakPairs {
    /// `predicates` with each condition kept from Home at its place in `now`: a part's own order isn't the
    /// first's. One that isn't there stays as it is, and is refused when it's written.
    static func placed(_ predicates: [TriggerPlan.Predicate], in now: [TriggerPlan.Predicate]) -> [TriggerPlan.Predicate] {
        var free = now
        var result = predicates
        for index in result.indices {
            if let same = free.firstIndex(of: result[index]) { free.remove(at: same) }
        }
        for index in result.indices {
            guard case .preserved(_, let fingerprint) = result[index], !now.contains(result[index]),
                  let same = free.firstIndex(where: { if case .preserved(_, fingerprint) = $0 { true } else { false } }) else { continue }
            result[index] = free.remove(at: same)
        }
        return result
    }

    /// Whether two say the same, in any order.
    static func isSame(_ a: [TriggerPlan.Predicate], _ b: [TriggerPlan.Predicate]) -> Bool {
        func windows(_ all: [TriggerPlan.Predicate]) -> [String] { all.compactMap { if case .between = $0 { "\($0)" } else { nil } } }
        // The first window is the hours when all of them pass midnight, so theirs counts.
        return windows(a) == windows(b) && meaning(a) != nil && meaning(a) == meaning(b)
    }
}
