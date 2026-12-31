import Foundation
import Observation
import Testing
@testable import HomeApp

/// 27 - Button and Remote Popovers: what each key shows, which press runs what, and how (A2–A9).
@MainActor
struct RemoteTests {
    private typealias S = SampleHomeStore
    private typealias Press = AutomationDraft.ButtonPress

    private func automation(_ id: String, _ button: String = "b1", _ press: Press = .single, on: Bool = true, canRun: Bool = true,
                            turnsOff: Bool = false) -> RoomAutomation {
        RoomAutomation(id: id, name: id, isEnabled: on, group: .buttons, actions: [], usedChannelIDs: [button + "-service"],
                       buttonStart: ButtonStart(presses: [.init(buttonID: button, press: press)], canRun: canRun, turnsOffAfter: turnsOff))
    }

    private func button(_ id: String, label: Int? = nil, own: String? = nil, presses: [Press] = Press.allCases) -> RoomButton {
        RoomButton(id: id, name: id, accessoryID: "remote", serviceID: id + "-service", labelIndex: label, ownName: own, presses: presses)
    }

    private func room(_ automations: [RoomAutomation], buttons: [RoomButton], watching: [RoomAutomation] = []) -> RoomSnapshot {
        var room = RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [], lights: [], air: [], media: [], automations: automations)
        room.buttons = buttons
        room.watchingAutomations = watching
        return room
    }

    private let fixture = RoomFixture(id: "remote", name: "Example Remote", kind: .button, reachable: true, buttonCount: 2)

    private func key(_ automations: [RoomAutomation], presses: [Press] = Press.allCases) throws -> RemoteKey {
        try #require(Remote(fixture: fixture, room: room(automations, buttons: [button("b1", presses: presses)])).keys.first)
    }

    // MARK: A2

    @Test func onlyButtonsWithKeysAreRemotes() throws {
        let bedroom = S.bedroom()
        let remote = try #require(bedroom.fixtures.first { $0.id == S.bedroomRemoteID })
        #expect(remote.buttonCount == 4)
        #expect(bedroom.buttons.count { $0.accessoryID == remote.id } == remote.buttonCount)
        #expect(RoomCard.showsShortcut(remote))
        var none = remote
        none.buttonCount = 0
        #expect(!RoomCard.showsShortcut(none))
        #expect(RoomCard.showsShortcut(RoomFixture(id: "lock", name: "Lock", kind: .lock, reachable: true)))
    }

    @Test func aCameraOrDoorbellIsNotARemote() {
        #expect(Remote.isRemote(hasSwitch: true, isCamera: false, isDoorbell: false))
        #expect(!Remote.isRemote(hasSwitch: true, isCamera: true, isDoorbell: false))
        #expect(!Remote.isRemote(hasSwitch: true, isCamera: false, isDoorbell: true))
        #expect(!Remote.isRemote(hasSwitch: false, isCamera: false, isDoorbell: false))
    }

    // MARK: The keys

    @Test func keysFollowTheRemotesLabels() {
        let labeled = room([], buttons: [button("b3", label: 3), button("b1", label: 1), button("b2", label: 2, own: "Porch")])
        let remote = Remote(fixture: fixture, room: labeled)
        #expect(remote.keys.map(\.id) == ["b1", "b2", "b3"])
        #expect(remote.keys.map(\.name) == ["Button 1", "Porch", "Button 3"])
        let plain = Remote(fixture: fixture, room: room([], buttons: [button("b9"), button("b4")]))
        #expect(plain.keys.map(\.id) == ["b9", "b4"])
        #expect(plain.keys.map(\.name) == ["Button 1", "Button 2"])
    }

    @Test func oneButtonGoesByItsDevice() throws {
        let key = try key([])
        #expect(key.name == "Example Remote")
        #expect(key.settingsTitle == "Presses")
    }

    @Test func anOwnNameIsNotTheAccessorysOrShared() {
        #expect(Remote.ownName("Porch", accessory: "Remote", all: ["Porch", "Hall"]) == "Porch")
        #expect(Remote.ownName("Remote", accessory: "Remote", all: ["Remote"]) == nil)
        #expect(Remote.ownName("Button", accessory: "Remote", all: ["Button", "Button"]) == nil)
        #expect(Remote.ownName(" ", accessory: "Remote", all: [" "]) == nil)
    }

    @Test func theFaceIsTheSinglePressFirst() throws {
        let long = automation("Long", "b1", .long), double = automation("Double", "b1", .double), single = automation("Single")
        #expect(try key([long, double, single]).face?.id == "Single")
        #expect(try key([long, double]).face?.id == "Double")
        #expect(try key([long]).face?.id == "Long")
        #expect(try key([automation("A", on: false), automation("B")]).face?.id == "B")
        #expect(try key([]).face == nil)
    }

    // MARK: A3 and A4

    @Test func eachPressRunsOnlyItsOwn() throws {
        let key = try key([automation("Single"), automation("Double", "b1", .double), automation("Long", "b1", .long),
                           automation("Other", "b2")])
        #expect(key.runs(.single).map(\.id) == ["Single"])
        #expect(key.runs(.double).map(\.id) == ["Double"])
        #expect(key.runs(.long).map(\.id) == ["Long"])
    }

    @Test func offPausedAndFreeKeysRunNothing() throws {
        // A paused automation is off in HomeKit.
        let off = try key([automation("Off", on: false)])
        #expect(off.state == .off && off.live.isEmpty)
        let free = try key([])
        #expect(free.state == .notSetUp && free.live.isEmpty)
        let runner = RemoteRunner()
        var asked: [String] = []
        for key in [off, free] {
            for press in Press.allCases {
                #expect(runner.press(press, on: key) { asked.append($0); return .ran } == nil)
            }
        }
        #expect(asked.isEmpty && runner.runs == 0 && runner.lit.isEmpty)
        #expect(try key([automation("Off", on: false), automation("Long", "b1", .long)]).state == .live)
    }

    @Test func aTapIsImmediateWithoutADoublePress() async {
        let clock = RemoteClock(), press = RemoteKeyPress(sleep: clock.sleep)
        var fired: [Press] = []
        press.down { fired.append($0) }
        press.tap(waits: false) { fired.append($0) }
        #expect(fired == [.single])
        press.up { fired.append($0) }
        await clock.advance()
        #expect(fired == [.single])
    }

    @Test func aTapWaitsForASecondOnlyWithADoublePress() async {
        let clock = RemoteClock(), press = RemoteKeyPress(sleep: clock.sleep)
        var fired: [Press] = []
        let fire: RemoteKeyPress.Fire = { fired.append($0) }
        press.tap(waits: true, fire)
        #expect(fired.isEmpty)
        await clock.advance()
        #expect(fired == [.single])
        press.tap(waits: true, fire)
        press.down(fire)
        press.up(fire)
        press.tap(waits: true, fire)
        await clock.advance()
        #expect(fired == [.single, .double])
    }

    @Test func aHoldRunsOnceWhileHeldAndIsNotATap() async {
        let clock = RemoteClock(), press = RemoteKeyPress(sleep: clock.sleep)
        var fired: [Press] = []
        let fire: RemoteKeyPress.Fire = { fired.append($0) }
        press.down(fire)
        await clock.advance()
        #expect(fired == [.long] && press.held)
        press.up(fire)
        press.tap(waits: true, fire)
        await clock.advance()
        #expect(fired == [.long] && !press.held)
        // The next press starts over.
        press.tap(waits: false, fire)
        #expect(fired == [.long, .single])
    }

    @Test func slidingOffRunsNothing() async {
        let clock = RemoteClock(), press = RemoteKeyPress(sleep: clock.sleep)
        var fired: [Press] = []
        press.down { fired.append($0) }
        press.up { fired.append($0) }
        await clock.advance()
        await clock.advance()
        #expect(fired.isEmpty)
    }

    @Test func aTapThenAHoldOrASlideStillCountsTheTap() async {
        let clock = RemoteClock(), press = RemoteKeyPress(sleep: clock.sleep)
        var fired: [Press] = []
        let fire: RemoteKeyPress.Fire = { fired.append($0) }
        press.tap(waits: true, fire)
        press.down(fire)
        await clock.advance()
        #expect(fired == [.single, .long])
        press.up(fire)
        await clock.advance()
        fired = []
        press.tap(waits: true, fire)
        press.down(fire)
        press.up(fire)
        await clock.advance()
        #expect(fired == [.single])
    }

    // MARK: A5 and A6

    private func write(_ id: String, _ service: String, _ kind: AutomationRunPlan.Kind, _ value: Double?) -> AutomationRunPlan.Write {
        .init(id: id, serviceID: service, kind: kind, value: value)
    }

    @Test func aSceneIsRunAndATriggersOwnActionsAreWritten() {
        let writes = [write("on", "lamp", .power, 1), write("level", "lamp", .other, 40), write("tv", "tv", .active, 0)]
        #expect(AutomationRunPlan.steps([.init(id: "scene", isTriggerOwned: false, writes: writes)], purifiers: []) == [.scene("scene")])
        // Every write once, a lamp's level before its power.
        #expect(AutomationRunPlan.steps([.init(id: "own", isTriggerOwned: true, writes: writes)], purifiers: [])
                == [.writes([["level", "on"], ["tv"]])])
    }

    @Test func activeGoesFirstWhenOnAndLastWhenOff() {
        let on = [write("target", "h", .other, 50), write("mode", "h", .mode, 1), write("active", "h", .active, 1)]
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: on)], purifiers: [])
                == [.writes([["active", "mode", "target"]])])
        let off = [write("active", "h", .active, 0), write("target", "h", .other, 50)]
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: off)], purifiers: [])
                == [.writes([["target", "active"]])])
    }

    /// An older fan has `PowerState` in place of `Active`: on before its speed, as the app's own writes.
    @Test func aFansPowerGoesFirstWhenOnAndLastWhenOff() {
        let power = AutomationRunPlan.Kind.powerState(isFan: true)
        let on = [write("speed", "fan", .speed, 50), write("power", "fan", power, 1)]
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: on)], purifiers: []) == [.writes([["power", "speed"]])])
        let off = [write("power", "fan", power, 0), write("direction", "fan", .other, 1)]
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: off)], purifiers: [])
                == [.writes([["direction", "power"]])])
        #expect(AutomationRunPlan.Kind.powerState(isFan: false) == .power)
    }

    @Test func aPurifiersSpeedGoesAlone() {
        let writes = [write("active", "p", .active, 1), write("manual", "p", .mode, 0), write("speed", "p", .speed, 50)]
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: writes)], purifiers: ["p"]) == [.writes([["speed"]])])
        // A scene that still holds them isn't run as it is.
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: false, writes: writes)], purifiers: ["p"]) == [.writes([["speed"]])])
        // Turning it off stays.
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: [write("active", "p", .active, 0)])], purifiers: ["p"])
                == [.writes([["active"]])])
    }

    @Test func oneActionThatCannotRunRefusesTheWhole() throws {
        let fine = AutomationRunPlan.ActionSet(id: "a", isTriggerOwned: true, writes: [write("on", "lamp", .power, 1)])
        var other = fine
        other.hasOther = true
        #expect(AutomationRunPlan.steps([other], purifiers: []) == nil)
        #expect(AutomationRunPlan.steps([fine, other], purifiers: []) == nil)
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: [write("text", "tv", .other, nil)])], purifiers: []) == nil)
        #expect(AutomationRunPlan.steps([.init(id: "a", isTriggerOwned: true, writes: [])], purifiers: []) == nil)
        #expect(AutomationRunPlan.steps([], purifiers: []) == nil)
        let key = try key([automation("Song", canRun: false)])
        #expect(key.state == .cannotRun && key.runs(.single).isEmpty)
    }

    @Test func aSampleKeyChangesOnlyItsDevices() async throws {
        let store = S()
        let before = try #require(store.room)
        let id = try #require(before.automations.first { $0.name == "Lamps at 40%" }).id
        #expect(await store.runAutomation(triggerID: id) == .ran)
        let after = try #require(store.room)
        #expect(after.lights.flatMap(\.channels).filter { [S.leftLampID, S.rightLampID].contains($0.id) }.allSatisfy { $0.isOn && $0.level == 40 })
        #expect(after.automations == before.automations)
        let off = try #require(before.automations.first { $0.name == "Closet Light" })
        #expect(await store.runAutomation(triggerID: off.id) == .refused)
        // Not started by a button.
        #expect(await store.runAutomation(triggerID: S.samplePausedTriggerID) == .refused)
    }

    // MARK: A7

    @Test func aFailureShowsUntilAPressWorks() async throws {
        let key = try key([automation("Closet Light")])
        let runner = RemoteRunner(sleep: { _ in })
        await runner.press(.single, on: key) { _ in .failed(["Closet Lamp"]) }?.value
        let warning = try #require(runner.failure?.warning)
        #expect(warning.kind == .failed)
        #expect(warning.title == "Couldn’t Run Closet Light")
        #expect(warning.detail == "Closet Lamp didn’t respond.")
        // Nothing was run, so nothing is known to work.
        await runner.press(.single, on: key) { _ in .refused }?.value
        #expect(runner.failure != nil)
        await runner.press(.single, on: key) { _ in .ran }?.value
        #expect(runner.failure == nil)
    }

    @Test func anOlderPressDoesNotClearANewerFailure() async throws {
        let key = try key([automation("A")])
        let runner = RemoteRunner(sleep: { _ in }), gate = RemoteClock()
        let slow = runner.press(.single, on: key) { _ in
            try? await gate.sleep(.zero)
            return .ran
        }
        await runner.press(.single, on: key) { _ in .failed([]) }?.value
        #expect(runner.failure != nil)
        await gate.advance()
        await slow?.value
        #expect(runner.failure != nil)
    }

    @Test func everyAutomationOnThePressRunsOnce() async throws {
        let key = try key([automation("A"), automation("B"), automation("C", on: false), automation("D", canRun: false)])
        let runner = RemoteRunner(sleep: { _ in })
        var asked: [String] = []
        await runner.press(.single, on: key) { asked.append($0); return .ran }?.value
        #expect(asked.sorted() == ["A", "B"])
        #expect(runner.runs == 1)
    }

    // MARK: A8

    @Test func onlySupportedPressesAreListed() throws {
        let key = try key([automation("Double", "b1", .double)], presses: [.single, .long])
        #expect(key.supported == [.single, .long])
        #expect(key.automations(.double).isEmpty)
        #expect(Remote.presses(validValues: [2, 0]) == [.single, .long])
        #expect(Remote.presses(validValues: nil) == Press.allCases)
        #expect(Remote.presses(validValues: []) == Press.allCases)
        #expect(Remote.presses(startingAt: nil) == Press.allCases)
        #expect(Remote.presses(startingAt: 2) == [.long])
        #expect(Remote.presses(startingAt: 9).isEmpty)
    }

    @Test func theBuilderOffersTheSamePresses() {
        let vocabulary = AutomationVocabulary(room: room([], buttons: [button("b1", presses: [.single, .long]), button("b2", presses: [.long])]))
        #expect(WhenOptions.states(of: .button(buttonID: "b1", press: .single), vocabulary: vocabulary)
                == [.button(buttonID: "b1", press: .single), .button(buttonID: "b1", press: .long)])
        // A saved automation keeps its press.
        #expect(WhenOptions.states(of: .button(buttonID: "b1", press: .double), vocabulary: vocabulary).count == 3)
        #expect(WhenOptions.start(for: .button("b1"), from: .button(buttonID: "b1", press: .double), vocabulary: vocabulary)
                == .button(buttonID: "b1", press: .double))
        #expect(WhenOptions.start(for: .button("b2"), from: .button(buttonID: "b1", press: .single), vocabulary: vocabulary)
                == .button(buttonID: "b2", press: .long))
    }

    @Test func addStartsADraftWithTheButtonAndPress() {
        let draft = AutomationDraft.starting(buttonID: "b1", press: .long)
        #expect(draft.start == .button(buttonID: "b1", press: .long))
        #expect(draft.triggerID == nil && draft.steps.isEmpty && draft.conditions.isEmpty && !draft.hasNoStart)
    }

    @Test func aRoomOpenedWithARequestHandsItToItsBuilder() {
        let destination = RoomDestination(id: "room", name: "Room", request: .add(buttonID: "b1", press: .single))
        #expect(destination != RoomDestination(id: "room", name: "Room"))
        #expect(destination.request == .add(buttonID: "b1", press: .single))
    }

    // MARK: A9

    /// Fails before 27: the popover looked for automations by the fixture's own ID, the accessory's.
    @Test func aRemotesAutomationsAreFoundByItsButtons() throws {
        let bedroom = S.bedroom()
        let fixture = try #require(bedroom.fixtures.first { $0.id == S.bedroomRemoteID })
        #expect(DeviceAutomations.using([fixture.id], in: bedroom).isEmpty)
        let remote = Remote(fixture: fixture, room: bedroom)
        #expect(remote.keys.map { $0.face?.name } == ["Lamps at 40%", "Reading Time", "Closet Light", nil])
        #expect(remote.keys.map(\.state) == [.live, .live, .off, .notSetUp])
        #expect(remote.keys[1].automations(.long).map(\.name) == ["All Lamps Off"])
        #expect(remote.keys[1].automations(.single).first?.buttonStart?.turnsOffAfter == true)
        // One that only acts in another room too.
        let watching = Remote(fixture: self.fixture, room: room([], buttons: [button("b1")], watching: [automation("Elsewhere")]))
        #expect(watching.keys.first?.runs(.single).map(\.id) == ["Elsewhere"])
    }
}

/// Lets a test end each wait itself.
@MainActor
private final class RemoteClock {
    private var waits: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { waits.append($0) }
        try Task.checkCancellation()
    }

    func advance() async {
        for _ in 0..<20 { await Task.yield() }
        let ended = waits
        waits = []
        for wait in ended { wait.resume() }
        for _ in 0..<20 { await Task.yield() }
    }
}
