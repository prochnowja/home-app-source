import Foundation
import Testing
@testable import HomeApp

/// F46 - Sensors That Never Detect Anyone (Z1 to Z5), against a made-up home only.
@MainActor
struct SilentSensorTests {
    typealias Living = SampleLivingRoom

    nonisolated private static let day = 86400
    nonisolated private static func piece(_ from: Int, _ to: Int, _ value: Double = 0) -> UsagePiece { UsagePiece(start: from, end: to, value: value, changed: false) }

    // MARK: When it's known (Z1)

    @Test func onlyWithEnoughRecorded() {
        #expect(RoomDayUse.silentDays([]) == nil)
        #expect(RoomDayUse.silentDays([[]]) == nil)
        #expect(RoomDayUse.silentDays([[Self.piece(0, 3 * Self.day - 1)]]) == nil)
        #expect(RoomDayUse.silentDays([[Self.piece(0, 3 * Self.day)]]) == 3)
        // Gaps don't count, and nothing counts twice.
        #expect(RoomDayUse.silentDays([[Self.piece(0, 2 * Self.day), Self.piece(5 * Self.day, 7 * Self.day)]]) == 4)
        #expect(RoomDayUse.silentDays([[Self.piece(0, 2 * Self.day), Self.piece(0, 2 * Self.day)]]) == nil)
    }

    @Test func oneDetectionIsEnough() {
        let quiet = [Self.piece(0, 5 * Self.day)]
        #expect(RoomDayUse.silentDays([quiet + [Self.piece(5 * Self.day, 5 * Self.day + 4, 1)]]) == nil)
        // Another sensor there works, or may: it isn't recorded.
        #expect(RoomDayUse.silentDays([quiet, quiet + [Self.piece(5 * Self.day, 5 * Self.day + 4, 1)]]) == nil)
        #expect(RoomDayUse.silentDays([quiet, []]) == nil)
        #expect(RoomDayUse.silentDays([quiet, quiet]) == 5)
    }

    /// The sample's own sensor detects someone every day.
    @Test func aWorkingOneIsntSilent() async {
        let use = await SampleUsage.library().roomUse(.init(sensors: [Living.accessory], lights: [], hasLightSensor: true, limit: 20), place: .sample, now: .now)
        #expect(use.days > 0 && use.silentDays == nil)
    }

    /// What each of one accessory's sensors recorded, read as a room's use is. `known`: matched with the Mac's.
    private func silentDays(_ sensors: [(kind: String, value: Double, days: Int, known: Bool)]) async -> Int? {
        let now = Date(timeIntervalSince1970: 1_790_000_000), today = Int(now.timeIntervalSince1970) / UsageBlock.seconds
        let services = sensors.indices.map { index in
            UsageServiceIdentity(service: "service-\(index)", accessory: "sensor", roomName: "Den", accessoryName: "Presence", serviceName: "Zone \(index)",
                                 type: sensors[index].kind, kind: sensors[index].kind)
        }
        var directory = UsageDirectory()
        directory.update(with: services.indices.filter { sensors[$0].known }.map { services[$0] })
        let blocks = (today - 40..<today).map { index in
            var block = UsageBlock(index: index)
            for (service, sensor) in zip(services, sensors) where index >= today - 4 * sensor.days {
                let id = UsageID.home(service.service)
                block.rooms[id] = "den"
                block.pieces[id] = [sensor.kind == "motionSensor" ? "motion" : "occupancy": [Self.piece(block.start, block.end, sensor.value)]]
            }
            return block
        }
        let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(blocks))
        let library = UsageLibrary(keys: UsageKeys(services)) { _, _ in snapshot }
        return await library.roomUse(.init(sensors: ["sensor"], lights: [], hasLightSensor: false, limit: 20), place: nil, now: now).silentDays
    }

    @Test func readFromTheRecording() async {
        #expect(await silentDays([("occupancySensor", 0, 5, true)]) == 5)
        #expect(await silentDays([("occupancySensor", 0, 2, true)]) == nil)
        #expect(await silentDays([("occupancySensor", 1, 5, true)]) == nil)
        #expect(await silentDays([("occupancySensor", 0, 5, true), ("motionSensor", 0, 4, true)]) == 4)
        #expect(await silentDays([("occupancySensor", 0, 5, true), ("motionSensor", 1, 5, true)]) == nil)
        #expect(await silentDays([]) == nil)
    }

    /// One of its sensors may be the one that works, so a quiet one beside it says nothing.
    @Test func oneThatIsntRecordedMayWork() async {
        #expect(await silentDays([("occupancySensor", 0, 5, true), ("occupancySensor", 1, 5, false)]) == nil)
        #expect(await silentDays([("occupancySensor", 0, 5, true), ("occupancySensor", 0, 0, true)]) == nil)
        #expect(await silentDays([("occupancySensor", 0, 5, true), ("occupancySensor", 0, 1, true)]) == nil)
    }

    // MARK: The rows (Z2)

    @Test func nothingItStartsIsOffered() throws {
        let den = try SharedRoomTests.Den()
        #expect(den.has(.oneVacant) && den.has(.darkLights) && den.has(.quietPurifier))
        den.standard.setUse(RoomDayUse(), in: den.roomID)
        #expect(den.has(.oneVacant))
        den.use { $0.silentDays = 5 }
        #expect(den.rows.isEmpty, "\(den.rows)")
        // Someone was detected: they're back.
        den.use()
        #expect(den.has(.oneVacant) && den.has(.darkLights))
    }

    @Test func whatStartsByItselfStays() throws {
        let den = try SharedRoomTests.Den(shades: ["Shade"])
        den.sun = Living.sun
        #expect(den.has(.closeShade))
        den.use { $0.silentDays = 5 }
        #expect(den.rows == [.closeShade])
    }

    @Test func theDismissedOnesToo() throws {
        let den = try SharedRoomTests.Den()
        den.standard.dismiss(try den.plan(.oneVacant))
        #expect(den.read()?.dismissedRows().contains { $0.row == .oneVacant } == true)
        den.use { $0.silentDays = 5 }
        #expect(den.read()?.dismissedRows().isEmpty == true)
    }

    @Test func aRoomWithoutADay() throws {
        let den = try SharedRoomTests.Den()
        den.home.room?.scenes = [RoomScene(id: "bed", name: "Good Night", kind: .sleep)]
        den.home.scenes = [.init(id: "bed", name: "Good Night", steps: [.init(channelID: Living.lamp, on: false)])]
        #expect(den.read()?.hasDay == false && !den.rows.isEmpty)
        // It's asked about as well, once the bedtime scenes are read.
        let library = SampleUsage.library()
        #expect(den.read()?.want(library, place: nil, today: .now) != nil)
        den.use { $0.silentDays = 5 }
        #expect(den.rows.isEmpty, "\(den.rows)")
        den.bedtimes = nil
        #expect(den.read()?.want(library, place: nil, today: .now) == nil)
    }

    // MARK: Suggestions (Z4)

    @Test func suggestionsWaitToo() throws {
        let den = try SharedRoomTests.Den(), read = try #require(den.read()), light = try #require(read.lights.first)
        let history = SuggestionDen.history(on: [light.id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
        let facts = SuggestionFacts.make(light, use: try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0))), in: read.room, home: read.home)
        let change = SuggestionChange.new(start: .time(TimeOfDay(hour: 9, minute: 0)), hours: nil, [.init(light: light.id, on: false)])
        let made = Suggestion.make([SuggestionPlan(changes: [change], facts: [facts])], records: [:], roomID: den.roomID, room: Living.roomName, date: .now)
        den.use { $0.silentDays = 5 }
        #expect(made.count == 1 && den.read()?.covered(made) == Set(made.map(\.id)))
        // None of it is done already, so nothing is forgotten as a row is added.
        #expect(den.read()?.covered(made, on: true).isEmpty == true)
    }

    // MARK: The line (Z3)

    @Test func theLine() throws {
        let den = try SharedRoomTests.Den()
        #expect(den.read()?.silentNotice == nil)
        den.use { $0.silentDays = 5 }
        #expect(den.read()?.silentNotice == "Presence Sensor hasn’t detected anyone in 5 days of recording. Automations that start when someone comes in or the room empties won’t run.")
        den.standard.change(den.roomID) { $0.dismissedSilence = true }
        #expect(den.read()?.silentNotice == nil && den.rows.isEmpty)
    }

    @Test func dismissingIsKept() throws {
        var choices = StandardRoomChoices()
        choices.dismissedSilence = true
        #expect(try JSONDecoder().decode(StandardRoomChoices.self, from: JSONEncoder().encode(choices)).dismissedSilence)
        #expect(try !JSONDecoder().decode(StandardRoomChoices.self, from: Data("{}".utf8)).dismissedSilence)
    }
}
