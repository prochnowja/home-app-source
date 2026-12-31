import Foundation
import Testing
@testable import HomeApp

/// A made-up home for `BreakPartsWriter` (F3i, Z7 to Z9). Each call can be refused, go through though
/// HomeKit says it didn't, or be said to work and do nothing. After each one it's looked at.
@MainActor
final class PartsHome: BreakPartsHome {
    enum Answer: CaseIterable { case refused, worksButSaysNo, saysYesButDoesnt }

    struct One: Equatable {
        var draft: AutomationDraft
        var isOn: Bool
        var hasScene = true
    }

    private(set) var all: [String: One] = [:]
    private(set) var sceneName = "Actions"
    private(set) var sceneWrites = 0
    var parts: [BreakPartsWriter.Part] = []
    var wanted: [AutomationDraft] = []
    /// All of it as asked, with how it's kept.
    var whole: AutomationDraft?
    var renamesScene = false
    /// By which call it is, from 1; `after`, for every later one.
    var answers: [Int: Answer] = [:]
    var after: (call: Int, answer: Answer)?
    private(set) var calls = 0
    var look: () -> Void = {}
    private var old: [String: One] = [:]
    private var made: [Int: String] = [:]
    /// It never reads as asked at the end.
    var isApart = false

    struct Refused: LocalizedError { var errorDescription: String? { "Not allowed" } }

    init(_ draft: AutomationDraft, _ form: BreakForm, isOn: Bool = true) {
        for trigger in BreakPairsTests.triggers(draft, form) {
            var part = AutomationMapping.draft(from: trigger.plan, triggerID: trigger.id)
            part.name = trigger.name
            all[trigger.id] = One(draft: part, isOn: isOn)
        }
        old = all
    }

    func turn(_ id: String, _ on: Bool) {
        all[id]?.isOn = on
        old = all
    }

    var pairs: BreakPairs {
        BreakPairs(all.sorted { $0.key < $1.key }.map { ($0.key, $0.value.draft.name) }) { id in
            self.all[id].map { .init(id: id, name: $0.draft.name, plan: AutomationMapping.plan(for: $0.draft), scenes: $0.hasScene ? ["scene"] : []) }
        }
    }

    /// Everything about it but the IDs of the later ones.
    var reading: [String] { all.map { id, one in "\(id == "first") \(one.draft.name) \(one.isOn) \(one.hasScene) \(one.draft.conditions.map { "\($0)" }.sorted()) \(one.draft.start) \(String(describing: one.draft.turnOffAfterMinutes))" }.sorted() + [sceneName] }

    /// Every minute at which it would run.
    var minutes: Set<Int> {
        all.values.filter { $0.isOn && $0.hasScene }.reduce(into: Set<Int>()) { $0.formUnion(Self.minutes($1.draft.conditions)) }
    }

    static func minutes(_ conditions: [AutomationDraft.Condition]) -> Set<Int> {
        conditions.reduce(SuggestionHours.minutes(conditions)) { left, condition in
            guard case .outside(let from, let to) = condition else { return left }
            return left.subtracting(AutomationChecks.minutes(from, to))
        }
    }

    private func call(_ change: () -> Void) throws {
        calls += 1
        let answer = answers[calls] ?? after.flatMap { calls >= $0.call ? $0.answer : nil }
        if answer == nil || answer == .worksButSaysNo { change() }
        look()
        if answer == .refused || answer == .worksButSaysNo { throw Refused() }
    }

    func name(of id: String) -> String? { all[id]?.draft.name }
    func isOn(_ id: String) -> Bool { all[id]?.isOn ?? false }
    func rename(_ id: String, to names: [String]) async throws { try call { all[id]?.draft.name = names[0] } }
    private func wanted(_ id: String) -> AutomationDraft? { parts.firstIndex { $0.id == id }.map { wanted[$0] } }
    func has(_ part: BreakPartsWriter.Piece, _ id: String) -> Bool {
        guard let now = all[id]?.draft, let wanted = wanted(id) else { return false }
        return switch part {
        case .start: now.start == wanted.start
        case .ends: now.turnOffAfterMinutes == wanted.turnOffAfterMinutes
        case .days: true
        case .conditions: BreakPairsTests.isSame(now.conditions, wanted.conditions)
        }
    }
    func set(_ part: BreakPartsWriter.Piece, _ id: String, back: Bool) async throws {
        guard let new = back ? old[id]?.draft : wanted(id) else { throw Refused() }
        try call {
            switch part {
            case .start: all[id]?.draft.start = new.start
            case .ends: all[id]?.draft.turnOffAfterMinutes = new.turnOffAfterMinutes
            case .days: break
            case .conditions: all[id]?.draft.conditions = new.conditions
            }
        }
    }
    func turn(_ id: String, on: Bool) async throws { try call { all[id]?.isOn = on } }
    func make(_ part: Int) async throws {
        try call {
            made[part] = "made \(part)"
            all["made \(part)"] = One(draft: wanted[part], isOn: false, hasScene: false)
        }
    }
    func giveScene(_ part: Int) async throws {
        guard let id = made[part] else { throw Refused() }
        try call { all[id]?.hasScene = true }
    }
    func made(_ part: Int) -> String? { made[part].flatMap { all[$0] == nil ? nil : $0 } }
    func remove(_ id: String) async throws { try call { all[id] = nil } }
    func now(_ id: String) -> String? { all[id] != nil ? id : all["again \(id)"] == nil ? nil : "again \(id)" }
    func addAgain(_ id: String) async throws {
        try call {
            #expect(now(id) == nil)
            all["again \(id)"] = old[id].map { One(draft: $0.draft, isOn: false, hasScene: false) }
        }
    }
    func giveSceneAgain(_ id: String) async throws { try call { all["again \(id)"]?.hasScene = true } }
    func writeScene(in journal: SaveJournal) async throws {
        guard renamesScene else { return }
        try await journal.run("rename its scene", isDone: { self.sceneName == "New" }) {
            try self.call { (self.sceneName, self.sceneWrites) = ("New", self.sceneWrites + 1) }
        } undo: { try self.call { self.sceneName = "Actions" } }
    }
    func minutes(_ id: String) -> Set<Int> { all[id].map { $0.hasScene ? BreakPartsWriter.Part.minutes(SuggestionHours($0.draft.conditions)) : [] } ?? [] }
    func isWhole() -> Bool {
        if isApart { return false }
        guard let whole else { return true }
        let ids = parts.indices.compactMap { parts[$0].id ?? made($0) }
        guard ids.count > 1 else { return all.count == 1 }
        return pairs.groups["first"].map { $0.ids == ids && BreakPairsTests.isSame($0.whole(whole).conditions, whole.conditions) } ?? false
    }

    /// Saves it as asked. Nil when it went through, else whether it's all back.
    func save(_ draft: AutomationDraft, _ form: BreakForm, enable: Bool = true) async -> Bool? {
        let split = BreakSplit(draft.conditions) { form.labels[$0] != nil }
        let ids = pairs.ids(of: "first"), there = ids.compactMap { all[$0]?.draft }, matches = BreakSplit.matching(split.windows, to: there.map { SuggestionHours($0.conditions) })
        let names = BreakPairsTests.triggers(draft, form).map(\.name)
        (whole, wanted) = (draft, split.parts(of: draft))
        for index in wanted.indices { wanted[index].name = names[index] }
        parts = wanted.enumerated().map { index, new in
            let now = matches[index].map { there[$0] }
            var part = BreakPartsWriter.Part(id: matches[index].map { ids[$0] }, names: [new.name], was: now.flatMap { SuggestionHours($0.conditions) }, hours: split.windows[index])
            if let now {
                if now.start != new.start { part.changes.insert(.start) }
                if now.turnOffAfterMinutes != new.turnOffAfterMinutes { part.changes.insert(.ends) }
                if !BreakPairsTests.isSame(now.conditions, new.conditions) { part.changes.insert(.conditions) }
            }
            return part
        }
        old = all
        let journal = SaveJournal()
        do {
            try await BreakPartsWriter(home: self, parts: parts, removed: there.indices.filter { !matches.contains($0) }.map { ids[$0] }, enable: enable, wasOn: ids.contains(where: isOn)).run(in: journal)
            return nil
        } catch {
            return await journal.rollBack()
        }
    }
}

/// F3i: the order of the writes and what's put back (Z7 to Z9).
@MainActor
struct BreakPartsWriterTests {
    typealias Condition = AutomationDraft.Condition
    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = BreakPairsTests.day, nap = BreakPairsTests.nap, rest = BreakPairsTests.rest
    nonisolated private static let napForm = BreakForm(labels: [BreakPairsTests.napID: "Nap"]), both = BreakForm(labels: [BreakPairsTests.napID: "Nap", BreakPairsTests.restID: "Rest"])

    enum Edit: CaseIterable {
        case add, addSecond, stop, stopFirstOfTwo, stopBoth, change, longer, shorter, moved, toTwo, toOne, rename, relabel, hours, start, ends, light, everything, anyHour

        /// Before and after, with how each is kept.
        var drafts: (from: AutomationDraft, AutomationDraft, BreakForm, to: BreakForm) {
            func draft(_ conditions: [Condition], _ change: (inout AutomationDraft) -> Void = { _ in }) -> AutomationDraft {
                var draft = BreakPairsTests.draft(conditions)
                change(&draft)
                return draft
            }
            let one = draft([day, nap])
            func moved(_ from: TimeOfDay, _ to: TimeOfDay) -> (from: AutomationDraft, AutomationDraft, BreakForm, to: BreakForm) {
                (one, draft([day, .outside(from, to)]), napForm, BreakForm(labels: ["\(from.minutes)-\(to.minutes)": "Nap"]))
            }
            return switch self {
            case .add: (draft([day]), one, .one, napForm)
            case .addSecond: (one, draft([day, nap, rest]), napForm, both)
            case .stop: (one, draft([day]), napForm, .one)
            case .stopFirstOfTwo: (draft([day, nap, rest]), one, both, napForm)
            case .stopBoth: (draft([day, nap, rest]), draft([day]), both, .one)
            case .change: moved(time(13), time(16))
            case .longer: moved(time(12), time(16))
            case .shorter: moved(time(13), time(14))
            case .moved: moved(time(8), time(9))
            case .toTwo: (one, one, .one, napForm)
            case .toOne: (one, one, napForm, .one)
            case .rename: (one, draft([day, nap]) { $0.name = "Lamp" }, napForm, napForm)
            case .relabel: (one, one, napForm, BreakForm(labels: [BreakPairsTests.napID: "Quiet"]))
            case .hours: (one, draft([.between(time(7), time(21)), nap]), napForm, napForm)
            case .start: (one, draft([day, nap]) { $0.start = .presence(sensorID: "other", detected: true) }, napForm, napForm)
            case .ends: (one, draft([day, nap]) { $0.turnOffAfterMinutes = 10 }, napForm, napForm)
            case .light: (one, draft([day, nap, BreakPairsTests.dark]), napForm, napForm)
            case .everything: (one, draft([.between(time(7), time(21)), rest, BreakPairsTests.dark]) { ($0.name, $0.turnOffAfterMinutes) = ("Lamp", 5) }, napForm, BreakForm(labels: [BreakPairsTests.restID: "Rest"]))
            case .anyHour: (draft([nap]), draft([nap, rest]), .one, both)
            }
        }
    }

    private func home(_ edit: Edit, isOn: Bool = true) -> PartsHome {
        let home = PartsHome(edit.drafts.from, edit.drafts.2, isOn: isOn)
        home.renamesScene = true
        return home
    }

    @Test(arguments: Edit.allCases, [true, false]) func allOfItIsWritten(_ edit: Edit, _ isOn: Bool) async {
        let (from, to, _, form) = edit.drafts, home = home(edit, isOn: isOn)
        let old = PartsHome.minutes(from.conditions), new = PartsHome.minutes(to.conditions)
        home.look = {
            guard isOn else { return #expect(home.minutes.isEmpty) }
            // No stretch goes without it, and it never runs at a time that neither has.
            #expect(home.minutes.isSuperset(of: old.intersection(new)) && home.minutes.isSubset(of: old.union(new)))
        }
        #expect(await home.save(to, form, enable: isOn) == nil)
        #expect(home.all.count == form.labels.count + 1 && home.isWhole() && home.minutes == (isOn ? new : []))
        #expect(home.all["first"]?.draft.name == to.name && home.all.values.allSatisfy { $0.isOn == isOn && $0.hasScene })
        #expect(home.all.values.allSatisfy { $0.draft.start == to.start && $0.draft.turnOffAfterMinutes == to.turnOffAfterMinutes })
        #expect(home.pairs.form(of: "first") == form)
        // The scene once, and never another.
        #expect(home.sceneWrites == 1)
    }

    @Test(arguments: Edit.allCases, PartsHome.Answer.allCases) func aRefusalAtAnyStepPutsAllOfItBack(_ edit: Edit, _ answer: PartsHome.Answer) async {
        let (from, to, _, form) = edit.drafts, plain = home(edit)
        _ = await plain.save(to, form)
        #expect(plain.calls > 0)
        for call in 1...max(plain.calls, 1) {
            let home = home(edit), before = home.reading
            let old = PartsHome.minutes(from.conditions), new = PartsHome.minutes(to.conditions)
            home.look = { #expect(home.minutes.isSuperset(of: old.intersection(new)) && home.minutes.isSubset(of: old.union(new)), "\(edit) \(call)") }
            home.answers = [call: answer]
            let isBack = await home.save(to, form)
            if isBack == nil {
                // One said to be done that wasn't is only missed where it changes no hours: what's read says so then.
                #expect(answer != .refused && home.isWhole() && home.minutes == new, "\(edit) \(call)")
            } else {
                #expect(isBack == true && home.reading == before, "\(edit) \(answer) \(call): \(home.reading)")
            }
        }
    }

    /// Nor can any of it be put back: it says so, and what's there still runs its scene.
    @Test(arguments: Edit.allCases) func whatCantBePutBackIsSaid(_ edit: Edit) async {
        let (_, to, _, form) = edit.drafts, plain = home(edit)
        _ = await plain.save(to, form)
        for call in 1...plain.calls {
            let home = home(edit), before = home.reading
            home.after = (call, .refused)
            let isBack = await home.save(to, form)
            #expect(isBack == (home.reading == before), "\(edit) \(call)")
            #expect(home.all["first"] != nil)
        }
    }

    /// One undo is refused, and the rest of them aren't: nothing that would leave a stretch of the day without
    /// its automation is taken back then. Each way it can stop, then each call after that.
    @Test(arguments: Edit.allCases, PartsHome.Answer.allCases) func aRefusedUndoLeavesNoGap(_ edit: Edit, _ answer: PartsHome.Answer) async {
        let (from, to, _, form) = edit.drafts, always = PartsHome.minutes(from.conditions).intersection(PartsHome.minutes(to.conditions))
        let plain = home(edit)
        _ = await plain.save(to, form)
        // Nil: all of it is written, and then it doesn't read as asked.
        for stop in [nil] + (1...plain.calls).map(Optional.some) {
            func stopped() -> PartsHome {
                let home = home(edit)
                if let stop { home.answers[stop] = .refused } else { home.isApart = true }
                return home
            }
            let whole = stopped(), before = whole.reading, last = stop ?? plain.calls
            #expect(await whole.save(to, form) == true && whole.reading == before)
            guard whole.calls > last else { continue }
            for undo in (last + 1)...whole.calls {
                let home = stopped()
                home.answers[undo] = answer
                home.look = { #expect(home.minutes.isSuperset(of: always), "\(edit) \(String(describing: stop)) \(undo)") }
                let isBack = await home.save(to, form)
                #expect(home.minutes.isSuperset(of: always))
                // It never says that it's all back when it isn't at the times it runs.
                if isBack == true { #expect(home.minutes == PartsHome.minutes(from.conditions) && home.all.count == whole.all.count, "\(edit) \(String(describing: stop)) \(undo)") }
            }
        }
    }

    /// The first isn't lengthened again, so the new one stays on.
    @Test func aNewPartStaysWhileTheFirstIsShort() async {
        let home = PartsHome(Edit.add.drafts.from, .one)
        // Made, given its scene, on, the first shortened; then the first undo.
        (home.isApart, home.answers) = (true, [5: .refused])
        #expect(await home.save(Edit.add.drafts.1, Self.napForm) == false)
        #expect(home.calls == 5 && home.isOn("made 1") && home.minutes == PartsHome.minutes(Edit.add.drafts.1.conditions))
    }

    /// The one that went can't be all it was, so the first stays long. Making it again takes three steps.
    @Test(arguments: 0..<3) func theFirstStaysLongUntilTheOthersAreBack(_ step: Int) async {
        let (from, to, now, form) = Edit.stopBoth.drafts, home = PartsHome(from, now)
        // The first lengthened, one taken away, the other refused.
        home.answers = [3: .refused, 4 + step: .refused]
        #expect(await home.save(to, form) == false)
        #expect(home.calls == 4 + step && home.minutes == PartsHome.minutes(to.conditions) && home.all["first"]?.draft.conditions == to.conditions)
        // Refused, but done: it's back, and so is the rest.
        let done = PartsHome(from, now), before = done.reading
        done.answers = [3: .refused, 4 + step: .worksButSaysNo]
        #expect(await done.save(to, form) == true && done.reading == before)
    }

    /// The first was off, and takes over from one that's on.
    @Test func aPartThatTookOverStaysOnUntilTheOtherIsBack() async {
        for step in 0..<3 {
            let home = PartsHome(Edit.stop.drafts.from, Self.napForm)
            home.turn("first", false)
            let before = home.minutes
            // Lengthened, on, the later one taken away; then it doesn't read as asked.
            (home.isApart, home.answers) = (true, [4 + step: .refused])
            #expect(await home.save(Edit.stop.drafts.1, .one) == false && home.isOn("first") && home.minutes.isSuperset(of: before))
        }
    }

    @Test func aNewPartIsOnBeforeTheFirstStops() async {
        let home = PartsHome(Edit.add.drafts.from, .one)
        var seen: [String] = []
        home.look = { seen.append(home.all.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.isOn) \($0.value.draft.conditions.count { $0.isHours }) \(PartsHome.minutes($0.value.draft.conditions).count)" }.joined(separator: ", ")) }
        #expect(await home.save(Edit.add.drafts.1, Self.napForm) == nil)
        #expect(seen == ["first true 1 810, made 1 false 1 300", "first true 1 810, made 1 false 1 300", "first true 1 810, made 1 true 1 300", "first true 1 360, made 1 true 1 300"])
    }

    // MARK: On and off (Z7)

    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)], [true, false]) func onAndOffGoForAllOfThem(_ were: (Bool, Bool), _ on: Bool) async {
        func home() -> PartsHome {
            let home = PartsHome(Edit.stop.drafts.from, Self.napForm)
            home.turn("first", were.0)
            home.turn("later 1", were.1)
            return home
        }
        let plain = home()
        #expect(await BreakPartsWriter.turnAll(["first", "later 1"], on: on, in: plain))
        #expect(plain.all.values.allSatisfy { $0.isOn == on })
        for call in 1..<(plain.calls + 1) {
            for answer in [PartsHome.Answer.refused, .worksButSaysNo] {
                let home = home(), before = home.reading
                home.answers = [call: answer]
                #expect(await !BreakPartsWriter.turnAll(["first", "later 1"], on: on, in: home))
                #expect(home.reading == before)
            }
        }
    }

    /// One part was turned off in the Home app: a save leaves it, unless it takes over from one that's on.
    @Test func onePartThatsOff() async {
        let home = PartsHome(Edit.rename.drafts.from, Self.napForm)
        home.turn("later 1", false)
        #expect(await home.save(Edit.rename.drafts.1, Self.napForm) == nil)
        #expect(home.isOn("first") && !home.isOn("later 1"))
        let joined = PartsHome(Edit.stop.drafts.from, Self.napForm)
        joined.turn("first", false)
        #expect(await joined.save(Edit.stop.drafts.1, .one) == nil)
        #expect(joined.isOn("first") && joined.all.count == 1)
    }

    // MARK: Deleting (Z8, Z9)

    @Test func allOfThemGoOrNone() async {
        let (draft, _, form, _) = Edit.stopBoth.drafts, ids = ["first", "later 1", "later 2"]
        let plain = PartsHome(draft, form)
        #expect(await BreakPartsWriter.removeAll(ids, in: plain) == nil && plain.all.isEmpty && plain.calls == 3)
        for call in 1...3 {
            let home = PartsHome(draft, form), before = home.reading
            home.answers = [call: .refused]
            #expect(await BreakPartsWriter.removeAll(ids, in: home) == "Not allowed" && home.reading == before)
            // It says no and has done it.
            let gone = PartsHome(draft, form)
            gone.answers = [call: .worksButSaysNo]
            #expect(await (BreakPartsWriter.removeAll(ids, in: gone) == nil) == (call < 3) && gone.all.isEmpty)
            // It says yes and hasn't: the first stays with the ones that did.
            if call < 3 {
                let kept = PartsHome(draft, form)
                kept.answers = [call: .saysYesButDoesnt]
                #expect(await BreakPartsWriter.removeAll(ids, in: kept) != nil && kept.reading == before)
            }
            // Those that went can't be made again.
            let stuck = PartsHome(draft, form)
            stuck.after = (call, .refused)
            let why = await BreakPartsWriter.removeAll(ids, in: stuck)
            #expect(why?.contains("Not allowed") == true && why?.contains("part of it is gone") == (call > 1) && stuck.all["first"] != nil)
        }
    }

    @Test func oneAloneGoesAsItAlwaysDid() async {
        let home = PartsHome(Edit.add.drafts.from, .one)
        home.answers = [1: .refused]
        #expect(await BreakPartsWriter.removeAll(["first"], in: home) == "Not allowed")
        #expect(await BreakPartsWriter.removeAll(["first"], in: home) == nil && home.all.isEmpty)
    }
}
