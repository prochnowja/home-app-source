import Foundation
import Testing
@testable import HomeApp

/// F3.18 - A Break Shows the Times It Runs (V1 to V6), on made-up values only.
nonisolated struct BreakTimesTests {
    typealias Condition = AutomationDraft.Condition
    static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { BreakPairsTests.time(hour, minute) }
    static func hours(_ from: Int, _ to: Int) -> SuggestionHours { SuggestionHours(from: time(from), to: time(to)) }
    static let day = Condition.between(time(6), time(22)), midday = Condition.outside(time(11), time(15)), evening = Condition.outside(time(17), time(18))
    static let dark = BreakPairsTests.dark
    @MainActor static let vocabulary = AutomationVocabulary(room: SampleBedroom.room())

    // MARK: The chips (V1, V2, V4)

    @Test(arguments: [
        ([day, midday, dark], [hours(6, 11), hours(15, 22)], [2]),
        // Whatever order they're in, the day's.
        ([dark, evening, midday, day], [hours(6, 11), hours(15, 17), hours(18, 22)], [0]),
        ([.between(time(20), time(2)), .outside(time(21), time(22))], [hours(20, 21), hours(22, 2)], []),
        ([.between(time(20), time(4)), .outside(time(1), time(2))], [hours(20, 1), hours(2, 4)], []),
        ([midday, dark], [hours(0, 11), hours(15, 0)], [1]),
        // Nothing divides these: each is shown as it was.
        ([day, dark], [], [0, 1]), ([dark], [], [0]), ([], [], []),
        ([day, .outside(time(23), time(23, 30))], [], [0, 1]), ([day, .outside(time(6), time(8))], [], [0, 1]), ([day, .outside(time(20), time(22))], [], [0, 1]),
        ([day, .between(time(8), time(20)), midday], [], [0, 1, 2]),
        // One that does and one that starts as it ends.
        ([day, midday, .outside(time(15), time(16))], [hours(6, 11), hours(15, 22)], [2]),
    ])
    func showsEachStretch(_ conditions: [Condition], _ stretches: [SuggestionHours], _ others: [Int]) {
        let shown = OnlyIf(conditions)
        #expect(shown.stretches == stretches && shown.others == others)
        #expect(stretches.indices.map { shown.hours($0, in: conditions) } == stretches)
        // Together they let it run exactly when its conditions do.
        let times = stretches.isEmpty ? Set(0..<1440) : stretches.reduce(into: Set<Int>()) { $0.formUnion($1.minutes) }
        func allowed(_ conditions: [Condition], _ start: Set<Int>) -> Set<Int> {
            conditions.reduce(start) { left, condition in
                switch condition {
                case .between(let from, let to): left.intersection(AutomationChecks.minutes(from, to))
                case .outside(let from, let to): left.subtracting(AutomationChecks.minutes(from, to))
                default: left
                }
            }
        }
        #expect(allowed(others.map { conditions[$0] }, times) == allowed(conditions, Set(0..<1440)))
    }

    /// Two automations in HomeKit or the old form's one, it's read back as one draft, which both of its rows open.
    @Test(arguments: [BreakForm(labels: ["660-900": "Nap"]), .one])
    func bothFormsShowTheSame(_ form: BreakForm) throws {
        let draft = BreakPairsTests.draft([Self.day, Self.midday, Self.dark]), triggers = BreakPairsTests.triggers(draft, form)
        #expect(triggers.count == (form == .one ? 1 : 2))
        let first = AutomationMapping.draft(from: triggers[0].plan, triggerID: "first")
        let read = BreakPairsTests.read(triggers).groups["first"]?.whole(first) ?? first, shown = OnlyIf(read.conditions)
        #expect(shown.stretches == [Self.hours(6, 11), Self.hours(15, 22)] && shown.others.map { read.conditions[$0] } == [Self.dark])
    }

    // MARK: Changing the times, and Remove (V3)

    @Test func onlyTheDaysOwnTimesChange() {
        let conditions = [Self.day, Self.midday, Self.evening, Self.dark], shown = OnlyIf(conditions)
        #expect((0..<3).map { shown.changesStart($0, in: conditions) } == [true, false, false])
        #expect((0..<3).map { shown.changesEnd($0, in: conditions) } == [false, false, true])
        let earlier = OnlyIf.setting(from: Self.time(7), in: conditions), later = OnlyIf.setting(to: Self.time(23), in: earlier)
        #expect(later == [.between(Self.time(7), Self.time(23)), Self.midday, Self.evening, Self.dark])
        #expect(OnlyIf(later).stretches == [Self.hours(7, 11), Self.hours(15, 17), Self.hours(18, 23)])
        // Without hours there's nothing of the day's to change.
        let none = OnlyIf([Self.midday])
        #expect(!none.changesStart(0, in: [Self.midday]) && !none.changesEnd(1, in: [Self.midday]))
    }

    /// On the way to 1 AM the end can be 1 PM, inside the break: the open chip stays, and shows what's picked.
    @Test func aTimePastTheBreakKeepsTheChipOpen() {
        let conditions = [Self.day, Self.midday, Self.dark], held = OnlyIf(conditions)
        let within = OnlyIf.setting(to: Self.time(13), in: conditions)
        #expect(held.fits(within) && held.hours(1, in: within) == Self.hours(15, 13) && held.hours(0, in: within) == Self.hours(6, 11))
        // Closed there, both are said as they are.
        #expect(OnlyIf(within).stretches.isEmpty && OnlyIf(within).others == [0, 1, 2])
        #expect(OnlyIf(OnlyIf.setting(to: Self.time(1), in: within)).stretches == [Self.hours(6, 11), Self.hours(15, 1)])
        // Anything else that changes isn't what was open.
        #expect(!held.fits([Self.day, Self.dark]) && !held.fits([Self.midday, Self.dark]) && !held.fits([Self.day, Self.evening, Self.dark]))
    }

    @MainActor @Test func removeSaysWhatItTakes() {
        let conditions = [Self.day, Self.midday, Self.evening, Self.dark], shown = OnlyIf(conditions)
        let all = (0..<3).map { shown.removals($0, in: conditions) }
        #expect(all.map { $0.map(\.text.plain) } == [
            ["Remove Hours, 6 AM to 10 PM", "Remove Break, 11 AM to 3 PM"], ["Remove Break, 11 AM to 3 PM", "Remove Break, 5 PM to 6 PM"],
            ["Remove Hours, 6 AM to 10 PM", "Remove Break, 5 PM to 6 PM"],
        ])
        #expect(all[0].map { $0.applied(to: conditions) } == [[Self.midday, Self.evening, Self.dark], [Self.day, Self.evening, Self.dark]])
        #expect(OnlyIf([Self.midday]).removals(0, in: [Self.midday]).map(\.text.plain) == ["Remove Break, 11 AM to 3 PM"])
    }

    // MARK: The words (V5, V6)

    @MainActor @Test func theDescriptionSaysTheStretches() {
        func text(_ conditions: [Condition]) -> String {
            AutomationText.describe(AutomationDraft(name: "Test", start: .time(Self.time(9)), conditions: conditions, steps: []), in: Self.vocabulary)
        }
        #expect(text([Self.day, Self.midday, .anyoneHome(true)]) == "When it's 09:00. Only if it's between 06:00 and 11:00 or between 15:00 and 22:00, and someone is home. Do: nothing.")
        #expect(text([Self.midday]) == "When it's 09:00. Only if it's between 00:00 and 11:00 or between 15:00 and 00:00. Do: nothing.")
        // One that doesn't divide the hours is said too.
        #expect(text([Self.day, .outside(Self.time(6), Self.time(8))]) == "When it's 09:00. Only if it's between 06:00 and 22:00, and it's not between 06:00 and 08:00. Do: nothing.")
        // Without a break it's what it was, so its stored summary stays.
        #expect(text([.anyoneHome(true), Self.day, .setInHome(index: 0, fingerprint: "x")]) == "When it's 09:00. Only if someone is home, and it's between 06:00 and 22:00. Do: nothing.")
        #expect(text([]) == "When it's 09:00. Do: nothing.")
        // One from before, which left the break out, is written again.
        let before = text([Self.day]), now = text([Self.day, Self.midday])
        #expect(SummaryRule.needsWriting(storedFingerprint: before, description: now) && SummaryRule.shown(text: "Old.", storedFingerprint: before, description: now) == nil)
    }

    @MainActor @Test func hoursAreSaidTheSameWay() {
        #expect(SuggestionText.stretches([Self.day, Self.midday, Self.dark])?.plain == "6 AM to 11 AM and 3 PM to 10 PM")
        #expect(SuggestionText.stretches([Self.day, Self.dark])?.plain == "6 AM to 10 PM" && SuggestionText.stretches([Self.dark]) == nil)
        func limits(_ conditions: [Condition]) -> [String] {
            SuggestionText.limits(.init(name: "Test", isInUse: true, starts: [], conditions: conditions, steps: []), Self.vocabulary).map(\.plain)
        }
        #expect(limits([Self.day, Self.midday, .dark(true)]) == ["from 6 AM to 11 AM and 3 PM to 10 PM", "when it’s dark"])
        #expect(limits([.dark(true), Self.day, .outside(Self.time(6), Self.time(8))]) == ["when it’s dark", "from 6 AM to 10 PM", "not from 6 AM to 8 AM"])
        #expect(SuggestionText.notDuring(Self.time(6), Self.time(8)).plain == "not from 6 AM to 8 AM")
    }
}
