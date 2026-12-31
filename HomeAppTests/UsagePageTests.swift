import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// P3 - Usage Recording, Round 2: what a device's Usage page says (V2, V2b, V3, V4), and the
/// sample home's (V5). Made-up devices only.
@MainActor
struct UsagePageTests {
    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()
    /// A Tuesday, 9 PM.
    private var now: Date { calendar.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 21))! }
    private func at(_ hour: Double, _ day: Int = 5) -> Int {
        Int(calendar.date(from: DateComponents(year: 2027, month: 1, day: day))!.timeIntervalSince1970) + Int(hour * 3600)
    }

    /// Made-up services: ID, kind, and each kind of value from an hour of today on.
    private func maker(_ subject: UsageSubject, _ values: [String: (kind: String, pieces: [String: [(from: Double, to: Double, value: Double)]])],
                       seen: Double = 21, fetch: UsageFetch? = nil) throws -> UsagePageMaker {
        var blocks = UsageBlocks(), identities: [UsageServiceIdentity] = []
        for (service, content) in values {
            identities.append(UsageServiceIdentity(service: service, accessory: service + "-accessory", roomName: "Den", accessoryName: service,
                                                   serviceName: service, type: content.kind, kind: content.kind))
            for (what, pieces) in content.pieces {
                for (index, piece) in pieces.enumerated() {
                    blocks.append(UsageID.home(service), what, from: at(piece.from), to: at(piece.to), value: piece.value, changed: index > 0, app: nil)
                }
            }
        }
        var directory = UsageDirectory()
        directory.update(with: identities)
        let heartbeat = UsageHeartbeat(home: Date(timeIntervalSince1970: TimeInterval(at(seen))))
        return try UsagePageMaker(subject: subject, keys: UsageKeys(identities), directory: directory,
                                  history: UsageHistory(Array(blocks.loaded.values)), heartbeat: heartbeat, fetch: fetch, now: now, calendar: calendar)
    }

    private func value(_ title: String, _ page: UsagePage) -> String? { page.rows.first { $0.title == title }?.value }

    // MARK: V2b

    @Test func aRelayCountsAsPartOfItsSwitchOnce() throws {
        // The hub turns the relay on a second after the switch.
        let second = 1.0 / 3600
        let page = try maker(UsageSubject(kind: .light, services: ["switch", "relay"]), [
            "switch": ("switch", ["power": [(0, 9, 0), (9, 10, 1), (10, 21, 0)]]),
            "relay": ("switch", ["power": [(0, 9 + second, 0), (9 + second, 10 + second, 1), (10 + second, 21, 0)]]),
        ]).page(.today)
        #expect(page.total == "1 h")
        #expect(value("Turned on", page) == "1 time")
    }

    @Test func showAsAndTheRelayDecideWhatThePageIsAbout() {
        let wall = Channel(id: "switch", name: "Wall", isOn: true, level: nil, canBeFan: true)
        let relay = Channel(id: "relay", name: "Relay", isOn: true, level: nil, canBeFan: true)
        let room = RoomSnapshot(id: "room", name: "Den", sensors: [], scenes: [], lights: [
            Device(id: "a", name: "Wall", kind: .light, reachable: true, unreachableSince: nil, channels: [wall]),
            Device(id: "b", name: "Relay", kind: .light, reachable: true, unreachableSince: nil, channels: [relay]),
        ], air: [], media: [])
        for (setting, kind) in [(ShownAs.light, UsageSubject.Kind.light), (.fan, .fan), (.powerSwitch, .powerSwitch)] {
            var choices = RoomChoices()
            choices.relays = ["switch": "relay"]
            if setting == .fan { choices.fanChannelIDs = ["switch"] }
            if setting == .powerSwitch { choices.switchChannelIDs = ["switch"] }
            let arranged = RoomArrangement.arrange(room, choices)
            let rows = arranged.lights + arranged.air + arranged.switches
            #expect(rows.count == 1)
            let subject = UsageSubject.make(rows[0], in: room, choices: choices)
            #expect(subject?.kind == kind && subject?.services == ["switch", "relay"])
        }
    }

    // MARK: V2, V3

    @Test func aLightsTodayAndWeek() throws {
        let light = try maker(UsageSubject(kind: .light, services: ["lamp"]), [
            "lamp": ("light", ["power": [(0, 7, 0), (7, 8, 1), (8, 10, 0), (12, 20, 0), (20, 21, 1)], "brightness": [(0, 21, 60)]]),
            "presence": ("occupancySensor", ["occupancy": [(0, 7.5, 1), (7.5, 21, 0)]]),
        ])
        let today = light.page(.today)
        #expect(today.total == "2 h" && today.caption == "on today")
        #expect(value("Turned on", today) == "2 times")
        #expect(value("On since", today) != nil)
        guard case .strip(let strip) = today.charts.first else { Issue.record("No strip"); return }
        #expect(strip.gaps == [at(10)..<at(12)] && strip.levels.map(\.level) == [60, 60])
        #expect(strip.spoken.contains("2 hours") && strip.spoken.contains("Not recorded"))

        let week = light.page(.week)
        // Only today was recorded, so it's the whole average, and the days before aren't zeros.
        #expect(week.total == "2 h" && value("Usual brightness", week) == "60%")
        guard case .bars(let bars) = week.charts.first else { Issue.record("No bars"); return }
        #expect(bars.days.map(\.label) == [nil, nil, nil, nil, nil, nil, "2"])
        #expect(value("Usually on", week) == nil)
    }

    @Test func aDoorCountsOpeningsAndItsLock() throws {
        let door = try maker(UsageSubject(kind: .contact, services: ["door"], lock: "lock"), [
            "door": ("contactSensor", ["contact": [(0, 8, 0), (8, 8.1, 1), (8.1, 18, 0), (18, 18.2, 1), (18.2, 21, 0)]]),
            "lock": ("lock", ["lock": [(0, 2, 1), (2, 4, 0), (4, 21, 1)]]),
        ])
        let today = door.page(.today)
        #expect(today.total == "2 times" && today.caption == "opened today")
        #expect(value("Longest open", today) == "12 min" && value("Unlocked for", today) == "2 h")
        let week = door.page(.week)
        #expect(value("Left unlocked overnight", week) == "1 night")
        #expect(value("Longest open", week) == "12 min, Tuesday")
    }

    @Test func aFansSpeedsAreNamedByItsStep() throws {
        let fan = try maker(UsageSubject(kind: .fan, services: ["fan"], step: 100.0 / 3), [
            "fan": ("fan", ["active": [(0, 1, 0), (1, 4, 1), (4, 21, 0)], "speed": [(0, 2, 33), (2, 21, 100)]]),
        ]).page(.today)
        #expect(value("On high", fan) == "2 h" && value("On low", fan) == "1 h")
    }

    // MARK: V4

    @Test func theRecorderIsLateAfter15Minutes() throws {
        let lamp = ["lamp": (kind: "light", pieces: ["power": [(from: 0.0, to: 18.0, value: 0.0), (from: 18.0, to: 20.0, value: 1.0)]])]
        #expect(try maker(UsageSubject(kind: .light, services: ["lamp"]), lamp, seen: 20.75).freshness == .upToDate)
        let late = try maker(UsageSubject(kind: .light, services: ["lamp"]), lamp, seen: 20)
        #expect(late.freshness == .recorderLate(Date(timeIntervalSince1970: TimeInterval(at(20)))))
        let page = late.page(.today)
        // On when last seen: counted to then, and the time since is missing, not on or off.
        #expect(page.total == "2 h" && value("On since", page) == nil)
        guard case .strip(let strip) = page.charts.first else { Issue.record("No strip"); return }
        #expect(strip.gaps == [at(20)..<at(21)])
    }

    @Test func onlyAFetchThatWorkedCanBlameTheRecorder() {
        let seen = now.addingTimeInterval(-3600)
        func freshness(_ fetch: UsageFetch?, seen: Date?) -> UsageFreshness { .make(lastSeen: seen, heartbeat: UsageHeartbeat(home: seen), fetch: fetch, now: now) }
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        // Exactly 15 minutes is still up to date; a second more isn't.
        #expect(freshness(nil, seen: ago(900)) == .upToDate)
        #expect(freshness(nil, seen: ago(901)) == .recorderLate(ago(901)))
        #expect(freshness(UsageFetch(lastSuccess: now), seen: ago(900)) == .upToDate)
        #expect(freshness(UsageFetch(lastSuccess: now), seen: ago(901)) == .recorderLate(ago(901)))
        // iCloud answered 15 minutes ago at most, and the recorder was already late then.
        #expect(freshness(UsageFetch(lastSuccess: ago(900)), seen: seen) == .recorderLate(seen))
        #expect(freshness(UsageFetch(lastSuccess: ago(901)), seen: seen) == .behind)
        #expect(freshness(UsageFetch(lastSuccess: ago(300)), seen: ago(1000)) == .behind)
        // Never answered, asking, asking for too long, and failed.
        #expect(freshness(UsageFetch(), seen: seen) == .behind)
        #expect(freshness(UsageFetch(started: ago(5)), seen: seen) == .checking)
        #expect(freshness(UsageFetch(started: ago(30)), seen: seen) == .behind)
        #expect(freshness(UsageFetch(failed: true), seen: seen) == .behind)
        #expect(freshness(UsageFetch(started: now, failed: true), seen: seen) == .behind)
        // A failure just after an answer doesn't undo what the answer said.
        #expect(freshness(UsageFetch(lastSuccess: ago(60), failed: true), seen: seen) == .recorderLate(seen))
    }

    @Test func aPageThatStaysOpenAsksAgain() {
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        #expect(UsageFetch().isDue(now))
        #expect(!UsageFetch(started: ago(60)).isDue(now))
        #expect(!UsageFetch(lastSuccess: ago(299)).isDue(now) && UsageFetch(lastSuccess: ago(300)).isDue(now))
        #expect(UsageFetch(lastSuccess: ago(10), failed: true).isDue(now))
    }

    @Test func aFirstOpenWithNoNetworkSaysSo() {
        func empty(_ status: UsageSyncStatus, _ fetch: UsageFetch?) -> UsageEmpty { .make(status: status, fetch: fetch, now: now) }
        #expect(empty(.waiting, UsageFetch()) == .fetching)
        #expect(empty(.waiting, UsageFetch(started: now)) == .fetching)
        #expect(empty(.waiting, UsageFetch(failed: true)) == .failed)
        // Trying again doesn't take the failure back, and one that never ends is one too.
        #expect(empty(.waiting, UsageFetch(started: now, failed: true)) == .failed)
        #expect(empty(.waiting, UsageFetch(started: now.addingTimeInterval(-30))) == .failed)
        #expect(empty(.upToDate(now), UsageFetch(lastSuccess: now)) == .nothingSent)
        #expect(empty(.noAccount, UsageFetch(failed: true)) == .noAccount)
        #expect(empty(.notSetUp, UsageFetch(failed: true)) == .notSetUp)
        #expect(empty(.waiting, nil) == .nothingRecorded)
    }

    @Test func whatThisDeviceHasntGotIsntHatched() throws {
        let lamp = ["lamp": (kind: "light", pieces: ["power": [(from: 0.0, to: 18.0, value: 0.0), (from: 18.0, to: 20.0, value: 1.0)]])]
        let behind = try maker(UsageSubject(kind: .light, services: ["lamp"]), lamp, seen: 20, fetch: UsageFetch(failed: true))
        #expect(behind.freshness == .behind)
        let page = behind.page(.today)
        #expect(page.total == "2 h" && value("On since", page) == nil)
        guard case .strip(let strip) = page.charts.first else { Issue.record("No strip"); return }
        #expect(strip.gaps.isEmpty)

        // Nothing since yesterday evening: today isn't zero, nor a day that wasn't recorded.
        let yesterday = try maker(UsageSubject(kind: .light, services: ["lamp"]),
                                  ["lamp": (kind: "light", pieces: ["power": [(from: -6.0, to: -4.0, value: 1.0)]])], seen: -4, fetch: UsageFetch(failed: true))
        #expect(yesterday.page(.today).total == "–")
        guard case .bars(let bars) = yesterday.page(.week).charts.first else { Issue.record("No bars"); return }
        #expect(bars.days.map(\.isPending) == [false, false, false, false, false, false, true])
        #expect(bars.days.map(\.label) == [nil, nil, nil, nil, nil, "2", nil])
    }

    // MARK: The strip

    @Test func aLevelNobodyRecordedIsntDrawnFull() throws {
        let light = try maker(UsageSubject(kind: .light, services: ["lamp"]), [
            "lamp": ("light", ["power": [(0, 7, 0), (7, 9, 1), (9, 21, 0)], "brightness": [(8, 21, 30)]]),
        ]).page(.today)
        guard case .strip(let strip) = light.charts.first else { Issue.record("No strip"); return }
        #expect(strip.levels == [.init(range: at(7)..<at(8), level: nil), .init(range: at(8)..<at(9), level: 30)])
        // With no levels at all, full height is just on.
        let plug = try maker(UsageSubject(kind: .powerSwitch, services: ["plug"]), [
            "plug": ("outlet", ["power": [(0, 7, 0), (7, 9, 1), (9, 21, 0)]]),
        ]).page(.today)
        guard case .strip(let plain) = plug.charts.first else { Issue.record("No strip"); return }
        #expect(plain.levels == [.init(range: at(7)..<at(9), level: 100)])
    }

    @Test func onlyAShortTimeOnItsOwnIsWidened() {
        typealias Piece = UsageChart.Strip.Piece
        func drawn(_ pieces: [Piece]) -> [Piece] {
            UsageChart.Strip(title: "", tone: .light, day: 0..<10_000, levels: pieces, gaps: [], through: 10_000, spoken: "").drawn(least: 400)
        }
        // A moment at full while it was dimmed keeps its own width.
        let dimmed = [Piece(range: 0..<1000, level: 20), Piece(range: 1000..<1005, level: 100), Piece(range: 1005..<3000, level: 30)]
        #expect(drawn(dimmed) == dimmed)
        // On for 10 seconds: wide enough to see, at the level it held longest.
        #expect(drawn([Piece(range: 500..<502, level: 100), Piece(range: 502..<510, level: 40)]) == [Piece(range: 500..<900, level: 40)])
        // Never over the next one, nor past the day.
        #expect(drawn([Piece(range: 500..<510, level: 40), Piece(range: 600..<2000, level: 50)])
            == [Piece(range: 500..<600, level: 40), Piece(range: 600..<2000, level: 50)])
        #expect(drawn([Piece(range: 9900..<9910, level: 40)]) == [Piece(range: 9900..<10_000, level: 40)])
    }

    // MARK: V1b

    @Test func aGroupSaysWhenOneOfItsLightsIsntCounted() throws {
        let lamp = (kind: "light", pieces: ["power": [(from: 0.0, to: 20.0, value: 0.0), (from: 20.0, to: 21.0, value: 1.0)]])
        let all = try maker(UsageSubject(kind: .light, services: ["a", "b"]), ["a": lamp, "b": lamp])
        #expect(all.page(.today).note == nil && all.page(.week).note == nil)
        // One the Mac doesn't know, and one it knows but has nothing from.
        for others in [[:], ["b": (kind: "light", pieces: [:])]] as [[String: (kind: String, pieces: [String: [(from: Double, to: Double, value: Double)]])]] {
            let some = try maker(UsageSubject(kind: .light, services: ["a", "b"]), others.merging(["a": lamp]) { $1 })
            for page in [some.page(.today), some.page(.week)] {
                #expect(page.note?.hasPrefix("1 of its 2 devices isn’t recorded") == true && page.total == "1 h")
            }
        }
    }

    @Test func aSharedNameSaysSoAndAnUnknownDeviceHasNothing() throws {
        let twin = { (service: String) in
            UsageServiceIdentity(service: service, accessory: service, roomName: "Den", accessoryName: "Lamp", serviceName: "Lamp", type: "light", kind: "light")
        }
        var directory = UsageDirectory()
        directory.update(with: [twin("a"), twin("b")])
        func problem(_ service: String) -> UsageProblem? {
            do {
                _ = try UsagePageMaker(subject: UsageSubject(kind: .light, services: [service]), keys: UsageKeys([twin("a"), twin("b")]), directory: directory,
                                       history: UsageHistory([]), heartbeat: UsageHeartbeat(), now: now, calendar: calendar)
                return nil
            } catch { return error.problem }
        }
        #expect(problem("a") == .duplicate)
        #expect(problem("c") == .notRecorded)
    }

    // MARK: V5

    /// Every device in the sample home that has a Usage page has something to show, today and for
    /// the week, and VoiceOver has each chart's totals.
    @Test func everySampleDeviceHasUsage() async throws {
        let library = SampleUsage.library()
        var kinds: Set<String> = []
        let stores = [SampleHomeStore()] + SampleHomeStore.otherRooms().map { SampleHomeStore(room: $0) }
        for room in stores.compactMap(\.room) {
            let arranged = RoomArrangement.arrange(room, RoomChoices())
            var subjects = (arranged.lights + arranged.air + arranged.switches + arranged.media).compactMap { device in
                UsageSubject.make(device, in: room, choices: RoomChoices()).map { (device.name, $0) }
            }
            let services = room.fixtures.map { ($0.id, $0.name) } + room.thermostats.map { ($0.id, $0.name) }
            subjects += services.compactMap { id, name in
                let stand = Device(id: id, name: name, kind: .outlet, reachable: true, unreachableSince: nil,
                                   channels: [Channel(id: id, name: name, isOn: false, level: nil)])
                return UsageSubject.make(stand, in: room, choices: RoomChoices()).map { (name, $0) }
            }
            for (name, subject) in subjects {
                guard case .pages(let today, let week, let freshness) = await library.pages(for: subject, now: now) else {
                    // HomePods have usage only from the Mac's feed (`-sampleNowPlaying`).
                    #expect(subject.mediaAccessory != nil, "\(name) has none")
                    continue
                }
                kinds.insert("\(subject.kind)")
                #expect(freshness == .upToDate)
                for page in [today, week] {
                    #expect(!page.charts.isEmpty && !page.rows.isEmpty, "\(name)")
                    for chart in page.charts {
                        let spoken = switch chart {
                        case .strip(let strip): strip.spoken
                        case .line(let line): line.spoken
                        case .bars(let bars): bars.spoken
                        }
                        #expect(!spoken.isEmpty, "\(name)")
                    }
                }
            }
        }
        #expect(kinds.isSuperset(of: ["light", "powerSwitch", "fan", "purifier", "humidifier", "thermostat", "contact", "lock", "garage", "shade", "media"]))
    }

    @Test func theSampleHomeCanBeOffline() throws {
        let snapshot = SampleUsage.snapshot(now: now, offline: true, calendar: calendar)
        let maker = try UsagePageMaker(subject: UsageSubject(kind: .light, services: [SampleHomeStore.leftLampID]), keys: SampleUsage.keys,
                                       directory: snapshot.directory, history: snapshot.history, heartbeat: snapshot.heartbeat, now: now, calendar: calendar)
        #expect(maker.freshness == .recorderLate(now.addingTimeInterval(-3 * 3600)))
    }

    /// The page loads, and fits a popover's width at the smallest and largest text.
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .accessibility5])
    func thePageFitsAPopoverAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let library = SampleUsage.library()
        let width: CGFloat = 260
        for subject in [UsageSubject(kind: .purifier, services: [SampleHomeStore.purifierID]),
                        UsageSubject(kind: .light, services: [SampleHomeStore.leftLampID, SampleHomeStore.rightLampID]),
                        .contact(SampleHomeStore.entryDoorID, lock: SampleHomeStore.entryLockID)] {
            let host = UIHostingController(rootView: DeviceUsagePage(subject: subject, back: {}).environment(library).dynamicTypeSize(size))
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            // Its header and charts are taller than the spinner it starts with.
            var fitted = CGSize.zero
            for _ in 0..<100 where fitted.height < 250 {
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                fitted = host.sizeThatFits(in: CGSize(width: width, height: 2_000))
            }
            #expect(fitted.height >= 250 && fitted.width <= width, "\(subject.kind) \(fitted)")
        }
    }
}
