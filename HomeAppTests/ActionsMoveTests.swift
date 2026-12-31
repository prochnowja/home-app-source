import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// A made-up automation from the Home app, whose actions move into a scene (15f). Each call can be
/// refused, go through though HomeKit says it didn't, or be said to work and do nothing.
@MainActor
final class MovingAutomation {
    enum Answer: CaseIterable { case works, refused, worksButSaysNo, saysYesButDoesnt }

    var answers: [String: Answer] = [:]
    /// The sets it runs, and what's in each there is.
    private(set) var runs: Set<String> = ["home"]
    private(set) var sets: [String: Int] = ["home": 2]
    private(set) var isOn = false

    struct Refused: Error {}

    private func call(_ name: String, _ change: () -> Void) throws {
        let answer = answers[name] ?? .works
        if answer == .works || answer == .worksButSaysNo { change() }
        if answer == .refused || answer == .worksButSaysNo { throw Refused() }
    }

    var move: ActionsMove {
        ActionsMove(
            make: { try self.call("make") { self.sets["new"] = 0 } },
            remove: { try self.call("remove") { self.sets["new"] = nil; self.runs.remove("new") } },
            actions: ["first", "second"].map { name in (name, { try self.call(name) { self.sets["new", default: 0] += 1 } }) },
            attach: { try self.call("attach") { self.runs.insert("new") } },
            detach: { try self.call("detach") { self.runs.remove("new") } },
            takeOffHomes: { try self.call("takeOff") { self.runs.remove("home") } },
            putBackHomes: { try self.call("putBack") { self.runs.insert("home") } },
            made: { self.sets["new"] == nil ? nil : ("new", "Den Actions") },
            runsNew: { self.runs.contains("new") },
            runsHomes: { self.runs.contains("home") && self.sets["home"] == 2 })
    }

    /// The move, then turning it on, as a save does; everything taken back if a step is refused.
    /// Nil when it all worked, else whether it's all back.
    func save(_ journal: SaveJournal) async -> Bool? {
        do {
            try await move.run(in: journal)
            try await journal.run("turn it on", isDone: { self.isOn }) { try self.call("enable") { self.isOn = true } } undo: { try self.call("disable") { self.isOn = false } }
            return nil
        } catch {
            return await journal.rollBack()
        }
    }

    /// It runs a set that has all its actions.
    var hasActions: Bool { runs.contains { sets[$0] == 2 } }
    var isAsItWas: Bool { runs == ["home"] && sets == ["home": 2] && !isOn }
}

@MainActor
struct ActionsMoveTests {
    /// The scene is the only copy of its actions once Home's set is off, so it stays until that's back.
    @Test(arguments: [MovingAutomation.Answer.refused, .saysYesButDoesnt]) func theNewSetStaysUntilHomesIsBack(_ putBack: MovingAutomation.Answer) async {
        let automation = MovingAutomation(), journal = SaveJournal()
        automation.answers = ["enable": .refused, "putBack": putBack]
        #expect(await automation.save(journal) == false)
        #expect(automation.runs == ["new"] && automation.sets["new"] == 2)
    }

    /// HomeKit says it wouldn't take Home's set off, and did.
    @Test func homesSetGoneInSpiteOfARefusal() async {
        let automation = MovingAutomation(), journal = SaveJournal()
        automation.answers = ["takeOff": .worksButSaysNo, "putBack": .refused]
        #expect(await automation.save(journal) == false)
        #expect(automation.runs == ["new"] && automation.sets["new"] == 2)
    }

    /// Whatever HomeKit answers to any two steps and each way back: the automation always runs a set
    /// with all its actions, the only copy is never deleted, and anything left is reported.
    @Test func noAnswerLosesTheActionsOrGoesUnsaid() async {
        let steps = ["make", "first", "second", "attach", "takeOff", "enable"], back = ["disable", "putBack", "detach", "remove"]
        typealias Answer = MovingAutomation.Answer
        var tried = 0
        // A step that says it worked and didn't can't be told from one that did, so only the ways back do that.
        for step in steps { for refusal in [Answer.refused, .worksButSaysNo] {
            for disable in Answer.allCases { for putBack in Answer.allCases { for detach in Answer.allCases { for remove in Answer.allCases {
                let automation = MovingAutomation(), journal = SaveJournal()
                automation.answers = [step: refusal, back[0]: disable, back[1]: putBack, back[2]: detach, back[3]: remove]
                let isBack = await automation.save(journal)
                tried += 1
                #expect(automation.hasActions, "\(automation.answers)")
                #expect(isBack == automation.isAsItWas, "\(automation.answers) \(automation.runs) \(automation.sets)")
                #expect((journal.kept?.actionSetID == "new") == !automation.runs.contains("home"), "\(automation.answers)")
            } } } }
        } }
        #expect(tried == 3072)
    }

    @Test func whatStaysIsSaidExactly() async {
        let automation = MovingAutomation(), journal = SaveJournal()
        automation.answers = ["enable": .refused, "putBack": .refused]
        let isBack = await automation.save(journal)
        #expect(AutomationSaveText.refused(step: journal.failedStep ?? "", error: "Not allowed", rolledBack: isBack == true, left: journal.left, kept: journal.kept)
            == .partly("HomeKit wouldn't turn it on (Not allowed), and wouldn't take these back: take off the actions set in Home. "
                + "The actions set in Home can’t be seen back on it, so it keeps the new ones, in the scene Den Actions. Check this automation in the Home app.",
                actionSetID: "new"))
    }
}

/// Which sets go with an automation, when its actions move, and what a refused new one says (P4).
struct ActionSetRuleTests {
    @Test func onlyTheAppsOwnUnsharedSetGoes() {
        let sets = [("mine", false), ("shared", false), ("scene", false), ("homes", true)].map { (id: $0.0, isTriggerOwned: $0.1) }
        // Never one another automation runs, one the app didn't make, or one only Home may change.
        #expect(ActionSetOwnership.removable(sets, recorded: ["mine", "shared", "homes", "elsewhere"],
                                             triggersPerSet: ["mine": 1, "shared": 2, "scene": 1, "homes": 1, "elsewhere": 1]) == ["mine"])
        #expect(ActionSetOwnership.removable(sets, recorded: [], triggersPerSet: ["mine": 1]).isEmpty)
    }

    @Test func onlyChangedActionsMove() {
        var before = TriggerPlan(name: "Den")
        before.writes = [.init(channelID: "lamp", field: .power, value: 1), .init(channelID: "lamp", field: .level, value: 40)]
        var hours = before, level = before
        hours.predicates = [.dark(true)]
        hours.writes.reverse()
        level.writes[1].value = 50
        #expect(!ActionSetOwnership.movesActions(isTriggerOwned: true, from: before, to: hours))
        #expect(ActionSetOwnership.movesActions(isTriggerOwned: true, from: before, to: level))
        #expect(!ActionSetOwnership.movesActions(isTriggerOwned: false, from: before, to: level))
    }

    @Test func aNewOneSaysWhatStayed() {
        #expect(AutomationSaveText.notMade(error: "No", leftAutomation: nil, leftScene: nil) == .failed("HomeKit didn't save it: No"))
        #expect(AutomationSaveText.notMade(error: "No", leftAutomation: nil, leftScene: "Den Actions")
            == .partly("HomeKit didn't save it (No), and these stayed in the home: the scene Den Actions. Remove them in the Home app."))
        #expect(AutomationSaveText.notMade(error: "No", leftAutomation: "Den Off", leftScene: "Den Actions")
            == .partly("HomeKit didn't save it (No), and these stayed in the home: the automation Den Off, the scene Den Actions. Remove them in the Home app."))
    }
}

/// How a condition is told from another: by what it holds, never by an address (P4, T6).
@MainActor
struct ConditionFingerprintTests {
    private func isStable(_ predicate: NSPredicate) -> Bool { !HomeKitStore.canonical(predicate).contains(/0x[0-9a-fA-F]/) }

    /// Each kind HomeKit makes, twice over, reads the same, and different ones differ.
    @Test func homeKitsOwnReadByWhatTheyHold() throws {
        func sun(_ minutes: Int) -> NSPredicate {
            HMEventTrigger.predicate(forEvaluatingTriggerOccurringBetweenSignificantEvent: HMSignificantTimeEvent(significantEvent: .sunset, offset: DateComponents(minute: minutes)),
                                     secondSignificantEvent: HMSignificantTimeEvent(significantEvent: .sunrise, offset: nil))
        }
        func present(_ type: HMPresenceEventType, _ user: HMPresenceEventUserType) -> NSPredicate {
            HMEventTrigger.predicateForEvaluatingTrigger(withPresence: HMPresenceEvent(presenceEventType: type, presenceUserType: user))
        }
        func on(_ weekday: Int) -> NSPredicate { HMEventTrigger.predicateForEvaluatingTrigger(occurringOn: DateComponents(hour: 4, weekday: weekday)) }
        let kinds: [() -> NSPredicate] = [{ sun(-30) }, { sun(-45) }, { present(.atHome, .homeUsers) }, { present(.notAtHome, .homeUsers) }, { present(.atHome, .currentUser) },
                                          { on(2) }, { on(3) }]
        for kind in kinds { #expect(isStable(kind()) && HomeKitStore.canonical(kind()) == HomeKitStore.canonical(kind())) }
        #expect(Set(kinds.map { HomeKitStore.canonical($0()) }).count == kinds.count)
    }

    /// Something this app has no name for holds no address, so it's the same after a relaunch, and
    /// is never taken for a condition this app can show.
    @Test func whatCantBeReadIsStableAndStaysAsItIs() {
        for make in [{ NSPredicate(format: "x == %@", NSObject()) }, { NSPredicate { _, _ in true } }] as [() -> NSPredicate] {
            let first = make(), second = make()
            #expect(isStable(first) && HomeKitStore.canonical(first) == HomeKitStore.canonical(second))
            #expect(HomeKitStore.conditions(of: first, characteristics: []) == [.preserved(index: -1, fingerprint: HomeKitStore.canonical(first))])
        }
    }
}
