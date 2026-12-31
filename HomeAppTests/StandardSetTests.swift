import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// W2a - Standard Set, against a made-up home only.
@MainActor
struct StandardSetTests {
    private typealias Sample = SampleStandardSet

    private static let occupied = "standard-occupied", vacant = "standard-vacant", lampOff = "standard-lamp", evening = "standard-evening"
    private static let everything = "standard-everything"

    private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    private static func hours(_ from: TimeOfDay, _ to: TimeOfDay) -> SuggestionHours { SuggestionHours(from: from, to: to) }

    /// A home like the mockup's, a store for its choices, and the cards' store it shares a turn with.
    @MainActor private final class Den {
        let home: WritableHomeStore
        let standard: StandardSetStore
        let suggestions = SuggestionStore(file: nil)
        var pauses: [AutomationPauses] = []
        var recorded: [String: String] = [:]
        var forgotten: [String] = []
        let lamp: String, fan: String
        var roomID: String { home.room?.id ?? "" }

        init(homeMade: Bool = false, file: URL? = nil, _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws {
            var room = try #require(SampleHomeStore.otherRooms().first { $0.name == Sample.roomName })
            room = Sample.room(room)
            lamp = try #require(room.lights.first?.channels.first?.id)
            fan = try #require(room.air.first?.channels.first?.id)
            var drafts = Sample.drafts(lamp: lamp, fan: fan)
            change(&drafts)
            home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: room)
            if homeMade { home.homeMade = Sample.homeMade }
            standard = StandardSetStore(file: file)
        }

        func read() -> StandardRoom? {
            guard let room = home.room, let now = home.homeAutomations() else { return nil }
            return StandardRoom(room: room, home: now.marking(pauses), lights: SuggestionLight.all(in: room, choices: RoomChoices()),
                                vocabulary: AutomationVocabulary(room: room), alwaysMoves: StandardRoom.alwaysMoves(room, home), choices: standard.choices(in: roomID))
        }

        func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak)) }
        func hasPlan(_ row: StandardRow) -> Bool { read()?.plan(row) != nil }
        func make(_ plan: StandardPlan, role: AppRole = .setup) async {
            await standard.make(plan, in: home, role: role, suggestions: suggestions, read: read, record: { self.recorded[$0] = $1 }) { self.forgotten.append($0) }
        }
        /// Add on the folded row (W3).
        func add(_ plan: StandardPlan, role: AppRole = .setup) async {
            await standard.add(plan, in: home, role: role, suggestions: suggestions, read: read, record: { self.recorded[$0] = $1 }) { self.forgotten.append($0) }
        }
        func undo(role: AppRole = .setup) async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { return }
            await standard.undo(id, of: roomID, in: home, role: role, suggestions: suggestions, read: read) { self.recorded[$0] = $1 }
        }
        var result: StandardResult? { standard.results[roomID]?.last }
        func rows(_ tweaks: [StandardRow: StandardTweak] = [:]) -> [StandardPlan] { read()?.rows(tweaks) ?? [] }
        /// What the room's list does when it's drawn.
        func note(access: HomeAccess = .ready, isLoaded: Bool = true, at now: Date = .now) {
            if let room = read() { standard.note(room, access: access, isLoaded: isLoaded, now: now) }
        }
        /// How each automation reads, whatever its order.
        var readings: [String: SuggestionReading] { Dictionary(uniqueKeysWithValues: home.automations.map { ($0.id, SuggestionReading($0)) }) }
        var newID: String? { home.automations.first { $0.id.hasPrefix("made-") }?.id }
    }

    private static func index(_ drafts: [AutomationDraft], _ id: String) -> Int { drafts.firstIndex { $0.triggerID == id }! }

    // MARK: Each lights row's plan (G14 to G21)

    @Test func onlySetupInARoomWithAnOccupancySensorAndALight() throws {
        let den = try Den(), room = try #require(den.home.room), lights = SuggestionLight.all(in: room, choices: RoomChoices())
        #expect(StandardRoom.isShown(room, lights: lights, role: .setup))
        #expect(!StandardRoom.isShown(room, lights: lights, role: .everyday) && !StandardRoom.isShown(room, lights: lights, role: .kid))
        #expect(!StandardRoom.isShown(room, lights: [], role: .setup))
        var motion = room
        for index in motion.sensors.indices where motion.sensors[index].kind == .occupancy { motion.sensors[index].kind = .motion }
        // One with only a motion sensor has a day of its own (F30), but not a camera's.
        #expect(StandardRoom.isShown(motion, lights: lights, role: .setup))
        for index in motion.sensors.indices { motion.sensors[index].isCameras = true }
        #expect(!StandardRoom.isShown(motion, lights: lights, role: .setup))
        // There, Suggest Changes leaves nothing out either.
        let home = try #require(den.home.homeAutomations())
        #expect(home.locking(in: motion, StandardRoomChoices()).automations.allSatisfy { !$0.isLocked })
    }

    @Test func turnOffLightsPullsTheLightsOut() throws {
        let den = try Den(), plan = try den.plan(.lightsOff), new = try #require(plan.new)
        #expect(new.name == "Living Room - Turn Off Lights When Empty" && new.start == .presence(sensorID: Sample.sensor, detected: false))
        // 6 AM to 8:38 PM together, and Evening turns them on at 8:10.
        #expect(plan.hours == Self.hours(Self.time(6), Self.time(20, 10)) && new.conditions == [.between(Self.time(6), Self.time(20, 10))])
        #expect(plan.notes.contains { $0.contains("earliest start to the latest end") } && plan.notes.contains { $0.contains("Evening") })
        #expect(Set(new.steps.map(\.channelID)) == [den.lamp, Sample.strip, Sample.glow] && new.steps.allSatisfy { $0.on == false })
        #expect(plan.lights.filter { !$0.isIncluded }.map(\.name) == ["Fan Light"])
        #expect(plan.changes.map(\.id) == [Self.vacant, Self.lampOff] && plan.changes.map(\.isOn) == [true, false])
        #expect(plan.changes[0].draft.steps.map(\.channelID) == [den.fan, Sample.humidifier, Sample.purifier])
        // Emptied, it keeps its actions as they are (G18).
        #expect(plan.changes[1].kind == .turnOff && plan.changes[1].draft.steps == den.home[Self.lampOff]?.draft.steps)
    }

    @Test func aLightLeftOutStaysWhereItIs() throws {
        let den = try Den(), all = try den.plan(.lightsOff)
        let glow = try #require(all.lights.first { $0.name == "Humidifier Light" })
        let plan = try den.plan(.lightsOff, StandardTweak(lights: [glow.id: false]))
        #expect(plan.new?.steps.contains { $0.channelID == Sample.glow } == false)
        #expect(plan.changes.allSatisfy { $0.isOn && $0.draft.steps.contains { $0.channelID == Sample.glow } } && plan.changes.count == 2)
        // With none, there's nothing to make.
        let none = try den.plan(.lightsOff, StandardTweak(lights: Dictionary(uniqueKeysWithValues: all.lights.map { ($0.id, false) })))
        #expect(!none.isReady && none.changes.isEmpty)
    }

    @Test func turnOnLightsWaitsForTheDark() throws {
        let den = try Den(), plan = try den.plan(.lightsOn), new = try #require(plan.new)
        #expect(new.name == "Living Room - Turn On Lights When Occupied" && new.start == .presence(sensorID: Sample.sensor, detected: true))
        #expect(plan.hours == nil && new.conditions == [.dark(true)] && plan.notes.contains("The lights no longer come on in daylight."))
        #expect(new.steps == [.init(channelID: den.lamp, on: true, level: 70), .init(channelID: Sample.strip, on: true, level: 40)])
        #expect(plan.changes.map(\.id) == [Self.occupied] && plan.changes[0].draft.steps.map(\.channelID) == [den.fan, Sample.purifier])
    }

    @Test func aConditionOnDarknessCarriesOver() throws {
        let den = try Den { $0[Self.index($0, Self.occupied)].conditions = [.dark(true), .between(Self.time(7), Self.time(23))] }
        let plan = try den.plan(.lightsOn)
        #expect(plan.new?.conditions == [.between(Self.time(7), Self.time(23)), .dark(true)] && !plan.notes.contains("The lights no longer come on in daylight."))
    }

    @Test func withNothingToGoByEverythingStartsLeftOut() throws {
        let den = try Den { $0 = [] }, off = try den.plan(.lightsOff), on = try den.plan(.lightsOn)
        #expect(off.hours == StandardRoom.usualHours && on.hours == StandardRoom.usualHours && on.new?.conditions.last == .dark(true))
        for plan in [off, on] { #expect(plan.lights.count == 4 && plan.lights.allSatisfy { !$0.isIncluded } && !plan.isReady && plan.changes.isEmpty) }
        let lamp = try #require(on.lights.first)
        #expect(try den.plan(.lightsOn, StandardTweak(lights: [lamp.id: true])).new?.steps == [.init(channelID: den.lamp, on: true, level: 55)])
    }

    // MARK: Hours (G16)

    private func off(_ all: [(String, SuggestionHours?)]) throws -> StandardPlan {
        try Den { drafts in
            drafts = all.map { name, hours in
                AutomationDraft(triggerID: name, name: name, start: .presence(sensorID: Sample.sensor, detected: false),
                                conditions: hours.map { [.between($0.from, $0.to)] } ?? [], steps: [.init(channelID: Sample.strip, on: false)])
            }
        }.plan(.lightsOff)
    }

    @Test func hoursJoinOnlyWhereTheyTouch() throws {
        let touching = try off([("A", Self.hours(Self.time(6), Self.time(9))), ("B", Self.hours(Self.time(9), Self.time(14)))])
        #expect(touching.hours == Self.hours(Self.time(6), Self.time(14)) && touching.changes.count == 2)
        // Apart, the longest one's, and the other is left alone.
        let apart = try off([("A", Self.hours(Self.time(6), Self.time(8))), ("B", Self.hours(Self.time(10), Self.time(18)))])
        #expect(apart.hours == Self.hours(Self.time(10), Self.time(18)) && apart.changes.map(\.id) == ["B"] && apart.kept.map(\.id) == ["A"])
        // A third between them joins both.
        #expect(try off([("A", Self.hours(Self.time(6), Self.time(10))), ("B", Self.hours(Self.time(12), Self.time(18))), ("C", Self.hours(Self.time(9), Self.time(12)))]).hours
            == Self.hours(Self.time(6), Self.time(18)))
        // Any hour stays so.
        #expect(try off([("A", nil), ("B", Self.hours(Self.time(12), Self.time(18)))]).hours == nil)
        // Over midnight.
        #expect(try off([("A", Self.hours(Self.time(20), Self.time(1))), ("B", Self.hours(Self.time(0), Self.time(6)))]).hours == Self.hours(Self.time(20), Self.time(6)))
    }

    @Test func onlyAnEveningOneInsideTheHoursEndsThem() throws {
        func end(_ time: TimeOfDay) throws -> TimeOfDay? {
            try Den { $0[Self.index($0, Self.evening)].start = .time(time) }.plan(.lightsOff).hours?.to
        }
        #expect(try end(Self.time(18, 30)) == Self.time(18, 30))
        #expect(try end(Self.time(16, 30)) == Self.time(20, 38) && end(Self.time(21)) == Self.time(20, 38))
        // Turned on for a light this doesn't turn off, it says nothing about the hours.
        let other = try Den { drafts in
            let fanLight = SampleHomeStore.otherRooms()[0].lights.last!.channels[0].id
            drafts[Self.index(drafts, Self.evening)].steps = [.init(channelID: fanLight, on: true)]
        }
        #expect(try other.plan(.lightsOff).hours?.to == Self.time(20, 38))
    }

    @Test func hoursSetOnTheCardAreUsed() throws {
        let own = Self.hours(Self.time(7), Self.time(19)), plan = try Den().plan(.lightsOff, StandardTweak(hours: own))
        #expect(plan.hours == own && plan.new?.conditions == [.between(own.from, own.to)])
        #expect(try !Den().plan(.lightsOff, StandardTweak(hours: Self.hours(own.from, own.from))).isReady)
    }

    // MARK: Left alone (G6, G7, G15, G27)

    @Test func whatStartsLocked() throws {
        let den = try Den { drafts in
            var scene = drafts[0], elsewhere = drafts[0], part = drafts[0], button = drafts[0], reading = drafts[0]
            (scene.triggerID, scene.name, scene.lockedScene) = ("scene", "Scene", "Movie Night")
            (elsewhere.triggerID, elsewhere.name, elsewhere.changesOtherRooms) = ("elsewhere", "Elsewhere", true)
            (part.triggerID, part.name, part.unsupported) = ("part", "Part", ["a shortcut"])
            (button.triggerID, button.name, button.start) = ("button", "Button", .button(buttonID: "b", press: .single))
            (reading.triggerID, reading.name, reading.start) = ("reading", "Reading", .reading(sensorID: "r", above: true, value: 3))
            drafts += [scene, elsewhere, part, button, reading]
        }
        func lock(_ id: String) throws -> StandardLock { try #require(den.read()?.items.first { $0.id == id }).lock }
        for id in [Self.occupied, Self.vacant, Self.lampOff] { #expect(try lock(id) == .unlocked) }
        // A light turning off is read as a start now, and locked as the rest are (F3b, R17).
        for id in [Self.evening, "button", "reading", Self.everything] { #expect(try lock(id) == .locked) }
        for id in ["scene", "elsewhere", "part"] {
            // Those can't be unlocked, and say why.
            den.standard.setLocked(false, id, in: den.roomID)
            guard case .fixed(let why) = try lock(id) else { Issue.record("\(id) can be unlocked"); continue }
            #expect(!why.isEmpty)
        }
        den.standard.setLocked(false, Self.evening, in: den.roomID)
        #expect(try lock(Self.evening) == .unlocked)
        let plan = try den.plan(.lightsOn)
        #expect(plan.changes.map(\.id) == [Self.occupied] && Set(plan.kept.map(\.id)) == ["scene", "elsewhere", "part"])
    }

    @Test(arguments: ["locked", "dark", "days", "home", "limit", "turn off after", "paused", "stopped"]) func oneItCantTakeFromIsLeftAlone(_ what: String) async throws {
        let den = try Den { drafts in
            let index = Self.index(drafts, Self.vacant)
            switch what {
            case "dark": drafts[index].conditions.append(.dark(false))
            case "days": drafts[index].conditions.append(.days([2, 3]))
            case "home": drafts[index].conditions.append(.setInHome(index: 1, fingerprint: "x"))
            case "turn off after": drafts[index].turnOffAfterMinutes = 5
            default: break
            }
        }
        switch what {
        case "locked": den.standard.setLocked(true, Self.vacant, in: den.roomID)
        case "limit": den.home.edit(Self.vacant) { $0.limits = ["runs once"] }
        case "paused", "stopped": den.home.edit(Self.vacant) { $0.isEnabled = false }
        default: break
        }
        if what == "paused" { den.pauses = [AutomationPauses(triggers: [Self.vacant: .distantFuture])] }
        let plan = try den.plan(.lightsOff), before = den.readings[Self.vacant]
        #expect(plan.changes.map(\.id) == [Self.lampOff])
        // One that's stopped isn't in use, so there's nothing to say.
        #expect(plan.kept.map(\.id) == (what == "stopped" ? [] : [Self.vacant]))
        await den.make(plan)
        #expect(den.result?.state == .done && den.readings[Self.vacant] == before && !den.home.saves.contains { $0.draft.triggerID == Self.vacant })
    }

    @Test func suggestChangesLeavesThemAlone() throws {
        let den = try Den(), room = try #require(den.home.room)
        den.standard.setLocked(true, Self.vacant, in: den.roomID)
        let home = try #require(den.home.homeAutomations()).locking(in: room, den.standard.choices(in: den.roomID))
        #expect(Set(home.automations.filter(\.isLocked).map(\.id)) == [Self.vacant, Self.evening, Self.everything])
        func why(_ id: String) throws -> String? {
            let automation = try #require(home.automations.first { $0.id == id })
            let history = SuggestionDen.history(on: [Sample.strip: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
            let use = try #require(SuggestionDen.use(Sample.strip, history, now: SuggestionDen.at(6, 0)))
            return SuggestionFacts.Automation(automation, name: automation.name, use: use, sensors: [Sample.sensor], isEditable: true).whyLeftAlone
        }
        #expect(try why(Self.occupied) == nil && why(Self.vacant) != nil && why(Self.everything) != nil)
    }

    /// G29, in a room with no locks at all: people leaving, or a light turning off.
    @Test(arguments: ["addLight", "changeHours", "turnOnAutomation"]) func anUnreadableStartIsNeverChanged(_ kind: String) throws {
        var draft = SuggestionDen.emptyDen
        draft.start = .unknown("people leaving")
        let facts = try SuggestionDen.facts(SuggestionDen.lamp, home: SuggestionDen.home([SuggestionDen.automation(draft, on: false)]))
        try #require(facts.automations.count == 1 && facts.automations[0].whyLeftAlone != nil)
        let answer = try SuggestionDen.json([["kind": kind, "automation": facts.automations[0].name, "power": "on", "between": ["fromHour": 6, "toHour": 22]]])
        let result = try SuggestionReader.read(answer, facts)
        #expect(result.proposals.isEmpty && !result.dropped.isEmpty)
    }

    // MARK: Making it (G23 to G25)

    @Test(arguments: [AppRole.everyday, .kid]) func onlySetupWrites(_ role: AppRole) async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff), role: role)
        #expect(den.home.saves.isEmpty && den.result == nil)
        await den.make(try den.plan(.lightsOff))
        let saves = den.home.saves.count
        await den.undo(role: role)
        #expect(den.home.saves.count == saves && den.home.removals == 0 && den.result?.state == .done)
    }

    @Test func nothingIsWrittenByLooking() throws {
        let den = try Den(homeMade: true)
        _ = den.rows()
        den.note()
        den.standard.setLocked(true, Self.vacant, in: den.roomID)
        den.standard.open(.lightsOff, in: den.roomID)
        den.standard.tweak(.lightsOff, in: den.roomID) { $0.hours = Self.hours(Self.time(1), Self.time(2)) }
        for plan in den.rows() {
            den.standard.dismiss(plan)
            den.standard.bringBack(plan)
        }
        den.standard.leave(den.roomID)
        #expect(den.home.saves.isEmpty && den.home.removals == 0)
    }

    @Test func theNewOneComesFirstAndTheEmptyOneLast() async throws {
        let den = try Den(), before = den.readings
        await den.make(try den.plan(.lightsOff))
        #expect(den.home.saves.map(\.draft.name) == ["Living Room - Turn Off Lights When Empty", "Room Vacant", "Floor Lamp Off When Empty"])
        #expect(den.home.saves.map(\.enable) == [true, true, false] && den.home.saves.allSatisfy { !$0.draft.steps.isEmpty })
        #expect(den.result?.state == .done && den.result?.undo != nil && den.home[Self.lampOff]?.isEnabled == false)
        #expect(den.home[Self.lampOff]?.draft.steps == before[Self.lampOff]?.steps || den.readings[Self.lampOff]?.steps == before[Self.lampOff]?.steps)
        for id in [Self.occupied, Self.evening, Self.everything] { #expect(den.readings[id] == before[id]) }
        // Done, it isn't asked for again, and it's known by its ID and by its name.
        let newID = try #require(den.newID)
        #expect(!den.hasPlan(.lightsOff) && den.standard.choices(in: den.roomID).standard[newID] == .lightsOff)
        let listed = try #require(den.home.room?.automations.first { $0.id == den.newID })
        #expect(StandardKind.shownName(listed, in: "Living Room", known: [:]) == "Turn Off Lights")
        #expect(StandardKind.shownName(listed, in: "Office", known: [:]) == listed.name)
        #expect(den.recorded.keys.contains(newID) && den.suggestions.stepWriting == nil)
    }

    /// Whichever write is refused, everything reads as it did (G25).
    @Test(arguments: [(1, "make it"), (1, "change its actions"), (1, "turn it on"), (2, "change its actions"), (3, "turn it on")])
    func aRefusedWritePutsTheRestBack(_ save: Int, _ step: String) async throws {
        let den = try Den(), before = den.readings
        (den.home.refuses, den.home.refusesOn) = (step, save)
        await den.make(try den.plan(.lightsOff))
        #expect(den.readings == before && den.result?.state == .unchanged && den.result?.lines.last == "Nothing was changed.")
        #expect(den.result?.undo == nil && den.home.sets.isEmpty && den.standard.choices(in: den.roomID).standard.isEmpty)
        den.home.refuses = nil
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.state == .done)
    }

    @Test func whatCouldntBePutBackIsNamedAndTheLightsKeepAnAutomation() async throws {
        let den = try Den()
        // The third save is refused, and so is putting back the second.
        den.home.meanwhile = { home in home.refuses = home.saves.count == 3 ? "turn it on" : home.saves.count > 3 ? "change its actions" : nil }
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.state == .left && den.result?.undo == nil)
        #expect(den.result?.lines.contains { $0.hasPrefix("Left changed in Room Vacant: ") } == true)
        #expect(den.newID != nil && den.home[den.newID ?? ""]?.isEnabled == true && den.home[Self.lampOff]?.isEnabled == true)
        #expect(den.result?.lines.contains { $0.contains("Turn Off Lights When Empty stays in the home") } == true)
    }

    @Test func someoneElsesChangeInTheMiddleIsKept() async throws {
        let den = try Den()
        den.home.atTheEnd = { home in
            guard home.saves.count == 1 else { return }
            home.edit(Self.vacant) { $0.draft.conditions = [] }
        }
        await den.make(try den.plan(.lightsOff))
        #expect(den.home[Self.vacant]?.draft.conditions == [] && den.home[Self.vacant]?.draft.steps.count == 6)
        #expect(den.newID == nil && den.home.saves.count == 1 && den.result?.isCareful == true)
    }

    @Test(arguments: ["hours", "actions", "power", "gone", "another"]) func oneChangedSinceTheCardIsLeftAlone(_ what: String) async throws {
        let den = try Den(), plan = try den.plan(.lightsOff)
        switch what {
        case "hours": den.home.edit(Self.vacant) { $0.draft.conditions = [] }
        case "actions": den.home.edit(Self.vacant) { $0.draft.steps.removeLast() }
        case "power": den.home.edit(Self.lampOff) { $0.isEnabled = false }
        case "gone": den.home.set(den.home.automations.filter { $0.id != Self.vacant })
        default:
            var other = SuggestionDen.emptyDen
            (other.start, other.steps) = (.presence(sensorID: Sample.sensor, detected: false), [.init(channelID: Sample.strip, on: false)])
            den.home.set(den.home.automations + [SuggestionDen.automation(other)])
        }
        let before = den.readings, revision = den.standard.revision
        await den.make(plan)
        #expect(den.home.saves.isEmpty && den.readings == before && den.result?.state == .unchanged && den.standard.revision > revision)
    }

    /// A light someone dims while the card shows isn't a change to its automations.
    @Test func aDimmedLightDoesntStopIt() async throws {
        let den = try Den(), fanLight = try #require(den.plan(.lightsOn).lights.last)
        let plan = try den.plan(.lightsOn, StandardTweak(lights: [fanLight.id: true]))
        let index = try #require(den.home.room?.lights.firstIndex { $0.name == "Fan Light" })
        den.home.room?.lights[index].channels[0].level = 11
        await den.make(plan)
        #expect(den.result?.state == .done)
    }

    @Test func aNotRespondingLightStopsItFirst() async throws {
        let den = try Den(), plan = try den.plan(.lightsOff)
        den.home.room?.lights[0].reachable = false
        await den.make(plan)
        #expect(den.home.saves.isEmpty && den.result?.lines.first?.hasPrefix("Not responding: Floor Lamp") == true)
    }

    /// Stopped, or deleted in Home, while the old ones are written: they keep their lights.
    @Test(arguments: [(2, false), (3, false), (2, true)]) func theNewOneChangedMidwayPutsTheOldOnesBack(_ save: Int, _ isGone: Bool) async throws {
        let den = try Den(), before = den.readings
        den.home.atTheEnd = { home in
            guard home.saves.count == save, let id = home.automations.first(where: { $0.id.hasPrefix("made-") })?.id else { return }
            #expect(den.suggestions.isWriting(id))
            if isGone { home.set(home.automations.filter { $0.id != id }) } else { home.edit(id) { $0.isEnabled = false } }
        }
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.isCareful == true && den.result?.undo == nil)
        #expect(before.allSatisfy { den.readings[$0.key] == $0.value } && (den.newID == nil) == isGone)
    }

    @Test func aSceneThatStayedIsntCalledNothing() async throws {
        let den = try Den()
        (den.home.refuses, den.home.keepsSteps) = ("make it", true)
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.state == .left && den.result?.lines.contains("Nothing was changed.") == false && den.result?.lines.first?.contains("stayed in the home") == true)
        // Nor for one being converted.
        let other = try Den(homeMade: true)
        (other.home.refuses, other.home.keepsSteps) = ("change its actions", true)
        await other.make(try other.plan(.convert(Self.occupied)))
        #expect(other.result?.state == .left && other.result?.lines.contains("Nothing was changed.") == false)
    }

    @Test func aPauseLeftOverIsForgottenForTheOneTurnedOff() async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        #expect(den.forgotten == [Self.lampOff])
    }

    @Test func aRoundedLevelIsStillWhatWasAsked() async throws {
        let den = try Den()
        den.home.rounds = { $0 + 1 }
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.state == .done)
        den.home.rounds = { $0 - 1 }
        await den.undo()
        #expect(den.result?.state == .undone && den.home[Self.vacant]?.draft.steps.count == 6)
        // Further off isn't.
        den.home.rounds = { max(1, $0 / 2) }
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.isCareful == true && den.result?.state != .done)
    }

    @Test func aRefusedNextStepKeepsTheLastUndo() async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        let plan = try den.plan(.lightsOn)
        den.home.room?.lights[0].reachable = false
        await den.make(plan)
        #expect(den.standard.results[den.roomID]?.map(\.state) == [.done, .unchanged] && den.standard.results[den.roomID]?.first?.undo != nil)
    }

    @Test func onlyIncludedLightsEndTheHours() throws {
        let den = try Den(), all = try den.plan(.lightsOff)
        let out = all.lights.filter { ["Floor Lamp", "Light Strip"].contains($0.name) }
        #expect(try den.plan(.lightsOff, StandardTweak(lights: Dictionary(uniqueKeysWithValues: out.map { ($0.id, false) }))).hours?.to == Self.time(20, 38))
    }

    @Test func standardRowsShowTheirHours() async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        await den.make(try den.plan(.lightsOn))
        let vocabulary = AutomationVocabulary(room: try #require(den.home.room))
        let shown = try #require(den.home.room).automations.compactMap { StandardKind.shownHours($0, in: "Living Room", known: [:], vocabulary) }
        #expect(shown == [SuggestionText.hours(Self.hours(Self.time(6), Self.time(20, 10))), "Any hour, after sunset"])
    }

    // MARK: One turn (G27, G28)

    @Test func itSharesTheOneTurn() async throws {
        let den = try Den(), plan = try den.plan(.lightsOff)
        #expect(den.suggestions.beginEditorSave())
        await den.make(plan)
        #expect(den.home.saves.isEmpty)
        den.suggestions.endEditorSave()
        den.home.meanwhile = { _ in
            #expect(den.suggestions.isBusy && !den.suggestions.beginEditorSave() && den.suggestions.isWriting(Self.vacant) && !den.suggestions.isWriting(Self.evening))
            // Nor can its room's choices change under it.
            den.standard.setLocked(true, Self.vacant, in: den.roomID)
            den.standard.dismiss(plan)
        }
        async let first: Void = den.make(plan)
        async let again: Void = den.make(plan)
        _ = await (first, again)
        #expect(den.home.saves.count == 3 && den.result?.state == .done && !den.suggestions.isBusy && den.standard.choices(in: den.roomID).locks.isEmpty)
    }

    @Test func suggestionsAboutWhatChangedAreRemoved() async throws {
        let den = try Den(), room = try #require(den.home.room), home = try #require(den.home.homeAutomations())
        let light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.name == "Fan Light" })
        let history = SuggestionDen.history(on: [light.id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
        let use = try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0)))
        let facts = SuggestionFacts.make(light, use: use, in: room, home: home)
        let plans = [Self.vacant, Self.occupied].map { SuggestionPlan(changes: [.add(automation: $0, [.init(light: light.id, on: $0 == Self.occupied)])], facts: [facts]) }
        den.suggestions.replace([light.id], in: room.id, isRoom: true, with: Suggestion.make(plans, records: [:], roomID: room.id, room: room.name, date: .now))
        try #require(den.suggestions.suggestions.count == 2)
        await den.make(try den.plan(.lightsOff))
        #expect(den.suggestions.suggestions.map(\.automationID) == [Self.occupied])
    }

    // MARK: Undo (G26)

    @Test func undoPutsTheOldOnesBackFirst() async throws {
        let den = try Den(), before = den.readings
        await den.make(try den.plan(.lightsOff))
        den.home.meanwhile = { home in #expect(home.automations.contains { $0.id.hasPrefix("made-") }) }
        await den.undo()
        #expect(den.readings == before && den.home.removals == 1 && den.result?.state == .undone && den.home.sets.isEmpty)
        #expect(den.standard.choices(in: den.roomID).standard.isEmpty && den.hasPlan(.lightsOff))
    }

    @Test(arguments: ["old", "new", "gone"]) func undoAfterAChangeDoesNothing(_ what: String) async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        let new = try #require(den.newID)
        switch what {
        case "old": den.home.edit(Self.vacant) { $0.draft.conditions = [] }
        case "new": den.home.edit(new) { $0.isEnabled = false }
        default: den.home.set(den.home.automations.filter { $0.id != Self.vacant })
        }
        let now = den.readings, saves = den.home.saves.count
        await den.undo()
        #expect(den.readings == now && den.home.saves.count == saves && den.home.removals == 0)
        #expect(den.result?.lines.first?.contains("Undo did nothing") == true && den.result?.isCareful == true && den.result?.title == "Not Undone")
    }

    @Test func undoThatIsRefusedKeepsTheNewOneAndCanGoOn() async throws {
        let den = try Den(), before = den.readings
        await den.make(try den.plan(.lightsOff))
        // Its first save works, and its second doesn't.
        (den.home.refuses, den.home.refusesOn) = ("change its actions", 5)
        await den.undo()
        #expect(den.result?.state == .left && den.newID != nil && den.home.removals == 0 && den.result?.undo?.changes.map(\.id) == [Self.vacant])
        den.home.refuses = nil
        await den.undo()
        #expect(den.readings == before && den.result?.state == .undone)
    }

    // MARK: The line after a change (H7)

    @Test func thePlainLineGoesWithTheRoomAndTheRestStay() async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        #expect(den.result?.isPlain == true && den.result?.title == "Set up" && den.result?.under == den.newID && den.result?.group == .empty)
        // Something else changed: one line at a time.
        await den.make(try den.plan(.lightsOn))
        #expect(den.standard.results[den.roomID]?.map(\.row) == [.lightsOn])
        den.standard.leave(den.roomID)
        #expect(den.result == nil)
        let look = StandardResult(row: .lightsOff, group: .empty, state: .left, lines: ["Look"])
        den.standard.add(look, in: den.roomID)
        den.standard.leave(den.roomID)
        #expect(den.result == look)
        den.standard.finish(look.id, in: den.roomID)
        #expect(den.result == nil)
    }

    // MARK: Which rows there are (H1 to H4, H8, H11)

    @Test func eachRowIsInItsGroup() throws {
        let rows = try Den(homeMade: true).rows()
        // One for each group, and its lights row waits for it.
        #expect(rows.map(\.row) == [.convert(Self.occupied), .convert(Self.lampOff)])
        #expect(rows.map(\.group) == [.someoneHere, .empty] && rows.map(\.under) == [Self.occupied, Self.lampOff])
        let lights = try Den().rows()
        #expect(lights.map(\.row) == [.lightsOn, .lightsOff] && lights.map(\.group) == [.someoneHere, .empty] && lights.allSatisfy { $0.under == nil })
        #expect(lights.map(\.title) == ["Turn On Lights After Sunset", "Turn Off Lights in One Automation"])
        #expect(lights[1].say == ["The Floor Lamp, Light Strip, and Humidifier Light turn off when it’s empty, \(SuggestionText.hours(Self.hours(Self.time(6), Self.time(20, 10))))."])
        // A room with none still shows what's missing (H2).
        #expect(try Den { $0 = [] }.rows().map(\.row) == [.lightsOn, .lightsOff])
    }

    @Test func aConversionIsItsOwnTapAndCantBeUndone() async throws {
        let den = try Den(homeMade: true), before = den.readings, plan = try den.plan(.convert(Self.occupied))
        #expect(plan.changes.count == 1 && plan.changes[0].draft.sceneName == "Living Room Occupied" && plan.say.first?.hasPrefix("Room Occupied was made in the Home app.") == true)
        await den.make(plan)
        #expect(den.home.saves.count == 1 && den.home.homeMade == [Self.vacant, Self.lampOff] && den.readings == before)
        #expect(den.result?.title == "Converted to a scene" && den.result?.undo == nil && den.result?.under == Self.occupied)
        // That group goes on to its lights; the other still waits for its next one.
        #expect(den.rows().map(\.row) == [.lightsOn, .convert(Self.lampOff)])
        await den.make(try den.plan(.convert(Self.lampOff)))
        #expect(den.rows().map(\.row) == [.lightsOn, .convert(Self.vacant)])
    }

    @Test func aRefusedConversionChangesNothing() async throws {
        let den = try Den(homeMade: true), before = den.readings
        den.home.refuses = "change its actions"
        await den.make(try den.plan(.convert(Self.lampOff)))
        #expect(den.readings == before && den.home.homeMade == Sample.homeMade && den.result?.state == .unchanged && den.result?.under == Self.lampOff)
        #expect(den.hasPlan(.convert(Self.lampOff)))
    }

    @Test func aDismissedConversionIsLeftToHome() async throws {
        let den = try Den(homeMade: true), before = den.readings
        den.standard.dismiss(try den.plan(.convert(Self.lampOff)))
        let room = try #require(den.read()), item = try #require(room.items.first { $0.id == Self.lampOff })
        #expect(item.lock == .locked && room.isLeftToHome(item) && room.dismissedRows().map(\.row) == [.convert(Self.lampOff)])
        await den.make(try den.plan(.convert(Self.vacant)))
        // The lights row neither waits for it nor takes from it.
        let lights = try den.plan(.lightsOff)
        #expect(!lights.changes.contains { $0.id == Self.lampOff })
        await den.make(lights)
        #expect(den.result?.state == .done && den.readings[Self.lampOff] == before[Self.lampOff] && den.home.homeMade.contains(Self.lampOff))
        // Unlocking brings it back, as Bring Back does.
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first))
        #expect(den.hasPlan(.convert(Self.lampOff)) && den.read()?.dismissedRows().isEmpty == true)
        den.standard.setLocked(true, Self.lampOff, in: den.roomID)
        #expect(!den.hasPlan(.convert(Self.lampOff)))
        den.standard.setLocked(false, Self.lampOff, in: den.roomID)
        #expect(den.hasPlan(.convert(Self.lampOff)))
    }

    @Test func aDismissedLightsRowComesBack() throws {
        let den = try Den(), plan = try den.plan(.lightsOff)
        den.standard.dismiss(plan)
        #expect(den.rows().map(\.row) == [.lightsOn] && den.read()?.dismissedRows().map(\.row) == [.lightsOff])
        den.standard.bringBack(plan)
        #expect(den.rows().map(\.row) == [.lightsOn, .lightsOff])
    }

    @Test func aReplacedOneSaysSo() async throws {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        let room = try #require(den.read()), items = room.items
        #expect(items.filter { room.replacement(for: $0, items) != nil }.map(\.id) == [Self.lampOff])
        #expect(room.replacement(for: try #require(items.first { $0.id == Self.lampOff }), items) == .lightsOff)
        // The standard one comes first in its group.
        let known = room.choices.standard
        let empty = StandardRoom.groups(room.room.automations) { known[$0.id] != nil }.first { $0.group == .empty }
        #expect(empty?.automations.first?.id == den.newID)
    }

    // MARK: Usage suggestions a row covers (H9)

    private static func facts(_ den: Den, _ name: String) throws -> SuggestionFacts {
        let room = try #require(den.home.room), light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.name == name })
        let home = try #require(den.home.homeAutomations()).locking(in: room, den.standard.choices(in: den.roomID))
        let history = SuggestionDen.history(on: [light.id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
        return .make(light, use: try #require(SuggestionDen.use(light.id, history, now: SuggestionDen.at(6, 0))), in: room, home: home)
    }

    private static func suggest(_ den: Den, _ changes: [(String, SuggestionChange)]) throws -> [Suggestion] {
        let plans = try changes.map { SuggestionPlan(changes: [$1], facts: [try facts(den, $0)]) }
        return Suggestion.make(plans, records: [:], roomID: den.roomID, room: "Living Room", date: .now)
    }

    private static func off(_ light: String) -> SuggestionChange {
        .new(start: .presence(sensorID: Sample.sensor, detected: false), hours: hours(time(20), time(22)), [.init(light: light, on: false)])
    }

    /// Round 1's: a saved suggestion for a new automation, about a light Turn Off Lights has now.
    @Test func aSavedNewAutomationGoesWithTurnOffLights() async throws {
        let den = try Den()
        let atNight = SuggestionChange.new(start: .time(Self.time(23)), hours: nil, [.init(light: Sample.strip, on: false)])
        den.suggestions.replace([], in: den.roomID, isRoom: true, with: try Self.suggest(den, [("Light Strip", Self.off(Sample.strip)), ("Light Strip", atNight)]))
        try #require(den.suggestions.suggestions.count == 2)
        let ids = den.suggestions.suggestions.map(\.id)
        // While the row waits it's only hidden; another start isn't its business.
        let covered = try #require(den.read()).covered(den.suggestions.suggestions)
        #expect(covered == [ids[0]])
        den.suggestions.setCovered(covered, in: den.roomID)
        #expect(den.suggestions.waiting(in: den.roomID, role: .setup).map(\.id) == [ids[1]] && den.suggestions.suggestions.count == 2)
        // Behind a conversion too.
        let other = try Den(homeMade: true)
        #expect(other.read()?.covered(try Self.suggest(other, [("Light Strip", Self.off(Sample.strip))])).count == 1)
        // Dismissed, the row covers nothing.
        den.standard.dismiss(try den.plan(.lightsOff))
        #expect(den.read()?.covered(den.suggestions.suggestions).isEmpty == true)
        den.standard.change(den.roomID) { $0.dismissed = [] }
        await den.make(try den.plan(.lightsOff))
        #expect(den.suggestions.suggestions.map(\.id) == [ids[1]])
        // One that turns up after it is covered by the automation.
        #expect(den.read()?.covered(try Self.suggest(den, [("Light Strip", Self.off(Sample.strip))])).count == 1)
    }

    @Test func aSetupOnlyRemovesItsOwnSide() async throws {
        let den = try Den()
        let on = SuggestionChange.new(start: .presence(sensorID: Sample.sensor, detected: true), hours: nil, [.init(light: Sample.glow, on: true)])
        den.suggestions.replace([], in: den.roomID, isRoom: true, with: try Self.suggest(den, [("Humidifier Light", on)]))
        await den.make(try den.plan(.lightsOff))
        // Turn On Lights starts with that light left out, so what's suggested about it shows.
        #expect(den.suggestions.suggestions.count == 1 && den.read()?.covered(den.suggestions.suggestions).isEmpty == true)
    }

    @Test func aLightTheRowLeavesOutKeepsItsSuggestion() async throws {
        let den = try Den(), light = try Self.facts(den, "Fan Light").light.id
        den.suggestions.replace([], in: den.roomID, isRoom: true, with: try Self.suggest(den, [("Fan Light", Self.off(light)),
            ("Light Strip", .new(start: .presence(sensorID: Sample.sensor, detected: false), hours: Self.hours(Self.time(9), Self.time(11)), [.init(light: Sample.strip, on: false)]))]))
        try #require(den.suggestions.suggestions.count == 2)
        let ids = den.suggestions.suggestions.map(\.id)
        #expect(den.read()?.covered(den.suggestions.suggestions) == [ids[1]])
        await den.make(try den.plan(.lightsOff))
        #expect(den.suggestions.suggestions.map(\.id) == [ids[0]] && den.read()?.covered(den.suggestions.suggestions).isEmpty == true)
        // Left out by hand, a light keeps its own too.
        let other = try Den()
        other.suggestions.replace([], in: other.roomID, isRoom: true, with: try Self.suggest(other, [("Light Strip", Self.off(Sample.strip))]))
        await other.make(try other.plan(.lightsOff, StandardTweak(lights: [Sample.strip: false])))
        #expect(other.result?.state == .done && other.suggestions.suggestions.count == 1)
        // With nothing in the room yet, every light starts left out, so nothing is hidden.
        let empty = try Den { $0 = [] }
        #expect(empty.read()?.covered(try Self.suggest(empty, [("Light Strip", Self.off(Sample.strip))])).isEmpty == true)
    }

    @Test func oneThatWouldConvertWaitsForTheConvertRow() async throws {
        let den = try Den(homeMade: true), light = try Self.facts(den, "Fan Light").light.id
        den.standard.dismiss(StandardPlan(row: .lightsOff, group: .empty, under: nil, roomID: den.roomID, roomName: "Living Room"))
        let add = SuggestionChange.add(automation: Self.vacant, [.init(light: light, on: false)])
        den.suggestions.replace([], in: den.roomID, isRoom: true, with: try Self.suggest(den, [("Fan Light", add)]))
        let card = try #require(den.suggestions.suggestions.first)
        #expect(card.draft?.isMoving == true && den.read()?.covered([card]) == [card.id])
        await den.suggestions.make(card.id, in: den.home, role: .setup, pauses: { [] }) { _, _ in }
        #expect(den.home.saves.isEmpty && den.home.homeMade == Sample.homeMade)
    }

    /// Where the list puts each one (H1).
    @Test func suggestionsGoToTheirPlace() throws {
        let den = try Den(), light = try Self.facts(den, "Fan Light").light.id, listed = try #require(den.home.room).automations
        let cards = try Self.suggest(den, [("Fan Light", .add(automation: Self.vacant, [.init(light: light, on: false)])),
                                           ("Light Strip", Self.off(Sample.strip)),
                                           ("Light Strip", .new(start: .time(Self.time(23)), hours: nil, [.init(light: Sample.strip, on: false)]))])
        #expect(cards.map { AutomationList.place(of: $0, listed) } == [.under(Self.vacant), .end(.empty), .end(.time)])
    }

    // MARK: One automation for each start (H10)

    private func setUp() async throws -> Den {
        let den = try Den()
        await den.make(try den.plan(.lightsOff))
        await den.make(try den.plan(.lightsOn))
        try #require(den.home.automations.filter { $0.id.hasPrefix("made-") }.count == 2)
        return den
    }

    private func answer(_ den: Den, _ light: String, _ change: [String: Any]) throws -> SuggestionReader.Result {
        try SuggestionReader.read(SuggestionDen.json([change]), try Self.facts(den, light))
    }

    @Test func aNewOneBecomesHoursOrALight() async throws {
        let den = try await setUp(), standard = try #require(den.home.automations.first { $0.name.contains("Turn Off") })
        let empties: [String: Any] = ["kind": "newAutomation", "start": "roomEmpties", "power": "off"]
        // In it: longer hours, and never past Evening at 8:10 PM.
        let early = try answer(den, "Light Strip", empties.merging(["between": ["fromHour": 5, "toHour": 9]]) { $1 })
        #expect(early.proposals.map(\.changes) == [[.hours(automation: standard.id, Self.hours(Self.time(5), Self.time(20, 10)))]])
        let late = try answer(den, "Light Strip", empties.merging(["between": ["fromHour": 20, "toHour": 23]]) { $1 })
        #expect(late.proposals.isEmpty && !late.dropped.isEmpty)
        let both = try answer(den, "Light Strip", empties.merging(["between": ["fromHour": 4, "toHour": 23]]) { $1 })
        #expect(both.proposals.map(\.changes) == [[.hours(automation: standard.id, Self.hours(Self.time(4), Self.time(20, 10)))]])
        // Its own hours keep to that too.
        let own = try answer(den, "Light Strip", ["kind": "changeHours", "automation": standard.name, "between": ["fromHour": 6, "toHour": 23]])
        #expect(own.proposals.isEmpty)
        // Not in it: added.
        let added = try answer(den, "Fan Light", empties.merging(["between": ["fromHour": 8, "toHour": 18]]) { $1 })
        let light = try Self.facts(den, "Fan Light").light.id
        #expect(added.proposals.map(\.changes) == [[.add(automation: standard.id, [.init(light: light, on: false)])]])
        // To another automation with that start: to this one as well.
        let vacant = try answer(den, "Fan Light", ["kind": "addLight", "automation": "Room Vacant", "power": "off"])
        #expect(vacant.proposals.map(\.changes) == added.proposals.map(\.changes))
        // Locked, it's left alone, and there's still no second one.
        den.standard.setLocked(true, standard.id, in: den.roomID)
        #expect(try answer(den, "Fan Light", empties).proposals.isEmpty)
    }

    @Test func aSecondOneIsRefusedWhenItsMade() async throws {
        let den = try await setUp()
        let card = try #require(try Self.suggest(den, [("Fan Light", Self.off(try Self.facts(den, "Fan Light").light.id))]).first)
        den.suggestions.replace([], in: den.roomID, isRoom: true, with: [card])
        let saves = den.home.saves.count
        await den.suggestions.make(card.id, in: den.home, role: .setup, pauses: { [] }) { _, _ in }
        #expect(den.home.saves.count == saves && den.suggestions[card.id]?.outcome?.state == .unchanged)
    }

    // MARK: New devices (H12 to H15)

    private static let desk = Sample.device(Sample.desk, "Desk Lamp", .light, level: 55), shelf = Sample.device("shelf", "Shelf Light", .light, level: 20)
    private static let tower = Sample.device(Sample.tower, "Tower Fan", .fan, level: 40)

    /// Both set up and looked at long ago.
    private func known() async throws -> (den: Den, on: String, off: String) {
        let den = try await setUp()
        den.note(at: .distantPast)
        return (den, try #require(den.home.automations.first { $0.name.contains("Turn On") }).id, try #require(den.home.automations.first { $0.name.contains("Turn Off") }).id)
    }

    @Test func aNewLightIsAddedAndUndone() async throws {
        let (den, on, off) = try await known()
        #expect(den.rows().isEmpty)
        den.home.room?.lights.append(Self.desk)
        den.note()
        #expect(den.rows().map(\.row) == [.add(on), .add(off)] && den.rows().map(\.under) == [on, off] && den.rows().allSatisfy { $0.title == "Add Desk Lamp" })
        // Its other lights are at 70 and 40, so it's as a new step is.
        #expect(try den.plan(.add(on)).changes[0].draft.steps.last == .init(channelID: Sample.desk, on: true, level: 55))
        #expect(try den.plan(.add(off)).say.first == "The Desk Lamp is new in this room, and nothing turns it off.")
        let before = den.readings, saves = den.home.saves.count
        await den.make(try den.plan(.add(off)))
        #expect(den.home.saves.count == saves + 1 && den.home[off]?.draft.steps.last == .init(channelID: Sample.desk, on: false))
        #expect(den.result?.title == "Desk Lamp added" && den.result?.isPlain == true && den.rows().map(\.row) == [.add(on)])
        await den.undo()
        #expect(den.readings == before && den.result?.state == .undone && den.rows().map(\.row) == [.add(on), .add(off)])
        // Refused, everything reads as it did and the row stays.
        den.home.refuses = "change its actions"
        await den.make(try den.plan(.add(on)))
        #expect(den.readings == before && den.result?.state == .unchanged && den.hasPlan(.add(on)))
    }

    @Test func itTakesTheOthersLevelWhenTheyHaveOne() async throws {
        let (den, on, _) = try await known()
        den.home.edit(on) { for index in $0.draft.steps.indices { $0.draft.steps[index].level = 35 } }
        den.home.room?.lights.append(Self.desk)
        #expect(try den.plan(.add(on)).changes[0].draft.steps.last?.level == 35)
    }

    /// F62: on a plug, one the room knew already isn't new. One plugged in now is, and only turned on, though its others have a level.
    @Test func aPlugShownAsALightIsNewOnlyOnce() async throws {
        let (den, on, off) = try await known()
        den.home.edit(on) { for index in $0.draft.steps.indices { $0.draft.steps[index].level = 35 } }
        func plug(_ id: String) -> Device {
            Device(id: id + "-device", name: "Corner Lamp", kind: .outlet, reachable: true, unreachableSince: nil,
                   channels: [Channel(id: id, name: "Corner Lamp", isOn: false, level: nil, canBeFan: true, lightByDefault: true, hardware: .plug)])
        }
        den.home.room?.lights.append(plug("corner"))
        #expect(den.rows().map(\.row) == [.add(on), .add(off)])
        #expect(try den.plan(.add(on)).changes[0].draft.steps.last == .init(channelID: "corner", on: true))
        let room = try #require(den.home.room)
        #expect(StandardRoom.deviceIDs(room).contains("corner"))
        var read = try #require(den.read())
        read.choices.known = StandardRoom.deviceIDs(room)
        #expect(read.rows().isEmpty)
    }

    /// F49: a dimmer that's off reports 0%. A picked level goes before the others', and is what's saved.
    @Test func aNewDimmerThatsOffGetsALevelThatsSeenFirst() async throws {
        let (den, on, off) = try await known()
        var desk = Self.desk
        (desk.channels[0].level, desk.channels[0].isOn) = (0, false)
        den.home.room?.lights.append(desk)
        den.note()
        #expect(try den.plan(.add(on)).lights.map(\.level) == [70] && den.plan(.add(on)).changes[0].draft.steps.last?.level == 70)
        // Its + opens the row, as its level hasn't been seen. Turning one off has none.
        let saves = den.home.saves.count
        await den.add(try den.plan(.add(on)))
        #expect(den.home.saves.count == saves && den.standard.opened[den.roomID] == .add(on))
        #expect(try den.plan(.add(off)).addsAsShown && den.plan(.add(off)).lights.allSatisfy { $0.level == nil })
        den.home.edit(on) { for index in $0.draft.steps.indices { $0.draft.steps[index].level = 35 } }
        #expect(try den.plan(.add(on)).lights.map(\.level) == [35])
        let picked = try den.plan(.add(on), StandardTweak(levels: [Sample.desk: 60]))
        #expect(picked.lights.map(\.level) == [60])
        await den.make(picked)
        #expect(den.home[on]?.draft.steps.last == .init(channelID: Sample.desk, on: true, level: 60))
    }

    /// F49, for Turn On Lights.
    @Test func turnOnLightsSetsALevelForADimmerThatsOff() throws {
        let den = try Den { $0 = [] }
        den.home.room?.lights[0].channels[0].level = 0
        den.home.room?.lights[0].channels[0].isOn = false
        func plan(_ level: Int?) throws -> StandardPlan { try den.plan(.lightsOn, StandardTweak(lights: [den.lamp: true], levels: level.map { [den.lamp: $0] } ?? [:])) }
        #expect(try plan(nil).new?.steps == [.init(channelID: den.lamp, on: true, level: 70)] && plan(nil).lights.first?.level == 70)
        #expect(try plan(45).new?.steps == [.init(channelID: den.lamp, on: true, level: 45)] && !plan(45).addsAsShown)
    }

    @Test func twoNewLightsShareARow() async throws {
        let (den, on, off) = try await known()
        den.home.room?.lights += [Self.desk, Self.shelf]
        let plan = try den.plan(.add(off))
        #expect(plan.title == "Add 2 Lights" && plan.lights.map(\.name) == ["Desk Lamp", "Shelf Light"] && plan.changes[0].draft.steps.count == 5)
        // The one left out can be brought back.
        await den.make(try den.plan(.add(off), StandardTweak(lights: ["shelf": false])))
        #expect(den.home[off]?.draft.steps.contains { $0.channelID == "shelf" } == false && den.home[off]?.draft.steps.contains { $0.channelID == Sample.desk } == true)
        #expect(den.result?.title == "Desk Lamp added" && !den.hasPlan(.add(off)))
        #expect(den.read()?.dismissedRows().map(\.title) == ["Add Shelf Light"])
        #expect(try !den.plan(.add(on), StandardTweak(lights: [Sample.desk: false, "shelf": false])).isReady)
    }

    @Test func aNewFanGoesToTheOneThatSetsAir() async throws {
        let (den, _, _) = try await known()
        den.home.room?.air.append(Self.tower)
        #expect(den.rows().map(\.row) == [.add(Self.occupied), .add(Self.vacant)] && den.rows().allSatisfy { $0.title == "Add Tower Fan" })
        #expect(try den.plan(.add(Self.vacant)).changes[0].draft.steps.last == .init(channelID: Sample.tower, on: false))
        #expect(try den.plan(.add(Self.occupied)).changes[0].draft.steps.last == .init(channelID: Sample.tower, on: true, level: 40))
        let before = den.readings
        await den.make(try den.plan(.add(Self.vacant)))
        #expect(den.result?.title == "Tower Fan added" && den.home[Self.vacant]?.draft.steps.last == .init(channelID: Sample.tower, on: false))
        #expect(den.rows().map(\.row) == [.add(Self.occupied)])
        await den.undo()
        #expect(den.readings == before && den.rows().count == 2)
        den.home.refuses = "change its actions"
        await den.make(try den.plan(.add(Self.vacant)))
        #expect(den.readings == before && den.result?.state == .unchanged && den.rows().count == 2)
        den.home.refuses = nil
        // Locked, or two that could take it: no row.
        den.standard.setLocked(true, Self.vacant, in: den.roomID)
        #expect(den.rows().map(\.row) == [.add(Self.occupied)])
        var twin = try #require(den.home[Self.occupied]?.draft)
        (twin.triggerID, twin.name) = ("twin", "Twin")
        den.home.set(den.home.automations + [SuggestionDen.automation(twin)])
        #expect(den.rows().isEmpty)
    }

    @Test func dismissedOrSetAlreadyItIsntNew() async throws {
        let (den, on, off) = try await known()
        den.home.room?.lights.append(Self.desk)
        let plan = try den.plan(.add(off))
        den.standard.dismiss(plan)
        #expect(den.rows().map(\.row) == [.add(on)] && den.read()?.dismissedRows().map(\.row) == [.add(off)])
        den.standard.bringBack(plan)
        #expect(den.hasPlan(.add(off)))
        // Added in the editor, then taken out again: that was someone's own choice.
        den.home.edit(off) { $0.draft.steps.append(.init(channelID: Sample.desk, on: false)) }
        den.note()
        den.home.edit(off) { $0.draft.steps.removeLast() }
        #expect(den.rows().map(\.row) == [.add(on)])
    }

    @Test func aFirstLookOrAHalfLoadedHomeHasNoNewDevices() async throws {
        let den = try await setUp(), all = try #require(den.home.room), start = Date.now
        // Not loaded, or nothing in it: that's not a look.
        den.note(isLoaded: false, at: start)
        den.note(access: .waiting, at: start)
        den.home.room?.lights = []
        den.note(at: start)
        #expect(den.standard.choices(in: den.roomID).known == nil)
        // One light in, the rest a moment later.
        den.home.room = all
        den.home.room?.lights.removeLast(2)
        den.note(at: start)
        den.home.room = all
        den.note(at: start.addingTimeInterval(60))
        #expect(den.rows().isEmpty)
        // Gone for a while, or not responding, and back.
        let later = start.addingTimeInterval(86_400)
        den.home.room?.lights.removeLast()
        den.note(at: later)
        den.home.room = all
        for index in all.lights.indices { den.home.room?.lights[index].reachable = false }
        den.note(at: later)
        #expect(den.rows().isEmpty)
        den.home.room = all
        den.home.room?.lights.append(Self.desk)
        den.note(at: later)
        #expect(den.rows().count == 2)
    }

    @Test func anAccessoryListedWithoutItsServicesIsKnown() async throws {
        let den = try await setUp(), id = UUID()
        den.home.room?.accessoryIdentities.append(RoomAccessoryIdentity(id: id, name: "Desk Lamp", reachable: false))
        let fan = UUID()
        den.home.room?.accessoryIdentities.append(RoomAccessoryIdentity(id: fan, name: "Tower Fan", reachable: false))
        den.note(at: .distantPast)
        var desk = Self.desk
        desk.id = id.uuidString
        den.home.room?.lights.append(desk)
        // A fan's row has the accessory's ID with "-air" after it.
        var tower = Self.tower
        tower.id = fan.uuidString + "-air"
        den.home.room?.air.append(tower)
        den.note()
        #expect(den.rows().isEmpty)
    }

    // MARK: What's kept (H16, H17)

    @Test func choicesAreKeptPerRoomAndAcrossLaunches() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "rooms.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        let den = try Den(file: file), id = den.roomID
        den.standard.setLocked(true, "a", in: id)
        den.standard.dismiss(try den.plan(.lightsOff))
        den.note()
        let again = StandardSetStore(file: file)
        #expect(again.choices(in: id).locks == ["a": true] && again.choices(in: id).dismissed == [.lightsOff] && again.choices(in: id).known?.isEmpty == false)
        #expect(again.choices(in: "attic") == StandardRoomChoices() && again.results.isEmpty)
        // Closed in the middle of a write.
        den.standard.change(id) { $0.unfinished = ["Room Vacant"] }
        let after = StandardSetStore(file: file), look = try #require(after.results[id]?.first)
        #expect(look.lines == ["The app closed before this finished. Check Room Vacant in the Home app."] && !look.isPlain)
        after.finish(look.id, in: id)
        #expect(StandardSetStore(file: file).results.isEmpty)
    }

    @Test func roundOnesFileCarriesOver() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), file = folder.appending(path: "rooms.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"den":{"locks":{"a":true},"dismissed":["scenes","lightsOff","air"],"isFolded":true,"standard":{"b":"lightsOn","c":"airEmpty"}}}"#.utf8).write(to: file)
        let choices = StandardSetStore(file: file).choices(in: "den")
        #expect(choices.locks == ["a": true] && choices.dismissed == [.lightsOff] && choices.standard == ["b": .lightsOn, "c": .airEmpty] && choices.known == nil)
    }

    // MARK: Quick Add (W3, A1 to A6)

    /// The same writes, result and Undo as the opened row's button.
    @Test(arguments: [StandardRow.lightsOff, .lightsOn]) func addDoesWhatTheButtonDoes(_ row: StandardRow) async throws {
        let tapped = try Den(), opened = try Den(), before = tapped.readings, plan = try tapped.plan(row)
        #expect(plan.addsNow(in: tapped.home))
        await tapped.add(plan)
        await opened.make(try opened.plan(row))
        #expect(!tapped.home.saves.isEmpty && tapped.home.saves.map(\.draft) == opened.home.saves.map(\.draft) && tapped.home.saves.map(\.enable) == opened.home.saves.map(\.enable))
        #expect(tapped.readings == opened.readings && tapped.result?.title == opened.result?.title && tapped.result?.state == .done)
        #expect(tapped.recorded == opened.recorded && tapped.forgotten == opened.forgotten && tapped.standard.opened.isEmpty)
        await tapped.undo()
        #expect(tapped.readings == before && tapped.hasPlan(row))
    }

    @Test func addPutsANewDeviceIn() async throws {
        let (den, _, off) = try await known()
        den.home.room?.lights.append(Self.desk)
        den.note()
        let before = den.readings, plan = try den.plan(.add(off))
        #expect(plan.addsNow(in: den.home))
        await den.add(plan)
        #expect(den.home[off]?.draft.steps.last == .init(channelID: Sample.desk, on: false) && den.result?.title == "Desk Lamp added" && den.result?.undo != nil)
        await den.undo()
        #expect(den.readings == before && den.hasPlan(.add(off)))
    }

    /// What was changed in the opened row is kept once it's folded.
    @Test func addKeepsWhatWasTweaked() async throws {
        let den = try Den(), room = den.roomID, light = try #require(try den.plan(.lightsOff).lights.first { $0.isIncluded })
        den.standard.open(.lightsOff, in: room)
        den.standard.tweak(.lightsOff, in: room) {
            $0.hours = Self.hours(Self.time(9), Self.time(11))
            $0.lights[light.id] = false
        }
        den.standard.fold(room)
        await den.add(try #require(den.rows(den.standard.tweaks[room] ?? [:]).first { $0.row == .lightsOff }))
        let new = try #require(den.home.saves.first?.draft)
        #expect(SuggestionHours(new.conditions) == Self.hours(Self.time(9), Self.time(11)) && !new.steps.isEmpty && !new.steps.contains { $0.channelID == light.id })
    }

    /// The first tap opens the row and never writes (A3), however often it's tapped.
    @Test(arguments: ["convert", "nothing included", "hours", "would move"]) func addOpensWhatHasToBeSeenFirst(_ what: String) async throws {
        let den = try Den(homeMade: what == "convert"), before = den.readings
        let plan: StandardPlan
        switch what {
        case "convert": plan = try den.plan(.convert(Self.occupied))
        case "nothing included":
            let all = try den.plan(.lightsOff).lights
            plan = try den.plan(.lightsOff, StandardTweak(lights: Dictionary(uniqueKeysWithValues: all.map { ($0.id, false) })))
        case "hours": plan = try den.plan(.lightsOff, StandardTweak(hours: Self.hours(Self.time(8), Self.time(8))))
        default:
            // Found out only after the row was worked out.
            plan = try den.plan(.lightsOff)
            #expect(plan.addsNow(in: den.home))
            den.home.homeMade = Set(plan.changes.map(\.id))
        }
        den.suggestions.opened = UUID()
        #expect(!plan.addsNow(in: den.home))
        for _ in 1...2 { await den.add(plan) }
        #expect(den.home.saves.isEmpty && den.home.removals == 0 && den.readings == before && den.result == nil)
        #expect(den.standard.opened[den.roomID] == plan.row && den.suggestions.opened == nil && !den.suggestions.isBusy)
    }

    @Test func aDoubleTapOnAddWritesOnce() async throws {
        let den = try Den(), once = try Den(), plan = try den.plan(.lightsOff), other = try den.plan(.lightsOn)
        den.home.meanwhile = { _ in
            // The spinner's, and every other Add is off.
            #expect(den.standard.writing[den.roomID] == .lightsOff && den.suggestions.isBusy && den.standard.opened.isEmpty)
        }
        async let first: Void = den.add(plan)
        async let again: Void = den.add(plan)
        async let another: Void = den.add(other)
        _ = await (first, again, another)
        await once.add(plan)
        #expect(!den.suggestions.isBusy && den.standard.writing.isEmpty && den.standard.results[den.roomID]?.count == 1)
        #expect(den.home.saves.map(\.draft) == once.home.saves.map(\.draft))
    }

    /// At the largest text the two go under the title, even where there's room beside it (A6).
    @Test func theButtonsGoUnderTheTitleAtTheLargestSizes() {
        func height(_ size: DynamicTypeSize) -> CGFloat {
            let row = PurpleRow(title: "Add", addsNow: true, open: {}, add: {}, dismiss: {}).environment(\.dynamicTypeSize, size)
            return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 1000, height: CGFloat.greatestFiniteMagnitude)).height
        }
        #expect(height(.xxxLarge) < 80 && height(.accessibility1) > 100)
        // Never under 44 points: 6 above and below it.
        #expect(height(.xSmall) >= 56)
    }

    @Test(arguments: [AppRole.everyday, .kid]) func onlySetupAdds(_ role: AppRole) async throws {
        let den = try Den(homeMade: true)
        for plan in den.rows() + (try Den().rows()) { await den.add(plan, role: role) }
        #expect(den.home.saves.isEmpty && den.result == nil && den.standard.opened.isEmpty)
    }

    @Test func aRefusedAddSaysSoAndTheRowStays() async throws {
        let den = try Den(), before = den.readings
        den.home.refuses = "make it"
        await den.add(try den.plan(.lightsOff))
        #expect(den.readings == before && den.result?.title == "Not Changed" && den.result?.undo == nil && den.hasPlan(.lightsOff) && den.standard.opened.isEmpty)
    }

    @Test func anAddFromAnOldRowIsRefused() async throws {
        let den = try Den(), plan = try den.plan(.lightsOff)
        den.home.edit(Self.vacant) { $0.draft.steps.removeLast() }
        await den.add(plan)
        #expect(den.home.saves.isEmpty && den.result?.state == .unchanged && den.result?.lines.first?.hasPrefix("The room’s automations changed") == true)
    }

    /// A row and what it opens into fit a phone's width at every size (H20).
    @Test(arguments: [DynamicTypeSize.large, .accessibility3]) func theRowsFitAPhone(_ size: DynamicTypeSize) async throws {
        let (den, _, _) = try await known()
        den.home.room?.lights += [Self.desk, Self.shelf]
        let vocabulary = AutomationVocabulary(room: try #require(den.home.room))
        func width(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.environment(\.dynamicTypeSize, size)).sizeThatFits(in: CGSize(width: 338, height: CGFloat.greatestFiniteMagnitude)).width
        }
        for plan in den.rows() + (try Den().rows()) + (try Den(homeMade: true).rows()) {
            for isAdding in [false, true] {
                #expect(width(PurpleRow(title: plan.title, addsNow: true, isAdding: isAdding, open: {}, add: {}, dismiss: {})) <= 338.5)
            }
            #expect(width(StandardRowCard(plan: plan, vocabulary: vocabulary, isWriting: false, canWrite: true, tweak: { _ in }, make: {}, fold: {}, dismiss: {}, editScene: { _ in }, showsChanges: true)) <= 338.5)
        }
    }
}
