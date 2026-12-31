import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F3c - Bedroom Template, Next Round: the rows and what they read (N10 to N16), against a made-up
/// home only.
@MainActor
struct BedroomNextRoundTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated static let motion = "bedroom-motion"
    nonisolated static let dim = AutomationDraft.Condition.reading(sensorID: "bedroom-lux", above: false, value: 12, orEqual: true)

    nonisolated static let hours = AutomationDraft.Condition.between(time(9), time(20))

    /// Its sensor reports motion and occupancy, and one made in the Home app turns the Floor Lamp on
    /// from motion at or below 12 lux, 9 AM to 8 PM. The Light Strip comes on at any light level.
    static func double(tagged: Bool = true, both: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        let den = Den(tagged: tagged) { drafts in
            drafts[0].steps.removeAll { $0.channelID == Sample.lamp }
            drafts.append(AutomationDraft(triggerID: "dim", name: "Dim Lights", start: .presence(sensorID: motion, detected: true), conditions: [hours, dim],
                                          steps: [.init(channelID: Sample.lamp, on: true, level: 30)]))
            change(&drafts)
        }
        addMotion(den, both: both)
        return den
    }

    static func addMotion(_ den: Den, both: Bool = true) {
        guard var room = den.home.room else { return }
        Sample.addMotion(to: &room, sameAccessory: both)
        den.home.room = room
        den.home.set(den.home.automations)
    }

    // MARK: At or below, at or above (N10)

    /// HomeKit makes these itself; its own class can be told apart only by its ID.
    private nonisolated final class Reading: HMCharacteristic, @unchecked Sendable {
        nonisolated(unsafe) static var id = UUID()
        override var uniqueIdentifier: UUID { Self.id }
    }

    @Test(arguments: [true, false], [true, false]) func readFromHomeKitAndWrittenBack(_ above: Bool, _ orEqual: Bool) throws {
        let characteristic = try #require((Reading.self as NSObject.Type).init() as? HMCharacteristic), id = characteristic.uniqueIdentifier.uuidString
        let relation: NSComparisonPredicate.Operator = orEqual ? (above ? .greaterThanOrEqualTo : .lessThanOrEqualTo) : above ? .greaterThan : .lessThan
        let original = HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: relation, toValue: 12)
        let read = HomeKitStore.conditions(of: original, characteristics: [characteristic])
        #expect(read == [.characteristic(id: id, above: above, value: 12, orEqual: orEqual)])
        // Something else in it saved: the condition goes back as it was.
        var draft = AutomationMapping.draft(from: TriggerPlan(name: "Dim", events: [.presence(characteristicID: "m", detected: true)], predicates: read), triggerID: "dim")
        #expect(draft.conditions == [.reading(sensorID: id, above: above, value: 12, orEqual: orEqual)])
        draft.name = "Dimmer"
        let (written, ok) = HomeKitStore.predicate(AutomationMapping.plan(for: draft).predicates, characteristics: [id: characteristic])
        #expect(ok)
        #expect(try HomeKitStore.canonical(#require(written)) == HomeKitStore.canonical(original))
    }

    @Test func inWords() throws {
        let room = Sample.room(), vocabulary = AutomationVocabulary(room: room)
        let name = try #require(vocabulary.sensor(Sample.lux)?.name)
        #expect(AutomationText.condition(Self.dim, vocabulary) == "\(name) reads at or below 12 lux")
        // The others read as they did, so the summaries stored for them are still theirs.
        #expect(AutomationText.condition(.reading(sensorID: Sample.lux, above: false, value: 12), vocabulary) == "\(name) reads below 12 lux")
        #expect(AutomationLabels.condition(Self.dim, vocabulary).0.hasSuffix("At or Below 12 lux"))
        #expect(AutomationLabels.readingState(above: true, value: 20, orEqual: true, .humidity) == "At or Above 20%")
    }

    @Test func storedBeforeItHadThis() throws {
        let old = #"{"reading":{"sensorID":"a","above":false,"value":30}}"#
        #expect(try JSONDecoder().decode(AutomationDraft.Condition.self, from: Data(old.utf8)) == .reading(sensorID: "a", above: false, value: 30))
        let all: [AutomationDraft.Condition] = [Self.dim, .between(Self.time(7), Self.time(9)), .dark(true), .anyoneHome(false), .days([1, 7]), .setInHome(index: 2, fingerprint: "x")]
        #expect(try JSONDecoder().decode([AutomationDraft.Condition].self, from: JSONEncoder().encode(all)) == all)
    }

    @Test func readingsThatHoldTogetherSave() {
        let vocabulary = AutomationVocabulary(room: Sample.room())
        func problems(_ conditions: [AutomationDraft.Condition]) -> [String] {
            AutomationChecks.problems(AutomationDraft(name: "Dim", start: .presence(sensorID: Sample.sensor, detected: true), conditions: conditions, steps: [.init(channelID: Sample.lamp, on: true)]), vocabulary)
        }
        #expect(problems([Self.dim, .reading(sensorID: Sample.lux, above: true, value: 2, orEqual: true), .reading(sensorID: "bedroom-temperature", above: true, value: 18)]).isEmpty)
        #expect(!problems([Self.dim, .reading(sensorID: Sample.lux, above: false, value: 5)]).isEmpty)
    }

    // MARK: Motion of a sensor that reports occupancy (N11, N12)

    /// The two automations that did the same: with the one from motion at or below 12 lux read for what
    /// it is, no second one for the dark is offered.
    @Test func noDouble() throws {
        let den = Self.double(), room = try #require(den.read())
        #expect(room.isOccupied(.presence(sensorID: Self.motion, detected: true)) == true)
        #expect(room.items.first { $0.id == "dim" }?.lock == .unlocked)
        #expect(!den.has(.darkLights))
        #expect(room.sensorID == Sample.sensor)
        // Suggest Changes' reading of the locks agrees.
        #expect(den.home.homeAutomations()?.locking(in: room.room, StandardRoomChoices(), bedtimes: den.bedtimes).automations.first { $0.id == "dim" }?.isLocked == false)
    }

    @Test func motionAloneStays() throws {
        for den in [Self.double(both: false), Self.double(tagged: false)] {
            let room = try #require(den.read())
            #expect(room.isOccupied(.presence(sensorID: Self.motion, detected: true)) == nil)
            #expect(room.items.first { $0.id == "dim" }?.lock == .locked)
        }
        #expect(Self.double(both: false).has(.darkLights))
    }

    @Test func moveIntoTheOneForTheDark() async throws {
        let den = Self.double(), before = den.readings
        let plan = try den.plan(.moveLights("dim"))
        #expect(plan.title == "Move Light Strip to Turn On Lights When Dark")
        // The Light Strip came on from 6:30 AM. The + writes right away, so the closed row says so too.
        let lost = "\(SuggestionText.time(Self.time(6, 30))) to \(SuggestionText.time(Self.time(9)))"
        #expect(plan.closed == "Light Strip at 50%, out of Room Occupied, no longer \(lost)")
        #expect(plan.say.last?.hasSuffix("Light Strip no longer comes on from \(lost).") == true)
        #expect(plan.notes.contains("Dim Lights keeps its start: motion, not occupancy."))
        #expect(plan.changes.map(\.id) == ["dim", Sample.occupied])
        await den.add(plan)
        let dim = try #require(den.home["dim"]?.draft)
        #expect(dim.steps == [.init(channelID: Sample.lamp, on: true, level: 30), .init(channelID: Sample.strip, on: true, level: 50)])
        #expect(dim.start == .presence(sensorID: Self.motion, detected: true))
        #expect(dim.conditions == [Self.hours, Self.dim])
        #expect(den.home[Sample.occupied]?.draft.steps.map(\.channelID) == [Sample.purifier])
        #expect(!den.has(.moveLights("dim")))
        #expect(!den.has(.darkLights))
        await den.undo()
        #expect(den.readings == before)
        #expect(den.has(.moveLights("dim")))
    }

    @Test func aRefusedMovePutsBack() async throws {
        let den = Self.double(), before = den.readings
        den.home.refuses = "change its actions"
        den.home.refusesOn = 2
        await den.make(try den.plan(.moveLights("dim")))
        #expect(den.readings == before)
    }

    /// Never out of one that can't be read for certain, is locked or paused, doesn't run at
    /// all the hours of the other one, starts from another sensor, or sets the light differently; nor into one that can't be changed.
    @Test(arguments: 0..<12) func whatIsntMoved(_ reason: Int) throws {
        let den = Self.double {
            switch reason {
            case 0: $0[0].conditions.append(.setInHome(index: 0, fingerprint: "x"))
            case 3: $0[0].conditions = [.between(Self.time(7), Self.time(9))]; $0[4].conditions = [.between(Self.time(18), Self.time(20)), Self.dim]
            case 4: $0[4].steps.append(.init(channelID: Sample.strip, on: true, level: 10))
            case 5: $0[4].conditions.append(.setInHome(index: 1, fingerprint: "x"))
            case 6: $0[0].turnOffAfterMinutes = 10
            // Hours the light would come on that it didn't: some, a minute, or at night.
            case 7: $0[0].conditions = [.between(Self.time(7), Self.time(19))]
            case 8: $0[4].conditions = [Self.dim]
            case 9: $0[0].conditions = [.between(Self.time(9, 1), Self.time(20))]
            // Turned off by the other one, it would be out of the only one that turns it on.
            case 10:
                $0[0].steps = [.init(channelID: Sample.strip, on: true)]
                $0[4].steps.append(.init(channelID: Sample.strip, on: false))
            case 11: $0[4].start = .presence(sensorID: "bedroom-other", detected: true)
            default: break
            }
        }
        if reason == 11 { den.home.room?.sensors.append(SensorReading(id: "bedroom-other", kind: .occupancy, value: 0, sensorName: "Closet Sensor", updated: .now, accessoryID: "closet")) }
        if reason == 1 { den.standard.setLocked(true, Sample.occupied, in: den.roomID) }
        if reason == 2 { den.standard.setLocked(true, "dim", in: den.roomID) }
        #expect(!den.rows.contains { if case .moveLights = $0.row { true } else { false } })
        #expect(!den.has(.darkLights))
    }

    /// One that runs at any hour gives its light to one at any hour; else what the light loses is said.
    @Test func theHoursItLoses() throws {
        #expect(SuggestionHours.stretches(SuggestionHours(from: Self.time(20), to: Self.time(9)).minutes) == [SuggestionHours(from: Self.time(20), to: Self.time(9))])
        #expect(SuggestionHours.stretches([]).isEmpty)
        #expect(SuggestionHours.stretches(SuggestionHours(from: Self.time(6), to: Self.time(22)).minutes.subtracting(SuggestionHours(from: Self.time(9), to: Self.time(20)).minutes))
            == [SuggestionHours(from: Self.time(6), to: Self.time(9)), SuggestionHours(from: Self.time(20), to: Self.time(22))])
        let always = Self.double { $0[0].conditions = []; $0[4].conditions = [Self.dim] }
        #expect(try always.plan(.moveLights("dim")).closed == "Light Strip at 50%, out of Room Occupied")
        let any = Self.double { $0[0].conditions = [] }
        #expect(try any.plan(.moveLights("dim")).closed == "Light Strip at 50%, out of Room Occupied, no longer \(SuggestionText.time(Self.time(20))) to \(SuggestionText.time(Self.time(9)))")
    }

    /// One left as it is says why, beside another whose light moves.
    @Test func whyOneStays() throws {
        let den = Self.double {
            $0.append(AutomationDraft(triggerID: "glow", name: "Glow", start: .presence(sensorID: Sample.sensor, detected: true), conditions: [.between(Self.time(10), Self.time(12))],
                                      steps: [.init(channelID: Sample.glow, on: true, level: 10)]))
            $0.append(AutomationDraft(triggerID: "closet", name: "Closet", start: .presence(sensorID: "bedroom-other", detected: true), conditions: [Self.hours],
                                      steps: [.init(channelID: Sample.ceiling, on: true, level: 10)]))
        }
        den.home.room?.sensors.append(SensorReading(id: "bedroom-other", kind: .occupancy, value: 0, sensorName: "Closet Sensor", updated: .now, accessoryID: "closet"))
        let plan = try den.plan(.moveLights("dim"))
        #expect(plan.changes.map(\.id) == ["dim", Sample.occupied])
        #expect(Set(plan.kept.map(\.why)) == ["Left as it is, because Dim Lights also runs at other hours.", "Left as it is, because another sensor starts it."])
    }

    @Test func aMoveLeftOutOrDismissed() async throws {
        let den = Self.double(), row = StandardRow.moveLights("dim")
        #expect(try !den.plan(row, StandardTweak(lights: [Sample.strip + "-device": false, Sample.strip: false])).isReady)
        den.standard.dismiss(try den.plan(row))
        #expect(!den.has(row))
        let dismissed = try #require(den.read()?.dismissedRows().first { $0.row == row })
        den.standard.bringBack(dismissed)
        #expect(den.has(row))
    }

    /// Made in the Home app, it moves to a scene first (T11).
    @Test func aHomeMadeOneMovesFirst() {
        let den = Self.double()
        den.home.homeMade = ["dim"]
        #expect(den.has(.convert("dim")))
        #expect(!den.has(.moveLights("dim")))
    }

    // MARK: A condition this app can't read (N13)

    @Test func saysWhatItCantRead() {
        #expect(AutomationText.unreadCondition(AutomationDraft(name: "", start: .time(Self.time(7)), conditions: [.setInHome(index: 0, fingerprint: "x")])) == "Only if something this app can’t read.")
        #expect(AutomationText.unreadCondition(AutomationDraft(name: "", start: .time(Self.time(7)), conditions: [.dark(true)])) == nil)
        #expect(AutomationText.unreadCondition(nil) == nil)
        // In a popover's rows as well.
        let room = Sample.room()
        func automation(_ conditions: [AutomationDraft.Condition]) -> RoomAutomation {
            SampleHomeStore.automation(AutomationDraft(triggerID: "a", name: "A", start: .power(channelID: Sample.lamp, on: true), conditions: conditions, steps: [.init(channelID: Sample.strip, on: true)]),
                                       enabled: true, in: AutomationVocabulary(room: room))
        }
        #expect(DeviceAutomations.lines("At 7", automation([.setInHome(index: 0, fingerprint: "x")])) == ["At 7", "Only if something this app can’t read."])
        #expect(DeviceAutomations.lines(nil, automation([.setInHome(index: 0, fingerprint: "x")])) == ["Only if something this app can’t read."])
        #expect(DeviceAutomations.lines("At 7", automation([.dark(true)])) == ["At 7"])
    }

    // MARK: Vacant (N11, N14)

    @Test func joiningKeepsTheStart() async throws {
        let den = Self.double { $0[2].start = .presence(sensorID: Self.motion, detected: false) }, before = den.readings
        let plan = try den.plan(.oneVacant)
        #expect(plan.changes.map(\.id) == [Sample.vacant, Sample.lampOff])
        #expect(plan.notes.contains("Room Vacant keeps its start: occupancy, not motion."))
        await den.make(plan)
        #expect(den.home[Sample.vacant]?.draft.start == .presence(sensorID: Sample.sensor, detected: false))
        await den.undo()
        #expect(den.readings == before)
        // Two that start alike say nothing.
        #expect(try Den().plan(.oneVacant).notes.count == 1)
    }

    @Test func startTheDayMovesIt() throws {
        let den = Self.double { $0[4].conditions = [.between(Self.time(6), Self.time(20)), Self.dim] }
        den.addScene("up", "Good Morning", [], kind: .wakeUp)
        den.usualMorning = BedroomMorning(sceneID: "up", time: Self.time(7, 40), days: 12)
        #expect(try den.plan(.startDay).changes.contains { $0.id == "dim" })
    }

    /// The Purifier is on Auto when the room is empty, whether or not something turns it down.
    @Test func everyPurifierOnAuto() async throws {
        let auto = AutomationDraft.Step(channelID: Sample.purifier, on: true, mode: .auto)
        let den = Den { drafts in
            drafts[0].steps.removeAll { $0.channelID == Sample.purifier }
            drafts.removeAll { $0.triggerID == Sample.vacant || $0.triggerID == Sample.lampOff }
        }
        #expect(try den.plan(.oneVacant).new?.steps.contains(auto) == true)
        #expect(try den.plan(.oneVacant).title == "Add Vacant")
        // Left out, it stays out, and isn't asked about right away again.
        let without = try den.plan(.oneVacant, StandardTweak(lights: [Sample.purifier: false]))
        #expect(without.new?.steps.contains { $0.channelID == Sample.purifier } == false)
        await den.make(without)
        #expect(!den.has(.oneVacant))
        await den.undo()
        #expect(try den.plan(.oneVacant).new?.steps.contains(auto) == true)

        let joined = Den { drafts in
            drafts[0].steps.removeAll { $0.channelID == Sample.purifier }
            drafts[1].steps.removeAll { $0.channelID == Sample.purifier }
        }
        #expect(try joined.plan(.oneVacant).changes.first?.draft.steps.contains(auto) == true)
        // One without Auto isn't in it.
        joined.home.room?.air[1].channels[0].purifier = PurifierState(mode: nil)
        #expect(try joined.plan(.oneVacant).changes.first?.draft.steps.contains { $0.channelID == Sample.purifier } == false)
    }

    // MARK: Set the Purifier to Auto (N15)

    /// Only one vacant, so that row isn't in the way.
    private static func alone(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        Den {
            $0[1].steps += [Sample.lamp, Sample.humidifier, Sample.glow].map { .init(channelID: $0, on: false) }
            $0.remove(at: 2)
            change(&$0)
        }
    }

    @Test func setThePurifierToAuto() async throws {
        #expect(!Den().has(.purifierAuto))
        let den = Self.alone(), before = den.readings, plan = try den.plan(.purifierAuto)
        #expect(plan.title == "Set the Purifier to Auto")
        #expect(plan.closed == "Now 60%, in Room Vacant")
        await den.add(plan)
        #expect(den.home[Sample.vacant]?.draft.steps.last { $0.channelID == Sample.purifier } == .init(channelID: Sample.purifier, on: true, mode: .auto))
        #expect(den.home[Sample.vacant]?.draft.steps.count == 7)
        #expect(!den.has(.purifierAuto))
        await den.undo()
        #expect(den.readings == before)
        den.standard.dismiss(try den.plan(.purifierAuto))
        #expect(!den.has(.purifierAuto))
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .purifierAuto }))
        #expect(den.has(.purifierAuto))
    }

    @Test func whichPurifiersStay() {
        let locked = Self.alone()
        locked.standard.setLocked(true, Sample.vacant, in: locked.roomID)
        #expect(!locked.has(.purifierAuto))
        let paused = Self.alone()
        paused.home.edit(Sample.vacant) { $0.isEnabled = false }
        #expect(!paused.has(.purifierAuto))
        let home = Self.alone()
        home.home.homeMade = [Sample.vacant]
        #expect(home.has(.convert(Sample.vacant)))
        #expect(!home.has(.purifierAuto))
        let plain = Self.alone()
        plain.home.room?.air[1].channels[0].purifier = PurifierState(mode: nil)
        #expect(!plain.has(.purifierAuto))
        #expect(!Self.alone { $0[1].steps.removeAll { $0.channelID == Sample.purifier }; $0[1].steps.append(.init(channelID: Sample.purifier, on: false)) }.has(.purifierAuto))
    }

    // MARK: Other rooms (N16)

    /// At 5b593b3 a condition at or below was one this app couldn't read, and an automation with it was
    /// left alone. Without a bedtime it still is, and Suggest Changes is told the same.
    @Test func atOrBelowChangesNothingElsewhere() throws {
        func den(tagged: Bool = false, _ condition: AutomationDraft.Condition) -> Den {
            Den(tagged: tagged) { $0[0].conditions = [Self.hours, condition] }
        }
        let unread = AutomationDraft.Condition.setInHome(index: 0, fingerprint: "x"), now = den(Self.dim), before = den(unread)
        func row(_ den: Den) throws -> StandardPlan { try #require(den.rows.first { $0.row == .lightsOn }) }
        #expect(try row(now).kept == [.init(id: Sample.occupied, name: "Room Occupied", why: "Left as it is, because it has other conditions.")])
        #expect(try row(now).changes.isEmpty && row(now).new?.steps.isEmpty == true)
        #expect(now.rows.map(\.row) == before.rows.map(\.row))
        #expect(now.rows.map(\.kept) == before.rows.map(\.kept))
        #expect(now.rows.map(\.changes) == before.rows.map(\.changes))
        #expect(now.rows.map(\.new) == before.rows.map(\.new))
        #expect(now.rows.map(\.say) == before.rows.map(\.say) && now.rows.map(\.notes) == before.rows.map(\.notes))

        func told(_ den: Den) throws -> String {
            let room = try #require(den.home.room), light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.id == Sample.strip })
            let home = try #require(den.home.homeAutomations()).locking(in: room, StandardRoomChoices(), bedtimes: den.bedtimes)
            let history = SuggestionDen.history(on: [light.id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
            return SuggestionFacts.make(light, use: try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0))), in: room, home: home).text
        }
        #expect(try told(now) == told(before) && told(now).contains("a condition set in the Home app holds"))
        #expect(try told(den(tagged: true, Self.dim)) == told(den(tagged: true, unread)))
    }

    /// Without a bedtime none of this is there: the same rows as with its motion sensor somewhere else.
    @Test func otherRoomsGiveWhatTheyDid() throws {
        let rows = Self.double(tagged: false).rows, before = Self.double(tagged: false, both: false).rows
        #expect(!rows.isEmpty)
        #expect(rows.map(\.row) == before.map(\.row))
        #expect(rows.map(\.changes) == before.map(\.changes))
        #expect(rows.map(\.new) == before.map(\.new))
        #expect(!rows.contains { $0.row.isBedrooms })
        let choices = try JSONDecoder().decode(StandardRoomChoices.self, from: Data(#"{"dismissedDay":430}"#.utf8))
        #expect(choices.dismissedDay == 430 && choices.leftAlone.isEmpty && !choices.dismissedBedtime)
    }
}
