import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// P3d - Home Usage, H7: the scene a room showed when a device came on, from the recorder's rules
/// to what's stored, synced and named. Made-up scenes only.
struct UsageScenesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func change(_ seconds: Double, _ new: Double, service: String = "lamp", device: String = "light", what: String = "power",
                        room: String = "den", how: UsageEvent.How = .notification) -> UsageEvent {
        UsageEvent(kind: .change, at: at(seconds), accessory: service, service: service, room: room, device: device, what: what, new: new, how: how)
    }

    // MARK: When it's read

    @Test func aRoomIsReadOnceItsQuiet() throws {
        var watch = UsageSceneWatch()
        #expect(watch.next == nil)
        watch.note(change(0, 1))
        // Its scene is still being set.
        watch.note(change(4, 55, what: "brightness"))
        #expect(watch.next == at(14))
        #expect(watch.settled(at: at(13)) == nil)
        let settled = watch.settled(at: at(14))
        let (room, since) = try #require(settled)
        #expect(room == "den" && since == at(4))
        #expect(watch.take(room, since: since) == [.init(service: "lamp", device: "light", what: "power", at: at(0))])
        #expect(watch.next == nil)
    }

    @Test func aChangeWhileItsReadMeansReadingAgain() throws {
        var watch = UsageSceneWatch()
        watch.note(change(0, 1))
        let settled = watch.settled(at: at(10))
        let (room, since) = try #require(settled)
        watch.note(change(11, 20, what: "brightness"))
        #expect(watch.take(room, since: since).isEmpty)
        #expect(watch.next == at(21))
    }

    @Test func aRoomThatKeepsChangingIsLeftOut() {
        var watch = UsageSceneWatch()
        watch.note(change(0, 1))
        for second in stride(from: 5.0, through: 90, by: 5) { watch.note(change(second, second, what: "brightness")) }
        #expect(watch.settled(at: at(100)) == nil)
        #expect(watch.next == nil)
    }

    @Test func onlyLightsAndAirThatCameOnJustNowAreWatched() {
        func watches(_ event: UsageEvent) -> Bool {
            var watch = UsageSceneWatch()
            watch.note(event)
            return watch.next != nil
        }
        #expect(watches(change(0, 1)) && watches(change(0, 1, device: "purifier", what: "active")))
        #expect(!watches(change(0, 0)))
        #expect(!watches(change(0, 1, device: "television")))
        #expect(!watches(change(0, 1, device: "occupancySensor", what: "occupancy")))
        // Found by a re-read: it came on some time before.
        #expect(!watches(change(0, 1, how: .reread)))
        var watch = UsageSceneWatch()
        watch.note(change(0, 1))
        watch.note(change(3, 0))
        #expect(watch.next == nil)
        // Sensors and another room don't hold it up.
        watch.note(change(10, 1))
        watch.note(change(12, 1, service: "sensor", device: "motionSensor", what: "motion"))
        watch.note(change(13, 1, service: "other", room: "hall"))
        #expect(watch.next == at(20))
        watch.note(UsageEvent(kind: .gap, at: at(14), from: at(13), to: at(14)))
        #expect(watch.next == nil)
    }

    // MARK: Which one

    private func scene(_ name: String, ran: Double? = nil) -> RoomScene { RoomScene(id: name, name: name, kind: .other, lastRun: ran.map(at)) }

    @Test func theSelectorsSceneIsSavedAndADoubtSavesNothing() {
        let reading = scene("Reading", ran: 0), bright = scene("Bright", ran: -5000)
        #expect(UsageSceneCheck.key([(reading, true), (bright, false)], cameOn: at(1)) == UsageID.scene("Reading"))
        #expect(UsageSceneCheck.key([(reading, false), (bright, false)], cameOn: at(1)) == UsageBlock.noScene)
        #expect(UsageSceneCheck.key([], cameOn: at(1)) == UsageBlock.noScene)
        // Something couldn't be read, so it can't be told.
        #expect(UsageSceneCheck.key([(reading, true), (bright, nil)], cameOn: at(1)) == nil)
        // One matching by hand is still the one the selector shows.
        #expect(UsageSceneCheck.key([(scene("Bright"), true)], cameOn: at(1)) == UsageID.scene("Bright"))
        // Two match: the one that just ran, or nothing when neither did.
        #expect(UsageSceneCheck.key([(reading, true), (bright, true)], cameOn: at(1)) == UsageID.scene("Reading"))
        #expect(UsageSceneCheck.key([(reading, true), (bright, true)], cameOn: at(500)) == nil)
    }

    @Test func aFailedReadOnlyMattersWhenItsAllThatsLeft() {
        typealias Write = UsageSceneCheck.Write
        #expect(UsageSceneCheck.isActive([Write(matches: true), Write(matches: true)]) == true)
        #expect(UsageSceneCheck.isActive([Write(matches: false), Write(matches: true, isKnown: false)]) == false)
        #expect(UsageSceneCheck.isActive([Write(matches: true), Write(matches: true, isKnown: false)]) == nil)
        #expect(UsageSceneCheck.isActive([Write(matches: false, isKnown: false)]) == nil)
        #expect(UsageSceneCheck.isActive([]) == false)
    }

    // MARK: Naming it

    @Test func aSceneThatsGoneOrSharesItsNameHasNone() {
        var room = RoomSnapshot(id: "r", name: "Den", sensors: [], scenes: [scene("Reading")], lights: [], air: [], media: [])
        room.homeScenes = [scene("Reading"), RoomScene(id: "1", name: "Movie", kind: .other), RoomScene(id: "2", name: "movie", kind: .other)]
        room.automationScenes = [scene("Lamps at Sunset Actions 2")]
        let names = UsageSceneNames(rooms: [room])
        #expect(names[UsageID.scene(" reading")] == "Reading")
        #expect(names[UsageID.scene("Lamps at Sunset Actions 2")] == "Lamps at Sunset")
        #expect(names[UsageID.scene("Movie")] == nil && names[UsageID.scene("Gone")] == nil && names[UsageBlock.noScene] == nil)
        #expect(HomeUsageText.scene(.init(key: UsageID.scene("Reading"), count: 3, checked: 4), names) == "Scene: Reading, 3 of 4 times")
        #expect(HomeUsageText.scene(.init(key: UsageID.scene("Reading"), count: 1, checked: 1), names) == "Scene: Reading")
        #expect(HomeUsageText.scene(.init(key: UsageID.scene("Gone"), count: 1, checked: 1), names) == nil)
        #expect(HomeUsageText.scene(nil, names) == nil)
    }

    /// On at 8:10 PM on five Saturdays: three in one scene, one in none, one from before scenes
    /// were saved.
    @Test func theMostCommonSceneIsCountedAgainstTheTimesChecked() throws {
        let calendar = HomeUsageTests.calendar(), now = HomeUsageTests.date(3, 8, 12)
        let identity = UsageServiceIdentity(service: "lamp", accessory: "lamp", roomName: "Den", accessoryName: "Lamp", serviceName: "", type: "light", kind: "light")
        let lamp = UsageID.home("lamp")
        var blocks = UsageBlocks()
        let days = HomeUsage.days(.month, now: now, calendar: calendar)
        let saturdays = days.suffix(30).filter { calendar.component(.weekday, from: $0.start) == 7 }
        var at = days[0].range.lowerBound
        for (index, day) in saturdays.enumerated() {
            let on = day.range.lowerBound + 20 * 3600 + 600
            blocks.append(lamp, "power", from: at, to: on, value: 0, changed: false, app: nil)
            // On past 9, so the next hour's square is about the same time on.
            blocks.append(lamp, "power", from: on, to: on + 3600, value: 1, changed: true, app: nil)
            at = on + 3600
            if index == 1 { blocks.setScene(UsageBlock.noScene, of: lamp, at: on) }
            if index > 1 { blocks.setScene(UsageID.scene("Reading"), of: lamp, at: on) }
        }
        blocks.append(lamp, "power", from: at, to: Int(now.timeIntervalSince1970), value: 0, changed: false, app: nil)
        var directory = UsageDirectory()
        directory.update(with: [identity])
        let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(blocks.loaded.values)), heartbeat: UsageHeartbeat(home: now))
        let device = HomeUsageDevice(id: "lamp", name: "Lamp", room: "Den", roomID: "Den", kind: .lights, subject: UsageSubject(kind: .light, services: ["lamp"]))
        let usage = HomeUsage([device], range: .month, keys: UsageKeys([identity]), snapshot: snapshot, fetch: nil, now: now, calendar: calendar)
        #expect(saturdays.count == 5)
        for hour in [20, 21] {
            let line = try #require(usage.moment(.lights, .all, row: usage.rows[5], hour: hour).lines.first)
            #expect(line.scene == .init(key: UsageID.scene("Reading"), count: 3, checked: 4))
        }
    }

    /// A humidifier turned on at 6 PM on five Saturdays. It mists from 3 seconds later, and twice
    /// more before it's off at 8:30: all of that is the one time it was turned on.
    @Test func aHumidifiersMistingCountsForWhenItWasTurnedOn() throws {
        let calendar = HomeUsageTests.calendar(), now = HomeUsageTests.date(3, 8, 12)
        let identity = UsageServiceIdentity(service: "mist", accessory: "mist", roomName: "Den", accessoryName: "Mist", serviceName: "", type: "humidifier", kind: "humidifier")
        let mist = UsageID.home("mist"), days = HomeUsage.days(.month, now: now, calendar: calendar)
        var blocks = UsageBlocks()
        let saturdays = days.suffix(30).filter { calendar.component(.weekday, from: $0.start) == 7 }
        var at = days[0].range.lowerBound
        func add(_ what: String, _ from: Int, _ to: Int, _ value: Double) {
            blocks.append(mist, what, from: from, to: to, value: value, changed: value > 0, app: nil)
        }
        for (index, day) in saturdays.enumerated() {
            let on = day.range.lowerBound + 18 * 3600, off = on + 9000
            add("active", at, on, 0)
            add("active", on, off, 1)
            add("humidifierActivity", at, on + 3, 0)
            add("humidifierActivity", on + 3, on + 1200, 2)
            add("humidifierActivity", on + 1200, on + 2400, 1)
            add("humidifierActivity", on + 2400, on + 4200, 2)
            add("humidifierActivity", on + 4200, on + 6000, 1)
            add("humidifierActivity", on + 6000, off, 2)
            add("humidifierActivity", off, off + 1, 0)
            at = off
            // One from before scenes were saved, one with none, three in Reading.
            if index == 1 { blocks.setScene(UsageBlock.noScene, of: mist, at: on) }
            if index > 1 { blocks.setScene(UsageID.scene("Reading"), of: mist, at: on) }
        }
        let end = Int(now.timeIntervalSince1970)
        add("active", at, end, 0)
        add("humidifierActivity", at + 1, end, 0)
        var directory = UsageDirectory()
        directory.update(with: [identity])
        let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(Array(blocks.loaded.values)), heartbeat: UsageHeartbeat(home: now))
        let device = HomeUsageDevice(id: "mist", name: "Mist", room: "Den", roomID: "Den", kind: .air, subject: UsageSubject(kind: .humidifier, services: ["mist"]))
        let usage = HomeUsage([device], range: .month, keys: UsageKeys([identity]), snapshot: snapshot, fetch: nil, now: now, calendar: calendar)
        #expect(saturdays.count == 5 && usage.entries.first?.activity == .misting)
        // Two cycles in each of the first two hours, one in the last: still five times, four of them checked.
        for (hour, seconds) in [18: 2397.0, 19: 1800, 20: 1800] {
            let line = try #require(usage.moment(.air, .all, row: usage.rows[5], hour: hour).lines.first)
            #expect(line.scene == .init(key: UsageID.scene("Reading"), count: 3, checked: 4), "\(hour)")
            #expect(abs(line.amount - seconds) < 1, "\(hour) \(line.amount)")
        }
    }

    // MARK: Reading the values

    /// Made-up scenes and what each accessory would answer, read the way the Mac does it.
    private struct Values {
        struct Value {
            var place = UsageSceneReads.Place.room
            /// What HomeKit last heard, and what the accessory says when asked; nil for no answer.
            var heard: Double
            var says: Double?
            var isReadable = true
        }

        var fields: [Int: Value]
        var asked: [[Int]] = []

        static func id(_ field: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", field))! }

        func writes(_ scene: [Int: Double]) -> [UsageSceneReads.Write] {
            scene.sorted { $0.key < $1.key }.map { field, target in
                let value = fields[field]!
                return .init(field: Self.id(field), place: value.place, isReadable: value.isReadable, matches: value.isReadable && value.heard == target)
            }
        }

        mutating func read(_ scenes: [[Int: Double]]) -> [Bool?] {
            var reads = UsageSceneReads()
            while true {
                let next = reads.next(scenes.map(writes))
                guard !next.isEmpty, asked.count < 50 else { break }
                let numbers = next.map { id in fields.keys.first { Self.id($0) == id }! }
                asked.append(numbers)
                for field in numbers {
                    if let says = fields[field]!.says { fields[field]!.heard = says }
                    reads.note(Self.id(field), answered: fields[field]!.says != nil)
                }
            }
            return scenes.map { reads.isActive(writes($0)) }
        }
    }

    @Test func otherRoomsAreReadOnlyForScenesThisRoomMatches() {
        // 1 to 6 here, 11 and 12 elsewhere, 21 a lock.
        var home = Values(fields: Dictionary(uniqueKeysWithValues: (1...6).map { ($0, .init(heard: 1, says: 1)) }))
        home.fields[11] = .init(place: .elsewhere, heard: 1, says: 1)
        home.fields[12] = .init(place: .elsewhere, heard: 1, says: 1)
        home.fields[21] = .init(place: .lock, heard: 1, says: 1)
        let room = Dictionary(uniqueKeysWithValues: (1...6).map { ($0, 1.0) })
        var away = home, whole = home
        // Everything off, everywhere: this room rules it out in the first read.
        #expect(away.read([room, [1: 0, 11: 1, 12: 1, 21: 1]]) == [true, false])
        #expect(away.asked == [[1, 2, 3, 4], [5, 6]])
        // One that matches here needs the rest, the lock last, no more than four at once.
        #expect(whole.read([room.merging([11: 1, 12: 1, 21: 1]) { $1 }]) == [true])
        #expect(whole.asked == [[1, 2, 3, 4], [5, 6], [11, 12], [21]])
        // Another room rules it out, so the lock is left alone.
        home.fields[12]?.says = 0
        #expect(home.read([[1: 1, 12: 1, 21: 1]]) == [false])
        #expect(home.asked == [[1], [12]])
    }

    @Test func whatHomeKitLastHeardIsntEnough() {
        // Heard as off, but it's on: the scene does show.
        var stale = Values(fields: [1: .init(heard: 0, says: 1)])
        #expect(stale.read([[1: 1]]) == [true] && stale.asked == [[1]])
        // And the other way around.
        var changed = Values(fields: [1: .init(heard: 1, says: 0)])
        #expect(changed.read([[1: 1]]) == [false])
        // One that isn't responding keeps its scene from showing, with nothing asked.
        var gone = Values(fields: [1: .init(heard: 1, says: 1), 2: .init(heard: 1, says: nil, isReadable: false)])
        #expect(gone.read([[1: 1, 2: 1]]) == [false] && gone.asked.isEmpty)
        var none = Values(fields: [:])
        #expect(none.read([[:]]) == [false] && none.read([]).isEmpty && none.asked.isEmpty)
    }

    /// Never a key when a value that was needed didn't answer.
    @Test func aNeededValueThatDoesntAnswerSavesNothing() {
        let reading = scene("Reading", ran: 0), bright = scene("Bright", ran: 0)
        func key(_ active: [Bool?]) -> String? { UsageSceneCheck.key(Array(zip([reading, bright], active)), cameOn: at(1)) }
        // Bright comes down to 2, which doesn't answer. The lock couldn't change that, so isn't asked.
        var home = Values(fields: [1: .init(heard: 1, says: 1), 2: .init(heard: 1, says: nil), 21: .init(place: .lock, heard: 1, says: 1)])
        let doubt = home.read([[1: 1, 21: 1], [1: 1, 2: 1]])
        #expect(doubt == [nil, nil] && home.asked == [[1, 2]] && key(doubt) == nil)
        // Something else rules Bright out, so 2 wasn't needed.
        var ruledOut = Values(fields: [1: .init(heard: 1, says: 1), 2: .init(heard: 1, says: nil), 3: .init(heard: 0, says: 0)])
        let sure = ruledOut.read([[1: 1], [1: 1, 2: 1, 3: 1]])
        #expect(sure == [true, false] && key(sure) == UsageID.scene("Reading"))
        // It stopped responding while it was asked: still not known, rather than off.
        var reads = UsageSceneReads()
        reads.note(Values.id(1), answered: false)
        #expect(reads.isActive([.init(field: Values.id(1), place: .room, isReadable: false, matches: false)]) == nil)
        // A scene changed while it was read sets something nobody asked.
        #expect(UsageSceneReads().isActive([.init(field: Values.id(9), place: .room, matches: true)]) == nil)
    }

    // MARK: Stored and synced

    /// A block's fields as they were before P3d: a copy, so changing the real one can't change it.
    private struct OldBlock: Codable, Equatable {
        var v: Int
        var i: Int
        var r: [String: String]
        var p: [String: [String: [Int]]]
        var a: [String: [String: [Int?]]]
        var n: [String]?
    }

    private func block(scenes: Bool) -> UsageBlock {
        var blocks = UsageBlocks()
        let index = UsageBlock.index(at: Int(start.timeIntervalSince1970)), first = index * UsageBlock.seconds
        blocks.append("lamp", "power", from: first, to: first + 600, value: 0, changed: false, app: nil)
        blocks.append("lamp", "power", from: first + 600, to: first + 1800, value: 1, changed: true, app: nil)
        blocks.append("tv", UsageWhat.playing, from: first, to: first + 900, value: UsageWhat.isPlaying, changed: true, app: "Example TV")
        blocks.setAverage("lamp", "temperature", at: first + 300, 21.5)
        blocks.setRoom("den", of: "lamp", at: first)
        if scenes { blocks.setScene(UsageID.scene("Reading"), of: "lamp", at: first + 600) }
        return blocks.block(index)
    }

    @Test func anOldBlockReadsAndKeepsItsBytes() throws {
        let plain = block(scenes: false)
        // Written by the app without the field.
        let old = try UsagePayload.encode(UsagePayload.decode(OldBlock.self, from: UsagePayload.encode(plain)))
        let read = try UsagePayload.decode(UsageBlock.self, from: old)
        #expect(read == plain && read.scenes.isEmpty)
        // The same bytes, so nothing is sent again.
        #expect(try UsagePayload.encode(read) == old)
    }

    @Test func aNewBlockReadsInAnAppWithoutTheField() throws {
        let new = block(scenes: true)
        let data = try UsagePayload.encode(new)
        let old = try UsagePayload.decode(OldBlock.self, from: data)
        let plain = try UsagePayload.decode(OldBlock.self, from: UsagePayload.encode(block(scenes: false)))
        #expect(old == plain && old.v == 1)
        let back = try UsagePayload.decode(UsageBlock.self, from: data)
        #expect(back == new && back.scenes == ["lamp": [600: UsageID.scene("Reading")]])
    }

    /// The Mac's log to the store: the scene is saved with when its light came on, by key only, and
    /// an import that adds nothing changes no record.
    @Test @MainActor func theLogsSceneIsStoredByItsKey() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "UsageScenesTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var event = UsageEvent(kind: .scene, at: at(612), service: "lamp", room: "den", device: "light", what: "power")
        event.after = at(600)
        event.scene = UsageID.scene("Secret Scene")
        var events = [UsageEvent(kind: .baseline, at: at(0), accessory: "lamp", service: "lamp", room: "den", device: "light", what: "power", new: 0),
                      change(600, 1), event]
        events += stride(from: 900.0, through: 3600, by: 300).map { UsageEvent(kind: .heartbeat, at: at($0)) }
        try UsageLogFile(directory: folder).append(events)
        let container = HomeData.container(inMemory: true)
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        func pass() async throws { _ = try await store.importLogs(home: folder, media: folder, identities: [], now: at(3700)) }
        try await pass()
        let second = Int(at(600).timeIntervalSince1970), name = UsageStore.blockName(UsageBlock.index(at: second))
        let payload = try #require(await store.payload(name))
        let lamp = UsageID.home("lamp"), stored = try UsagePayload.decode(UsageBlock.self, from: payload)
        #expect(UsageHistory([stored]).scenes(of: [lamp]) == [second: UsageID.scene("Secret Scene")])
        #expect(UsageHistory([stored]).activity(.on, of: [lamp]).runs.map(\.start) == [second])
        let text = String(decoding: try (payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
        #expect(!text.localizedCaseInsensitiveContains("secret"))
        try await pass()
        #expect(await store.payload(name) == payload)
    }
}
