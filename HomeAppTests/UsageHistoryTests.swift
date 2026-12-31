import Foundation
import Testing
@testable import HomeApp

/// P3 - Usage Recording, Round 2: log lines into spans, averages, totals and gaps (V1a, V3), with
/// made-up IDs and times.
struct UsageHistoryTests {
    private let calendar = made("America/New_York")
    private static func made(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }
    private func second(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }
    private func day(_ day: Int, month: Int = 1) -> UsageDate { UsageDate(containing: date(day, 12, month: month), calendar: calendar) }

    private func line(_ kind: UsageEvent.Kind, _ at: Date, _ new: Double? = nil, service: String = "lamp", accessory: String = "lamp",
                      what: String = "power", how: UsageEvent.How? = nil, after: Date? = nil, room: String = "room", device: String = "light") -> UsageEvent {
        UsageEvent(kind: kind, at: at, accessory: accessory, service: service, room: room, device: device, what: what, new: new, how: how, after: after)
    }
    private func gap(_ at: Date, from: Date, accessory: String? = nil, ended: Bool = true) -> UsageEvent {
        UsageEvent(kind: .gap, at: at, accessory: accessory, from: from, to: ended ? at : nil)
    }
    private func beat(_ at: Date) -> UsageEvent { UsageEvent(kind: .heartbeat, at: at) }
    /// The recorder's own, every 5 minutes.
    private func beats(_ from: Date, _ to: Date) -> [UsageEvent] {
        stride(from: from.timeIntervalSince1970, through: to.timeIntervalSince1970, by: 300).map { beat(Date(timeIntervalSince1970: $0)) }
    }

    private func history(_ events: [UsageEvent], media: [UsageMediaLine] = []) -> UsageHistory {
        var blocks = UsageBlocks(), compactor = UsageCompactor()
        for event in events.sorted(by: { $0.at < $1.at }) { compactor.add(event, to: &blocks) }
        for line in media { compactor.add(line, to: &blocks) }
        compactor.extend(in: &blocks)
        return UsageHistory(Array(blocks.loaded.values))
    }

    private let lamp = UsageID.home("lamp")
    private func on(_ history: UsageHistory) -> UsageActivity { history.activity(.on, of: [lamp]) }

    // MARK: V3

    @Test func onAcrossMidnightSplitsBetweenTheDays() {
        let history = history([line(.baseline, date(5, 20), 0), line(.change, date(5, 22), 1), line(.change, date(6, 1, 30), 0)]
            + beats(date(5, 20), date(6, 3)))
        #expect(on(history).seconds(in: day(5).range) == 2 * 3600)
        #expect(on(history).seconds(in: day(6).range) == 90 * 60)
        // It was turned on once, on the first day.
        #expect(on(history).count(in: day(5).range) == 1 && on(history).count(in: day(6).range) == 0)
        #expect(on(history).longest(in: day(6).range) == 90 * 60)
        #expect(UsageDay.make(day(6), from: history).totals[lamp]?["on"]?.seconds == 90 * 60)
    }

    @Test func aGapIsNeitherOnNorOff() {
        // Off the air from 10 to noon, on before and after.
        let history = history([line(.baseline, date(5, 8), 1)] + beats(date(5, 8), date(5, 10))
            + [gap(date(5, 12), from: date(5, 10)), line(.baseline, date(5, 12), 1)] + beats(date(5, 12), date(5, 13)))
        let range = second(date(5, 8))..<second(date(5, 13))
        #expect(on(history).seconds(in: range) == 3 * 3600)
        #expect(on(history).recordedSeconds(in: range) == 3 * 3600)
        #expect(on(history).gaps(in: range) == [second(date(5, 10))..<second(date(5, 12))])
        // Neither the start nor the gap's end was seen as turning on.
        #expect(on(history).count(in: range) == 0)
    }

    @Test func stillOnCountsToTheLastHeartbeatOnly() {
        let history = history([line(.baseline, date(5, 8), 0), line(.change, date(5, 9), 1)] + beats(date(5, 8), date(5, 10)))
        #expect(on(history).seconds(in: day(5).range) == 3600)
        #expect(on(history).isOn(at: second(date(5, 11))) == nil)
    }

    @Test func aHomeGapEndsADeviceGapThatACrashLeftOpen() {
        let history = history(beats(date(5, 8), date(5, 9)) + [line(.baseline, date(5, 8), 1), gap(date(5, 9), from: date(5, 8, 30), accessory: "lamp", ended: false),
            gap(date(5, 11), from: date(5, 9)), line(.baseline, date(5, 11, 1), 1)] + beats(date(5, 11), date(5, 12)))
        #expect(on(history).gaps(in: second(date(5, 8))..<second(date(5, 12))) == [second(date(5, 8, 30))..<second(date(5, 11, 1))])
    }

    @Test func aChangeSeenAfterTheLastHeartbeatIsntLostToTheGap() {
        // The gap line starts at the 9:00 mark, but a change came at 9:03, before the Mac slept.
        let history = history(beats(date(5, 8), date(5, 9)) + [line(.baseline, date(5, 8), 0), line(.change, date(5, 9, 3), 1),
            gap(date(5, 11), from: date(5, 9)), line(.baseline, date(5, 11), 0)] + beats(date(5, 11), date(5, 12)))
        #expect(on(history).count(in: day(5).range) == 1)
        #expect(on(history).gaps(in: second(date(5, 8))..<second(date(5, 12))) == [second(date(5, 9, 3))..<second(date(5, 11))])
    }

    /// Lines in the order they were written, which isn't always the order of their times.
    private func written(_ events: [UsageEvent]) -> UsageHistory {
        var blocks = UsageBlocks(), compactor = UsageCompactor()
        for event in events {
            compactor.add(event, to: &blocks)
            // As when each line is read as it's written.
            compactor.extend(in: &blocks)
        }
        return UsageHistory(Array(blocks.loaded.values))
    }

    @Test func aPauseCountsAsMissingEvenWhenADevicesGapWasWrittenFirst() {
        // Lamp on, last mark at :05, another accessory stops answering at :14, and only then the
        // line that says nothing was recorded from :05.
        let start = [line(.baseline, date(5, 8), 1)] + beats(date(5, 8), date(5, 8, 5))
        let average = UsageEvent(kind: .average, at: date(5, 8, 14), accessory: "other", service: "other", device: "temperatureSensor",
                                 what: "temperature", new: 20, from: date(5, 8, 5), to: date(5, 8, 10), samples: 1)
        let end = [average, gap(date(5, 8, 14), from: date(5, 8, 14), accessory: "other", ended: false), gap(date(5, 8, 14), from: date(5, 8, 5)),
                   line(.baseline, date(5, 8, 14), 1)] + beats(date(5, 8, 14), date(5, 8, 19))
        let range = second(date(5, 8))..<second(date(5, 8, 19))
        let paused = written(start + end)
        #expect(on(paused).seconds(in: range) == 10 * 60)
        #expect(on(paused).gaps(in: range) == [second(date(5, 8, 5))..<second(date(5, 8, 14))])
        // A change that was seen after the mark still counts, up to when it was seen.
        let seen = written(start + [line(.change, date(5, 8, 7), 0), line(.change, date(5, 8, 8), 1)] + end)
        #expect(on(seen).gaps(in: range) == [second(date(5, 8, 8))..<second(date(5, 8, 14))])
        #expect(on(seen).seconds(in: range) == 12 * 60)
    }

    @Test func aPauseWithNoGapLineOfItsOwnIsStillMissing() {
        // Quitting after a pause wrote only a late mark.
        let history = written([line(.baseline, date(5, 8), 1)] + beats(date(5, 8), date(5, 8, 5)) + [beat(date(5, 8, 14))])
        #expect(on(history).seconds(in: day(5).range) == 5 * 60)
    }

    @Test func aDeviceGapTakesBackTimeAlreadyCounted() {
        // Found not responding at 9, last heard from at 8:30: the lamp only, not the fan.
        let history = history(beats(date(5, 8), date(5, 10)) + [line(.baseline, date(5, 8), 1), line(.baseline, date(5, 8), 1, service: "fan", accessory: "fan"),
            gap(date(5, 9, 1), from: date(5, 8, 30), accessory: "lamp", ended: false)])
        #expect(on(history).seconds(in: day(5).range) == 30 * 60)
        #expect(history.activity(.on, of: [UsageID.home("fan")]).seconds(in: day(5).range) == 2 * 3600)
    }

    @Test func aMissingGapLineStillLeavesAGap() {
        let history = history([line(.baseline, date(5, 8), 1), beat(date(5, 8, 5)), beat(date(5, 11)), line(.baseline, date(5, 11), 1), beat(date(5, 11, 5))])
        #expect(on(history).seconds(in: day(5).range) == 600)
    }

    @Test func aChangeOnlyARereadFoundLeavesTheTimeBetweenOut() {
        let history = history(beats(date(5, 8), date(5, 9)) + [line(.baseline, date(5, 8), 1),
            line(.change, date(5, 8, 35), 0, how: .reread, after: date(5, 8, 30))])
        #expect(on(history).seconds(in: day(5).range) == 30 * 60)
        #expect(on(history).gaps(in: second(date(5, 8))..<second(date(5, 9))) == [second(date(5, 8, 30))..<second(date(5, 8, 35))])
    }

    @Test func daysOf23And25HoursKeepTheirLength() {
        // The clocks go forward on March 14 and back on November 7, 2027.
        for (month, number, hours) in [(3, 14, 23), (11, 7, 25)] {
            let whole = day(number, month: month)
            #expect(whole.range.count == hours * 3600)
            let start = whole.start.addingTimeInterval(-3600), end = whole.start.addingTimeInterval(26 * 3600)
            let history = history([line(.baseline, start, 1)] + beats(start, end))
            #expect(on(history).seconds(in: whole.range) == hours * 3600)
            #expect(on(history).gaps(in: whole.range).isEmpty)
        }
    }

    // MARK: Counting

    @Test func anOpeningShorterThanASecondCounts() {
        let open = date(5, 9).addingTimeInterval(0.2)
        let history = history(beats(date(5, 8), date(5, 10)) + [line(.baseline, date(5, 8), 0, what: "contact"),
            line(.change, open, 1, what: "contact"), line(.change, open.addingTimeInterval(0.3), 0, what: "contact")])
        #expect(history.activity(.open, of: [lamp]).count(in: day(5).range) == 1)
    }

    @Test func roomEmptyNeedsAnOccupancySensorAndAllOfThemClear() {
        let events = beats(date(5, 8), date(5, 12)) + [line(.baseline, date(5, 8), 1)]
        let motion = [line(.baseline, date(5, 8), 0, service: "motion", accessory: "sensor", what: "motion", device: "motionSensor")]
        let occupancy = [line(.baseline, date(5, 8), 1, service: "presence", accessory: "sensor", what: "occupancy", device: "occupancySensor"),
                         line(.change, date(5, 9), 0, service: "presence", accessory: "sensor", what: "occupancy", device: "occupancySensor"),
                         line(.change, date(5, 11), 1, service: "motion", accessory: "sensor", what: "motion", device: "motionSensor")]
        // Motion alone stops while someone sits still, so it says nothing.
        #expect(history(events + motion).occupancy(around: lamp) == nil)
        #expect(UsageDay.make(day(5), from: history(events + motion)).totals[lamp]?["on"]?.empty == nil)
        #expect(UsageDay.make(day(5), from: history(events + motion + occupancy)).totals[lamp]?["on"]?.empty == 2 * 3600)
    }

    @Test func aGroupIsOnWhileAnyIsAndKnownWhenItsOffOnlyWithAll() {
        let on = UsagePiece(start: 0, end: 100, value: 1, changed: true), off = UsagePiece(start: 100, end: 200, value: 0, changed: true)
        let late = UsagePiece(start: 50, end: 150, value: 1, changed: true)
        let activity = UsageActivity.make([[on, off], [late], []].map { .init(pieces: $0) { $0 != 0 } })
        #expect(activity.runs == [UsageRun(start: 0, end: 150, changed: true)])
        #expect(activity.recorded == [0..<150])
    }

    @Test func averagesAreKeyedByTheirOwnTimeAndMerged() {
        func average(_ at: Date, _ value: Double, _ samples: Int) -> UsageEvent {
            var event = line(.average, at, value, what: "humidity")
            event.from = date(5, 9)
            event.to = date(5, 9, 5)
            event.samples = samples
            return event
        }
        var blocks = UsageBlocks(), compactor = UsageCompactor()
        // Written after later lines, with a time before them.
        for event in [beat(date(5, 9, 6)), average(date(5, 9, 5), 40, 1), average(date(5, 9, 5), 50, 3)] { compactor.add(event, to: &blocks) }
        let values = UsageHistory(Array(blocks.loaded.values)).averages(lamp, "humidity", in: day(5).range)
        #expect(values.map(\.value) == [47.5] && values.map(\.second) == [second(date(5, 9))])
        #expect(compactor.homeThrough == date(5, 9, 6))
    }

    // MARK: Media

    @Test func timeTheBridgeWasntRunningIsntNotPlaying() {
        func media(_ kind: UsageMediaLine.Kind, _ at: Date, _ state: String? = nil, _ app: String? = nil) -> UsageMediaLine {
            UsageMediaLine(kind: kind, at: at, device: kind == .change ? "sample" : nil, state: state, app: app)
        }
        var lines = [media(.start, date(5, 8)), media(.change, date(5, 8), "playing", "Example TV")]
        lines += beats(date(5, 8, 5), date(5, 9)).map { media(.heartbeat, $0.at) }
        lines += [media(.start, date(5, 10)), media(.change, date(5, 10), "idle"), media(.change, date(5, 10, 5), "playing", "Example TV"),
                  media(.change, date(5, 10, 7), "unavailable"), media(.heartbeat, date(5, 10, 10))]
        let history = history([], media: lines), id = UsageID.media("sample")
        let playing = history.activity(.playing, of: [id])
        #expect(playing.seconds(in: day(5).range) == 62 * 60)
        #expect(playing.gaps(in: second(date(5, 8))..<second(date(5, 10, 10))) == [second(date(5, 9))..<second(date(5, 10)), second(date(5, 10, 7))..<second(date(5, 10, 10))])
        #expect(playing.count(in: day(5).range) == 1)
        #expect(history.apps(of: id, in: day(5).range).map(\.app) == ["Example TV"])
    }

    // MARK: Stored form

    @Test func aBlockReadsBackAsItWasWritten() throws {
        var block = UsageBlock(index: 81_000)
        block.rooms = ["a": "r"]
        block.pieces = ["a": ["power": [UsagePiece(start: block.start, end: block.start + 60, value: 1, changed: false),
                                        UsagePiece(start: block.start + 90, end: block.start + 90, value: 0, changed: true)],
                              "targetTemperature": [UsagePiece(start: block.start, end: block.end, value: 21.11, changed: true)]],
                        "tv": ["playing": [UsagePiece(start: block.start, end: block.start + 5, value: 2, changed: true, app: "Example TV"),
                                           UsagePiece(start: block.start + 5, end: block.end, value: 2, changed: true)]]]
        var slots = [Double?](repeating: nil, count: UsageBlock.slots)
        slots[3] = 41.5
        slots[70] = 40
        block.averages = ["a": ["humidity": slots]]
        let data = try UsagePayload.encode(block)
        #expect(try UsagePayload.decode(UsageBlock.self, from: data) == block)
        #expect(try UsagePayload.encode(block) == data)
    }

    @Test func colorsAndOtherServicesArentKept() {
        let history = history([line(.baseline, date(5, 8), 120, what: "hue"), line(.baseline, date(5, 8), 1, service: "b", device: "other")])
        #expect(history.blocks.isEmpty)
    }
}
