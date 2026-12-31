import CloudKit
import Foundation
import Testing
@testable import HomeApp

/// F3.14 - Change Automations from Any Device (A1 to A9), against made-up homes only, and no iCloud.
@MainActor
struct AnyDeviceTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Names = MadeAutomations.Names

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let gap = AutomationDraft.Condition.outside(time(12, 30), time(15))
    private static let nap = Sample.nap, open = AutomationDraft.Condition.contact(sensorID: Sample.door, open: true), theirs = "Example Lights"

    /// The Bedroom with its rows in place, where the lights' actions are a scene another device made.
    private static func locked(door: Bool = false, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        BedroomBreaksTests.split(door: door) { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.lights { (drafts[index].lockedScene, drafts[index].sceneName) = (theirs, nil) }
            change(&drafts)
        }
    }

    private func edit(_ den: Den, _ edit: BreakEdit) async throws { await den.make(try den.plan(.dayBreak(edit))) }
    private func has(_ den: Den, _ condition: AutomationDraft.Condition, _ id: String = Sample.lights) -> Bool { den.home[id]?.draft.conditions.contains(condition) == true }

    /// Nothing a save asked for touches what the scene does or is called.
    private func leavesTheSceneAlone(_ den: Den, _ steps: [AutomationDraft.Step]?) -> Bool {
        den.home[Sample.lights]?.draft.steps == steps && den.home[Sample.lights]?.draft.lockedScene == Self.theirs && den.home.sets.isEmpty
            && den.home.saves.allSatisfy { $0.draft.triggerID != Sample.lights || $0.draft.steps == steps && $0.draft.sceneName == nil }
    }

    // MARK: Hours and conditions, whoever made the scene (A1, A2)

    @Test func aBreakInSomeoneElsesScene() async throws {
        let den = Self.locked(), before = den.readings, steps = den.home[Sample.lights]?.draft.steps
        #expect(den.read()?.breakChoices().allSatisfy { $0.why == nil } == true)
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(has(den, Self.gap))
        // Stop, Play, another time, Delete.
        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap, isOn: false))
        #expect(den.readings == before)
        try await edit(den, BreakEdit(old: Self.nap, new: Self.nap))
        #expect(has(den, Self.gap))
        let later = StandardBreak(label: "Rest", from: Self.time(13), to: Self.time(14), stops: [Sample.lights])
        try await edit(den, BreakEdit(old: Self.nap, new: later))
        #expect(has(den, later.condition) && !has(den, Self.gap))
        try await edit(den, BreakEdit(old: later, new: nil, isOn: false))
        #expect(den.readings == before && den.home.saves.count == 5)
        #expect(den.standard.results[den.roomID]?.isEmpty != false)
        #expect(leavesTheSceneAlone(den, steps))
    }

    @Test func theDoorInSomeoneElsesScene() async throws {
        let den = Self.locked(door: true), before = den.readings, steps = den.home[Sample.lights]?.draft.steps
        await den.add(try den.plan(.doorShut))
        #expect(has(den, Self.open) && den.result?.isCareful == false)
        await den.undo()
        #expect(den.readings == before && den.result?.state == .undone)
        #expect(leavesTheSceneAlone(den, steps))
    }

    /// Sunset for the light level (F3h): a condition too, with a light that isn't answering.
    @Test func theLightLevelInSomeoneElsesScene() async throws {
        let den = Self.locked(door: true) { Sample.waitForSunset(&$0) }
        let before = den.readings, steps = den.home[Sample.lights]?.draft.steps, plan = try den.plan(.lightLevel)
        #expect(plan.changes.map(\.id) == [Sample.lights] && plan.kept.isEmpty)
        #expect(StandardRow.lightLevel.keepsActions)
        await den.add(plan)
        #expect(!has(den, .dark(true)) && den.result?.state == .done)
        await den.undo()
        #expect(den.readings == before)
        #expect(leavesTheSceneAlone(den, steps))
    }

    @Test func theHoursOfSomeoneElsesScene() async throws {
        let den = try await SharedRoomTests.Den.setUp()
        den.use { $0.missed = [5 * 60 + 50, 6 * 60, 6 * 60 + 10] }
        let id = try #require(den.one(.darkLights)?.id)
        den.home.edit(id) { ($0.draft.lockedScene, $0.draft.sceneName) = (Self.theirs, nil) }
        let before = den.readings, steps = den.home[id]?.draft.steps, plan = try den.plan(.matchHours)
        #expect(plan.changes.contains { $0.id == id } && plan.kept.isEmpty)
        await den.make(plan)
        #expect(den.home[id].flatMap { SuggestionHours($0.draft.conditions) } == SuggestionHours(from: Self.time(5, 45), to: Self.time(22, 45)))
        #expect(den.home[id]?.draft.steps == steps && den.home[id]?.draft.lockedScene == Self.theirs)
        await den.undo()
        #expect(den.readings == before)
    }

    /// Whatever would change what it does is still refused, with why.
    @Test func itsActionsStayLocked() throws {
        let den = Den { $0[0].lockedScene = Self.theirs }
        let item = try #require(den.read()?.items.first { $0.id == Sample.occupied })
        #expect(item.lock == .fixed("It runs the scene \(Self.theirs), which this app didn’t make.") && item.hoursLock == .unlocked)
        for row in den.rows where !row.row.keepsActions { #expect(!row.changes.contains { $0.id == Sample.occupied }, "\(row.row)") }
        // Start the Day isn't one of A1's changes.
        den.addScene("morning", "Good Morning", [.init(channelID: Sample.lamp, on: true)], kind: .wakeUp)
        den.usualMorning = BedroomMorning(sceneID: "morning", time: Self.time(7, 40), days: 12)
        #expect(try den.plan(.startDay).kept.first { $0.id == Sample.occupied }?.why.contains("didn’t make") == true)
    }

    @Test func everyOtherReasonStillStopsIt() throws {
        let sensors: Set<String> = [Sample.sensor]
        func lock(_ choices: StandardRoomChoices = .init(), _ change: (inout AutomationDraft) -> Void = { _ in }) throws -> StandardLock {
            let den = Self.locked { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { change(&drafts[index]) } }
            return StandardLock.of(try #require(den.home.room?.automations.first { $0.id == Sample.lights }), occupancy: sensors, choices: choices, onlyHours: true)
        }
        #expect(try lock() == .unlocked)
        #expect(try lock { $0.changesOtherRooms = true } == .fixed("It also acts in other rooms."))
        #expect(try lock { $0.unsupported = ["runs once"] } == .fixed("It has parts this app can’t change: runs once."))
        #expect(try lock { $0.start = .unknown(AutomationMapping.unreadableStart) } == .fixed("\(AutomationMapping.unreadableStart)."))
        var choices = StandardRoomChoices()
        choices.locks[Sample.lights] = true
        #expect(try lock(choices) == .locked)

        // Locked by someone, it's left out of every one of them.
        let den = Self.locked(door: true)
        den.standard.setLocked(true, Sample.lights, in: den.roomID)
        #expect(!den.has(.doorShut) && den.read()?.breakChoices().first { $0.id == Sample.lights }?.why == "It’s locked.")
    }

    @Test func oneThatWouldMoveItsActionsIsLeftOut() throws {
        let den = BedroomBreaksTests.split()
        var room = try #require(den.read())
        room.alwaysMoves = [Sample.lights]
        #expect(room.breakChoices().first { $0.id == Sample.lights }?.why?.contains("move its actions") == true)
    }

    /// A step doesn't show a level beside off, so its own writes would differ from the scene's.
    @Test func whatAStepDoesntShowIsntAChange() {
        var before = TriggerPlan(name: "Example", events: [.presence(characteristicID: "s", detected: false)], writes: [
            .init(channelID: "lamp", field: .power, value: 0), .init(channelID: "lamp", field: .level, value: 40), .init(channelID: "strip", field: .level, value: 20)])
        before.lockedScene = Self.theirs
        func refusal(_ change: (inout AutomationDraft) -> Void) -> String? {
            var draft = AutomationMapping.draft(from: before, triggerID: "t")
            change(&draft)
            let plan = AutomationMapping.keepingActions(AutomationMapping.plan(for: draft), of: before, for: draft, purifiers: [], purifierModes: [])
            return ActionSetOwnership.unappliedChange(from: before, to: plan, isTimer: false, ownsActions: false, hasActionSet: true)
        }
        #expect(refusal { $0.conditions = [Self.gap] } == nil)
        #expect(refusal { $0.steps.reverse() } == nil)
        #expect(refusal { $0.steps[1].level = 30 }?.contains(Self.theirs) == true)
        #expect(refusal { $0.steps.removeLast() } != nil)
        #expect(refusal { $0.sceneName = "Mine" } != nil)
        // One this app may change is written as it always was.
        before.lockedScene = nil
        let draft = AutomationMapping.draft(from: before, triggerID: "t"), plan = AutomationMapping.plan(for: draft)
        #expect(AutomationMapping.keepingActions(plan, of: before, for: draft, purifiers: [], purifierModes: []) == plan)
    }

    // MARK: Not responding (A3)

    @Test(arguments: [true, false]) func aLightThatDoesntRespondStopsNoBreak(_ isTheirs: Bool) async throws {
        let den = isTheirs ? Self.locked(door: true) : BedroomBreaksTests.split(door: true)
        for index in den.home.room?.lights.indices ?? 0..<0 { den.home.room?.lights[index].reachable = false }
        try await edit(den, BreakEdit(new: Self.nap))
        await den.make(try den.plan(.doorShut))
        #expect(has(den, Self.gap) && has(den, Self.open))
        #expect(den.home.saves.count == 2)
    }

    @Test func aSensorItNeedsStillHasToRespond() async throws {
        let den = Self.locked(door: true)
        let index = try #require(den.home.room?.sensors.firstIndex { $0.id == Sample.sensor })
        den.home.room?.sensors[index].accessoryReachable = false
        try await edit(den, BreakEdit(new: Self.nap))
        #expect(den.home.saves.isEmpty && den.result?.lines.first?.hasPrefix("Not responding: ") == true)
        den.home.room?.sensors[index].accessoryReachable = true
        // The door is what the lights would need.
        let door = try #require(den.home.room?.fixtures.firstIndex { $0.id == Sample.door })
        den.home.room?.fixtures[door].reachable = false
        await den.make(try den.plan(.doorShut))
        #expect(den.home.saves.isEmpty && den.result?.lines.first?.contains("Bedroom Door") == true)
    }

    @Test func aChangeToWhatItDoesStillNeedsItsDevices() async throws {
        let den = Den(), plan = try den.plan(.darkLights)
        for index in den.home.room?.lights.indices ?? 0..<0 { den.home.room?.lights[index].reachable = false }
        await den.make(plan)
        #expect(den.home.saves.isEmpty && den.result?.lines.first?.hasPrefix("Not responding: ") == true)
    }

    @Test func aRefusalPutsThemAllBackWhileALightDoesntRespond() async throws {
        let den = Self.locked(), before = den.readings
        for index in den.home.room?.lights.indices ?? 0..<0 { den.home.room?.lights[index].reachable = false }
        (den.home.refuses, den.home.refusesOn) = ("change its conditions", 2)
        try await edit(den, BreakEdit(new: StandardBreak(label: "Nap", from: Self.time(12, 30), to: Self.time(15), stops: [Sample.lights, Sample.occupied])))
        #expect(den.home.saves.count > 2 && den.readings == before)
        #expect(den.result?.state == .unchanged)
    }

    /// iCloud says it's this app's own while it's written, or before Undo.
    @Test func itsSceneIsKnownMeanwhile() async throws {
        func known(_ home: WritableHomeStore) { home.edit(Sample.lights) { ($0.draft.lockedScene, $0.draft.sceneName) = (nil, Self.theirs) } }
        let den = Self.locked(door: true), conditions = den.home[Sample.lights]?.draft.conditions
        den.home.atTheEnd = known
        await den.add(try den.plan(.doorShut))
        #expect(den.result?.isCareful == false && has(den, Self.open))
        await den.undo()
        #expect(den.result?.state == .undone && den.home[Sample.lights]?.draft.conditions == conditions)

        let later = Self.locked(door: true)
        await later.add(try later.plan(.doorShut))
        known(later.home)
        await later.undo()
        #expect(later.result?.state == .undone && later.home[Sample.lights]?.draft.conditions == conditions)
        // One that runs another scene since is still a change.
        let other = Self.locked(door: true)
        await other.add(try other.plan(.doorShut))
        other.home.edit(Sample.lights) { ($0.draft.lockedScene, $0.draft.sceneName) = (nil, "Another") }
        await other.undo()
        #expect(other.result?.isStuck == true)
    }

    // MARK: Which scenes are this app's (A5)

    /// A device with its own IDs for the same home.
    private struct Phone {
        var id: String
        /// What this device made: scene and automation, by its IDs.
        var recorded: [String: String] = [:]
        var home: [String: String]
        var keeper: MadeKeeper

        /// `home`: automations and their scenes, by name.
        init(_ id: String, _ home: [String: String], made: [String] = [], shared: MadeAutomations? = MadeAutomations()) {
            (self.id, self.home, keeper) = (id, home, MadeKeeper(shared: shared))
            for name in made { recorded["\(id)-set-\(name)"] = "\(id)-\(name)" }
        }

        /// The IDs stay with an automation when its name changes.
        var ids: [String: String] = [:]
        func key(_ name: String) -> String { ids[name] ?? name }
        /// Others that run one of its scenes too: their names, and whose scene.
        var alsoRun: [String: String] = [:]
        var sets: [MadeKeeper.HomeSet] {
            func scene(_ name: String) -> MadeKeeper.HomeTrigger.Scene { .init(id: "\(id)-set-\(key(name))", name: home[name] ?? "") }
            return MadeKeeper.sets(of: home.map { .init(id: "\(id)-\(key($0.key))", name: $0.key, scenes: [scene($0.key)]) }
                + alsoRun.map { .init(id: "\(id)-also-\($0.key)", name: $0.key, scenes: [scene($0.value)]) })
        }
        /// This device makes it, or attaches it to a scene that was there.
        @discardableResult mutating func make(_ name: String, _ scene: String, id new: String? = nil, at: Double) -> MadeKeeper.Change? {
            (home[name], ids[name]) = (scene, new)
            recorded["\(id)-set-\(key(name))"] = "\(id)-\(key(name))"
            return keeper.made(sets.filter { $0.trigger == "\(id)-\(key(name))" }, at: Date(timeIntervalSince1970: at))
        }
        @discardableResult mutating func attach(_ name: String, _ scene: String, id new: String? = nil, at: Double) -> MadeKeeper.Change? {
            (home[name], ids[name]) = (scene, new)
            return keeper.attach(.init(id: "\(id)-set-\(key(name))", trigger: "\(id)-\(key(name))", names: Names(automation: name, scene: scene)), at: Date(timeIntervalSince1970: at))
        }
        @discardableResult mutating func remove(_ name: String, at: Double) -> MadeKeeper.Change? {
            let trigger = "\(id)-\(key(name))", before = sets.filter { $0.trigger == trigger }
            home[name] = nil
            return keeper.removed(trigger, before, at: Date(timeIntervalSince1970: at))
        }
        @discardableResult mutating func follow(at: Double = 1000) -> MadeKeeper.Change? { keeper.follow(sets, recorded: recorded, at: Date(timeIntervalSince1970: at)) }
        mutating func rename(_ name: String, to new: String, scene: String) {
            ids[new] = key(name)
            home[name] = nil
            home[new] = scene
        }
        mutating func receive(_ other: Phone) { receive(other.keeper.shared ?? .init()) }
        mutating func receive(_ record: MadeAutomations) { keeper = MadeKeeper(shared: (keeper.shared ?? .init()).merged(with: record), known: keeper.known, attached: keeper.attached) }
        /// The names of the automations it takes for this app's own.
        var owned: Set<String> {
            let owned = keeper.owned(sets).union(recorded.keys)
            return Set(home.keys.filter { owned.contains("\(id)-set-\(key($0))") })
        }
        func has(_ automation: String, _ scene: String) -> Bool { keeper.shared?.has(Names(automation: automation, scene: scene)) == true }
    }

    private static let den = ["Den Lights": "Den Lights Actions", "Den Off": "Den Off Actions", "Den Movie": "Movie Night"]

    @Test func bothNamesAndOneAutomation() {
        var pad = Phone("pad", Self.den, made: ["Den Lights"]), phone = Phone("phone", Self.den)
        pad.follow()
        #expect(phone.owned.isEmpty)
        phone.receive(pad)
        #expect(phone.owned == ["Den Lights"])
        // One of the two names isn't enough.
        for home in [["Den Lights": "Movie Night"], ["Den Movie": "Den Lights Actions"]] {
            var other = Phone("other", home)
            other.receive(pad)
            #expect(other.owned.isEmpty)
        }
        // Two that hash the same can't be told apart.
        var twins = Phone("twins", ["Den Lights": "Den Lights Actions", "den  lights": "Den Lights Actions"])
        twins.receive(pad)
        #expect(twins.owned.isEmpty)
    }

    @Test func onlyAPlainSceneOfOneAutomation() {
        typealias Trigger = MadeKeeper.HomeTrigger
        let scene = Trigger.Scene(id: "s", name: "Scene")
        #expect(MadeKeeper.sets(of: [Trigger(id: "t", name: "One", scenes: [scene])]).map(\.isAlone) == [true])
        #expect(MadeKeeper.sets(of: [Trigger(id: "t", name: "One", scenes: [.init(id: "s", name: "Scene", isUserDefined: false)])]).isEmpty)
        #expect(MadeKeeper.sets(of: [Trigger(id: "t", name: "One", scenes: [scene]), Trigger(id: "u", name: "Two", scenes: [scene])]).map(\.isAlone) == [false, false])
        #expect(MadeKeeper.sets(of: [Trigger(id: "t", name: "One", scenes: [scene, .init(id: "r", name: "Other")])]).map(\.isAlone) == [false, false])
        #expect(MadeKeeper.sets(of: [Trigger(id: "t", name: "One", scenes: [])]).isEmpty)
    }

    // MARK: Merging, renames and deletes (A6)

    @Test func mergesTheSameInAnyOrder() {
        var copies: [MadeAutomations] = []
        for index in 0..<4 {
            var copy = MadeAutomations()
            for name in ["a", "b", "c", "d"].dropFirst(index % 2) {
                copy[Names(automation: name, scene: name)] = .init(at: 100 + (index * 7 + name.utf8.reduce(0) { $0 + Int($1) }) % 3, isGone: (index + name.utf8.count) % 2 == 0 ? true : nil)
            }
            copy[Names(automation: "only \(index)", scene: "s")] = .init(at: index)
            copies.append(copy)
        }
        let all = copies.reduce(MadeAutomations()) { $0.merged(with: $1) }
        for index in 0..<4 {
            #expect(all.has(Names(automation: "only \(index)", scene: "s")))
            let turned = copies[index...] + copies[..<index]
            #expect(turned.reduce(MadeAutomations()) { $0.merged(with: $1) } == all)
            #expect(turned.reversed().reduce(MadeAutomations()) { $1.merged(with: $0) } == all)
        }
        #expect(all.merged(with: all) == all)
        // At the same moment, gone stands on both sides.
        var live = MadeAutomations(), gone = MadeAutomations()
        live[Names(automation: "x", scene: "x")] = .init(at: 5)
        gone[Names(automation: "x", scene: "x")] = .init(at: 5, isGone: true)
        #expect(live.merged(with: gone) == gone && gone.merged(with: live) == gone)
    }

    @Test func aRenameGoesWithIt() {
        var pad = Phone("pad", Self.den, made: ["Den Lights"]), phone = Phone("phone", Self.den)
        pad.follow()
        let old = pad.keeper.shared ?? .init()
        phone.receive(pad)
        phone.follow()
        // Renamed on the phone, which didn't make it: it stays its own there at once.
        phone.rename("Den Lights", to: "Evening", scene: "Evening Actions")
        phone.follow()
        #expect(phone.owned == ["Evening"] && phone.has("Evening", "Evening Actions") && !phone.has("Den Lights", "Den Lights Actions"))
        // An older copy doesn't bring it back, whichever side has it.
        phone.receive(old)
        #expect(!phone.has("Den Lights", "Den Lights Actions"))
        pad.receive(phone)
        // The iPad's HomeKit has yet to hear of it: nothing new is said until then.
        #expect(pad.follow() == nil)
        pad.rename("Den Lights", to: "Evening", scene: "Evening Actions")
        #expect(pad.follow()?.shared == MadeAutomations())
        #expect(pad.keeper.shared == phone.keeper.shared)
        // And back again.
        pad.rename("Evening", to: "Den Lights", scene: "Den Lights Actions")
        pad.follow()
        phone.receive(pad)
        #expect(phone.has("Den Lights", "Den Lights Actions") && !phone.has("Evening", "Evening Actions"))
    }

    /// Each hears of two renames on its own, in its own time, and they end up the same.
    @Test func devicesThatFollowTheSameRenamesAgree() {
        var pad = Phone("pad", Self.den, made: ["Den Lights"]), phone = Phone("phone", Self.den), slow = Phone("slow", Self.den)
        pad.follow()
        for name in ["phone", "slow"] { if name == "phone" { phone.receive(pad); phone.follow() } else { slow.receive(pad); slow.follow() } }
        for (from, to) in [("Den Lights", "Two"), ("Two", "Three")] { pad.rename(from, to: to, scene: to); pad.follow() }
        phone.rename("Den Lights", to: "Two", scene: "Two")
        phone.follow(at: 90000)
        slow.rename("Den Lights", to: "Three", scene: "Three")
        slow.follow(at: 90000)
        let all = [pad, phone, slow].compactMap(\.keeper.shared).reduce(MadeAutomations()) { $0.merged(with: $1) }
        #expect(all.has(Names(automation: "Three", scene: "Three")) && !all.has(Names(automation: "Two", scene: "Two")) && !all.has(Names(automation: "Den Lights", scene: "Den Lights Actions")))
    }

    @Test func twoThatSwapNamesKeepTheirs() {
        var pad = Phone("pad", ["A": "One", "B": "Two"], made: ["A", "B"])
        pad.follow()
        pad.home = ["A": "Two", "B": "One"]
        pad.ids = ["A": "B", "B": "A"]
        pad.follow()
        #expect(pad.has("A", "Two") && pad.has("B", "One"))
        // And back, names and scenes at once.
        pad.home = ["A": "One", "B": "Two"]
        pad.follow()
        #expect(pad.has("A", "One") && pad.has("B", "Two") && !pad.has("A", "Two") && !pad.has("B", "One"))
        #expect(pad.follow() == nil)
    }

    @Test func aDeletedOneStaysGone() throws {
        var pad = Phone("pad", Self.den, made: ["Den Lights", "Den Off"]), phone = Phone("phone", Self.den)
        pad.follow()
        phone.receive(pad)
        phone.follow()
        let removed = phone.remove("Den Lights", at: 2000), change = try #require(removed)
        #expect(change.shared.entries.count == 1 && !phone.has("Den Lights", "Den Lights Actions") && phone.has("Den Off", "Den Off Actions"))
        // The iPad that made it still has it in an older copy, and in a home that hasn't heard.
        phone.receive(pad)
        #expect(!phone.has("Den Lights", "Den Lights Actions"))
        pad.receive(phone)
        #expect(pad.follow(at: 5000) == nil && !pad.has("Den Lights", "Den Lights Actions"))
        // A new one by the same names is another, whatever the clock says.
        phone.make("Den Lights", "Den Lights Actions", id: "new", at: 10)
        pad.receive(phone)
        #expect(pad.has("Den Lights", "Den Lights Actions"))
    }

    /// Two automations run its scene: the note of the one it was made for still goes with it.
    @Test func oneWhoseSceneTwoRunGoesToo() {
        var pad = Phone("pad", Self.den, made: ["Den Lights"])
        pad.follow()
        pad.alsoRun = ["Hall": "Den Lights"]
        #expect(pad.follow() == nil && pad.keeper.owned(pad.sets).isEmpty)
        var renamed = pad
        renamed.rename("Den Lights", to: "Evening", scene: "Evening Actions")
        renamed.alsoRun = ["Hall": "Evening"]
        renamed.follow()
        #expect(!renamed.has("Den Lights", "Den Lights Actions") && renamed.has("Evening", "Evening Actions") && !renamed.has("Hall", "Evening Actions"))
        #expect(renamed.keeper.owned(renamed.sets).isEmpty)
        // A device that only heard of it.
        var phone = Phone("phone", Self.den)
        phone.alsoRun = ["Hall": "Den Lights"]
        phone.receive(pad)
        phone.follow()
        #expect(phone.remove("Den Lights", at: 2000) != nil && !phone.has("Den Lights", "Den Lights Actions"))
        #expect(pad.remove("Den Lights", at: 2000) != nil && !pad.has("Den Lights", "Den Lights Actions"))
    }

    /// Deleted before the note of it came, or while iCloud hasn't answered.
    @Test func aDeleteBeatsANoteThatComesLater() throws {
        var pad = Phone("pad", Self.den, made: ["Den Lights"])
        pad.follow()
        for shared in [MadeAutomations(), nil] {
            var phone = Phone("phone", Self.den, shared: shared)
            let removed = phone.remove("Den Lights", at: 2000), change = try #require(removed)
            #expect(!(pad.keeper.shared ?? .init()).merged(with: change.shared).has(Names(automation: "Den Lights", scene: "Den Lights Actions")))
        }
    }

    // MARK: A scene that was there (A5)

    private static let morning = ("Bedroom - Good Morning", "Bedroom Good Morning")

    /// This app made both, they were deleted in Home, and someone made a scene by that name.
    @Test(arguments: [2000.0, 10]) func aSceneThatWasThereIsNeverTaken(at: Double) {
        let (name, scene) = Self.morning
        var pad = Phone("pad", [name: scene], made: [name])
        pad.follow()
        let note = pad.keeper.shared ?? .init()
        // The note is there already, or comes later, also when this device's clock is behind.
        let late = Phone("late", [:]), offline = Phone("offline", [:], shared: nil)
        var early = Phone("early", [:])
        early.receive(note)
        for (index, var phone) in [late, early, offline].enumerated() {
            let change = phone.attach(name, scene, at: at)
            #expect(change?.shared.entries.count == 1 && change?.shared.has(Names(automation: name, scene: scene)) == false, "\(index)")
            #expect(phone.owned.isEmpty)
            phone.receive(note)
            #expect(phone.owned.isEmpty, "\(index)")
            phone.follow(at: at)
            #expect(phone.owned.isEmpty && !phone.has(name, scene), "\(index)")
            #expect(phone.follow(at: at) == nil)
            // Nor anywhere else.
            var other = Phone("other", [name: scene])
            other.receive(note)
            other.receive(phone)
            other.follow()
            #expect(other.owned.isEmpty, "\(index)")
        }
    }

    /// The device that first made it says so again, from a home that hasn't heard of any of it.
    @Test func theFirstMakersOldNoteDoesntBringItBack() {
        let (name, scene) = Self.morning
        var phone = Phone("phone", [:]), pad = Phone("pad", [name: scene], made: [name])
        phone.attach(name, scene, at: 2000)
        // It hasn't the phone's yet, and notes later than it.
        pad.follow(at: 5000)
        phone.receive(pad)
        phone.follow(at: 5000)
        #expect(!phone.has(name, scene) && phone.owned.isEmpty)
        pad.receive(phone)
        #expect(pad.follow(at: 6000) == nil && !pad.has(name, scene))
        // It has the phone's, and notes nothing over it.
        var again = Phone("again", [name: scene], made: [name])
        again.receive(phone)
        again.follow(at: 7000)
        #expect(!again.has(name, scene))
        // Its data was deleted, and its home has heard: its own IDs are gone.
        pad.ids[name] = "theirs"
        pad.keeper = MadeKeeper(shared: MadeAutomations(), known: pad.keeper.known)
        #expect(pad.follow(at: 8000) == nil && !pad.has(name, scene))
        // Renamed since, to something this app made once: still the scene that was there.
        var other = MadeAutomations()
        other[Names(automation: "Evening", scene: "Evening Actions")] = .init(at: 9000)
        phone.receive(other)
        phone.rename(name, to: "Evening", scene: "Evening Actions")
        #expect(phone.owned.isEmpty)
        phone.follow()
        #expect(!phone.has("Evening", "Evening Actions"))
    }

    @Test func aHomeThatIsntThereRemovesNothing() {
        var pad = Phone("pad", Self.den, made: ["Den Lights", "Den Off"])
        pad.follow()
        let shared = pad.keeper.shared
        for home in [[:], ["Den Off": "Den Off Actions"]] {
            pad.home = home
            #expect(pad.follow() == nil && pad.keeper.shared == shared)
        }
    }

    /// The scene stayed when its automation was deleted in Home, and another one runs it since.
    @Test func anotherAutomationWithTheSceneIsntFollowed() {
        var pad = Phone("pad", Self.den, made: ["Den Lights"]), phone = Phone("phone", Self.den)
        pad.follow()
        phone.receive(pad)
        phone.follow()
        let set = MadeKeeper.HomeSet(id: "phone-set-Den Lights", trigger: "someone's", names: Names(automation: "Hall", scene: "Den Lights Actions"))
        _ = phone.keeper.follow([set], recorded: [:], at: .now)
        #expect(!phone.has("Hall", "Den Lights Actions") && phone.keeper.owned([set]).isEmpty)
    }

    // MARK: Those already made (A7)

    @Test func whatWasNotedBeforeIsSentOnce() throws {
        var pad = Phone("pad", Self.den, made: ["Den Lights", "Den Off", "Gone"], shared: nil)
        // iCloud hasn't answered: nothing is said, and only what it made is its own, as before.
        #expect(pad.follow() == nil && pad.owned == ["Den Lights", "Den Off"])
        pad.keeper = MadeKeeper(shared: MadeAutomations())
        let first = pad.follow(), change = try #require(first)
        #expect(change.shared.entries.count == 2 && change.shared.entries.values.allSatisfy { $0.at == 1000 && $0.isLive })
        #expect(pad.follow(at: 2000) == nil)
        // Its data was deleted, or it's another account: it's said again.
        pad.keeper = MadeKeeper(shared: MadeAutomations(), known: pad.keeper.known)
        #expect(pad.follow()?.shared == change.shared)
        // What another device made isn't this one's to say again.
        var phone = Phone("phone", Self.den)
        phone.receive(pad)
        phone.follow()
        phone.keeper = MadeKeeper(shared: MadeAutomations(), known: phone.keeper.known)
        #expect(phone.follow() == nil && phone.owned.isEmpty)
    }

    // MARK: The app's own there (A8)

    @Test func itsRowsLockAndSceneAreAsOnTheDeviceThatMadeIt() throws {
        // As it reads until then, and after: `HomeKitStore.plan` gives `sceneName` for one of its own.
        func room(_ isOwn: Bool) -> Den {
            Den { drafts in
                for index in drafts.indices where drafts[index].triggerID != Sample.night {
                    (drafts[index].lockedScene, drafts[index].sceneName) = isOwn ? (nil, Self.theirs) : (Self.theirs, nil)
                }
            }
        }
        let before = room(false), after = room(true)
        #expect(!before.has(.darkLights) || (try? before.plan(.darkLights).changes.isEmpty) == true)
        #expect(try !after.plan(.darkLights).changes.isEmpty && !after.plan(.oneVacant).changes.isEmpty)
        #expect(after.read()?.items.first { $0.id == Sample.occupied }?.lock == .unlocked)
        after.standard.setLocked(true, Sample.occupied, in: after.roomID)
        #expect(after.read()?.items.first { $0.id == Sample.occupied }?.lock == .locked)

        // Its actions can be edited, and its scene goes with it.
        var pad = Phone("pad", Self.den, made: ["Den Lights"]), phone = Phone("phone", Self.den)
        pad.follow()
        phone.receive(pad)
        let owned = phone.keeper.owned(phone.sets)
        #expect(ActionSetOwnership.canChange(setID: "phone-set-Den Lights", isTriggerOwned: false, owned: owned))
        #expect(ActionSetOwnership.removable([("phone-set-Den Lights", false)], recorded: owned, triggersPerSet: ["phone-set-Den Lights": 1]) == ["phone-set-Den Lights"])
        #expect(ActionSetOwnership.removable([("phone-set-Den Movie", false)], recorded: owned, triggersPerSet: ["phone-set-Den Movie": 1]).isEmpty)
    }

    // MARK: Storing and sending it (A4, A6, A9, A10)

    private func makeStore(asked: Bool = true) async throws -> UsageStore {
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        if asked { try await store.askedForShared() }
        return store
    }

    private func change(_ name: String, at: Int = 100) -> MadeKeeper.Change {
        var shared = MadeAutomations()
        shared[Names(automation: name, scene: "\(name) Actions")] = .init(at: at)
        return .init(shared: shared, known: ["SET-\(name)": .init(trigger: "TRIGGER-\(name)", names: Names(automation: name, scene: "\(name) Actions"))])
    }

    private func incoming(_ record: some Encodable, _ fields: Data = Data([7])) throws -> UsageStore.Incoming {
        .init(name: UsageStore.madeName, payload: try UsagePayload.encode(record), systemFields: fields)
    }

    @Test func onlyHashedNamesAreSent() async throws {
        let store = try await makeStore(), change = change("Den Lights")
        #expect(try await store.changeMade(change))
        #expect(await store.pending().saves == [UsageStore.madeName])
        #expect(await store.storedMade() == MadeKeeper(shared: change.shared, known: change.known))
        let outgoing = try #require(await store.outgoing([UsageStore.madeName])[UsageStore.madeName])
        let text = String(decoding: try (outgoing.payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
        for word in ["Den", "Lights", "Actions", "SET", "TRIGGER"] { #expect(!text.contains(word), "\(word)") }
        #expect(text.contains(UsageID.automation("Den Lights")) && text.contains(UsageID.scene("Den Lights Actions")))
        // In the zone and type there are, and only encrypted.
        let record = UsageSync.record(UsageStore.madeName, outgoing)
        #expect(record.recordType == UsageSync.recordType && record.recordID.zoneID == UsageSync.zoneID)
        #expect(record.encryptedValues[UsageSync.payloadKey] as? Data == outgoing.payload && record[UsageSync.payloadKey] == nil)
        // Noted again, nothing is sent again.
        try await store.sent(UsageStore.madeName, payload: outgoing.payload, systemFields: Data([1]))
        #expect(try await store.changeMade(change))
        #expect(await store.pending().saves.isEmpty)
    }

    @Test func nothingIsNotedUntilICloudAnswers() async throws {
        let store = try await makeStore(asked: false)
        #expect(await store.storedMade().shared == nil)
        #expect(try await !store.changeMade(change("Den Lights")))
        #expect(await store.names.isEmpty)
        #expect(await store.pending().saves.isEmpty)
        // A build that isn't signed for the container never gets an answer.
        let sync = UsageSync(store: store, role: .reader) { _, _ in }
        await sync.start()
        #expect(await !sync.fetch())
        #expect(await store.storedMade().shared == nil)
    }

    /// An update of an app that asked for the bedtime scenes only: it has to ask again.
    @Test func oneThatAskedBeforeThisAsksOnceMore() async throws {
        let store = try await makeStore(asked: false)
        try await store.setValue("bedtimesAsked", Data([1]))
        #expect(await store.storedMade().shared == nil)
        #expect(await store.storedBedtimes().isKnown(.waiting))
        try await store.askedForShared()
        #expect(await store.storedMade().shared == MadeAutomations())
    }

    /// Deleted while iCloud hasn't answered, or before that was sent: it's kept until iCloud has it.
    @Test func aDeleteWaitsForICloud() async throws {
        let names = Names(automation: "Den Lights", scene: "Den Lights Actions")
        var gone = MadeAutomations()
        gone[names] = .init(at: 200, isGone: true)
        let delete = MadeKeeper.Change(shared: gone, known: [:], attached: ["TRIGGER": "SCENE"]), theirs = try incoming(change("Den Lights").shared)
        let store = try await makeStore(asked: false)
        _ = try await store.changeMade(delete)
        #expect(await store.names.isEmpty)
        #expect(await store.storedMade().attached == ["TRIGGER": "SCENE"])
        // What comes from iCloud doesn't bring it back, not even until it's asked again.
        try await store.received([theirs], deleted: [])
        #expect(await store.storedMade().shared?.has(names) == false)
        #expect(await store.pending().saves == [UsageStore.madeName])
        // Signed out before it was sent, and in again.
        try await store.clear()
        #expect(await store.storedMade().shared == nil)
        try await store.received([theirs], deleted: [])
        try await store.askedForShared()
        #expect(await store.made()[names]?.isLive == false)
        #expect(await store.pending().saves == [UsageStore.madeName])
        // Once iCloud has it, it's only there.
        let payload = await store.payload(UsageStore.madeName)
        try await store.sent(UsageStore.madeName, payload: payload, systemFields: Data([9]))
        try await store.clear()
        try await store.askedForShared()
        #expect(await store.made() == MadeAutomations())
        #expect(await store.storedMade().attached == ["TRIGGER": "SCENE"])
    }

    /// Something newer is there: what's said here waits for an update of this app.
    @Test func aDeleteWaitsForAnUpdate() async throws {
        let names = Names(automation: "Den Lights", scene: "Den Lights Actions")
        var gone = MadeAutomations(), newer = MadeAutomations()
        gone[names] = .init(at: 200, isGone: true)
        newer.version = 2
        let store = try await makeStore(), theirs = try incoming(newer)
        try await store.received([theirs], deleted: [])
        _ = try await store.changeMade(.init(shared: gone, known: [:]))
        #expect(await store.payload(UsageStore.madeName) == theirs.payload)
        #expect(await store.pending().saves.isEmpty)
        // As the updated app would read it.
        try await store.received([incoming(change("Den Lights").shared)], deleted: [])
        #expect(await store.made()[names]?.isLive == false)
    }

    /// One that's being sent doesn't hold up saving the next.
    @Test func savingDoesntWaitForICloud() async throws {
        let library = UsageLibrary(container: HomeData.container(inMemory: true)), store = try #require(await library.openStore())
        try await store.askedForShared()
        let (stream, hold) = AsyncStream.makeStream(of: Void.self)
        library.sending = { for await _ in stream {} }
        library.saveMade(change("Den Lights"))
        library.saveMade(change("Den Off"))
        for _ in 0..<100 where await store.made().entries.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await store.made().entries.count == 2)
        hold.finish()
    }

    @Test func bothDevicesNotesStand() async throws {
        let pad = try await makeStore(), phone = try await makeStore()
        _ = try await pad.changeMade(change("Den Lights"))
        _ = try await phone.changeMade(change("Den Off"))
        let sync = UsageSync(store: phone, role: .reader) { _, _ in }
        #expect(sync.isSent(UsageStore.madeName) && !sync.isSent("block-1"))
        // The iPad got there first, so iCloud refuses the phone's.
        let first = try incoming(await pad.made(), Data([5]))
        #expect(try await !sync.refused([.init(name: UsageStore.madeName, code: .serverRecordChanged, systemFields: Data([5]), incoming: first)]))
        #expect(await phone.made().entries.count == 2)
        #expect(await phone.pending().saves == [UsageStore.madeName])
        #expect(await phone.outgoing([UsageStore.madeName])[UsageStore.madeName]?.systemFields == Data([5]))
        try await pad.received([incoming(await phone.made())], deleted: [])
        #expect(await pad.made() == phone.made())
        #expect(await pad.pending().saves.isEmpty)
        // The Mac takes it the same way.
        let mac = try await makeStore()
        _ = try await mac.changeMade(change("Hall"))
        try await mac.mergeShared(incoming(await phone.made()))
        #expect(await mac.made().entries.count == 3)
        #expect(await mac.pending().saves == [UsageStore.madeName])
        // The bedtime scenes are apart from it.
        #expect(try await mac.setBedtime("scene", in: "den"))
        #expect(await mac.made().entries.count == 3)
        #expect(await mac.pending().saves == [UsageStore.bedtimesName, UsageStore.madeName])
    }

    @Test func aNewerVersionsIsntWrittenOver() async throws {
        let store = try await makeStore()
        _ = try await store.changeMade(change("Den Lights"))
        var newer = MadeAutomations()
        newer.version = 2
        let theirs = try incoming(newer)
        try await store.received([theirs], deleted: [])
        #expect(await store.storedMade().shared == nil)
        #expect(await store.storedMade().known.count == 1)
        #expect(try await !store.changeMade(change("Den Off")))
        #expect(await store.payload(UsageStore.madeName) == theirs.payload)
        #expect(await store.pending().saves.isEmpty)
        // The rest goes on.
        #expect(try await store.setBedtime("scene", in: "den"))
        // Nothing is this app's but what it made here, and nothing is said.
        var keeper = await store.storedMade()
        #expect(keeper.follow(Phone("pad", Self.den).sets, recorded: ["pad-set-Den Off": "pad-Den Off"], at: .now) == nil)
    }

    @Test func anotherAccountStartsOver() async throws {
        let store = try await makeStore(), sync = UsageSync(store: store, role: .reader) { _, _ in }
        _ = try await store.changeMade(change("Den Lights"))
        try await sync.happened(.switchedAccounts)
        // What the first account had is gone here, and nothing is noted until the second one answers.
        let after = await store.storedMade()
        #expect(after.shared == nil && after.known.count == 1)
        #expect(try await !store.changeMade(change("Den Lights")))
        #expect(await store.names.isEmpty)
        // Deleted in iCloud's settings: what's noted since waits, and isn't dropped.
        try await store.askedForShared()
        _ = try await store.changeMade(change("Den Lights"))
        #expect(try await !sync.refused([.init(name: UsageStore.madeName, code: .userDeletedZone)]))
        #expect(await sync.hasUnsent)
    }

    /// What the home notes is saved in order, and read back to it.
    @Test func theHomeHearsWhatWasSaved() async throws {
        let library = UsageLibrary(container: HomeData.container(inMemory: true)), store = try #require(await library.openStore())
        try await store.askedForShared()
        var read: [MadeKeeper] = []
        library.madeRead = { read.append($0) }
        library.saveMade(change("Den Lights"))
        var second = change("Den Off")
        second.known.merge(change("Den Lights").known) { $1 }
        library.saveMade(second)
        for _ in 0..<200 where read.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // Never the first without the second, which the home knew already.
        #expect(read.first?.shared?.entries.count == 2 && read.first?.known.count == 2)
    }

    /// As an older version takes the record: one it doesn't know. It keeps it as it is, never sends or
    /// deletes it, and the pages don't see it.
    @Test func aRecordThisVersionDoesntKnowIsLeftAlone() async throws {
        let store = try await makeStore()
        let later = UsageStore.Incoming(name: "later", payload: Data([1, 2]), systemFields: Data([3]))
        try await store.received([later], deleted: [])
        let before = await store.pending()
        #expect(before.saves.isEmpty && before.deletes.isEmpty)
        #expect(await store.payload("later") == later.payload)
        #expect(await store.dayNames().isEmpty)
        #expect(await store.firstBlock() == nil)
        #expect(await store.snapshot(0...10).isEmpty)
    }
}
