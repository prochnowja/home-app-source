import Foundation
import Testing
@testable import HomeApp

/// 24 - Garage Door, Lock and Outlet Popovers, criteria A2, A3, A4, A5 and A10.
@MainActor
struct SlideTests {
    private func fixture(_ kind: RoomFixture.Kind, _ state: Int?, reachable: Bool = true, obstructed: Bool = false) -> RoomFixture {
        RoomFixture(id: "device", name: "Device", kind: kind, reachable: reachable, state: state, target: state, writable: true,
                    obstructed: obstructed)
    }

    /// Lets go after pulling this far, as the control does, and writes what that asks for.
    private func pull(_ fixture: RoomFixture, _ pulled: Double, moved: Bool = true, writer: SlideWriter, store: FakeHomeStore) async {
        let state = SlideState(fixture: fixture, asked: writer.asked)
        guard let end = state.track.release(pulled: pulled, moved: moved) else { return }
        await writer.move(to: state.target(end), hold: .zero) { await store.updateFixture(fixture.id, target: $0) }?.value
    }

    // MARK: A2

    @Test(arguments: [RoomFixture.Kind.garageDoor, .lock])
    func aDoorOrLockWritesOnlyPastTheStickingPoint(_ kind: RoomFixture.Kind) async {
        let store = FakeHomeStore(automations: [])
        let writer = SlideWriter()
        let closed = fixture(kind, 1), open = fixture(kind, 0)
        await pull(closed, 0, moved: false, writer: writer, store: store)
        await pull(closed, 0.03, moved: false, writer: writer, store: store)
        await pull(closed, 0.59, writer: writer, store: store)
        // Out past the point and back again before letting go.
        await pull(closed, 0.1, writer: writer, store: store)
        await pull(closed, -1, writer: writer, store: store)
        await pull(open, -0.59, writer: writer, store: store)
        #expect(store.fixtureTargets.isEmpty)
        await pull(closed, 0.61, writer: writer, store: store)
        await pull(open, -0.61, writer: writer, store: store)
        #expect(store.fixtureTargets == [0, 1])
    }

    @Test func theHandleLagsThenSnaps() {
        let track = SlideState(fixture: fixture(.garageDoor, 1)).track
        #expect(track.position(pulled: 0.4) == 0.4 * SlideTrack.lag)
        #expect(track.position(pulled: 0.6) == 1)
        // Where it can't go it gives only a little.
        #expect(track.position(pulled: -0.9) == -0.05)
        #expect(track.nudge > 0)
        #expect(SlideState(fixture: fixture(.garageDoor, 0)).track.nudge < 0)
    }

    // MARK: A3

    @Test func anOutletFlipsWithATapOrASlideOneWriteEach() async {
        let store = FakeHomeStore(automations: [])
        let writer = SlideWriter()
        await pull(fixture(.outlet, 0), 0, moved: false, writer: writer, store: store)
        #expect(store.fixtureTargets == [1])
        await pull(fixture(.outlet, 1), 0, moved: false, writer: writer, store: store)
        #expect(store.fixtureTargets == [1, 0])
        await pull(fixture(.outlet, 0), 0.36, writer: writer, store: store)
        #expect(store.fixtureTargets == [1, 0, 1])
        await pull(fixture(.outlet, 0), 0.34, writer: writer, store: store)
        // Out and back to where it started isn't a tap.
        await pull(fixture(.outlet, 0), 0, writer: writer, store: store)
        #expect(store.fixtureTargets == [1, 0, 1])
    }

    @Test func aSwitchIsTheSameSlideAndWritesOnlyItsOwnChannel() {
        let device = Device(id: "wall", name: "Wall Switch", kind: .powerSwitch, reachable: true, unreachableSince: nil,
                            channels: [Channel(id: "wall.fan", name: "Fan", isOn: true, level: nil)])
        let state = SlideState(fixture: SlideState.fixture(for: device), failed: 0, isSwitch: true)
        #expect(state.track == SlideState(fixture: fixture(.outlet, 1)).track)
        #expect(state.fixture.id == "wall.fan" && state.tone == .on && state.actions == [.down])
        #expect(state.warnings.map(\.detail) == ["The switch didn’t respond. Tap to try again."])
    }

    @Test func aRoomWriteSaysWhetherItWorked() async throws {
        let writes = RoomLightWrites(defaults: nil)
        let store = SampleHomeStore()
        #expect(await writes.send([ChannelWrite(channelID: SampleHomeStore.ceilingLightID, on: true, level: nil)], roomID: "room", store: store))
        let away = try #require(store.room?.air.first { !$0.reachable }?.channels.first?.id)
        #expect(!(await writes.send([ChannelWrite(channelID: away, on: true, level: nil)], roomID: "room", store: store)))
    }

    /// The review's finding: a flip while another of the room's writes is out isn't dropped.
    @Test func aSwitchWaitsForTheRoomsOtherWrites() async {
        let writes = RoomLightWrites(defaults: nil)
        let store = SampleHomeStore()
        let light = SampleHomeStore.ceilingLightID, fan = SampleHomeStore.ceilingFanID
        func isOn(_ id: String) -> Bool? { store.room?.lights.flatMap(\.channels).first { $0.id == id }?.isOn }
        let fanOn = isOn(fan) == true
        let first = Task { await writes.send([ChannelWrite(channelID: light, on: true, level: nil)], roomID: "room", store: store) }
        while !writes.writing.contains("room") { await Task.yield() }
        #expect(await writes.sendInTurn([ChannelWrite(channelID: fan, on: !fanOn, level: nil)], roomID: "room", store: store))
        #expect(await first.value)
        #expect(isOn(fan) == !fanOn && isOn(light) == true)
    }

    @Test func aFlipDuringAWriteGoesNextAndIsNotLost() async {
        let store = FakeHomeStore(automations: [])
        let writer = SlideWriter()
        let write: @MainActor (Int) async -> Bool = { await store.updateFixture("device", target: $0) }
        store.willUpdateFixture = { target in
            guard target == 0, store.fixtureTargets.count == 1 else { return }
            writer.move(to: 1, hold: .zero, write: write)
            // The door reports it started opening while Close waits its turn.
            writer.reported(2, kind: .garageDoor)
        }
        await writer.move(to: 0, hold: .zero, write: write)?.value
        #expect(store.fixtureTargets == [0, 1])
        #expect(writer.asked == nil && writer.failed == nil)
    }

    // MARK: A4

    @Test func aMovingDoorReverses() {
        let opening = SlideState(fixture: fixture(.garageDoor, 2)).track, closing = SlideState(fixture: fixture(.garageDoor, 3)).track
        #expect(opening.rest == 1 && opening.ends == [.down] && opening.release(pulled: -0.7, moved: true) == .down)
        #expect(closing.rest == 0 && closing.ends == [.up] && closing.release(pulled: 0.7, moved: true) == .up)
        #expect(SlideState(fixture: fixture(.garageDoor, 2)).status == "Opening…")
        #expect(SlideState(fixture: fixture(.garageDoor, 3)).tone == .open)
    }

    @Test func obstructedOnlyOpensAndStoppedOrJammedGoesEitherWay() {
        #expect(SlideState(fixture: fixture(.garageDoor, 4, obstructed: true)).track.ends == [.up])
        #expect(SlideState(fixture: fixture(.garageDoor, 0, obstructed: true)).track.ends.isEmpty)
        for state in [SlideState(fixture: fixture(.garageDoor, 4)), SlideState(fixture: fixture(.lock, 2))] {
            #expect(state.track.rest == 0.5 && state.track.ends == [.up, .down])
            #expect(state.track.release(pulled: 0.31, moved: true) == .up)
            #expect(state.track.release(pulled: -0.31, moved: true) == .down)
            #expect(state.track.release(pulled: 0.29, moved: true) == nil)
            #expect(state.track.release(pulled: 0, moved: false) == nil)
            #expect(state.actions == [.down, .up])
        }
    }

    @Test func noResponseDoesNotMove() {
        for kind in [RoomFixture.Kind.garageDoor, .lock, .outlet] {
            let state = SlideState(fixture: fixture(kind, 0, reachable: false))
            #expect(state.track.ends.isEmpty && state.actions.isEmpty && state.status == nil)
            #expect(state.track.release(pulled: 0, moved: false) == nil)
            #expect(state.track.rest == (kind == .outlet ? 0 : 1), "its last known state")
        }
    }

    // MARK: A5

    @Test func everyProblemIsAnIconWithItsOwnWords() {
        var lock = fixture(.lock, 2)
        (lock.battery, lock.lowBattery) = (18, true)
        #expect(SlideState(fixture: lock, failed: 1).warnings.map(\.title) == ["Battery Low", "Lock Jammed", "Couldn’t Lock"])
        #expect(SlideState(fixture: lock).warnings.first?.detail == "18% left")
        #expect(SlideState(fixture: lock).status == "Jammed")
        lock.reachable = false
        #expect(SlideState(fixture: lock, failed: 1).warnings.map(\.kind) == [.lowBattery, .noResponse])
        // Its own report decides, never the percentage.
        var weak = fixture(.lock, 1)
        weak.battery = 3
        #expect(SlideState(fixture: weak).warnings.isEmpty)

        let blocked = SlideState(fixture: fixture(.garageDoor, 4, obstructed: true))
        #expect(blocked.warnings == [.obstructed] && blocked.status == "Stopped")
        #expect(SlideState(fixture: fixture(.garageDoor, 1), failed: 0).warnings
            == [.failed("Couldn’t Open", detail: "The garage door didn’t respond. Slide to try again.")])
        #expect(SlideState(fixture: fixture(.outlet, 0), failed: 1).warnings
            == [.failed("Couldn’t Turn On", detail: "The outlet didn’t respond. Tap to try again.")])
        // It got there after all.
        #expect(SlideState(fixture: fixture(.garageDoor, 2), failed: 0).warnings.isEmpty)
    }

    @Test func aFailedWriteSpringsBackAndGoesAtTheNextSuccessOrStateChange() async {
        let store = FakeHomeStore(automations: [])
        let writer = SlideWriter()
        let door = fixture(.garageDoor, 1)
        store.fixtureSucceeds = false
        await pull(door, 1, writer: writer, store: store)
        #expect(writer.failed == 0 && writer.asked == nil)
        #expect(SlideState(fixture: door, asked: writer.asked).track.rest == 0)
        store.fixtureSucceeds = true
        await pull(door, 1, writer: writer, store: store)
        #expect(writer.failed == nil)
        store.fixtureSucceeds = false
        await pull(door, 1, writer: writer, store: store)
        #expect(writer.failed == 0)
        writer.reported(4, kind: .garageDoor)
        #expect(writer.failed == nil)
    }

    @Test func whatWasAskedShowsUntilTheDeviceAnswers() async {
        let door = fixture(.garageDoor, 1)
        let asked = SlideState(fixture: door, asked: 0)
        #expect(asked.track.rest == 1 && asked.status == "Opening…" && asked.tone == .open && asked.actions == [.down])
        let locking = SlideState(fixture: fixture(.lock, 0), asked: 1)
        #expect(locking.track.rest == 0 && locking.status == "Locking…" && locking.tone == .open)

        let writer = SlideWriter()
        let task = writer.move(to: 1, hold: .seconds(60)) { _ in true }
        while writer.asked == nil { await Task.yield() }
        for _ in 0..<20 { await Task.yield() }
        // An opening door reaches the top before it turns round: Close still shows.
        writer.reported(0, kind: .garageDoor)
        #expect(writer.asked == 1)
        writer.reported(3, kind: .garageDoor)
        #expect(writer.asked == nil)
        task?.cancel()
    }

    // MARK: 24c

    /// Asks, lets the write go out, and gives back the writer as the device is about to answer.
    private func sent(_ target: Int, from state: Int) async -> SlideWriter {
        let writer = SlideWriter()
        writer.move(to: target, from: state, hold: .seconds(60)) { _ in true }
        for _ in 0..<20 { await Task.yield() }
        return writer
    }

    /// The popover's state with the device reporting this.
    private func seen(_ writer: SlideWriter, _ kind: RoomFixture.Kind, _ state: Int?) -> SlideState {
        var fixture = fixture(kind, state)
        // Only the reported state matters here.
        fixture.target = nil
        return SlideState(fixture: writer.shown(fixture), asked: writer.asked, failed: writer.failed)
    }

    @Test(arguments: [(RoomFixture.Kind.lock, 0), (.lock, 1), (.outlet, 0), (.outlet, 1), (.garageDoor, 0), (.garageDoor, 1)])
    func aLateOldReportMovesNothingBack(_ kind: RoomFixture.Kind, _ target: Int) async {
        let old = 1 - target
        let writer = await sent(target, from: old)
        writer.reported(target, kind: kind)
        let there = seen(writer, kind, target)
        #expect(there.fixture.state == target && writer.asked == nil)
        writer.reported(old, kind: kind)
        #expect(seen(writer, kind, old) == there)
        writer.reported(target, kind: kind)
        #expect(seen(writer, kind, target) == there)
    }

    @Test func aChangeThatStaysStillShows() async throws {
        let writer = await sent(1, from: 0)
        writer.reported(1, kind: .lock, settling: .milliseconds(20))
        writer.reported(0, kind: .lock)
        for _ in 0..<100 where seen(writer, .lock, 0).fixture.state != 0 { try await Task.sleep(for: .milliseconds(20)) }
        let state = seen(writer, .lock, 0)
        #expect(state.fixture.state == 0 && state.track.rest == 1 && state.tone == .open && state.status == "Unlocked")
    }

    @Test func aJamAStopAndAFailedWriteShowAtOnce() async {
        let lock = await sent(1, from: 0)
        lock.reported(1, kind: .lock)
        lock.reported(2, kind: .lock)
        #expect(seen(lock, .lock, 2).warnings == [.jammed])
        // Jammed isn't an answer to hold on to.
        lock.reported(0, kind: .lock)
        #expect(seen(lock, .lock, 0).status == "Unlocked")

        let door = await sent(0, from: 1)
        door.reported(2, kind: .garageDoor)
        door.reported(4, kind: .garageDoor)
        #expect(seen(door, .garageDoor, 4).status == "Stopped")

        let failing = SlideWriter()
        await failing.move(to: 0, from: 1, hold: .zero) { _ in false }?.value
        #expect(seen(failing, .lock, 1).track.rest == 0 && failing.failed == 0)
    }

    @Test(arguments: [0, 1])
    func aLockThatDoesNotKnowWhileItTurnsKeepsWhatWasAsked(_ target: Int) async {
        let writer = await sent(target, from: 1 - target)
        let asked = seen(writer, .lock, 1 - target)
        writer.reported(3, kind: .lock)
        #expect(writer.asked == target)
        #expect(seen(writer, .lock, 3) == asked)
        writer.reported(target, kind: .lock)
        #expect(writer.asked == nil && seen(writer, .lock, target).track.rest == (target == 0 ? 1 : 0))
    }

    @Test(arguments: [0, 1])
    func slidBackWhileItTurnsItIsNotThereYet(_ start: Int) async {
        let writer = await sent(1 - start, from: start)
        writer.reported(3, kind: .lock)
        writer.move(to: start, from: start, hold: .seconds(60)) { _ in true }
        for _ in 0..<20 { await Task.yield() }
        let state = seen(writer, .lock, 3)
        #expect(state.status == (start == 1 ? "Locking…" : "Unlocking…"))
        #expect(state.tone == .open && state.track.rest == (start == 1 ? 0 : 1))
        writer.reported(start, kind: .lock)
        #expect(writer.asked == nil && seen(writer, .lock, start).status == (start == 1 ? "Locked" : "Unlocked"))
    }

    @Test func aNewSlideEndsTheWaitForTheLastOne() async {
        let writer = await sent(1, from: 0)
        writer.reported(1, kind: .lock)
        writer.move(to: 0, from: 1, hold: .seconds(60)) { _ in true }
        for _ in 0..<20 { await Task.yield() }
        writer.reported(0, kind: .lock)
        #expect(seen(writer, .lock, 0).status == "Unlocked" && writer.asked == nil)
    }

    @Test func sinceShowsOnlyWhereTheAppSawTheChange() {
        #expect(SlideState(fixture: fixture(.lock, 1)).status == "Locked")
        var seen = fixture(.garageDoor, 1)
        seen.since = .now
        #expect(SlideState(fixture: seen).status?.hasPrefix("Closed · since ") == true)
        #expect(SlideState(fixture: seen, asked: 0).status == "Opening…")
    }

    // MARK: Show As, A10

    @Test func anOutletOutsideTheRoomsLightsReadsOutlet() throws {
        let room = try #require(SampleHomeStore.otherRooms().first { $0.fixtures.contains { $0.kind == .outlet } })
        func context(_ choices: RoomChoices = .init(), saved: SavedState = .init()) -> DeviceRoomContext {
            DeviceRoomContext(room: room, choices: choices, write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in },
                              setRelay: { _, _ in }, saved: saved)
        }
        let id = SampleHomeStore.outletID
        let outlet = context().device(service: id, name: "Outlet")
        #expect(RoomArrangement.offersShowAs(outlet))
        #expect(context().shownAsText(outlet) == "Outlet")
        #expect(context(saved: SavedState(includedLightIDs: [outlet.id])).shownAsText(outlet) == "Light")
        #expect(context(.init(switchChannelIDs: [id])).shownAsText(outlet) == "Switch")
        #expect(context(.init(fanChannelIDs: [id])).shownAsText(outlet) == "Fan")
    }

    @Test func onlyDoorsLocksAndOutletsAreTimedOrWatchedForMore() {
        #expect(HomeKitStore.timedTypes.count == 3)
        #expect(HomeKitStore.lockTypes.isDisjoint(with: HomeKitStore.shownTypes))
    }
}
