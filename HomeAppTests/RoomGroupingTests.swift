import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// F61: Rooms grouped by template, the template a room gets by itself, and each grouping's own order.
@MainActor
struct RoomGroupingTests {
    private func room(_ name: String, televisions: [RoomTelevision] = [], media: [Device] = [], fixtures: [RoomFixture] = []) -> RoomSnapshot {
        RoomSnapshot(id: name, name: name, sensors: [], scenes: [], lights: [], air: [], media: media, fixtures: fixtures, televisions: televisions)
    }

    private func automatic(_ room: RoomSnapshot, bedtime: Bool = false, bridgeTV: Bool = false, lights: Int = 3) -> RoomTemplateGroup {
        .automatic(for: room, hasBedtime: bedtime, hasBridgeTV: bridgeTV) { lights }
    }

    @Test func automaticIsTheFirstThatFits() {
        #expect(automatic(room("Guest Room"), bedtime: true, bridgeTV: true) == .bedroom)
        #expect(automatic(room("Bedroom")) == .bedroom)
        #expect(automatic(room("Back Porch"), bridgeTV: true) == .outside)
        #expect(automatic(room("Garage")) == .outside)
        #expect(automatic(room("Den"), bridgeTV: true) == .common)
        #expect(automatic(room("Kitchen")) == .interior)
        // Whole words only.
        #expect(automatic(room("Backyardigans Room")) == .interior)
    }

    /// An Apple TV alone, in a room with one light, makes no common area (F3.30, I1).
    @Test func anAppleTVWithOneLightIsInterior() {
        #expect(automatic(room("Gym"), bridgeTV: true, lights: 1) == .interior)
        #expect(automatic(room("Gym"), bridgeTV: true, lights: 2) == .common)
    }

    @Test func sectionsHaveEachRoomOnceInTheTemplatesOrder() {
        let rooms = ["Patio", "Kitchen", "Den", "Office"].map { room($0) }
        let sections = RoomTemplateGroup.sections(rooms: rooms) { ["Patio": .outside, "Den": .common][$0.name] ?? .interior }
        #expect(sections.map(\.id) == [RoomTemplateGroup.common, .interior, .outside].map(\.areaID))
        #expect(sections.map { $0.rooms.map(\.name) } == [["Den"], ["Kitchen", "Office"], ["Patio"]])
    }

    @Test func keysTellTheGroupingsApart() {
        for template in RoomTemplateGroup.allCases {
            #expect(RoomTemplateGroup(areaID: template.areaID) == template)
            #expect(RoomGrouping.template.owns(template.areaID) && !RoomGrouping.area.owns(template.areaID))
        }
        for key in [UUID().uuidString, RoomOrder.key(nil)] {
            #expect(RoomGrouping.area.owns(key) && !RoomGrouping.template.owns(key))
        }
    }

    @Test func choicesAreKeptAndAutomaticClearsThem() throws {
        let suite = "RoomGroupingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = RoomTemplateChoices(defaults: defaults)
        choices.choose(.outside, for: "a")
        choices.choose(.common, for: "b")
        choices.choose(nil, for: "b")
        choices.keep(bedrooms: ["c"])
        let again = RoomTemplateChoices(defaults: defaults)
        #expect(again.chosen == ["a": .outside])
        #expect(again.bedrooms == ["c"])
    }

    /// Done in one grouping leaves the other's places alone (G6).
    @Test func arrangingOneGroupingKeepsTheOthersOrder() throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let interior = RoomTemplateGroup.interior.areaID
        context.insert(RoomPlacement(roomID: "a", areaID: "up", column: 2, position: 0))
        context.insert(AreaPosition(areaID: "up", position: 0))
        try context.save()

        var session = RoomArrangeSession(homeOrders: [interior: ["a", "b"]], homeAreaOrder: [interior], slots: [:], areaOrder: [interior], spacing: 12)
        session.move("a", toColumn: 1, in: interior, heights: ["a": 100, "b": 100])
        let owns = RoomGrouping.template.owns
        RoomOrderStore.save(session, current: [interior: ["a", "b"]],
                            positions: try context.fetch(FetchDescriptor<RoomPosition>()).filter { owns($0.areaID) },
                            placements: try context.fetch(FetchDescriptor<RoomPlacement>()).filter { owns($0.areaID) },
                            areas: try context.fetch(FetchDescriptor<AreaPosition>()).filter { owns($0.areaID) }, in: context)

        let placements = try context.fetch(FetchDescriptor<RoomPlacement>())
        #expect(placements.filter { $0.areaID == "up" }.map(\.column) == [2])
        #expect(placements.contains { $0.areaID == interior && $0.roomID == "a" && $0.column == 1 })
        #expect(try context.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == ["up"])
    }

    /// Reset, which clears every place it's given, leaves the other grouping's alone too, either way round (G6).
    @Test(arguments: RoomGrouping.allCases) func resettingOneGroupingKeepsTheOthersOrder(_ grouping: RoomGrouping) throws {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        let interior = RoomTemplateGroup.interior.areaID
        for area in ["up", interior] {
            context.insert(RoomPlacement(roomID: "a", areaID: area, column: 2, position: 0))
            context.insert(AreaPosition(areaID: area, position: 0))
        }
        try context.save()

        let (shown, other) = grouping == .area ? ("up", interior) : (interior, "up")
        let slots = ["a": RoomColumns.Slot(column: 2, position: 0)]
        var session = RoomArrangeSession(homeOrders: [shown: ["a"]], homeAreaOrder: [shown], slots: [shown: slots], areaOrder: [shown], spacing: 12)
        session.resetToHomeOrder()
        RoomOrderStore.save(session, current: [shown: ["a"]], positions: [],
                            placements: try context.fetch(FetchDescriptor<RoomPlacement>()).filter { grouping.owns($0.areaID) },
                            areas: try context.fetch(FetchDescriptor<AreaPosition>()).filter { grouping.owns($0.areaID) }, in: context)

        #expect(try context.fetch(FetchDescriptor<RoomPlacement>()).map(\.areaID) == [other])
        #expect(try context.fetch(FetchDescriptor<AreaPosition>()).map(\.areaID) == [other])
    }

    /// What lists rooms outside the page keeps the areas' order, and a template's places don't change it (G7).
    @Test func theAreasOrderIgnoresTheTemplates() {
        let rooms = ["Den", "Office", "Patio"].map { room($0) }
        let areas = [RoomArea(id: "down", name: "Downstairs", roomIDs: ["Den", "Patio"]), RoomArea(id: "up", name: "Upstairs", roomIDs: ["Office", "Den"])]
        let sorted = RoomsScreen.byArea(rooms, areas: areas, positions: [],
                                        placements: [RoomPlacement(roomID: "Patio", areaID: RoomTemplateGroup.outside.areaID, column: 0, position: 0)],
                                        areaPositions: [AreaPosition(areaID: RoomTemplateGroup.outside.areaID, position: 0),
                                                        AreaPosition(areaID: "up", position: 0), AreaPosition(areaID: "down", position: 1)])
        #expect(sorted.map(\.name) == ["Den", "Office", "Patio"])
    }
}
