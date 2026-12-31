import Foundation
import Testing
@testable import HomeApp

/// F3o - One Accent Lights Scene per Room (Q1 to Q12), against made-up homes only.
@MainActor
struct SharedSceneTests {
    typealias Bed = BedroomTemplateTests.Den
    typealias Den = SharedRoomTests.Den
    typealias Sample = SampleBedroom
    typealias Living = SampleLivingRoom
    typealias Step = AutomationDraft.Step

    private static let accentScene = "scene-\(Living.accents)"

    /// The Living Room, split by the TV, with a Lights at Dusk that has a scene of its own.
    private static func den(same: Bool = false, _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
        let den = try Den { drafts in
            drafts = Living.twoSceneDrafts
            if same { drafts[2].steps = drafts[1].steps }
            change(&drafts)
        }
        den.home.room = den.home.room.map { Living.withMainLight($0) }
        den.home.set(den.home.automations)
        den.use { $0.lights = Living.splitUse }
        return den
    }

    /// The Bedroom, split, whose accents' actions are in a scene this app made.
    private static func bed(nap: Bool = false, scene: String = "Bedroom Accent Lights", _ change: @escaping (inout [AutomationDraft]) -> Void = { _ in }) -> Bed {
        let den = BedroomGoByTheTVTests.den(.split, tv: false) { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.accents {
                drafts[index].sceneName = scene
                if nap { drafts[index].conditions.append(Sample.nap.condition) }
            }
            change(&drafts)
        }
        if nap { den.standard.change(den.roomID) { $0.breaks = [Sample.nap] } }
        den.use = RoomDayUse()
        return den
    }

    private func isShared(_ den: Den) -> Bool { den.home.partner(of: Living.dusk) == Living.accents }
    private func scene(_ home: WritableHomeStore, _ id: String) -> String? { home[id].flatMap(home.sceneID) }

    // MARK: The row (Q3, Q4)

    @Test func theSameLevelsAreOneTap() async throws {
        let den = try Self.den(same: true), before = den.home.automations, plan = try den.plan(.oneScene)
        #expect(plan.title == "Use One Accent Lights Scene" && plan.under == Living.dusk && plan.isReady && plan.warnings.isEmpty && plan.addsNow(in: den.home))
        #expect(plan.say.last == "The lights come on as they do now.")
        #expect(plan.lines.count == 3 && plan.lines[0].text.hasSuffix("runs the scene Living Room Accent Lights"), "\(plan.lines.map(\.text))")
        #expect(plan.lines.dropFirst().map(\.text) == ["Renames the accent lights’ scene to Living Room Accent Lights", "Deletes the scene Living Room Dusk Lights"])
        await den.make(plan)
        #expect(den.result?.state == .done && isShared(den) && !den.has(.oneScene))
        #expect([Living.accents, Living.dusk].allSatisfy { den.home[$0]?.draft.sceneName == "Living Room Accent Lights" })
        // When each runs stays the same.
        for id in [Living.accents, Living.dusk] {
            let old = before.first { $0.id == id }?.draft
            #expect(den.home[id]?.draft.start == old?.start && den.home[id]?.draft.conditions == old?.conditions)
        }
        // It reads as it did, and still goes back to a scene of its own.
        await den.undo()
        #expect(den.result?.state == .undone && !isShared(den) && den.home.shares == ["share", "unshare"])
        #expect(den.home.automations == before && den.has(.oneScene))
    }

    @Test func everyDifferenceIsSaidFirst() async throws {
        let den = try Self.den { drafts in
            drafts[1].steps = [.init(channelID: Living.lamp, on: true, level: 55), .init(channelID: Living.strip, on: true, level: 40)]
            drafts[2].steps = [.init(channelID: Living.strip, on: true, level: 25)]
        }
        let before = den.home.automations, plan = try den.plan(.oneScene)
        #expect(plan.warnings == ["The Floor Lamp will also come on at sunset.", "The Light Strip will come on at 40% at sunset, not 25%."])
        #expect(plan.isReady && !plan.addsAsShown)
        await den.standard.add(plan, in: den.home, role: .setup, suggestions: den.suggestions, read: den.read, record: { _, _ in })
        #expect(den.home.shares.isEmpty && den.standard.opened[den.roomID] == .oneScene)
        await den.make(plan)
        #expect(den.home[Living.dusk]?.draft.steps == den.home[Living.accents]?.draft.steps && isShared(den))
        await den.undo()
        #expect(den.home.automations == before)
        let other = try Self.den { $0[1].steps.removeLast() }
        #expect(try other.plan(.oneScene).warnings == ["The Light Strip will no longer come on at sunset."])
        let color = try Self.den(same: true) { $0[2].steps[0].color = .white(kelvin: 2700) }
        #expect(try color.plan(.oneScene).warnings == ["The Floor Lamp will come on in another color at sunset."])
    }

    @Test func dismissedItStaysTwo() throws {
        let den = try Self.den()
        den.standard.dismiss(try den.plan(.oneScene))
        #expect(!den.has(.oneScene) && den.read()?.dismissedRows().contains { $0.row == .oneScene } == true)
    }

    @Test func aNameSomeonePickedStays() async throws {
        let den = try Self.den { $0[1].sceneName = "Cozy" }
        let plan = try den.plan(.oneScene)
        #expect(plan.share?.newName == nil && !plan.lines.contains { $0.text.hasPrefix("Renames") })
        await den.make(plan)
        #expect(den.home[Living.dusk]?.draft.sceneName == "Cozy")
    }

    // MARK: Not then (Q10)

    @Test func onlyTheExactPair() throws {
        func has(_ change: (inout [AutomationDraft]) -> Void) throws -> Bool { try Self.den(change).has(.oneScene) }
        #expect(try has { _ in })
        #expect(try !has { $0[2].steps.append(.init(channelID: Living.fanLight, on: true, level: 100)) }, "a main light at dusk")
        #expect(try !has { $0[1].steps.append(.init(channelID: Living.fanLight, on: true, level: 100)) }, "a main light among the accents")
        #expect(try !has { $0[1].steps.append(.init(channelID: Living.fan, on: true, level: 25)) }, "something else")
        #expect(try !has { $0[1].steps[0].on = false }, "a light it turns off")
        #expect(try !has { $0[1].steps[0].other = "Something 1" }, "a setting this app can't read")
        #expect(try !has { ($0[1].lockedScene, $0[1].sceneName) = ("Theirs", nil) } && !has { ($0[2].lockedScene, $0[2].sceneName) = ("Theirs", nil) }, "someone's own scene")
        #expect(try !has { $0[1].conditions.append(.setInHome(index: 0, fingerprint: "sample")) }, "a condition from the Home app")
        let home = try Self.den()
        home.home.homeMade = [Living.accents]
        #expect(!home.has(.oneScene))
        for id in [Living.accents, Living.dusk] {
            let locked = try Self.den(), off = try Self.den()
            locked.standard.change(locked.roomID) { $0.locks[id] = true }
            #expect(!locked.has(.oneScene), "\(id) locked")
            off.home.set(off.home.automations.map { var one = $0; if one.id == id { one.isEnabled = false }; return one })
            #expect(!off.has(.oneScene), "\(id) off")
        }
        let night = try Self.den()
        night.standard.setLightRole(.nightLight, of: Living.strip, in: night.roomID)
        #expect(!night.has(.oneScene))
    }

    /// A room with only accents has one for the dark, whose scene is shared under the name it has.
    @Test func aRoomWithOnlyAccents() async throws {
        let den = try Self.den(same: true) { drafts in
            drafts[0].steps = drafts[1].steps
            drafts.remove(at: 1)
        }
        den.home.room?.lights.removeAll { [Living.fanLight, Living.reading].contains($0.channels[0].id) }
        for light in [Living.lamp, Living.strip] { den.standard.setLightRole(.secondary, of: light, in: den.roomID) }
        for row in [StandardRow.splitLights] where den.has(row) { den.standard.dismiss(try den.plan(row)) }
        let plan = try den.plan(.oneScene), name = den.home[Living.occupied]?.draft.sceneName
        #expect(plan.share?.ownerID == Living.occupied && plan.share?.newName == nil)
        await den.make(plan)
        #expect(den.home.partner(of: Living.dusk) == Living.occupied && den.home[Living.dusk]?.draft.sceneName == name)
        // Splitting would leave the main lights that scene, so it isn't offered then.
        #expect(!den.has(.splitLights))
    }

    /// Both keep their breaks through the move and back.
    @Test func aBreakGoesWithIt() async throws {
        let den = Self.bed(nap: true) { drafts in
            var dusk = drafts.first { $0.triggerID == Sample.accents }!
            (dusk.triggerID, dusk.name, dusk.sceneName, dusk.start) = ("dusk", StandardKind.dusk.name(in: "Bedroom"), "Bedroom Dusk Lights", .sun(.sunset, offsetMinutes: 0))
            drafts.append(dusk)
        }
        let before = den.home.automations
        await den.make(try den.plan(.oneScene))
        #expect(den.home.partner(of: "dusk") == Sample.accents && den.home["dusk"]?.form == before.first { $0.id == "dusk" }?.form)
        #expect(den.home["dusk"]?.draft.conditions.contains(Sample.nap.condition) == true)
        await den.undo()
        #expect(den.home.automations == before)
    }

    // MARK: Refused, or changed meanwhile

    @Test func arefusedMoveChangesNothing() async throws {
        let den = try Self.den(), before = den.home.automations
        den.home.refuses = "share"
        await den.make(try den.plan(.oneScene))
        #expect(den.home.automations == before && den.result?.state == .unchanged && den.result?.undo == nil)
        // It said no and did it: that's put back.
        den.home.appliesRefused = true
        await den.make(try den.plan(.oneScene))
        #expect(!isShared(den) && den.home.automations == before)
        // It said yes and did nothing.
        let same = try Self.den(same: true)
        same.home.ignoresShares = true
        await same.make(try same.plan(.oneScene))
        #expect(!isShared(same) && same.result?.isCareful == true && same.result?.undo == nil)
    }

    @Test func undoDoesNothingAfterAChange() async throws {
        let den = try Self.den()
        await den.make(try den.plan(.oneScene))
        den.home.edit(Living.accents) { $0.draft.steps[0].level = 10 }
        #expect(den.home[Living.dusk]?.draft.steps[0].level == 10)
        await den.undo()
        #expect(isShared(den) && den.result?.isStuck == true && den.home.shares == ["share"])
        // Refused, it stays shared and can be tried again.
        let refused = try Self.den()
        await refused.make(try refused.plan(.oneScene))
        refused.home.refuses = "unshare"
        await refused.undo()
        #expect(isShared(refused) && refused.result?.state == .left && refused.result?.undo != nil)
        refused.home.refuses = nil
        await refused.undo()
        #expect(!isShared(refused) && refused.result?.state == .undone)
    }

    // MARK: A new one (Q2, Q9)

    @Test(arguments: [false, true]) func aNewOneSharesFromTheStart(_ nap: Bool) async throws {
        let den = Self.bed(nap: nap, scene: "Bedroom Secondary Lights"), before = den.home.automations, plan = try den.plan(.dusk)
        #expect(plan.share?.ownerID == Sample.accents && plan.share?.newName == "Bedroom Accent Lights" && plan.new?.steps == den.home[Sample.accents]?.draft.steps)
        #expect(plan.say.contains { $0.hasPrefix("It’s the same scene as ") } && plan.lines.contains { $0.text == "Renames the accent lights’ scene to Bedroom Accent Lights" })
        #expect(!plan.lines.contains { $0.text.hasPrefix("Adds the scene") })
        await den.make(plan)
        let made = try #require(den.made)
        #expect(den.result?.state == .done && den.home.partner(of: made.id) == Sample.accents && den.home.sets.isEmpty)
        #expect(den.home[Sample.accents]?.draft.sceneName == "Bedroom Accent Lights" && made.form.ids.isEmpty != nap)
        #expect(!den.has(.oneScene) && !den.has(.splitLights))
        await den.undo()
        #expect(den.home.automations == before && den.has(.dusk))
    }

    @Test(arguments: [false, true]) func aRefusedNewOneLeavesTheAccents(_ nap: Bool) async throws {
        for label in ["make it", "change its actions", "turn it on"] {
            let den = Self.bed(nap: nap), before = den.home.automations
            den.home.refuses = label
            await den.make(try den.plan(.dusk))
            #expect(den.home.automations == before && den.home.shares.isEmpty && den.result?.state == .unchanged, "\(label)")
        }
    }

    @Test func otherLightsHaveASceneOfTheirOwn() async throws {
        let den = Self.bed()
        var tweak = StandardTweak()
        tweak.lights = [Sample.ceiling: true]
        #expect(try den.plan(.dusk, tweak).share == nil)
        tweak.lights = [Sample.strip: false]
        let plan = try den.plan(.dusk, tweak)
        #expect(plan.share == nil && plan.new?.steps.map(\.channelID) == [Sample.lamp] && plan.lines.contains { $0.text.hasPrefix("Adds the scene") })
        await den.make(plan)
        #expect(den.home.partner(of: try #require(den.made).id) == nil)
    }

    /// Another device's own light is in the scene, so it's named before it's added (Q11).
    @Test func aHumidifiersLightIsNamed() throws {
        let den = Self.bed { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.accents { drafts[index].steps.append(.init(channelID: Sample.glow, on: true, level: 20)) }
        }
        let index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.glow })
        den.home.room?.lights[index].channels[0].hardware = .anothersOwn
        let plan = try den.plan(.dusk)
        #expect(plan.share != nil && plan.new?.steps.contains { $0.channelID == Sample.glow } == true && !plan.addsAsShown)
        #expect(plan.warnings == ["The Humidifier Light will come on at sunset too, since it’s in that scene."], "\(plan.warnings)")
    }

    // MARK: What follows (Q5 to Q8)

    @Test func aRowThatChangesTheAccentsSaysBoth() async throws {
        let den = try Self.den(same: true) { $0[0].steps.append(.init(channelID: Living.reading, on: true, level: 60)) }
        await den.make(try den.plan(.oneScene))
        den.home.room = den.home.room.map { Living.withLampDimmer($0) }
        let before = den.home.automations, plan = try den.plan(.moveAccents)
        #expect(plan.say.contains { $0.hasSuffix("runs the same scene, so it changes too.") }, "\(plan.say)")
        await den.make(plan)
        #expect(den.result?.state == .done && den.home[Living.dusk]?.draft.steps.contains { $0.channelID == Living.reading } == true)
        #expect(den.home[Living.dusk]?.draft.steps == den.home[Living.accents]?.draft.steps)
        await den.undo()
        #expect(den.home.automations == before && isShared(den))
    }

    @Test func deletingOneSaysTheSceneStays() async throws {
        let den = try Self.den(same: true)
        await den.make(try den.plan(.oneScene))
        let room = try #require(den.home.room), home = den.home.homeAutomations()
        for id in [Living.accents, Living.dusk] {
            let deletion = AutomationDeletion(try #require(room.automations.first { $0.id == id }), in: room, home: home)
            #expect(!deletion.takesScene && deletion.lines == ["The scene Living Room Accent Lights stays, because another automation runs it too."], "\(deletion.lines)")
        }
        #expect(room.automations.first { $0.id == Living.dusk }?.sharedWith == Living.accents && room.automations.first { $0.id == Living.accents }?.sharedWith == Living.dusk)
        #expect(SceneSaveText.changing(runBy: ["B", "A"]) == "A change here changes what A and B do." && SceneSaveText.changing(runBy: ["A"]) == nil)
    }

    @Test func theSharedSceneIsTheAccents() async throws {
        let den = try Self.den(same: true)
        await den.make(try den.plan(.oneScene))
        var room = try #require(den.home.room)
        let scene = RoomScene(id: Self.accentScene, name: "Living Room Accent Lights", kind: .other)
        room.scenes = [scene]
        for automations in [room.automations, room.automations.reversed()] {
            room.automations = automations
            #expect(RoomParts(room, known: [:], bedtimes: nil).part(of: scene) == .secondaryLights)
        }
    }

    /// A suggestion to add a light to the accents says that Lights at Dusk changes too, and works it out so.
    @Test func aSuggestionSaysBoth() async throws {
        let den = try Self.den(same: true)
        func plan() throws -> SuggestionPlan {
            let room = try #require(den.home.room), home = try #require(den.home.homeAutomations()), read = try #require(den.read())
            let light = try #require(read.lights.first { $0.id == Living.reading })
            let use = SuggestionUse(window: 0..<(7 * 86_400), calendar: SuggestionDen.calendar())
            return SuggestionPlan(changes: [.add(automation: Living.accents, [.init(light: Living.reading, on: true, level: 40)])], facts: [.make(light, use: use, in: room, home: home)])
        }
        func turnsOn(_ plan: SuggestionPlan) -> Set<String> { Set(plan.after.filter { $0.steps.contains { $0.channelID == Living.reading } && $0.isChanged }.compactMap(\.id)) }
        let apart = try plan()
        #expect(turnsOn(apart) == [Living.accents] && !apart.cautions.contains { $0.contains("runs the same scene") })
        await den.make(try den.plan(.oneScene))
        let both = try plan()
        #expect(turnsOn(both) == [Living.accents, Living.dusk] && both.cautions.contains { $0.hasSuffix("runs the same scene, so it changes too.") })
        // The scene isn't offered as one of its own.
        #expect(both.facts.allSatisfy { !$0.scenes.contains { $0.id == Self.accentScene } })
    }

    /// Its only light becomes a night light: neither turns it on by itself any more.
    @Test func theLastLightTurnsBothOff() async throws {
        let den = try Self.den { drafts in for index in [1, 2] { drafts[index].steps = [.init(channelID: Living.strip, on: true, level: 40)] } }
        await den.make(try den.plan(.oneScene))
        let room = try #require(den.read()), accents = try #require(room.items.first { $0.id == Living.accents })
        let changes = room.takingOut([[Living.strip]], on: true, of: [accents])
        #expect(changes.map(\.id) == [Living.accents, Living.dusk] && changes.allSatisfy { $0.kind == .turnOff && !$0.isOn })
    }

    /// The scene goes with the last automation that runs it, never before.
    @Test func theSceneGoesWithTheLastOne() {
        for (runners, goes) in [(1, true), (2, false), (3, false)] {
            #expect(ActionSetOwnership.removable([("s", false)], recorded: ["s"], triggersPerSet: ["s": runners]) == (goes ? ["s"] : []))
        }
    }

    // MARK: Whose scene it is (HomeKit's side)

    private typealias Keeper = MadeKeeper
    private static func trigger(_ id: String, _ name: String, _ scenes: [(String, String)]) -> Keeper.HomeTrigger { .init(id: id, name: name, scenes: scenes.map { .init(id: $0.0, name: $0.1) }) }
    private static let accents = trigger("a", "Accents", [("s", "Accent Lights")]), dusk = trigger("d", "Dusk", [("s", "Accent Lights")])
    private static func names(_ automation: String, _ scene: String = "Accent Lights") -> MadeAutomations.Names { .init(automation: automation, scene: scene) }
    private static func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test(arguments: [true, false]) func bothHaveToBeNoted(_ hasCloud: Bool) throws {
        let both = Keeper.sets(of: [Self.accents, Self.dusk]), alone = Keeper.sets(of: [Self.accents])
        var keeper = Keeper(shared: hasCloud ? .init() : nil)
        _ = keeper.made(alone, at: Self.at(10))
        #expect(keeper.pairs(both, recorded: ["s": "a"]).isEmpty)
        #expect(keeper.share(both[1], with: both[0], at: Self.at(20)) != nil)
        #expect(keeper.pairs(both, recorded: [:]).mapValues(Set.init) == ["s": ["a", "d"]] && keeper.owned(both).isEmpty)
        _ = keeper.follow(both, recorded: ["s": "a"], at: Self.at(30))
        #expect(keeper.pairs(both, recorded: [:]).count == 1)
        // A third one, or one that runs something else too, locks it.
        #expect(keeper.pairs(Keeper.sets(of: [Self.accents, Self.dusk, Self.trigger("x", "Third", [("s", "Accent Lights")])]), recorded: [:]).isEmpty)
        #expect(keeper.pairs(Keeper.sets(of: [Self.accents, Self.trigger("d", "Dusk", [("s", "Accent Lights"), ("o", "Other")])]), recorded: [:]).isEmpty)
    }

    @Test func anotherDeviceFollows() throws {
        var pad = Keeper(shared: .init())
        let padSets = Keeper.sets(of: [Self.accents, Self.dusk])
        _ = pad.made(Keeper.sets(of: [Self.accents]), at: Self.at(10))
        _ = pad.share(padSets[1], with: padSets[0], at: Self.at(20))
        // The phone has IDs of its own.
        func phone(_ dusk: String = "Dusk", _ scene: String = "Accent Lights") -> [Keeper.HomeSet] {
            Keeper.sets(of: [Self.trigger("pa", "Accents", [("ps", scene)]), Self.trigger("pd", dusk, [("ps", scene)])])
        }
        var other = Keeper(shared: pad.shared)
        #expect(other.pairs(phone(), recorded: [:]).count == 1)
        _ = other.follow(phone(), recorded: [:], at: Self.at(30))
        // The scene and one automation get new names in the Home app.
        _ = other.follow(phone("Evening", "Cozy"), recorded: [:], at: Self.at(40))
        #expect(other.pairs(phone("Evening", "Cozy"), recorded: [:]).count == 1)
        #expect(other.shared?.has(Self.names("Evening", "Cozy")) == true && other.shared?.has(Self.names("Dusk")) == false)
        _ = pad.follow(padSets, recorded: ["s": "a"], at: Self.at(35))
        let back = Keeper(shared: pad.shared?.merged(with: try #require(other.shared)), known: pad.known, partners: pad.partners)
        #expect(back.pairs(Keeper.sets(of: [Self.trigger("a", "Accents", [("s", "Cozy")]), Self.trigger("d", "Evening", [("s", "Cozy")])]), recorded: [:]).count == 1)
    }

    @Test func eitherCanGoFirst() {
        for gone in ["a", "d"] {
            var keeper = Keeper(shared: .init())
            let both = Keeper.sets(of: [Self.accents, Self.dusk])
            _ = keeper.share(both[1], with: both[0], at: Self.at(20))
            _ = keeper.removed(gone, both.filter { $0.trigger == gone }, at: Self.at(30))
            let left = Keeper.sets(of: [gone == "a" ? Self.dusk : Self.accents])
            #expect(keeper.owned(left) == ["s"] && keeper.partners.isEmpty && keeper.known["s"]?.trigger == left[0].trigger, "\(gone)")
        }
        var keeper = Keeper(shared: .init())
        let both = Keeper.sets(of: [Self.accents, Self.dusk])
        _ = keeper.share(both[1], with: both[0], leaving: .init(id: "old", trigger: "d", names: Self.names("Dusk", "Dusk Lights")), at: Self.at(20))
        #expect(keeper.shared?.has(Self.names("Dusk", "Dusk Lights")) == false)
        _ = keeper.unshare(both[1], at: Self.at(30))
        #expect(keeper.owned(Keeper.sets(of: [Self.accents])) == ["s"] && keeper.shared?.has(Self.names("Dusk")) == false && keeper.pairs(both, recorded: ["s": "a"]).isEmpty)
    }

    @Test func oneForComingInAndOneForTheEvening() {
        let here = [AutomationDraft.Start.presence(sensorID: "s", detected: true)], gone = [AutomationDraft.Start.presence(sensorID: "s", detected: false)]
        let sunset = [AutomationDraft.Start.sun(.sunset, offsetMinutes: 20)], evening = [AutomationDraft.Start.time(TimeOfDay(hour: 18, minute: 0))]
        #expect(SharedScene.isPair(here, sunset) && SharedScene.isPair(sunset, here) && SharedScene.isPair(here, evening))
        #expect(!SharedScene.isPair(here, here) && !SharedScene.isPair(gone, sunset) && !SharedScene.isPair(here, []) && !SharedScene.isPair(here + here, sunset))
        #expect(!SharedScene.isPair(here, [.sun(.sunrise, offsetMinutes: 0)]) && !SharedScene.isPair(here, [.time(TimeOfDay(hour: 7, minute: 0))]))
    }

    /// A part HomeKit refused takes only what that save made with it.
    @Test func aRefusedPartLeavesTheAccents() {
        let there = [("accents", true), ("first", true), ("second", true), ("other", false)].map { (id: $0.0, runsScene: $0.1) }
        #expect(SharedScene.madeBySave(first: "first", there, before: ["accents", "other"]) == ["first", "second"])
        #expect(SharedScene.madeBySave(first: "first", [("first", false), ("new", false)], before: []) == ["first"])
    }

    // MARK: The move, step by step

    /// The way back makes the scene again first: the shared one stays on until that has everything it did.
    @Test(arguments: [1, 2]) func noAnswerOnTheWayBackLosesTheActions(_ parts: Int) async {
        let steps = (0..<parts).flatMap { ["add \($0)", "off \($0)"] } + ["make", "first", "second", "rename"], back = (0..<parts).flatMap { ["back \($0)", "take \($0)"] } + ["unmake", "name"]
        #expect(await SwappingAutomation(parts, isBack: true).move() == nil)
        for step in steps { for answer in [SwappingAutomation.Answer.refused, .worksButSaysNo, .saysYesButDoesnt] {
            for failing in [nil] + back.map(Optional.some) { for way in [SwappingAutomation.Answer.refused, .worksButSaysNo, .saysYesButDoesnt] {
                let home = SwappingAutomation(parts, isBack: true), journal = SaveJournal()
                home.answers[step] = answer
                if let failing { home.answers[failing] = way }
                let isBack = await home.move(journal), said = "\(home.answers) \(home.runs) \(home.sets) \(home.actions)"
                #expect(home.sets.contains("shared"), "\(said)")
                #expect(home.runs.allSatisfy { $0.contains("shared") || $0.contains("own") && home.sets.contains("own") && home.actions == 2 }, "\(said)")
                if let isBack { #expect(isBack == home.isAsItWas, "\(said) \(journal.left)") }
            } }
        } }
    }

    /// Whatever HomeKit answers to any step and each way back, no part is ever without a whole scene, the accent
    /// lights' scene stays, and what isn't back is said.
    @Test(arguments: [1, 2]) func noAnswerLeavesOneWithoutAScene(_ parts: Int) async {
        let forward = (0..<parts).flatMap { ["add \($0)", "off \($0)"] } + ["rename", "remove"], back = (0..<parts).flatMap { ["back \($0)", "take \($0)"] } + ["name"]
        #expect(await SwappingAutomation(parts).move() == nil)
        for step in forward { for answer in [SwappingAutomation.Answer.refused, .worksButSaysNo, .saysYesButDoesnt] {
            for failing in [nil] + back.map(Optional.some) { for way in [SwappingAutomation.Answer.refused, .worksButSaysNo, .saysYesButDoesnt] {
                let home = SwappingAutomation(parts), journal = SaveJournal()
                home.answers[step] = answer
                if let failing { home.answers[failing] = way }
                let isBack = await home.move(journal), said = "\(home.answers) \(home.runs) \(home.sets)"
                #expect(home.sets.contains("shared") && home.runs.allSatisfy { !$0.intersection(home.sets).isEmpty }, "\(said)")
                #expect(home.runs.allSatisfy { $0.isSubset(of: home.sets) }, "\(said)")
                if let isBack { #expect(isBack == home.isAsItWas, "\(said) \(journal.left)") } else { #expect(home.runs.allSatisfy { $0 == ["shared"] }, "\(said)") }
            } }
        } }
    }
}

/// An automation with its parts, moving from its own scene to the shared one.
@MainActor
private final class SwappingAutomation {
    enum Answer { case works, refused, worksButSaysNo, saysYesButDoesnt }
    struct Refused: Error {}

    var answers: [String: Answer] = [:]
    private(set) var runs: [Set<String>]
    private(set) var sets: Set<String>
    private(set) var name = "old"
    /// In its own scene.
    private(set) var actions: Int
    /// Off the shared scene again, as Undo does.
    private let isBack: Bool

    init(_ parts: Int, isBack: Bool = false) {
        (runs, sets, actions, self.isBack) = (Array(repeating: [isBack ? "shared" : "own"], count: parts), isBack ? ["shared"] : ["own", "shared"], isBack ? 0 : 2, isBack)
    }

    private func call(_ step: String, _ change: () -> Void) throws {
        let answer = answers[step] ?? .works
        if answer == .works || answer == .worksButSaysNo { change() }
        if answer == .refused || answer == .worksButSaysNo { throw Refused() }
    }

    var isAsItWas: Bool { runs.allSatisfy { $0 == [isBack ? "shared" : "own"] } && sets == (isBack ? ["shared"] : ["own", "shared"]) && name == "old" }

    /// Nil when it worked, else whether it's all back.
    func move(_ journal: SaveJournal = SaveJournal()) async -> Bool? {
        let (new, old) = isBack ? ("own", "shared") : ("shared", "own")
        do {
            try await SceneSwap(
                make: !isBack ? nil : .init(isDone: { self.sets.contains("own") }, change: { try self.call("make") { self.sets.insert("own") } }, undo: {
                    try self.call("unmake") {
                        self.sets.remove("own")
                        for index in self.runs.indices { self.runs[index].remove("own") }
                    }
                }),
                actions: !isBack ? [] : ["first", "second"].map { name in (name, { try self.call(name) { self.actions += 1 } }) },
                parts: runs.indices.map { index in
                    .init(add: { try self.call("add \(index)") { self.runs[index].insert(new) } }, takeBack: { try self.call("take \(index)") { self.runs[index].remove(new) } },
                          takeOff: { try self.call("off \(index)") { self.runs[index].remove(old) } }, putBack: { try self.call("back \(index)") { self.runs[index].insert(old) } },
                          runsNew: { self.runs[index].contains(new) }, runsOld: { self.runs[index].contains(old) })
                },
                isFilled: { !self.isBack || self.actions == 2 },
                rename: .init(isDone: { self.name != "old" }, change: { try self.call("rename") { self.name = "new" } }, undo: { try self.call("name") { self.name = "old" } }),
                remove: isBack ? nil : { try self.call("remove") { self.sets.remove("own") } }, isGone: { !self.sets.contains("own") }, isFree: { !self.runs.contains { $0.contains("own") } },
                kept: { .init(actionSetID: new, note: "It keeps the new one.") }, pause: {}
            ).run(in: journal)
            return nil
        } catch { return await journal.rollBack() }
    }
}
