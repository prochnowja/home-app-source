import Foundation
import Testing
@testable import HomeApp

/// P3 - Usage Recording: how readings become events, gaps and averages, and the log file. Made-up
/// IDs only; no HomeKit.
@MainActor
struct UsageLogTests {
    /// The start of a 5-minute stretch.
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func source(_ what: String = "power", accessory: String = "lamp") -> UsageSource {
        UsageSource(accessory: accessory, service: accessory + "-service", room: "room", device: "light", what: what)
    }

    private func reading(_ value: Double, _ seconds: TimeInterval, how: UsageEvent.How = .notification, what: String = "power",
                         accessory: String = "lamp", duringReread: Bool = false) -> UsageReading {
        UsageReading(source: source(what, accessory: accessory), value: value, at: at(seconds), how: how,
                     notifications: .on, homeApp: .closed, duringReread: duringReread)
    }

    private func recording() -> UsageLogic {
        var logic = UsageLogic(lastSeen: nil)
        _ = logic.start(at: start)
        return logic
    }

    // MARK: Events

    @Test func theFirstValueIsABaselineAndOnlyChangesFollow() {
        var logic = recording()
        let first = logic.reading(reading(0, 1, how: .reread))
        #expect(first.map(\.kind) == [.baseline])
        #expect(first[0].old == nil && first[0].new == 0)
        #expect(logic.reading(reading(0, 2)).isEmpty)
        let change = logic.reading(reading(1, 3))
        #expect(change.map(\.kind) == [.change])
        #expect(change[0].old == 0 && change[0].new == 1 && change[0].how == .notification)
        #expect(change[0].after == nil && change[0].duringReread == nil)
    }

    @Test func aChangeOnlyARereadFoundHappenedSinceTheLastRead() {
        var logic = recording()
        _ = logic.reading(reading(0, 0, how: .reread))
        // Read again, unchanged: the change can only have come after this.
        #expect(logic.reading(reading(0, 300, how: .reread)).isEmpty)
        _ = logic.tick(at: at(300))
        let found = logic.reading(reading(1, 600, how: .reread))
        #expect(found.map(\.how) == [.reread])
        #expect(found[0].after == at(300))
        // The notification that follows it isn't a second change.
        #expect(logic.reading(reading(1, 601)).map(\.kind) == [.confirmed])
    }

    @Test func aNotificationDuringARereadIsMarked() {
        var logic = recording()
        _ = logic.reading(reading(0, 0))
        #expect(logic.reading(reading(1, 5, duringReread: true)).first?.duringReread == true)
    }

    @Test func nothingIsRecordedBeforeTheStart() {
        var logic = UsageLogic(lastSeen: nil)
        #expect(logic.reading(reading(1, 0)).isEmpty)
        #expect(logic.tick(at: start).isEmpty)
        #expect(logic.notResponding("lamp", room: nil, at: start, sinceLastContact: true).isEmpty)
        // Never recorded before, so there's no gap to report.
        #expect(logic.start(at: start).map(\.kind) == [.heartbeat])
        #expect(logic.start(at: at(1)).isEmpty)
    }

    @Test func aNotificationJustAfterARereadConfirmsIt() {
        var logic = recording()
        _ = logic.reading(reading(0, 0, how: .reread))
        _ = logic.reading(reading(1, 300, how: .reread))
        let confirmed = logic.reading(reading(1, 302))
        #expect(confirmed.map(\.kind) == [.confirmed])
        #expect(confirmed[0].after == at(300) && confirmed[0].homeApp == .closed)
        _ = logic.tick(at: at(300))
        // Only once, and only right after.
        #expect(logic.reading(reading(1, 303)).isEmpty)
        _ = logic.reading(reading(0, 350, how: .reread))
        #expect(logic.reading(reading(0, 361)).isEmpty)
    }

    @Test func aChangeThisAppMadeIsMarked() {
        var logic = recording()
        _ = logic.reading(reading(0, 0))
        #expect(logic.reading(reading(1, 5, how: .app)).map(\.how) == [.app])
        #expect(logic.reading(reading(1, 300, how: .reread)).isEmpty)
    }

    // MARK: Gaps

    @Test func timeTheRecorderWasOffIsAGap() {
        var logic = UsageLogic(lastSeen: at(-3600))
        let events = logic.start(at: start)
        #expect(events.map(\.kind) == [.gap, .heartbeat])
        #expect(events[0].from == at(-3600) && events[0].to == start && events[0].accessory == nil)
    }

    @Test func stoppingAndStartingLeavesAGapAndANewBaseline() {
        var logic = recording()
        _ = logic.reading(reading(0, 1))
        #expect(logic.stop(at: at(10)).map(\.kind) == [.heartbeat])
        #expect(logic.reading(reading(1, 20)).isEmpty)
        let events = logic.start(at: at(100))
        #expect(events.first?.from == at(10) && events.first?.to == at(100))
        // It changed while nobody watched, so it isn't reported as a change.
        #expect(logic.reading(reading(1, 101)).map(\.kind) == [.baseline])
    }

    @Test func aLateTickMeansTheMacSlept() {
        var logic = recording()
        _ = logic.reading(reading(0, 1))
        #expect(logic.tick(at: at(300)).map(\.kind) == [.heartbeat])
        let events = logic.tick(at: at(4000))
        #expect(events.map(\.kind) == [.gap, .heartbeat])
        #expect(events[0].from == at(300) && events[0].to == at(4000))
        #expect(logic.reading(reading(1, 4001)).map(\.kind) == [.baseline])
    }

    @Test func aNotificationBeforeTheLateTickIsNotAnExactChange() {
        var logic = recording()
        _ = logic.reading(reading(0, 1))
        let events = logic.reading(reading(1, 500))
        #expect(events.map(\.kind) == [.gap, .baseline])
        #expect(events[0].from == start && events[0].to == at(500))
        #expect(logic.tick(at: at(501)).map(\.kind) == [.heartbeat])
    }

    @Test func aDeviceThatStopsAnsweringHasItsOwnGap() {
        var logic = recording()
        _ = logic.reading(reading(1, 1))
        _ = logic.reading(reading(1, 2, accessory: "fan"))
        // Its reads failed, so it's been away since its last answer.
        let opened = logic.notResponding("lamp", room: "room", at: at(300), sinceLastContact: true)
        #expect(opened.map(\.kind) == [.gap])
        #expect(opened[0].from == at(1) && opened[0].to == nil && opened[0].accessory == "lamp")
        #expect(logic.notResponding("lamp", room: "room", at: at(600), sinceLastContact: true).isEmpty)
        _ = logic.tick(at: at(300))
        _ = logic.tick(at: at(600))
        // The other device goes on as before.
        #expect(logic.reading(reading(0, 601, accessory: "fan")).map(\.kind) == [.change])
        let back = logic.reading(reading(0, 700))
        #expect(back.map(\.kind) == [.gap, .baseline])
        #expect(back[0].from == at(1) && back[0].to == at(700))
    }

    @Test func aPauseIsWrittenBeforeTheDeviceThatStoppedAnswering() {
        var logic = recording()
        _ = logic.reading(reading(1, 1))
        _ = logic.reading(reading(1, 1, accessory: "other"))
        _ = logic.tick(at: at(300))
        // 9 minutes without a mark: the home's gap comes first, then the device's from now.
        let events = logic.notResponding("other", room: "room", at: at(840), sinceLastContact: false)
        #expect(events.map(\.kind) == [.gap, .gap] && events.map(\.accessory) == [nil, "other"])
        #expect(events[0].from == at(300) && events[0].to == at(840))
        #expect(events[1].from == at(840) && events[1].to == nil)
        // The other device's value is asked for again, and the pause isn't written twice.
        #expect(logic.reading(reading(1, 841)).map(\.kind) == [.baseline])
        #expect(logic.tick(at: at(900)).map(\.kind) == [.heartbeat])
    }

    @Test func aPauseKeepsWhenTheDeviceLastAnswered() {
        var logic = recording()
        _ = logic.reading(reading(1, 1))
        _ = logic.tick(at: at(300))
        let events = logic.notResponding("lamp", room: "room", at: at(840), sinceLastContact: true)
        // Not known since its last answer, which was before the last mark.
        #expect(events.first?.accessory == "lamp" && events.first?.from == at(1) && events.first?.to == nil)
        #expect(events.filter { $0.accessory == nil }.map(\.from) == [at(300)])
        #expect(events.last?.accessory == "lamp" && events.last?.from == at(840))
    }

    @Test func quittingAfterAPauseWritesTheGap() {
        var logic = recording()
        _ = logic.tick(at: at(300))
        #expect(logic.stop(at: at(840)).map(\.kind) == [.gap, .heartbeat])
    }

    @Test func aReportedLossStartsWhenItWasReported() {
        var logic = recording()
        _ = logic.reading(reading(1, 1))
        #expect(logic.notResponding("lamp", room: nil, at: at(50), sinceLastContact: false).first?.from == at(50))
    }

    @Test func stoppingClosesADevicesGap() {
        var logic = recording()
        _ = logic.notResponding("lamp", room: nil, at: at(50), sinceLastContact: false)
        let events = logic.stop(at: at(80))
        #expect(events.map(\.kind) == [.gap, .heartbeat])
        #expect(events[0].from == at(50) && events[0].to == at(80))
    }

    // MARK: Averages

    @Test func noisySensorsAreAveragedOverFiveMinutes() {
        var logic = recording()
        #expect(logic.reading(reading(20, 1, how: .reread, what: "temperature")).isEmpty)
        #expect(logic.reading(reading(21, 100, what: "temperature")).isEmpty)
        #expect(logic.reading(reading(22, 200, how: .reread, what: "temperature")).isEmpty)
        #expect(logic.tick(at: at(299)).map(\.kind) == [.heartbeat])
        let average = logic.reading(reading(30, 301, what: "temperature"))
        #expect(average.map(\.kind) == [.average])
        #expect(average[0].new == 21 && average[0].samples == 3)
        #expect(average[0].from == start && average[0].to == at(300))
        #expect(average[0].notified == 1 && average[0].found == 1)
        // The next stretch has only its own values.
        #expect(logic.tick(at: at(600)).first?.new == 30)
    }

    @Test func anAverageCountsHowItsChangesWereNoticed() {
        var logic = recording()
        func add(_ value: Double, _ seconds: TimeInterval, _ how: UsageEvent.How, _ on: UsageEvent.Notifications = .on, during: Bool = false) {
            _ = logic.reading(UsageReading(source: source("humidity"), value: value, at: at(seconds), how: how, notifications: on,
                                           homeApp: .closed, duringReread: during))
        }
        add(40, 0, .reread)
        add(41, 10, .notification)
        add(42, 20, .notification, during: true)
        add(43, 30, .reread)
        add(44, 50, .reread)
        add(44, 52, .notification)
        add(45, 80, .reread, .unsupported)
        let average = logic.tick(at: at(300))[0]
        #expect(average.notified == 1 && average.either == 2 && average.found == 1 && average.rereadOnly == 1)
    }

    @Test func aGapEndsADevicesAverageEarly() {
        var logic = recording()
        _ = logic.reading(reading(40, 1, what: "humidity"))
        let events = logic.notResponding("lamp", room: nil, at: at(60), sinceLastContact: false)
        #expect(events.map(\.kind) == [.average, .gap])
        #expect(events[0].to == at(60))
    }

    // MARK: How re-reads went (P3g)

    @Test func aRereadCountsDevicesAndFailedReads() {
        let round = UsageRound()
        for _ in 0..<3 { round.ask() }
        #expect(!round.isOver)
        let refusal = UsageRound.name(NSError(domain: "HMErrorDomain", code: 4, userInfo: [NSLocalizedDescriptionKey: "Lamp"]))
        // One of this device's values failed, but it answered.
        round.refused(refusal)
        round.finished(answered: true)
        round.refused(refusal)
        round.refused(UsageRound.name(NSError(domain: "HMErrorDomain", code: 8)))
        round.finished(answered: false)
        #expect(!round.isOver)
        round.timedOut(5)
        round.finished(answered: false)
        #expect(round.isOver)
        let event = round.event(at: start, hub: .connected)
        #expect(event.asked == 3 && event.answered == 1 && event.failed == 2)
        #expect(event.errors == ["HMErrorDomain 4": 2, "HMErrorDomain 8": 1] && event.timedOut == 5 && event.hub == .connected)
    }

    @Test func aRereadWithNothingToAskIsOver() {
        let round = UsageRound()
        #expect(round.isOver)
        #expect(round.event(at: start, hub: .notAvailable).asked == 0)
    }

    @Test func aDeviceBeingReadAlreadyIsSkippedAndHasntFailed() {
        let round = UsageRound()
        round.skip()
        round.ask()
        #expect(!round.isOver)
        round.finished(answered: true)
        #expect(round.isOver)
        let event = round.event(at: start, hub: .connected)
        #expect(event.asked == 1 && event.answered == 1 && event.failed == 0 && event.skipped == 1)
        // All of them: there's nothing to wait for.
        let busy = UsageRound()
        busy.skip()
        #expect(busy.isOver)
    }

    @Test func theHubIsLoggedAtTheStartAndThenOnlyWhenItChanges() {
        var hub = UsageHub()
        // Already out when recording starts.
        #expect(hub.look(.disconnected, at: start) == [UsageEvent(kind: .hub, at: start, hub: .disconnected)])
        #expect(hub.look(.disconnected, at: at(300)).isEmpty)
        #expect(hub.look(.connected, at: at(400)) == [UsageEvent(kind: .hub, at: at(400), hub: .connected)])
        // HomeKit said so, then a re-read finds the same.
        #expect(hub.look(.connected, at: at(600)).isEmpty)
        #expect(hub.look(.notAvailable, at: at(700)).count == 1)
        // The next time recording starts, it's logged whatever it was.
        hub = UsageHub()
        #expect(hub.look(.notAvailable, at: at(800)).count == 1)
    }

    @Test func aRereadsLineHasCountsOnly() throws {
        try withFolder { folder in
            let file = try UsageLogFile(directory: folder)
            let round = UsageRound()
            round.ask()
            round.refused("HMErrorDomain 4")
            round.finished(answered: false)
            let events = [round.event(at: start, hub: .disconnected), UsageEvent(kind: .hub, at: start, hub: .connected)]
            try file.append(events)
            #expect(file.events(on: start) == events)
            let lines = try String(contentsOf: file.url(for: start), encoding: .utf8).split(separator: "\n")
            let time = "\"at\":\"2027-01-15T08:00:00.000Z\""
            #expect(lines == ["{\"answered\":0,\"asked\":1,\(time),\"errors\":{\"HMErrorDomain 4\":1},\"failed\":1,\"hub\":\"disconnected\",\"kind\":\"reread\",\"skipped\":0,\"timedOut\":0}",
                              "{\(time),\"hub\":\"connected\",\"kind\":\"hub\"}"])
        }
    }

    @Test func rereadLinesDontMoveWhenTheLogWasLastSeen() throws {
        try withFolder { folder in
            let file = try UsageLogFile(directory: folder)
            try file.append([UsageEvent(kind: .heartbeat, at: start)])
            // In the same day's file, and alone in the next one's.
            try file.append([UsageRound().event(at: at(60), hub: .connected), UsageEvent(kind: .hub, at: at(24 * 3600), hub: .disconnected)])
            #expect(file.lastSeen() == start)
        }
    }

    @Test func rereadLinesArentCountedAsEvents() {
        #expect(!UsageEvent.Kind.reread.isCounted && !UsageEvent.Kind.hub.isCounted && !UsageEvent.Kind.heartbeat.isCounted)
        for kind in [UsageEvent.Kind.change, .baseline, .average, .gap, .confirmed, .scene] { #expect(kind.isCounted) }
    }

    // MARK: Names

    @Test func everyWatchedValueHasItsOwnName() {
        let names = HomeKitStore.shownTypes.map(UsageNames.value)
        #expect(!names.contains(nil))
        #expect(Set(names).count == HomeKitStore.shownTypes.count)
        #expect(UsageSource.noisy.isSubset(of: Set(names.compactMap(\.self))))
    }

    // MARK: The file

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func theLogIsPrivateAndReadsBack() throws {
        try withFolder { folder in
            var logic = recording()
            let events = logic.reading(reading(0, 0)) + logic.reading(reading(1, 2.5))
            let file = try UsageLogFile(directory: folder)
            #expect(file.lastSeen() == nil)
            try file.append(events)
            #expect(file.events(on: start) == events)
            #expect(file.lastSeen() == at(2.5))
            #expect(try permissions(folder) == 0o700)
            #expect(try permissions(file.url(for: start)) == 0o600)
        }
    }

    @Test func aLineCutShortByACrashDoesntSpoilTheNext() throws {
        try withFolder { folder in
            let file = try UsageLogFile(directory: folder)
            let beat = UsageEvent(kind: .heartbeat, at: start)
            try file.append([beat])
            let handle = try FileHandle(forWritingTo: file.url(for: start))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(#"{"at":"20"#.utf8))
            try handle.close()
            let next = UsageEvent(kind: .heartbeat, at: at(60))
            try file.append([next])
            #expect(file.events(on: start) == [beat, next])
        }
    }

    @Test func onlyOneCopyRecords() throws {
        try withFolder { folder in
            let file = try UsageLogFile(directory: folder)
            let first = file.lock()
            #expect(first != nil)
            #expect(file.lock() == nil)
            try first?.close()
            #expect(file.lock() != nil)
        }
    }
}
