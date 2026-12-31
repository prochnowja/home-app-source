import Foundation
import Testing
import UIKit
@testable import HomeApp

@MainActor
struct SceneSelectorTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func scene(_ id: String, active: Bool, ranAgo hours: Double?) -> RoomScene {
        RoomScene(id: id, name: id.capitalized, kind: .other, isActive: active,
                  lastRun: hours.map { now.addingTimeInterval(-$0 * 3600) })
    }

    private func freshDefaults() -> UserDefaults {
        let name = "SceneSelectorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // A2
    @Test func twoActiveScenesShowTheOneRunMostRecently() {
        let scenes = [scene("movie", active: true, ranAgo: 0.4), scene("reading", active: true, ranAgo: 2.5),
                      scene("bright", active: false, ranAgo: 0.1)]
        #expect(SceneSelection.shown(scenes)?.id == "movie")
        #expect(SceneSelection.shown(scenes.reversed())?.id == "movie")
        // An inactive scene that ran later doesn't win.
        #expect(SceneSelection.shown(scenes)?.id != "bright")
        // One that ran beats one active with no run time.
        #expect(SceneSelection.shown([scene("never", active: true, ranAgo: nil), scene("ran", active: true, ranAgo: 30)])?.id == "ran")
    }

    // A3, A7
    @Test func noActiveSceneShowsNoScene() {
        let scenes = [scene("movie", active: false, ranAgo: 1), scene("reading", active: false, ranAgo: 2)]
        let shown = SceneSelection.shown(scenes)
        #expect(shown == nil)
        #expect(SceneSelection.noSceneSymbol == "circle.dashed")
        #expect(UIImage(systemName: SceneSelection.noSceneSymbol) != nil)
        #expect(SceneSelection.accessibilityLabel(shown) == "No Scene")
        #expect(SceneSelection.accessibilityLabel(scenes[0]) == "Scene: Movie")
        let automation = RoomScene(id: "a", name: "Lamps at Sunset Actions 2", kind: .other, isActive: true)
        #expect(SceneSelection.accessibilityLabel(automation, automationScenes: [automation]) == "Scene: Lamps at Sunset, from an automation")
    }

    // A3: the sample Living Room has scenes and none active; the Bedroom has two active.
    @Test func sampleRoomsShowNoSceneAndTheLatestActive() throws {
        let living = try #require(SampleHomeStore.otherRooms().first { $0.name == "Living Room" })
        #expect(!living.scenes.isEmpty)
        #expect(SceneSelection.shown(living.scenes + living.automationScenes) == nil)
        let bedroom = SampleHomeStore.bedroom()
        #expect(SceneSelection.shown(bedroom.scenes + bedroom.automationScenes)?.name == "Reading")
    }

    // A4 (logic): running a scene makes it the one shown.
    @Test func runningASceneMakesItTheOneShown() async throws {
        let store = SampleHomeStore()
        let room = try #require(store.room)
        let sunset = try #require(room.automationScenes.first)
        #expect(await store.run(sunset))
        let after = try #require(store.room)
        #expect(SceneSelection.shown(after.scenes + after.automationScenes)?.id == sunset.id)
    }

    // Fix 3: a run updates the room's snapshot (its run time and the scene shown) at once.
    @Test func runningASceneUpdatesItsRunTimeInTheRoom() async throws {
        let store = SampleHomeStore()
        let reading = try #require(store.room?.scenes.first { $0.name == "Reading" })
        let before = Date.now
        #expect(await store.run(reading))
        let after = try #require(store.room?.scenes.first { $0.id == reading.id })
        #expect((after.lastRun ?? .distantPast) >= before)
        let room = try #require(store.room)
        #expect(SceneSelection.shown(room.scenes + room.automationScenes)?.id == reading.id)
    }

    @Test func automationScenesAreLabeledByTheAutomationsName() {
        #expect(SceneSelection.automationLabel("Sunset Lamps Actions") == "Sunset Lamps")
        #expect(SceneSelection.automationLabel("Late Motion Actions 3") == "Late Motion")
        // A name typed for the scene (15h) shows as typed.
        #expect(SceneSelection.automationLabel("Evening Glow") == "Evening Glow")
        #expect(SceneSelection.automationLabel("Actions") == "Actions")
        #expect(SceneSelection.automationLabel("Room 2") == "Room 2")
    }

    @Test func rowsListActiveFirstThenMostRecentlyRun() {
        let rows = SceneSelection.rows([scene("old", active: false, ranAgo: 50), scene("on", active: true, ranAgo: 9),
                                        scene("never", active: false, ranAgo: nil), scene("recent", active: false, ranAgo: 1)])
        #expect(rows.map(\.id) == ["on", "recent", "old", "never"])
    }

    // A5
    @Test func aScenesSymbolAndColorAreKeptAcrossLaunchesAndDefaultGoesBack() {
        let defaults = freshDefaults()
        let reading = RoomScene(id: "reading-set", name: "Reading", kind: .other)
        let icons = SceneIcons(defaults: defaults)
        #expect(icons.symbol(for: reading, isVacuum: false) == "house.fill")
        #expect(icons.color(for: reading) == .blue)
        icons.setSymbol("book.fill", for: reading.id)
        icons.setColor(.amber, for: reading.id)

        let relaunched = SceneIcons(defaults: defaults)
        #expect(relaunched.symbol(for: reading, isVacuum: false) == "book.fill")
        #expect(relaunched.chosenSymbol(for: reading.id) == "book.fill")
        #expect(relaunched.color(for: reading) == .amber)
        // Keyed by the action set's ID, not the name.
        #expect(relaunched.color(for: RoomScene(id: "other-set", name: "Reading", kind: .other)) == .blue)

        relaunched.setSymbol(nil, for: reading.id)
        let reset = SceneIcons(defaults: defaults)
        #expect(reset.symbol(for: reading, isVacuum: false) == "house.fill")
        #expect(reset.color(for: reading) == .blue)
        #expect(reset.symbol(for: reading, isVacuum: true) == "robotic.vacuum.fill")
    }

    // Icons: a scene from an automation has that automation's icon.
    @Test func aSceneFromAnAutomationHasItsIcon() {
        let automations = AutomationIcons(defaults: nil), icons = SceneIcons(defaults: nil)
        let scene = RoomScene(id: "set", name: "Lamps Actions", kind: .other, source: .init(triggerID: "lamps", group: .empty))
        func symbol(_ scene: RoomScene) -> String { icons.symbol(for: scene, isVacuum: false, automations: automations) }
        // Its kind's, as in the Automations list, then the one chosen there.
        #expect(symbol(scene) == RoomAutomation.Group.empty.systemImage)
        automations.set("sunset", for: "lamps")
        #expect(symbol(scene) == "sunset")
        #expect(icons.symbol(for: scene, isVacuum: true, automations: automations) == "robotic.vacuum.fill")
        // The scene's own choice comes first; Default goes back to the automation's.
        icons.setSymbol("book.fill", for: "set")
        #expect(symbol(scene) == "book.fill" && icons.defaultSymbol(for: scene, isVacuum: false, automations: automations) == "sunset")
        // Not found, or run by several: the plain default, never one found by its name.
        #expect(symbol(RoomScene(id: "lost", name: "lamps", kind: .other, source: .init())) == "house.fill")
    }

    // Sparkles are for Apple Intelligence: a choice saved before then shows as Default and stays saved.
    @Test func sparklesAreNotOfferedAndASavedOneIsNotBlank() throws {
        #expect(!(SceneIcons.options + AutomationIcons.options + LightIcons.options + LightIcons.plugOptions).contains("sparkles"))
        let defaults = freshDefaults(), scene = RoomScene(id: "set", name: "Reading", kind: .other)
        SceneIcons(defaults: defaults).setSymbol("sparkles", for: "set")
        SceneIcons(defaults: defaults).setColor(.amber, for: "set")
        let icons = SceneIcons(defaults: defaults)
        #expect(icons.symbol(for: scene, isVacuum: false) == "house.fill" && icons.chosenSymbol(for: "set") == nil)
        #expect(icons.color(for: scene) == .amber && icons.choices["set"]?.symbol == "sparkles")

        let automations = AutomationIcons(defaults: nil)
        automations.set("sparkles", for: "lamps")
        #expect(automations.chosen(for: "lamps") == nil && automations.choices["lamps"] == "sparkles")

        // String Lights keeps its meaning, with another symbol.
        let lights = LightIcons(defaults: nil)
        for kind in [Device.Kind.light, .outlet] {
            let device = Device(id: "string", name: "String", kind: kind, reachable: true, unreachableSince: nil,
                                channels: [Channel(id: "one", name: "String", isOn: true, level: nil)])
            lights.set("sparkles", for: device)
            #expect(lights.symbol(for: device) == LightIcons.stringLights)
            #expect(lights.symbol(channelID: "one", kind: kind, default: "power") == LightIcons.stringLights)
        }
        #expect(LightIcons.label(LightIcons.stringLights) == "String Lights")
    }

    @Test func voiceOverSaysASceneIsFromAnAutomation() {
        let lamps = RoomScene(id: "a", name: "Lamps Actions", kind: .other), reading = RoomScene(id: "b", name: "Reading", kind: .other)
        #expect(SceneSelection.accessibilityLabel(lamps, automationScenes: [lamps]) == "Scene: Lamps, from an automation")
        #expect(SceneSelection.accessibilityLabel(reading, automationScenes: [lamps]) == "Scene: Reading")
    }

    @Test func everySceneSymbolExists() {
        for symbol in SceneIcons.options {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol)")
        }
    }

    // A6
    @Test func nearValuesMatch() {
        #expect(SceneMatch.matches(target: 70, current: 71, value: .brightness))
        #expect(SceneMatch.matches(target: 70, current: 69, value: .brightness))
        #expect(!SceneMatch.matches(target: 70, current: 72, value: .brightness))
        #expect(SceneMatch.matches(target: 30, current: 31, value: .hue))
        #expect(SceneMatch.matches(target: 30, current: 29.2, value: .hue))
        #expect(SceneMatch.matches(target: 30, current: 32, value: .hue))
        #expect(!SceneMatch.matches(target: 30, current: 32.5, value: .hue))
        // A scene's 29° as HomeKit keeps it, against what a pale light strip reports (F3e, L11).
        for (reported, matches) in [(29.0, true), (28, true), (27, true), (26, false), (31, true), (32, false)] {
            #expect(SceneMatch.matches(target: 29.000001192092608, current: reported, value: .hue) == matches)
        }
        #expect(SceneMatch.matches(target: 370, current: 372, value: .colorTemperature))
        #expect(SceneMatch.matches(target: 370, current: 368, value: .colorTemperature))
        #expect(!SceneMatch.matches(target: 370, current: 373, value: .colorTemperature))
        // Hue goes around the circle (fix 1).
        #expect(SceneMatch.matches(target: 359, current: 0, value: .hue))
        #expect(SceneMatch.matches(target: 0.5, current: 359.8, value: .hue))
        #expect(SceneMatch.matches(target: 0, current: 360, value: .hue))
        #expect(SceneMatch.matches(target: 358, current: 0, value: .hue))
        #expect(SceneMatch.matches(target: 1, current: 359, value: .hue))
        #expect(!SceneMatch.matches(target: 357, current: 0, value: .hue))
        #expect(!SceneMatch.matches(target: 1, current: 358, value: .hue))
        #expect(!SceneMatch.matches(target: 180, current: 0, value: .hue))
        // Saturation within 1 (fix 2).
        #expect(SceneMatch.matches(target: 90, current: 89, value: .saturation))
        #expect(SceneMatch.matches(target: 90, current: 90.8, value: .saturation))
        #expect(!SceneMatch.matches(target: 90, current: 88.5, value: .saturation))
        // Power and other values match only exactly; an unread value never does.
        #expect(SceneMatch.matches(target: 1, current: 1, value: .other))
        #expect(!SceneMatch.matches(target: 1, current: 0, value: .other))
        #expect(!SceneMatch.matches(target: 50, current: 51, value: .other))
        #expect(!SceneMatch.matches(target: 70, current: nil, value: .brightness))
        #expect(SceneMatch.isActive([true, true]))
        #expect(!SceneMatch.isActive([true, false]))
        #expect(!SceneMatch.isActive([]))
    }
}
