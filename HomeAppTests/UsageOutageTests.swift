import Foundation
import Testing
@testable import HomeApp

/// P3g - Quiet Devices: when the Mac says many devices are quiet, and how that reaches the other
/// devices. Made-up homes only.
struct UsageOutageTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// The time of a re-read, one every 5 minutes.
    private func at(_ round: Int) -> Date { start.addingTimeInterval(Double(round) * 300) }
    private func ids(_ range: Range<Int>) -> Set<String> { Set(range.map { "D\($0)" }) }

    /// One re-read of a home with `count` devices.
    private func answers(_ count: Int, failed: Range<Int> = 0..<0, skipped: Range<Int> = 0..<0) -> [String: UsageOutage.Answer] {
        Dictionary(uniqueKeysWithValues: (0..<count).map { ("D\($0)", skipped.contains($0) ? .skipped : failed.contains($0) ? .failed : .answered) })
    }

    private func add(_ outage: inout UsageOutage, _ round: Int, of count: Int = 50, failed: Range<Int> = 0..<0, skipped: Range<Int> = 0..<0, at date: Date? = nil) {
        outage.add(answers(count, failed: failed, skipped: skipped), home: ids(0..<count), hub: .connected, at: date ?? at(round))
    }

    /// Everything answered once, and then 12 of 50 failed three times.
    private func out() -> UsageOutage {
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...3 { add(&outage, round, failed: 0..<12) }
        return outage
    }

    // MARK: Starting

    @Test func itStartsAtTheThirdRereadInARow() {
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...2 { add(&outage, round, failed: 0..<12) }
        #expect(!outage.isOut && outage.report == .init(asked: 50, hub: .connected))
        add(&outage, 3, failed: 0..<12)
        #expect(outage.report == .init(asked: 50, quiet: 12, since: at(1), hub: .connected))
    }

    @Test(arguments: [(50, 10, true), (50, 9, false), (51, 10, false), (55, 11, true), (20, 9, false), (20, 10, true)])
    func itTakesAFifthAndAtLeastTen(devices: Int, failed: Int, starts: Bool) {
        var outage = UsageOutage()
        add(&outage, 0, of: devices)
        for round in 1...3 { add(&outage, round, of: devices, failed: 0..<failed) }
        #expect(outage.isOut == starts)
    }

    @Test func aGoodRereadInBetweenStartsTheCountAgain() {
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...2 { add(&outage, round, failed: 0..<12) }
        add(&outage, 3)
        for round in 4...5 { add(&outage, round, failed: 0..<12) }
        #expect(!outage.isOut)
        add(&outage, 6, failed: 0..<12)
        #expect(outage.report.since == at(4))
    }

    @Test func devicesThatNeverAnsweredOrNotForADayDontCount() {
        var never = UsageOutage()
        for round in 0..<5 { add(&never, round, failed: 0..<12) }
        #expect(!never.isOut)
        // Nine keep failing for a day; three more later aren't many.
        var old = UsageOutage()
        add(&old, 0)
        for round in 1...290 { add(&old, round, failed: 0..<9) }
        for round in 291...295 { add(&old, round, failed: 0..<12) }
        #expect(!old.isOut)
    }

    @Test func aSkippedDeviceNeitherAddsNorResets() {
        // Skipped ones alone never start one.
        var none = UsageOutage()
        add(&none, 0)
        for round in 1...4 { add(&none, round, skipped: 0..<12) }
        #expect(!none.isOut)
        // All of the quiet ones are still being read: the count waits.
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...2 { add(&outage, round, failed: 0..<12) }
        add(&outage, 3, skipped: 0..<12)
        #expect(!outage.isOut)
        add(&outage, 4, failed: 0..<12)
        #expect(outage.report.since == at(1) && outage.report.quiet == 12)
        #expect(outage.report.asked == 50)
    }

    @Test func rereadsFarApartArentInARow() {
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...2 { add(&outage, round, failed: 0..<12) }
        add(&outage, 20, failed: 0..<12)
        #expect(!outage.isOut)
        for round in 21...22 { add(&outage, round, failed: 0..<12) }
        #expect(outage.report.since == at(20))
    }

    // MARK: Ending

    @Test func itEndsAfterThreeRereadsWithFewerThanHalf() {
        var outage = out()
        // Half of the 12 still count as out.
        for round in 4...8 { add(&outage, round, failed: 0..<6) }
        #expect(outage.report.quiet == 6)
        for round in 9...10 { add(&outage, round, failed: 0..<5) }
        #expect(outage.isOut)
        // Back up to half: the count starts again.
        add(&outage, 11, failed: 0..<6)
        for round in 12...13 { add(&outage, round, failed: 0..<5) }
        #expect(outage.isOut)
        add(&outage, 14, failed: 0..<5)
        #expect(outage.report == .init(asked: 50, hub: .connected))
    }

    @Test func itLastsLongerThanADay() {
        var outage = out()
        for round in 4...700 { add(&outage, round, failed: 0..<12) }
        #expect(outage.report.quiet == 12 && outage.report.since == at(1))
    }

    @Test func otherDevicesDontKeepItGoing() {
        var outage = out()
        // The 12 answer again, and others that weren't in it fail.
        for round in 4...6 { add(&outage, round, failed: 20..<26) }
        #expect(!outage.isOut)
    }

    @Test func skippedDevicesDontEndIt() {
        var outage = out()
        for round in 4...9 { add(&outage, round, skipped: 0..<12) }
        #expect(outage.report.quiet == 12)
    }

    @Test func answeringOnceAndThenBeingSkippedDoesntEndIt() {
        var outage = out()
        add(&outage, 4)
        for round in 5...9 { add(&outage, round, skipped: 0..<12) }
        #expect(outage.isOut)
        add(&outage, 10, failed: 0..<12)
        #expect(outage.report.since == at(1) && outage.report.quiet == 12)
    }

    @Test func aRereadWithEverythingSkippedKeepsTheCount() {
        var outage = UsageOutage()
        add(&outage, 0)
        for round in 1...2 { add(&outage, round, failed: 0..<12) }
        add(&outage, 3, skipped: 0..<50)
        add(&outage, 4, failed: 0..<12, at: at(4).addingTimeInterval(20))
        #expect(outage.report.since == at(1))
    }

    @Test func aRemovedDeviceStopsCounting() {
        var outage = out()
        outage.add(answers(50, failed: 0..<12).filter { $0.key != "D0" }, home: ids(1..<50), at: at(4))
        #expect(outage.report.quiet == 11)
        // All of them gone: it's over.
        outage.add(answers(50).filter { ids(12..<50).contains($0.key) }, home: ids(12..<50), at: at(5))
        #expect(!outage.isOut)
    }

    @Test func aHomeThatHasntLoadedChangesNothing() {
        var outage = out()
        let before = outage
        outage.add([:], home: [], at: at(4))
        #expect(outage == before)
    }

    // MARK: Saved on the Mac

    @Test func aRestartNeitherEndsNorStartsOne() throws {
        let outage = out()
        var again = UsageOutage.saved(try JSONEncoder().encode(outage))
        #expect(again == outage)
        // An hour later, still out: the same outage.
        add(&again, 15, failed: 0..<12)
        #expect(again.report.since == at(1) && again.report.quiet == 12)
        // Two re-reads before and one after a quick restart make three.
        var begun = UsageOutage()
        add(&begun, 0)
        for round in 1...2 { add(&begun, round, failed: 0..<12) }
        begun = .saved(try JSONEncoder().encode(begun))
        add(&begun, 3, failed: 0..<12)
        #expect(begun.isOut)
        #expect(UsageOutage.saved(nil) == UsageOutage() && UsageOutage.saved(Data("no".utf8)) == UsageOutage())
    }

    @Test func aRereadTellsTheRuleWhichDevicesAnsweredAndTheLogOnlyHowMany() throws {
        let round = UsageRound()
        for _ in 0..<2 { round.ask() }
        round.skip("C")
        round.finished("A", answered: true)
        round.finished("B", answered: false)
        #expect(round.answers == ["A": .answered, "B": .failed, "C": .skipped])
        let event = round.event(at: start, hub: .connected)
        #expect(event.asked == 2 && event.answered == 1 && event.failed == 1 && event.accessory == nil)
    }

    // MARK: On the way to the other devices

    /// The heartbeat as builds before P3g know it.
    private struct OldHeartbeat: Codable, Equatable {
        var version = 1
        var home: Date?
        var media: Date?
    }

    @Test func oldAndNewBuildsReadEachOthersHeartbeats() throws {
        let old = try UsagePayload.encode(OldHeartbeat(home: start, media: start))
        #expect(try UsagePayload.decode(UsageHeartbeat.self, from: old) == UsageHeartbeat(home: start, media: start))
        let new = UsageHeartbeat(home: start, media: start, asked: 50, quiet: 12, since: at(1), hub: .disconnected)
        let sent = try UsagePayload.encode(new)
        #expect(try UsagePayload.decode(UsageHeartbeat.self, from: sent) == new)
        #expect(try UsagePayload.decode(OldHeartbeat.self, from: sent) == OldHeartbeat(home: start, media: start))
        // With nothing to add, it's the same bytes as before, so nothing is sent again for it.
        #expect(try UsagePayload.encode(UsageHeartbeat(home: start, media: start)) == old)
    }

    @Test func importingPutsTheRereadInTheHeartbeat() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UsageOutageTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try UsageLogFile(directory: folder)
        try file.append([UsageEvent(kind: .heartbeat, at: start)])
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        #expect(await store.heartbeat() == nil)
        _ = try await store.importLogs(home: folder, media: folder, identities: [], outage: out().report, now: at(1))
        let heartbeat = await store.heartbeat()
        #expect(heartbeat?.asked == 50 && heartbeat?.quiet == 12 && heartbeat?.since == at(1) && heartbeat?.hub == .connected)
        #expect(heartbeat?.home != nil)
    }
}
