import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// F41 - Secondary Lights in Home Usage: main and secondary lights apart, with made-up lights.
struct HomeUsageLightsTests {
    private typealias Home = HomeUsageTests.Home
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { HomeUsageTests.date(month, day, hour, minute) }
    private var all: [Range<Date>] { [date(2, 22, 0)..<date(3, 8, 12)] }
    private func every(_ from: Int, _ to: Int) -> [Range<Date>] { (1...7).map { date(3, $0, from)..<date(3, $0, to) } }
    nonisolated private func amount(_ square: HomeUsage.Square) -> Double { if case .amount(let value) = square { value } else { 0 } }

    /// In use 8 AM to 9 PM; a main light from 6 to 10 PM and a secondary one from 8 AM to 9 PM.
    private func den(main: Bool = true, secondary: Bool = true) -> Home {
        var home = Home()
        if main {
            home.record("ceiling", every(18, 22), recorded: all)
            home.device("ceiling")
        }
        if secondary {
            home.record("strip", every(8, 21), recorded: all)
            home.device("strip")
            home.devices[home.devices.count - 1].isSecondary = true
        }
        home.record("sensor", what: "occupancy", kind: "occupancySensor", every(8, 21), recorded: all)
        home.record("door", what: "contact", kind: "contactSensor", [], recorded: all)
        home.device("door", .doors, subject: .contact)
        return home
    }

    private func report(_ usage: HomeUsage, _ automations: [HomeUsageAutomation] = [], _ marks: UsageAutomations = .init()) -> HomeUsageReport {
        HomeUsageReport(usage, kinds: [.lights, .doors], heartbeat: UsageHeartbeat(), firstDay: nil,
                        changes: HomeUsageChanges(usage, sleeps: [:], automations: automations, marks: marks))
    }

    // MARK: A light's kind (U1, U9, U11)

    @Test func theKindGoesByColorUnlessSomeoneChose() {
        #expect(LightRole.counted(hasColor: true, chosen: nil) == .secondary)
        // The rule leaves it out without a record, which is main here.
        #expect(LightRole.counted(hasColor: false, chosen: nil) == .main)
        for hasColor in [true, false] {
            #expect(LightRole.counted(hasColor: hasColor, chosen: .main) == .main)
            #expect(LightRole.counted(hasColor: hasColor, chosen: .secondary) == .secondary)
            #expect(LightRole.counted(hasColor: hasColor, chosen: .leftOut) == (hasColor ? .secondary : .main))
            // The automations' rule never says the other one, whatever was recorded.
            for use in [nil, LightRole.Use(), .init(days: 7), .init(days: 7, used: 7), .init(days: 7, used: 7, dark: 7)] as [LightRole.Use?] {
                for isAutomated in [true, false] {
                    let role = LightRole.decide(hasColor: hasColor, use: use, isAutomated: isAutomated).role
                    #expect(role == .leftOut || role == LightRole.counted(hasColor: hasColor, chosen: nil))
                }
            }
        }
    }

    @Test @MainActor func theRoomsLightsHaveTheirKind() throws {
        let room = try #require(SampleHomeStore().room)
        func kinds(_ roles: [String: LightRole] = [:]) -> [String: Bool] {
            let devices = HomeUsageDevice.make([room], choices: { _ in RoomChoices() }, saved: { _ in SavedState() }, roles: { $0 == room.id ? roles : [:] })
            return Dictionary(devices.filter { $0.kind == .lights }.map { ($0.name, $0.isSecondary) }, uniquingKeysWith: { first, _ in first })
        }
        let own = kinds()
        #expect(own["Bedside Lamp"] == true && own["Closet Light"] == false && own["Ceiling Light"] == false)
        let closet = try #require(room.lights.first { $0.name == "Closet Light" }?.channels.first?.id)
        #expect(kinds([closet: .secondary])["Closet Light"] == true && kinds([closet: .leftOut]) == own)
    }

    @Test func aGroupIsSecondaryOnlyWhenAllOfItIs() {
        var color = Channel(id: "a", name: "A", isOn: false, level: 50)
        color.color = LightColor(supportsColor: false, whiteRange: 2200...6500, mode: .white)
        let plain = Channel(id: "b", name: "B", isOn: false, level: 50)
        func group(_ channels: [Channel]) -> Device {
            Device(id: "g", name: "G", kind: .light, reachable: true, unreachableSince: nil, channels: channels, memberCount: channels.count)
        }
        #expect(LightRole.counted(group([color, plain]), chosen: [:]) == .main)
        #expect(LightRole.counted(group([color, plain]), chosen: ["b": .secondary]) == .secondary)
        #expect(LightRole.counted(group([color, color]), chosen: [:]) == .secondary)
    }

    /// Changing it is another report, and changes past days with it (U9).
    @Test func changingAKindIsAnotherReport() {
        var home = den()
        let before = report(home.usage())
        #expect(before.updated(to: report(home.usage())).id == before.id)
        home.devices[1].isSecondary = false
        let after = report(home.usage())
        #expect(before.updated(to: after).id != before.id && !after.hasBothLights)
        #expect(after.pages[.lights]?.map(\.squares) == before.pages[.lights]?.map(\.squares))
    }

    // MARK: The Lights page (U2, U12)

    /// Main and secondary make up All, whatever the other squircle shows.
    @Test(arguments: HomeUsageRange.allCases)
    @concurrent nonisolated func mainAndSecondaryAddUpToAll(_ range: HomeUsageRange) async throws {
        let report = await HomeUsageTests.sample(range), usage = report.usage
        #expect(usage.hasBothLights && report.hasBothLights)
        let all = try #require(report.pages(.lights, .all))
        #expect(all == report.pages[.lights] && all.map(\.part) == [.all, .occupied, .vacant])
        for page in all {
            let both = try [HomeUsageLights.main, .secondary].map { lights in (lights, try #require(report.pages(.lights, lights)?.first { $0.part == page.part })) }
            #expect(Set(both.flatMap(\.1.lines).map(\.id)) == Set(page.lines.map(\.id)) && both.map(\.1.lines.count).reduce(0, +) == page.lines.count)
            #expect(both.allSatisfy { lights, own in !own.lines.isEmpty && own.lines.allSatisfy { lights.has($0.device) && page.lines.contains($0) } })
            // Each kind's number counts for as long as its lights were recorded.
            let shares = both.map { lights, own in
                (own.perDay ?? 0, Double(usage.entries(.lights, lights).compactMap { $0.tally(page.part)?.recordedSeconds(usage.shown) }.reduce(0, +)))
            }
            let recorded = shares.reduce(0) { $0 + $1.1 }
            #expect(abs(shares.reduce(0) { $0 + $1.0 * $1.1 / recorded } - (page.perDay ?? 0)) < 0.01, "\(page.part)")
            for row in page.rows.indices {
                for hour in 0..<24 {
                    let sum = both.reduce(0) { $0 + amount($1.1.squares[row][hour]) }
                    // One under a minute is left empty.
                    #expect(abs(sum - amount(page.squares[row][hour])) <= 120)
                    for (lights, own) in both {
                        let moment = usage.moment(.lights, page.part, lights, row: page.rows[row], hour: hour)
                        #expect(moment.square == own.squares[row][hour] && moment.lights == lights && moment.lines.allSatisfy { lights.has($0.device) })
                    }
                }
            }
        }
    }

    /// The overview's row is the main lights, with secondary in its small line (U3).
    @Test func theOverviewIsAboutMainLights() throws {
        let report = report(den().usage()), row = try #require(report.kinds.first)
        #expect(abs((row.perDay ?? 0) - 4 * 3600) < 0.01 && abs((row.secondary ?? 0) - 13 * 3600) < 0.01)
        #expect(row.perDay == report.pages(.lights, .main)?.first?.perDay && row.bars.allSatisfy { abs(($0.value ?? 0) - 4 * 3600) < 0.01 })
        #expect(HomeUsageText.secondary(row.secondary ?? 0) == "Accent 13 h")
        #expect(report.kinds[1].secondary == nil)
    }

    /// The trend is about the lights picked, and so are its marks.
    @Test func theTrendFollows() throws {
        func automation(_ name: String, _ light: String) -> HomeUsageAutomation {
            .init(id: name, name: name, room: .init(id: "Den", name: "Den"), symbol: "clock", services: [light])
        }
        let marks = UsageAutomations(entries: ["A", "B"].enumerated().map {
            .init(id: "\($0.offset)", key: UsageID.automation($0.element), marks: [AutomationMark(at: Int(date(3, 3, 12).timeIntervalSince1970))])
        })
        let report = report(den().usage(), [automation("A", "ceiling"), automation("B", "strip")], marks)
        func names(_ lights: HomeUsageLights) -> [String]? { report.trend(.lights, lights)?.marks.map(\.automation.name) }
        #expect(names(.main) == ["A"] && names(.secondary) == ["B"] && names(.all) == ["A", "B"])
        // Vacant, then Occupied.
        #expect(report.trend(.lights, .main)?.bars.first?.values == [3600, 3 * 3600])
        #expect(report.trend(.lights, .secondary)?.bars.first?.values == [0, 13 * 3600])
        #expect(report.trend(.lights, .all) == report.trends[.lights])
    }

    @Test func eachKindSaysWhatItLeavesOut() {
        var home = den()
        home.device("lost")
        let report = report(home.usage())
        #expect(report.pages(.lights, .main)?.first?.notes == ["1 of its 2 devices isn’t recorded, so the average may be off."])
        #expect(report.pages(.lights, .secondary)?.first?.notes == [])
    }

    // MARK: One kind (U10)

    @Test(arguments: [true, false]) func aHomeWithOneKindIsAsItWas(_ isSecondary: Bool) throws {
        var home = den(secondary: false)
        home.record("lamp", every(7, 9), recorded: all)
        home.device("lamp")
        let before = report(home.usage(room: "Den"))
        for index in home.devices.indices where home.devices[index].kind == .lights { home.devices[index].isSecondary = isSecondary }
        let after = report(home.usage(room: "Den"))
        #expect(!after.hasBothLights && after.kinds == before.kinds && after.kinds[0].secondary == nil)
        for lights in HomeUsageLights.allCases {
            let pages = try #require(after.pages(.lights, lights))
            #expect(pages.map(\.perDay) == before.pages[.lights]?.map(\.perDay) && pages.map(\.squares) == before.pages[.lights]?.map(\.squares))
            #expect(pages.flatMap(\.lines).map(\.total) == before.pages[.lights]?.flatMap(\.lines).map(\.total) && after.trend(.lights, lights) == before.trends[.lights])
        }
        #expect(after.together.lanes == before.together.lanes && after.together.lanes.map(\.type) == [.inUse, .lights, .doors])
        // Only When goes by whichever there are (U5).
        #expect(after.usage.lit == before.usage.lit && after.usage.lit != nil)
    }

    // MARK: A room's day (U4 to U6)

    @Test func aRoomWithBothHasARowForEach() throws {
        let home = den(), room = report(home.usage(room: "Den")), whole = report(home.usage())
        #expect(room.together.lanes.map(\.type) == [.inUse, .mainLights, .secondaryLights, .doors])
        #expect(whole.together.lanes.map(\.type) == [.inUse, .lights, .doors])
        func hours(_ type: HomeUsageType) throws -> [Int] {
            let squares = try #require(room.together.lanes.first { $0.type == type }).strip.squares
            return squares.indices.filter { amount(squares[$0]) > 0 }
        }
        #expect(try hours(.mainLights) == Array(18..<22) && hours(.secondaryLights) == Array(8..<21))
        #expect(HomeUsageType.mainLights.title == "Main" && HomeUsageType.secondaryLights.spokenTitle == "Accent Lights")

        // An hour's popover says each light's kind.
        func lines(_ types: Set<HomeUsageType>) -> [HomeUsageTogether.Moment.Line] {
            room.together.moment(19, of: types, in: room.usage, isRoom: true).lines.filter { $0.type.kind == .lights }
        }
        #expect(lines(Set(HomeUsageType.allCases)).map { [$0.device, HomeUsageText.lightKind($0)] } == [["ceiling", "Main"], ["strip", "Accent"]])
        #expect(lines([.secondaryLights]).map(\.device) == ["strip"])
        let home19 = whole.together.moment(19, of: Set(HomeUsageType.allCases), in: whole.usage, isRoom: false)
        #expect(home19.lines.allSatisfy { HomeUsageText.lightKind($0) == nil } && home19.lines.contains { $0.type == .lights })
    }

    @Test func onlyWhenGoesByTheMainLights() {
        var when = HomeUsageWhen()
        when[.lights] = .first
        func hours(_ home: Home) -> [Int] {
            let matching = home.usage(room: "Den").matching(when, nil)
            return matching.indices.filter { !matching[$0].isEmpty }
        }
        #expect(hours(den()) == Array(18..<22))
        #expect(hours(den(secondary: false)) == Array(18..<22) && hours(den(main: false)) == Array(8..<21))
        when[.lights] = .second
        #expect(hours(den()).contains(12))
        // A main light that isn't recorded isn't taken for the secondary ones.
        var lost = den(main: false)
        lost.device("ceiling")
        #expect(lost.usage(room: "Den").lit == nil)
    }

    // MARK: Hidden rows (U4)

    @Test func hidingLightsHidesBoth() throws {
        let name = "HomeUsageLightsTests.hidden", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        // Saved before there were two rows.
        defaults.set(["den": ["lights", "+locks"], "hall": ["air", "+locks"]], forKey: "homeUsageHidden")
        var hidden = HomeUsageHidden(defaults)
        #expect(hidden["den"] == [.lights, .mainLights, .secondaryLights] && hidden["hall"] == [.air])
        // One of them shown again is a choice that stays, and Lights is there if the room goes back to one kind.
        hidden.toggle(.mainLights, in: "den")
        #expect(HomeUsageHidden(defaults)["den"] == [.secondaryLights])
        hidden.toggle(.mainLights, in: "den")
        #expect(HomeUsageHidden(defaults)["den"] == [.lights, .mainLights, .secondaryLights])
        hidden.toggle(.lights, in: "den")
        #expect(HomeUsageHidden(defaults)["den"].isEmpty)
        // Touch and hold.
        hidden.showOnly(.mainLights, of: [.inUse, .mainLights, .secondaryLights], in: "den")
        #expect(HomeUsageHidden(defaults)["den"] == [.inUse, .secondaryLights])
        hidden.showOnly(.inUse, of: [.inUse, .mainLights, .secondaryLights], in: "den")
        #expect(HomeUsageHidden(defaults)["den"] == [.lights, .mainLights, .secondaryLights])
        hidden.showOnly(.air, of: [.lights, .air], in: "hall")
        #expect(HomeUsageHidden(defaults)["hall"] == [.lights, .mainLights, .secondaryLights])
    }

    // MARK: What's picked (U2)

    @Test func thePageOpensOnMainAndKeepsAPick() {
        let both = report(den().usage()), one = report(den(secondary: false).usage())
        let den = HomeUsageRoom(id: "Den", name: "Den"), attic = HomeUsageRoom(id: "Attic", name: "Attic")
        var selection = HomeUsageSelection()
        #expect(selection.lights == .main)
        selection.lights = .secondary
        selection.parts[.lights] = .vacant
        _ = selection.pick(den, of: [], open: nil)
        selection.settle(both)
        #expect(selection.lights == .secondary && selection.parts[.lights] == .vacant)
        // A room with one kind has no such squircle.
        _ = selection.pick(attic, of: [], open: nil)
        selection.settle(one)
        #expect(selection.lights == .main && selection.parts[.lights] == .vacant)
    }

    // MARK: Suggestions (U7)

    /// On by day with someone there says nothing about a light, whichever kind it is. Left on in the
    /// vacant room does.
    @Test func onlyTimeInAnEmptyRoomIsAProblem() throws {
        func use(_ on: [Range<Date>]) throws -> SuggestionUse {
            var home = Home()
            home.record("strip", on, recorded: all)
            home.record("sensor", what: "occupancy", kind: "occupancySensor", every(8, 21), recorded: all)
            let history = UsageHistory(Array(home.blocks.loaded.values))
            return try #require(SuggestionUse.make([UsageID.home("strip")], history: history, now: home.now, lastSeen: nil, calendar: home.calendar))
        }
        let occupied = try use(every(8, 21)), left = try use(every(8, 23))
        #expect(occupied.on.total > 0 && occupied.empty.total == 0 && occupied.stretches.isEmpty)
        #expect(left.empty.total >= SuggestionUse.leastEmpty && left.stretches.allSatisfy { $0.began == .leftOn })
    }

    // MARK: In the light's popover (U8)

    @Test @MainActor func aKindIsPickedInTheLightsPopover() throws {
        let store = StandardSetStore(file: nil)
        store.tweak(.splitLights, in: "den") { $0.roles["lamp"] = .secondary }
        #expect(store.choices(in: "den").lightRoles == ["lamp": .secondary])
        store.setLightRole(.main, of: "lamp", in: "den")
        // An open row doesn't put its own back.
        store.tweak(.splitLights, in: "den") { $0.roles["strip"] = .main }
        #expect(store.choices(in: "den").lightRoles == ["lamp": .main, "strip": .main])
        store.setLightRole(nil, of: "lamp", in: "den")
        #expect(store.choices(in: "den").lightRoles == ["strip": .main])

        let choice = LightKindChoice(light: "lamp", picked: nil, automatic: .secondary)
        #expect(choice.text == "Automatic (Accent)" && choice.options == [nil, .main, .secondary, .nightLight])
        #expect(LightKindChoice(light: "lamp", picked: .leftOut, automatic: .main).options.last == .leftOut)
    }

    // MARK: The cards fit

    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility5])
    @MainActor func theCardsFitAtEveryTextSize(_ size: DynamicTypeSize) async throws {
        let whole = await HomeUsageTests.sample(.month)
        for lights in HomeUsageLights.allCases {
            let model = HomeUsageModel(hidden: HomeUsageHidden(try #require(UserDefaults(suiteName: "HomeUsageLightsTests.cards"))))
            model.selection.lights = lights
            let cards = VStack {
                HomeUsageLightChoices(model: model, report: whole)
                HomeUsageLightsCards(report: whole, lights: lights, part: .vacant, scenes: UsageSceneNames()) { _ in }
            }
            for width in [343.0, 288] {
                let fitted = UIHostingController(rootView: cards.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: 5_000))
                #expect(fitted.width < width + 1 && fitted.height > 200, "\(lights) \(fitted)")
            }
        }
        let home = den(), room = report(home.usage(room: "Den")), name = "HomeUsageLightsTests.fits"
        let model = HomeUsageModel(hidden: HomeUsageHidden(try #require(UserDefaults(suiteName: name))))
        let card = HomeUsageTogetherCard(report: room, room: "Den", labels: 84, model: model)
        let fitted = UIHostingController(rootView: card.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 343, height: 5_000))
        #expect(fitted.width < 344 && fitted.height > 150, "\(fitted)")
        let moment = room.together.moment(19, of: Set(HomeUsageType.allCases), in: room.usage, isRoom: true)
        let popover = HomeUsageTogetherPopover(moment: moment, usage: room.usage, isRoom: true)
        #expect(UIHostingController(rootView: popover.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: 300, height: 2_000)).width <= 300)
    }
}
