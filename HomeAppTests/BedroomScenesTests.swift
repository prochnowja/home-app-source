import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// F3c - Bedroom Template, Next Round: a room's scenes, their names and runs, the line about its
/// bedtime, and what's in a device's popover instead (N1 to N9), against a made-up home only.
@MainActor
struct BedroomScenesTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated static let day = 86400
    nonisolated private static let start = 1_790_000_000
    nonisolated static func at(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(start + seconds)) }
    nonisolated private static let bedroom = UsageID.room("Bedroom")
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .gmt
        return calendar
    }

    // MARK: The Good Morning scene (N1, N2)

    @Test func theChoiceIsKeptBesideTheOther() throws {
        var tags = UsageBedtimes()
        tags.setMorning("up", in: "den", at: Self.at(0))
        #expect(tags.morning(in: "den") == "up" && tags.scene(in: "den") == nil)
        #expect(tags.scenes(in: ["den"]).isEmpty)
        tags.set("night", in: "den", at: Self.at(10))
        tags.setTime(Self.time(21), in: "den", at: Self.at(11))
        #expect(tags.morning(in: "den") == "up" && tags.scene(in: "den") == "night")
        // Never both, whichever way round.
        tags.setMorning("night", in: "den", at: Self.at(20))
        #expect(tags.morning(in: "den") == "night" && tags.scene(in: "den") == nil && tags.time(in: "den") == Self.time(21))
        tags.set("night", in: "den", at: Self.at(30))
        #expect(tags.morning(in: "den") == nil && tags.scene(in: "den") == "night")
        #expect(try UsagePayload.decode(UsageBedtimes.self, from: UsagePayload.encode(tags)) == tags)
    }

    @Test func twoDevicesAgree() {
        var pad = UsageBedtimes()
        pad.set("night", in: "den", at: Self.at(0))
        var phone = pad
        phone.setMorning("up", in: "den", at: Self.at(5))
        // A version from before this wrote the record without it.
        #expect(pad.merged(with: phone).morning(in: "den") == "up")
        #expect(pad.merged(with: phone) == phone.merged(with: pad))
        // Each made one scene the other thing: the later stands.
        pad.set("up", in: "den", at: Self.at(50))
        let merged = pad.merged(with: phone)
        #expect(merged == phone.merged(with: pad))
        #expect(merged.scene(in: "den") == "up" && merged.morning(in: "den") == nil)
    }

    @Test func syncsAsTheBedtimeDoes() async throws {
        let mac = UsageStore(modelContainer: HomeData.container(inMemory: true)), pad = UsageStore(modelContainer: HomeData.container(inMemory: true))
        #expect(try await pad.setBedtime("night", in: "den", now: Self.at(0)))
        #expect(try await pad.setMorning("up", in: "den", now: Self.at(1)))
        let payload = try #require(await pad.payload(UsageStore.bedtimesName))
        try await mac.mergeShared(.init(name: UsageStore.bedtimesName, payload: payload, systemFields: Data([1])))
        #expect(await mac.bedtimes().morning(in: "den") == "up")
        // An older version on the Mac sends it back without; the iPad has it and sends it again.
        var stripped = UsageBedtimes()
        stripped.set("night", in: "den", at: Self.at(0))
        try await pad.received([.init(name: UsageStore.bedtimesName, payload: UsagePayload.encode(stripped), systemFields: Data([2]))], deleted: [])
        #expect(await pad.bedtimes().morning(in: "den") == "up")
        #expect(await pad.pending().saves == [UsageStore.bedtimesName])
    }

    /// Everything that goes by the morning scene goes by the chosen one.
    @Test func theChoiceWins() async throws {
        let steps = [AutomationDraft.Step(channelID: Sample.lamp, on: true, level: 40)]
        let den = Den()
        den.addScene("named", "Good Morning", [.init(channelID: Sample.strip, on: true, level: 10)], kind: .wakeUp)
        den.addScene("chosen", "Coffee", steps)
        #expect(den.read()?.morningScene?.id == "named")
        den.bedtimes?.setMorning(UsageID.scene("Coffee"), in: Self.bedroom, at: .now)
        let room = try #require(den.read())
        #expect(room.morningScene?.id == "chosen")
        #expect(room.handScene(room.items)?.id == "chosen")
        #expect(try den.plan(.goodMorning, StandardTweak(isAsked: true)).scene?.id == "chosen")
        // Its usual time, and not the other's.
        den.usualMorning = BedroomMorning(sceneID: "named", time: Self.time(7, 40), days: 12)
        #expect(den.read()?.usualRuns == nil)
        den.usualMorning?.sceneID = "chosen"
        #expect(den.read().map { $0.wakeUp($0.items) } == BedroomWakeUp(time: Self.time(7, 40), source: .runs))
        #expect(try den.plan(.startDay).say.first?.hasPrefix("Coffee usually runs around") == true)

        // An automation that runs the one its name would make it is only another automation.
        var other = AutomationDraft(triggerID: "other", name: "Good Morning", start: .time(Self.time(6)), steps: [.init(channelID: Sample.strip, on: true, level: 10)])
        other.lockedScene = "Good Morning"
        den.home.set(den.home.automations + [SuggestionDen.automation(other)])
        #expect(den.read().map { $0.mornings($0.items).isEmpty } == true)
        var own = AutomationDraft(triggerID: "own", name: "Brew", start: .time(Self.time(6, 45)), steps: steps)
        own.lockedScene = "Coffee"
        den.home.set(den.home.automations + [SuggestionDen.automation(own)])
        #expect(den.read().map { $0.mornings($0.items).map(\.id) } == ["own"])
        #expect(den.day()?.wakeUp.time == Self.time(6, 45))
        // A choice whose scene isn't here any more leaves it to the names.
        den.bedtimes?.setMorning("gone", in: Self.bedroom, at: .now.addingTimeInterval(5))
        #expect(den.read()?.morningScene?.id == "named")
    }

    @Test func whatIsOfferedFirst() {
        let scenes = [RoomScene(id: "a", name: "Coffee", kind: .other), RoomScene(id: "b", name: "Wake Up", kind: .other), RoomScene(id: "c", name: "Sleep Time", kind: .other)]
        #expect(UsageBedtimes.offeredMorning(scenes, bedtime: nil)?.id == "b")
        // The bedtime scene is never the other as well.
        #expect(UsageBedtimes.offeredMorning(scenes, bedtime: UsageID.scene("Wake Up")) == nil)
        #expect(UsageBedtimes.offered(scenes)?.id == "c")
        #expect(UsageBedtimes.offered([scenes[0], RoomScene(id: "d", name: "Sleepover", kind: .other)]) == nil)
        let den = Den()
        den.addScene("up", "Good Morning", [])
        den.bedtimes?.set(UsageID.scene("Good Morning"), in: Self.bedroom, at: .now.addingTimeInterval(5))
        #expect(den.read()?.morningScene == nil)
    }

    /// The switch is only where the timeline goes by the choice.
    @Test func whereItsOffered() throws {
        let den = Den()
        den.addScene("up", "Coffee", [])
        den.home.room?.automationScenes = [RoomScene(id: "own", name: "Room Occupied Actions", kind: .other, source: .init())]
        let pinned = RoomScene(id: "far", name: "Kitchen Breakfast", kind: .other)
        den.home.room?.homeScenes = [pinned]
        let room = try #require(den.home.room), own = try #require(room.automationScenes.first), up = try #require(room.scenes.first { $0.id == "up" })
        var tags = UsageBedtimes()
        #expect(room.offersMorning(up, tags) && !room.offersMorning(own, tags) && !room.offersMorning(pinned, tags))
        // Chosen already, it can be turned off.
        tags.setMorning(UsageID.scene(own.name), in: Self.bedroom, at: Self.at(0))
        #expect(room.offersMorning(own, tags) && !room.offersMorning(pinned, tags))
    }

    // MARK: Renaming (N3)

    @Test func names() {
        #expect(SceneNames.problem("Movie Night", taken: ["Reading"]) == nil)
        #expect(SceneNames.problem("  ", taken: []) != nil && SceneNames.problem("!?", taken: []) != nil)
        #expect(SceneNames.problem("reading!", taken: ["Reading"])?.contains("Reading") == true)
    }

    @Test func renamedInTheSampleHome() async throws {
        let store = SampleHomeStore(access: .ready, room: SampleHomeStore.bedroom())
        let scene = try #require(store.room?.scenes.first { $0.whyNamed == nil }), other = try #require(store.room?.scenes.first { $0.id != scene.id })
        #expect(await store.renameScene(scene.id, to: other.name) != nil)
        #expect(await store.renameScene(scene.id, to: " Quiet Hour ") == nil)
        #expect(store.knownScenes.first { $0.id == scene.id }?.name == "Quiet Hour")
        #expect(RoomScene(id: "x", name: "Good Night", kind: .sleep).whyNamed != nil)
        #expect(RoomScene(id: "x", name: "A Actions", kind: .other, source: .init()).whyNamed != nil)
        if let own = store.room?.scenes.first(where: { $0.kind != .other }) { #expect(await store.renameScene(own.id, to: "Something Else") != nil) }
        #expect(await FakeRename().renameScene("x", to: "y") != nil)
    }

    private final class FakeRename: HomeStore {
        var access = HomeAccess.ready
        var room: RoomSnapshot?
        var triggerIDs: Set<String>?
        func write(_ writes: [ChannelWrite]) async -> [String] { [] }
        func run(_ scene: RoomScene) async -> Bool { false }
        func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
        func refresh() {}
        func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate { .failed }
    }

    // MARK: What goes with a renamed scene (N4)

    /// Two scenes, looked at a day apart. X and Y are keys.
    private static func ledger(_ looks: (at: Int, scenes: [(String, String)])...) -> SceneLedger {
        var ledger = SceneLedger()
        for look in looks { ledger.look(look.scenes.map { (id: $0.0, key: $0.1) }, at: at(look.at)) }
        return ledger
    }

    private static func tag(_ key: String, _ at: Int, _ role: UsageBedtimes.Role = .bedtime) -> SceneLedger.Tag { .init(room: "den", role: role, key: key, at: start + at) }
    private static func run(_ at: Int, likely: Bool = false) -> UsageSceneRun { .init(at: start + at, isLikely: likely) }

    @Test func aRenameTakesItsRunsAlong() {
        let runs = ["X": [Self.run(-100), Self.run(500)], "Y": [Self.run(500), Self.run(2 * Self.day + 10)]]
        let ledger = Self.ledger((0, [("1", "X")]), (Self.day, [("1", "X")]), (2 * Self.day, [("1", "Y")]))
        // Its last run is there twice, since the Mac noted it again under the new name.
        #expect(ledger.runs(of: "1", key: "Y") { runs[$0] ?? [] }.map(\.at) == [-100, 500, 2 * Self.day + 10].map { Self.start + $0 })
        // One never seen, or with another name than was seen, is as before.
        #expect(ledger.runs(of: "2", key: "X") { runs[$0] ?? [] }.count == 2)
        // Between two looks, either name is its own.
        #expect(ledger.runs(of: "1", key: "Y") { $0 == "Y" ? [Self.run(Self.day + 50)] : [Self.run(Self.day + 20)] }.count == 2)
        // A likely run beside one with a time is that one.
        #expect(ledger.runs(of: "1", key: "Y") { $0 == "Y" ? [Self.run(Self.day + 50)] : [Self.run(Self.day + 20, likely: true)] } == [Self.run(Self.day + 50)])
    }

    @Test func swappedNamesDontMixRuns() {
        let day = Self.day
        let ledger = Self.ledger((0, [("1", "X"), ("2", "Y")]), (day, [("1", "X"), ("2", "Y")]), (2 * day, [("1", "Y"), ("2", "X")]))
        // Before the swap, in the time it can't be told, and after. 70 is scene 1's last run, noted again under its new name.
        let runs = ["X": [Self.run(70), Self.run(day + 9), Self.run(2 * day + 5)], "Y": [Self.run(60), Self.run(70), Self.run(day + 8), Self.run(2 * day + 6)]]
        let first = ledger.runs(of: "1", key: "Y") { runs[$0] ?? [] }.map { $0.at - Self.start }, second = ledger.runs(of: "2", key: "X") { runs[$0] ?? [] }.map { $0.at - Self.start }
        #expect(first == [2 * day + 6])
        #expect(second == [60, 2 * day + 5])
        #expect(Set(first).isDisjoint(with: second))
    }

    @Test func aReusedNameStartsOver() {
        let day = Self.day
        let ledger = Self.ledger((0, [("1", "X"), ("2", "Z")]), (day, [("2", "Z")]), (2 * day, [("2", "Z"), ("3", "X")]))
        #expect(ledger.runs(of: "3", key: "X") { _ in [Self.run(10), Self.run(2 * day + 10)] } == [Self.run(2 * day + 10)])
        // One that was only out of sight for a while is itself again.
        var back = Self.ledger((0, [("1", "X"), ("2", "Z")]), (day, [("2", "Z")]))
        back.look([(id: "1", key: "X"), (id: "2", key: "Z")], at: Self.at(2 * day))
        #expect(back.runs(of: "1", key: "X") { $0 == "X" ? [Self.run(10), Self.run(day + 10)] : [] }.count == 2)
    }

    @Test func aChoiceFollowsItsScene() {
        let day = Self.day, tag = Self.tag("X", 100)
        var ledger = Self.ledger((0, [("1", "X"), ("2", "Z")]))
        #expect(ledger.follow([tag], at: Self.at(200)).isEmpty)
        ledger.look([(id: "1", key: "X"), (id: "2", key: "Z")], at: Self.at(2 * day))
        #expect(ledger.follow([tag], at: Self.at(2 * day)).isEmpty)
        ledger.look([(id: "1", key: "Y"), (id: "2", key: "Z")], at: Self.at(3 * day))
        #expect(ledger.follow([tag], at: Self.at(3 * day)) == [tag: "Y"])
        // Another device has moved it already.
        var moved = UsageBedtimes()
        moved.set("X", in: "den", at: Self.at(100))
        moved.move([tag: "Y"])
        #expect(moved.scene(in: "den") == "Y" && moved.tags.first?.names == ["X", "Y"])
        #expect(ledger.follow(moved.tags, at: Self.at(3 * day)).isEmpty)
        // And back again, which the first name alone would get wrong.
        ledger.look([(id: "1", key: "X"), (id: "2", key: "Z")], at: Self.at(4 * day))
        moved.move(ledger.follow(moved.tags, at: Self.at(4 * day)))
        #expect(moved.scene(in: "den") == "X" && moved.tags.first?.names == ["X", "Y", "X"])
    }

    /// A choice that followed a rename comes just after the one it was, so what someone chose since
    /// then stands, on every device.
    @Test func whatSomeoneChoseSinceStands() {
        var pad = UsageBedtimes()
        pad.set("X", in: "den", at: Self.at(100))
        var phone = pad
        phone.set("W", in: "den", at: Self.at(500))
        pad.move([Self.tag("X", 100): "Y"])
        #expect(pad.merged(with: phone).scene(in: "den") == "W" && pad.merged(with: phone) == phone.merged(with: pad))
    }

    // Several devices, each with its own looks at the home.

    /// One device: its scenes' names, and the choices as it has them.
    private struct Pad {
        var ledger = SceneLedger()
        var tags: UsageBedtimes

        /// From a day of the first names, with both choices known for what they are.
        init(_ tags: UsageBedtimes, _ names: [(String, String)], isSettled: Bool = true) {
            self.tags = tags
            see(names, 0)
            if isSettled { see(names, BedroomScenesTests.day + 10) }
        }

        mutating func see(_ names: [(String, String)], _ at: Int) {
            ledger.look(names.map { (id: $0.0, key: $0.1) }, at: BedroomScenesTests.at(at))
            follow(at)
        }

        mutating func get(_ other: UsageBedtimes, _ at: Int) {
            tags = other.merged(with: tags)
            follow(at)
        }

        private mutating func follow(_ at: Int) { tags.move(ledger.follow(tags.tags, at: BedroomScenesTests.at(at))) }
    }

    /// As a version from before F3c writes it, but with the Good Morning choice still there.
    private static func dropping(_ tags: UsageBedtimes) throws -> UsageBedtimes {
        func drop(_ value: Any) -> Any {
            guard let fields = value as? [String: Any] else { return value }
            return fields.filter { $0.key != "names" }.mapValues(drop)
        }
        let json = try drop(JSONSerialization.jsonObject(with: JSONEncoder().encode(tags)))
        return try JSONDecoder().decode(UsageBedtimes.self, from: JSONSerialization.data(withJSONObject: json))
    }

    nonisolated enum Renames: CaseIterable {
        case swap, chain

        var before: [(String, String)] { [("1", "A"), ("2", "B")] }
        var after: [(String, String)] { self == .swap ? [("1", "B"), ("2", "A")] : [("1", "B"), ("2", "C")] }
        /// How the names got there, one rename at a time.
        var steps: [[(String, String)]] {
            self == .swap ? [[("1", "T"), ("2", "B")], [("1", "T"), ("2", "A")], after] : [[("1", "A"), ("2", "C")], after]
        }
        var bedtime: String { "B" }
        var morning: String { self == .swap ? "A" : "C" }
    }

    /// Two scenes swap names, or one takes the other's, with the room's Bedtime on the first and its Good
    /// Morning on the second. The other device is hours late with one of the two, and it may have got the
    /// choices first from a version that dropped what they say about their names.
    @Test(arguments: Renames.allCases, [0, 1, 2, 3]) func aLateDeviceNeverMixesThemUp(_ renames: Renames, _ way: Int) throws {
        let day = Self.day, isCloudFirst = way % 2 == 0, isDropped = way > 1
        var tags = UsageBedtimes()
        tags.set("A", in: "den", at: Self.at(-500))
        tags.setMorning("B", in: "den", at: Self.at(-400))
        for isSettled in [true, false] {
            var one = Pad(tags, renames.before), late = Pad(tags, renames.before, isSettled: isSettled)
            for (index, names) in renames.steps.enumerated() { one.see(names, 2 * day + index) }
            func isRight(_ pad: Pad) -> Bool { pad.tags.scene(in: "den") == renames.bedtime && pad.tags.morning(in: "den") == renames.morning }
            #expect(isRight(one))
            let sent = one.tags, first = isDropped ? try Self.dropping(sent) : sent
            /// Whatever it does meanwhile never gets to the others as something else.
            func check(_ late: Pad) { #expect(isRight(Pad(sent.merged(with: late.tags), renames.after, isSettled: false)), "\(isSettled)") }
            if isCloudFirst {
                late.get(first, 2 * day + 60)
                check(late)
                // Hours of looks at the old names.
                for hours in [1, 5, 9] { late.see(renames.before, 2 * day + hours * 3600); check(late) }
                late.see(renames.after, 2 * day + 10 * 3600)
            } else {
                late.see(renames.after, 2 * day + 60)
                check(late)
                for hours in [1, 5, 9] { late.see(renames.after, 2 * day + hours * 3600); check(late) }
                late.get(first, 2 * day + 10 * 3600)
            }
            check(late)
            for days in 3...6 { late.see(renames.after, days * day); one.see(renames.after, days * day) }
            // What it was sent without its names is made whole by the device that has them.
            one.get(late.tags, 7 * day)
            late.get(one.tags, 7 * day)
            #expect(isRight(one) && isRight(late) && one.tags == late.tags)
        }
    }

    /// A scene that has another's old name, chosen by hand: one that hasn't heard of the renames has
    /// that name on the wrong scene, however long it looks at it.
    @Test func aNameUsedBeforeIsNotGoneBy() {
        let day = Self.day
        var here = Self.ledger((0, [("1", "X"), ("2", "Y")]), (day, [("1", "Z"), ("2", "X")]))
        #expect(!here.isOnlys("2", "X") && !here.isOnlys("1", "Z") && Self.ledger((0, [("1", "X"), ("2", "Y")])).isOnlys("1", "X"))
        var tags = UsageBedtimes()
        tags.set("X", in: "den", at: Self.at(day + 5), names: [])
        here.means(tags.tags[0], "2")
        var late = Pad(tags, [("1", "X"), ("2", "Y")])
        late.see([("1", "X"), ("2", "Y")], 20 * day)
        late.see([("1", "Z"), ("2", "X")], 21 * day)
        #expect(late.tags.scene(in: "den") == "X")
        // The one it was chosen on knows, and takes it along.
        here.look([(id: "1", key: "Z"), (id: "2", key: "Q")], at: Self.at(22 * day))
        tags.move(here.follow(tags.tags, at: Self.at(22 * day)))
        #expect(tags.scene(in: "den") == "Q")
    }

    @Test func aDeletedScenesNameUsedAgain() {
        let day = Self.day, tag = Self.tag("X", 100)
        var ledger = Self.ledger((0, [("1", "X"), ("2", "Z")]))
        _ = ledger.follow([tag], at: Self.at(200))
        ledger.look([(id: "1", key: "X"), (id: "2", key: "Z")], at: Self.at(2 * day))
        _ = ledger.follow([tag], at: Self.at(2 * day))
        // Gone, the choice waits: it may only be out of sight.
        ledger.look([(id: "2", key: "Z")], at: Self.at(3 * day))
        #expect(ledger.follow([tag], at: Self.at(3 * day)).isEmpty)
        // Another scene has its name now: it isn't the room's.
        ledger.look([(id: "2", key: "Z"), (id: "3", key: "X")], at: Self.at(4 * day))
        #expect(ledger.follow([tag], at: Self.at(4 * day)) == [tag: nil])
        // Chosen for that one, it stays.
        #expect(ledger.follow([Self.tag("X", 4 * day + 5)], at: Self.at(9 * day)).isEmpty)
    }

    @Test func aChoiceWaitsUntilItsCertain() {
        let day = Self.day, tag = Self.tag("X", -500)
        // Renamed in the Home app the day this began: it follows once the names stayed for a day.
        var ledger = Self.ledger((0, [("1", "X"), ("2", "Z")]))
        #expect(ledger.follow([tag], at: Self.at(0)).isEmpty)
        for at in [500, day / 2, day + 499] {
            ledger.look([(id: "1", key: "Y"), (id: "2", key: "Z")], at: Self.at(at))
            #expect(ledger.follow([tag], at: Self.at(at)).isEmpty)
        }
        ledger.look([(id: "1", key: "Y"), (id: "2", key: "Z")], at: Self.at(day + 500))
        #expect(ledger.follow([tag], at: Self.at(day + 500)) == [tag: "Y"])
        // Renamed in this app, or chosen here, there's no doubt.
        var here = Self.ledger((0, [("1", "X"), ("2", "Z")]))
        here.willRename("1", "X", [tag], at: Self.at(10))
        here.look([(id: "1", key: "Y"), (id: "2", key: "Z")], at: Self.at(20), isConfirmed: false)
        #expect(here.follow([tag], at: Self.at(20)) == [tag: "Y"])
        // One that says it was moved isn't taken for another scene that has the name here.
        var other = Self.ledger((0, [("1", "X"), ("2", "Y")]))
        var moved = Self.tag("Y", 11)
        moved.names = ["X", "Y"]
        other.willRename("2", "Y", [moved], at: Self.at(20))
        other.look([(id: "1", key: "X"), (id: "2", key: "W")], at: Self.at(30))
        #expect(other.follow([moved], at: Self.at(30)).isEmpty)
        // Another home starts over.
        here.look([(id: "9", key: "X")], at: Self.at(30))
        #expect(Array(here.scenes.keys) == ["9"])
    }

    /// Put away with X, renamed meanwhile, and opened with the old name still there for a moment: a run
    /// made in between is the scene's.
    @Test func aRenameWhileItWasPutAway() async throws {
        let library = UsageLibrary(container: HomeData.container(inMemory: true)), day = Double(Self.day)
        func scenes(_ name: String) -> [RoomScene] { [RoomScene(id: "1", name: name, kind: .other), RoomScene(id: "2", name: "Bright", kind: .other)] }
        library.sawScenes(scenes("Low"), at: .now.addingTimeInterval(-day))
        let ran = UsageSceneRun(at: Int(Date.now.timeIntervalSince1970) - 3600), new = UsageID.scene("Quiet")
        // As the app does it: as it's put away, as it comes back, and as HomeKit has the new name.
        await library.followNames(scenes("Low"), isActive: false)
        let opened = Task { await library.followNames(scenes("Low"), isActive: true, after: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(50))
        opened.cancel()
        await opened.value
        await library.followNames(scenes("Quiet"), isActive: false)
        #expect(library.namesRevision == 2)
        #expect(library.ledger.runs(of: "1", key: new) { $0 == new ? [ran] : [] } == [ran])
        // Open for a while, the names are the present ones.
        let stays = Task { await library.followNames(scenes("Quiet"), isActive: true, after: .milliseconds(20), every: .seconds(60)) }
        for _ in 0..<200 where library.ledger.scenes["2"]?.last.map({ Double($0.seen) < Date.now.timeIntervalSince1970 - 60 }) == true { try await Task.sleep(for: .milliseconds(20)) }
        stays.cancel()
        #expect(library.ledger.scenes["2"]?.last.map { Double($0.seen) > Date.now.timeIntervalSince1970 - 60 } == true)
    }

    /// Through the library, as the app does it, with the file read again after a launch.
    @Test func keptAcrossLaunches() async throws {
        let file = URL.temporaryDirectory.appending(path: "ledger-\(UUID().uuidString)/names.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let container = HomeData.container(inMemory: true), scene = RoomScene(id: "1", name: "Lights Low", kind: .other), other = RoomScene(id: "2", name: "Bright", kind: .other)
        let store = UsageStore(modelContainer: container), long = Date.now.addingTimeInterval(-3 * 86400)
        #expect(try await store.setBedtime(UsageID.scene(scene.name), in: Self.bedroom, now: long))
        #expect(try await store.setBedtimeTime(Self.time(21, 30), in: Self.bedroom, now: long))
        var library: UsageLibrary? = UsageLibrary(container: container, ledgerFile: file)
        // Any change reads what's stored.
        library?.setMorning(UsageID.scene("Bright"), in: Self.bedroom, id: "2")
        for _ in 0..<200 where library?.bedtimes.scene(in: Self.bedroom) == nil { try await Task.sleep(for: .milliseconds(20)) }
        library?.sawScenes([scene, other], at: .now.addingTimeInterval(1))
        library?.sawScenes([scene, other], at: .now.addingTimeInterval(86500))
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Lights"))
        library = nil

        let next = UsageLibrary(container: container, ledgerFile: file)
        #expect(next.ledger.scenes["1"]?.count == 1)
        next.sawScenes([RoomScene(id: "1", name: "Quiet Hour", kind: .other), other], at: .now.addingTimeInterval(86600))
        #expect(next.namesRevision == 1)
        // The choice goes with the scene.
        next.setMorning(UsageID.scene("Bright"), in: Self.bedroom, id: "2")
        for _ in 0..<200 where await store.bedtimes().scene(in: Self.bedroom) != UsageID.scene("Quiet Hour") { try await Task.sleep(for: .milliseconds(20)) }
        let stored = await store.bedtimes()
        #expect(stored.scene(in: Self.bedroom) == UsageID.scene("Quiet Hour"))
        #expect(stored.time(in: Self.bedroom) == Self.time(21, 30))
        #expect(stored.morning(in: Self.bedroom) == UsageID.scene("Bright"))
    }

    // MARK: No bedtime yet (N5, N6)

    @Test func theLineAboutItsBedtime() throws {
        func notice(_ den: Den, role: AppRole = .setup, dismissed: Bool = false) throws -> BedtimeNotice? {
            BedtimeNotice.of(try #require(den.home.room), in: den.home.homeAutomations(), den.bedtimes, isDismissed: dismissed, role: role)
        }
        #expect(try notice(Den()) == nil)
        // Nothing runs the tagged one.
        let unrun = Den { $0.removeAll { $0.triggerID == Sample.night } }
        #expect(try notice(unrun)?.isTagged == true)
        #expect(try notice(unrun)?.scene.id == Sample.scene)
        #expect(try notice(unrun, role: .everyday) == nil && notice(unrun, dismissed: true) == nil)
        unrun.bedtimes?.setTime(Self.time(21), in: Self.bedroom, at: .now)
        #expect(try notice(unrun) == nil)
        // None is chosen, and this one looks like it.
        let untagged = Den(tagged: false)
        #expect(try notice(untagged)?.isTagged == false)
        untagged.home.room?.sensors.removeAll { $0.kind == .occupancy }
        #expect(try notice(untagged) == nil)
        let without = Den(tagged: false)
        without.home.room?.scenes = [RoomScene(id: "a", name: "Reading", kind: .other)]
        #expect(try notice(without) == nil)
        without.bedtimes = nil
        #expect(try notice(without) == nil)
    }

    @Test func whenItsUsuallyRun() throws {
        let calendar = calendar, now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12)))
        func run(_ daysAgo: Int, _ hour: Int, _ minute: Int) throws -> UsageSceneRun {
            let day = try #require(calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)))
            return .init(at: Int(try #require(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)).timeIntervalSince1970))
        }
        // The 12:20 AM is still the night before, and after the others; a second run that night, an
        // afternoon one and one from long ago don't count.
        var runs = try [run(2, 21, 31), run(3, 21, 42), run(4, 21, 40), run(5, 22, 5), run(5, 0, 20), run(3, 23, 0), run(8, 15, 0), run(28, 21, 0)]
        #expect(BedroomNight.usual(runs, now: now, calendar: calendar) == BedroomNight(time: Self.time(21, 40), nights: 5))
        #expect(BedroomNight.usual(runs, now: now, calendar: calendar)?.text == "Usually around \(SuggestionText.time(Self.time(21, 40))).")
        runs.removeAll { $0 == (try? run(5, 0, 20)) }
        #expect(BedroomNight.usual(runs, now: now, calendar: calendar) == nil)
        let late = try (2...6).map { try run($0, 0, 30) }
        #expect(BedroomNight.usual(late, now: now, calendar: calendar)?.time == Self.time(0, 30))
        #expect(try BedroomNight.usual((2...6).map { try run($0, 5, 59) }, now: now, calendar: calendar)?.time == Self.time(5, 55))
    }

    // MARK: In a device's popover instead (N7, N8)

    private static let lampStart = AutomationDraft(triggerID: "lamp-start", name: "After the Lamp", start: .power(channelID: Sample.lamp, on: false), steps: [.init(channelID: Sample.strip, on: true, level: 40)])

    /// The sample Bedroom with a remote, and automations its button, a light and nothing readable start.
    private static func den(remote: Bool = true, scene: String? = nil) -> Den {
        let whole = SampleHomeStore.bedroom(), buttons = whole.buttons.filter { $0.accessoryID == SampleHomeStore.bedroomRemoteID }
        let den = Den()
        if remote { den.home.room?.fixtures = whole.fixtures.filter { $0.id == SampleHomeStore.bedroomRemoteID } }
        den.home.room?.buttons = buttons
        var pressed = AutomationDraft(triggerID: "pressed", name: "Pressed", start: .button(buttonID: buttons.first?.id ?? "", press: .single), steps: [.init(channelID: Sample.fan, on: true, level: 50)])
        pressed.lockedScene = scene
        let unseen = AutomationDraft(triggerID: "unseen", name: "Old Routine", start: .unknown(AutomationMapping.unseenStart), steps: [.init(channelID: Sample.ceiling, on: false)])
        let drafts = [lampStart, pressed, unseen]
        den.home.set(den.home.automations + drafts.map { SuggestionDen.automation($0) })
        // As HomeKit's reader has them, with the presses and services that start them.
        guard var room = den.home.room else { return den }
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = room.automations.filter { automation in !drafts.contains { $0.triggerID == automation.id } } + drafts.map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
        den.home.room = room
        return den
    }

    private func listed(_ den: Den, _ choices: RoomChoices = RoomChoices()) throws -> Set<String> {
        try DeviceAutomations.inPopovers(of: #require(den.home.room), choices: choices, saved: SavedState())
    }

    @Test func eachIsInOnePlace() throws {
        let den = Self.den(), all = Set(try #require(den.home.room).automations.map(\.id)), listed = try listed(den)
        #expect(listed == ["lamp-start", "pressed"])
        let room = try #require(den.read()), elsewhere = room.elsewhere(listed), day = try #require(den.day())
        #expect(elsewhere == listed)
        let shown = Set(day.leavingOut(elsewhere).stops.flatMap(\.automations).map(\.id))
        #expect(shown.union(elsewhere) == all && shown.isDisjoint(with: elsewhere))
        #expect(day.leavingOut(elsewhere).stops.first { $0.part == .devices }?.automations.map(\.id) == ["unseen"])
        // Open in the editor, or with something under it, it's here meanwhile.
        #expect(day.leavingOut(elsewhere, except: ["pressed"]).stops.flatMap(\.automations).contains { $0.id == "pressed" })
        // What lists them there: the light's Automations page, and the button's press.
        let snapshot = try #require(den.home.room)
        #expect(DeviceAutomations.using([Sample.lamp], in: snapshot).contains { $0.id == "lamp-start" })
        let fixture = try #require(snapshot.fixtures.first)
        #expect(Remote(fixture: fixture, room: snapshot).keys.contains { key in key.supported.contains { key.automations($0).contains { $0.id == "pressed" } } })
    }

    private static func context(_ room: RoomSnapshot, _ choices: RoomChoices) -> DeviceRoomContext {
        DeviceRoomContext(room: room, choices: choices, write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in }, setRelay: { _, _ in })
    }

    /// The automations the popovers of the room's devices really list, from the source of each: a remote's
    /// presses, a relay's page, and the Automations page of every device and outlet there is a row for.
    private static func inTheirPopovers(_ room: RoomSnapshot, _ choices: RoomChoices) -> Set<String> {
        let arranged = RoomArrangement.arrange(room, choices), context = context(room, choices)
        let fixtures = RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: SavedState())
        var listed = fixtures.filter { $0.kind == .button }.flatMap { Remote(fixture: $0, room: room).keys }.flatMap { key in key.supported.flatMap(key.automations) }
        for device in arranged.lights + arranged.air + arranged.switches {
            listed += context.automations(of: device)
            if let relay = context.relay(of: device) { listed += DeviceAutomations.using(Set(relay.channels.map(\.id)), in: room) }
        }
        for outlet in fixtures where outlet.kind == .outlet { listed += context.automations(of: context.device(service: outlet.id, name: outlet.name)) }
        return Set(listed.map(\.id))
    }

    /// Whatever is hidden or missing, each one the room lists can be reached.
    @Test(arguments: 0..<5) func nothingIsLost(_ reason: Int) throws {
        let den = Self.den(remote: reason != 0, scene: reason == 3 ? "Bedtime" : nil)
        var choices = RoomChoices()
        switch reason {
        case 1: choices.hiddenChannelIDs = [Sample.lamp]
        case 2: den.home.room?.buttons = []
        case 4: choices.hiddenChannelIDs = [Sample.lamp, Sample.strip, Sample.ceiling, Sample.glow]
        default: break
        }
        let snapshot = try #require(den.home.room), left = try listed(den, choices)
        #expect(left.isSubset(of: Self.inTheirPopovers(snapshot, choices)), "\(left)")
        let room = try #require(den.read()), elsewhere = room.elsewhere(left), day = try #require(den.day()).leavingOut(elsewhere)
        let shown = Set(day.stops.flatMap(\.automations).map(\.id))
        #expect(shown.union(elsewhere) == Set(try #require(den.home.room).automations.map(\.id)))
        switch reason {
        case 0, 2: #expect(shown.contains("pressed"))
        case 1, 4: #expect(shown.contains("lamp-start"))
        // It runs the room's bedtime scene, so it's part of its day.
        default: #expect(shown.contains("pressed") && elsewhere == ["lamp-start"])
        }
    }

    @Test func aRelaysIsOnItsSwitch() throws {
        let den = Self.den(), relay = "relay"
        den.home.room?.lights.append(Device(id: "relay-device", name: "Relay", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: relay, name: "Relay", isOn: false, level: nil)]))
        var draft = Self.lampStart
        (draft.triggerID, draft.start) = ("relay-start", .power(channelID: relay, on: true))
        guard var room = den.home.room else { return }
        room.automations.append(SampleHomeStore.automation(draft, enabled: true, in: AutomationVocabulary(room: room)))
        den.home.room = room
        #expect(try listed(den).contains("relay-start"))
        // Added to the switch, it's on that one's Relay page.
        var choices = RoomChoices()
        choices.relays = [Sample.lamp: relay]
        let snapshot = try #require(den.home.room), context = Self.context(snapshot, choices)
        let lamp = try #require(RoomArrangement.arrange(snapshot, choices).lights.first { $0.channels.contains { $0.id == Sample.lamp } })
        let page = DeviceAutomations.using(Set(try #require(context.relay(of: lamp)).channels.map(\.id)), in: snapshot)
        #expect(page.map(\.id) == ["relay-start"])
        #expect(try listed(den, choices).contains("relay-start") && listed(den, choices).isSubset(of: Self.inTheirPopovers(snapshot, choices)))
        // Hidden without a switch to be on, it's in no popover.
        choices = RoomChoices()
        choices.hiddenChannelIDs = [relay]
        #expect(try !listed(den, choices).contains("relay-start"))
    }

    @Test func otherRoomsKeepTheirList() throws {
        // Without a bedtime there's no day, and nothing is left out of the list: every one is in it once,
        // those in a popover as well.
        let den = Self.den(), left = try listed(den)
        #expect(try #require(den.read()).elsewhere(left) == ["lamp-start", "pressed"])
        den.bedtimes = UsageBedtimes()
        let room = try #require(den.read()), all = try #require(den.home.room).automations
        #expect(den.day() == nil && room.elsewhere(left).isEmpty)
        #expect(StandardRoom.groups(all).flatMap(\.automations).map(\.id).sorted() == all.map(\.id).sorted())
        #expect(StandardRoom.groups(all).first { $0.group == .buttons }?.automations.contains { $0.id == "pressed" } == true)
    }

    // MARK: Run at a Set Time… (N9)

    @Test func anAskedForRowIsOnlyThereWhileOpen() {
        let den = Den(), room = den.roomID, standard = den.standard
        den.addScene("up", "Good Morning", [])
        func isThere() -> Bool { den.read()?.rows(standard.tweaks[room] ?? [:]).contains { $0.row == .goodMorning } == true }
        standard.askGoodMorning("up", in: room)
        #expect(isThere())
        standard.leave(room)
        #expect(standard.opened[room] == nil && !isThere())
        standard.askGoodMorning("up", in: room)
        standard.editorOpened(in: room)
        #expect(standard.opened[room] == nil && !isThere())
        // Any other row is open again after the editor.
        standard.open(.oneVacant, in: room)
        standard.editorOpened(in: room)
        #expect(standard.opened[room] == .oneVacant)
    }
}
