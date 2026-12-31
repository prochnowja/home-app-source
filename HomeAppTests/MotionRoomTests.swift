import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F30 - Timeline for a Room with Only a Motion Sensor (M1 to M15), against a made-up home only.
@MainActor
struct MotionRoomTests {
    typealias Sample = SampleMotionRoom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }

    @MainActor final class Den {
        let home: WritableHomeStore
        let standard = StandardSetStore(file: nil)
        let suggestions = SuggestionStore(file: nil)
        var bedtimes: UsageBedtimes? = UsageBedtimes()
        var roomID: String { home.room?.id ?? "" }

        init(_ state: Sample.State = .found, room change: (inout RoomSnapshot) -> Void = { _ in }, _ drafts: (inout [AutomationDraft]) -> Void = { _ in }) {
            var room = Sample.room(state), all = Sample.drafts(state)
            room.scenes = []
            change(&room)
            drafts(&all)
            home = WritableHomeStore(all.map { SuggestionDen.automation($0) }, room: room)
            standard.setUse(Sample.use(state), in: room.id)
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations() else { return nil }
            var read = StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: RoomChoices()), vocabulary: AutomationVocabulary(room: room),
                                    alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID),
                                    fans: SuggestionFan.all(in: room, choices: RoomChoices()), night: RoomNight.of(room, in: now, bedtimes),
                                    bedtimeKey: bedtimes?.scene(in: UsageID.room(room.name)), morningKey: bedtimes?.morning(in: UsageID.room(room.name)))
            (read.use, read.sun) = (standard.uses[roomID], Sample.sun)
            return read
        }
        var rows: [StandardRow] { read()?.rows().map(\.row) ?? [] }
        var parts: [BedroomDay.Part] { read()?.day(sun: Sample.sun)?.stops.map(\.part) ?? [] }
        func ids(_ part: BedroomDay.Part) -> [String] { read()?.day(sun: Sample.sun)?.stops.first { $0.part == part }?.automations.map(\.id) ?? [] }
        func plan(_ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(.lightsLeftOn, tweak)) }
        func use(_ change: (inout RoomDayUse) -> Void) {
            var use = standard.uses[roomID] ?? RoomDayUse()
            change(&use)
            standard.setUse(use, in: roomID)
        }
        func make(_ plan: StandardPlan) async { await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in }) }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        /// The automation the row added.
        var made: HomeAutomations.Automation? { read()?.items.first { $0.kind == .lightsLeftOn }?.now }
        static func addOccupancy(_ room: inout RoomSnapshot) {
            room.sensors.append(SensorReading(id: "here", kind: .occupancy, value: 0, sensorName: "Presence Sensor", updated: .now, accessoryID: "00000000-0000-0000-0000-000000001402"))
        }
    }

    // MARK: Which rooms (M1, M2)

    @Test func whichRooms() throws {
        let den = Den()
        #expect(den.read()?.isMotionRoom == true && den.read()?.isShared == false && den.read()?.hasDay == true)
        // Until the bedtime scenes are read it isn't known.
        den.bedtimes = nil
        #expect(den.read()?.isMotionRoom == false && den.read()?.hasDay == false)
        // Only a camera's motion, or none.
        for room in [Den(room: { $0.sensors[0].isCameras = true }), Den(room: { room in room.sensors.removeFirst() })] {
            #expect(room.read()?.isMotionRoom == false && room.read()?.hasDay == false && room.rows.isEmpty)
        }
        // A camera beside a motion sensor changes nothing, and isn't asked.
        let both = Den(room: { room in
            var camera = room.sensors[0]
            (camera.id, camera.isCameras, camera.accessoryID) = ("camera", true, "00000000-0000-0000-0000-000000001403")
            room.sensors.append(camera)
        })
        #expect(both.read()?.isMotionRoom == true)
        #expect(try both.plan().new?.conditions == [.noMotion(sensorID: Sample.sensor)])
        #expect(RoomUseRequest(try #require(both.home.room), both.read()).sensors == [Sample.accessory])
    }

    @Test func anOccupancySensorMakesItShared() throws {
        let den = Den(room: { Den.addOccupancy(&$0) }), read = try #require(den.read())
        #expect(read.isShared && !read.isMotionRoom && !den.rows.contains(.lightsLeftOn))
        #expect(den.parts.contains(.someoneHere) && den.parts.contains(.empty))
        #expect(read.day(sun: nil)?.ends?.isByMotion == false)
        let request = RoomUseRequest(read.room, read)
        #expect(request.motionGap == nil && request.sensors == ["00000000-0000-0000-0000-000000001402"])
    }

    @Test func aBedroomIsNone() {
        let den = Den(.found, room: { $0.scenes = [RoomScene(id: "bed", name: "Good Night", kind: .sleep)] }) {
            $0.append(AutomationDraft(triggerID: "night", name: "Good Night", start: .time(Self.time(22)), steps: [.init(channelID: Sample.table, on: false)]))
        }
        den.home.scenes = [.init(id: "bed", name: "Good Night", steps: [.init(channelID: Sample.table, on: false)])]
        den.bedtimes?.set(UsageID.scene("Good Night"), in: UsageID.room(Sample.roomName), at: .now)
        #expect(den.read()?.isMotionRoom == false)
    }

    // MARK: The line (M3 to M6)

    @Test func theCards() {
        // No When Vacant card, and nothing that's empty.
        let found = Den()
        #expect(found.ids(.someoneHere) == [Sample.lights] && !found.parts.contains(.empty))
        #expect(found.parts.contains(.sun(.sunrise)) && found.parts.contains(.sun(.sunset)) && found.parts.contains(.at(945)))
        #expect(Den(.stops).ids(.empty) == [Sample.stopped])
        // With hours it's on the line.
        let hours = Den(.hours)
        #expect(!hours.parts.contains(.someoneHere) && !hours.parts.contains(.empty))
        #expect(hours.read()?.day(sun: Sample.sun)?.stops.filter { $0.section == .line }.contains { $0.automations.map(\.id) == [Sample.lights] } == true)
        let none = Den(.found, room: { _ in }) { drafts in drafts.removeAll { $0.triggerID == Sample.lights } }
        #expect(!none.parts.contains(.someoneHere) && !none.parts.contains(.empty))
    }

    @Test func whatItSays() throws {
        let room = Sample.room(.found), vocabulary = AutomationVocabulary(room: room), lit = Sample.drafts()[0]
        #expect(AutomationBullets.all(lit, said: .start, isByMotion: true, vocabulary).last == "Off 10 min after the last motion")
        #expect(AutomationBullets.all(lit, said: .start, vocabulary).last == "Turns off after 10 min")
        #expect(AutomationBullets.short(AutomationBullets.all(lit, said: .start, isByMotion: true, vocabulary), isByMotion: true).more == 0)
        var timed = Sample.drafts()[1]
        timed.turnOffAfterMinutes = 10
        #expect(AutomationBullets.all(timed, said: .start, isByMotion: true, vocabulary).last == "Turns off after 10 min")
    }

    @Test func whatTheEndsSay() throws {
        let ends = try #require(Den().read()?.day(sun: nil)?.ends)
        #expect(ends.isByMotion && ends.first.usual?.minutes == 360 && ends.last.usual?.minutes == 1305)
        #expect(ends.firstText == "Usual time, by the motion sensor")
        let few = try #require(Den(.fewDays).read()?.day(sun: nil)?.ends)
        #expect(few.lastText == "Not enough days recorded yet")
    }

    // MARK: Turn Off Lights Left On (M7 to M11)

    /// Its levels have a row beside it (F3.30, I7).
    @Test func theOnlyRows() {
        for state in Sample.State.allCases where !state.isShared {
            // Nothing turns its lights on in these two (F3.35).
            let isBare = state == .start || state == .started
            #expect(Den(state).rows == (state == .silent ? [] : state == .fewDays ? [.matchTemplate] : isBare ? [.darkLights, .lightsLeftOn] : [.lightsLeftOn, .matchTemplate]), "\(state)")
        }
        // What asks for more in a shared room doesn't here.
        let den = Den()
        den.use { $0.leftOn = [Sample.reading: SampleLivingRoom.tableTrips()] }
        #expect(den.rows == [.lightsLeftOn, .matchTemplate])
    }

    @Test func whenItShows() {
        let den = Den()
        den.use { $0.late?.lights = [Sample.reading: [2]] }
        #expect(den.rows == [.matchTemplate])
        // Two lights on one night each make two nights; on the same night they don't.
        den.use { $0.late?.lights = [Sample.reading: [2], Sample.table: [3]] }
        #expect(den.rows == [.lightsLeftOn, .matchTemplate])
        den.use { $0.late?.lights = [Sample.reading: [2], Sample.table: [2]] }
        #expect(den.rows == [.matchTemplate])
        den.use {
            $0.late?.lights = [Sample.reading: [2, 5]]
            $0.last = nil
        }
        #expect(den.rows == [.matchTemplate])
    }

    @Test func notWhereItsTurnedOffAlready() {
        func den(_ start: AutomationDraft.Start, _ light: String = Sample.reading) -> Den { Den(.found, room: { _ in }) { $0.append(AutomationDraft(triggerID: "off", name: "Night", start: start, steps: [.init(channelID: light, on: false)])) } }
        #expect(den(.time(Self.time(23))).rows == [.matchTemplate])
        #expect(den(.time(Self.time(0, 30))).rows == [.matchTemplate])
        // Before the last motion, in the morning, or another light.
        #expect(den(.time(Self.time(21))).rows == [.lightsLeftOn, .matchTemplate])
        #expect(den(.time(Self.time(8))).rows == [.lightsLeftOn, .matchTemplate])
        #expect(den(.time(Self.time(23)), Sample.table).rows == [.lightsLeftOn, .matchTemplate])
    }

    @Test func whatItMakes() async throws {
        let den = Den(), plan = try den.plan(), draft = try #require(plan.new)
        #expect(plan.changes.isEmpty && draft.start == .time(Self.time(22, 15)) && draft.conditions == [.noMotion(sensorID: Sample.sensor)])
        #expect(draft.steps == [Sample.reading, Sample.table, Sample.fairy].map { .init(channelID: $0, on: false) })
        #expect(plan.say.map(Self.plain) == ["At 10:15 PM, if there’s no motion, all 3 lights turn off.",
                                              "The Reading Lamp was still on at 10:15 PM with no motion for 30 min on 2 of 7 nights."])
        #expect(plan.closed.map(Self.plain) == "At 10:15 PM, if there’s no motion")
        #expect(den.home.saves.isEmpty)
        // Its time and lights can be changed; what was recorded stays as it was.
        var tweak = StandardTweak()
        (tweak.time, tweak.lights) = (Self.time(23), [Sample.fairy: false])
        let changed = try den.plan(tweak)
        #expect(changed.new?.start == .time(Self.time(23)) && changed.new?.steps.map(\.channelID) == [Sample.reading, Sample.table])
        #expect(changed.say.map(Self.plain).last == plan.say.map(Self.plain).last)

        // On the line where it'll be, before and after.
        #expect(!den.parts.contains(.leftOn))
        await den.make(plan)
        #expect(den.made?.draft.conditions == draft.conditions && den.made?.draft.start == draft.start)
        #expect(den.parts.contains(.leftOn) && den.rows == [.matchTemplate])
        await den.undo()
        #expect(den.made == nil && den.rows == [.lightsLeftOn, .matchTemplate])
        #expect(den.home.automations.map(\.id).sorted() == Sample.drafts().compactMap(\.triggerID).sorted())
    }

    @Test func dismissedAndBroughtBack() throws {
        let den = Den(), plan = try den.plan()
        den.standard.setRows([plan], in: den.roomID)
        #expect(den.standard.count(in: den.roomID, role: .setup) == 1 && den.standard.count(in: den.roomID, role: .everyday) == 0)
        den.standard.dismiss(plan)
        #expect(den.rows == [.matchTemplate])
        den.standard.bringBack(plan)
        #expect(den.rows == [.lightsLeftOn, .matchTemplate])
        #expect(den.home.saves.isEmpty)
    }

    @Test func aNightLightStaysOn() throws {
        let den = Den()
        den.standard.change(den.roomID) { $0.lightRoles[Sample.fairy] = .nightLight }
        #expect(try den.plan().lights.map(\.id) == [Sample.reading, Sample.table])
    }

    @Test func nightsAreEachLightsOwn() throws {
        let den = Den()
        den.use {
            $0.late?.lights[Sample.table] = [5]
            $0.late?.nights[Sample.table] = 3
        }
        #expect(try den.plan().say.map(Self.plain).last == "The Reading Lamp was still on at 10:15 PM with no motion for 30 min on 2 of 7 nights, and the Table Lamp on 1 of 3.")
    }

    /// What starts with its motion can be changed, as with an occupancy sensor's, and what starts at a time can't.
    @Test func locks() throws {
        let den = Den(), room = try #require(den.home.room), home = try #require(den.home.homeAutomations())
        func locked(_ bedtimes: UsageBedtimes?) -> [String] { home.locking(in: room, StandardRoomChoices(), bedtimes: bedtimes).automations.filter(\.isLocked).map(\.id) }
        #expect(locked(UsageBedtimes()) == [Sample.dusk] && locked(nil).isEmpty)
        #expect(den.read()?.items.first { $0.id == Sample.lights }?.lock.isLocked == false)
    }

    @Test func aSilentSensorIsNamed() {
        #expect(Den(.silent).read()?.silentNotice == "Motion Sensor hasn’t detected any motion in 5 days of recording. Automations that start when there’s motion won’t run.")
    }

    @Test func aVisitGoesByTheTurnOffAfter() throws {
        var room = Sample.room(.found)
        #expect(StandardRoom.motionGap(room) == 10)
        room.automations[0].draft?.turnOffAfterMinutes = 25
        #expect(StandardRoom.motionGap(room) == 25 && RoomUseRequest(room, nil).motionGap == 25)
        room.automations[0].draft?.turnOffAfterMinutes = nil
        #expect(StandardRoom.motionGap(room) == RoomDayUse.Rule.motionGap)
    }

    /// Two motion sensors' recordings, read as a room's use is.
    private func read(_ second: (known: Bool, recorded: Bool)) async -> RoomDayUse {
        let now = Date(timeIntervalSince1970: 1_790_000_000), today = Int(now.timeIntervalSince1970) / UsageBlock.seconds
        let services = (0..<2).map { UsageServiceIdentity(service: "service-\($0)", accessory: "sensor-\($0)", roomName: "Den", accessoryName: "Motion \($0)", serviceName: "Motion \($0)", type: "motionSensor", kind: "motionSensor") }
        var directory = UsageDirectory()
        directory.update(with: second.known ? services : [services[0]])
        let blocks = (today - 160..<today).map { index in
            var block = UsageBlock(index: index)
            for service in services where service == services[0] || second.recorded {
                let id = UsageID.home(service.service), middle = block.start + 600
                block.rooms[id] = "den"
                block.pieces[id] = ["motion": [UsagePiece(start: block.start, end: middle, value: service == services[0] ? 1 : 0, changed: true),
                                               UsagePiece(start: middle, end: block.end, value: service == services[0] ? 0 : 1, changed: true)]]
            }
            return block
        }
        let snapshot = UsageSnapshot(directory: directory, history: UsageHistory(blocks))
        let library = UsageLibrary(keys: UsageKeys(services)) { _, _ in snapshot }
        return await library.roomUse(.init(sensors: ["sensor-0", "sensor-1"], lights: [], hasLightSensor: false, limit: 20, motionGap: 10), place: nil, now: now)
    }

    @Test func everySensorHasToBeRecorded() async {
        let both = await read((true, true))
        // One or the other always sees someone, so no visit starts or ends.
        #expect(both.days >= RoomDayUse.Rule.leastDays && both.last == nil && both.pauses?.moved == both.days && both.pauses?.gaps.isEmpty == true)
        for second in [(known: true, recorded: false), (known: false, recorded: true)] {
            let use = await read(second)
            #expect(use.days == 0 && use.last == nil && use.pauses == nil && use.late == nil)
        }
    }

    // MARK: No motion (M10)

    @Test func noMotionIsReadWrittenAndChecked() throws {
        let vocabulary = AutomationVocabulary(room: Sample.room(.found)), quiet = AutomationDraft.Condition.noMotion(sensorID: Sample.sensor)
        let draft = AutomationDraft(triggerID: "t", name: "Test", start: .time(Self.time(22, 15)), conditions: [quiet], steps: [.init(channelID: Sample.table, on: false)])
        let plan = AutomationMapping.plan(for: draft)
        #expect(plan.predicates == [.noMotion(id: Sample.sensor)])
        #expect(AutomationMapping.draft(from: plan, triggerID: "t").conditions == [quiet])
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(draft.conditions)) == draft.conditions)
        #expect(AutomationChecks.problems(draft, vocabulary, otherNames: []).isEmpty)
        #expect(AutomationBullets.all(draft, said: .start, vocabulary).first == "Only if there’s no motion")
        #expect(AutomationLabels.condition(quiet, vocabulary).0 == "No Motion")
        var gone = draft
        gone.conditions = [.noMotion(sensorID: Sample.lux)]
        #expect(!AutomationChecks.problems(gone, vocabulary, otherNames: []).isEmpty)
        // Those stored before it still read.
        let before: [AutomationDraft.Condition] = [.someoneHere(sensorID: "a"), .reading(sensorID: "b", above: false, value: 20), .between(Self.time(6), Self.time(22))]
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(before)) == before)
    }

    /// HomeKit makes these itself.
    private nonisolated final class Motion: HMCharacteristic, @unchecked Sendable {
        nonisolated(unsafe) static var id = UUID()
        override var uniqueIdentifier: UUID { Self.id }
        override var characteristicType: String { HMCharacteristicTypeMotionDetected }
    }

    @Test func readFromHomeKitAndWrittenBack() throws {
        let motion = try #require((Motion.self as NSObject.Type).init() as? HMCharacteristic), id = motion.uniqueIdentifier.uuidString
        let original = HMEventTrigger.predicateForEvaluatingTrigger(motion, relatedBy: .equalTo, toValue: 0)
        #expect(HomeKitStore.conditions(of: original, characteristics: [motion]) == [.noMotion(id: id)])
        let (written, ok) = HomeKitStore.predicate([.noMotion(id: id)], characteristics: [id: motion])
        #expect(ok)
        #expect(try HomeKitStore.canonical(#require(written)) == HomeKitStore.canonical(original))
        // While there is motion is something else, kept as it is.
        let moving = HMEventTrigger.predicateForEvaluatingTrigger(motion, relatedBy: .equalTo, toValue: 1)
        #expect(HomeKitStore.conditions(of: moving, characteristics: [motion]) != [.noMotion(id: id)])
    }

    // MARK: Off after the last motion (M12, M13)

    @Test func whatToPick() {
        #expect(QuietPicker.choices(10) == [10, 15, 30] && QuietPicker.choices(20) == [10, 15, 20, 30] && QuietPicker.choices(45) == [10, 15, 30, 45] && QuietPicker.choices(10, saved: 20) == [10, 15, 20, 30])
    }

    @Test func aUsualDay() {
        #expect(Sample.pauses.text(after: 10) == "On a usual day the room would go quiet for 10 min about 18 times, and count as in use for about 5.5 hours.")
        #expect(Sample.pauses.usual(after: 15)?.times == 13 && Sample.pauses.usual(after: 30)?.times == 7)
        var few = Sample.pauses
        few.days = 4
        #expect(few.text(after: 10) == nil)
        #expect(MotionPauses(days: 7).text(after: 10) == nil)
        #expect(MotionPauses(days: 7, moved: 7, motion: 7 * 1200).text(after: 10) == "On a usual day the room would go quiet for 10 min about once, and count as in use for about 20 minutes.")
        #expect(MotionPauses(days: 7, moved: 7, motion: 7 * 3600).text(after: 10)?.hasSuffix("about 1 hour.") == true)
    }
}

/// F30 (M5, M8, M13): what the motion sensor's record says.
struct MotionRoomUseTests {
    typealias Rule = RoomDayUse.Rule
    private static let calendar = RoomDayUseTests.calendar, now = RoomDayUseTests.now, known = RoomDayUseTests.start..<RoomDayUseTests.end
    private static func at(_ back: Int, _ hour: Double) -> Int { RoomDayUseTests.second(back, hour) }

    /// `moves`: when there was motion, in hours; `on`: when the lamp was.
    private static func use(_ days: ClosedRange<Int>, _ moves: [(Double, Double)], on: [Range<Int>] = [], gaps: [Range<Int>] = [], gap: Int = 10, more: [Range<Int>] = []) -> RoomDayUse {
        let recorded = UsageRanges.subtract(UsageRanges.union(gaps), from: known)
        let motion = UsageRanges.intersection(UsageRanges.union(days.flatMap { day in moves.map { at(day, $0.0)..<at(day, $0.1) } } + more), recorded)
        return RoomDayUse(motion: motion, recorded: recorded, gap: gap, lights: ["lamp": .init(on: UsageRanges.union(on), recorded: recorded)], now: now, calendar: calendar)
    }
    private static let second = 1.0 / 3600

    @Test func oneDetectionIsEnough() {
        let use = Self.use(1...10, [(6.5, 6.5 + 4 * Self.second), (21.5, 21.5 + 4 * Self.second)])
        #expect(use.days == 28 && use.first == 390 && use.last == 21 * 60 + 45)
        // As few days as a shared room needs.
        #expect(Self.use(1...4, [(6.5, 7)]).first == nil && Self.use(1...5, [(6.5, 7)]).first == 390)
    }

    @Test func visitsJoinOverShortGaps() {
        // One before 4 AM goes on past it: with a longer Turn Off After it's one visit, from the night before.
        let moves = [(3.9, 3.95), (4.1, 4.2), (9.0, 9.1)]
        #expect(Self.use(1...10, moves, gap: 5).first == 4 * 60)
        #expect(Self.use(1...10, moves, gap: 10).first == 9 * 60)
    }

    @Test func lateLights() {
        // Last motion 9:45 PM, so 10:15 PM.
        let moves = [(6.0, 7.0), (21.0, 21.75)]
        let use = Self.use(1...10, moves, on: [Self.at(2, 21)..<Self.at(2, 26), Self.at(5, 21)..<Self.at(5, 22.3), Self.at(7, 21)..<Self.at(7, 22)])
        #expect(use.last == 1305 && use.late?.minutes == 1335 && use.late?.nights == ["lamp": Rule.nights])
        #expect(use.late?.lights == ["lamp": [Self.at(2, 22.25), Self.at(5, 22.25)]])
        // Not with motion in the half hour before it, nor where that isn't known.
        let on = [Self.at(2, 21)..<Self.at(2, 26)]
        #expect(Self.use(1...10, moves, on: on, more: [Self.at(2, 22)..<Self.at(2, 22) + 4]).late?.lights.isEmpty == true)
        let unknown = Self.use(1...10, moves, on: on, gaps: [Self.at(2, 22)..<Self.at(2, 22.1)])
        #expect(unknown.late?.lights.isEmpty == true)
        // Longer ago than the last 14 nights.
        #expect(Self.use(1...10, moves, on: [Self.at(20, 21)..<Self.at(20, 26)]).late?.lights.isEmpty == true)
        // Rounded up to a quarter hour, past midnight too.
        #expect(Self.use(1...10, [(6.0, 7.0), (23.0, 23.75)], on: [Self.at(3, 23)..<Self.at(3, 25)]).late == .init(minutes: 1455, nights: ["lamp": 14], lights: ["lamp": [Self.at(3, 24.25)]]))
    }

    /// 10:15 PM by the clock on both sides of a change of it.
    @Test func overAClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Int { Int(try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))).timeIntervalSince1970) }
        // The clock changed on March 8.
        let known = try at(1, 0)..<at(14, 12)
        let motion = try (2...13).flatMap { [try at($0, 6)..<at($0, 7), try at($0, 21)..<at($0, 21, 45)] }
        let on = try [at(5, 21)..<at(5, 23), at(8, 21)..<at(8, 23), at(10, 21)..<at(10, 23)]
        let use = try RoomDayUse(motion: motion, recorded: [known], gap: 10, lights: ["lamp": .init(on: on, recorded: [known])],
                                 now: #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 14, hour: 12))), calendar: calendar)
        #expect(use.first == 360 && use.last == 1305)
        #expect(try use.late?.lights == ["lamp": [at(5, 22, 15), at(8, 22, 15), at(10, 22, 15)]])
    }

    @Test func noUsualLastMotion() {
        #expect(Self.use(1...3, [(21.0, 21.75)], on: [Self.at(2, 21)..<Self.at(2, 26)]).late == nil)
    }

    @Test func pausesOverTheRecordedDays() {
        // Every one of the 28 days: 1 hour, 12 minutes without, 1 hour, 2 hours without, 1 hour.
        let use = Self.use(1...28, [(8.0, 9.0), (9.2, 10.2), (12.2, 13.2)]), pauses = use.pauses
        #expect(pauses?.days == 28 && pauses?.moved == 28)
        #expect(pauses?.usual(after: 10)?.times == 3 && pauses?.usual(after: 10)?.hours == 3)
        #expect(pauses?.usual(after: 15)?.times == 2 && abs((pauses?.usual(after: 15)?.hours ?? 0) - 3.2) < 0.01)
        // Days without any motion count.
        #expect(Self.use(1...14, [(8.0, 9.0)]).pauses?.usual(after: 10)?.hours == 0.5)
    }
}
