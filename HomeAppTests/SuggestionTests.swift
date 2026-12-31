import Foundation
import FoundationModels
import Testing
@testable import HomeApp

extension String {
    /// With plain spaces: a formatted time has a narrow one before AM and PM.
    var plain: String { replacing("\u{202f}", with: " ") }
}

/// A made-up den for Suggest Changes (P4, S18), shaped like the baseline: a Shelf Light no
/// automation sets, and Empty Den, which turns the Floor Lamp off when the room empties, but only
/// from 8 AM to 9 PM.
enum SuggestionDen {
    static let shelf = "shelf", lamp = "lamp", purifier = "purifier", sensor = "occupancy", roomID = "den"

    static func calendar(_ zone: String = "America/Chicago") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 5, in calendar: Calendar = calendar()) -> Int {
        Int(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!.timeIntervalSince1970)
    }

    static func light(_ id: String, _ name: String, level: Int? = 60) -> Device {
        Device(id: id + "-device", name: name, kind: .light, reachable: true, unreachableSince: nil,
               channels: [Channel(id: id, name: name, isOn: false, level: level)])
    }

    static func room(sensor kind: SensorReading.Kind = .occupancy) -> RoomSnapshot {
        RoomSnapshot(id: roomID, name: "Den",
                     sensors: [SensorReading(id: sensor, kind: kind, value: 0, sensorName: "Den Sensor", updated: .now)], scenes: [],
                     lights: [light(shelf, "Shelf Light"), light(lamp, "Floor Lamp"), light("spot", "Spot", level: nil)],
                     air: [Device(id: "purifier-device", name: "Den Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                                  channels: [Channel(id: purifier, name: "Den Purifier", isOn: false, level: 25)])],
                     media: [], automations: [])
    }

    static let emptyDen = AutomationDraft(triggerID: "empty", name: "Empty Den", start: .presence(sensorID: sensor, detected: false),
                                          conditions: [.between(TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 21, minute: 0))],
                                          steps: [.init(channelID: lamp, on: false), .init(channelID: purifier, on: true, level: 100)])

    static func automation(_ draft: AutomationDraft, on: Bool = true, hasStart: Bool = true, form: BreakForm = .one) -> HomeAutomations.Automation {
        var sensors: Set<String> = []
        if case .presence(let id, _, _) = draft.start { sensors = [id] }
        return .init(id: draft.triggerID ?? draft.name, name: draft.name, isEnabled: on, draft: draft, sensorIDs: sensors, hasStart: hasStart, form: form)
    }

    static func home(_ automations: [HomeAutomations.Automation] = [automation(emptyDen)], scenes: [HomeAutomations.Scene] = [
        .init(id: "leaving", name: "Leaving", steps: [.init(channelID: lamp, on: false)]),
        .init(id: "movie", name: "Movie", steps: [.init(channelID: shelf, on: true, level: 20)], runBy: ["empty"]),
        .init(id: "vacuum", name: "Vacuum", steps: [.init(channelID: "elsewhere", on: true)]),
    ], room: RoomSnapshot = room()) -> HomeAutomations {
        HomeAutomations(automations: automations, scenes: scenes, vocabulary: .home(around: room, rooms: []))
    }

    /// Usage with everything in `recorded` known: the lights on in their ranges, the room in use in `occupied`.
    static func history(on: [String: [Range<Int>]], occupied: [Range<Int>], recorded: [Range<Int>], level: Double = 60) -> UsageHistory {
        var blocks = UsageBlocks()
        func add(_ id: String, _ what: String, _ ranges: [Range<Int>]) {
            for known in recorded {
                let ons = UsageRanges.intersection(UsageRanges.union(ranges), [known])
                let edges = Set([known.lowerBound, known.upperBound] + ons.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
                for (from, to) in zip(edges, edges.dropFirst()) {
                    blocks.append(UsageID.home(id), what, from: from, to: to, value: ons.contains { $0.contains(from) } ? 1 : 0,
                                  changed: from != known.lowerBound, app: nil)
                }
                for index in UsageBlock.index(at: known.lowerBound)...UsageBlock.index(at: known.upperBound - 1) {
                    blocks.setRoom(UsageID.home(roomID), of: UsageID.home(id), at: index * UsageBlock.seconds)
                }
            }
        }
        for (id, ranges) in on {
            add(id, "power", ranges)
            for known in recorded {
                blocks.append(UsageID.home(id), "brightness", from: known.lowerBound, to: known.upperBound, value: level, changed: false, app: nil)
            }
        }
        add(sensor, "occupancy", occupied)
        return UsageHistory(Array(blocks.loaded.values))
    }

    static func use(_ id: String, _ history: UsageHistory, now: Int, _ calendar: Calendar = calendar()) -> SuggestionUse? {
        SuggestionUse.make([UsageID.home(id)], history: history, now: Date(timeIntervalSince1970: TimeInterval(now)), lastSeen: nil, calendar: calendar)
    }

    /// Two days recorded, 4 and 5 May. The Shelf Light is on the whole time; the Floor Lamp from
    /// 6:30 AM to 10 AM on both. The room is in use to 7:50 AM, from noon to 1 PM, and from 5 PM on.
    static let recorded = [at(4, 0)..<at(6, 0)]
    static let days = history(
        on: [shelf: recorded, lamp: [at(4, 6, 30)..<at(4, 10), at(5, 6, 30)..<at(5, 10)], "spot": [at(4, 12, 30)..<at(4, 14)]],
        occupied: [at(4, 0)..<at(4, 7, 50), at(4, 12)..<at(4, 13), at(4, 17)..<at(5, 7, 50), at(5, 12)..<at(5, 13), at(5, 17)..<at(6, 0)],
        recorded: recorded)

    static func facts(_ id: String = shelf, home: HomeAutomations = home(), room: RoomSnapshot = room()) throws -> SuggestionFacts {
        let light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.id == id })
        return .make(light, use: try #require(use(id, days, now: at(6, 0))), in: room, home: home)
    }

    /// A home with far more than the model on the device can read: 60 automations from the room's
    /// sensor and 40 scenes, each setting ten devices, and one of each for the Shelf Light, last.
    static func big() -> HomeAutomations {
        let steps = (0..<10).map { AutomationDraft.Step(channelID: "device\($0)", on: true, level: 40 + $0) } + [.init(channelID: lamp, on: false)]
        func routine(_ id: String, _ name: String, _ steps: [AutomationDraft.Step]) -> HomeAutomations.Automation {
            automation(.init(triggerID: id, name: name, start: .presence(sensorID: sensor, detected: false), steps: steps))
        }
        return home((0..<60).map { routine("r\($0)", "Den Routine \($0)", steps) } + [routine("off", "Shelf Off", steps + [.init(channelID: shelf, on: false)])],
                    scenes: (0..<40).map { .init(id: "s\($0)", name: "Den Scene \($0)", steps: steps) }
                        + [.init(id: "own", name: "Shelf Scene", steps: [.init(channelID: shelf, on: true)])])
    }

    static func json(_ changes: [[String: Any]], reason: String = "Because.") throws -> String {
        try answer([(reason, changes)])
    }

    static func answer(_ items: [(String, [[String: Any]])]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["suggestions": items.map { ["reason": $0.0, "changes": $0.1] }]), as: UTF8.self)
    }

    static func plan(_ changes: [SuggestionChange], _ facts: SuggestionFacts) -> SuggestionPlan { .init(changes: changes, facts: [facts]) }

    /// Automations HomeKit gave no start for, about nothing here.
    static func unreadable(_ count: Int) -> [HomeAutomations.Automation] {
        (0..<count).map { n in
            automation(.init(triggerID: "lost\(n)", name: "Lost Routine \(n)", start: .unknown(""), steps: [.init(channelID: "elsewhere", on: true)]), hasStart: false)
        }
    }

    static func frontDoor(locked: Bool) -> HomeAutomations.Securing { .init(name: "Front Door", kind: .lock, isSecured: locked) }

    static func hours(_ from: Int, _ to: Int) -> SuggestionHours {
        SuggestionHours(from: TimeOfDay(hour: from, minute: 0), to: TimeOfDay(hour: to % 24, minute: 0))
    }
}

/// P4 - Suggest Changes: what code finds, before the model is asked (S4 to S6, S18).
@MainActor
struct SuggestionFactsTests {
    private typealias Den = SuggestionDen

    @Test func theBaselineRoomShowsBothCauses() throws {
        // No automation sets the Shelf Light: Empty Den is there because the room's sensor starts it.
        let shelf = try Den.facts()
        #expect(shelf.automations.map(\.name) == ["Empty Den"] && shelf.automations[0].startedByRoom)
        #expect(shelf.step(shelf.automations[0].draft.steps) == nil)
        #expect(shelf.text.contains("It doesn't set Shelf Light."))
        // 4 h 10 min after 7:50, and 4 h from 1 PM, on both days, all left on.
        #expect(shelf.use.empty.total == 2 * (4 * 3600 + 600 + 4 * 3600) && shelf.use.empty.night == 0)
        #expect(shelf.use.stretches.count == 4 && shelf.use.stretches.allSatisfy { $0.began == .leftOn })
        #expect(shelf.use.level == 60)

        // The Floor Lamp is set by it, but both mornings the room emptied 10 minutes before its hours.
        let lamp = try Den.facts(Den.lamp)
        #expect(lamp.automations[0].counts == .init(inside: 2, outside: 2, justBefore: 2))
        #expect(lamp.use.stretches.map(\.range.count) == [130 * 60, 130 * 60])
        #expect(lamp.text.contains("2 times, the light was on in the empty room from the 15 minutes before its hours start."))
    }

    @Test func timeThatWasntRecordedIsLeftOutAndSaid() throws {
        // Off the record from 9 AM to 11 AM: on and empty on both sides of it, but not in it.
        let known = [Den.at(5, 0)..<Den.at(5, 9), Den.at(5, 11)..<Den.at(6, 6)]
        let history = Den.history(on: [Den.shelf: [Den.at(5, 7)..<Den.at(5, 12)]], occupied: [Den.at(5, 0)..<Den.at(5, 8)], recorded: known)
        let use = try #require(Den.use(Den.shelf, history, now: Den.at(6, 6)))
        #expect(use.recorded == 28 * 3600 && use.isLongEnough)
        #expect(use.missing == use.window.count - 28 * 3600)
        #expect(use.on.total == 3 * 3600 && use.empty.total == 2 * 3600)
        // The part after the gap: nothing says how it began.
        #expect(use.stretches.map(\.began) == [.leftOn, .unknown])
        #expect(use.emptied == [Den.at(5, 8)])
        let facts = SuggestionFacts.make(try #require(SuggestionLight.all(in: Den.room(), choices: RoomChoices()).first), use: use, in: Den.room(), home: Den.home())
        #expect(facts.text.contains("28 h recorded") && facts.text.contains("wasn't recorded"))
    }

    @Test func aLightTurnedOnInTheEmptyRoomWasntLeftOn() throws {
        let history = Den.history(on: [Den.shelf: [Den.at(5, 14)..<Den.at(5, 15)]], occupied: [Den.at(5, 0)..<Den.at(5, 8)], recorded: Den.recorded)
        #expect(try #require(Den.use(Den.shelf, history, now: Den.at(6, 0))).stretches.map(\.began) == [.turnedOn])
    }

    @Test func dayAndNightSplitAtSixAndTen() throws {
        let history = Den.history(on: [Den.shelf: [Den.at(4, 21)..<Den.at(5, 7)]], occupied: [], recorded: Den.recorded)
        let use = try #require(Den.use(Den.shelf, history, now: Den.at(6, 0)))
        #expect(use.empty.day == 2 * 3600 && use.empty.night == 8 * 3600)
        #expect(use.hours[21] == 3600 && use.hours[3] == 3600 && use.hours[7] == 0)
    }

    /// The clocks go forward on 8 March 2026 and back on 1 November: the day has 23 and 25 hours,
    /// and what the clock shows still decides day or night.
    @Test(arguments: [(3, 8, 7, 0), (11, 1, 9, 2)]) func aDayTheClocksChange(month: Int, day: Int, night: Int, one: Int) throws {
        let from = Den.at(day - 1, 22, month: month), to = Den.at(day, 8, month: month)
        let history = Den.history(on: [Den.shelf: [from..<to]], occupied: [], recorded: [Den.at(day - 1, 0, month: month)..<Den.at(day + 1, 0, month: month)])
        let use = try #require(Den.use(Den.shelf, history, now: Den.at(day + 1, 0, month: month)))
        #expect(use.empty.night == night * 3600 && use.empty.day == 2 * 3600)
        #expect(use.hours[month == 3 ? 2 : 1] == one * 3600)
    }

    @Test func aHalfHourTimeZoneCountsByItsOwnClock() throws {
        let calendar = Den.calendar("Asia/Kolkata")
        let on = Den.at(5, 21, 45, in: calendar)..<Den.at(5, 22, 20, in: calendar)
        let history = Den.history(on: [Den.shelf: [on]], occupied: [], recorded: [Den.at(4, 0, in: calendar)..<Den.at(6, 0, in: calendar)])
        let use = try #require(Den.use(Den.shelf, history, now: Den.at(6, 0, in: calendar), calendar))
        #expect(use.empty.day == 15 * 60 && use.empty.night == 20 * 60)
    }

    @Test func hoursThatCrossMidnightAndDaysCount() throws {
        var draft = Den.emptyDen
        draft.conditions = [.between(TimeOfDay(hour: 22, minute: 0), TimeOfDay(hour: 8, minute: 0))]
        let use = try #require(Den.use(Den.lamp, Den.days, now: Den.at(6, 0)))
        // Emptied at 7:50 and 1 PM on both days.
        #expect(SuggestionFacts.counts(draft, use) == .init(inside: 2, outside: 2, justBefore: 0))
        // 4 May 2026 is a Monday.
        draft.conditions.append(.days([2]))
        #expect(SuggestionFacts.counts(draft, use) == .init(inside: 1, outside: 1, otherDays: 2, justBefore: 0))
        draft.conditions = []
        #expect(SuggestionFacts.counts(draft, use) == .init(inside: 4, outside: 0, justBefore: nil))
        draft.conditions = [.dark(true)]
        #expect(SuggestionFacts.counts(draft, use) == nil)
    }

    @Test func anAutomationWithoutAStartIsListedOnlyWhenItSetsTheLight() throws {
        var broken = Den.emptyDen
        broken.triggerID = "broken"
        broken.name = "Old Den"
        broken.start = .unknown("nothing HomeKit reports")
        broken.steps = []
        var other = Den.emptyDen
        other.triggerID = "other"
        other.name = "Hall Light"
        other.start = .time(TimeOfDay(hour: 9, minute: 0))
        other.steps = [.init(channelID: "elsewhere", on: true)]
        let facts = try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(broken, hasStart: false), Den.automation(other)]))
        // Only counted; one that has nothing to do with the light or its room isn't there at all.
        #expect(facts.automations.map(\.name) == ["Empty Den"] && facts.unread.map(\.name) == ["Old Den"])
        #expect(facts.text.contains("1 other automation in the home couldn't be read in full.") && !facts.text.contains("Old Den"))
        broken.steps = [.init(channelID: Den.shelf, on: false)]
        let own = try Den.facts(home: Den.home([Den.automation(broken, hasStart: false)]))
        #expect(own.automations.map(\.name) == ["Old Den"] && own.text.contains("\"Old Den\" (on). Couldn't be read") && !own.text.contains("in the home couldn't be read"))
        #expect(own.cause.unreadOffs == ["Old Den"] && own.cause.offs.isEmpty)
    }

    /// People arriving or leaving start it: it's read, and says so rather than naming a start.
    @Test func aStartThisAppCantShowIsSaid() throws {
        var leaving = Den.emptyDen
        leaving.start = .unknown("nothing HomeKit reports")
        leaving.steps = [.init(channelID: Den.shelf, on: false)]
        leaving.unsupported = ["people leaving"]
        var automation = Den.automation(leaving, on: false)
        automation.otherStarts = ["people arriving or leaving"]
        let facts = try Den.facts(home: Den.home([automation]))
        #expect(facts.text.contains("(off). Started by people arriving or leaving, which this app can't show in full. Only if it's between 08:00 and 21:00. Do: Shelf Light off."))
        // Nor is it ever suggested for turning on (W2a, G29).
        #expect(!facts.text.contains("nothing HomeKit reports") && !facts.text.contains("no start"))
        #expect(try SuggestionReader.read(Den.json([["kind": "turnOnAutomation", "automation": "Empty Den"]]), facts).proposals.isEmpty)
    }

    /// Several starts are each named, those this app can't show too (m9).
    @Test func severalStartsAreEachSaid() throws {
        var draft = Den.emptyDen
        draft.start = .unknown("one of several things happens")
        draft.unsupported = ["more than one start"]
        var automation = Den.automation(draft)
        automation.sensorIDs = [Den.sensor]
        automation.starts = [Den.emptyDen.start, .time(TimeOfDay(hour: 20, minute: 0))]
        automation.otherStarts = ["a location"]
        let text = try Den.facts(home: Den.home([automation])).text
        #expect(text.contains("Starts when any one of these happens: Den Sensor detects no one; it's 20:00; a location, which this app can't show in full."))
        #expect(text.contains("It starts from this room's sensor.") && !text.contains("more than one start"))
    }

    /// M1: every condition is said, one this app can't read included, and what Home keeps it to.
    @Test func everyConditionIsSaid() throws {
        var draft = Den.emptyDen
        draft.conditions += [.days([1, 7]), .anyoneHome(true), .dark(false), .setInHome(index: 0, fingerprint: "x"),
                             .reading(sensorID: "lux", above: false, value: 30)]
        draft.turnOffAfterMinutes = 10
        var automation = Den.automation(draft)
        automation.limits = ["runs once"]
        let text = try Den.facts(home: Den.home([automation])).text
        for part in ["it's between 08:00 and 21:00", "it's Sun", "someone is home", "it's after sunrise and before sunset",
                     "a condition set in the Home app holds", "reads below 30", "Also set in the Home app: runs once.", "Turn off after 10 minutes."] {
            #expect(text.contains(part), "\(part)")
        }
    }

    /// M2: a shortcut could set this light, so the checks have it, and the model how many there are (R1).
    @Test func partsThatCantBeReadAreCounted() throws {
        let nine = AutomationDraft.Start.time(TimeOfDay(hour: 9, minute: 0))
        var shortcut = Den.automation(.init(triggerID: "shortcut", name: "Morning Shortcut", start: nine))
        shortcut.hasUnread = true
        var lock = Den.automation(.init(triggerID: "lock", name: "Lock Up", start: nine))
        lock.securing = [Den.frontDoor(locked: true)]
        let home = Den.home([shortcut, lock], scenes: [.init(id: "guests", name: "Guests", steps: [], hasUnread: true),
                                                      .init(id: "locks", name: "Locks", steps: [], securing: [Den.frontDoor(locked: true)])])
        let facts = try Den.facts(home: home)
        #expect(facts.automations.isEmpty && facts.unread.map(\.name) == ["Morning Shortcut"] && facts.scenes.map(\.name) == ["Guests"])
        #expect(!facts.text.contains("Morning Shortcut") && facts.text.contains("1 other automation in the home"))
        #expect(facts.text.contains("\"Guests\". It has parts that couldn't be read"))
    }

    /// m1: longer hours wouldn't help on a day it doesn't run.
    @Test func emptyingsOnOtherDaysArentOutsideItsHours() throws {
        var draft = Den.emptyDen
        // 4 May 2026 is a Monday; Tuesday's are the other day's.
        draft.conditions.append(.days([2]))
        let facts = try Den.facts(Den.lamp, home: Den.home([Den.automation(draft)]))
        #expect(facts.automations[0].counts == .init(inside: 1, outside: 1, otherDays: 2, justBefore: 1))
        #expect(facts.text.contains("The room emptied 1 time in its hours and 1 time outside them. The room also emptied 2 times on days it doesn't run."))
        let plan = Den.plan([.hours(automation: "empty", Den.hours(7, 21))], facts)
        // Longer hours still only run on Mondays, so Tuesday's isn't one they'd have caught.
        #expect(SuggestionText.why(plan).first?.plain == "It was left on \(UsageText.times(1)) before Empty Den starts at 8 AM, for 2 h 10 min in all.")
    }

    /// m10: off for a pause isn't off.
    @Test func aPausedAutomationSaysSo() throws {
        let until = Date(timeIntervalSince1970: TimeInterval(Den.at(6, 7)))
        let off = Den.home([Den.automation(Den.emptyDen, on: false)])
        let own = off.marking([.init(), .init(triggers: ["empty": until])]), room = off.marking([.init(roomTriggerIDs: ["empty"], roomUntil: until)])
        #expect(own.automations[0].pausedUntil == until && room == own)
        #expect(Den.home().marking([.init(triggers: ["empty": until])]).automations[0].pausedUntil == nil)
        let facts = try Den.facts(Den.lamp, home: own)
        #expect(facts.text.contains("\"Empty Den\" (paused until Wed 07:00, then on again by itself)."))
        let read = try SuggestionReader.read(Den.json([["kind": "turnOnAutomation", "automation": "Empty Den"]]), facts)
        #expect(read.proposals.isEmpty && read.dropped.first?.contains("paused") == true)
        let schema = String(decoding: try JSONEncoder().encode(SuggestionSchema.make(for: facts)), as: UTF8.self)
        #expect(!schema.contains("turnOnAutomation"))
    }

    /// M7: this light's own come first, and what's left out is said.
    @Test func theShorterTextKeepsThisLightsFirst() throws {
        let facts = try Den.facts(home: Den.big())
        let all = SuggestionFacts.Detail.allCases.map { facts.shortened($0) }
        #expect(all[0] == facts && all[0].leftOut.isEmpty)
        #expect(all[0].text.count > 2 * all[1].text.count && all[1].text.count > 2 * all[2].text.count, "\(all.map(\.text.count))")
        for short in all.dropFirst() {
            #expect(short.automations.first?.name == "Shelf Off" && short.scenes.first?.name == "Shelf Scene")
            #expect(!short.leftOut.isEmpty && short.leftOut.allSatisfy(short.text.contains))
            #expect(short.text.contains("Left out to keep this short"))
        }
        // The schema has only the names that are in the text.
        let schema = String(decoding: try JSONEncoder().encode(SuggestionSchema.make(for: all[2])), as: UTF8.self)
        #expect(schema.contains("Shelf Off") && !schema.contains("Den Routine 40"))
    }

    @Test func scenesThatSetThisLightOrOnlyTheOthers() throws {
        let facts = try Den.facts()
        #expect(facts.scenes.map(\.name) == ["Leaving", "Movie"])
        #expect(facts.scenes[1].runBy == ["empty"] && facts.text.contains("Run by \"Empty Den\" (on)."))
        #expect(facts.text.contains("\"Leaving\". Do: Floor Lamp off. It doesn't set Shelf Light."))
    }

    @Test func anAutomationInAnotherRoomCounts() throws {
        // Started by nothing here, but it sets the light.
        let draft = AutomationDraft(triggerID: "night", name: "Everything Off", start: .time(TimeOfDay(hour: 23, minute: 0)),
                                    steps: [.init(channelID: Den.shelf, on: false), .init(channelID: "stove", on: false)])
        var room = Den.room()
        room.id = "kitchen"
        room.name = "Kitchen"
        room.lights = [Den.light("stove", "Stove Light")]
        let home = HomeAutomations(automations: [Den.automation(draft)], scenes: [], vocabulary: .home(around: Den.room(), rooms: [Den.room(), room]))
        let facts = try Den.facts(home: home)
        #expect(facts.automations.map(\.name) == ["Everything Off"] && !facts.automations[0].startedByRoom)
        #expect(facts.text.contains("Do: Shelf Light off, and 1 device in other rooms."))
    }

    @Test func namesThatRepeatGetANumber() {
        #expect(SuggestionFacts.unique(["A", "B", "A", "A (2)", "A"]) == ["A", "B", "A (3)", "A (2)", "A (4)"])
    }

    /// A group is asked about one light at a time, and only lights are.
    @Test func onlyLightsAndOneAtATime() throws {
        var room = Den.room()
        room.lightGroups = [LightGroup(id: "group", name: "Den Lights", channelIDs: [Den.shelf, Den.lamp])]
        #expect(Set(SuggestionLight.all(in: room, choices: RoomChoices()).map(\.name)) == ["Shelf Light", "Floor Lamp", "Spot"])
        let context = DeviceRoomContext(room: room, choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in }, setRelay: { _, _ in })
        let group = try #require(RoomArrangement.arrange(room, RoomChoices()).lights.first { $0.memberCount != nil })
        #expect(context.suggestions(for: group, role: .setup) == nil)
        #expect(context.suggestions(for: Device.groupMember(group.channels[0], reachable: true), role: .setup)?.lights.count == 1)
        #expect(context.suggestions(for: room.air[0], role: .setup) == nil)
        #expect(context.suggestions(role: .setup)?.lights.count == 3)
        for role in [AppRole.everyday, .kid] {
            #expect(context.suggestions(for: room.lights[0], role: role) == nil && context.suggestions(role: role) == nil)
        }
    }
}

/// What the model may propose, and what's dropped (S8, S9, S11).
@MainActor
struct SuggestionReaderTests {
    private typealias Den = SuggestionDen

    private func read(_ change: [String: Any], _ facts: SuggestionFacts? = nil) throws -> SuggestionReader.Result {
        try SuggestionReader.read(Den.json([change]), try facts ?? Den.facts())
    }

    @Test func eachKindIsRead() throws {
        #expect(try read(["kind": "addLight", "automation": "Empty Den", "power": "off"]).proposals.first?.changes
            == [.add(automation: "empty", [.init(light: Den.shelf, on: false)])])
        #expect(try read(["kind": "newAutomation", "start": "roomEmpties", "power": "off", "between": ["fromHour": 6, "toHour": 22]]).proposals.first?.changes
            == [.new(start: .presence(sensorID: Den.sensor, detected: false), hours: Den.hours(6, 22), [.init(light: Den.shelf, on: false)])])
        #expect(try read(["kind": "addToScene", "scene": "Leaving", "power": "off"]).proposals.first?.changes
            == [.scene("leaving", [.init(light: Den.shelf, on: false)])])
        #expect(try read(["kind": "changeHours", "automation": "Empty Den", "between": ["fromHour": 6, "toHour": 21]], Den.facts(Den.lamp)).proposals.first?.changes
            == [.new(start: Den.emptyDen.start, hours: Den.hours(7, 8), [.init(light: Den.lamp, on: false)])])
        let off = try Den.facts(Den.lamp, home: Den.home([Den.automation(Den.emptyDen, on: false)]))
        #expect(try read(["kind": "turnOnAutomation", "automation": "Empty Den"], off).proposals.first?.changes == [.turnOn(automation: "empty")])
    }

    @Test func whatCantBeDoneIsDropped() throws {
        let drops: [[String: Any]] = [
            ["kind": "addLight", "automation": "Nobody's", "power": "off"],
            ["kind": "addToScene", "scene": "Nobody's", "power": "off"],
            ["kind": "newAutomation", "start": "roomEmpties", "power": "off", "waitMinutes": 10],
            ["kind": "newAutomation", "start": "time", "hour": 25, "power": "off"],
            ["kind": "newAutomation", "start": "roomEmpties", "power": "off", "between": ["fromHour": 6, "toHour": 6]],
            ["kind": "newAutomation", "start": "roomEmpties", "power": "on", "level": 140],
            ["kind": "addLight", "automation": "Empty Den"],
            ["kind": "unlockTheDoor"],
        ]
        for change in drops {
            let result = try read(change)
            #expect(result.proposals.isEmpty && result.dropped.count == 1, "\(change)")
        }
        // A brightness for a light that has none.
        #expect(try read(["kind": "newAutomation", "start": "sunset", "power": "on", "level": 40], Den.facts("spot", home: Den.home(), room: Den.room())).proposals.isEmpty)
    }

    @Test func whatsAlreadySoIsDropped() throws {
        let lamp = try Den.facts(Den.lamp)
        for change in [["kind": "addLight", "automation": "Empty Den", "power": "off"], ["kind": "turnOnAutomation", "automation": "Empty Den"],
                       ["kind": "addToScene", "scene": "Leaving", "power": "off"],
                       ["kind": "changeHours", "automation": "Empty Den", "between": ["fromHour": 8, "toHour": 21]]] as [[String: Any]] {
            let result = try read(change, lamp)
            #expect(result.proposals.isEmpty && result.dropped.count == 1, "\(change)")
        }
        // Hours of an automation that doesn't set the light do nothing for it, unless it's added too.
        let hours: [String: Any] = ["kind": "changeHours", "automation": "Empty Den", "anyHour": true]
        #expect(try read(hours).proposals.isEmpty)
        let both = try SuggestionReader.read(Den.json([hours, ["kind": "addLight", "automation": "Empty Den", "power": "off"]]), Den.facts())
        // Its longer hours became the light's own (R11).
        #expect(both.proposals.map(\.changes) == [[.add(automation: "empty", [.init(light: Den.shelf, on: false)])],
                                                  [.new(start: Den.emptyDen.start, hours: Den.hours(7, 8), [.init(light: Den.shelf, on: false)])]])
        // It fills in for Empty Den, so both show (T0b).
        let cards = Suggestion.make(both.proposals.map { .init(changes: $0.changes, facts: [try! Den.facts()], notes: $0.notes, fills: $0.fills) },
                                    records: [:], roomID: Den.roomID, room: "Den", date: .now)
        #expect(cards.map { $0.bars.map(\.label) } == [["Empty Den runs"], ["Shelf Light Off When Empty would run", "Empty Den runs"]])
    }

    @Test func oneImpossiblePartDropsTheWholeSuggestion() throws {
        let result = try SuggestionReader.read(Den.json([["kind": "addLight", "automation": "Empty Den", "power": "off"],
                                                         ["kind": "newAutomation", "start": "someoneDetected", "power": "on", "waitMinutes": 5]]), Den.facts())
        #expect(result.proposals.isEmpty && result.dropped.count == 1)
    }

    /// M4: it would never run. A time inside its hours is just that time.
    @Test func aSetTimeOutsideItsOwnHoursIsDropped() throws {
        func at(_ hour: Int, _ minute: Int, from: Int, to: Int) throws -> SuggestionReader.Result {
            try read(["kind": "newAutomation", "start": "time", "hour": hour, "minute": minute, "power": "off", "between": ["fromHour": from, "toHour": to]])
        }
        let never = try at(22, 30, from: 6, to: 21)
        #expect(never.proposals.isEmpty && never.dropped == ["A new automation at 22:30 that may only run between 06:00 and 21:00."])
        #expect(try at(21, 0, from: 6, to: 21).proposals.isEmpty)
        for result in [try at(20, 30, from: 6, to: 21), try at(1, 0, from: 22, to: 6)] {
            guard case .new(.time, nil, _)? = result.proposals.first?.changes.first else { Issue.record("\(result)"); continue }
        }
    }

    /// M5: a suggestion that undoes itself is dropped whole, and Copy says why.
    @Test func partsThatContradictAreDropped() throws {
        let add: [String: Any] = ["kind": "addLight", "automation": "Empty Den"], scene: [String: Any] = ["kind": "addToScene", "scene": "Leaving"]
        let hours: [String: Any] = ["kind": "changeHours", "automation": "Empty Den"], new: [String: Any] = ["kind": "newAutomation", "start": "roomEmpties"]
        func with(_ base: [String: Any], _ more: [String: Any]) -> [String: Any] { base.merging(more) { $1 } }
        let off = ["power": "off"], on = ["power": "on"], lamp = try Den.facts(Den.lamp), shelf = try Den.facts()
        let pairs: [([[String: Any]], SuggestionFacts)] = [
            ([with(add, off), with(add, on)], shelf), ([with(scene, off), with(scene, on)], shelf), ([with(new, off), with(new, on)], shelf),
            ([with(add, ["power": "on", "level": 20]), with(add, ["power": "on", "level": 80])], shelf),
            ([with(hours, ["between": ["fromHour": 6, "toHour": 21]]), with(hours, ["between": ["fromHour": 7, "toHour": 22]])], lamp),
            // The first changes nothing by itself, and still says the opposite.
            ([with(add, off), with(add, on)], lamp),
            // Movie is what Empty Den runs.
            ([with(add, off), ["kind": "addToScene", "scene": "Movie", "power": "on", "level": 50]], shelf),
        ]
        for (changes, facts) in pairs {
            let result = try SuggestionReader.read(Den.json(changes), facts)
            #expect(result.proposals.isEmpty && result.dropped.contains { $0.contains("two ways") || $0.contains("two different sets") }, "\(changes) \(result)")
        }
        // The same thing twice, and on and off at different moments, are fine.
        #expect(try SuggestionReader.read(Den.json([with(add, off), with(add, off)]), shelf).proposals.first?.changes.count == 1)
        #expect(try SuggestionReader.read(Den.json([with(add, off), ["kind": "newAutomation", "start": "someoneDetected", "power": "on"]]), shelf)
            .proposals.map(\.changes.count) == [1, 1])
    }

    /// M6: one there covers a new one only when it runs every time the new one would.
    @Test func alreadyDoesThatMeansEveryTime() throws {
        func proposes(_ change: (inout AutomationDraft) -> Void, from: Int? = 9, to: Int = 20, on: Bool = true) throws -> Bool {
            var draft = Den.emptyDen
            change(&draft)
            var new: [String: Any] = ["kind": "newAutomation", "start": "roomEmpties", "power": "off"]
            if let from { new["between"] = ["fromHour": from, "toHour": to] }
            return try !read(new, Den.facts(Den.lamp, home: Den.home([Den.automation(draft, on: on)]))).proposals.isEmpty
        }
        // 8 AM to 9 PM covers 9 to 8, and the same hours, but not longer ones or any hour.
        #expect(try !proposes { _ in } && !proposes({ _ in }, from: 8, to: 21))
        #expect(try proposes({ _ in }, from: 7, to: 21) && proposes({ _ in }, from: nil))
        #expect(try !proposes({ $0.conditions = [] }, from: nil))
        // Kept from it by something else.
        for condition in [AutomationDraft.Condition.days([1, 7]), .anyoneHome(false), .dark(true), .setInHome(index: 0, fingerprint: "x")] {
            #expect(try proposes { $0.conditions.append(condition) }, "\(condition)")
        }
        #expect(try proposes { $0.turnOffAfterMinutes = 5 } && proposes({ _ in }, on: false))
        // The room's own Vacant waits for an open door on purpose (F3.37). Any other one may be about a window.
        for (open, isVacant, isCovered) in [(true, true, true), (false, true, false), (true, false, false)] {
            var draft = Den.emptyDen
            draft.conditions.append(.contact(sensorID: "door", open: open))
            var one = Den.automation(draft)
            one.waitsForDoor = isVacant
            let new: [String: Any] = ["kind": "newAutomation", "start": "roomEmpties", "power": "off", "between": ["fromHour": 9, "toHour": 20]]
            #expect(try read(new, Den.facts(Den.lamp, home: Den.home([one]))).proposals.isEmpty == isCovered, "\(open) \(isVacant)")
        }
    }

    /// m8: a scene's actions are changed in the scene.
    @Test func aLightForAnAutomationThatRunsASceneGoesInTheScene() throws {
        var draft = Den.emptyDen
        draft.lockedScene = "Leaving"
        draft.steps = [.init(channelID: Den.lamp, on: false)]
        let change = ["kind": "addLight", "automation": "Empty Den", "power": "off"]
        let leaving = HomeAutomations.Scene(id: "leaving", name: "Leaving", steps: draft.steps, runBy: ["empty"])
        #expect(try read(change, Den.facts(home: Den.home([Den.automation(draft)], scenes: [leaving]))).proposals.first?.changes
            == [.scene("leaving", [.init(light: Den.shelf, on: false)])])
        // Its scene isn't one of those listed.
        let none = try read(change, Den.facts(home: Den.home([Den.automation(draft)], scenes: [])))
        #expect(none.proposals.isEmpty && none.dropped.first?.contains("the scene Leaving") == true)
    }

    @Test func atMostThreeAndNoneTwice() throws {
        let news = [6, 7, 7, 8, 9].map { ("Because.", [["kind": "newAutomation", "start": "time", "hour": $0, "power": "off"] as [String: Any]]) }
        let result = try SuggestionReader.read(Den.answer(news), Den.facts())
        #expect(result.proposals.count == 3 && result.dropped.count == 2)
        #expect(try SuggestionReader.read(#"{"suggestions": []}"#, Den.facts()) == .init())
    }

    /// Guided generation takes the schema, and only the names in the facts are in it (S8).
    @Test func theSchemaHasOnlyTheFactsNames() throws {
        var broken = Den.emptyDen
        broken.triggerID = "broken"
        broken.name = "Old Den"
        let facts = try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(broken, hasStart: false)]))
        let schema = String(decoding: try JSONEncoder().encode(SuggestionSchema.make(for: facts)), as: UTF8.self)
        #expect(schema.contains("Empty Den") && schema.contains("Leaving") && schema.contains("Movie"))
        #expect(!schema.contains("Old Den") && !schema.contains("Vacuum") && !schema.contains("turnOnAutomation"))
        // Nothing to add to or change: only a new automation is left.
        let bare = String(decoding: try JSONEncoder().encode(SuggestionSchema.make(for: Den.facts(home: Den.home([], scenes: [])))), as: UTF8.self)
        #expect(bare.contains("newAutomation") && !bare.contains("addLight") && !bare.contains("addToScene"))
    }

    /// Other lights' use never goes to the model, only what automations and scenes set (S7).
    @Test func theTextIsOnlyAboutThisLight() throws {
        let text = try Den.facts().text
        #expect(text.contains("On: 48 h") && !text.contains("Spot"))
        #expect(!text.contains(Den.shelf + "\"") && !text.contains(Den.sensor))
    }
}

/// What code says about a proposal (S10), and joining (S1a).
@MainActor
struct SuggestionCheckTests {
    private typealias Den = SuggestionDen

    private func add(_ light: String = Den.shelf) -> SuggestionChange { .add(automation: "empty", [.init(light: light, on: false)]) }

    /// S18: off with nothing to turn it back on.
    @Test func offWithNothingToTurnItBackOnIsFlagged() throws {
        let lines = SuggestionChecks.lines(Den.plan([add()], try Den.facts()))
        #expect(lines.contains { !$0.isGood && $0.text.contains("Nothing turns Shelf Light back on") })
        // 8 AM to 9 PM doesn't reach the night.
        #expect(lines.contains { $0.isGood && $0.text.contains("doesn’t turn anything off between") })
    }

    @Test func aSecondAutomationThatTurnsItOnSettlesThat() throws {
        let on = SuggestionChange.new(start: .presence(sensorID: Den.sensor, detected: true), hours: nil, [.init(light: Den.shelf, on: true, level: 60)])
        let lines = SuggestionChecks.lines(Den.plan([add(), on], try Den.facts()))
        #expect(lines.contains { $0.isGood && $0.text.contains("turns Shelf Light back on") })
        #expect(!lines.contains { $0.text.contains("Nothing turns") })
    }

    /// At sunset it isn't on again for whoever comes back.
    @Test func onAtASetTimeIsntTheSame() throws {
        let sunset = AutomationDraft(triggerID: "sunset", name: "Shelf at Sunset", start: .sun(.sunset, offsetMinutes: 0), steps: [.init(channelID: Den.shelf, on: true)])
        let lines = SuggestionChecks.lines(Den.plan([add()], try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(sunset)]))))
        #expect(lines.contains { !$0.isGood && $0.text.contains("Only Shelf at Sunset turns Shelf Light back on") })
        // It also comes on with no one there.
        #expect(lines.contains { !$0.isGood && $0.text.contains("even with no one in the room") })
    }

    @Test func newHoursSayWhatElseRunsAndReachTheNight() throws {
        let lamp = try Den.facts(Den.lamp)
        let early = SuggestionChecks.lines(Den.plan([.hours(automation: "empty", Den.hours(7, 21))], lamp))
        #expect(early.contains { !$0.isGood && $0.text.contains("Den Purifier") })
        #expect(early.contains { $0.isGood && $0.text.contains("doesn’t turn anything off between") })
        // Past midnight, and any hour.
        for hours in [Den.hours(20, 2), nil] {
            #expect(SuggestionChecks.lines(Den.plan([.hours(automation: "empty", hours)], lamp)).contains { !$0.isGood && $0.text.contains("asleep") })
        }
        let fewer = SuggestionChecks.lines(Den.plan([.hours(automation: "empty", Den.hours(9, 20))], lamp))
        #expect(!fewer.contains { $0.text.contains("Den Purifier") })
    }

    @Test func theOppositeAtTheSameTimeIsFlaggedOnlyWhileItsOn() throws {
        var opposite = Den.emptyDen
        opposite.triggerID = "opposite"
        opposite.name = "Shelf When Empty"
        opposite.steps = [.init(channelID: Den.shelf, on: true)]
        func lines(on: Bool) throws -> [SuggestionCheck] {
            SuggestionChecks.lines(Den.plan([add()], try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(opposite, on: on)]))))
        }
        #expect(try lines(on: true).contains { !$0.isGood && $0.text.contains("Shelf When Empty turns Shelf Light on at the same time") })
        #expect(try lines(on: false).contains { $0.isGood && $0.text.contains("works against it") })
    }

    /// The Shelf Light, turned off by Empty Den, and `on` to turn it on again.
    private func lines(_ on: AutomationDraft, _ change: (inout HomeAutomations.Automation) -> Void = { _ in }) throws -> [SuggestionCheck] {
        var automation = Den.automation(on)
        change(&automation)
        return SuggestionChecks.lines(Den.plan([add()], try Den.facts(home: Den.home([Den.automation(Den.emptyDen), automation]))))
    }

    private var arrive: AutomationDraft {
        .init(triggerID: "arrive", name: "Den Arrive", start: .presence(sensorID: Den.sensor, detected: true), steps: [.init(channelID: Den.shelf, on: true)])
    }

    /// M1: green only when nothing keeps it from turning the light on; otherwise it says what does.
    @Test func backOnOnlySometimesIsFlaggedWithItsLimit() throws {
        #expect(try lines(arrive).contains { $0.isGood && $0.text == "Den Arrive turns Shelf Light back on, when Den Sensor detects someone." })
        let limits: [(AutomationDraft.Condition, String)] = [
            (.days([1, 7]), "only on \(Calendar.current.weekdaySymbols[0]) and \(Calendar.current.weekdaySymbols[6])"), (.anyoneHome(true), "someone’s home"),
            (.anyoneHome(false), "no one’s home"), (.dark(true), "when it’s dark"), (.dark(false), "in daylight"),
            (.reading(sensorID: "lux", above: false, value: 30), "reads below 30"), (.setInHome(index: 0, fingerprint: "x"), "a condition set in the Home app holds"),
            (.between(TimeOfDay(hour: 17, minute: 0), TimeOfDay(hour: 21, minute: 0)), "from \(SuggestionText.hours(Den.hours(17, 21)))"),
        ]
        for (condition, words) in limits {
            var draft = arrive
            draft.conditions = [condition]
            let found = try lines(draft)
            #expect(found.contains { !$0.isGood && $0.text.contains("Only Den Arrive turns Shelf Light back on") && $0.text.contains(words) }, "\(found)")
            #expect(!found.contains { $0.isGood && $0.text.contains("back on") })
        }
        #expect(try lines(arrive) { $0.limits = ["runs once"] }.contains { !$0.isGood && $0.text.contains("runs once") })
        #expect(try lines(arrive) { $0.isEnabled = false; $0.pausedUntil = .now }.contains { !$0.isGood && $0.text.contains("no longer paused") })
        // Someone in the hall isn't someone coming in here.
        var hall = arrive
        hall.start = .presence(sensorID: "hall", detected: true)
        #expect(try lines(hall).contains { !$0.isGood && $0.text.contains("Only Den Arrive") })
    }

    /// M2, m3: with something unread, there's no saying that nothing does.
    @Test func whatCouldntBeReadKeepsItFromBeingSure() throws {
        let shortcut = AutomationDraft(triggerID: "shortcut", name: "Morning Shortcut", start: .time(TimeOfDay(hour: 9, minute: 0)))
        let found = try lines(shortcut) { $0.hasUnread = true }
        #expect(found.contains { !$0.isGood && $0.text == "Nothing this app can read turns Shelf Light back on." })
        #expect(found.contains { !$0.isGood && $0.text.contains("couldn’t read all of Morning Shortcut") })
        #expect(!found.contains { $0.isGood && $0.text.contains("works against it") })
    }

    /// M3: a scene's change is one to each automation that runs it, by ID, whatever they're called.
    @Test func aSceneChangesTheAutomationsThatRunIt() throws {
        let steps = [AutomationDraft.Step(channelID: Den.lamp, on: false)]
        // Neither sets this light or starts here; the second one runs nothing, and has the same name.
        let night = AutomationDraft(triggerID: "night", name: "Good Night", start: .time(TimeOfDay(hour: 23, minute: 0)), steps: steps, lockedScene: "Leaving")
        var other = night
        other.triggerID = "other"
        other.start = .time(TimeOfDay(hour: 10, minute: 0))
        let late = AutomationDraft(triggerID: "late", name: "Shelf Late", start: .time(TimeOfDay(hour: 23, minute: 0)), steps: [.init(channelID: Den.shelf, on: true)])
        let scene = HomeAutomations.Scene(id: "leaving", name: "Leaving", steps: steps, runBy: ["night"])
        func facts(on: Bool) throws -> SuggestionFacts {
            try Den.facts(home: Den.home([Den.automation(other), Den.automation(night, on: on), Den.automation(late)], scenes: [scene]))
        }
        let off = SuggestionChange.scene("leaving", [.init(light: Den.shelf, on: false)])
        let plan = Den.plan([off], try facts(on: true))
        #expect(plan.facts[0].automations.map(\.id) == ["late"] && plan.facts[0].runners.map(\.id) == ["night"])
        #expect(plan.after.filter(\.isChanged).map(\.id) == ["night"])
        let lines = SuggestionChecks.lines(plan)
        #expect(lines.contains { !$0.isGood && $0.text.contains("Good Night turns off at") && $0.text.contains("asleep") })
        #expect(lines.contains { !$0.isGood && $0.text.contains("Shelf Late turns Shelf Light on at the same time") })
        // While it's off the scene is only run by hand.
        #expect(!SuggestionChecks.lines(Den.plan([off], try facts(on: false))).contains { $0.text.contains("Good Night") })
        // And a scene that turns it on is what brings it back.
        let back = AutomationDraft(triggerID: "back", name: "Den Back", start: .presence(sensorID: Den.sensor, detected: true), lockedScene: "Reading")
        let reading = HomeAutomations.Scene(id: "reading", name: "Reading", steps: [.init(channelID: "spot", on: true)], runBy: ["back"])
        let both = try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(back)], scenes: [reading]))
        #expect(SuggestionChecks.lines(Den.plan([add(), .scene("reading", [.init(light: Den.shelf, on: true)])], both))
            .contains { $0.isGood && $0.text.contains("Den Back turns Shelf Light back on") })
    }

    /// m2: "at the same time" only when it is.
    @Test func howFarApartTheOppositesAre() throws {
        typealias Together = SuggestionChecks.Together
        func pair(_ one: AutomationDraft.Start, _ two: AutomationDraft.Start) -> Together? { Together([one], [two], [Den.sensor, "motion"]) }
        func time(_ hour: Int, _ minute: Int) -> AutomationDraft.Start { .time(TimeOfDay(hour: hour, minute: minute)) }
        #expect(pair(time(22, 0), time(22, 0)) == .same && pair(time(22, 0), time(22, 20)) == .later(20) && pair(time(22, 0), time(21, 45)) == .later(-15))
        #expect(pair(time(23, 50), time(0, 10)) == .later(20) && pair(time(22, 0), time(22, 31)) == nil)
        #expect(pair(.sun(.sunset, offsetMinutes: 0), .sun(.sunset, offsetMinutes: 30)) == .later(30))
        #expect(pair(.sun(.sunset, offsetMinutes: 0), .sun(.sunset, offsetMinutes: 90)) == nil && pair(.sun(.sunset, offsetMinutes: 0), .sun(.sunrise, offsetMinutes: 0)) == nil)
        #expect(pair(.presence(sensorID: Den.sensor, detected: false), .presence(sensorID: "motion", detected: false)) == .related)
        #expect(pair(.presence(sensorID: Den.sensor, detected: false), .presence(sensorID: "hall", detected: false)) == nil)
        // Of several starts, the nearest.
        #expect(Together([time(8, 0), time(22, 0)], [time(22, 10), time(8, 0)], []) == .same)

        // On when the hall empties isn't at the same time, but it's with no one here.
        var hall = arrive
        hall.start = .presence(sensorID: "hall", detected: false)
        let found = try lines(hall)
        #expect(!found.contains { $0.text.contains("same time") } && found.contains { !$0.isGood && $0.text.contains("even with no one in the room") })
    }

    /// m4: on in the empty room is what this is meant to stop.
    @Test func turningItOnWhenTheRoomEmptiesIsFlagged() throws {
        let on = SuggestionChange.add(automation: "empty", [.init(light: Den.shelf, on: true)])
        #expect(SuggestionChecks.lines(Den.plan([on], try Den.facts())).contains { !$0.isGood && $0.text == "Empty Den turns Shelf Light on when the room empties, with no one there." })
        #expect(!SuggestionChecks.lines(Den.plan([add()], try Den.facts())).contains { $0.text.contains("when the room empties, with") })
    }

    /// m5: turned on, it hasn't got new hours.
    @Test func turningOneOnSaysWhatElseItSets() throws {
        let lamp = try Den.facts(Den.lamp, home: Den.home([Den.automation(Den.emptyDen, on: false)]))
        let found = SuggestionChecks.lines(Den.plan([.turnOn(automation: "empty")], lamp))
        #expect(found.contains { !$0.isGood && $0.text.hasPrefix("Turned on, Empty Den also sets: Den Purifier") } && !found.contains { $0.text.contains("new hours") })
    }

    /// m6: "any hour" isn't what one that follows the sun keeps to.
    @Test func hoursThatFollowTheSunSaySo() throws {
        func line(_ change: (inout AutomationDraft) -> Void) throws -> String? {
            var draft = Den.emptyDen
            draft.conditions = []
            change(&draft)
            let facts = try Den.facts(Den.lamp, home: Den.home([Den.automation(draft)]))
            return SuggestionText.changes(Den.plan([.hours(automation: "empty", Den.hours(6, 21))], facts)).first?.lines.first
        }
        let hours = SuggestionText.hours(Den.hours(6, 21))
        #expect(try line { _ in } == "Runs at \(hours), now any hour")
        #expect(try line { $0.conditions = [.dark(true)] } == "Runs at \(hours), when it’s dark; now any hour, when it’s dark")
        #expect(try line { $0.start = .sun(.sunset, offsetMinutes: 0) } == "Runs at sunset, from \(hours); now at sunset")
    }

    /// m7: it doesn't stay the way it was set.
    @Test func turnOffAfterIsSaid() throws {
        var short = arrive
        short.turnOffAfterMinutes = 10
        #expect(try lines(short).contains { !$0.isGood && $0.text.contains("Only Den Arrive turns Shelf Light back on") && $0.text.contains("for 10 min") })
        let facts = try Den.facts(home: Den.home([Den.automation(short)]))
        let on = SuggestionChange.add(automation: "arrive", [.init(light: Den.shelf, on: true, level: 40)])
        #expect(SuggestionChecks.lines(Den.plan([on], facts)).contains { !$0.isGood && $0.text.contains("off again after 10 min") })
        var empty = Den.emptyDen
        empty.turnOffAfterMinutes = 5
        #expect(SuggestionChecks.lines(Den.plan([add()], try Den.facts(home: Den.home([Den.automation(empty)])))).contains { !$0.isGood && $0.text.contains("Turn Off After") })
    }

    @Test func anAutomationThatsPausedStartsLater() throws {
        var paused = Den.automation(Den.emptyDen, on: false)
        paused.pausedUntil = .now
        let found = SuggestionChecks.lines(Den.plan([add()], try Den.facts(home: Den.home([paused]))))
        #expect(found.contains { !$0.isGood && $0.text.contains("is paused") } && !found.contains { $0.text.contains("is turned off") })
    }

    @Test func anAutomationThatsOffDoesNothing() throws {
        let facts = try Den.facts(home: Den.home([Den.automation(Den.emptyDen, on: false)]))
        #expect(SuggestionChecks.lines(Den.plan([add()], facts)).contains { !$0.isGood && $0.text.contains("is turned off") })
        #expect(!SuggestionChecks.lines(Den.plan([add(), .turnOn(automation: "empty")], facts)).contains { $0.text.contains("is turned off") })
    }

    @Test func twoLightsWithTheSameChangeAreOneCard() throws {
        let spot = try Den.facts("spot"), shelf = try Den.facts()
        let plans = [Den.plan([add()], shelf), Den.plan([.scene("leaving", [.init(light: Den.shelf, on: false)])], shelf), Den.plan([add("spot")], spot)]
        let cards = Suggestion.make(plans, records: [:], roomID: Den.roomID, room: "Den", date: .now)
        #expect(cards.count == 2)
        let joined = try #require(cards.first)
        #expect(joined.lights.map(\.name) == ["Shelf Light", "Spot"] && joined.parts.count == 2 && joined.automationID == "empty")
        #expect(joined.changes.first?.lines == ["Shelf Light off", "Spot off"] && joined.title == "Turn Off Shelf Light and Spot When Vacant")
        #expect(joined.why == ["On in the empty room: Shelf Light for 16 h 20 min and Spot for 1 h, in 48 h of recording.", "No automation turns them off then."])
        #expect(joined.checks.contains { $0.text.contains("Shelf Light") && $0.text.contains("Spot") && !$0.isGood })
        #expect(joined.hours == zip(shelf.use.hours, spot.use.hours).map(+))
        #expect(cards[1].automationID == nil && cards[1].kind == .scene)
        // Turning one off and the other on isn't the same kind of change.
        let on = Den.plan([.add(automation: "empty", [.init(light: "spot", on: true)])], spot)
        #expect(SuggestionPlan.joined([plans[0], on]).count == 2)
    }

    @Test func hoursForTwoLightsCoverBoth() {
        #expect(SuggestionHours.covering(Den.hours(6, 21), Den.hours(8, 23)) == Den.hours(6, 23))
        #expect(SuggestionHours.covering(Den.hours(22, 6), Den.hours(5, 9)) == Den.hours(22, 9))
        #expect(SuggestionHours.covering(Den.hours(6, 21), nil) == nil)
        #expect(Den.hours(22, 6).minutes.count == 8 * 60)
    }

    /// Every number on the card is one the facts have, whatever the model wrote (S11).
    @Test func theCardsNumbersComeFromTheFacts() throws {
        let facts = try Den.facts()
        let read = try SuggestionReader.read(Den.json([["kind": "addLight", "automation": "Empty Den", "power": "off"]], reason: "On for 999 hours."), facts)
        let plan = SuggestionPlan(changes: read.proposals[0].changes, facts: [facts])
        let card = try #require(Suggestion.make([plan], records: [:], roomID: Den.roomID, room: "Den", date: .now).first)
        #expect(!card.copyText.contains("999"))
        #expect(card.why == ["It was on in the empty room for 16 h 20 min, in 48 h of recording.", "No automation turns it off then."])
        #expect(card.title == "Turn Off Shelf Light When Vacant" && card.subtitle == "16 h 20 min on in the empty room")
        #expect(card.hours.reduce(0, +) == facts.use.empty.total)
        #expect(card.bars.first?.pieces == [480..<1260])
    }
}

/// Round 2: the cause, what's dropped for working against the goal, and what's made of the rest
/// (R1 to R13, R15).
@MainActor
struct SuggestionShapingTests {
    private typealias Den = SuggestionDen

    /// The room empties at each of these times on 5 May, with the light on, for this many seconds.
    private func use(_ light: String, _ times: [(hour: Int, minute: Int, seconds: Int)]) throws -> SuggestionUse {
        let empty = times.map { Den.at(5, $0.hour, $0.minute)..<Den.at(5, $0.hour, $0.minute) + $0.seconds }.sorted { $0.lowerBound < $1.lowerBound }
        var occupied: [Range<Int>] = [], from = Den.at(4, 0)
        for range in empty {
            occupied.append(from..<range.lowerBound)
            from = range.upperBound
        }
        occupied.append(from..<Den.at(6, 0))
        return try #require(Den.use(light, Den.history(on: [light: [Den.at(5, 0, 1)..<Den.at(6, 0)]], occupied: occupied, recorded: Den.recorded), now: Den.at(6, 0)))
    }

    private static let morning = [(hour: 6, minute: 41, seconds: 2400), (7, 26, 300), (7, 55, 8100), (15, 9, 1)]

    /// With the morning's times.
    private func facts(_ light: String, _ automations: [AutomationDraft], scenes: [HomeAutomations.Scene] = [],
                       change: (inout HomeAutomations.Automation) -> Void = { _ in }) throws -> SuggestionFacts {
        try facts(light, Self.morning, automations, scenes: scenes, change: change)
    }

    private func facts(_ light: String, _ times: [(hour: Int, minute: Int, seconds: Int)], _ automations: [AutomationDraft],
                       scenes: [HomeAutomations.Scene] = [], change: (inout HomeAutomations.Automation) -> Void = { _ in }) throws -> SuggestionFacts {
        let all = automations.map { draft in
            var automation = Den.automation(draft)
            change(&automation)
            return automation
        }
        let suggestion = try #require(SuggestionLight.all(in: Den.room(), choices: RoomChoices()).first { $0.id == light })
        return .make(suggestion, use: try use(light, times), in: Den.room(), home: Den.home(all, scenes: scenes))
    }

    /// Turns the light off as the room empties, 8 AM to 9 PM, and sets the purifier.
    private func empties(_ light: String?) -> AutomationDraft {
        var draft = Den.emptyDen
        draft.steps = [.init(channelID: Den.purifier, on: true, level: 80)] + (light.map { [.init(channelID: $0, on: false)] } ?? [])
        return draft
    }

    private func arrives(_ id: String, _ name: String, _ from: Int, _ to: Int, _ more: [AutomationDraft.Condition] = [],
                         steps: [AutomationDraft.Step] = [.init(channelID: SuggestionDen.purifier, on: true, level: 20)]) -> AutomationDraft {
        .init(triggerID: id, name: name, start: .presence(sensorID: Den.sensor, detected: true),
              conditions: [.between(TimeOfDay(hour: from, minute: 0), TimeOfDay(hour: to, minute: 0))] + more, steps: steps)
    }

    private func add(_ automation: String, _ power: String, _ level: Int? = nil) -> [String: Any] {
        ["kind": "addLight", "automation": automation, "power": power].merging(level.map { ["level": $0] } ?? [:]) { $1 }
    }

    private func longer(_ from: Int, _ to: Int) -> [String: Any] {
        ["kind": "changeHours", "automation": "Empty Den", "between": ["fromHour": from, "toHour": to]]
    }

    private func off(_ light: String) -> [SuggestionChange.Setting] { [.init(light: light, on: false)] }

    // MARK: R15

    @Test func aLightLeftOnBeforeTheHoursGetsItsOwnAutomation() throws {
        let facts = try facts("spot", [empties("spot"), arrives("in", "Den Arrive", 8, 21)])
        let backwards = try SuggestionReader.read(Den.answer([("A.", [add("Empty Den", "on")]), ("B.", [add("Den Arrive", "off")])]), facts)
        #expect(backwards.proposals.isEmpty)
        #expect(backwards.dropped == ["Turning Spot on with Empty Den, which runs when the room empties.",
                                      "Turning Spot off with Den Arrive, which runs when someone comes in."])

        for hours in [longer(6, 21), ["kind": "changeHours", "automation": "Empty Den", "anyHour": true]] {
            let read = try SuggestionReader.read(Den.json([hours]), facts), proposal = try #require(read.proposals.first)
            #expect(proposal.changes == [.new(start: Den.emptyDen.start, hours: Den.hours(6, 8), off("spot"))])
            #expect(read.changed.count == 1 && read.dropped.isEmpty)
            let card = try #require(Suggestion.make([.init(changes: proposal.changes, facts: [facts], notes: proposal.notes, fills: proposal.fills)],
                                                    records: [:], roomID: Den.roomID, room: "Den", date: .now).first)
            #expect(card.why.map(\.plain) == ["It was left on 3 times before Empty Den starts at 8 AM, for 3 h in all.",
                                 "Empty Den’s own hours stay as they are, because it also sets Den Purifier."])
            #expect(card.title == "Turn Off Spot When Vacant" && card.changes.first?.tag == .new && card.automationID == nil)
            // Its own line, then the one it fills in for, so the gap shows (T0b).
            #expect(card.bars.map(\.pieces) == [[360..<480], [480..<1260]] && card.bars.map(\.isNew) == [true, false])
            #expect(card.bars.map(\.label) == ["Spot Off When Empty would run", "Empty Den runs"])
        }
    }

    /// Each half is a card of its own, about one automation (T0a), the off one first.
    @Test func offAndBackOnAreTwoCards() throws {
        let facts = try facts(Den.shelf, [empties(nil), arrives("wide", "Den Arrive", 8, 21), arrives("dark", "Den When Dark", 9, 20, [.dark(true)])])
        let read = try SuggestionReader.read(Den.answer([("It goes off.", [add("Empty Den", "off")]), ("It comes on.", [add("Den Arrive", "on", 40)]),
                                                         ("In the dark.", [add("Den When Dark", "on", 40)])]), facts)
        #expect(read.proposals.map(\.changes) == [[.add(automation: "empty", off(Den.shelf))],
                                                  [.add(automation: "wide", [.init(light: Den.shelf, on: true, level: 40)])]])
        #expect(read.dropped.count == 1 && read.dropped[0].contains("Den When Dark"))
        // The order they're given in doesn't matter, and the same hours go to the fewest conditions.
        let same = try self.facts(Den.shelf, [empties(nil), arrives("dark", "Den When Dark", 8, 21, [.dark(true)]), arrives("wide", "Den Arrive", 8, 21)])
        let other = try SuggestionReader.read(Den.answer([("C.", [add("Den When Dark", "on")]), ("B.", [add("Den Arrive", "on")]), ("A.", [add("Empty Den", "off")])]), same)
        #expect(other.proposals.map { $0.changes.map(\.automationID) } == [["empty"], ["wide"]])
    }

    /// The same off given twice, with or without its other half, is one card, and one for the other half.
    @Test func aRepeatedOffIsOneCard() throws {
        let facts = try facts(Den.shelf, [empties(nil), arrives("in", "Den Arrive", 8, 21)])
        let out = add("Empty Den", "off"), back = add("Den Arrive", "on", 40)
        let both: [[SuggestionChange]] = [[.add(automation: "empty", off(Den.shelf))], [.add(automation: "in", [.init(light: Den.shelf, on: true, level: 40)])]]
        for items in [[[out], [out, back]], [[out, back], [out]], [[out], [out], [back]], [[back], [out], [out]], [[out, back], [out, back]]] {
            #expect(try SuggestionReader.read(Den.answer(items.map { ("Because.", $0) }), facts).proposals.map(\.changes) == both, "\(items)")
        }
    }

    /// One that also starts at sunset would turn it on in an empty room.
    @Test func onWithAnythingElseThatStartsItIsDropped() throws {
        let facts = try facts(Den.shelf, [empties(nil), arrives("in", "Den Arrive", 8, 21)]) {
            if $0.id == "in" { $0.starts = [$0.draft.start, .sun(.sunset, offsetMinutes: 0)] }
        }
        let read = try SuggestionReader.read(Den.json([add("Empty Den", "off"), add("Den Arrive", "on")]), facts)
        #expect(read.proposals.map(\.changes) == [[.add(automation: "empty", off(Den.shelf))]] && read.dropped.count == 1)
    }

    /// Only those about this light or room are named to the model, in a scene's line too (R1).
    @Test func whatRunsASceneFromElsewhereIsOnlyCounted() throws {
        let porch = AutomationDraft(triggerID: "porch", name: "Porch at Sunset", start: .sun(.sunset, offsetMinutes: 0), steps: [.init(channelID: "far", on: true)])
        let scene = HomeAutomations.Scene(id: "s", name: "Evening", steps: [.init(channelID: Den.lamp, on: true)], runBy: ["porch", "empty"])
        func text(on: Bool) throws -> String {
            try Den.facts(home: Den.home([Den.automation(Den.emptyDen), Den.automation(porch, on: on)], scenes: [scene])).text
        }
        #expect(try text(on: true).contains("Run by \"Empty Den\" (on), 1 other automation.") && !text(on: true).contains("Porch at Sunset"))
        #expect(try text(on: false).contains("1 other automation (off)."))
    }

    @Test func aLightWithButtonsIsntTurnedOnToo() throws {
        let button = AutomationDraft(triggerID: "button", name: "Shelf Button", start: .button(buttonID: "b", press: .single), steps: [.init(channelID: Den.shelf, on: true, level: 100)])
        let facts = try facts(Den.shelf, [empties(nil), arrives("in", "Den Arrive", 8, 21), button])
        #expect(facts.cause.onByButton == ["Shelf Button"])
        let read = try SuggestionReader.read(Den.json([add("Empty Den", "off"), add("Den Arrive", "on", 100)]), facts)
        #expect(read.proposals.map(\.changes) == [[.add(automation: "empty", off(Den.shelf))]])
        #expect(read.dropped == ["Turning Shelf Light on with Den Arrive: Shelf Button turns it on already."])
        // By itself, with nothing that turns it off, it only adds time on.
        let alone = try SuggestionReader.read(Den.json([add("Den Arrive", "on")]), self.facts(Den.shelf, [empties(nil), arrives("in", "Den Arrive", 8, 21)]))
        #expect(alone.proposals.isEmpty && alone.dropped.first?.contains("by itself") == true)
    }

    @Test(arguments: [true, false]) func turningOnWhatUnlocksADoorIsDropped(_ locks: Bool) throws {
        let leaving = AutomationDraft(triggerID: "leaving", name: "Last One Out", start: .time(TimeOfDay(hour: 9, minute: 0)), steps: [.init(channelID: Den.shelf, on: false)],
                                      lockedScene: "Leaving")
        let door = Den.frontDoor(locked: locks)
        let scene = HomeAutomations.Scene(id: "leaving", name: "Leaving", steps: leaving.steps, runBy: ["leaving"], securing: [door])
        let facts = try facts(Den.shelf, [leaving], scenes: [scene]) {
            $0.isEnabled = false
            $0.securing = [door]
        }
        #expect(facts.text.contains(locks ? "Front Door locked" : "Front Door unlocked") && !facts.text.contains("Target"))
        let read = try SuggestionReader.read(Den.json([["kind": "turnOnAutomation", "automation": "Last One Out"]]), facts)
        guard locks else {
            #expect(read.proposals.isEmpty && read.dropped == ["A change to Last One Out, which would also leave the home open: Front Door unlocked."])
            return
        }
        let plan = Den.plan(try #require(read.proposals.first).changes, facts)
        #expect(SuggestionChecks.lines(plan).contains { $0.isGood && $0.text == "Turned on, Last One Out also sets: Front Door locked." })
    }

    @Test func twentyFiveUnreadableAutomationsAreOneLine() throws {
        let scene = HomeAutomations.Scene(id: "s", name: "Leaving", steps: [.init(channelID: Den.lamp, on: false)], runBy: ["lost3"])
        let facts = try Den.facts(home: Den.home([Den.automation(Den.emptyDen)] + Den.unreadable(25), scenes: [scene]))
        for detail in SuggestionFacts.Detail.allCases {
            let text = facts.shortened(detail).text
            #expect(!text.contains("Lost Routine") && text.contains("25 other automations in the home couldn't be read"))
        }
        #expect(try !String(decoding: JSONEncoder().encode(SuggestionSchema.make(for: facts)), as: UTF8.self).contains("Lost Routine"))
        #expect(try SuggestionReader.read(Den.json([add("Lost Routine 3", "off")]), facts).proposals.isEmpty)
        // The checks still know there's something they can't see.
        #expect(SuggestionChecks.lines(Den.plan([.add(automation: "empty", off(Den.shelf))], facts)).contains { !$0.isGood && $0.text.contains("25 automations") })
    }

    // MARK: The facts

    @Test func theCauseComesFirst() throws {
        let known = try facts("spot", [empties("spot"), arrives("in", "Den Arrive", 8, 21)])
        #expect(known.cause.day == .init(count: 3, seconds: 10800, first: 401, last: 475) && known.cause.night == nil && known.cause.isFound)
        #expect(known.text.hasPrefix("What the app found:\n- \"Empty Den\" turns Spot off when the room empties, from 08:00 to 21:00."))
        #expect(known.text.contains("3 times outside those hours when the room emptied, 3 h of its 3 h on in the empty room: the earliest from 06:41, the latest from 07:55."))
        #expect(known.text.contains("Nothing this app can read turns it on when someone comes in.") && known.text.contains("No button this app can read turns it on."))

        let none = try facts(Den.shelf, [(23, 0, 3600), (9, 0, 600)], [empties(nil)])
        #expect(none.cause.offs.isEmpty && none.cause.day?.count == 1 && none.cause.night?.count == 1)
        #expect(none.text.hasPrefix("What the app found:\n- Nothing this app can read turns Shelf Light off when the room empties."))
        #expect(none.text.contains("1 h in all. That's uncertain: someone may be asleep there."))
        // All in its hours: nothing was missed.
        #expect(try !facts("spot", [(9, 0, 600)], [empties("spot")]).cause.isFound)
        // Hours that follow the sun can't be counted.
        var dark = empties("spot")
        dark.conditions.append(.dark(true))
        let sun = try facts("spot", [dark])
        #expect(!sun.cause.isCounted && !sun.cause.isFound && sun.text.contains("isn't known"))
    }

    @Test func stretchesUnderAMinuteAreOneLine() throws {
        let facts = try facts("spot", [(9, 0, 600), (10, 0, 1), (11, 0, 59), (12, 0, 60)], [empties("spot")])
        #expect(facts.use.stretches.count == 4 && facts.use.empty.total == 720)
        #expect(facts.text.contains("- 2 times for under a minute, 1 min in all") && !facts.text.contains("11:00") && facts.text.contains("Tue 12:00 to 12:01"))
    }

    @Test func otherRoomsDevicesAreCountedAndDoorsAlwaysNamed() throws {
        var home = Den.home([Den.automation(Den.emptyDen)], scenes: [
            .init(id: "night", name: "Night", steps: [.init(channelID: Den.shelf, on: false), .init(channelID: Den.lamp, on: false)]
                    + (0..<4).map { .init(channelID: "far\($0)", on: false) },
                  alsoSets: [.init(serviceID: "here", text: "Den Heater: Target Temperature 18"), .init(serviceID: "away", text: "Hall Heater: Target Temperature 18")],
                  securing: [Den.frontDoor(locked: true), .init(name: "Garage Door", kind: .door, target: 1)]),
        ])
        home.roomServiceIDs = ["here"]
        let facts = try Den.facts(home: home)
        #expect(facts.text.contains("\"Night\". Do: Shelf Light off, Floor Lamp off, Den Heater: Target Temperature 18, Front Door locked, Garage Door closed, and 5 devices in other rooms."))
        #expect(facts.shortened(.shortest).text.contains("Do: Shelf Light off, Front Door locked, Garage Door closed, and 7 other devices."))
    }

    @Test func whatALockADoorAndAnAlarmAreSetTo() {
        typealias Securing = HomeAutomations.Securing
        func state(_ kind: Securing.Kind, _ target: Double?) -> Bool? { Securing(name: "X", kind: kind, target: target).isSecured }
        #expect(state(.lock, 1) == true && state(.lock, 0) == false && state(.door, 1) == true && state(.door, 0) == false)
        #expect([0, 1, 2].allSatisfy { state(.alarm, $0) == true } && state(.alarm, 3) == false && state(.lock, nil) == nil && state(.lock, 7) == nil)
    }

    // MARK: What's dropped

    @Test func theOppositeOfWhatsThereIsDropped() throws {
        let bedtime = AutomationDraft(triggerID: "bed", name: "Bedtime", start: .time(TimeOfDay(hour: 21, minute: 0)), steps: [.init(channelID: Den.shelf, on: false)])
        let night = HomeAutomations.Scene(id: "night", name: "Night", steps: [.init(channelID: Den.shelf, on: false)])
        let facts = try facts(Den.shelf, [bedtime, empties(nil)], scenes: [night])
        for change in [add("Bedtime", "on"), ["kind": "addToScene", "scene": "Night", "power": "on"]] {
            let read = try SuggestionReader.read(Den.json([change, add("Empty Den", "off")]), facts)
            #expect(read.dropped.first?.contains("which already turns it off") == true, "\(read)")
            // What's left still stands.
            #expect(read.proposals.map(\.changes) == [[.add(automation: "empty", off(Den.shelf))]])
        }
    }

    /// A scene the wrong kind of automation runs is the same mistake.
    @Test func aSceneRunAsTheRoomEmptiesDoesntTurnItOn() throws {
        var runs = empties(nil)
        runs.lockedScene = "Quiet"
        let quiet = HomeAutomations.Scene(id: "quiet", name: "Quiet", steps: [.init(channelID: Den.lamp, on: false)], runBy: ["empty"])
        let facts = try facts(Den.shelf, [runs], scenes: [quiet])
        #expect(try SuggestionReader.read(Den.json([["kind": "addToScene", "scene": "Quiet", "power": "on"]]), facts).dropped
            == ["Turning Shelf Light on with Quiet, which runs when the room empties."])
        #expect(try SuggestionReader.read(Den.json([["kind": "newAutomation", "start": "someoneDetected", "power": "off"]]), facts).proposals.isEmpty)
    }

    @Test func nothingIsAddedToWhatOpensTheHome() throws {
        for open in [Den.frontDoor(locked: false), .init(name: "Garage Door", kind: .door, isSecured: false), .init(name: "Alarm", kind: .alarm, isSecured: false),
                     .init(name: "Front Door", kind: .lock, isSecured: nil)] {
            let facts = try facts("spot", [empties("spot")]) { $0.securing = [open] }
            #expect(try SuggestionReader.read(Den.json([longer(6, 21)]), facts).proposals.isEmpty)
            // Fewer hours open it less.
            #expect(try SuggestionReader.read(Den.json([longer(10, 20)]), facts).proposals.count == 1)
            let shelf = try self.facts(Den.shelf, [empties(nil)]) { $0.securing = [open] }
            #expect(try SuggestionReader.read(Den.json([add("Empty Den", "off")]), shelf).proposals.isEmpty)
        }
        let locks = try facts(Den.shelf, [empties(nil)]) { $0.securing = [Den.frontDoor(locked: true)] }
        let read = try SuggestionReader.read(Den.json([add("Empty Den", "off")]), locks)
        #expect(SuggestionChecks.lines(Den.plan(try #require(read.proposals.first).changes, locks)).contains { $0.isGood && $0.text == "Empty Den already sets: Front Door locked." })
    }

    // MARK: Longer hours (R11)

    @Test func longerHoursForOneThatsOffAreDropped() throws {
        let off = try facts("spot", [empties("spot")]) { $0.isEnabled = false }
        let read = try SuggestionReader.read(Den.json([longer(6, 21)]), off)
        #expect(read.proposals.isEmpty && read.dropped == ["Longer hours for Empty Den, which is turned off."])
        // Turned on too, it's as when it was on.
        let both = try SuggestionReader.read(Den.json([longer(6, 21), ["kind": "turnOnAutomation", "automation": "Empty Den"]]), off)
        #expect(both.proposals.map(\.changes) == [[.turnOn(automation: "empty")], [.new(start: Den.emptyDen.start, hours: Den.hours(6, 8), [.init(light: "spot", on: false)])]])
    }

    /// The card's count of times left on is the cause's.
    @Test func theCardAndTheCauseCountTheSame() throws {
        let facts = try facts("spot", [empties("spot")])
        #expect(facts.cause.day?.count == 3)
        #expect(SuggestionText.why(Den.plan([.hours(automation: "empty", Den.hours(6, 21))], facts)).first?.plain == "It was left on 3 times before Empty Den starts at 8 AM, for 3 h in all.")
    }

    /// T10: whatever turns it off today, even in some hours, leaves it to be turned on by hand.
    @Test func onIsDroppedForALightSomethingTurnsOff() throws {
        let on: [[String: Any]] = [["kind": "newAutomation", "start": "someoneDetected", "power": "on"]]
        // Like a ceiling light: Empty Den turns it off from 8 AM to 9 PM, and it's left on before that.
        let ceiling = try facts("spot", [empties("spot")])
        let read = try SuggestionReader.read(Den.answer([("A.", [longer(6, 21)]), ("B.", on)]), ceiling)
        #expect(read.proposals.map(\.changes) == [[.new(start: Den.emptyDen.start, hours: Den.hours(6, 8), off("spot"))]])
        #expect(read.dropped.contains { $0.contains("Empty Den turns it off already when the room empties") }, "\(read.dropped)")
        // Like a night light, which nothing turns off today: both, as two cards.
        let night = try SuggestionReader.read(Den.answer([("A.", [add("Empty Den", "off")]), ("B.", on)]), facts(Den.shelf, [empties(nil)]))
        #expect(night.proposals.count == 2 && night.proposals[1].changes.first?.settings.first?.on == true)
    }

    @Test func longerHoursForOnlyLightsStay() throws {
        var lights = empties("spot")
        lights.steps = [.init(channelID: "spot", on: false), .init(channelID: Den.lamp, on: false)]
        #expect(try SuggestionReader.read(Den.json([longer(6, 21)]), facts("spot", [lights])).proposals.map(\.changes) == [[.hours(automation: "empty", Den.hours(6, 21))]])
    }

    @Test func theMissedHoursKeepToTheDay() throws {
        func hours(_ times: [(hour: Int, minute: Int, seconds: Int)], _ from: Int = 8, _ to: Int = 20) throws -> [SuggestionHours] {
            var draft = empties("spot")
            draft.conditions = [.between(TimeOfDay(hour: from, minute: 0), TimeOfDay(hour: to, minute: 0))]
            let facts = try facts("spot", times, [draft])
            return SuggestionShaping.missedHours(facts.automations[0], facts)
        }
        #expect(try hours([(20, 10, 600)]) == [Den.hours(20, 21)] && hours([(20, 0, 600)]) == [Den.hours(20, 21)])
        #expect(try hours([(21, 50, 3600)]) == [Den.hours(20, 22)])
        // Both ends, and the night in neither.
        #expect(try hours([(7, 5, 600), (21, 5, 600), (23, 0, 600), (5, 50, 300)]) == [Den.hours(7, 8), Den.hours(20, 22)])
        #expect(try hours([(23, 0, 600)]).isEmpty && hours([(9, 0, 600)]).isEmpty && hours([(7, 0, 30)]).isEmpty)
        // Past midnight: from its end, or up to its start, whichever is shorter.
        #expect(try hours([(9, 30, 600)], 18, 8) == [Den.hours(8, 10)] && hours([(16, 30, 600)], 18, 8) == [Den.hours(16, 18)])
        let nights = try SuggestionReader.read(Den.json([longer(8, 23)]), facts("spot", [(23, 0, 600)], [empties("spot")]))
        #expect(nights.proposals.isEmpty && nights.dropped.first?.contains("wasn't left on by day") == true)
    }

    @Test func bothEndsAreToldApartOnTheCard() throws {
        let facts = try facts("spot", [(7, 5, 600), (21, 5, 600)], [empties("spot")])
        let read = try SuggestionReader.read(Den.json([["kind": "changeHours", "automation": "Empty Den", "anyHour": true]]), facts)
        // Two new automations are two cards (T0a), with names HomeKit takes and their hours in the titles.
        let cards = Suggestion.make(read.proposals.map { .init(changes: $0.changes, facts: [facts], notes: $0.notes) }, records: [:], roomID: Den.roomID, room: "Den", date: .now)
        #expect(cards.count == 2 && cards.allSatisfy { $0.changes.count == 1 })
        #expect(cards.compactMap(\.changes.first?.name) == ["Spot Off When Empty", "Spot Off When Empty 2"])
        #expect(Set(cards.map(\.title)).count == 2 && cards.allSatisfy { $0.title.hasPrefix("Turn Off Spot When Vacant, ") })
        #expect(cards.map(\.bars.count) == [2, 2])
    }

    /// What another automation already turns off wasn't missed.
    @Test func anotherAutomationsHoursArentMissed() throws {
        var early = empties("spot")
        (early.triggerID, early.name, early.conditions) = ("early", "Early Den", [.between(TimeOfDay(hour: 6, minute: 0), TimeOfDay(hour: 8, minute: 0))])
        let read = try SuggestionReader.read(Den.json([longer(6, 21)]), facts("spot", [empties("spot"), early]))
        #expect(read.proposals.isEmpty)
    }

    /// R13: two lights with the same missed hours are one card, with the note once.
    @Test func twoLightsWithTheSameMissedHoursAreOneCard() throws {
        var both = empties("spot")
        both.steps.append(.init(channelID: Den.lamp, on: false))
        let plans = try ["spot", Den.lamp].map { light in
            let facts = try facts(light, [both]), proposal = try #require(SuggestionReader.read(Den.json([longer(6, 21)]), facts).proposals.first)
            return SuggestionPlan(changes: proposal.changes, facts: [facts], notes: proposal.notes, fills: proposal.fills)
        }
        let cards = Suggestion.make(plans, records: [:], roomID: Den.roomID, room: "Den", date: .now)
        #expect(cards.count == 1 && cards[0].lights.count == 2 && cards[0].title == "Turn Off Spot and Floor Lamp When Vacant")
        #expect(cards[0].why.count { $0.contains("own hours stay as they are") } == 1)
        #expect(cards[0].changes.first?.lines.suffix(2) == ["Spot off", "Floor Lamp off"])
    }
}
