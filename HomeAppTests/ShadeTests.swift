import HomeKit
import Testing
@testable import HomeApp

/// 25 - Shade Popover, criteria A2, A3, A4, A6 and A9.
@MainActor
struct ShadeTests {
    private func shade(_ state: Int? = 60, target: Int? = nil, motion: RoomFixture.ShadeMotion? = nil, canHold: Bool = true,
                       reachable: Bool = true, writable: Bool = true, obstructed: Bool = false) -> RoomFixture {
        RoomFixture(id: "shade", name: "Shade", kind: .shade, reachable: reachable, state: state, target: target ?? state,
                    writable: writable, obstructed: obstructed, motion: motion, canHold: canHold)
    }

    // MARK: A2

    @Test func dragLandsOnStopsAndTheShadesStep() {
        #expect(ShadeLogic.snap(-20, step: nil) == 0)
        #expect(ShadeLogic.snap(2.4, step: nil) == 0)
        #expect(ShadeLogic.snap(57.5, step: 1) == 60)
        #expect(ShadeLogic.snap(55.2, step: 1) == 55)
        #expect(ShadeLogic.snap(140, step: nil) == 100)
        #expect(ShadeLogic.snap(55, step: 25) == 50)
        #expect(ShadeLogic.snap(93, step: 25) == 100)
        #expect(ShadeLogic.snap(4, step: 5) == 5)
    }

    @Test func aReleaseWritesOnce() async {
        let store = FakeHomeStore(automations: [])
        let writer = ShadeWriter(hold: .zero)
        await writer.move(shade(), to: 30, store: store)?.value
        #expect(store.fixtureTargets == [30])
        #expect(writer.asked == nil)
        #expect(writer.failed == nil)
        // Let go where it already is: nothing to write.
        #expect(writer.move(shade(), to: 60, store: store) == nil)
        #expect(store.fixtureTargets == [30])
    }

    @Test func onlyTheLastPositionAskedForMeanwhileGoesNext() async {
        let store = FakeHomeStore(automations: [])
        let writer = ShadeWriter(hold: .zero)
        store.willUpdateFixture = { target in
            guard target == 30 else { return }
            writer.move(shade(), to: 40, store: store)
            writer.move(shade(), to: 80, store: store)
        }
        await writer.move(shade(), to: 30, store: store)?.value
        #expect(store.fixtureTargets == [30, 80])
    }

    @Test func aFailedWriteSaysSoAndForgetsThePosition() async {
        let store = FakeHomeStore(automations: [])
        store.fixtureSucceeds = false
        let writer = ShadeWriter(hold: .zero)
        await writer.move(shade(), to: 30, store: store)?.value
        #expect(writer.failed == .move(30))
        #expect(writer.asked == nil)
        // 24, A9: it stays until the next write that works, or until the shade moves.
        writer.reported()
        #expect(writer.failed == nil)
        await writer.stop(shade(60, target: 100, motion: .opening), store: store)?.value
        #expect(writer.failed == .stop)
        store.fixtureSucceeds = true
        await writer.move(shade(), to: 30, store: store)?.value
        #expect(writer.failed == nil)
    }

    @Test func voiceOverStepsByTenOrTheShadesStep() {
        #expect(ShadeLogic.adjusted(60, up: true, step: nil) == 70)
        #expect(ShadeLogic.adjusted(65, up: false, step: 1) == 60)
        #expect(ShadeLogic.adjusted(100, up: true, step: nil) == 100)
        #expect(ShadeLogic.adjusted(0, up: false, step: nil) == 0)
        #expect(ShadeLogic.adjusted(50, up: true, step: 25) == 75)
    }

    // MARK: A3

    @Test func arrowsMoveFullyAndTurnOffAtTheEnd() async {
        #expect(ShadeLogic.arrow(to: 100, shade()) == .move)
        #expect(ShadeLogic.arrow(to: 0, shade()) == .move)
        #expect(ShadeLogic.arrow(to: 100, shade(100)) == .off)
        #expect(ShadeLogic.arrow(to: 0, shade(100)) == .move)
        #expect(ShadeLogic.arrow(to: 0, shade(0)) == .off)
        for target in [0, 100] {
            #expect(ShadeLogic.arrow(to: target, shade(reachable: false)) == .off)
            #expect(ShadeLogic.arrow(to: target, shade(writable: false)) == .off)
        }
        // An obstructed shade only opens further.
        #expect(ShadeLogic.arrow(to: 0, shade(obstructed: true)) == .off)
        #expect(ShadeLogic.arrow(to: 100, shade(obstructed: true)) == .move)

        let store = FakeHomeStore(automations: [])
        await ShadeWriter(hold: .zero).move(shade(), to: 100, store: store)?.value
        await ShadeWriter(hold: .zero).move(shade(), to: 0, store: store)?.value
        #expect(store.fixtureTargets == [100, 0])
    }

    // MARK: A4

    @Test func stopShowsOnlyWhileItMovesAndCanHold() async {
        let opening = shade(60, target: 75, motion: .opening)
        #expect(ShadeLogic.arrow(to: 100, opening) == .stop)
        #expect(ShadeLogic.arrow(to: 0, opening) == .move)
        let closing = shade(60, target: 0, motion: .closing)
        #expect(ShadeLogic.arrow(to: 0, closing) == .stop)
        #expect(ShadeLogic.arrow(to: 100, closing) == .move)
        // HoldPosition can't be written: the arrow is only off.
        #expect(ShadeLogic.arrow(to: 100, shade(60, target: 75, motion: .opening, canHold: false)) == .off)
        // Stopped short of its target, arrived, or not responding: no Stop.
        #expect(ShadeLogic.arrow(to: 100, shade(60, target: 75)) == .move)
        #expect(ShadeLogic.arrow(to: 100, shade(75, target: 75, motion: .opening)) == .move)
        #expect(ShadeLogic.arrow(to: 100, shade(60, target: 75, motion: .opening, reachable: false)) == .off)

        let store = FakeHomeStore(automations: [])
        await ShadeWriter().stop(opening, store: store)?.value
        #expect(store.holds == ["shade"])
        #expect(store.fixtureTargets.isEmpty)
    }

    /// Stop while a position write is still out, then the same arrow again: it's sent again.
    @Test func theSamePositionAfterStopIsSentAgain() async {
        let store = FakeHomeStore(automations: [])
        let writer = ShadeWriter(hold: .zero)
        store.willUpdateFixture = { _ in
            guard store.fixtureTargets.count == 1 else { return }
            writer.stop(shade(60, target: 100, motion: .opening), store: store)
            writer.move(shade(), to: 100, store: store)
        }
        await writer.move(shade(), to: 100, store: store)?.value
        #expect(store.fixtureTargets == [100, 100])
        #expect(store.holds == ["shade"])
    }

    @Test func statusSaysWhereItIsOrIsGoing() {
        #expect(ShadeLogic.status(shade()) == "60% Open")
        #expect(ShadeLogic.status(shade(100)) == "Open")
        #expect(ShadeLogic.status(shade(0)) == "Closed")
        #expect(ShadeLogic.status(shade(60, target: 75, motion: .opening)) == "Opening to 75%")
        #expect(ShadeLogic.status(shade(60, target: 0, motion: .closing)) == "Closing…")
        #expect(ShadeLogic.status(shade(60, target: 100, motion: .opening)) == "Opening…")
        #expect(ShadeLogic.status(shade(reachable: false)) == "No Response")
        #expect(ShadeLogic.mark(shade(60, target: 75, motion: .opening)) == 75)
        #expect(ShadeLogic.mark(shade(60, target: 75)) == nil)
        #expect(ShadeLogic.mark(shade(), asked: 30) == 30)
    }

    // MARK: A6

    @Test func warningsShowOnlyWhatIsWrong() {
        func shown(_ shade: RoomFixture, failed: ShadeWriter.Request? = nil) -> [AccessoryWarning.Kind] {
            ShadeLogic.warnings(shade, failed: failed).map(\.kind)
        }
        var weak = shade()
        (weak.battery, weak.lowBattery) = (15, true)
        #expect(shown(shade()).isEmpty)
        #expect(shown(weak) == [.lowBattery])
        #expect(shown(shade(reachable: false)) == [.noResponse])
        weak.reachable = false
        #expect(shown(weak) == [.lowBattery, .noResponse])
        // 24, A9: Obstructed and a failed write are icons, and the status line stays the position.
        #expect(shown(shade(obstructed: true), failed: .move(0)) == [.obstructed, .failed])
        #expect(ShadeLogic.status(shade(obstructed: true)) == "60% Open")
        #expect(ShadeLogic.warnings(shade(), failed: .move(100)).map(\.title) == ["Couldn’t Open"])
        #expect(ShadeLogic.warnings(shade(), failed: .move(30)).map(\.title) == ["Couldn’t Move"])
        #expect(ShadeLogic.warnings(shade(), failed: .stop).map(\.title) == ["Couldn’t Stop"])
        // A low percentage alone isn't a warning: only the accessory's own report is.
        var low = shade()
        low.battery = 3
        #expect(!low.lowBattery)
    }

    /// The usage log keeps recording exactly what it did (P3).
    @Test func shadeValuesStayOutOfTheUsageLog() {
        #expect(HomeKitStore.shadeTypes.isDisjoint(with: HomeKitStore.shownTypes))
        #expect(HomeKitStore.lockTypes.isDisjoint(with: HomeKitStore.shownTypes))
    }

    // MARK: A9

    @Test func onlyAShadeCanBeHeld() async throws {
        let room = try #require(SampleHomeStore.otherRooms().first)
        let id = try #require(room.fixtures.first { $0.kind == .shade }?.id)
        let store = SampleHomeStore(room: room)
        #expect(await store.holdFixture(id))
        #expect(!(await store.holdFixture("another")))
        for other in SampleHomeStore.otherRooms().flatMap(\.fixtures) where other.kind != .shade {
            #expect(!other.canHold && !other.lowBattery && other.motion == nil)
        }
    }
}
