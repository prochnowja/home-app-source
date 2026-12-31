import Foundation
import Matter
import Testing
@testable import HomeApp

/// 26 - Robot Vacuum Popover: what the buttons, rooms, words and warnings say (V1–V7).
struct VacuumLogicTests {
    private typealias Vacuum = RoomFixture.Vacuum

    private func vacuum(_ state: Vacuum.State?, _ commands: [Vacuum.Command] = [], selected: [UInt32]? = [2, 3]) -> Vacuum {
        Vacuum(state: state, commands: commands,
               areas: [.init(id: 1, name: "Living Room"), .init(id: 2, name: "Office"), .init(id: 3, name: "Hall")],
               selectedAreaIDs: selected, canSelectAreas: true)
    }

    @Test func theRightButtonFollowsTheVacuum() {
        #expect(VacuumLogic.button(vacuum(.docked, [.start])) == .start(enabled: true))
        #expect(VacuumLogic.button(vacuum(.running, [.pause, .dock])) == .pause)
        #expect(VacuumLogic.button(vacuum(.paused, [.resume, .dock])) == .resume)
        #expect(VacuumLogic.button(vacuum(.seekingCharger, [.pause])) == .returning(pauses: true))
        #expect(VacuumLogic.button(vacuum(.seekingCharger)) == .returning(pauses: false))
        #expect(VacuumLogic.button(vacuum(.running, [.dock])) == .dock)
        for state in [Vacuum.State.error, .docked, .charging, .running, .paused] {
            #expect(VacuumLogic.button(vacuum(state)) == nil)
        }
        #expect(VacuumButton.returning(pauses: false).command == nil)
        #expect(VacuumButton.start(enabled: false).command == nil)
    }

    @Test func aHoldOnlyDocksAVacuumThatAcceptsIt() {
        #expect(VacuumLogic.holds(.pause, vacuum(.running, [.pause, .dock])))
        #expect(VacuumLogic.holds(.resume, vacuum(.paused, [.resume, .dock])))
        #expect(!VacuumLogic.holds(.pause, vacuum(.running, [.pause])))
        #expect(!VacuumLogic.holds(.returning(pauses: true), vacuum(.seekingCharger, [.pause, .dock])))
        #expect(!VacuumLogic.holds(.start(enabled: true), vacuum(.docked, [.start])))
    }

    @Test func theBasicsAloneStillStart() {
        let basic = Vacuum(state: .docked, commands: [.start])
        #expect(VacuumLogic.button(basic) == .start(enabled: true))
        #expect(!VacuumLogic.offersType(basic))
        #expect(VacuumLogic.rooms(basic, picked: []).isEmpty)
        #expect(VacuumLogic.status(basic) == "Docked")
        #expect(VacuumLogic.warnings(basic, checked: true, failed: nil).isEmpty)
        // Its rooms are on their way: a plain Start could clean an old selection.
        var waiting = basic
        waiting.awaitingAreas = true
        #expect(VacuumLogic.button(waiting) == .start(enabled: false))
    }

    @Test func eachTapGoesToTheNextReportedType() {
        #expect(VacuumLogic.nextType(after: .vacuum, in: [.vacuum, .mop, .vacuumAndMop]) == .mop)
        #expect(VacuumLogic.nextType(after: .vacuumAndMop, in: [.vacuum, .mop, .vacuumAndMop]) == .vacuum)
        #expect(VacuumLogic.nextType(after: .vacuum, in: [.vacuum, .vacuumAndMop]) == .vacuumAndMop)
        #expect(VacuumLogic.nextType(after: .vacuum, in: [.vacuum]) == nil)
        var one = vacuum(.docked, [.start])
        (one.cleaningType, one.cleaningTypes) = (.vacuum, [.vacuum])
        #expect(!VacuumLogic.offersType(one))
        one.cleaningTypes = [.vacuum, .mop]
        #expect(VacuumLogic.offersType(one))
        one.cleaningType = nil
        #expect(!VacuumLogic.offersType(one))
    }

    @Test func roomsArePickedOneByOneOrAsTheWholeHome() {
        let docked = vacuum(.docked, [.start])
        #expect(VacuumLogic.firstPicks(docked) == [2, 3])
        #expect(VacuumLogic.firstPicks(vacuum(.docked, [.start], selected: [])) == [1, 2, 3])
        #expect(VacuumLogic.firstPicks(vacuum(.docked, [.start], selected: [99])) == [1, 2, 3])
        #expect(VacuumLogic.toggled(.wholeHome, [2], in: docked) == [1, 2, 3])
        #expect(VacuumLogic.toggled(.wholeHome, [1, 2, 3], in: docked) == [1, 2, 3])
        // Unpicking the last room goes back to the whole home (26b).
        #expect(VacuumLogic.toggled(.area(2), [2], in: docked) == [1, 2, 3])
        #expect(VacuumLogic.toggled(.area(2), [1, 2, 3], in: docked) == [2])
        #expect(VacuumLogic.toggled(.area(2), [2, 3], in: docked) == [3])
        #expect(VacuumLogic.toggled(.area(1), [2, 3], in: docked) == [1, 2, 3])
        // In the vacuum's order, and only what it still reports.
        #expect(VacuumLogic.areaIDs([3, 99, 1], in: docked) == [1, 3])

        let some = VacuumLogic.rooms(docked, picked: [2])
        #expect(some.map(\.name) == ["Whole Home", "Living Room", "Office", "Hall"])
        #expect(some.map(\.mark) == [.unpicked, .unpicked, .picked, .unpicked])
        #expect(VacuumLogic.rooms(docked, picked: [1, 2, 3]).map(\.mark) == [.picked, .unpicked, .unpicked, .unpicked])
    }

    @Test func oneRoomHasNoWholeHome() {
        let one = Vacuum(state: .docked, commands: [.start], areas: [.init(id: 7, name: "Studio")], selectedAreaIDs: [], canSelectAreas: true)
        #expect(VacuumLogic.rooms(one, picked: [7]).map(\.mark) == [.picked])
        #expect(VacuumLogic.toggled(.area(7), [7], in: one) == [7])
    }

    @Test func aRunShowsOnlyItsRoomsAndHowFarItIs() {
        var run = vacuum(.running, [.pause, .dock])
        // Without progress they're all this run's.
        #expect(VacuumLogic.rooms(run, picked: [1]).map(\.name) == ["Office", "Hall"])
        #expect(VacuumLogic.rooms(run, picked: [1]).map(\.mark) == [.cleaning, .cleaning])
        #expect(VacuumLogic.status(run) == "Cleaning")
        run.currentAreaID = 3
        run.areaProgress = [2: .done, 3: .cleaning]
        #expect(VacuumLogic.rooms(run, picked: []).map(\.mark) == [.done, .cleaning])
        run.battery = 82
        #expect(VacuumLogic.status(run) == "Cleaning Hall · 82%")
        run.state = .paused
        #expect(VacuumLogic.rooms(run, picked: []).map(\.mark) == [.done, .cleaning])
        // Progress alone, or the current room alone.
        run.currentAreaID = nil
        #expect(VacuumLogic.rooms(run, picked: []).map(\.mark) == [.done, .cleaning])
        (run.currentAreaID, run.areaProgress) = (2, [:])
        #expect(VacuumLogic.rooms(run, picked: []).map(\.mark) == [.cleaning, .waiting])
        // On its way back it's the usual line, and only the battery.
        run.state = .seekingCharger
        #expect(VacuumLogic.rooms(run, picked: [1]).map(\.name).first == "Whole Home")
        #expect(VacuumLogic.status(run) == "82%")
        // Nothing selected is everywhere.
        #expect(VacuumLogic.rooms(vacuum(.running, selected: []), picked: []).count == 3)
    }

    @Test func eachProblemHasItsOwnWords() {
        #expect(VacuumLogic.warnings(nil, checked: false, failed: nil).isEmpty)
        #expect(VacuumLogic.warnings(nil, checked: true, failed: nil) == [.noResponse])
        var stuck = vacuum(.error)
        #expect(VacuumLogic.warnings(stuck, checked: true, failed: nil).map(\.title) == ["Needs Attention"])
        stuck.problem = .stuck
        #expect(VacuumLogic.warnings(stuck, checked: true, failed: nil).map(\.title) == ["Stuck"])
        #expect(VacuumLogic.status(stuck) == "Stuck")
        var low = vacuum(.running, [.pause])
        (low.battery, low.lowBattery) = (12, true)
        let warnings = VacuumLogic.warnings(low, checked: true, failed: VacuumLogic.failed(.pause))
        #expect(warnings.map(\.kind) == [.lowBattery, .failed])
        #expect(warnings.last?.title == "Couldn’t Pause")
    }
}

/// The popover's model: what it sends, and what a report changes.
@MainActor
struct VacuumControlsTests {
    private typealias Vacuum = RoomFixture.Vacuum

    private func office() async throws -> (VacuumControls, VacuumStore) {
        let store = VacuumStore()
        store.vacuum = Vacuum(state: .docked, commands: [.start],
                              areas: [.init(id: 1, name: "Kitchen"), .init(id: 2, name: "Office"), .init(id: 3, name: "Hall")],
                              selectedAreaIDs: [2], canSelectAreas: true, cleaningTypes: [.vacuum, .mop], cleaningType: .vacuum)
        let controls = VacuumControls(settle: .zero, poll: .milliseconds(1))
        controls.open()
        await controls.refresh("v", store: store)
        return (controls, store)
    }

    @Test func startNamesTheRoomsPicked() async throws {
        let (controls, store) = try await office()
        #expect(controls.picked == [2])
        controls.toggle(.area(3))
        // A report with another selection leaves the picks alone.
        store.vacuum?.selectedAreaIDs = [1]
        await controls.refresh("v", store: store)
        #expect(controls.picked == [2, 3])
        await controls.send(.start, to: "v", store: store)?.value
        controls.toggle(.wholeHome)
        await controls.send(.start, to: "v", store: store)?.value
        #expect(store.asked == ["clean [2, 3]", "clean [1, 2, 3]"])
        // Tapping it again leaves it on.
        controls.toggle(.wholeHome)
        #expect(controls.picked == [1, 2, 3] && controls.button == .start(enabled: true))
    }

    @Test func unpickingTheLastRoomPicksTheWholeHome() async throws {
        let (controls, store) = try await office()
        controls.toggle(.area(2))
        #expect(controls.picked == [1, 2, 3] && controls.button == .start(enabled: true))
        await controls.send(.start, to: "v", store: store)?.value
        #expect(store.asked == ["clean [1, 2, 3]"])
    }

    @Test func picksTheVacuumStopsReportingAreDropped() async throws {
        let (controls, store) = try await office()
        controls.toggle(.area(3))
        store.vacuum?.areas.removeAll { $0.id == 2 }
        await controls.refresh("v", store: store)
        #expect(controls.picked == [3])
        // A report without its rooms doesn't touch them, and Start waits.
        let listed = store.vacuum
        store.vacuum?.areas = []
        store.vacuum?.canSelectAreas = false
        store.vacuum?.awaitingAreas = true
        await controls.refresh("v", store: store)
        #expect(controls.picked == [3] && controls.button == .start(enabled: false))
        #expect(controls.send(.start, to: "v", store: store) == nil)
        // None left is the whole home, shown as picked and named by Start.
        store.vacuum = listed
        store.vacuum?.areas = [.init(id: 1, name: "Kitchen"), .init(id: 4, name: "Den")]
        await controls.refresh("v", store: store)
        let status = try #require(controls.status)
        #expect(VacuumLogic.rooms(status, picked: controls.picked).map(\.mark) == [.picked, .unpicked, .unpicked])
        await controls.send(.start, to: "v", store: store)?.value
        #expect(store.asked == ["clean [1, 4]"])
    }

    @Test func aLinkThatIsntSavedSaysSoUntilOneIs() async throws {
        let (controls, _) = try await office()
        controls.linked(false)
        #expect(controls.warnings.map(\.title) == ["Couldn’t Link the Room"])
        controls.linked(true)
        #expect(controls.warnings.isEmpty)
    }

    @Test func aVacuumWithoutRoomsStartsPlainly() async {
        let store = VacuumStore()
        store.vacuum = Vacuum(state: .docked, commands: [.start])
        let controls = VacuumControls(settle: .zero)
        controls.open()
        await controls.refresh("v", store: store)
        await controls.send(.start, to: "v", store: store)?.value
        #expect(store.asked == ["start"])
    }

    @Test func aFailureGoesAtTheNextSuccessOrStateChange() async throws {
        let (controls, store) = try await office()
        store.works = false
        await controls.send(.start, to: "v", store: store)?.value
        #expect(controls.warnings.map(\.title) == ["Couldn’t Start"])
        await controls.refresh("v", store: store)
        #expect(controls.failed != nil)
        store.vacuum?.state = .charging
        await controls.refresh("v", store: store)
        #expect(controls.warnings.isEmpty)

        await controls.send(.start, to: "v", store: store)?.value
        #expect(controls.failed != nil)
        store.works = true
        await controls.send(.start, to: "v", store: store)?.value
        #expect(controls.failed == nil)
    }

    @Test func aFailureFromBeforeReopeningGoesIfTheStateChanged() async throws {
        let (controls, store) = try await office()
        store.works = false
        await controls.send(.start, to: "v", store: store)?.value
        controls.open()
        await controls.refresh("v", store: store)
        #expect(controls.failed != nil)
        controls.open()
        store.vacuum?.state = .running
        await controls.refresh("v", store: store)
        #expect(controls.failed == nil)
    }

    @Test func theNewTypeKeepsShowingWhileAStartIsOut() async throws {
        let (controls, store) = try await office()
        store.reportsType = false
        let change = controls.nextType("v", store: store)
        var shown: [RoomFixture.Vacuum.CleaningType?] = []
        store.whileCleaning = {
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(5))
                shown.append(controls.type)
            }
        }
        await controls.send(.start, to: "v", store: store)?.value
        #expect(shown == Array(repeating: .mop, count: 5))
        await change?.value
    }

    @Test func aRefusedTypeGoesBack() async throws {
        let (controls, store) = try await office()
        store.works = false
        let change = controls.nextType("v", store: store)
        #expect(controls.type == .mop)
        await change?.value
        #expect(controls.type == .vacuum)
        #expect(controls.warnings.map(\.title) == ["Couldn’t Change Cleaning Type"])

        store.works = true
        await controls.nextType("v", store: store)?.value
        #expect(controls.type == .mop && controls.failed == nil)
    }

    @Test func startWaitsForTheTypeAndNeverRunsTheWrongOne() async throws {
        let (controls, store) = try await office()
        controls.nextType("v", store: store)
        await controls.send(.start, to: "v", store: store)?.value
        #expect(store.asked == ["mop", "clean [2]"])

        let (refused, other) = try await office()
        other.works = false
        refused.nextType("v", store: other)
        await refused.send(.start, to: "v", store: other)?.value
        #expect(other.asked == ["mop"])
    }

    @Test func theTypeAndRoomsHoldStillDuringARun() async throws {
        let (controls, store) = try await office()
        store.vacuum?.state = .running
        store.vacuum?.commands = [.pause, .dock]
        await controls.refresh("v", store: store)
        #expect(!controls.changesType && !controls.picksRooms)
        #expect(controls.nextType("v", store: store) == nil)
        controls.toggle(.area(1))
        #expect(controls.picked == [2])
        // Only what it accepts goes out.
        #expect(controls.send(.resume, to: "v", store: store) == nil)
        #expect(store.asked.isEmpty)
    }

    @Test func noAnswerIsNoResponse() async throws {
        let (controls, store) = try await office()
        store.vacuum = nil
        await controls.refresh("v", store: store)
        #expect(controls.button == nil)
        #expect(controls.warnings == [.noResponse])
    }
}

/// The right button's tap and hold (V2), with the waits in the test's hands.
@MainActor
struct VacuumHoldTests {
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test func aQuickTapIsATapAndNeverDocks() async {
        let clock = HandClock()
        let hold = VacuumHold(sleep: clock.sleep)
        var docks = 0
        hold.press(.pause, holds: true) { docks += 1 }
        await settle()
        hold.release()
        #expect(hold.taps(.pause))
        await clock.advance()
        #expect(docks == 0 && !hold.showing)
    }

    @Test func lettingGoEarlyDoesNothing() async {
        let clock = HandClock()
        let hold = VacuumHold(sleep: clock.sleep)
        var docks = 0
        hold.press(.pause, holds: true) { docks += 1 }
        await settle()
        await clock.advance()
        #expect(hold.showing)
        hold.release()
        #expect(!hold.showing)
        #expect(!hold.taps(.pause))
        await clock.advance()
        #expect(docks == 0)
        // Forgotten a moment later, so the next tap is one, also when its press isn't seen.
        #expect(hold.taps(.pause))
    }

    @Test func slidingBackOntoTheButtonIsStillThatHold() async {
        let clock = HandClock()
        let hold = VacuumHold(sleep: clock.sleep)
        var docks = 0
        hold.press(.pause, holds: true) { docks += 1 }
        await settle()
        await clock.advance()
        hold.release()
        hold.press(.pause, holds: true) { docks += 1 }
        #expect(!hold.taps(.pause))
        hold.release()
        await clock.advance()
        await clock.advance()
        #expect(docks == 0 && !hold.showing)
        #expect(hold.taps(.pause))
    }

    @Test func aFullHoldDocksOnceAndItsEndIsNoTap() async {
        let clock = HandClock()
        let hold = VacuumHold(sleep: clock.sleep)
        var docks = 0
        hold.press(.resume, holds: true) { docks += 1 }
        await settle()
        await clock.advance()
        await clock.advance()
        #expect(docks == 1 && hold.docks == 1 && !hold.showing)
        #expect(!hold.taps(.returning(pauses: true)))
        #expect(!hold.taps(.resume))
        hold.release()
        await clock.advance()
        #expect(docks == 1)
    }

    @Test func aButtonThatChangedUnderTheFingerDoesNothing() async {
        let clock = HandClock()
        let hold = VacuumHold(sleep: clock.sleep)
        hold.press(.returning(pauses: true), holds: false) {}
        await settle()
        #expect(!hold.taps(.start(enabled: true)))
        #expect(hold.taps(.returning(pauses: true)))
        // It stopped accepting docking partway through the hold.
        var docks = 0
        hold.press(.pause, holds: true) { docks += 1 }
        await settle()
        await clock.advance()
        hold.cancel()
        await clock.advance()
        #expect(docks == 0 && !hold.showing)
    }
}

/// The Matter report's optional parts, from made-up attributes.
struct VacuumReportTests {
    private let operational = MTRClusterIDType.rvcOperationalStateID.rawValue
    private let run = MTRClusterIDType.rvcRunModeID.rawValue
    private let clean = MTRClusterIDType.rvcCleanModeID.rawValue
    private let area = MTRClusterIDType.serviceAreaID.rawValue
    private let power = MTRClusterIDType.powerSourceID.rawValue
    private let commands = MTRAttributeIDType.globalAttributeAcceptedCommandListID.rawValue

    /// Docked and ready, with nothing optional.
    private var basics: [[String: Any]] {
        [value(operational, 4, 0x42), value(operational, commands, list([0, 3, 0x80])),
         value(run, 0, [mode(1, [0x4000]), mode(2, [0x4001])]), value(run, 1, 1), value(run, commands, list([0])),
         value(MTRClusterIDType.descriptorID.rawValue, 1, list([Int(operational), Int(run)]))]
    }

    @Test func theBasicsAloneRead() throws {
        let reading = try #require(MatterVacuums.reading(from: basics))
        #expect(reading.vacuum == RoomFixture.Vacuum(state: .docked, commands: [.start]))
        #expect(reading.cleanModes.isEmpty && !reading.awaitingAreaReport)
    }

    @Test func malformedExtrasLeaveTheRestAlone() throws {
        let junk = [value(clean, 0, "junk"), value(clean, 1, NSNull()), value(area, 3, NSNull()), value(area, 5, 7),
                    value(operational, 5, "junk"), value(power, 0x0C, NSNull()), value(power, 0x0E, "junk")]
        let reading = try #require(MatterVacuums.reading(from: basics + junk))
        #expect(reading.vacuum == RoomFixture.Vacuum(state: .docked, commands: [.start]))
    }

    @Test func cleanModesAreChosenByTagsAndPreferAuto() throws {
        let modes = [mode(1, [0x4001, 0x07]), mode(2, [0x4001, 0x00]), mode(3, [0x4002]), mode(4, [0x4002, 0x4001]),
                     mode(5, [0x4000]), mode(6, [0x4001, 0x00])]
        let extras = [value(clean, 0, modes), value(clean, 1, 1), value(clean, commands, list([0]))]
        let reading = try #require(MatterVacuums.reading(from: basics + extras))
        #expect(reading.vacuum.cleaningTypes == [.vacuum, .mop, .vacuumAndMop])
        #expect(reading.vacuum.cleaningType == .vacuum)
        #expect(reading.cleanModes == [.vacuum: 2, .mop: 3, .vacuumAndMop: 4])
        // It can't be set.
        let fixed = try #require(MatterVacuums.reading(from: basics + extras.dropLast()))
        #expect(fixed.vacuum.cleaningTypes.isEmpty && fixed.cleanModes.isEmpty)
    }

    @Test func areasSayHowFarTheRunIs() throws {
        let areas = [supportedArea(1, "Kitchen"), supportedArea(2, "Office"), supportedArea(3, "Hall")]
        let progress = [progress(1, 3), progress(2, 1), progress(3, 0)]
        let extras = [value(area, 0, areas), value(area, 1, [Any]()), value(area, 2, list([1, 2, 3])), value(area, commands, list([0])),
                      value(area, 3, 2), value(area, 5, progress)]
        let vacuum = try #require(MatterVacuums.reading(from: basics + extras)).vacuum
        #expect(vacuum.canSelectAreas && !vacuum.awaitingAreas)
        #expect(vacuum.currentAreaID == 2)
        #expect(vacuum.areaProgress == [1: .done, 2: .cleaning, 3: .waiting])
        // The areas without the selection yet.
        let partial = try #require(MatterVacuums.reading(from: basics + [extras[0]])).vacuum
        #expect(partial.awaitingAreas && !partial.canSelectAreas)
    }

    @Test(arguments: [(0x41, RoomFixture.Vacuum.Problem.stuck), (0x43, .dustBinFull), (0x42, .dustBinMissing), (0x44, .waterTankEmpty),
                      (0x45, .waterTankMissing), (0x40, .dockNotFound), (0x47, .other), (0x90, .other)])
    func anErrorSaysWhy(_ code: Int, _ problem: RoomFixture.Vacuum.Problem) throws {
        let vacuum = try #require(MatterVacuums.reading(from: basics + [value(operational, 5, [field(0, code)])])).vacuum
        #expect(vacuum.problem == problem)
        #expect(vacuum.commands == [.start])
    }

    @Test func aRefusedCommandsErrorIsNotAProblem() throws {
        let vacuum = try #require(MatterVacuums.reading(from: basics + [value(operational, 5, [field(0, 3)])])).vacuum
        #expect(vacuum.problem == nil)
    }

    @Test func theBatteryIsOnlyTheVacuumsOwn() throws {
        func battery(_ extras: [[String: Any]]) throws -> (Int?, Bool) {
            let vacuum = try #require(MatterVacuums.reading(from: basics + extras)).vacuum
            return (vacuum.battery, vacuum.lowBattery)
        }
        // The only one, on the root.
        #expect(try battery([value(power, 0x0C, 165, on: 0), value(power, 0x0E, 0, on: 0)]) == (82, false))
        #expect(try battery([value(power, 0x0C, 24, on: 0), value(power, 0x0E, 1, on: 0)]) == (12, true))
        // Its own endpoint wins.
        #expect(try battery([value(power, 0x0C, 20, on: 0), value(power, 0x0C, 100)]) == (50, false))
        // The one that says it powers the vacuum.
        #expect(try battery([value(power, 0x0C, 20, on: 0), value(power, 0x0C, 100, on: 2), value(power, 0x1F, list([1]), on: 2)]) == (50, false))
        // Two that don't say, or one that powers something else.
        #expect(try battery([value(power, 0x0C, 20, on: 0), value(power, 0x0C, 100, on: 2)]) == (nil, false))
        #expect(try battery([value(power, 0x0C, 20, on: 2), value(power, 0x0E, 2, on: 2), value(power, 0x1F, list([2]), on: 2)]) == (nil, false))
    }

    // MARK: Made-up attributes

    private func value(_ cluster: UInt32, _ attribute: UInt32, _ value: Any, on endpoint: Int = 1) -> [String: Any] {
        [MTRAttributePathKey: MTRAttributePath(endpointID: NSNumber(value: endpoint), clusterID: NSNumber(value: cluster),
                                               attributeID: NSNumber(value: attribute)),
         MTRDataKey: [MTRValueKey: value]]
    }

    private func entry(_ value: Any) -> [String: Any] { [MTRDataKey: [MTRValueKey: value]] }
    private func field(_ tag: Int, _ value: Any) -> [String: Any] {
        [MTRContextTagKey: NSNumber(value: tag), MTRDataKey: [MTRValueKey: value]]
    }
    private func list(_ values: [Int]) -> [[String: Any]] { values.map { entry($0) } }
    private func mode(_ id: Int, _ tags: [Int]) -> [String: Any] {
        entry([field(0, "Mode \(id)"), field(1, id), field(2, tags.map { entry([field(1, $0)]) })])
    }
    private func supportedArea(_ id: Int, _ name: String) -> [String: Any] {
        entry([field(0, id), field(1, NSNull()), field(2, [field(0, [field(0, name)])])])
    }
    private func progress(_ id: Int, _ status: Int) -> [String: Any] { entry([field(0, id), field(1, status)]) }
}

/// Lets a test end each wait itself.
@MainActor
private final class HandClock {
    private var waits: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { waits.append($0) }
        try Task.checkCancellation()
    }

    /// Ends the waits under way, and lets what follows them run.
    func advance() async {
        for _ in 0..<20 { await Task.yield() }
        let ended = waits
        waits = []
        for wait in ended { wait.resume() }
        for _ in 0..<20 { await Task.yield() }
    }
}

/// A vacuum that answers as a test says, and lists what it was asked.
@MainActor @Observable
private final class VacuumStore: HomeStore {
    var access: HomeAccess = .ready
    var room: RoomSnapshot?
    var triggerIDs: Set<String>?
    var vacuum: RoomFixture.Vacuum?
    @ObservationIgnored var works = true
    @ObservationIgnored var asked: [String] = []
    /// Whether a type it accepts shows in its next report.
    @ObservationIgnored var reportsType = true
    @ObservationIgnored var whileCleaning: @MainActor () async -> Void = {}

    func vacuumStatus(_ id: String) async -> RoomFixture.Vacuum? { vacuum }

    func sendVacuumCommand(_ command: RoomFixture.Vacuum.Command, to id: String) async -> Bool {
        asked.append("\(command)")
        await Task.yield()
        return works
    }

    func cleanVacuumAreas(_ areaIDs: [UInt32], with id: String) async -> RoomFixture.Vacuum.AreaCleaningResult {
        asked.append("clean \(areaIDs)")
        await whileCleaning()
        await Task.yield()
        return works ? .started : .startFailed
    }

    func setVacuumCleaningType(_ type: RoomFixture.Vacuum.CleaningType, for id: String) async -> Bool {
        asked.append("\(type)")
        await Task.yield()
        if works, reportsType { vacuum?.cleaningType = type }
        return works
    }

    func write(_ writes: [ChannelWrite]) async -> [String] { [] }
    func run(_ scene: RoomScene) async -> Bool { true }
    func exportAccessoryList() throws -> URL { throw CocoaError(.featureUnsupported) }
    func refresh() {}
    func setEnabled(_ on: Bool, triggerID: String) async -> TriggerUpdate { .done }
}
