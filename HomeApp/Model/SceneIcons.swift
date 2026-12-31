import Foundation
import Observation

/// A scene's color in the selector and its list (16): the room colors plus a few more.
nonisolated enum SceneColor: String, CaseIterable, Codable, Sendable {
    case blue, amber, teal, violet, orange, pink, indigo
    /// Only what locks up has it (F3.32, W5): it isn't one to pick.
    case brown

    /// Those someone can pick.
    static let choices = allCases.filter { $0 != .brown }

    /// The default: the accent.
    static let standard = SceneColor.blue

    /// VoiceOver's name for it.
    var label: String {
        switch self {
        case .blue: String(localized: "Blue")
        case .amber: String(localized: "Amber")
        case .teal: String(localized: "Teal")
        case .violet: String(localized: "Violet")
        case .orange: String(localized: "Orange")
        case .pink: String(localized: "Pink")
        case .indigo: String(localized: "Indigo")
        case .brown: String(localized: "Brown")
        }
    }
}

/// Each scene's chosen symbol and color (16), kept in this app only and on this device, like the
/// lights' icons (`LightIcons`), keyed by the action set's ID. Default: its kind's symbol in the
/// accent, or what goes with what it's for in its room (`RoomPart`; F3g, S11).
@MainActor
@Observable
final class SceneIcons {
    nonisolated struct Choice: Codable, Equatable, Sendable {
        var symbol: String?
        var color: SceneColor?
    }

    /// The symbols offered.
    static let options: [String] = [
        "sun.horizon.fill", "sun.max.fill", "sunset.fill", "moon.fill", "moon.stars.fill",
        "bed.double.fill", "sofa.fill", "book.fill", "tv.fill", "film.fill", "music.note", "gamecontroller.fill",
        "fork.knife", "cup.and.saucer.fill", "party.popper.fill", "gift.fill", "flame.fill", "leaf.fill",
        "snowflake", "house.fill", "figure.walk.departure", "figure.walk.arrival", "lightbulb.fill",
        "lightbulb.2.fill", "lightbulb.slash.fill", "lamp.floor.fill", "fan.fill", "wind", "robotic.vacuum.fill",
    ]

    /// VoiceOver's name for an option.
    static func label(_ symbol: String) -> String {
        switch symbol {
        case "sun.horizon.fill": String(localized: "Sunrise")
        case "sun.max.fill": String(localized: "Sun")
        case "sunset.fill": String(localized: "Sunset")
        case "moon.fill": String(localized: "Moon")
        case "moon.stars.fill": String(localized: "Moon and Stars")
        case "bed.double.fill": String(localized: "Bed")
        case "sofa.fill": String(localized: "Couch")
        case "book.fill": String(localized: "Book")
        case "tv.fill": String(localized: "TV")
        case "film.fill": String(localized: "Film")
        case "music.note": String(localized: "Music")
        case "gamecontroller.fill": String(localized: "Game Controller")
        case "fork.knife": String(localized: "Dinner")
        case "cup.and.saucer.fill": String(localized: "Coffee")
        case "party.popper.fill": String(localized: "Party")
        case "gift.fill": String(localized: "Gift")
        case "flame.fill": String(localized: "Fire")
        case "leaf.fill": String(localized: "Leaf")
        case "snowflake": String(localized: "Snowflake")
        case "house.fill": String(localized: "House")
        case "figure.walk.departure": String(localized: "Leaving")
        case "figure.walk.arrival": String(localized: "Arriving")
        case "lightbulb.fill": String(localized: "Bulb")
        case "lightbulb.2.fill": String(localized: "Two Bulbs")
        case "lightbulb.slash.fill": String(localized: "Bulb Off")
        case "lamp.floor.fill": String(localized: "Floor Lamp")
        case "fan.fill": String(localized: "Fan")
        case "wind": String(localized: "Wind")
        case "robotic.vacuum.fill": String(localized: "Vacuum")
        case "lock.fill": String(localized: "Lock")
        case "door.garage.closed": String(localized: "Garage Door")
        default: symbol
        }
    }

    static let shared = SceneIcons()
    static let choicesKey = "sceneIconChoices"

    private(set) var choices: [String: Choice]
    /// nil keeps choices in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        let data = defaults?.data(forKey: Self.choicesKey)
        choices = data.flatMap { try? JSONDecoder().decode([String: Choice].self, from: $0) } ?? [:]
    }

    /// The symbol to draw: the chosen one, else its default.
    func symbol(for scene: RoomScene, isVacuum: Bool, part: RoomPart? = nil, automations: AutomationIcons = .shared) -> String {
        chosenSymbol(for: scene.id) ?? defaultSymbol(for: scene, isVacuum: isVacuum, part: part, automations: automations)
    }

    /// The vacuum's (C3), the icon chosen for the automation it comes from, its part's (F3g), that
    /// automation's own, else its kind's.
    func defaultSymbol(for scene: RoomScene, isVacuum: Bool, part: RoomPart? = nil, automations: AutomationIcons = .shared) -> String {
        if !isVacuum, let symbol = scene.source?.triggerID.flatMap(automations.chosen) ?? part?.sceneSymbol ?? scene.source?.group?.systemImage { return symbol }
        return scene.systemImage(isVacuum: isVacuum)
    }

    /// The scene an automation runs or keeps its actions in, by its name: its own icon, else its part's
    /// (F3g, N7). One that isn't in the room yet goes by the part alone.
    func symbol(named name: String?, in room: RoomSnapshot, isVacuum: (String) -> Bool = { _ in false }, part: RoomPart?) -> String {
        guard let name, let scene = (room.scenes + room.automationScenes + room.homeScenes).first(where: { $0.name == name }) else { return part?.sceneSymbol ?? RoomScene.defaultSymbol }
        return symbol(for: scene, isVacuum: isVacuum(scene.id), part: part)
    }

    func color(for scene: RoomScene, part: RoomPart? = nil) -> SceneColor {
        choices[scene.id]?.color ?? part?.color ?? .standard
    }

    /// The scene's own symbol choice, nil for Default. Sparkles, offered until 2026-12-24, count as
    /// Default; the saved choice stays.
    func chosenSymbol(for sceneID: String) -> String? { choices[sceneID]?.symbol.flatMap { $0 == "sparkles" ? nil : $0 } }

    /// Choose a symbol; nil goes back to Default (its kind's symbol in the accent).
    func setSymbol(_ symbol: String?, for sceneID: String) {
        update(sceneID) { choice in
            choice.symbol = symbol
            if symbol == nil { choice.color = nil }
        }
    }

    /// The default isn't kept as a choice, so it can change with what the scene is for.
    func setColor(_ color: SceneColor, for sceneID: String, part: RoomPart? = nil) {
        setColor(color, for: sceneID, default: part?.color ?? .standard)
    }

    func setColor(_ color: SceneColor, for sceneID: String, default standard: SceneColor) {
        update(sceneID) { $0.color = color == standard ? nil : color }
    }

    private func update(_ sceneID: String, _ change: (inout Choice) -> Void) {
        var choice = choices[sceneID] ?? Choice()
        change(&choice)
        choices[sceneID] = choice == Choice() ? nil : choice
        if let data = try? JSONEncoder().encode(choices) { defaults?.set(data, forKey: Self.choicesKey) }
    }
}
