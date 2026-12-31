import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F3.17 - Scenes You Run Yourself, on the Timeline (H1 to H11), against a made-up home only.
@MainActor
struct HandScenesTests {
    typealias Shared = SharedRoomTests.Den
    typealias Bedroom = BedroomTemplateTests.Den
    typealias Sample = SampleLivingRoom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static let calendar = SuggestionDen.calendar()
    /// May 28, noon: the first of the 28 days is May 1.
    private static let now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(28, 12)))
    nonisolated private static let steps: [AutomationDraft.Step] = [.init(channelID: "living-lamp", on: true, level: 20), .init(channelID: "living-strip", on: true, level: 60)]

    private static func runs(_ times: [(day: Int, hour: Int, minute: Int)], month: Int = 5) -> [UsageSceneRun] {
        times.map { UsageSceneRun(at: SuggestionDen.at($0.day, $0.hour, $0.minute, month: month), isLikely: true) }
    }
    private static func read(_ runs: [UsageSceneRun], _ scene: HandScene = HandScene(id: "tv", name: "Watch TV", sets: []), isWatching: Bool = true, now: Date? = nil) -> HandSceneRuns {
        let now = now ?? Self.now
        return HandSceneRuns.of(scene, runs, days: UsageDate.last(HandSceneRuns.lookBack, endingWith: now, calendar: calendar), isWatching: isWatching, now: now, calendar: calendar)
    }
    private static func timing(_ times: [(day: Int, hour: Int, minute: Int)]) -> HandSceneRuns.Timing { read(runs(times)).timing }

    private static func den(_ id: String = "tv", _ name: String = "Watch TV", _ steps: [AutomationDraft.Step] = steps, _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Shared {
        let den = try Shared(change)
        add(id, name, steps, to: den.home)
        return den
    }
    private static func add(_ id: String, _ name: String, _ steps: [AutomationDraft.Step], to home: WritableHomeStore) {
        home.room?.scenes.append(RoomScene(id: id, name: name, kind: .other))
        home.scenes.append(.init(id: id, name: name, steps: steps))
    }
    private static func ids(_ den: Shared) -> [String] { den.read()?.handScenes.map(\.id) ?? [] }
    private static func automation(_ id: String, _ start: AutomationDraft.Start, scene: String? = nil) -> HomeAutomations.Automation {
        var draft = AutomationDraft(triggerID: id, name: id, start: start, steps: steps)
        draft.lockedScene = scene
        return SuggestionDen.automation(draft)
    }

    // MARK: The usual time (H2)

    @Test func theMiddleOfItsDays() {
        #expect(Self.timing([(20, 19, 4), (22, 18, 50), (25, 19, 21)]) == .usual(Self.time(19, 5), days: 3))
        // Twice on a day is one day, by its first.
        #expect(Self.timing([(20, 19, 0), (20, 20, 30), (22, 19, 0), (25, 19, 0)]) == .usual(Self.time(19), days: 3))
    }

    @Test func tooFewDays() {
        #expect(Self.timing([(25, 19, 0)]) == .few(1))
        #expect(Self.timing([(25, 19, 0), (25, 19, 40), (26, 19, 0)]) == .few(2))
        #expect(Self.timing([]) == .unseen)
    }

    @Test func tooFarApart() {
        #expect(Self.timing([(20, 17, 0), (22, 18, 0), (25, 20, 0)]) == .usual(Self.time(18), days: 3))
        #expect(Self.timing([(20, 17, 0), (22, 18, 0), (25, 20, 1)]) == .different)
        #expect(Self.timing([(20, 9, 0), (22, 15, 0), (25, 21, 0)]) == .different)
        // Run again late one evening, it's still usually at 7.
        #expect(Self.timing([(20, 19, 0), (22, 19, 0), (22, 23, 30), (25, 19, 0)]) == .usual(Self.time(19), days: 3))
    }

    /// One odd day is left out, and the days it says are the others.
    @Test func oneOddDay() {
        let evenings = (10...19).map { (day: $0, hour: 19, minute: 0) }
        #expect(Self.timing([(20, 19, 0), (22, 19, 5), (24, 19, 10), (25, 14, 0)]) == .usual(Self.time(19, 5), days: 3))
        // Two that agree aren't enough to say which one is odd.
        #expect(Self.timing([(20, 19, 0), (22, 19, 0), (25, 14, 0)]) == .different)
        #expect(Self.timing(evenings + [(25, 14, 0)]) == .usual(Self.time(19), days: 10))
        // Its later run at the usual time doesn't make it one of the others.
        #expect(Self.timing(evenings + [(25, 9, 0), (25, 19, 0)]) == .usual(Self.time(19), days: 10))
        #expect(Self.timing(evenings + [(24, 14, 0), (25, 14, 0)]) == .different)
        #expect(Self.timing(evenings + [(24, 9, 0), (25, 14, 0)]) == .different)
        // Within 3 hours none is left out.
        #expect(Self.timing(evenings + [(25, 16, 0)]) == .usual(Self.time(19), days: 11))
    }

    @Test func oneOddDayAroundMidnight() {
        // An odd one after midnight belongs to the evening before.
        #expect(Self.timing([(20, 20, 0), (21, 20, 0), (22, 20, 0), (25, 0, 30)]) == .usual(Self.time(20), days: 3))
        // The others on both sides of it, with an odd afternoon.
        #expect(Self.timing([(20, 23, 50), (22, 0, 10), (22, 23, 55), (25, 0, 0), (26, 15, 0)]) == .usual(Self.time(23, 55), days: 4))
        #expect(Self.timing([(20, 23, 50), (22, 0, 10), (22, 23, 55), (25, 9, 0), (26, 15, 0)]) == .different)
    }

    @Test func aroundMidnight() {
        // The 20th's evening twice, and each of the others once.
        #expect(Self.timing([(20, 23, 50), (21, 0, 20), (22, 23, 40), (25, 0, 10)]) == .usual(Self.time(23, 50), days: 3))
        #expect(Self.timing([(20, 23, 50), (21, 0, 20)]) == .few(1))
        #expect(Self.timing([(21, 0, 5), (22, 23, 55), (25, 0, 15)]) == .usual(Self.time(0, 5), days: 3))
    }

    @Test func onlyTheLast28Days() {
        let old = Self.runs([(28, 9, 0), (29, 9, 0), (30, 9, 0)], month: 4)
        #expect(Self.read(old).timing == .unseen)
        #expect(Self.read(old + Self.runs([(1, 19, 0), (2, 19, 0)])).timing == .few(2))
        #expect(Self.read(old + Self.runs([(1, 19, 0), (2, 19, 0), (3, 19, 0)])).timing == .usual(Self.time(19), days: 3))
        // Nor what's still to come.
        #expect(Self.read(Self.runs([(28, 13, 0)])).timing == .unseen)
    }

    @Test func overAClockChange() {
        // The clocks go forward on March 8.
        let now = Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(10, 12, month: 3)))
        #expect(Self.read(Self.runs([(6, 19, 0), (7, 19, 0), (8, 19, 0), (9, 19, 0)], month: 3), now: now).timing == .usual(Self.time(19), days: 4))
    }

    @Test func itsOwnLastRunCountsOnce() {
        let scene = HandScene(id: "tv", name: "Watch TV", sets: [], lastRun: Date(timeIntervalSince1970: TimeInterval(SuggestionDen.at(26, 19))))
        #expect(Self.read([], scene).timing == .few(1))
        #expect(Self.read(Self.runs([(25, 19, 0), (26, 19, 1)]), scene).timing == .few(2))
        #expect(Self.read(Self.runs([(24, 19, 0), (25, 19, 0)]), scene).timing == .usual(Self.time(19), days: 3))
    }

    // MARK: Why there's no time (H3, H11)

    @Test func whyThereIsNoTime() {
        #expect(Self.read([], isWatching: false).timing == .unwatched)
        #expect(Self.read([], HandScene(id: "one", name: "One", sets: [], canBeSeen: false)).timing == .tooSmall)
        #expect(Self.read(Self.runs([(20, 19, 0), (22, 19, 0), (25, 19, 0)]), HandScene(id: "tv", name: "Watch TV", sets: [], isAlone: false)).timing == .sharesName)
        #expect(HandSceneRuns.unrecorded([HandScene(id: "tv", name: "Watch TV", sets: [])])["tv"]?.timing == .unrecorded)
        // Every one says something in Setup, and what was recorded is only for Setup.
        for timing in [HandSceneRuns.Timing.few(1), .few(2), .unseen, .unwatched, .unrecorded, .sharesName, .tooSmall] {
            let runs = HandSceneRuns(timing: timing)
            #expect(runs.usual == nil && runs.text(showsRecord: true)?.isEmpty == false && runs.text(showsRecord: false) == nil)
        }
        #expect(HandSceneRuns(timing: .few(1)).text(showsRecord: true) == "Ran on 1 day so far")
        #expect(HandSceneRuns(timing: .different).text(showsRecord: false) == "At different times")
        let usual = HandSceneRuns(timing: .usual(Self.time(19), days: 11))
        #expect(usual.text(showsRecord: true) == "Usually, 11 of the last 28 days")
        #expect(usual.text(showsRecord: false) == "Usually around \(SuggestionText.time(Self.time(19)))")
    }

    @Test func beforeTheRecorderSavesThem() {
        var blocks = UsageBlocks()
        let at = SuggestionDen.at(20, 20), bedtime = UsageID.scene("Bedtime")
        blocks.append("light", "on", from: at - 3600, to: at + 3600, value: 1, changed: true, app: nil)
        blocks.addRun(bedtime, at: at, isLikely: true)
        #expect(!UsageHistory(Array(blocks.loaded.values)).hasLikelyRun(besides: [bedtime]))
        blocks.addRun(UsageID.scene("Watch TV"), at: at + 60, isLikely: true)
        #expect(UsageHistory(Array(blocks.loaded.values)).hasLikelyRun(besides: [bedtime]))
    }

    @Test func whatIsTooLittleToTell() {
        func scene(_ steps: [AutomationDraft.Step], also: [HomeAutomations.Other] = []) -> HomeAutomations.Scene {
            var scene = HomeAutomations.Scene(id: "", name: "", steps: steps)
            scene.alsoSets = also
            return scene
        }
        #expect(!scene([.init(channelID: "a", on: false)]).canBeSeen)
        #expect(scene([.init(channelID: "a", on: true, level: 20)]).canBeSeen)
        #expect(scene([.init(channelID: "a", on: false), .init(channelID: "b", on: false)]).canBeSeen)
        // Not certain, so it isn't said.
        #expect(scene([.init(channelID: "a", on: false, other: "something")]).canBeSeen)
    }

    /// What its page offers beyond the scene (F3.34): the same from its row and from the scene selector.
    @Test func whatItsPageOffers() throws {
        let den = try Self.den(), day = try #require(den.read()), scene = try #require(day.room.scenes.first { $0.id == "tv" })
        func facts(_ day: StandardRoom?) throws -> ScenePageFacts {
            let home = try #require(day ?? den.read()).home
            return ScenePageFacts.of(scene, in: try #require(den.read()).room, home: home, day: day, vocabulary: try #require(den.read()).vocabulary)
        }
        let shown = try facts(day)
        #expect(shown.sets == ["Floor Lamp at 20%", "Light Strip at 60%"])
        #expect(shown.hand?.id == "tv" && !shown.isMorning)
        // Hidden, and in a room without a day, it still says what it sets.
        var hidden = day
        hidden.choices.hiddenScenes = ["tv"]
        #expect(try facts(hidden).hand == nil && facts(hidden).sets == shown.sets)
        #expect(try facts(nil).hand == nil && facts(nil).sets == shown.sets)
    }

    // MARK: Which scenes (H1, H5)

    @Test func thoseNothingRuns() throws {
        let den = try Self.den()
        #expect(Self.ids(den) == ["tv"])
        #expect(den.read()?.handScenes.first?.sets == ["Floor Lamp at 20%", "Light Strip at 60%"])
    }

    @Test func gainsAndLosesItsAutomation() throws {
        let den = try Self.den(), before = den.home.automations
        // By its scene's name.
        den.home.set(before + [Self.automation("evening-tv", .time(Self.time(19)), scene: "Watch TV")])
        #expect(Self.ids(den).isEmpty)
        den.home.set(before)
        #expect(Self.ids(den) == ["tv"])
        // As the Home app makes one, with a copy of its actions. One that only happens to set the same
        // can't be told from that.
        den.home.set(before + [Self.automation("copied", .sun(.sunset, offsetMinutes: 0))])
        #expect(Self.ids(den).isEmpty)
        // By its name, with a start nobody can read: not said to be by hand.
        den.home.set(before + [Self.automation("unread", .unknown("people arriving"), scene: "Watch TV")])
        #expect(Self.ids(den).isEmpty)
        // A button is someone running it.
        den.home.set(before + [Self.automation("remote", .button(buttonID: "remote", press: .single), scene: "Watch TV")])
        #expect(Self.ids(den) == ["tv"])
    }

    @Test func whatIsLeftOut() throws {
        let den = try Self.den()
        // An automation's own, by its name.
        Self.add("own", "Movie Lights Actions", Self.steps, to: den.home)
        Self.add("kind", "Living Room Vacant", Self.steps, to: den.home)
        Self.add("again", "Living Room Vacant 2", Self.steps, to: den.home)
        #expect(Self.ids(den) == ["tv"])
        // One that isn't among the home's scenes can't be looked into.
        den.home.room?.scenes.append(RoomScene(id: "unknown", name: "Unknown", kind: .other))
        #expect(Self.ids(den) == ["tv"])
    }

    private static let elsewhere: [AutomationDraft.Step] = [.init(channelID: "kitchen-lamp", on: false), .init(channelID: "hall-lamp", on: false)]

    /// One that sets other rooms too is each room's, and says so: Run changes all of them (H5).
    @Test func oneThatSetsOtherRoomsToo() throws {
        let den = try Self.den()
        Self.add("house", "Good Night", Self.steps + Self.elsewhere, to: den.home)
        den.home.scenes[1].securing = [.init(name: "Back Gate", kind: .lock, isSecured: true)]
        let hand = try #require(den.read()?.handScenes)
        #expect(hand.map(\.id) == ["tv", "house"] && hand.map(\.alsoElsewhere) == [false, true])
        #expect(hand.last?.sets == ["Floor Lamp at 20%", "Light Strip at 60%", "Back Gate locked", "2 devices in other rooms"])
        // An automation that runs it still takes it off.
        den.home.set(den.home.automations + [Self.automation("night", .time(Self.time(22)), scene: "Good Night")])
        #expect(!Self.ids(den).contains("house"))
    }

    /// In a bedroom the bedtime scene and the Good Morning one keep their own places, whatever else they set.
    @Test func oneThatSetsOtherRoomsInABedroom() throws {
        let den = Bedroom()
        den.addScene("up", "Good Morning", Self.bedroomSteps + Self.elsewhere)
        den.addScene("tv", "Watch TV", [.init(channelID: SampleBedroom.lamp, on: false)] + Self.elsewhere)
        den.addScene("night", "Good Night", Self.bedroomSteps.map { .init(channelID: $0.channelID, on: false) } + Self.elsewhere, kind: .sleep)
        let room = try #require(den.read())
        #expect(room.handScene(room.items)?.id == "up")
        #expect(room.handScenes.map(\.id) == ["tv", "night"] && room.handScenes.allSatisfy(\.alsoElsewhere))
        den.bedtimes?.set(UsageID.scene("Good Night"), in: UsageID.room("Bedroom"), at: .now)
        den.bedtimes?.setTime(Self.time(21), in: UsageID.room("Bedroom"), at: .now)
        #expect(den.read()?.handScenes.map(\.id) == ["tv"])
    }

    @Test func hiddenInOneRoomOnly() throws {
        let den = try Self.den("tv", "Watch TV", Self.steps + Self.elsewhere), other = Bedroom()
        other.addScene("tv", "Watch TV", [.init(channelID: SampleBedroom.lamp, on: false)] + Self.elsewhere)
        let standard = den.standard, room = try #require(other.read())
        func isInBedroom() -> Bool {
            var read = room
            read.choices = standard.choices(in: other.roomID)
            return read.handScenes.map(\.id) == ["tv"]
        }
        #expect(Self.ids(den) == ["tv"] && isInBedroom())
        standard.setSceneHidden(true, "tv", in: den.roomID)
        #expect(Self.ids(den).isEmpty && isInBedroom())
    }

    /// It has no place of its own there, so it's one of the room's scenes, and so is one that only sounds like it.
    @Test func aSharedRoomsMorningIsOneOfItsScenes() throws {
        let den = try Self.den("up", "Clean Up")
        Self.add("morning", "Good Morning", Self.steps, to: den.home)
        #expect(Self.ids(den) == ["up", "morning"])
    }

    @Test func oneThatIsStoppedStillRunsIt() throws {
        let den = try Self.den()
        var stopped = Self.automation("evening-tv", .time(Self.time(19)), scene: "Watch TV")
        stopped.isEnabled = false
        den.home.set(den.home.automations + [stopped])
        #expect(Self.ids(den).isEmpty)
    }

    // MARK: On the line (H1, H6)

    @Test func onTheLineAtItsTime() throws {
        let den = try Self.den(), before = den.parts()
        let day = try #require(den.read()?.day(sun: Sample.sun, scenes: [("tv", Self.time(19))]))
        #expect(day.stops.filter { $0.part != .scene("tv") }.map(\.part) == before)
        let index = try #require(day.stops.firstIndex { $0.part == .scene("tv") })
        // After sunset at 5:04 PM, before Movie Lights at 8:30 PM, and nothing runs there.
        #expect(day.stops[index].automations.isEmpty && day.stops[index].time == Self.time(19))
        #expect(day.stops[index - 1].part == .sun(.sunset) && day.stops[index + 1].part == .at(20 * 60 + 30))
        #expect(day.leavingOut([]).stops.contains { $0.part == .scene("tv") })
    }

    @Test func aRoomWithoutThemIsAsBefore() throws {
        let den = try Shared()
        #expect(den.read()?.handScenes.isEmpty == true)
        #expect(den.read()?.day(sun: Sample.sun, scenes: []) == den.read()?.day(sun: Sample.sun))
        // The bedroom's only scene is its bedtime.
        let bedroom = Bedroom()
        #expect(bedroom.read()?.handScenes.isEmpty == true)
        // Nor in a room without a timeline.
        let other = try Self.den()
        other.bedtimes = nil
        #expect(other.read()?.hasDay == false && Self.ids(other).isEmpty)
    }

    @Test func aBedroomsMorningIsThereOnce() throws {
        let den = Bedroom()
        den.addScene("up", "Good Morning", Self.bedroomSteps)
        den.addScene("reading", "Quiet Reading", Self.bedroomSteps.map { .init(channelID: $0.channelID, on: false) })
        let room = try #require(den.read())
        // Its row stays, and it isn't one of the others.
        #expect(room.handScene(room.items)?.id == "up")
        #expect(room.handScenes.map(\.id) == ["reading"])
        // The one that's chosen, whatever it's called.
        den.bedtimes?.setMorning(UsageID.scene("Quiet Reading"), in: UsageID.room("Bedroom"), at: .now)
        #expect(den.read()?.handScenes.map(\.id) == ["up"])
    }

    /// Another automation is the morning's, so the scene has no row there and is listed with the rest.
    @Test func aBedroomsMorningSceneBesideAnAutomation() throws {
        let den = Bedroom { drafts in
            drafts.append(AutomationDraft(triggerID: "wake", name: "Wake Up Lights", start: .time(Self.time(7)), steps: [.init(channelID: SampleBedroom.lamp, on: true, level: 10)]))
        }
        den.addScene("up", "Good Morning", Self.bedroomSteps)
        let room = try #require(den.read())
        #expect(!room.mornings(room.items).isEmpty && room.handScene(room.items) == nil)
        #expect(room.handScenes.map(\.id) == ["up"])
    }
    private static let bedroomSteps: [AutomationDraft.Step] = [.init(channelID: SampleBedroom.lamp, on: true, level: 40), .init(channelID: SampleBedroom.strip, on: true, level: 15)]

    // MARK: Hide and a set time (H4, H10)

    @Test func hiddenAndShownAgain() throws {
        let den = try Self.den(), room = den.roomID
        den.standard.askSceneTime("tv", usual: Self.time(19), in: room)
        den.standard.setSceneHidden(true, "tv", in: room)
        #expect(Self.ids(den).isEmpty && den.standard.opened[room] == nil)
        // Kept with the room's other choices; a file from before has none.
        let data = try JSONEncoder().encode(den.standard.choices(in: room))
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: data).hiddenScenes == ["tv"])
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: Data("{}".utf8)).hiddenScenes.isEmpty)
        den.standard.setSceneHidden(false, "tv", in: room)
        #expect(Self.ids(den) == ["tv"])
    }

    @Test func runAtASetTime() async throws {
        let den = try Self.den(), room = den.roomID, row = StandardRow.sceneTime("tv")
        // Never offered by itself.
        #expect(!den.has(row))
        den.standard.askSceneTime("tv", usual: Self.time(19), in: room)
        let tweaks = try #require(den.standard.tweaks[room]), tweak = try #require(tweaks[row])
        #expect(den.read()?.rows(tweaks).contains { $0.row == row } == true)
        let plan = try den.plan(row, tweak)
        #expect(plan.time == Self.time(19) && plan.scene?.id == "tv" && plan.notes.isEmpty && plan.isReady)
        #expect(den.home.saves.isEmpty)
        // Closed again, it's gone, and nothing was dismissed.
        den.standard.dismiss(plan)
        #expect(den.standard.tweaks[room]?[row] == nil && den.standard.choices(in: room) == StandardRoomChoices())
        await den.make(plan)
        #expect(den.home.ranScenes == ["tv"])
        #expect(den.home.automations.contains { $0.name == "Living Room - Watch TV" && $0.draft.start == .time(Self.time(19)) })
        // The automation runs it now, so it isn't by hand any more.
        #expect(Self.ids(den).isEmpty)
        await den.undo()
        #expect(Self.ids(den) == ["tv"])
    }

    /// The card says it sets other rooms before it's added.
    @Test func aSetTimeForOtherRoomsToo() async throws {
        let den = try Self.den("tv", "Watch TV", Self.steps + Self.elsewhere)
        let plan = try den.plan(.sceneTime("tv"), StandardTweak(time: Self.time(19), isAsked: true))
        #expect(plan.isReady && plan.say.contains("It also sets 2 devices in other rooms."))
        await den.make(plan)
        #expect(den.home.ranScenes == ["tv"] && Self.ids(den).isEmpty)
    }

    @Test func aSetTimeWithNothingToGoBy() throws {
        let den = try Self.den()
        let plan = try den.plan(.sceneTime("tv"), StandardTweak(isAsked: true))
        #expect(plan.time == Self.time(19) && plan.notes.count == 1)
        #expect(try den.plan(.sceneTime("tv"), StandardTweak(time: Self.time(1, 30), isAsked: true)).isReady)
        // Only one is asked for at a time.
        den.standard.askSceneTime("tv", usual: nil, in: den.roomID)
        den.standard.askGoodMorning("up", in: den.roomID)
        #expect(den.standard.tweaks[den.roomID]?.keys.map { $0 } == [.goodMorning])
    }

    // MARK: The sample home and the row (H12)

    @Test func theSampleScenesAreTheThreeKinds() throws {
        let den = try Shared()
        for scene in Sample.scenes { Self.add(scene.id, scene.name, scene.steps, to: den.home) }
        let hand = try #require(den.read()?.handScenes)
        #expect(hand.map(\.id) == Sample.scenes.map(\.id))
        #expect(hand.map(\.canBeSeen) == [true, true, true, false])
    }

    /// Read from a record as the app reads it.
    @Test func theSampleRecord() async throws {
        let den = try Shared()
        for scene in Sample.scenes { Self.add(scene.id, scene.name, scene.steps, to: den.home) }
        let hand = try #require(den.read()?.handScenes)
        var blocks = UsageBlocks()
        let now = Self.now
        blocks.append("light", "on", from: SuggestionDen.at(1, 0), to: SuggestionDen.at(28, 11), value: 1, changed: true, app: nil)
        func read() async -> [HandSceneRuns.Timing?] {
            let loaded = HomeUsageLoader.Loaded(snapshot: UsageSnapshot(history: UsageHistory(Array(blocks.loaded.values))), calendar: Self.calendar)
            let runs = await HomeUsageLoader.handRuns(hand, loaded, SceneLedger(), bedtimes: [], now: now)
            return hand.map { runs[$0.id]?.timing }
        }
        #expect(await read() == [.unwatched, .unwatched, .unwatched, .tooSmall])
        for run in Sample.madeUpRuns { blocks.addRun(UsageID.scene(run.name), at: SuggestionDen.at(28 - run.daysAgo, run.hour, run.minute), isLikely: true) }
        #expect(await read() == [.usual(Self.time(19, 5), days: 5), .few(1), .different, .tooSmall])
    }

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility1, .accessibility5]) func theRowFitsAPhone(_ text: DynamicTypeSize) {
        let card: CGFloat = text.isAccessibilitySize ? 343 : 263
        let hand = HandScene(id: "tv", name: "Watch TV", sets: ["Floor Lamp at 20%", "Light Strip at 60%", "Ceiling Fan off", "4 devices in other rooms"], alsoElsewhere: true)
        let ran = Self.runs([(20, 19, 0), (22, 19, 0), (25, 19, 0)])
        for timing in [HandSceneRuns.Timing.usual(Self.time(22, 40), days: 28), .different, .few(2), .unwatched, .sharesName, .tooSmall] {
            let row = HandSceneRow(scene: RoomScene(id: "tv", name: "Watch TV", kind: .other), hand: hand, runs: HandSceneRuns(timing: timing, runs: ran), isVacuum: false,
                                   showsRecord: true, run: { true }, showDetails: {})
            let size = UIHostingController(rootView: row.environment(\.dynamicTypeSize, text)).sizeThatFits(in: CGSize(width: card, height: .greatestFiniteMagnitude))
            #expect(size.width < card + 0.5)
        }
    }
}
