import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F3i - A Break as Two Automations: names, reading back and splitting (Z3 to Z6), on plain values.
nonisolated struct BreakPairsTests {
    typealias Condition = AutomationDraft.Condition
    static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    static let day = Condition.between(time(6, 30), time(20)), nap = Condition.outside(time(12, 30), time(15)), rest = Condition.outside(time(9), time(9, 45))
    static let napID = "750-900", restID = "540-585"
    static let dark = Condition.reading(sensorID: "lux", above: false, value: 20)

    static func draft(_ conditions: [Condition], name: String = "Den - When Occupied and Dark") -> AutomationDraft {
        AutomationDraft(triggerID: "first", name: name, start: .presence(sensorID: "s", detected: true), conditions: conditions, steps: [.init(channelID: "lamp", on: true)])
    }

    /// The automations HomeKit has for a draft kept this way, as they're read.
    static func triggers(_ draft: AutomationDraft, _ form: BreakForm, scene: String = "scene") -> [BreakPairs.Trigger] {
        let split = BreakSplit(draft.conditions) { form.labels[$0] != nil }
        var taken: [String] = [draft.name]
        return split.parts(of: draft).enumerated().map { index, part in
            var plan = AutomationMapping.plan(for: part)
            if index > 0 {
                plan.name = BreakNames.candidates(draft.name, form.labels[split.gaps[index - 1].id] ?? "", taken: taken)[0]
                taken.append(plan.name)
            }
            return .init(id: index == 0 ? "first" : "later \(index)", name: plan.name, plan: plan, scenes: [scene])
        }
    }

    static func read(_ triggers: [BreakPairs.Trigger]) -> BreakPairs {
        BreakPairs(triggers.map { ($0.id, $0.name) }) { id in triggers.first { $0.id == id } }
    }

    static func isSame(_ a: [Condition], _ b: [Condition]) -> Bool { a.count == b.count && a.allSatisfy(b.contains) }

    // MARK: Names (Z3)

    @Test func theLaterOneIsNamedAfterTheBreak() {
        #expect(BreakNames.name("Bedroom - When Occupied and Dark", "Nap") == "Bedroom - When Occupied and Dark, After Nap")
        #expect(BreakNames.label(in: "Bedroom - When Occupied and Dark, After Nap") == "Nap")
        #expect(BreakNames.label(in: "Bedroom - When Occupied and Dark") == nil && BreakNames.label(in: ", After Nap") == nil && BreakNames.label(in: "Lamp, After ") == nil)
        #expect(!BreakNames.isLater("Lamp, After Nap", of: "Lights"))
    }

    @Test(arguments: ["Nap", "🛏️", "!!!", "", "   ", "Nap 😴 Time", "Kid’s Nap", "Nap, After Lunch", "After", "10:30 Rest", "Café", "-Quiet-", "昼寝", "1️⃣", "e\u{301}te\u{301}",
                      String(repeating: "Very Long ", count: 30), String(repeating: "x", count: 100), "Nap 2", "Nap\nTwo", "a👨‍👩‍👧b"],
          ["Lamp", "Bedroom - When Occupied and Dark", "Lamp, After Dinner", "Lamp (Old)", String(repeating: "Long Name ", count: 6) + "End", "Kid's Ünit"])
    func anyLabelMakesANameHomeKitTakes(_ label: String, _ first: String) {
        let name = BreakNames.name(first, label)
        #expect(name.utf16.count <= 64 && BreakNames.isLater(name, of: first), "\(name)")
        let own = BreakNames.label(in: name) ?? ""
        #expect(!own.isEmpty && own.first.map { $0.isLetter || $0.isNumber } == true && own.last.map { $0.isLetter || $0.isNumber } == true)
        #expect(own.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " '-")).contains($0) && !$0.properties.isVariationSelector })
        // Every one it can have instead is known again too, and all are different.
        let all = BreakNames.candidates(first, label, taken: [name])
        #expect(all.count == BreakNames.tries && !all.contains(name) && Set(all).count == all.count)
        #expect(all.allSatisfy { $0.utf16.count <= 64 && BreakNames.isLater($0, of: first) }, "\(all)")
        #expect(BreakNames.candidates(first, label, taken: [])[0] == name)
    }

    @Test func aTakenNameGetsADigit() {
        #expect(BreakNames.candidates("Lamp", "Nap", taken: ["lamp after nap"])[0] == "Lamp, After Nap 2")
        #expect(BreakNames.name("Lamp", "🎉") == "Lamp, After Break")
    }

    // MARK: Splitting and reading back (Z3, Z5)

    @Test(arguments: [
        [day, nap], [nap], [day, rest, nap], [rest, nap], [day, nap, dark, .contact(sensorID: "door", open: true)], [dark, nap, .days([2, 3, 4])],
        // Past midnight, before and after it.
        [.between(time(20), time(2)), .outside(time(21), time(22))], [.between(time(20), time(2)), .outside(time(0, 30), time(1))],
        [.between(time(20), time(2)), .outside(time(21), time(22)), .outside(time(1), time(1, 30))],
        [.between(time(6), time(0)), nap], [.between(time(0), time(20)), nap], [day, nap, .setInHome(index: 1, fingerprint: "(1: x)")],
    ])
    func aSplitReadsAsTheOneItIs(_ conditions: [Condition]) throws {
        let draft = Self.draft(conditions), split = BreakSplit(conditions), breaks = conditions.filter(\.isBreak)
        #expect(split.gaps.count == breaks.count && split.kept.isEmpty)
        let form = BreakForm(labels: Dictionary(uniqueKeysWithValues: split.gaps.enumerated().map { ($0.element.id, "Break \($0.offset)") }))
        let triggers = Self.triggers(draft, form)
        #expect(triggers.count == breaks.count + 1)
        // However HomeKit lists them.
        for order in [triggers, triggers.reversed()] {
            let pairs = Self.read(order), group = try #require(pairs.groups["first"])
            #expect(pairs.groups.count == 1 && group.ids == triggers.map(\.id) && group.form == form)
            #expect(Self.isSame(group.whole(AutomationMapping.draft(from: triggers[0].plan, triggerID: "first")).conditions, conditions))
            #expect(pairs.once(order, \.id).map(\.id) == ["first"] && pairs.first(of: "later 1") == "first" && pairs.ids(of: "later 1") == triggers.map(\.id))
        }
        // Each minute it ran, it runs once, and none of a break.
        let minutes = split.windows.map { $0?.minutes ?? [] }, all = minutes.reduce(into: Set<Int>()) { $0.formUnion($1) }
        #expect(minutes.map(\.count).reduce(0, +) == all.count)
        #expect(all == breaks.reduce(SuggestionHours.minutes(conditions)) { left, gap in
            guard case .outside(let from, let to) = gap else { return left }
            return left.subtracting(AutomationChecks.minutes(from, to))
        })
    }

    @Test func aDayWithoutHoursIsSplitAtMidnight() {
        #expect(BreakSplit([Self.nap]).windows == [SuggestionHours(from: Self.time(0), to: Self.time(12, 30)), SuggestionHours(from: Self.time(15), to: Self.time(0))])
        #expect(BreakSplit([Self.dark]).windows == [nil] && BreakSplit([Self.day]).windows == [SuggestionHours(from: Self.time(6, 30), to: Self.time(20))])
    }

    /// Ones that aren't strictly inside its hours, or start as another ends, stay a second window on each part.
    @Test(arguments: [
        ([day, .outside(time(6, 30), time(9))], 0), ([day, .outside(time(18), time(20))], 0), ([day, .outside(time(5), time(7))], 0), ([.outside(time(0), time(1))], 0),
        ([day, .outside(time(6), time(7)), nap], 1), ([day, nap, .outside(time(15), time(16))], 1), ([day, .between(time(7), time(9)), nap], 0),
    ])
    func someBreaksStayInTheConditions(_ conditions: [Condition], _ divides: Int) throws {
        let split = BreakSplit(conditions), draft = Self.draft(conditions)
        #expect(split.gaps.count == divides && split.gaps.count + split.kept.count == conditions.count(where: \.isBreak))
        guard divides > 0 else { return #expect(split.parts(of: draft) == [draft]) }
        let triggers = Self.triggers(draft, BreakForm(labels: Dictionary(uniqueKeysWithValues: split.gaps.map { ($0.id, "Nap") })))
        #expect(split.parts(of: draft).allSatisfy { part in split.kept.allSatisfy { part.conditions.contains($0.condition) } })
        let group = try #require(Self.read(triggers).groups["first"])
        #expect(Self.isSame(group.whole(draft).conditions, conditions))
    }

    @Test func partsKeepWhatTheyHaveWhenABreakGoes() {
        func hours(_ from: Int, _ to: Int) -> SuggestionHours { SuggestionHours(from: Self.time(from), to: Self.time(to)) }
        let now = [hours(6, 9), hours(10, 12), hours(15, 20)]
        // The first break goes, then the second, then both; and one is added before.
        #expect(BreakSplit.matching([hours(6, 12), hours(15, 20)], to: now) == [0, 2])
        #expect(BreakSplit.matching([hours(6, 9), hours(10, 20)], to: now) == [0, 1])
        #expect(BreakSplit.matching([hours(6, 20)], to: now) == [0])
        #expect(BreakSplit.matching([hours(6, 9), hours(10, 12), hours(15, 20)], to: [hours(6, 12), hours(15, 20)]) == [0, nil, 1])
        #expect(BreakSplit.matching([hours(6, 11), hours(13, 20)], to: [hours(6, 12), hours(15, 20)]) == [0, 1])
        #expect(BreakSplit.matching([hours(6, 11), hours(13, 20)], to: []) == [nil, nil])
    }

    // MARK: Near misses (Z5)

    enum Miss: String, CaseIterable {
        case start, secondStart, noStart, ends, days, light, scene, twoScenes, noScene, ownScene, timer, unsupported, unread, overlap, touching, gapPastMidnight, noHours, twoHours, name, firstsName, keptApart, unreadStart
    }

    @Test(arguments: Miss.allCases) func anythingElseIsTwoAutomations(_ miss: Miss) {
        var all = Self.triggers(Self.draft([Self.day, Self.nap, Self.dark]), BreakForm(labels: [Self.napID: "Nap"]))
        #expect(Self.read(all).groups.count == 1)
        switch miss {
        case .start: all[1].plan.events = [.presence(characteristicID: "other", detected: true)]
        case .secondStart: all[1].plan.events.append(.calendar(Self.time(9)))
        case .noStart: for index in all.indices { all[index].plan.events = [] }
        case .ends: all[1].plan.endEvents = [.duration(seconds: 600)]
        case .days: all[1].plan.weekdays = [2]
        case .light: all[1].plan.predicates[1] = .characteristic(id: "lux", above: false, value: 21)
        case .scene: all[1].scenes = ["another"]
        case .twoScenes: all[1].scenes.append("another")
        case .noScene: for index in all.indices { all[index].scenes = [] }
        case .ownScene: for index in all.indices { all[index].hasPlainScenes = false }
        case .timer: all[1].isEvent = false
        case .unsupported: for index in all.indices { all[index].plan.unsupported = ["runs once"] }
        // Two that can't be read look the same.
        case .unread: for index in all.indices { all[index].plan.predicates.append(.preserved(index: 2, fingerprint: "[unread(text) 4 1]")) }
        case .overlap: all[0].plan.predicates[0] = .between(Self.time(6, 30), Self.time(16))
        case .touching: all[0].plan.predicates[0] = .between(Self.time(6, 30), Self.time(15))
        case .gapPastMidnight: all[1].plan.predicates[0] = .between(Self.time(2), Self.time(5))
        case .noHours: all[1].plan.predicates.removeFirst()
        case .twoHours: all[1].plan.predicates.append(.between(Self.time(16), Self.time(17)))
        case .name: all[1].name = "Den - When Occupied and Dark, after Nap"
        case .firstsName: all[0].name = "Den Lights"
        case .keptApart: all[1].plan.predicates.append(.between(Self.time(17), Self.time(16)))
        case .unreadStart: for index in all.indices { all[index].plan.hasUnreadStart = true }
        }
        let pairs = Self.read(all)
        #expect(pairs.groups.isEmpty && pairs.firsts.isEmpty && pairs.once(all, \.id).count == 2 && pairs.form(of: "first") == .one)
    }

    /// One that says it's a part and isn't keeps the others apart as well.
    @Test func aStrangerKeepsAllOfThemApart() {
        var all = Self.triggers(Self.draft([Self.day, Self.nap]), BreakForm(labels: [Self.napID: "Nap"]))
        all.append(.init(id: "stranger", name: all[0].name + ", After Dinner", plan: all[0].plan, scenes: ["another"]))
        #expect(Self.read(all).groups.isEmpty)
        // A name of its own, and one that can have parts itself.
        all[2].name = "Other"
        #expect(Self.read(all).groups.count == 1)
        let dinner = Self.triggers(Self.draft([Self.day, Self.nap], name: "Lamp, After Dinner"), BreakForm(labels: [Self.napID: "Nap"]))
        var lamp = Self.triggers(Self.draft([Self.day], name: "Lamp"), .one)[0]
        (lamp.id, lamp.scenes) = ("lamp", ["lamp's"])
        #expect(Self.read([lamp] + dinner).groups.keys.sorted() == ["first"])
        #expect(Self.read(dinner.reversed() + [lamp]).groups["first"]?.form.labels == [Self.napID: "Nap"])
    }

    /// One left from a save that didn't finish is named, and not taken for a part (Z5, Z9).
    @Test func whatsInTheWayIsNamed() {
        var all = Self.triggers(Self.draft([Self.day, Self.nap]), BreakForm(labels: [Self.napID: "Nap"]))
        let name = all[0].name, names = { all.map { (id: $0.id, name: $0.name) }.filter { $0.id != "first" } }
        #expect(Self.read(all).inTheWay(of: name, among: names()) == nil)
        // The first was never shortened.
        all[0].plan.predicates[0] = .between(Self.time(6, 30), Self.time(20))
        #expect(Self.read(all).groups.isEmpty && Self.read(all).inTheWay(of: name, among: names()) == all[1].name)
        #expect(BreakNames.InTheWay(name: all[1].name).errorDescription?.contains(all[1].name) == true)
        #expect(Self.read(all).inTheWay(of: "Lamp", among: names()) == nil)
    }

    /// Two whose names are cut short alike: the scene says whose it is.
    @Test func longNamesAreToldApartByTheirScene() {
        let long = String(repeating: "Long Name ", count: 5)
        var one = Self.triggers(Self.draft([Self.day, Self.nap], name: long + "One Lamp"), BreakForm(labels: [Self.napID: "Afternoon Nap"]))
        var two = Self.triggers(Self.draft([Self.day], name: long + "Two Lamps"), .one, scene: "two")
        #expect(BreakNames.isLater(one[1].name, of: two[0].name))
        two[0].id = "two"
        #expect(Self.read(one + two).groups.keys.sorted() == ["first"])
        two[0].scenes = one[0].scenes
        #expect(Self.read(one + two).groups.isEmpty)
        one[1].scenes = ["third"]
        #expect(Self.read(one + two).groups.isEmpty)
    }

    @Test func aConditionKeptFromHomeCountsByWhatItSays() {
        var all = Self.triggers(Self.draft([Self.day, Self.nap, .setInHome(index: 1, fingerprint: "(2: a, b)")]), BreakForm(labels: [Self.napID: "Nap"]))
        all[1].plan.predicates = [.preserved(index: 0, fingerprint: "(2: a, b)"), .between(Self.time(15), Self.time(20))]
        #expect(Self.read(all).groups.count == 1)
        // Written back, each has it at its own place.
        #expect(BreakPairs.placed(all[0].plan.predicates, in: all[1].plan.predicates) == [.between(Self.time(6, 30), Self.time(12, 30)), .preserved(index: 0, fingerprint: "(2: a, b)")])
        let twice: [TriggerPlan.Predicate] = [.preserved(index: 1, fingerprint: "a"), .preserved(index: 2, fingerprint: "a")]
        #expect(BreakPairs.placed([.preserved(index: 5, fingerprint: "a"), .preserved(index: 1, fingerprint: "a")], in: twice) == [twice[1], twice[0]])
        #expect(BreakPairs.placed([.preserved(index: 5, fingerprint: "b")], in: twice) == [.preserved(index: 5, fingerprint: "b")])
        all[1].plan.predicates[0] = .preserved(index: 0, fingerprint: "(2: a, c)")
        #expect(Self.read(all).groups.isEmpty)
    }

    /// Only those whose names say they belong together are read at all.
    @Test func othersArentRead() {
        var asked: Set<String> = []
        _ = BreakPairs([("a", "Lamp"), ("b", "Lamp Off"), ("c", "Sun, After Rain")]) { id in asked.insert(id); return nil }
        #expect(asked.isEmpty)
    }

    /// HomeKit's own predicates, as this app builds them: a pair's look is that of the one with a second window.
    @MainActor @Test func theMacSeesTheHoursOfTheWhole() throws {
        func look(_ draft: AutomationDraft) throws -> AutomationLook.Item {
            let predicate = try #require(HomeKitStore.predicate(AutomationMapping.plan(for: draft).predicates, characteristics: [:]).0)
            var item = AutomationLook.Item(id: "first", name: draft.name)
            let parts = HomeKitStore.comparisons(predicate)
            (item.hours, item.conditions) = (parts.filter(HomeKitStore.isTimeOfDay), parts.filter { !HomeKitStore.isTimeOfDay($0) })
            item.window = HomeKitStore.window(predicate, hours: item.hours, events: [])
            return item
        }
        for conditions in [[Self.day, Self.nap, .dark(true)], [Self.nap], [Self.day, Self.rest, Self.nap, .outside(Self.time(19), Self.time(20))]] {
            let draft = Self.draft(conditions), old = try look(draft), split = BreakSplit(conditions)
            let group = try #require(Self.read(Self.triggers(draft, BreakForm(labels: Dictionary(uniqueKeysWithValues: split.gaps.map { ($0.id, "Nap") })))).groups["first"])
            let new = HomeKitStore.look(try look(split.parts(of: draft)[0]), as: group)
            #expect(Set(new.hours) == Set(old.hours) && new.conditions == old.conditions && new.window == old.window)
        }
    }

    // MARK: How it's kept (Z6, Z10)

    @Test func theFormStaysUnlessItsHoursOrBreaksChange() {
        func form(_ new: [Condition], over old: [Condition]?, now: BreakForm = .one, asked: BreakForm? = nil, canPair: Bool = true, divides: Bool = true) -> BreakForm {
            .saving(Self.draft(new), over: old.map { Self.draft($0) }, now: now, asked: asked, canPair: canPair, divides: divides) { $0 == Self.restID ? "Rest" : nil }
        }
        let pair = BreakForm(labels: [Self.napID: "Nap"])
        // Saved for another reason.
        #expect(form([Self.nap, Self.day, Self.dark], over: [Self.day, Self.nap]) == .one)
        #expect(form([Self.day, Self.nap, Self.dark], over: [Self.day, Self.nap], now: pair) == pair)
        // Its hours, another break, or a new one.
        let hours = Condition.between(Self.time(7), Self.time(20))
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap]) == BreakForm(labels: [Self.napID: "Break"]))
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap], now: pair) == pair)
        #expect(form([Self.day, Self.nap, Self.rest], over: [Self.day, Self.nap], now: pair) == BreakForm(labels: [Self.napID: "Nap", Self.restID: "Rest"]))
        #expect(form([Self.day, Self.nap], over: nil).ids == [Self.napID])
        // Outside a bedroom with a timeline nothing more is divided, and what is stays so.
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap], divides: false) == .one && form([Self.day, Self.nap], over: nil, divides: false) == .one)
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap], now: pair, divides: false) == pair)
        #expect(form([hours, Self.nap, Self.rest], over: [Self.day, Self.nap], now: pair, divides: false) == pair)
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap], asked: pair, divides: false) == pair)
        // Taken away, or it can't be.
        #expect(form([Self.day], over: [Self.day, Self.nap], now: pair) == .one)
        #expect(form([hours, Self.nap], over: [Self.day, Self.nap], canPair: false) == .one)
        #expect(form([Self.day, Self.nap], over: [Self.day, Self.nap], asked: pair) == pair && form([Self.day, Self.nap], over: [Self.day, Self.nap], now: pair, asked: .one) == .one)
    }

    // MARK: Whose scene it is (Z4b)

    @Test func aPairCountsOnce() {
        let all = Self.triggers(Self.draft([Self.day, Self.nap]), BreakForm(labels: [Self.napID: "Nap"]))
        func owned(_ triggers: [BreakPairs.Trigger]) -> Set<String> {
            let counts = Dictionary(Self.read(triggers).once(triggers, \.id).flatMap { $0.scenes.map { ($0, 1) } }, uniquingKeysWith: +)
            return ActionSetOwnership.owned(recorded: ["scene"], triggersPerSet: counts)
        }
        #expect(owned(all) == ["scene"])
        // Something else runs it too, or they don't belong together.
        #expect(owned(all + [.init(id: "other", name: "Other", plan: all[0].plan, scenes: ["scene"])]).isEmpty)
        var apart = all
        apart[1].plan.weekdays = [1]
        #expect(owned(apart).isEmpty)
    }
}

/// What the notes say on another device, with its own IDs (Z4b, Z6).
struct BreakPairsOnAnotherDeviceTests {
    typealias Names = MadeAutomations.Names
    static let first = "Den Lights", later = "Den Lights, After Nap", scene = "Den Lights Actions"

    /// A device: which automations run the scene, as its HomeKit has them.
    struct Phone {
        var id: String
        var home: [String]
        var keeper = MadeKeeper(shared: MadeAutomations())
        var recorded: [String: String] = [:]
        /// The pair is one while both are there.
        var triggers: [MadeKeeper.HomeTrigger] {
            let isPair = home.contains(BreakPairsOnAnotherDeviceTests.first)
            return home.filter { !isPair || $0 != BreakPairsOnAnotherDeviceTests.later }.map { .init(id: "\(id) \($0)", name: $0, scenes: [.init(id: "\(id) scene", name: BreakPairsOnAnotherDeviceTests.scene)]) }
        }
        var sets: [MadeKeeper.HomeSet] { MadeKeeper.sets(of: triggers) }
        var isOwn: Bool { keeper.owned(sets).contains("\(id) scene") || recorded["\(id) scene"] != nil }
        mutating func follow() { _ = keeper.follow(sets, recorded: recorded, at: Date(timeIntervalSince1970: 5000)) }
        mutating func receive(_ other: Phone) { keeper = MadeKeeper(shared: keeper.shared?.merged(with: other.keeper.shared ?? .init()), known: keeper.known, attached: keeper.attached) }
        func set(_ name: String) -> MadeKeeper.HomeSet { .init(id: "\(id) scene", trigger: "\(id) \(name)", names: Names(automation: name, scene: BreakPairsOnAnotherDeviceTests.scene)) }
    }

    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
    private func names(_ name: String) -> Names { Names(automation: name, scene: Self.scene) }

    private func pair() -> Phone {
        var pad = Phone(id: "pad", home: [Self.first])
        pad.recorded = ["pad scene": "pad \(Self.first)"]
        pad.follow()
        pad.home.append(Self.later)
        _ = pad.keeper.madeLaters([names(Self.later)], gone: [], at: at(1000))
        return pad
    }

    @Test func aPairIsThisAppsOnBoth() {
        var pad = pair(), phone = Phone(id: "phone", home: [Self.first, Self.later])
        #expect(!phone.isOwn)
        phone.receive(pad)
        phone.follow()
        #expect(phone.isOwn && pad.keeper.known["pad scene"]?.trigger == "pad \(Self.first)")
        // The first is deleted in the Home app: what's left is still this app's, on both.
        phone.home = [Self.later]
        pad.home = [Self.later]
        phone.follow()
        pad.follow()
        #expect(phone.isOwn && pad.isOwn && phone.keeper.known["phone scene"]?.trigger == "phone \(Self.later)")
    }

    @Test func joinedBackOnlyTheFirstIs() {
        var pad = pair(), phone = Phone(id: "phone", home: [Self.first, Self.later])
        phone.receive(pad)
        phone.follow()
        // Joined on the phone, and one is named that way there later, for the same scene.
        phone.home = [Self.first]
        _ = phone.keeper.madeLaters([], gone: [names(Self.later)], at: at(2000))
        _ = phone.keeper.removed("phone \(Self.later)", [phone.set(Self.later)], at: at(2000))
        pad.home = [Self.first]
        pad.receive(phone)
        #expect(phone.isOwn && pad.keeper.owned(pad.sets) == ["pad scene"] && pad.keeper.shared?.has(names(Self.later)) == false)
        phone.home = [Self.later]
        phone.follow()
        #expect(!phone.isOwn)
    }

    @Test func aRenameGoesForBoth() {
        let pad = pair()
        var phone = Phone(id: "phone", home: [Self.first, Self.later])
        phone.receive(pad)
        phone.follow()
        _ = phone.keeper.madeLaters([names("Lamp, After Nap")], gone: [names(Self.later)], at: at(3000))
        #expect(phone.keeper.shared?.has(names("Lamp, After Nap")) == true && phone.keeper.shared?.has(names(Self.later)) == false)
        // Saying it again says nothing.
        #expect(phone.keeper.madeLaters([names("Lamp, After Nap")], gone: [names(Self.later)], at: at(4000)) == nil)
    }

    @Test func someonesOwnSceneStaysTheirs() {
        // A lock's scene, shared by a break this app put in (F3.14, A1).
        var pad = Phone(id: "pad", home: [Self.first, Self.later]), phone = Phone(id: "phone", home: [Self.first, Self.later])
        _ = pad.keeper.attach(pad.set(Self.later), at: at(1000))
        phone.receive(pad)
        for _ in 0..<2 {
            pad.follow()
            phone.follow()
            #expect(!pad.isOwn && !phone.isOwn)
            (pad.home, phone.home) = ([Self.later], [Self.later])
        }
        _ = pad.keeper.removed("pad \(Self.later)", [pad.set(Self.later)], at: at(2000))
        #expect(pad.keeper.attached.isEmpty && !pad.isOwn)
    }

    @Test func beforeICloudAnswersItsNoteWaits() {
        var keeper = MadeKeeper(shared: nil)
        let change = keeper.madeLaters([names(Self.later)], gone: [names("Old, After Nap")], at: at(1000))
        #expect(change?.shared.has(names(Self.later)) == true && change?.shared[names("Old, After Nap")]?.isGone == true)
    }
}
