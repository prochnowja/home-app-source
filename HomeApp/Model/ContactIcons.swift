import Foundation
import Observation

/// Each contact sensor's chosen icon (35): kept in this app only and on this device, like the
/// lights' and automations' (`LightIcons`, `AutomationIcons`), keyed by the sensor's service UUID.
/// Default: its Show As kind's icon. Show As puts it back to Default, so a door never keeps a
/// freezer's snowflake. A symbol with an open twin (a door, a window) swaps to it while open.
@MainActor
@Observable
final class ContactIcons {
    /// The icons offered (A9: "more options to choose from"), in three groups, each name
    /// checked against the SDK (`ContactSensorTests`). SF Symbols has no mailbox, cooler or chest
    /// freezer: the plainest boxes and the envelope stand in.
    nonisolated static let groups: [(title: String, symbols: [String])] = [
        (String(localized: "Doors and Windows"), [
            "door.left.hand.closed", "door.right.hand.closed", "door.sliding.left.hand.closed",
            "door.sliding.right.hand.closed", "door.french.closed", "door.garage.closed",
            "window.vertical.closed", "window.horizontal.closed", "window.casement.closed", "window.awning.closed",
            "window.ceiling.closed", "curtains.closed", "blinds.horizontal.closed",
        ]),
        (String(localized: "Appliances"), [
            "snowflake", "refrigerator", "thermometer.snowflake", "archivebox", "cabinet", "washer", "dryer",
            "dishwasher", "oven", "microwave", "stove", "shippingbox", "cube.box", "envelope",
        ]),
        (String(localized: "General"), [
            "sensor.fill", "sensor", "house", "lock", "key", "bell", "tray.full", "books.vertical",
            "tshirt", "pawprint", "car.side", "gift", "cross.case", "pills",
        ]),
    ]

    nonisolated static var options: [String] { groups.flatMap(\.symbols) }

    /// A closed symbol's open twin, drawn while the sensor reads open (A2).
    nonisolated static let openVariants: [String: String] = [
        "door.left.hand.closed": "door.left.hand.open",
        "door.right.hand.closed": "door.right.hand.open",
        "door.sliding.left.hand.closed": "door.sliding.left.hand.open",
        "door.sliding.right.hand.closed": "door.sliding.right.hand.open",
        "door.french.closed": "door.french.open",
        "door.garage.closed": "door.garage.open",
        "window.vertical.closed": "window.vertical.open",
        "window.horizontal.closed": "window.horizontal",
        "window.casement.closed": "window.casement",
        "window.awning.closed": "window.awning",
        "window.ceiling.closed": "window.ceiling",
        "curtains.closed": "curtains.open",
        "blinds.horizontal.closed": "blinds.horizontal.open",
    ]

    /// A kind's own icon (closed): a door, a snowflake for a freezer, a window, a sensor.
    nonisolated static func defaultSymbol(for kind: ContactKind) -> String {
        switch kind {
        case .door: "door.left.hand.closed"
        case .freezer: "snowflake"
        case .window: "window.vertical.closed"
        case .sensor: "sensor.fill"
        }
    }

    /// The icon to draw: the chosen one, else the kind's, swapped to its open twin while open.
    nonisolated static func symbol(chosen: String?, kind: ContactKind, open: Bool) -> String {
        let closed = chosen.flatMap { options.contains($0) ? $0 : nil } ?? defaultSymbol(for: kind)
        return open ? (openVariants[closed] ?? closed) : closed
    }

    /// VoiceOver's name for an option.
    nonisolated static func label(_ symbol: String) -> String {
        switch symbol {
        case "door.left.hand.closed": String(localized: "Door")
        case "door.right.hand.closed": String(localized: "Door, Right Hinge")
        case "door.sliding.left.hand.closed": String(localized: "Sliding Door")
        case "door.sliding.right.hand.closed": String(localized: "Sliding Door, Right")
        case "door.french.closed": String(localized: "French Doors")
        case "door.garage.closed": String(localized: "Garage Door")
        case "window.vertical.closed": String(localized: "Window")
        case "window.horizontal.closed": String(localized: "Sliding Window")
        case "window.casement.closed": String(localized: "Casement Window")
        case "window.awning.closed": String(localized: "Awning Window")
        case "window.ceiling.closed": String(localized: "Skylight")
        case "curtains.closed": String(localized: "Curtains")
        case "blinds.horizontal.closed": String(localized: "Blinds")
        case "snowflake": String(localized: "Snowflake")
        case "refrigerator": String(localized: "Refrigerator")
        case "thermometer.snowflake": String(localized: "Thermometer and Snowflake")
        case "archivebox": String(localized: "Chest")
        case "cabinet": String(localized: "Cabinet")
        case "washer": String(localized: "Washer")
        case "dryer": String(localized: "Dryer")
        case "dishwasher": String(localized: "Dishwasher")
        case "oven": String(localized: "Oven")
        case "microwave": String(localized: "Microwave")
        case "stove": String(localized: "Stove")
        case "shippingbox": String(localized: "Box")
        case "cube.box": String(localized: "Cooler")
        case "envelope": String(localized: "Mail")
        case "sensor.fill": String(localized: "Sensor")
        case "sensor": String(localized: "Sensor Outline")
        case "house": String(localized: "House")
        case "lock": String(localized: "Lock")
        case "key": String(localized: "Key")
        case "bell": String(localized: "Bell")
        case "tray.full": String(localized: "Drawer")
        case "books.vertical": String(localized: "Bookcase")
        case "tshirt": String(localized: "Closet")
        case "pawprint": String(localized: "Pet Door")
        case "car.side": String(localized: "Car")
        case "gift": String(localized: "Gift")
        case "cross.case": String(localized: "First Aid")
        case "pills": String(localized: "Medicine")
        default: symbol
        }
    }

    static let shared = ContactIcons()
    static let choicesKey = "contactIconChoices"

    private(set) var choices: [String: String]
    /// nil keeps choices in memory only (the sample home, tests).
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = RoomLightWrites.standardDefaults) {
        self.defaults = defaults
        choices = (defaults?.dictionary(forKey: Self.choicesKey) as? [String: String]) ?? [:]
    }

    /// The sensor's own choice, nil for Default.
    func chosen(for sensorID: String) -> String? { choices[sensorID] }

    /// The icon to draw for a sensor shown as `kind`.
    func symbol(for sensorID: String, kind: ContactKind, open: Bool) -> String {
        Self.symbol(chosen: chosen(for: sensorID), kind: kind, open: open)
    }

    /// Choose an icon, or nil for Default.
    func set(_ symbol: String?, for sensorID: String) {
        guard choices[sensorID] != symbol else { return }
        choices[sensorID] = symbol
        defaults?.set(choices, forKey: Self.choicesKey)
    }
}
