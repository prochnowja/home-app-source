import Foundation
import SwiftUI
import Testing
@testable import HomeApp

/// F3.29 - Timeline Tweaks (T1 to T12), against a made-up home only.
@MainActor
struct TimelineTweaksTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Condition = AutomationDraft.Condition
    typealias Mark = BedroomRail.Mark

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = SuggestionHours(from: time(6, 30), to: time(20)), nap = Condition.outside(time(12, 30), time(15)), rest = Condition.outside(time(17), time(18))
    nonisolated private static let whole = Condition.between(time(6, 30), time(20))
    private static let sun = BedroomDay.Sun(rise: time(7, 12), set: time(17, 4))

    private static func stretch(_ from: TimeOfDay, _ to: TimeOfDay, occupied: Bool = true, overnight: Bool = false) -> DayStretch {
        DayStretch(isOccupied: occupied, from: from, to: to, isOvernight: overnight)
    }
    private func of(_ conditions: [Condition], in day: SuggestionHours = day) -> [DayStretch] { DayStretch.of(conditions, isOccupied: true, in: day) }
    private func plain(_ text: String) -> String { text.replacing("\u{202F}", with: " ") }

    // MARK: What's in All Day (T1)

    @Test func allDayIsOnlyWithoutHours() {
        for conditions in [[], [.dark(true)]] as [[Condition]] { #expect(of(conditions).isEmpty, "\(conditions)") }
        // The room's whole day, or more, is still hours.
        for (from, to) in [(Self.time(6, 30), Self.time(20)), (Self.time(6), Self.time(20, 38)), (Self.time(6, 30), Self.time(0, 30)), (Self.time(5), Self.time(4))] {
            #expect(of([.between(from, to)]) == [Self.stretch(from, to)])
        }
        // Hours that leave nothing have to be somewhere.
        #expect(of([.between(Self.time(9), Self.time(10)), .between(Self.time(12), Self.time(13))]).isEmpty)
        #expect(of([.between(Self.time(6, 30), Self.time(18, 30))]) == [Self.stretch(Self.time(6, 30), Self.time(18, 30))])
    }

    @Test func breaksDivideIt() {
        #expect(of([Self.whole, Self.nap]) == [Self.stretch(Self.time(6, 30), Self.time(12, 30)), Self.stretch(Self.time(15), Self.time(20))])
        #expect(of([Self.whole, Self.nap, Self.rest]) == [Self.stretch(Self.time(6, 30), Self.time(12, 30)), Self.stretch(Self.time(15), Self.time(17)), Self.stretch(Self.time(18), Self.time(20))])
    }

    /// At any hour with a break, it's through the night: the end of one day and the start of the next.
    @Test func anyHourWithABreak() {
        #expect(Set(of([Self.nap])) == [Self.stretch(Self.time(15), Self.time(6, 30), overnight: true), Self.stretch(Self.time(6, 30), Self.time(12, 30))])
        #expect(Self.stretch(Self.time(15), Self.time(6, 30), overnight: true).text == "Overnight")
        #expect(plain(Self.stretch(Self.time(15), Self.time(20)).text) == "Until 8 PM")
    }

    @Test func pastMidnight() {
        let late = SuggestionHours(from: Self.time(7), to: Self.time(0, 30))
        #expect(of([.between(Self.time(7), Self.time(0, 30))], in: late) == [Self.stretch(Self.time(7), Self.time(0, 30))])
        #expect(of([.between(Self.time(18), Self.time(0, 30))], in: late) == [Self.stretch(Self.time(18), Self.time(0, 30))])
        #expect(Self.stretch(Self.time(18), Self.time(0, 30)).length == 390)
    }

    /// Hours from bedtime on through the night are the next day's start too.
    @Test func throughTheNight() {
        #expect(Set(of([.between(Self.time(20), Self.time(10))])) == [Self.stretch(Self.time(20), Self.time(6, 30), overnight: true), Self.stretch(Self.time(6, 30), Self.time(10))])
    }

    // MARK: On the line (T4)

    /// Hours that are the room's own day, from wake-up to bedtime.
    @Test func theRoomsWholeDayIsOnTheLine() throws {
        let from = Self.time(8), to = Self.time(21, 15)
        let den = Den { drafts in
            for index in drafts.indices { if drafts[index].triggerID == Sample.night { drafts[index].start = .time(to) } else { drafts[index].conditions = [.between(from, to)] } }
        }
        let day = try #require(den.day()), occupied = Self.stretch(from, to), vacant = Self.stretch(from, to, occupied: false)
        #expect(day.wakeUp.time == from && day.bedtime?.time == to && den.isWhole())
        #expect(day.stops(in: .line).map(\.part) == [.goodMorning, .stretch(occupied), .stretch(vacant), .bedtime] && plain(occupied.text) == "Until 9:15 PM")
        // The two for the empty room have the same hours, so they share a card.
        #expect(day.stops.first { $0.part == .stretch(vacant) }.map { Set($0.automations.map(\.id)) } == [Sample.vacant, Sample.lampOff])
        // Nothing is left for All Day, unless a row waits there.
        #expect(day.leavingOutEmpty(except: []).stops(in: .allDay).isEmpty && day.leavingOutEmpty(except: [.empty]).stops(in: .allDay).map(\.part) == [.empty])
        // Its bar reaches bedtime.
        let marks = day.stops(in: .line).enumerated().map { Mark(y: Double($0.offset) * 100, minutes: $0.element.time?.minutes ?? 0, part: $0.element.part) }
        #expect(BedroomRail.bars(day.stops, playing: [Sample.occupied], marks, end: 420) == [.init(y: 100...300)])
    }

    /// An open row is found by its automation and which of its places it is: with new hours, or none, it's still the first.
    @Test func newHoursKeepItsPlace() throws {
        for conditions in [[Self.whole], [.between(Self.time(9), Self.time(20))], [.between(Self.time(5), Self.time(23))], []] as [[Condition]] {
            let den = split([], vacant: conditions), day = try #require(den.day())
            #expect(day.count(of: Sample.vacant) == 1 && day.stops.compactMap { $0.sides[Sample.vacant] } == [0] && den.isWhole(), "\(conditions)")
            #expect(day.stops(in: .allDay).contains { $0.automations.contains { $0.id == Sample.vacant } } == conditions.isEmpty, "\(conditions)")
        }
    }


    private func split(_ breaks: [Condition], vacant: [Condition]? = nil) -> Den {
        BedroomBreaksTests.split { drafts in
            for index in drafts.indices {
                if drafts[index].triggerID == Sample.lights { drafts[index].conditions += breaks }
                if let vacant, drafts[index].triggerID == Sample.vacant { drafts[index].conditions = vacant }
            }
        }
    }
    private func starts(_ den: Den, _ id: String) -> [Int] { den.day(Self.sun)?.stops(in: .line).filter { $0.automations.contains { $0.id == id } }.compactMap(\.time?.minutes) ?? [] }

    @Test func noneOneOrTwoBreaks() {
        for (breaks, times) in [([], [390]), ([Self.nap], [390, 900]), ([Self.nap, Self.rest], [390, 900, 1080])] as [([Condition], [Int])] {
            let den = split(breaks)
            #expect(starts(den, Sample.lights) == times && den.isWhole(Self.sun))
            #expect(den.day()?.count(of: Sample.lights) == times.count)
            // What no break stops is there once.
            #expect(starts(den, Sample.occupied) == [390] && den.day()?.count(of: Sample.occupied) == 1)
        }
    }

    @Test func aStoppedBreakLeavesOneStretch() {
        let den = split([])
        den.standard.change(den.roomID) { ($0.breaks, $0.stoppedBreaks) = ([Sample.nap], [Sample.nap.id]) }
        #expect(den.parts().contains(.pause(Sample.nap.id)) && starts(den, Sample.lights) == [390])
        #expect(den.day()?.stops.first { $0.part == .stretch(Self.stretch(Self.time(6, 30), Self.time(20))) }?.automations.count == 2)
    }

    @Test func vacantAtAnyHour() {
        let den = split([], vacant: [])
        #expect(den.day()?.stops.first { $0.part == .empty }?.automations.map(\.id) == [Sample.vacant] && starts(den, Sample.vacant).isEmpty)
    }

    @Test func theSameStretchSharesACard() throws {
        let den = BedroomBreaksTests.split { drafts in for index in drafts.indices where [Sample.lights, Sample.occupied].contains(drafts[index].triggerID) { drafts[index].conditions = [.between(Self.time(6, 30), Self.time(18))] } }
        let day = try #require(den.day()), part = BedroomDay.Part.stretch(Self.stretch(Self.time(6, 30), Self.time(18)))
        #expect(Set(day.stops.first { $0.part == part }?.automations.map(\.id) ?? []) == [Sample.lights, Sample.occupied] && den.isWhole())
        // Nothing is left for the Occupied card, unless a row waits in it (T3).
        #expect(day.leavingOutEmpty(except: []).stops.map(\.part) == [.goodMorning, part, .stretch(Self.stretch(Self.time(6, 30), Self.time(20), occupied: false)), .bedtime])
        #expect(day.leavingOutEmpty(except: [.someoneHere, .empty]) == day)
    }

    /// "Nothing Yet" is only for a room with none of that kind.
    @Test func anEmptyCardStaysWithoutAny() throws {
        let day = try #require(Den { $0.removeAll { $0.triggerID == Sample.occupied } }.day())
        #expect(day.leavingOutEmpty(except: []).stops(in: .allDay).map(\.part) == [.someoneHere])
    }

    /// The main lights of a room that end before its day does.
    @Test func aSharedRoomsMainLightsEndEarly() throws {
        typealias Living = SampleLivingRoom
        let den = try SharedRoomTests.Den { $0 = Living.splitDrafts }
        den.use()
        let day = try #require(den.read()?.day(sun: Living.sun))
        #expect(day.stops(in: .line).contains { $0.part == .stretch(DayStretch(isOccupied: true, from: Self.time(6, 30), to: StandardRoom.mainEnd)) && $0.automations.map(\.id) == [Living.occupied] })
        #expect(Set(day.stops.flatMap(\.automations).map(\.id)) == Set(den.home.room?.automations.map(\.id) ?? []))
    }

    @Test func allDayFirstOrLast() throws {
        #expect(BedroomDay.Section.order(isAllDayFirst: true) == [.allDay, .line] && BedroomDay.Section.order(isAllDayFirst: false) == [.line, .allDay])
        #expect(BedroomDay.Section.order() == BedroomDay.Section.order(isAllDayFirst: BedroomDay.isAllDayFirst))
        let day = try #require(split([Self.nap]).day(Self.sun))
        #expect(day.stops(in: .allDay).map(\.part) == [.someoneHere, .empty] && day.stops(in: .line) + day.stops(in: .allDay) == day.stops)
    }

    // MARK: Amber bars (T5)

    private static let early = stretch(time(6, 30), time(12, 30)), late = stretch(time(15), time(20))
    private func stop(_ stretch: DayStretch, _ id: String = "a") throws -> BedroomDay.Stop {
        BedroomDay.Stop(part: .stretch(stretch), time: stretch.from, automations: [try #require(Den().home.room?.automations.first)].map { var one = $0; one.id = id; return one })
    }
    private static let pause = StandardRoom.DayBreak(value: Sample.nap, isOn: true, text: "")

    @Test func aBarEndsBetweenTheTimesAroundIt() throws {
        let one = Self.stretch(Self.time(6), Self.time(10)), stops = [try stop(one)]
        let marks = [Mark(y: 0, minutes: 360, part: .stretch(one)), Mark(y: 50, minutes: 420, part: .sun(.sunrise)), Mark(y: 250, minutes: 780, part: .at(780))]
        #expect(BedroomRail.bars(stops, playing: ["a"], marks, end: 400) == [.init(y: 0...150)])
        // Past the last time it goes to the end of the line, and one that isn't on has none.
        #expect(BedroomRail.bars(stops, playing: ["a"], Array(marks.prefix(2)), end: 400) == [.init(y: 0...400)])
        #expect(BedroomRail.bars(stops, playing: ["b"], marks, end: 400).isEmpty)
        // Not measured yet.
        #expect(BedroomRail.bars(stops, playing: ["a"], [], end: 0).isEmpty)
    }

    @Test func overlappingBarsJoinAndABreakKeepsItsOwn() throws {
        let long = Self.stretch(Self.time(6, 30), Self.time(18)), pause = BedroomDay.Part.pause(Self.pause.id)
        let marks = [Mark(y: 0, minutes: 390, part: .stretch(Self.early)), Mark(y: 40, minutes: 390, part: .stretch(long)), Mark(y: 100, minutes: 750, part: pause), Mark(y: 180, minutes: 900, part: pause),
                     Mark(y: 210, minutes: 900, part: .stretch(Self.late)), Mark(y: 400, minutes: 1200, part: .bedtime)]
        let stops = [try stop(Self.early), try stop(long, "b"), BedroomDay.Stop(part: pause, time: Self.time(12, 30), pause: Self.pause), try stop(Self.late)]
        // Up to the break, and again after it.
        #expect(BedroomRail.bars(stops, playing: ["a"], marks, end: 420) == [.init(y: 0...100), .init(y: 210...400)])
        // One the break doesn't stop goes on beside it.
        #expect(BedroomRail.bars(stops, playing: ["a", "b"], marks, end: 420) == [.init(y: 0...100), .init(y: 100...180, isBeside: true), .init(y: 180...400)])
    }

    @Test func aBarPastMidnight() throws {
        let one = Self.stretch(Self.time(18), Self.time(0, 30)), marks = [Mark(y: 0, minutes: 1080, part: .stretch(one)), Mark(y: 100, minutes: 0, part: .bedtime), Mark(y: 200, minutes: 60, part: .at(60))]
        #expect(BedroomRail.bars([try stop(one)], playing: ["a"], marks, end: 300) == [.init(y: 0...150)])
    }

    // MARK: Bullets (T6, T7)

    private static func steps(_ ids: [String], _ level: Int?) -> [AutomationDraft.Step] { ids.map { .init(channelID: $0, on: level != nil, level: level) } }
    private func bullets(_ start: AutomationDraft.Start = .presence(sensorID: Sample.sensor, detected: true), _ conditions: [Condition] = [], _ steps: [AutomationDraft.Step], _ said: AutomationBullets.Said = .start, door: Bool = true) -> [String] {
        let den = Den()
        if door { BedroomBreaksTests.addDoor(den) }
        return AutomationBullets.all(AutomationDraft(name: "Test", start: start, conditions: conditions, steps: steps), said: said, AutomationVocabulary(room: den.home.room ?? Sample.room())).map(plain)
    }

    @Test func whenItMayRunThenWhatItDoes() {
        let conditions = [Self.whole, .days([2, 3, 4, 5, 6]), .contact(sensorID: Sample.door, open: true), .reading(sensorID: Sample.lux, above: false, value: 20)]
        let all = bullets(conditions: conditions, said: [.start, .hours])
        #expect(Set(all.prefix(3)) == ["Only on weekdays", "Only if the Bedroom Door is open", "Only below 20 lux"] && all.dropFirst(3) == ["Floor Lamp at 50%"], "\(all)")
    }
    private func bullets(conditions: [Condition], said: AutomationBullets.Said) -> [String] { bullets(.presence(sensorID: Sample.sensor, detected: true), conditions, Self.steps([Sample.lamp], 50), said) }

    @Test func hoursOnlyWhereTheCardDoesnt() {
        #expect(bullets(conditions: [Self.whole], said: [.start, .hours]) == ["Floor Lamp at 50%"])
        #expect(bullets(conditions: [Self.whole], said: .start) == ["6:30 AM to 8 PM", "Floor Lamp at 50%"])
        // Each stretch, never the break.
        #expect(bullets(conditions: [Self.whole, Self.nap], said: .start).first == "6:30 AM to 12:30 PM, 3 PM to 8 PM")
        #expect(bullets(conditions: [], said: .start) == ["Floor Lamp at 50%"])
        // Two that leave nothing.
        #expect(bullets(conditions: [.between(Self.time(9), Self.time(10)), .between(Self.time(12), Self.time(13))], said: .start).first == "Never runs, since its hours leave no time")
    }

    @Test func lightsTogether() {
        #expect(bullets([], Self.steps([Sample.lamp, Sample.strip], 50)) == ["Floor Lamp and Light Strip at 50%"])
        #expect(bullets([], Self.steps([Sample.lamp], 50) + Self.steps([Sample.strip], 40)) == ["Floor Lamp at 50%", "Light Strip at 40%"])
        #expect(bullets([], Self.steps([Sample.lamp, Sample.strip], nil)) == ["Floor Lamp and Light Strip off"])
        #expect(bullets([], Self.steps([Sample.lamp, Sample.strip, Sample.ceiling, Sample.glow], nil)) == ["4 lights off"])
        let auto = bullets([], [.init(channelID: Sample.purifier, on: true, mode: .auto)] + Self.steps([Sample.lamp], nil))
        #expect(auto.count == 2 && auto[0] == "Floor Lamp off" && auto[1].hasSuffix(" on Auto"), "\(auto)")
    }
    private func bullets(_ conditions: [Condition], _ steps: [AutomationDraft.Step]) -> [String] { bullets(.presence(sensorID: Sample.sensor, detected: true), conditions, steps) }

    @Test func whatStartsItWhereNothingElseSays() {
        #expect(plain(bullets(.time(Self.time(9)), [], Self.steps([Sample.lamp], 50), [])[0]).contains("9 AM"))
        #expect(bullets(.sun(.sunset, offsetMinutes: 0), [], Self.steps([Sample.lamp], 50)) == ["Floor Lamp at 50%"])
        // The time on the line is only today's.
        #expect(bullets(.sun(.sunset, offsetMinutes: 30), [], Self.steps([Sample.lamp], 50)).count == 2)
        #expect(bullets(.unknown(AutomationMapping.unreadableStart), [], Self.steps([Sample.lamp], 50), []).first == AutomationMapping.unreadableStart)
    }

    /// What this app can't read is the first of them, so it's never behind "More".
    @Test func fourAtMost() {
        let conditions = [.days([1, 7]), .reading(sensorID: Sample.lux, above: false, value: 20), .contact(sensorID: Sample.door, open: true), .setInHome(index: 0, fingerprint: "x")] as [Condition]
        let all = bullets(conditions, Self.steps([Sample.lamp], 50) + Self.steps([Sample.strip], 40)), (shown, more) = AutomationBullets.short(all)
        #expect(all.count == 6 && shown == Array(all.prefix(4)) && more == 2)
        #expect(all.first == AutomationText.unreadCondition(AutomationDraft(name: "", start: .time(Self.time(9)), conditions: conditions))?.trimmingCharacters(in: ["."]))
        #expect(AutomationBullets.short(Array(all.prefix(4))).more == 0)
    }

    // MARK: Press and hold (T9 to T12)

    private static let marks = [Mark(y: 20, minutes: 390, part: .goodMorning), Mark(y: 120, minutes: 432, part: .sun(.sunrise)), Mark(y: 420, minutes: 1024, part: .sun(.sunset)), Mark(y: 620, minutes: 1200, part: .bedtime)]

    @Test func whichTimeIsHeld() {
        func start(_ y: Double) -> AutomationDraft.Start? { BedroomRail.hold(at: y, Self.marks)?.start }
        #expect(start(25) == .time(Self.time(6, 30)) && start(610) == .time(Self.time(20)))
        #expect(start(128) == .sun(.sunrise, offsetMinutes: 0) && start(410) == .sun(.sunset, offsetMinutes: 0))
        // Between them, to 15 minutes: halfway from 7:12 AM to 5:04 PM is 12:08 PM.
        #expect(start(270) == .time(Self.time(12, 15)) || start(270) == .time(Self.time(12)))
        for y in stride(from: 140.0, through: 400, by: 7) { if case .time(let time)? = start(y) { #expect(time.minute % 15 == 0) } else { Issue.record("no time at \(y)") } }
        // Past the ends it's theirs, and without times there's nothing to hold.
        #expect(start(0) == .time(Self.time(6, 30)) && start(900) == .time(Self.time(20)))
        #expect(BedroomRail.hold(at: 10, []) == nil)
        // Past midnight it's the clock's.
        let late = [Mark(y: 0, minutes: 1380), Mark(y: 200, minutes: 60)]
        #expect(BedroomRail.hold(at: 150, late)?.start == .time(Self.time(0, 30)))
    }

    @Test func roomToPress() throws {
        let day = try #require(split([Self.nap]).day(Self.sun))
        #expect(day.isQuiet(after: .sun(.sunrise)) && !day.isQuiet(after: .goodMorning) && !day.isQuiet(after: .bedtime) && !day.isQuiet(after: .someoneHere))
        // From the break's end, not its start.
        #expect(!day.isQuiet(after: .pause(Sample.nap.id)))
    }

    @Test func theDraftStandsAtItsTime() throws {
        let day = try #require(Den().day(Self.sun))
        func before(_ start: AutomationDraft.Start) -> BedroomDay.Part? {
            let stops = day.placing(start).stops
            return stops.firstIndex { $0.part == .draft }.map { stops[$0 - 1].part }
        }
        #expect(before(.time(Self.time(9))) == .sun(.sunrise) && before(.time(Self.time(18))) == .sun(.sunset) && before(.sun(.sunset, offsetMinutes: 0)) == .sun(.sunset))
        // Without a time it's at the end of the line, before All Day.
        #expect(before(.presence(sensorID: Sample.sensor, detected: true)) == .bedtime && day.placing(.time(Self.time(9))).stops(in: .allDay) == day.stops(in: .allDay))
    }

    @Test func wordsThatNameAStart() {
        for words in ["At 9 PM turn on the lamp", "Turn on the lamp at 21:30", "At sunset, lamp to 20%", "When someone comes in, lights on", "Lamp off at noon", "Lamp on at 7"] { #expect(AutomationPrompt.namesStart(words), "\(words)") }
        for words in ["Turn on the lamp", "Lamp at 50%", "Lamp to 20 percent for 10 minutes", "Lamp on until 9 PM", "Lamp at 50 % until sunset"] { #expect(!AutomationPrompt.namesStart(words), "\(words)") }
        let held = AutomationDraft.Start.time(Self.time(12, 30)), other = AutomationDraft(name: "", start: .time(Self.time(21)))
        #expect(AutomationPrompt.keeping(held, in: other, words: "Lamp on").start == held)
        #expect(AutomationPrompt.keeping(held, in: other, words: "Lamp on at 9 PM").start == other.start)
        // Named, but the model couldn't say what it is.
        #expect(AutomationPrompt.keeping(held, in: AutomationDraft(name: "", start: .unknown("x")), words: "Lamp on at 9 PM").start == held)
    }

    @Test func startBlankAndBuildKeepTheTime() async throws {
        let held = AutomationDraft.Start.time(Self.time(12, 30)), builder = AutomationBuilder(writer: SampleAutomationWriter()), room = try #require(Den().home.room)
        builder.startBlank(at: held)
        // Leaving it asks first.
        #expect(builder.draft?.start == held && builder.draft?.triggerID == nil && builder.held == held && builder.hasUnsavedWork)
        builder.discard()
        #expect(builder.held == nil && builder.draft == nil)

        builder.prompt = "Turn on the lamp"
        builder.build(vocabulary: AutomationVocabulary(room: room), automations: [], choice: .onDevice, at: held)
        #expect(builder.phase == .building && builder.held == held)
        for _ in 0..<1000 where builder.phase == .building { try await Task.sleep(for: .milliseconds(10)) }
        #expect(builder.draft?.start == held && builder.held == held)
        builder.discard()
        // One that wasn't held has no place on the line.
        builder.prompt = ""
        builder.startBlank()
        #expect(builder.draft != nil && builder.held == nil)
    }

    // MARK: Fits (T14)

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5]) func thePopoverFitsAPhone(_ text: DynamicTypeSize) {
        let popover = NewAutomationPopover(start: "It’s 12:30 PM", isEnabled: true, startBlank: {}, build: { _ in }, breakEditor: Text("Break")).popoverContent(width: 340, fitsHeight: false)
        let size = UIHostingController(rootView: popover.environment(\.dynamicTypeSize, text)).sizeThatFits(in: CGSize(width: 343, height: 700))
        #expect(size.width < 343.5)
    }
}
