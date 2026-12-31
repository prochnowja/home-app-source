import Foundation
import Observation

/// Each light's chosen icon (12d): kept in this app only (Apple Home has its own icon set), on
/// this device, like the room's remembered light mix. A choice is stored under the light's row ID
/// and, for a single light, its channel's ID too, so the automation builder (which names the
/// channel) shows the same icon. A group's choice stays on the group's row, not its members.
@MainActor
@Observable
final class LightIcons {
    /// String Lights, which were sparkles until 2026-12-24: those are kept for Apple Intelligence.
    static let stringLights = "lightbulb.max.fill"

    /// A saved choice as it's read; what's saved stays.
    private static func current(_ choice: String) -> String { choice == "sparkles" ? stringLights : choice }

    /// The icons offered, all light-related SF Symbols in the SDK.
    static let options: [String] = [
        "lightbulb.fill", "lightbulb.2.fill", "lightbulb.led.fill", "lightbulb.led.wide.fill",
        "lamp.desk.fill", "lamp.table.fill", "lamp.floor.fill", "lamp.ceiling.fill",
        "chandelier.fill", "light.cylindrical.ceiling.fill", "light.recessed.fill", "light.recessed.3.fill",
        "light.panel.fill", "light.overhead.left.fill", "light.strip.2.fill", "light.ribbon.fill",
        "lightspectrum.horizontal", "light.beacon.max.fill", "fan.ceiling.fill", stringLights, "tree.fill",
    ]

    /// A purifier's icons (17): air-related SF Symbols.
    static let purifierOptions: [String] = [
        "air.purifier.fill", "air.purifier", "fan.fill", "fan.desk.fill", "fan.floor.fill",
        "wind", "aqi.medium", "leaf.fill", "humidifier.fill",
    ]

    /// A fan's icons (18): the SF Symbols fans, each checked against the SDK (`FanTests`).
    static let fanOptions: [String] = [
        "fan.fill", "fan", "fanblades.fill", "fan.circle.fill", "fan.desk.fill", "fan.floor.fill",
        "fan.ceiling.fill", "fan.and.light.ceiling.fill", "fan.oscillation.fill", "wind",
    ]

    /// A humidifier's icons (22: "a few options for humidifiers / misters in SF Symbols"):
    /// the humidifier and mist SF Symbols, each checked against the SDK (`HumidifierTests`).
    static let humidifierOptions: [String] = [
        "humidifier.fill", "humidifier", "humidifier.and.droplets.fill", "humidifier.and.droplets",
        "dehumidifier.fill", "drop.fill", "drop.halffull", "drop.degreesign.fill", "humidity.fill",
        "cloud.drizzle.fill", "cloud.fog.fill", "water.waves",
    ]

    /// A smart plug's icons (37), by what's plugged in, and the wall switches and relays of 31: one
    /// set for an outlet and a device shown as a Switch, so a choice survives Show As. Each is
    /// checked against the SDK (`SmartPlugIconTests`), which has no ghost, pumpkin or snowman.
    static let plugGroups: [(title: String, symbols: [String])] = [
        (String(localized: "Plugs"), [
            "poweroutlet.type.b.fill", "powerplug.fill", "poweroutlet.strip.fill", "powercord.fill", "power",
            "lightswitch.on.fill", "lightswitch.on", "switch.programmable.fill", "switch.2", "togglepower",
        ]),
        (String(localized: "Exercise"), [
            "figure.walk.treadmill", "figure.run.treadmill", "figure.indoor.cycle", "figure.rower", "dumbbell.fill",
        ]),
        (String(localized: "Kitchen and Laundry"), [
            "cup.and.saucer.fill", "refrigerator.fill", "microwave.fill", "oven.fill", "cooktop.fill",
            "frying.pan.fill", "popcorn.fill", "dishwasher.fill", "washer.fill", "dryer.fill",
        ]),
        (String(localized: "Lights"), [
            "lamp.desk.fill", "lamp.table.fill", "lamp.floor.fill", "lightbulb.fill", "light.strip.2.fill",
        ]),
        (String(localized: "Around the House"), [
            "tv.fill", "desktopcomputer", "printer.fill", "wifi.router.fill", "gamecontroller.fill",
            "fan.fill", "fan.desk.fill", "fan.floor.fill", "heater.vertical.fill", "humidifier.fill",
            "air.purifier.fill", "hifispeaker.fill", "fish.fill", "battery.100percent.bolt", "bolt.car.fill",
        ]),
        (String(localized: "Holiday"), [
            "tree.fill", stringLights, "gift.fill", "star.fill", "snowflake",
            "theatermasks.fill", "moon.stars.fill", "party.popper.fill", "balloon.2.fill", "fireplace.fill",
        ]),
    ]

    static let plugOptions: [String] = plugGroups.flatMap(\.symbols)

    /// The options for a kind: a purifier's, a fan's, a humidifier's, a plug's, else the lights'.
    static func options(for kind: Device.Kind) -> [String] {
        switch kind {
        case .purifier: purifierOptions
        case .fan: fanOptions
        case .humidifier: humidifierOptions
        case .outlet, .powerSwitch: plugOptions
        default: options
        }
    }

    /// The titled groups a kind's options come in (37); none for the others' single grid.
    static func groups(for kind: Device.Kind) -> [(title: String, symbols: [String])] {
        kind == .outlet || kind == .powerSwitch ? plugGroups : []
    }

    /// Kinds whose icon can be changed: lights, purifiers (17), fans (18), humidifiers (22),
    /// switches (31) and outlets (37).
    static func canChoose(_ kind: Device.Kind) -> Bool {
        switch kind {
        case .light, .purifier, .fan, .humidifier, .powerSwitch, .outlet: true
        case .television, .speaker, .shade, .lock, .garageDoor: false
        }
    }

    /// VoiceOver's name for an option.
    static func label(_ symbol: String) -> String {
        switch symbol {
        case "air.purifier.fill": String(localized: "Purifier")
        case "air.purifier": String(localized: "Purifier Outline")
        case "fan.fill": String(localized: "Fan")
        case "fan": String(localized: "Fan Outline")
        case "fanblades.fill": String(localized: "Fan Blades")
        case "fan.circle.fill": String(localized: "Round Fan")
        case "fan.and.light.ceiling.fill": String(localized: "Ceiling Fan with Light")
        case "fan.oscillation.fill": String(localized: "Oscillating Fan")
        case "fan.desk.fill": String(localized: "Desk Fan")
        case "fan.floor.fill": String(localized: "Floor Fan")
        case "wind": String(localized: "Wind")
        case "aqi.medium": String(localized: "Air Quality")
        case "leaf.fill": String(localized: "Leaf")
        case "humidifier.fill": String(localized: "Humidifier")
        case "humidifier": String(localized: "Humidifier Outline")
        case "humidifier.and.droplets.fill": String(localized: "Humidifier with Mist")
        case "humidifier.and.droplets": String(localized: "Humidifier with Mist Outline")
        case "dehumidifier.fill": String(localized: "Dehumidifier")
        case "drop.fill": String(localized: "Drop")
        case "drop.halffull": String(localized: "Half Drop")
        case "drop.degreesign.fill": String(localized: "Drop with Degree")
        case "humidity.fill": String(localized: "Humidity")
        case "cloud.drizzle.fill": String(localized: "Drizzle")
        case "cloud.fog.fill": String(localized: "Mist")
        case "water.waves": String(localized: "Water")
        case "lightbulb.fill": String(localized: "Bulb")
        case "lightbulb.2.fill": String(localized: "Two Bulbs")
        case "lightbulb.led.fill": String(localized: "LED Bulb")
        case "lightbulb.led.wide.fill": String(localized: "Wide LED Bulb")
        case "lamp.desk.fill": String(localized: "Desk Lamp")
        case "lamp.table.fill": String(localized: "Table Lamp")
        case "lamp.floor.fill": String(localized: "Floor Lamp")
        case "lamp.ceiling.fill": String(localized: "Pendant")
        case "chandelier.fill": String(localized: "Chandelier")
        case "light.cylindrical.ceiling.fill": String(localized: "Ceiling Cylinder")
        case "light.recessed.fill": String(localized: "Recessed Light")
        case "light.recessed.3.fill": String(localized: "Recessed Lights")
        case "light.panel.fill": String(localized: "Light Panel")
        case "light.overhead.left.fill": String(localized: "Overhead Light")
        case "light.strip.2.fill": String(localized: "Light Strip")
        case "light.ribbon.fill": String(localized: "Light Ribbon")
        case "lightspectrum.horizontal": String(localized: "Color Strip")
        case "light.beacon.max.fill": String(localized: "Beacon")
        case "fan.ceiling.fill": String(localized: "Ceiling Fan Light")
        case stringLights: String(localized: "String Lights")
        case "tree.fill": String(localized: "Christmas Tree")
        case "lightswitch.on.fill": String(localized: "Wall Switch")
        case "lightswitch.on": String(localized: "Wall Switch Outline")
        case "switch.2": String(localized: "Relay")
        case "switch.programmable.fill": String(localized: "Smart Switch")
        case "togglepower": String(localized: "Power Toggle")
        case "power": String(localized: "Power")
        case "powerplug.fill": String(localized: "Plug")
        case "poweroutlet.type.b.fill": String(localized: "Outlet")
        case "poweroutlet.strip.fill": String(localized: "Power Strip")
        case "powercord.fill": String(localized: "Power Cord")
        case "figure.walk.treadmill": String(localized: "Walking on a Treadmill")
        case "figure.run.treadmill": String(localized: "Running on a Treadmill")
        case "figure.indoor.cycle": String(localized: "Exercise Bike")
        case "figure.rower": String(localized: "Rowing Machine")
        case "dumbbell.fill": String(localized: "Weights")
        case "cup.and.saucer.fill": String(localized: "Coffee")
        case "refrigerator.fill": String(localized: "Refrigerator")
        case "microwave.fill": String(localized: "Microwave")
        case "oven.fill": String(localized: "Oven")
        case "cooktop.fill": String(localized: "Cooktop")
        case "frying.pan.fill": String(localized: "Frying Pan")
        case "popcorn.fill": String(localized: "Popcorn")
        case "dishwasher.fill": String(localized: "Dishwasher")
        case "washer.fill": String(localized: "Washer")
        case "dryer.fill": String(localized: "Dryer")
        case "tv.fill": String(localized: "TV")
        case "desktopcomputer": String(localized: "Computer")
        case "printer.fill": String(localized: "Printer")
        case "wifi.router.fill": String(localized: "Router")
        case "gamecontroller.fill": String(localized: "Game Console")
        case "heater.vertical.fill": String(localized: "Heater")
        case "hifispeaker.fill": String(localized: "Speaker")
        case "fish.fill": String(localized: "Aquarium")
        case "battery.100percent.bolt": String(localized: "Battery Charger")
        case "bolt.car.fill": String(localized: "Car Charger")
        case "gift.fill": String(localized: "Gift")
        case "star.fill": String(localized: "Star")
        case "snowflake": String(localized: "Snowflake")
        case "theatermasks.fill": String(localized: "Masks")
        case "moon.stars.fill": String(localized: "Moon and Stars")
        case "party.popper.fill": String(localized: "Party Popper")
        case "balloon.2.fill": String(localized: "Balloons")
        case "fireplace.fill": String(localized: "Fireplace")
        default: symbol
        }
    }

    /// VoiceOver's name for a fan's option (18): a ceiling fan is a fan here, not its light.
    static func fanLabel(_ symbol: String) -> String {
        symbol == "fan.ceiling.fill" ? String(localized: "Ceiling Fan") : label(symbol)
    }

    static let shared = LightIcons()
    static let choicesKey = "lightIconChoices"

    private(set) var choices: [String: String]
    /// nil keeps choices in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        choices = (defaults?.dictionary(forKey: Self.choicesKey) as? [String: String]) ?? [:]
    }

    /// The icon to draw for a device: its chosen one for a light, else its kind's.
    func symbol(for device: Device) -> String {
        guard Self.canChoose(device.kind) else { return device.systemImage }
        return chosen(for: device) ?? device.systemImage
    }

    /// The light's own choice, nil for Default. A choice from another kind's set (a light's icon
    /// on a channel since shown as a switch, 31) shows the kind's default instead, but stays stored
    /// for when it's shown as that kind again.
    func chosen(for device: Device) -> String? {
        let choice = choices[device.id] ?? (device.channels.count == 1 ? choices[device.channels[0].id] : nil)
        return choice.map(Self.current).flatMap { Self.options(for: device.kind).contains($0) ? $0 : nil }
    }

    /// The icon for an automation step's device, which the builder knows by channel.
    func symbol(channelID: String, kind: Device.Kind, default fallback: String) -> String {
        guard Self.canChoose(kind), let choice = choices[channelID].map(Self.current), Self.options(for: kind).contains(choice) else {
            return fallback
        }
        return choice
    }

    /// The icon of a plain outlet's squircle and slide (37), by its service. HomeKit may list it as a
    /// switch, but shown as an outlet it takes the plugs' icons.
    func symbol(outlet id: String) -> String {
        symbol(channelID: id, kind: .outlet, default: Device.outletSymbol)
    }

    /// Choose an icon, or nil for Default.
    func set(_ symbol: String?, for device: Device) {
        var keys = [device.id]
        if device.channels.count == 1 { keys.append(device.channels[0].id) }
        for key in keys { choices[key] = symbol }
        defaults?.set(choices, forKey: Self.choicesKey)
    }
}

extension Device {
    /// The icon drawn wherever this device shows: a light's chosen icon, else its kind's.
    @MainActor var icon: String { LightIcons.shared.symbol(for: self) }
}

extension Device {
    /// A group's member as a light of its own (12d): its row's icon and its settings popover, keyed
    /// by its channel, so its Change Icon choice is the same one it shows as a row of its own.
    nonisolated static func groupMember(_ channel: Channel, reachable: Bool) -> Device {
        Device(id: channel.id, name: channel.name, kind: .light, reachable: reachable, channels: [channel])
    }
}
