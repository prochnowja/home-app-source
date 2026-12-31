import Foundation
import Observation

/// Each automation's chosen icon (34): kept in this app only and on this device, like the lights'
/// and scenes' (`LightIcons`, `SceneIcons`), keyed by the trigger's UUID. Default: its kind's
/// icon (`RoomAutomation.Group.systemImage`), or its part's in the room (`RoomPart`; F3g, S11). A deleted automation's choice is dropped.
@MainActor
@Observable
final class AutomationIcons {
    /// The icons offered, in the mockup's three groups, each name checked against the SDK
    /// (`AutomationControlsTests`). The mockup's `light.switch.on` isn't a symbol: `lightswitch.on`.
    static let groups: [(title: String, symbols: [String])] = [
        (String(localized: "People and Time"), [
            "figure.walk", "figure.stand", "person.2", "clock", "alarm", "sunrise",
            "sunset", "sun.max", "moon.stars", "house", "door.left.hand.open", "bed.double",
            "figure.walk.arrival", "sofa",
        ]),
        (String(localized: "Devices"), [
            "lightbulb", "lightbulb.2", "lightbulb.slash", "lamp.floor", "fan", "wind", "air.purifier", "humidifier", "drop",
            "thermometer", "tv", "blinds.horizontal.closed", "lightswitch.on", "button.programmable", "lock", "bell",
        ]),
        (String(localized: "Other"), [
            "gearshape", "leaf", "snowflake", "flame", "car",
        ]),
    ]

    static var options: [String] { groups.flatMap(\.symbols) }

    /// VoiceOver's name for an option.
    static func label(_ symbol: String) -> String {
        switch symbol {
        case "figure.walk": String(localized: "Walking")
        case "figure.walk.departure": String(localized: "Leaving")
        case "figure.walk.arrival": String(localized: "Arriving")
        case "figure.stand": String(localized: "Standing")
        case "person.2": String(localized: "People")
        case "clock": String(localized: "Clock")
        case "alarm": String(localized: "Alarm")
        case "sunrise": String(localized: "Sunrise")
        case "sun.horizon": String(localized: "Sun on the Horizon")
        case "sunset": String(localized: "Sunset")
        case "sun.max": String(localized: "Sun")
        case "moon": String(localized: "Moon")
        case "moon.stars": String(localized: "Moon and Stars")
        case "house": String(localized: "House")
        case "door.left.hand.open": String(localized: "Door")
        case "bed.double": String(localized: "Bed")
        case "lightbulb": String(localized: "Bulb")
        case "lightbulb.2": String(localized: "Two Bulbs")
        case "lightbulb.slash": String(localized: "Bulb Off")
        case "sofa": String(localized: "Couch")
        case "wind": String(localized: "Wind")
        case "lamp.floor": String(localized: "Floor Lamp")
        case "fan": String(localized: "Fan")
        case "air.purifier": String(localized: "Purifier")
        case "humidifier": String(localized: "Humidifier")
        case "drop": String(localized: "Drop")
        case "thermometer": String(localized: "Thermometer")
        case "tv": String(localized: "TV")
        case "blinds.horizontal.closed": String(localized: "Shade")
        case "lightswitch.on": String(localized: "Wall Switch")
        case "button.programmable": String(localized: "Button")
        case "lock", "lock.fill": String(localized: "Lock")
        case "door.garage.closed": String(localized: "Garage Door")
        case "bell": String(localized: "Bell")
        case "gearshape": String(localized: "Gear")
        case "leaf": String(localized: "Leaf")
        case "snowflake": String(localized: "Snowflake")
        case "flame": String(localized: "Flame")
        case "car": String(localized: "Car")
        default: symbol
        }
    }

    static let shared = AutomationIcons()
    static let choicesKey = "automationIconChoices"

    private(set) var choices: [String: String]
    /// nil keeps choices in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        choices = (defaults?.dictionary(forKey: Self.choicesKey) as? [String: String]) ?? [:]
    }

    /// The icon to draw: the chosen one, else its default.
    func symbol(for automation: RoomAutomation, part: RoomPart? = nil) -> String {
        chosen(for: automation.id) ?? Self.defaultSymbol(for: automation, part: part)
    }

    /// Its part's (F3g), else its kind's.
    static func defaultSymbol(for automation: RoomAutomation, part: RoomPart?) -> String {
        part?.automationSymbol ?? automation.group.systemImage
    }

    /// The automation's own choice, nil for Default. Sparkles, offered until 2026-12-24, count as
    /// Default; the saved choice stays.
    func chosen(for triggerID: String) -> String? { choices[triggerID].flatMap { $0 == "sparkles" ? nil : $0 } }

    /// Choose an icon, or nil for Default.
    func set(_ symbol: String?, for triggerID: String) {
        guard choices[triggerID] != symbol else { return }
        choices[triggerID] = symbol
        defaults?.set(choices, forKey: Self.choicesKey)
    }

    /// Drops the choices of automations no longer in the home, once HomeKit has loaded them
    /// (nil: not yet, so nothing is dropped).
    func dropDeleted(keeping triggerIDs: Set<String>?) {
        guard let triggerIDs else { return }
        let kept = choices.filter { triggerIDs.contains($0.key) }
        guard kept.count != choices.count else { return }
        choices = kept
        defaults?.set(choices, forKey: Self.choicesKey)
    }
}
