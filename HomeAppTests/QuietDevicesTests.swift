import Foundation
import Testing
@testable import HomeApp

/// P3g - Not Responding on Rooms: the minute, the count, Dismissed Alerts and the recorder's row.
/// Made-up devices only.
@MainActor
struct QuietDevicesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func device(_ n: Int, room: String = "Den", since: Date? = nil) -> QuietDevice {
        QuietDevice(id: UUID(uuidString: "00000000-0000-4000-8000-" + String(format: "%012d", n))!, name: "Lamp \(n)", roomID: room, roomName: room,
                    symbol: "lightbulb.fill", since: since)
    }

    // MARK: The minute

    @Test func aDeviceCountsAfterAMinute() {
        var devices = QuietDevices()
        let lamp = device(1)
        devices.look([lamp], at: at(0))
        #expect(devices.listed.isEmpty && devices.nextChange(after: at(0)) == at(60))
        devices.look([lamp], at: at(59))
        #expect(devices.listed.isEmpty)
        devices.look([lamp], at: at(60))
        #expect(devices.listed == [lamp] && devices.nextChange(after: at(60)) == nil)
        devices.look([], at: at(61))
        #expect(devices.listed.isEmpty)
    }

    @Test func itsMinuteBeginsWhenItStoppedResponding() {
        var devices = QuietDevices()
        devices.look([], at: at(0))
        // Seen 40 seconds ago, while this was watching.
        devices.look([device(1, since: at(100))], at: at(140))
        #expect(devices.nextChange(after: at(140)) == at(160))
        // It responded and stopped again between looks.
        devices.look([device(1, since: at(150))], at: at(155))
        #expect(devices.nextChange(after: at(155)) == at(210))
    }

    @Test func nothingCountsFromBeforeTheAppWasWatching() {
        var devices = QuietDevices()
        devices.look([device(1, since: at(-3600))], at: at(0))
        #expect(devices.listed.isEmpty && devices.nextChange(after: at(0)) == at(60))
    }

    @Test func theBackgroundStartsTheMinutesAgainButKeepsWhatCounted() {
        var devices = QuietDevices()
        devices.look([device(1)], at: at(0))
        devices.look([device(1), device(2)], at: at(60))
        devices.pause()
        // Both look as if they had been quiet for an hour.
        devices.look([device(1), device(2, since: at(61))], at: at(3600))
        #expect(devices.listed.map(\.id) == [device(1).id])
        #expect(devices.nextChange(after: at(3600)) == at(3660))
    }

    // MARK: Dismissed Alerts

    @Test func dismissingMovesItOutOfTheCount() {
        var devices = QuietDevices()
        let both = [device(1), device(2)]
        devices.look(both, at: at(0))
        devices.look(both, at: at(60))
        devices.dismiss(both[0].id, among: both)
        #expect(devices.listed == [both[1]] && devices.dismissedNow == [both[0]])
        devices.putBack(both[0].id, among: both)
        #expect(devices.listed == both && devices.dismissedNow.isEmpty && devices.dismissed.isEmpty)
    }

    @Test func aDeviceThatRespondsAgainLeavesDismissedAlertsAndIsNewTheNextTime() {
        var devices = QuietDevices(dismissed: [device(1).id])
        devices.look([device(1)], at: at(0))
        #expect(devices.dismissedNow.count == 1)
        // Gone from the page at once, and forgotten after a minute.
        devices.look([], at: at(10))
        #expect(devices.dismissedNow.isEmpty && devices.dismissed.count == 1 && devices.nextChange(after: at(10)) == at(70))
        devices.look([], at: at(70))
        #expect(devices.dismissed.isEmpty)
        devices.look([device(1)], at: at(100))
        devices.look([device(1)], at: at(160))
        #expect(devices.listed == [device(1)])
    }

    @Test func respondingForAMomentKeepsItDismissed() {
        var devices = QuietDevices(dismissed: [device(1).id])
        devices.look([device(1)], at: at(0))
        devices.look([], at: at(10))
        devices.look([device(1)], at: at(40))
        devices.look([], at: at(50))
        devices.look([device(1)], at: at(75))
        devices.look([device(1)], at: at(200))
        #expect(devices.dismissedNow.count == 1 && devices.listed.isEmpty)
    }

    @Test func shortVisitsAddUpToTheMinute() throws {
        var devices = QuietDevices(dismissed: [device(1).id])
        // Fixed, and seen for 20 seconds. Then the app is away for an hour.
        devices.look([], at: at(0))
        devices.look([], at: at(20))
        devices.pause()
        // What HomeKit says just after coming back may be old.
        devices.look([], at: at(3600))
        #expect(devices.dismissed.count == 1 && devices.nextChange(after: at(3600)) == at(3610))
        devices.look([], at: at(3610))
        #expect(devices.dismissed.isEmpty)
        // It hadn't really come back: seen quiet, it starts over.
        var still = QuietDevices(dismissed: [device(1).id])
        still.look([], at: at(0))
        still.pause()
        still.look([], at: at(3600))
        still.look([device(1)], at: at(3603))
        #expect(still.dismissedNow.count == 1 && still.responding.isEmpty)
    }

    @Test func whenItAnsweredAgainIsKeptAcrossLaunches() throws {
        let name = "QuietDevicesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = NotRespondingModel(defaults: defaults)
        first.look([device(1)], at: at(0))
        first.dismiss(device(1).id)
        first.look([], at: at(5))
        let second = NotRespondingModel(defaults: defaults)
        second.look([], at: at(3600))
        second.look([], at: at(3610))
        #expect(defaults.dictionary(forKey: NotRespondingModel.key)?.isEmpty == true)
    }

    @Test func dismissedAlertsAreKeptOnThisDevice() throws {
        let name = "QuietDevicesTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = NotRespondingModel(wait: 0, defaults: defaults)
        model.look([device(1), device(2)], at: at(0))
        model.dismiss(device(1).id)
        let again = NotRespondingModel(wait: 0, defaults: defaults)
        again.look([device(1), device(2)], at: at(0))
        #expect(again.listed == [device(2)] && again.dismissed == [device(1)])
        again.putBack(device(1).id)
        #expect(defaults.dictionary(forKey: NotRespondingModel.key)?.isEmpty == true)
    }

    // MARK: Where it shows

    @Test func theIconAndTheMenuItemNeverShowTogether() {
        #expect(QuietEntry.make(listed: 0, dismissed: 0, recorder: nil) == .none)
        #expect(QuietEntry.make(listed: 0, dismissed: 0, recorder: .upToDate) == .none)
        #expect(QuietEntry.make(listed: 1, dismissed: 1, recorder: nil) == .icon)
        #expect(QuietEntry.make(listed: 0, dismissed: 2, recorder: .checking) == .menu)
        #expect(QuietEntry.make(listed: 0, dismissed: 2, recorder: .late(start)) == .icon)
        #expect(QuietEntry.make(listed: 0, dismissed: 0, recorder: .quiet(24, since: start)) == .icon)
    }

    @Test func theEntryFollowsTheListAndTheRecorder() {
        let model = NotRespondingModel(wait: 0, defaults: nil)
        model.look([device(1)], at: at(0))
        #expect(model.entry == .icon)
        model.dismiss(device(1).id)
        #expect(model.entry == .menu)
        model.setRecorder(.late(start))
        #expect(model.entry == .icon && model.listed.isEmpty)
        model.setRecorder(.behind)
        #expect(model.entry == .menu)
        model.look([], at: at(1))
        #expect(model.entry == .none)
    }

    @Test func manyAreUnderTheirRoomsInPageOrder() {
        #expect(QuietDevices.groups([]).isEmpty)
        let few = [device(5, room: "Study"), device(2)]
        #expect(QuietDevices.groups(few) == [.init(room: nil, devices: [few[1], few[0]])])
        let many = [device(9, room: "Study"), device(1, room: "Study")] + (2...5).map { device($0) }
        let groups = QuietDevices.groups(many)
        #expect(groups.map(\.room) == ["Study", "Den"] && groups[0].devices == [many[1], many[0]])
    }

    // MARK: The recorder

    @Test func theRecorderIsOnlyInTroubleWhenThatsKnown() {
        let now = at(0), fresh = UsageFetch(lastSuccess: at(-60))
        func status(_ heartbeat: UsageHeartbeat, _ fetch: UsageFetch?) -> RecorderStatus? { .make(heartbeat, fetch: fetch, now: now) }
        #expect(status(UsageHeartbeat(), fresh) == nil)
        #expect(status(UsageHeartbeat(home: at(-120)), fresh) == .upToDate)
        let out = UsageHeartbeat(home: at(-120), asked: 50, quiet: 24, since: at(-7200), hub: .connected)
        #expect(status(out, fresh) == .quiet(24, since: at(-7200)))
        // iCloud answered, and the recorder hadn't been heard from: it's the recorder.
        var late = out
        late.home = at(-7200)
        #expect(status(late, fresh) == .late(at(-7200)))
        // This device hasn't heard from iCloud: nobody knows.
        #expect(status(late, UsageFetch()) == .behind)
        #expect(status(late, UsageFetch(started: at(-5))) == .checking)
        #expect(RecorderStatus.behind.isTrouble == false && RecorderStatus.checking.isTrouble == false && RecorderStatus.late(start).isTrouble)
        // On the Mac that records there's nothing to fetch.
        #expect(status(out, nil) == .quiet(24, since: at(-7200)))
    }

    @Test func theRecordersRowSaysSinceWhen() {
        let calendar = Calendar.current, morning = calendar.startOfDay(for: start).addingTimeInterval(8 * 3600)
        let since = morning.addingTimeInterval(-3600)
        #expect(RecorderStatus.quiet(24, since: since).text(now: morning) == "24 quiet since \(since.formatted(date: .omitted, time: .shortened))")
        #expect(RecorderStatus.quiet(24, since: since).text(now: morning.addingTimeInterval(86400)).contains(since.formatted(.dateTime.month(.abbreviated).day())))
        #expect(RecorderStatus.late(at(-3 * 3600)).text(now: at(0)) == "Last seen 3 h ago")
    }

    @Test func roomsAsksICloudAtMostEveryFiveMinutes() {
        let model = NotRespondingModel(defaults: nil)
        #expect(!model.isDue(nil, now: at(0)))
        #expect(!model.isDue(UsageFetch(lastSuccess: at(-60)), now: at(0)))
        #expect(model.isDue(UsageFetch(), now: at(0)))
        // It failed: not again until 5 minutes later.
        #expect(!model.isDue(UsageFetch(failed: true), now: at(60)))
        #expect(model.isDue(UsageFetch(failed: true), now: at(300)))
    }
}
