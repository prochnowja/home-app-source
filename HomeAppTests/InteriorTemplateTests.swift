import Foundation
import Testing
@testable import HomeApp

/// F3.30 - Match the Template in Interior Rooms (I1 to I11), against made-up homes only.
@MainActor
struct InteriorTemplateTests {
    typealias Sample = SampleMotionRoom
    typealias Step = AutomationDraft.Step
    typealias Condition = AutomationDraft.Condition
    typealias Difference = BedroomTemplate.Difference

    nonisolated private static func below(_ lux: Double) -> Condition { .reading(sensorID: Sample.lux, above: false, value: lux) }
    nonisolated private static let came = AutomationDraft.Start.presence(sensorID: Sample.occupancy, detected: true)
    nonisolated private static let fan = "den-fan", plug = "den-plug"
    nonisolated private static let level = Difference.level.id(Sample.reading), shelf = Difference.level.id(Sample.shelf), dusk = Difference.dusk.id(Sample.shelf), limit = Difference.lux.id(Sample.lux)

    /// The sample Den, with an occupancy sensor or only a motion one.
    @MainActor final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        var bedtimes = UsageBedtimes()
        var pauses: [AutomationPauses] = []
        var roomID: String { home.room?.id ?? "" }

        init(_ state: Sample.State = .matchShared, keepsOwnScene: Bool = true, room change: (inout RoomSnapshot) -> Void = { _ in }, _ drafts: (inout [AutomationDraft]) -> Void = { _ in }) {
            var room = Sample.room(state), all = Sample.drafts(state)
            room.scenes = []
            room.air = [SampleStandardSet.device(fan, "Ceiling Fan", .fan, level: 25), SampleStandardSet.device(plug, "Plug", .outlet, level: nil)]
            change(&room)
            drafts(&all)
            home = WritableHomeStore(all.map { SuggestionDen.automation($0) }, room: room)
            home.isBedroom = false
            standard.setUse(Sample.use(state), in: room.id)
            // Sunset keeps its own scene; `theOthersComeFirst` has that row.
            if state.isShared, keepsOwnScene, let plan = read()?.plan(.oneScene) { standard.dismiss(plan) }
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations()?.marking(pauses) else { return nil }
            var read = StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: RoomChoices()), vocabulary: AutomationVocabulary(room: room),
                                    alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID),
                                    fans: SuggestionFan.all(in: room, choices: RoomChoices()), night: RoomNight.of(room, in: now, bedtimes),
                                    bedtimeKey: bedtimes.scene(in: UsageID.room(room.name)), morningKey: bedtimes.morning(in: UsageID.room(room.name)))
            (read.use, read.sun, read.hasBridgeTV) = (standard.uses[roomID], Sample.sun, standard.bridgeTVs.contains(room.name))
            return read
        }
        var rows: [StandardRow] { read()?.rows().map(\.row) ?? [] }
        func has(_ row: StandardRow) -> Bool { rows.contains(row) }
        func plan(_ tweak: StandardTweak = StandardTweak(), _ row: StandardRow = .matchTemplate) throws -> StandardPlan { try #require(read()?.plan(row, tweak), "\(rows)") }
        func make(_ plan: StandardPlan) async { await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in }) }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        var result: StandardResult? { standard.results[roomID]?.last }
        func level(_ light: String, in id: String) -> Int? { home[id]?.draft.steps.first { $0.channelID == light }?.level }
        func use(_ change: (inout RoomDayUse) -> Void) {
            var use = standard.uses[roomID] ?? RoomDayUse()
            change(&use)
            standard.setUse(use, in: roomID)
        }
        func turnOff(_ id: String) {
            var all = home.automations
            for index in all.indices where all[index].id == id { all[index].isEnabled = false }
            home.set(all)
        }
        /// Two automations on the first one's scene.
        func share(_ owner: String, with other: String) async {
            guard let scene = home[owner].flatMap(home.sceneID), let name = home[owner]?.draft.sceneName else { Issue.record("no scene"); return }
            _ = await home.shareScene(SceneShare(sceneID: scene, ownerID: owner, name: name), with: other)
        }
    }

    nonisolated private static func edit(_ drafts: inout [AutomationDraft], _ id: String, _ change: (inout AutomationDraft) -> Void) {
        for index in drafts.indices where drafts[index].triggerID == id { change(&drafts[index]) }
    }
    /// Everything as the template has it.
    nonisolated private static func match(_ drafts: inout [AutomationDraft]) {
        edit(&drafts, Sample.lights) { $0.conditions = [below(20)]; $0.steps[0].level = 70 }
        for id in [Sample.accents, Sample.sunset] { edit(&drafts, id) { $0.steps[0].level = 50 } }
    }
    private func texts(_ plan: StandardPlan) -> [String] { plan.lights.map(\.text) }
    private static func addTV(_ room: inout RoomSnapshot) { room.televisions = [RoomTelevision(id: "den-tv", name: "Example TV", reachable: true)] }

    // MARK: Which rooms (I1, I2)

    @Test func whichRooms() {
        #expect(Den().read()?.isShared == true && Den().read()?.isInterior == true)
        #expect(Den(.match).read()?.isMotionRoom == true && Den(.match).read()?.isInterior == true)
        let garage = Den(room: { $0.fixtures = [RoomFixture(id: "door", name: "Garage Door", kind: .garageDoor, reachable: true, state: 1, target: 1, writable: true)] })
        let shade = Den(room: { $0.fixtures = [RoomFixture(id: "shade", name: "Shade", kind: .shade, reachable: true, state: 100, target: 100, writable: true)] })
        #expect(garage.read()?.isInterior == false && !garage.has(.matchTemplate) && shade.read()?.isInterior == true)
        let camera = Den(.match, room: { $0.sensors[0].isCameras = true })
        #expect(camera.read()?.isInterior == false && camera.rows.isEmpty)
        #expect(BedroomTemplateTests.Den().read()?.isInterior == false)
    }

    @Test func aTVIsntForThis() {
        for state in [Sample.State.match, .matchShared] {
            let den = Den(state, room: Self.addTV)
            #expect(den.read()?.isInterior == false && !den.has(.matchTemplate))
        }
    }

    @Test func anAppleTVMattersOnlyWithSeveralLights() {
        let several = Den(), one = Den(room: { $0.lights.removeLast() }) { drafts in drafts = [drafts[0]] }
        for den in [several, one] { den.standard.setBridgeTVs([Sample.roomName]) }
        #expect(several.read()?.isInterior == false && !several.has(.matchTemplate))
        #expect(one.read()?.hasOtherTV == true && one.read()?.isInterior == true && one.has(.matchTemplate))
    }

    // MARK: What's different (I3 to I5, I9)

    @Test func aSplitRoom() async throws {
        let den = Den(), before = den.home.automations, plan = try den.plan()
        #expect(den.rows.filter { $0 == .matchTemplate }.count == 1)
        #expect(plan.lights.map(\.id).sorted() == [Self.level, Self.shelf, Self.dusk, Self.limit].sorted())
        #expect(texts(plan).sorted() == ["Dark below 20 lux, now 30", "Reading Lamp at 70%, now 100%", "Shelf Lights at 50%, now 30%", "Shelf Lights at dusk at 50%, now 20%"])
        #expect(plan.isReady && plan.lux == 20 && plan.closed == "4 things are different" && plan.kept.isEmpty && plan.new == nil)
        #expect(plan.say == ["In this room, main lights come on at 70% when it’s darker than 20 lux, and accent lights at 50%.", "These are different here. Everything else stays as it is."])
        #expect(den.home.saves.isEmpty)
        await den.make(plan)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        #expect(den.level(Sample.reading, in: Sample.lights) == 70 && den.level(Sample.shelf, in: Sample.accents) == 50 && den.level(Sample.shelf, in: Sample.sunset) == 50)
        #expect(den.home[Sample.lights]?.draft.conditions == [Self.below(20)])
        // The accents stay without a limit, and Vacant as it was (I5).
        #expect(den.home[Sample.accents]?.draft.conditions.isEmpty == true && den.home[Sample.vacant] == before.first { $0.id == Sample.vacant })
        #expect(!den.has(.matchTemplate))
        await den.undo()
        #expect(den.home.automations == before && den.has(.matchTemplate))
    }

    @Test func theOthersComeFirst() async throws {
        let den = Den(keepsOwnScene: false)
        #expect(den.has(.oneScene) && !den.has(.matchTemplate))
        await den.make(try den.plan(StandardTweak(), .oneScene))
        #expect(!den.has(.oneScene) && den.has(.matchTemplate), "\(den.rows)")
    }

    @Test func oneThatMatchesHasNoRow() {
        #expect(!Den(room: { _ in }) { Self.match(&$0) }.has(.matchTemplate))
        // A dimmer rounds.
        #expect(!Den(room: { _ in }) { Self.match(&$0); Self.edit(&$0, Sample.lights) { $0.steps[0].level = 72 } }.has(.matchTemplate))
        #expect(Den(room: { _ in }) { Self.match(&$0); Self.edit(&$0, Sample.lights) { $0.steps[0].level = 73 } }.has(.matchTemplate))
    }

    /// One for both lights, which also runs a fan and a plug.
    @Test func anUnsplitRoomKeepsTheRest() async throws {
        let den = Den(room: { _ in }) { drafts in
            var one = AutomationDraft(triggerID: "one", name: "Room On", start: Self.came, conditions: [Self.below(17), .between(TimeOfDay(hour: 6, minute: 0), TimeOfDay(hour: 23, minute: 0))])
            one.steps = [Step(channelID: Self.fan, on: true, level: 25), Step(channelID: Sample.reading, on: true, level: 50), Step(channelID: Sample.shelf, on: true), Step(channelID: Self.plug, on: true)]
            drafts = [one]
        }
        #expect(!den.has(.splitLights))
        let plan = try den.plan(), before = try #require(den.home["one"]?.draft)
        #expect(texts(plan) == ["Reading Lamp at 70%, now 50%", "Shelf Lights at 50%, now on", "Dark below 20 lux, now 17"])
        await den.make(plan)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        let after = try #require(den.home["one"]?.draft)
        #expect(after.steps.map(\.channelID) == before.steps.map(\.channelID) && after.steps[0] == before.steps[0] && after.steps[3] == before.steps[3])
        #expect(after.steps[1].level == 70 && after.steps[2].level == 50 && after.start == before.start)
        #expect(after.conditions == [Self.below(20), before.conditions[1]])
    }

    @Test func aMotionRoom() async throws {
        let den = Den(.match), before = den.home.automations, plan = try den.plan()
        #expect(den.rows == [.lightsLeftOn, .matchTemplate])
        // The Fairy Lights only turn on and off.
        #expect(texts(plan) == ["Reading Lamp at 70%, now 50%", "Table Lamp at 70%, now 30%", "Dark below 20 lux, now 30"])
        #expect(plan.say.first == "In this room, main lights come on at 70% when it’s darker than 20 lux.")
        await den.make(plan)
        #expect(den.result?.state == .done && den.rows == [.lightsLeftOn])
        #expect(den.home[Sample.lights]?.draft.turnOffAfterMinutes == 10)
        await den.undo()
        #expect(den.home.automations == before)
        #expect(Den(.silent).rows.isEmpty)
    }

    @Test func severalLimitsAreOneItem() async throws {
        let den = Den(room: { _ in }) { drafts in
            Self.match(&drafts)
            Self.edit(&drafts, Sample.lights) { $0.conditions = [Self.below(30)] }
            Self.edit(&drafts, Sample.accents) { $0.conditions = [Self.below(15)] }
            Self.edit(&drafts, Sample.sunset) { $0.conditions.append(Self.below(20)) }
        }
        let plan = try den.plan()
        #expect(texts(plan) == ["Dark below 20 lux, now \(SuggestionText.list(["15", "20", "30"]))"])
        #expect(Set(plan.changes.map(\.id)) == [Sample.accents, Sample.lights])
        // Another one goes to all of them.
        var tweak = StandardTweak()
        tweak.lux = 25
        await den.make(try den.plan(tweak))
        #expect(den.result?.state == .done)
        #expect([Sample.lights, Sample.accents, Sample.sunset].allSatisfy { den.home[$0]?.draft.conditions.contains(Self.below(25)) == true })
        // Picked, so it isn't asked about again (I10).
        #expect(!den.has(.matchTemplate))
    }

    @Test func aLimitOnlyAtSunset() throws {
        let den = Den(room: { _ in }) { drafts in
            Self.match(&drafts)
            Self.edit(&drafts, Sample.lights) { $0.conditions = [] }
            Self.edit(&drafts, Sample.sunset) { $0.conditions.append(Self.below(40)) }
        }
        let plan = try den.plan()
        #expect(texts(plan) == ["Dark below 20 lux, now 40"] && plan.changes.map(\.id) == [Sample.sunset])
    }

    @Test func noLimitIsAdded() async throws {
        let den = Den(room: { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.conditions = [] } }, plan = try den.plan()
        #expect(plan.lux == nil && !plan.lights.contains { $0.id == Self.limit })
        #expect(plan.say.first == "In this room, main lights come on at 70%, and accent lights at 50%.")
        await den.make(plan)
        #expect(den.home[Sample.lights]?.draft.conditions.isEmpty == true)
        // Above a level isn't a limit for the dark.
        let other = Den(room: { _ in }) { drafts in Self.match(&drafts); Self.edit(&drafts, Sample.lights) { $0.conditions = [.reading(sensorID: Sample.lux, above: true, value: 50)] } }
        #expect(!other.has(.matchTemplate))
    }

    /// At sunset on the accent lights' scene there's one level for both, and its own limit.
    @Test func aSharedSceneAtSunset() async throws {
        let den = Den(room: { _ in }) { drafts in Self.edit(&drafts, Sample.sunset) { $0.conditions.append(Self.below(40)) } }
        await den.share(Sample.accents, with: Sample.sunset)
        #expect(den.home.partner(of: Sample.sunset) == Sample.accents)
        let before = den.home.automations, plan = try den.plan()
        #expect(plan.lights.map(\.id).sorted() == [Self.level, Self.shelf, Self.limit].sorted())
        await den.make(plan)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        #expect(den.level(Sample.shelf, in: Sample.accents) == 50 && den.level(Sample.shelf, in: Sample.sunset) == 50)
        #expect(den.home[Sample.sunset]?.draft.conditions.contains(Self.below(20)) == true && den.home.partner(of: Sample.sunset) == Sample.accents)
        await den.undo()
        #expect(den.result?.state == .undone, "\(den.result?.lines ?? [])")
        #expect(den.home.automations == before)
    }

    @Test func whatIsLeftOutOfIt() throws {
        for role in [LightRole.nightLight, .leftOut] {
            let den = Den()
            den.standard.change(den.roomID) { $0.lightRoles[Sample.reading] = role }
            #expect(try !den.has(.matchTemplate) || !den.plan().lights.contains { $0.id == Self.level }, "\(role)")
        }
        // Another device's own light.
        let part = Den(room: { $0.lights[1].roomLightByDefault = false })
        #expect(try !part.plan().lights.contains { $0.id == Self.shelf })
        // One that was made an accent goes by the accents' level.
        let accent = Den()
        accent.standard.change(accent.roomID) { $0.lightRoles[Sample.reading] = .secondary }
        let read = try #require(accent.read()), lamp = try #require(read.lights.first { $0.id == Sample.reading })
        #expect(read.templateLevel(for: lamp) == 50)
    }

    // MARK: Ones that can't change (I5, I6)

    @Test func aSceneThatIsntThisApps() async throws {
        let den = Den(room: { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.lockedScene = "Evening Lights"; $0.sceneName = nil } }
        let before = den.home.automations, plan = try den.plan()
        #expect(plan.lights.map(\.id) == [Self.shelf, Self.dusk, Self.limit], "\(texts(plan))")
        #expect(plan.kept.map(\.id) == [Sample.lights] && plan.kept.first?.why == "Left as it is. It runs the scene Evening Lights, which this app didn’t make.")
        await den.make(plan)
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
        #expect(den.home[Sample.lights]?.draft.conditions == [Self.below(20)] && den.level(Sample.reading, in: Sample.lights) == 100)
        // Its level alone is no row.
        #expect(!den.has(.matchTemplate))
        await den.undo()
        #expect(den.home.automations == before)
        // Nothing is said about one whose level is right.
        let right = Den(room: { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.lockedScene = "Evening Lights"; $0.sceneName = nil; $0.steps[0].level = 70 } }
        #expect(try right.plan().kept.isEmpty)
    }

    /// A light that isn't responding doesn't hold up a change to only the limit.
    @Test func aLockedScenesDevicesDontMatter() async throws {
        let den = Den(room: { $0.lights[0].reachable = false }) { drafts in
            Self.match(&drafts)
            Self.edit(&drafts, Sample.lights) { $0.lockedScene = "Evening Lights"; $0.sceneName = nil; $0.conditions = [Self.below(30)] }
        }
        await den.make(try den.plan())
        #expect(den.result?.state == .done, "\(den.result?.lines ?? [])")
    }

    @Test func oneMadeInTheHomeAppMovesFirst() async throws {
        for state in [Sample.State.match, .matchShared] {
            let den = Den(state, room: { _ in }) { drafts in Self.edit(&drafts, Sample.lights) { $0.sceneName = nil } }
            den.home.homeMade = [Sample.lights]
            #expect(den.has(.convert(Sample.lights)) && !den.has(.matchTemplate), "\(den.rows)")
            await den.make(try den.plan(StandardTweak(), .convert(Sample.lights)))
            #expect(den.has(.matchTemplate), "\(den.rows)")
        }
    }

    @Test func lockedPausedOrSwitchedOff() throws {
        let locked = Den()
        locked.standard.setLocked(true, Sample.lights, in: locked.roomID)
        #expect(try locked.plan().kept.map(\.id) == [Sample.lights] && Set(locked.plan().changes.map(\.id)) == [Sample.accents, Sample.sunset])
        let paused = Den()
        paused.pauses = [AutomationPauses(triggers: [Sample.accents: .now.addingTimeInterval(3600)])]
        paused.turnOff(Sample.accents)
        #expect(try paused.plan().kept.map(\.id) == [Sample.accents] && !paused.plan().changes.contains { $0.id == Sample.accents })
        let off = Den()
        off.turnOff(Sample.accents)
        #expect(try off.plan().kept.isEmpty && !off.plan().changes.contains { $0.id == Sample.accents })
    }

    // MARK: Main lights that are switched off (I7, I8)

    @Test func aSwitchedOffMainStaysOff() async throws {
        let den = Den()
        den.turnOff(Sample.lights)
        #expect(!den.has(.darkLights) && !den.has(.splitLights))
        let plan = try den.plan()
        #expect(plan.lights.map(\.id) == [Self.shelf, Self.dusk] && plan.say.first == "In this room, accent lights come on at 50%.")
        await den.make(plan)
        #expect(den.result?.state == .done && den.home[Sample.lights]?.isEnabled == false && den.level(Sample.reading, in: Sample.lights) == 100)
    }

    /// Whatever the two are called, neither row brings the main light back, and Match isn't held up.
    @Test func norOneOfAnotherName() throws {
        let off = Den(room: { _ in }) { drafts in
            Self.edit(&drafts, Sample.lights) { $0.name = "Big Light" }
            Self.edit(&drafts, Sample.accents) { $0.name = "Shelf On" }
        }
        off.use { $0.lights = [Sample.reading: .init(days: 24, used: 20, dark: 18), Sample.shelf: .init(days: 24, used: 20, dark: 18)] }
        off.turnOff(Sample.lights)
        #expect(!off.has(.darkLights) && !off.has(.splitLights) && off.has(.matchTemplate), "\(off.rows)")
        // With another main light that comes on, only the one that's off isn't offered.
        let both = Den(room: { $0.lights.append(SampleStandardSet.device("den-floor", "Floor Lamp", .light, level: 70)) }) { drafts in
            Self.edit(&drafts, Sample.lights) { $0.name = "Big Light" }
            Self.edit(&drafts, Sample.accents) { $0.name = "Shelf On"; $0.steps.append(Step(channelID: "den-floor", on: true, level: 70)) }
        }
        both.turnOff(Sample.lights)
        #expect(both.has(.splitLights) || both.has(.darkLights), "\(both.rows)")
        for row in [StandardRow.darkLights, .splitLights] { #expect(both.read()?.plan(row)?.lights.contains { $0.id == Sample.reading } != true) }
    }

    // MARK: On purpose (I10)

    @Test func eachCanBeLeftOut() async throws {
        for id in [Self.level, Self.shelf, Self.dusk, Self.limit] {
            let den = Den()
            var tweak = StandardTweak()
            tweak.lights[id] = false
            let plan = try den.plan(tweak)
            #expect(plan.lights.count == 4 && plan.isReady)
            await den.make(plan)
            #expect(den.result?.state == .done && !den.has(.matchTemplate), "\(id)")
            #expect((den.level(Sample.reading, in: Sample.lights) == 100) == (id == Self.level) && (den.level(Sample.shelf, in: Sample.accents) == 30) == (id == Self.shelf))
            #expect((den.level(Sample.shelf, in: Sample.sunset) == 20) == (id == Self.dusk) && (den.home[Sample.lights]?.draft.conditions == [Self.below(30)]) == (id == Self.limit))
        }
        var none = StandardTweak()
        none.lights = [Self.level: false, Self.shelf: false, Self.dusk: false, Self.limit: false]
        #expect(try !Den().plan(none).isReady)
    }

    @Test func aPickedLevelStays() async throws {
        let den = Den()
        var tweak = StandardTweak()
        tweak.levels[Self.level] = 85
        await den.make(try den.plan(tweak))
        #expect(den.level(Sample.reading, in: Sample.lights) == 85 && !den.has(.matchTemplate))
    }

    @Test func dismissedAndBroughtBack() throws {
        for state in [Sample.State.match, .matchShared] {
            let den = Den(state), plan = try den.plan()
            den.standard.dismiss(plan)
            #expect(!den.has(.matchTemplate))
            let kept = try #require(den.read()?.dismissedRows().first { $0.row == .matchTemplate })
            den.standard.bringBack(kept)
            #expect(den.has(.matchTemplate) && den.home.saves.isEmpty)
        }
    }

    // MARK: New rows (I11)

    @Test func newLightsStartFromTheTemplate() throws {
        let den = Den(room: { _ in }) { $0 = [] }, plan = try den.plan(StandardTweak(), .darkLights)
        #expect(plan.lux == 20)
        #expect(plan.lights.first { $0.id == Sample.reading }?.level == 70 && plan.lights.first { $0.id == Sample.shelf }?.level == 50)
        // A room with a TV goes by what the light says, as before.
        let tv = Den(room: Self.addTV) { $0 = [] }
        #expect(try tv.plan(StandardTweak(), .darkLights).lights.first { $0.id == Sample.shelf }?.level == 30)
        // One that's there already is kept in a new row.
        let known = Den(room: { _ in }) { $0 = [AutomationDraft(triggerID: "one", name: "Sunset", start: .sun(.sunset, offsetMinutes: 0), conditions: [Self.below(30)], steps: [Step(channelID: Sample.reading, on: true, level: 70)])] }
        #expect(try known.plan(StandardTweak(), .darkLights).lux == 30)
    }
}
