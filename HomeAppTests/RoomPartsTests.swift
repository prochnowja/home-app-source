import Foundation
import Testing
import UIKit
@testable import HomeApp

/// F3g - Living Room Template: the closed Vacant row and the default icons (S10 to S12), against
/// made-up homes only.
@MainActor
struct RoomPartsTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = AutomationDraft.Condition.between(time(6, 30), time(20))

    // MARK: S10

    /// Room Vacant does everything but these, which Room Occupied turns on.
    private func den(missing: [String], hours: [AutomationDraft.Condition] = [day], name: String = "Room Vacant") -> Den {
        Den { drafts in
            drafts[1].name = name
            drafts.remove(at: 2)
            drafts[0].steps = [Sample.lamp, Sample.strip, Sample.ceiling, Sample.fan].map { .init(channelID: $0, on: true, level: 50) }
            drafts[1].steps = [Sample.lamp, Sample.strip, Sample.ceiling, Sample.fan, Sample.glow, Sample.humidifier].filter { !missing.contains($0) }.map { .init(channelID: $0, on: false) }
                + [.init(channelID: Sample.purifier, on: true, mode: .auto)]
            drafts[1].conditions = hours
        }
    }

    @Test func theClosedVacantRowNamesWhatItAdds() throws {
        #expect(!den(missing: []).has(.oneVacant))
        #expect(try den(missing: [Sample.lamp]).plan(.oneVacant).closed == "Turns off the Floor Lamp, in Room Vacant")
        #expect(try den(missing: [Sample.lamp, Sample.strip]).plan(.oneVacant).closed == "Turns off the Floor Lamp and Light Strip, in Room Vacant")
        #expect(try den(missing: [Sample.lamp, Sample.strip, Sample.ceiling]).plan(.oneVacant).closed == "Turns off 3 lights, in Room Vacant")
        #expect(try den(missing: [Sample.lamp, Sample.strip, Sample.fan]).plan(.oneVacant).closed == "Turns off 3 devices, in Room Vacant")
        // What the timeline calls it.
        #expect(try den(missing: [Sample.lamp], name: StandardKind.vacant.name(in: "Bedroom")).plan(.oneVacant).closed == "Turns off the Floor Lamp, in Everything")
    }

    @Test func theClosedVacantRowSaysWhenItsHoursChange() throws {
        let hours = SuggestionText.hours(SuggestionHours(from: Self.time(6, 30), to: Self.time(20)))
        #expect(try den(missing: [Sample.lamp], hours: [.between(Self.time(6, 30), Self.time(17))]).plan(.oneVacant).closed == "Turns off the Floor Lamp, in Room Vacant. Now runs \(hours)")
        // One that stops others still says that first.
        #expect(try Den().plan(.oneVacant).closed?.hasPrefix("Turns off") == true)
    }

    // MARK: S11

    @Test func partsHaveTheAgreedIconsAndColors() {
        #expect(RoomPart.allCases.map(\.sceneSymbol) == ["sun.horizon.fill", "lightbulb.fill", "air.purifier.fill", "fan.fill", "figure.walk.departure", "bed.double.fill", "figure.walk.departure", "sunset.fill", "lightbulb.2.fill", "blinds.horizontal.closed", "moon.fill", "lock.fill", "door.garage.closed"])
        #expect(RoomPart.allCases.map(\.color) == [.amber, .amber, .teal, .teal, .blue, .indigo, .blue, .amber, .amber, .blue, .indigo, .brown, .brown])
        for part in RoomPart.allCases {
            #expect(UIImage(systemName: part.sceneSymbol) != nil && UIImage(systemName: part.automationSymbol) != nil)
            #expect(AutomationIcons.label(part.automationSymbol) != part.automationSymbol)
        }
    }

    @Test func aBedroomsScenesAndAutomationsKnowTheirPart() throws {
        let den = Den()
        den.addScene("up", "Good Morning", [])
        den.bedtimes?.setMorning(UsageID.scene("Good Morning"), in: UsageID.room("Bedroom"), at: .now)
        den.addScene("own", "Reading", [])
        let room = try #require(den.home.room)
        let parts = RoomParts(room, known: [Sample.occupied: .darkLights, Sample.vacant: .vacant], bedtimes: den.bedtimes)
        func part(_ id: String) -> RoomPart? { room.automations.first { $0.id == id }.flatMap(parts.part) }
        func scene(_ id: String) -> RoomPart? { room.scenes.first { $0.id == id }.flatMap(parts.part) }
        #expect(part(Sample.occupied) == .lights && part(Sample.vacant) == .vacant && part(Sample.night) == .bedtime && part(Sample.lampOff) == nil)
        #expect(scene(Sample.scene) == .bedtime && scene("up") == .goodMorning && scene("own") == nil)
        // Without the tags and the kinds nothing is known.
        #expect(RoomParts(room, known: [:], bedtimes: nil) == RoomParts())
    }

    @Test func airWithOnlyAFanIsAFan() {
        var room = Sample.room()
        let vocabulary = AutomationVocabulary(room: room)
        func parts(_ channels: [String]) -> RoomPart? {
            var draft = Sample.drafts[0]
            draft.steps = channels.map { .init(channelID: $0, on: true, level: 30) }
            draft.sceneName = "Bedroom Occupied Air"
            room.automations = [SampleHomeStore.automation(draft, enabled: true, in: vocabulary)]
            let scene = RoomScene(id: "air", name: "Bedroom Occupied Air", kind: .other)
            room.automationScenes = [scene]
            let parts = RoomParts(room, known: [Sample.occupied: .occupied], bedtimes: nil)
            #expect(parts.part(of: scene) == parts.part(of: room.automations[0]))
            return parts.part(of: scene)
        }
        #expect(parts([Sample.fan]) == .fan)
        #expect(parts([Sample.fan, Sample.purifier]) == .air)
    }

    @Test func aChosenIconOrColorWinsAndTakenBackShowsThePart() {
        let icons = SceneIcons(defaults: nil), automations = AutomationIcons(defaults: nil)
        let scene = RoomScene(id: "set", name: "Den Vacant", kind: .other, source: .init(triggerID: "empty", group: .empty))
        func symbol(_ part: RoomPart?) -> String { icons.symbol(for: scene, isVacuum: false, part: part, automations: automations) }
        #expect(symbol(.lights) == "lightbulb.fill" && icons.color(for: scene, part: .lights) == .amber)
        #expect(symbol(nil) == RoomAutomation.Group.empty.systemImage && icons.color(for: scene) == .blue)
        automations.set("sunset", for: "empty")
        #expect(symbol(.lights) == "sunset")
        icons.setSymbol("tv.fill", for: "set")
        // The accent is a choice where it isn't the default.
        icons.setColor(.blue, for: "set", part: .lights)
        #expect(symbol(.lights) == "tv.fill" && icons.color(for: scene, part: .lights) == .blue)
        icons.setColor(.amber, for: "set", part: .lights)
        #expect(icons.choices["set"]?.color == nil)
        icons.setSymbol(nil, for: "set")
        automations.set(nil, for: "empty")
        #expect(symbol(.lights) == "lightbulb.fill" && icons.color(for: scene, part: .lights) == .amber)

        let automation = RoomAutomation(id: "empty", name: "Empty", isEnabled: true, group: .someoneHere, actions: [])
        #expect(automations.symbol(for: automation, part: .fan) == "fan" && automations.symbol(for: automation) == "figure.walk")
        automations.set("bell", for: "empty")
        #expect(automations.symbol(for: automation, part: .fan) == "bell")
    }

    // MARK: S12

    @Test func theOthersCanBeChosen() {
        for name in ["sun.max", "lightbulb.2", "fan", "lightbulb.slash", "house", "sofa", "tv", "moon.stars"] {
            #expect(SceneIcons.options.contains(name + ".fill") && AutomationIcons.options.contains(name), "\(name)")
        }
        for name in ["figure.walk.arrival", "wind"] { #expect(SceneIcons.options.contains(name) && AutomationIcons.options.contains(name), "\(name)") }
        for symbol in SceneIcons.options { #expect(UIImage(systemName: symbol) != nil && SceneIcons.label(symbol) != symbol, "\(symbol)") }
        for symbol in AutomationIcons.options { #expect(UIImage(systemName: symbol) != nil && AutomationIcons.label(symbol) != symbol, "\(symbol)") }
        #expect(Set(SceneIcons.options).count == SceneIcons.options.count)
    }
}
