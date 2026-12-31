import Foundation

// 12 - Room Automations and Builder. An automation as the draft card shows
// it: When (what starts it), Only If (conditions), Do (steps). Plain values, so the checks, the
// overlap rule, the summary rule and the HomeKit mapping are tested without HomeKit or a model.

/// A time of day, on a 24-hour clock.
nonisolated struct TimeOfDay: Hashable, Comparable, Codable, Sendable {
    var hour: Int
    var minute: Int

    init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    /// Minutes since midnight.
    var minutes: Int { hour * 60 + minute }

    var isValid: Bool { (0...23).contains(hour) && (0...59).contains(minute) }

    static func < (a: TimeOfDay, b: TimeOfDay) -> Bool { a.minutes < b.minutes }

    /// "21:05": the same on every device, for the description the summary is checked against.
    var fixed: String { String(format: "%02d:%02d", hour, minute) }
}

nonisolated struct AutomationDraft: Equatable, Codable, Sendable {
    enum Sun: String, Codable, Sendable, CaseIterable {
        case sunrise, sunset
    }

    /// A programmable button's press, as HomeKit's input event values.
    enum ButtonPress: Int, Codable, Sendable, CaseIterable {
        case single = 0, double = 1, long = 2
    }

    /// What starts it. HomeKit can run one of these on the home hub.
    enum Start: Equatable, Codable, Sendable {
        /// An occupancy or motion sensor detecting someone, or no one. `waitMinutes` is "for 10
        /// minutes", which HomeKit can't do (the sensor's own timeout decides), so a draft with it
        /// can't be saved.
        case presence(sensorID: String, detected: Bool, waitMinutes: Int? = nil)
        case time(TimeOfDay)
        case sun(Sun, offsetMinutes: Int)
        /// A reading (light level, temperature, humidity) going above or below a value.
        case reading(sensorID: String, above: Bool, value: Double)
        case button(buttonID: String, press: ButtonPress)
        /// A light, switch, outlet or fan turning on or off, by its service (F3b, R17). Only read: an
        /// automation made here can't pick it, and one that has it keeps it.
        case power(channelID: String, on: Bool)
        /// The last person leaving home, by the people who share their location with the home (F3.33). Someone
        /// else could still be inside.
        case lastPersonLeaves
        /// Read from HomeKit, but nothing this app builds (people arriving, several starts).
        case unknown(String)
    }

    enum Condition: Equatable, Codable, Sendable {
        /// From one time to another; past midnight when `to` is earlier.
        case between(TimeOfDay, TimeOfDay)
        /// True: after sunset and before sunrise. False: in daylight.
        case dark(Bool)
        case anyoneHome(Bool)
        /// `orEqual`: "at or below", "at or above" (F3c, N10). Conditions stored before it had none.
        case reading(sensorID: String, above: Bool, value: Double, orEqual: Bool = false)
        /// Calendar weekdays it runs on, 1 (Sunday) to 7.
        case days(Set<Int>)
        /// A break in its hours (F3f, X1): not from one time to the other, the same day. Its hours stay
        /// one `between`, so whatever reads or changes those leaves this alone.
        case outside(TimeOfDay, TimeOfDay)
        /// A contact sensor's door open or closed (F3f, X4), by the sensor's service.
        case contact(sensorID: String, open: Bool)
        /// Someone's in the room, by its occupancy sensor (F3g, S8).
        case someoneHere(sensorID: String)
        /// No one's in the room, by its occupancy sensor (F3.36, V3).
        case vacant(sensorID: String)
        /// No motion right now, by a motion sensor (F30, M10). It never says the room is empty.
        case noMotion(sensorID: String)
        /// A television on or off (F3g, N5), by its service. Not the Apple TV, which HomeKit gives no power for.
        case television(id: String, on: Bool)
        /// A condition set in Home that this app can't read: shown, kept as it is, never changed
        /// here, and it doesn't stop the rest from being saved (12b).
        case setInHome(index: Int, fingerprint: String)

        /// One of each kind at most (each kept condition is its own kind).
        var kind: Int {
            switch self {
            case .between: 0
            case .dark: 1
            case .anyoneHome: 2
            case .reading: 3
            case .days: 4
            case .outside: 5
            case .contact: 6
            case .someoneHere: 7
            case .television: 8
            case .noMotion: 9
            case .vacant: 10
            case .setInHome(let index, _): 100 + index
            }
        }

        var isHours: Bool { if case .between = self { true } else { false } }
        var isBreak: Bool { if case .outside = self { true } else { false } }
        /// A break, a door or a TV: whatever changes the automation keeps it (F3f, X13).
        var isKept: Bool {
            switch self {
            case .outside, .contact, .television: true
            case .between, .dark, .anyoneHome, .reading, .days, .someoneHere, .vacant, .noMotion, .setInHome: false
            }
        }

        /// Occupied and Vacant by one sensor: they never hold together (F3.36, V3).
        func isOpposite(of other: Self) -> Bool {
            switch (self, other) {
            case (.someoneHere(let a), .vacant(let b)), (.vacant(let a), .someoneHere(let b)): a == b
            default: false
            }
        }

        /// As it's stored: a reading from before `orEqual` doesn't have it.
        private enum Stored: Decodable {
            case between(TimeOfDay, TimeOfDay), dark(Bool), anyoneHome(Bool), days(Set<Int>), outside(TimeOfDay, TimeOfDay)
            case contact(sensorID: String, open: Bool), someoneHere(sensorID: String), vacant(sensorID: String), noMotion(sensorID: String)
            case television(id: String, on: Bool)
            case reading(sensorID: String, above: Bool, value: Double, orEqual: Bool?)
            case setInHome(index: Int, fingerprint: String)
        }

        init(from decoder: any Decoder) throws {
            self = switch try Stored(from: decoder) {
            case .between(let from, let to): .between(from, to)
            case .dark(let isDark): .dark(isDark)
            case .anyoneHome(let isHome): .anyoneHome(isHome)
            case .days(let days): .days(days)
            case .outside(let from, let to): .outside(from, to)
            case .contact(let id, let open): .contact(sensorID: id, open: open)
            case .someoneHere(let id): .someoneHere(sensorID: id)
            case .vacant(let id): .vacant(sensorID: id)
            case .noMotion(let id): .noMotion(sensorID: id)
            case .television(let id, let on): .television(id: id, on: on)
            case .reading(let id, let above, let value, let orEqual): .reading(sensorID: id, above: above, value: value, orEqual: orEqual ?? false)
            case .setInHome(let index, let fingerprint): .setInHome(index: index, fingerprint: fingerprint)
            }
        }
    }

    /// One thing it sets.
    struct Step: Equatable, Codable, Sendable, Identifiable {
        /// The service's UUID.
        var channelID: String
        /// On or off; nil leaves the power as it is (HomeKit can set only a level).
        var on: Bool?
        /// Brightness or speed, 1–100; only while on.
        var level: Int?
        /// Other values HomeKit sets on it that this app doesn't change, kept.
        var other: String?
        /// A light's color or white (15, as in 14); only while on. Never Adaptive.
        var color: LightColorChoice?
        /// A purifier's Auto or Manual (17); only while on. nil leaves the mode as it is.
        var mode: PurifierMode?
        /// A fan's Oscillate (`SwingMode`, 18); only while on. nil leaves it as it is (a step made
        /// before 18, or in Home without it); the step popover shows the fan's own then.
        var swing: Bool? = nil
        /// A fan's Direction (`RotationDirection`, 18): true for Air Up; only while on.
        var reversed: Bool? = nil
        /// A humidifier's target humidity in percent (22); only while on. nil keeps its target
        /// (Keep Current Target).
        var target: Int? = nil
        /// A humidifier's Mute (22); only while on. nil leaves it as it is.
        var mute: Bool? = nil
        /// Where a shade goes (F3.19), 0 closed to 100 open. A shade has no on or off, so `on` stays nil.
        var position: Int? = nil

        /// Locks a lock or closes a garage door (F3.32). There's no case for unlocking or opening one, so no
        /// automation made here can: one that does is only read, and said in words (L2).
        var secured: Secured? = nil

        enum Secured: String, Codable, Sendable {
            case locked, closed
        }

        var id: String { channelID }
    }

    /// The HomeKit trigger's UUID for an automation opened from the list; nil for a new one.
    var triggerID: String?
    var name: String
    var start: Start
    var conditions: [Condition] = []
    var steps: [Step] = []
    /// HomeKit's "Turn Off After": puts things back this many minutes after it runs.
    var turnOffAfterMinutes: Int?
    /// An `HMTimerTrigger` (a time with no conditions), read from HomeKit.
    var isTimer = false
    /// Parts read from HomeKit that this app can't change, briefly; the draft can't be saved.
    var unsupported: [String] = []
    /// It also changes accessories in other rooms, so it's changed in the Home app.
    var changesOtherRooms = false
    /// Its actions are a scene this app didn't make for it (a scene of the user's, or one another
    /// automation also runs), by name: When and Only If can change, Do can't.
    var lockedScene: String?
    /// The name of the scene this app keeps its actions in (15h), shown and edited at the top of
    /// Do; nil while Home keeps them (until a save moves them) or for a new automation.
    var sceneName: String?

    /// Whether motion starts it, so its Turn Off After counts from the last motion (F30, M4): HomeKit starts
    /// that over each time there's more.
    func startsWithMotion(_ vocabulary: AutomationVocabulary) -> Bool {
        if case .presence(let id, true, _) = start { vocabulary.sensor(id)?.kind == .motion } else { false }
    }

    /// The list's section for it.
    var group: RoomAutomation.Group {
        switch start {
        case .presence(_, let detected, _): detected ? .someoneHere : .empty
        case .time, .sun: .time
        case .button: .buttons
        case .reading, .power, .lastPersonLeaves, .unknown: .other
        }
    }
}

/// What in the room an automation can use: each light, fan, purifier and TV channel to set, the
/// presence sensors and readings to start or check on, and the buttons. The model's choices are
/// these names only.
nonisolated struct AutomationVocabulary: Equatable, Codable, Sendable {
    struct Target: Equatable, Codable, Sendable, Identifiable {
        var id: String
        var name: String
        var kind: Device.Kind
        var reachable: Bool
        var hasLevel: Bool
        /// Hidden from the room: still named in a description, never offered to add.
        var hidden = false
        /// Its level now, for a step that turns it on without one (12d); never shown to the model.
        var level: Int? = nil
        /// On now, and its color now (15): a new step starts from them, as in Apple Home.
        var isOn = false
        var color: LightColor? = nil
        /// A purifier with Auto / Manual (17), and its mode now.
        var hasMode = false
        var mode: PurifierMode? = nil
        /// Its level's step in percent (a purifier's speeds); nil for free levels.
        var levelStep: Double? = nil
        /// A fan's Oscillate and Direction now (18); nil when it doesn't have them.
        var swing: Bool? = nil
        var reversed: Bool? = nil
        /// A humidifier's target range, target, mute and humidity now (22); nil for anything else.
        var humidifier: HumidifierState? = nil
        /// Where a shade is now, or is going (F3.19), 0 closed to 100 open; `levelStep` is its positions'.
        var position: Int? = nil
        /// What the room shows it as (37, F62): a plug, a Switch, a light or a fan HomeKit may list
        /// as something else; nil for its own kind. Never shown to the model.
        var shownAs: Device.Kind? = nil
        /// What it counts as.
        var shown: Device.Kind { shownAs ?? kind }
        /// Whose colors and controls it has: a plug or a switch shown as a fan has a fan's (F62).
        var styled: Device.Kind { shownAs == .fan ? .fan : kind }
        /// What a light is in (F42, A2). Never shown to the model.
        var hardware: LightHardware? = nil
    }

    struct Sensor: Equatable, Codable, Sendable, Identifiable {
        var id: String
        var name: String
        var kind: SensorReading.Kind
        var reachable: Bool
    }

    struct Button: Equatable, Codable, Sendable, Identifiable {
        var id: String
        var name: String
        var reachable: Bool
        /// The presses it supports (27); nil for all three.
        var presses: [AutomationDraft.ButtonPress]?
    }

    /// A door, window or freezer with a contact sensor (F3f, X4).
    struct Contact: Equatable, Codable, Sendable, Identifiable {
        /// The sensor's service, as its squircle has it.
        var id: String
        var name: String
        var reachable: Bool
    }

    var roomName: String
    var targets: [Target]
    var presence: [Sensor]
    /// Light level, temperature and humidity: a start or a condition.
    var readings: [Sensor]
    /// Air quality (a purifier's sensor, 17): a start only ("When air quality is Fair or worse").
    var airQuality: [Sensor] = []
    var buttons: [Button]
    /// The contact sensors. Nil in one kept from before there were any.
    private var contactSensors: [Contact]?
    var contacts: [Contact] {
        get { contactSensors ?? [] }
        set { contactSensors = newValue }
    }
    /// The televisions whose power Apple Home has (F3g, N5), for a condition only. Nil as above.
    private var tvs: [Contact]?
    var televisions: [Contact] {
        get { tvs ?? [] }
        set { tvs = newValue }
    }

    /// The room's channels, each by its own name when the accessory has several (a relay's
    /// Ceiling Light and Ceiling Fan); names made unique. Hidden ones are marked, so they're
    /// never offered (`offered`) but an automation that sets one still reads right.
    init(room: RoomSnapshot, hidden: Set<String> = [], shownAs: [String: Device.Kind] = [:]) {
        roomName = room.name
        var targets: [Target] = []
        for device in room.lights + room.air + room.media {
            for channel in device.channels {
                guard !targets.contains(where: { $0.id == channel.id }) else { continue }
                let kind: Device.Kind = channel.fanByAssociation ? .fan : device.kind
                // A plug HomeKit marks as a light is one without any choice made here, unless it's hidden (F62).
                let isLit = kind == .outlet && channel.lightByDefault && !hidden.contains(channel.id)
                targets.append(Target(id: channel.id, name: device.channels.count == 1 ? device.name : channel.name,
                                      kind: kind, reachable: device.reachable, hasLevel: channel.level != nil,
                                      hidden: hidden.contains(channel.id), level: channel.level,
                                      isOn: channel.isOn, color: channel.color,
                                      hasMode: channel.purifier?.mode != nil, mode: channel.purifier?.mode,
                                      levelStep: channel.levelStep, swing: channel.fan?.swing, reversed: channel.fan?.reversed,
                                      humidifier: channel.humidifier, shownAs: shownAs[channel.id] ?? (isLit ? .light : nil), hardware: channel.hardware))
            }
        }
        // The shades, to close, open or move (F3.19): one that can't be moved is only named.
        for shade in room.fixtures where shade.kind == .shade && !targets.contains(where: { $0.id == shade.id }) {
            targets.append(Target(id: shade.id, name: shade.name, kind: .shade, reachable: shade.reachable, hasLevel: false,
                                  hidden: !shade.writable, levelStep: shade.positionStep, position: ShadeLogic.goal(shade)))
        }
        // The locks and garage doors, to lock or close (F3.32). They're only named and read here: neither + Add
        // nor the model is offered one, since the room's own row makes them.
        for fixture in room.fixtures where !targets.contains(where: { $0.id == fixture.id }) {
            guard let kind = Device.Kind(securing: fixture.kind) else { continue }
            targets.append(Target(id: fixture.id, name: fixture.name, kind: kind, reachable: fixture.reachable, hasLevel: false, hidden: true))
        }
        self.targets = Self.unique(targets)
        var sensors = room.sensors.map {
            Sensor(id: $0.id, name: $0.sensorName, kind: $0.kind, reachable: $0.accessoryReachable)
        }
        // A humidifier's own humidity (22, A7), so "When humidity drops below 40%" works in a room
        // whose only hygrometer is the humidifier. Left out when the same accessory already has a
        // humidity sensor of its own in the room (the Sleekpoint's), so it isn't listed twice.
        for device in room.air where device.kind == .humidifier {
            let accessory = FanLight.accessoryID(device)
            guard !room.sensors.contains(where: { $0.kind == .humidity && $0.accessoryID == accessory }) else { continue }
            for channel in device.channels {
                guard let id = channel.humidifier?.currentID, !sensors.contains(where: { $0.id == id }) else { continue }
                sensors.append(Sensor(id: id, name: device.name, kind: .humidity, reachable: device.reachable))
            }
        }
        presence = Self.unique(sensors.filter { $0.kind.isPresence })
        readings = Self.unique(sensors.filter { [.lightLevel, .temperature, .humidity].contains($0.kind) })
        airQuality = Self.unique(sensors.filter { $0.kind == .airQuality })
        buttons = Self.unique(room.buttons.map { Button(id: $0.id, name: $0.name, reachable: $0.reachable, presses: $0.presses) })
        contacts = Self.unique(room.fixtures.filter { $0.kind == .contact }.map { Contact(id: $0.id, name: $0.name, reachable: $0.reachable) })
        televisions = Self.unique(room.televisions.map { Contact(id: $0.id, name: $0.name, reachable: $0.reachable) })
    }

    /// The devices to offer: the model's choices and + Add.
    var offered: [Target] { targets.filter { !$0.hidden } }

    func target(_ id: String) -> Target? { targets.first { $0.id == id } }
    func sensor(_ id: String) -> Sensor? { (presence + readings + airQuality).first { $0.id == id } }
    func button(_ id: String) -> Button? { buttons.first { $0.id == id } }
    func contact(_ id: String) -> Contact? { contacts.first { $0.id == id } }
    func television(_ id: String) -> Contact? { televisions.first { $0.id == id } }

    /// Names that repeat get the kind or a number after them ("Motion Sensor (Light Level)").
    private static func unique<T: Identifiable & Named>(_ items: [T]) -> [T] {
        var seen: [String: Int] = [:]
        return items.map { item in
            var item = item
            let count = items.filter { $0.name == item.name }.count
            if count > 1 {
                let n = (seen[item.name] ?? 0) + 1
                seen[item.name] = n
                item.name = item.disambiguated(n)
            }
            return item
        }
    }
}

nonisolated private protocol Named {
    var name: String { get set }
    func disambiguated(_ n: Int) -> String
}

extension AutomationVocabulary.Target: Named {
    fileprivate func disambiguated(_ n: Int) -> String { "\(name) \(n)" }
}

extension AutomationVocabulary.Sensor: Named {
    fileprivate func disambiguated(_ n: Int) -> String {
        let kind = switch kind {
        case .occupancy: String(localized: "Occupancy")
        case .motion: String(localized: "Motion")
        case .temperature: String(localized: "Temperature")
        case .humidity: String(localized: "Humidity")
        case .airQuality: String(localized: "Air Quality")
        case .lightLevel: String(localized: "Light Level")
        }
        return "\(name) (\(kind))"
    }
}

extension AutomationVocabulary.Contact: Named {
    fileprivate func disambiguated(_ n: Int) -> String { "\(name) \(n)" }
}

extension AutomationVocabulary.Button: Named {
    fileprivate func disambiguated(_ n: Int) -> String { "\(name) \(n)" }
}

/// A HomeKit button (a stateless programmable switch) in the room: its input event.
nonisolated struct RoomButton: Identifiable, Equatable, Sendable {
    /// The input event characteristic's UUID.
    var id: String
    /// The button's service name, or the accessory's for a one-button device.
    var name: String
    var reachable = true
    /// The remote it's on (27): its fixture's ID.
    var accessoryID = ""
    /// The button's own service, which an automation's start names.
    var serviceID = ""
    /// Its place on the remote (`LabelIndex`), where the remote says so.
    var labelIndex: Int?
    /// A name of its own, apart from the accessory's; nil without one.
    var ownName: String?
    /// The presses it can tell apart (the input event's `validValues`), or all three when it doesn't say.
    var presses = AutomationDraft.ButtonPress.allCases
}

// MARK: The plain description

/// An automation in plain words, written by code with fixed 24-hour times, so it's the same on
/// every device. The model gets only this to write a summary from, and a stored summary is
/// current only while the description it was written from is unchanged.
nonisolated enum AutomationText {
    static func describe(_ draft: AutomationDraft, in vocabulary: AutomationVocabulary) -> String {
        var parts = ["When " + start(draft.start, vocabulary) + "."]
        // A condition kept as set in Home says nothing the model could use: left out (12c). Hours that a
        // break divides are each stretch it runs (F3.18, V5).
        let shown = OnlyIf(draft.conditions)
        let stretches = shown.stretches.map { "between \($0.from.fixed) and \($0.to.fixed)" }.joined(separator: " or ")
        let conditions = (stretches.isEmpty ? [] : ["it's " + stretches])
            + shown.others.map { draft.conditions[$0] }.filter { if case .setInHome = $0 { false } else { true } }.map { condition($0, vocabulary) }
        if !conditions.isEmpty { parts.append("Only if " + conditions.joined(separator: ", and ") + ".") }
        let steps = draft.steps.map { step($0, vocabulary) }
        parts.append("Do: " + (steps.isEmpty ? "nothing" : steps.joined(separator: ", ")) + ".")
        if let minutes = draft.turnOffAfterMinutes { parts.append("Turn off after \(minutes) minutes.") }
        return parts.joined(separator: " ")
    }

    static func start(_ start: AutomationDraft.Start, _ vocabulary: AutomationVocabulary) -> String {
        switch start {
        case .presence(let id, let detected, let wait):
            let sensor = vocabulary.sensor(id)?.name ?? "a sensor"
            let what = detected ? "detects someone" : "detects no one"
            return wait.map { "\(sensor) \(what) for \($0) minutes" } ?? "\(sensor) \(what)"
        case .time(let time): return "it's \(time.fixed)"
        case .sun(let sun, let offset):
            let event = sun == .sunrise ? "sunrise" : "sunset"
            if offset == 0 { return "it's \(event)" }
            return "it's \(abs(offset)) minutes \(offset < 0 ? "before" : "after") \(event)"
        case .reading(let id, let above, let value):
            let sensor = vocabulary.sensor(id)
            if sensor?.kind == .airQuality {
                return "\(sensor?.name ?? "a sensor")'s air quality is \(AirQualityLevels.text(above: above, value: value))"
            }
            return "\(sensor?.name ?? "a sensor") reads \(above ? "above" : "below") \(number(value, sensor?.kind))"
        case .button(let id, let press):
            let name = vocabulary.button(id)?.name ?? "a button"
            return switch press {
            case .single: "\(name) is pressed"
            case .double: "\(name) is double-pressed"
            case .long: "\(name) is held"
            }
        case .power(let id, let on): return "\(vocabulary.target(id)?.name ?? "a device") turns \(on ? "on" : "off")"
        case .lastPersonLeaves: return "the last person leaves home"
        case .unknown(AutomationMapping.unreadableStart): return "something this app can't read starts it"
        case .unknown(AutomationMapping.unseenStart): return "something this app can't see starts it"
        case .unknown(let text): return text
        }
    }

    static func condition(_ condition: AutomationDraft.Condition, _ vocabulary: AutomationVocabulary) -> String {
        switch condition {
        case .between(let from, let to): "it's between \(from.fixed) and \(to.fixed)"
        case .dark(let dark): dark ? "it's after sunset and before sunrise" : "it's after sunrise and before sunset"
        case .anyoneHome(let home): home ? "someone is home" : "no one is home"
        case .reading(let id, let above, let value, let orEqual):
            "\(vocabulary.sensor(id)?.name ?? "a sensor") reads \(orEqual ? "at or " : "")\(above ? "above" : "below") \(number(value, vocabulary.sensor(id)?.kind))"
        case .days(let days):
            "it's " + days.sorted().map { Calendar(identifier: .gregorian).weekdaySymbols[$0 - 1] }.joined(separator: " or ")
        case .outside(let from, let to): "it's not between \(from.fixed) and \(to.fixed)"
        case .contact(let id, let open): "\(vocabulary.contact(id)?.name ?? "a contact sensor") is \(open ? "open" : "closed")"
        case .someoneHere(let id): "\(vocabulary.sensor(id)?.name ?? "a sensor") detects someone"
        case .vacant(let id): "\(vocabulary.sensor(id)?.name ?? "a sensor") detects no one"
        case .noMotion(let id): "\(vocabulary.sensor(id)?.name ?? "a sensor") detects no motion"
        case .television(let id, let on): "\(vocabulary.television(id)?.name ?? "the TV") is \(on ? "on" : "off")"
        case .setInHome: "a condition set in the Home app holds"
        }
    }

    /// For an automation's row, so one with a condition this app can't read isn't taken for one that
    /// always runs (F3c, N13). Nil without one.
    static func unreadCondition(_ draft: AutomationDraft?) -> String? {
        guard let draft, draft.conditions.contains(where: { if case .setInHome = $0 { true } else { false } }) else { return nil }
        return String(localized: "Only if something this app can’t read.")
    }

    /// The word beside a lock or garage door (F3.32, L1).
    static func secured(_ secured: AutomationDraft.Step.Secured) -> String {
        switch secured {
        case .locked: String(localized: "Locked")
        case .closed: String(localized: "Closed")
        }
    }

    static func step(_ step: AutomationDraft.Step, _ vocabulary: AutomationVocabulary) -> String {
        let name = vocabulary.target(step.channelID)?.name ?? "a device"
        if vocabulary.target(step.channelID)?.kind == .humidifier { return humidifierStep(step, name) }
        if let position = step.position { return "\(name) " + (position <= 0 ? "closed" : position >= 100 ? "open" : "\(position)% open") }
        if let secured = step.secured { return "\(name) \(secured == .locked ? "locked" : "closed")" }
        if step.on != false, step.mode == .auto { return "\(name) on in Auto" + fanParts(step) }
        switch (step.on, step.level) {
        case (false, _): return "\(name) off"
        case (_, let level?): return "\(name) at \(level)%" + fanParts(step)
        case (true, nil): return "\(name) on" + fanParts(step)
        case (nil, nil): return step.swing != nil || step.reversed != nil ? "\(name)" + fanParts(step) : "\(name) unchanged"
        }
    }

    /// A humidifier's step (22): "Humidifier on, target humidity 50%, mist 40%, muted".
    private static func humidifierStep(_ step: AutomationDraft.Step, _ name: String) -> String {
        if step.on == false { return "\(name) off" }
        var parts = [step.on == true ? "\(name) on" : name]
        if let target = step.target { parts.append(target >= 100 ? "running continuously" : "target humidity \(target)%") }
        if let level = step.level { parts.append("mist \(level)%") }
        if let mute = step.mute { parts.append(mute ? "muted" : "not muted") }
        return parts.count == 1 && step.on == nil ? "\(name) unchanged" : parts.joined(separator: ", ")
    }

    /// A fan's Oscillate and Direction (18), when the step sets them: ", oscillating, air down".
    private static func fanParts(_ step: AutomationDraft.Step) -> String {
        var parts: [String] = []
        if let swing = step.swing { parts.append(swing ? "oscillating" : "not oscillating") }
        if let reversed = step.reversed { parts.append(reversed ? "air up" : "air down") }
        return parts.map { ", " + $0 }.joined()
    }

    private static func number(_ value: Double, _ kind: SensorReading.Kind?) -> String {
        let text = value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX")))
        return switch kind {
        case .lightLevel: "\(text) lux"
        case .temperature: "\(text)°C"
        case .humidity: "\(text)%"
        default: text
        }
    }
}

// MARK: Checks (A6)

/// One line under the draft: what code found, never the model.
nonisolated struct AutomationCheck: Equatable, Sendable, Identifiable {
    enum Kind: Sendable {
        case ready, overlaps, notResponding, cantSave
    }

    var kind: Kind
    var text: String
    /// The other automations an Overlaps line names, so the list can mark them.
    var related: [String] = []
    var id: String { "\(kind)\(text)" }

    /// A draft with a line that blocks isn't saved.
    var blocks: Bool { kind == .notResponding || kind == .cantSave }
    /// Device Check, shown in the bottom bar rather than with the other lines.
    var isDeviceCheck: Bool { kind == .ready || kind == .notResponding }
}

nonisolated enum AutomationChecks {
    /// HomeKit's sun offsets go a few hours either way; anything more is a typo.
    static let sunOffsetLimit = 240
    /// Turn Off After, in minutes: up to 4 hours, as in the Home app. The stepper, the model's
    /// schema and validation all use this.
    static let turnOffAfterRange = 1...240

    /// Every check line for a draft, in the card's order: what can't be
    /// saved, one Overlaps line naming the other automations, then Device Check: `.ready` when
    /// every device responds, `.notResponding` naming those that don't.
    static func lines(for draft: AutomationDraft, in vocabulary: AutomationVocabulary,
                      others: [RoomAutomation], otherNames: [String] = []) -> [AutomationCheck] {
        var lines = problems(draft, vocabulary, otherNames: otherNames).map { AutomationCheck(kind: .cantSave, text: $0) }
        let overlapping = overlaps(draft, others: others, in: vocabulary)
        if !overlapping.isEmpty {
            let ids = overlapping.flatMap(\.related)
            let names = ids.compactMap { id in others.first { $0.id == id }?.name }
            lines.append(AutomationCheck(kind: .overlaps, text: names.formatted(.list(type: .and)), related: ids))
        }
        let silent = notResponding(draft, vocabulary)
        lines.append(silent.isEmpty
            ? AutomationCheck(kind: .ready, text: "")
            : AutomationCheck(kind: .notResponding, text: String(localized: "\(list(silent)) not responding")))
        return lines
    }

    static func canSave(_ lines: [AutomationCheck]) -> Bool { !lines.contains(where: \.blocks) }

    /// What makes the draft impossible to save as it is: parts HomeKit or this app can't do,
    /// devices no longer in the room, values out of range.
    /// `isScene`: it runs a scene that's there as it is, so what that sets isn't checked (F3a, T7).
    static func problems(_ draft: AutomationDraft, _ vocabulary: AutomationVocabulary, otherNames: [String] = [], isScene: Bool = false) -> [String] {
        var problems: [String] = []
        if draft.changesOtherRooms {
            problems.append(String(localized: "It also changes other rooms. Change it in the Home app."))
        }
        // A start can be chosen here, and "Pick what starts it." asks for it (F3g, N6).
        let fixed = draft.start == .unknown(AutomationMapping.unseenStart) ? draft.unsupported.filter { $0 != AutomationMapping.missingStart } : draft.unsupported
        if !fixed.isEmpty {
            problems.append(String(localized: "It has parts this app can't change (\(fixed.joined(separator: ", "))). Change it in the Home app."))
        }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            problems.append(String(localized: "Give it a name."))
        } else if otherNames.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            problems.append(String(localized: "Another automation is named \(name)."))
        }
        switch draft.start {
        case .presence(let id, _, let wait):
            if vocabulary.sensor(id) == nil { problems.append(String(localized: "Its sensor isn't in this room.")) }
            if wait != nil {
                problems.append(String(localized: "HomeKit can't wait for a sensor to stay the same. Remove the wait to save."))
            }
        case .time(let time):
            if !time.isValid { problems.append(String(localized: "Its time isn't a time of day.")) }
        case .sun(_, let offset):
            if abs(offset) > sunOffsetLimit { problems.append(String(localized: "Its offset from the sun is more than 4 hours.")) }
        case .reading(let id, _, let value):
            if vocabulary.sensor(id) == nil { problems.append(String(localized: "Its sensor isn't in this room.")) }
            if !value.isFinite { problems.append(String(localized: "Its reading isn't a number.")) }
            if vocabulary.sensor(id)?.kind == .airQuality, value.isFinite, !AirQualityLevels.range.contains(Int(value.rounded())) {
                problems.append(String(localized: "Its air quality isn't Excellent to Poor."))
            }
        case .button(let id, _):
            if vocabulary.button(id) == nil { problems.append(String(localized: "Its button isn't in this room.")) }
        case .power(let id, _):
            if vocabulary.target(id) == nil { problems.append(String(localized: "The device that starts it isn't in this room.")) }
        case .lastPersonLeaves:
            break
        case .unknown:
            // Nothing HomeKit could start it from: saved, it would never run.
            problems.append(String(localized: "Pick what starts it."))
        }
        if draft.isTimer {
            if !draft.conditions.isEmpty || draft.turnOffAfterMinutes != nil {
                problems.append(String(localized: "A HomeKit time automation can't have conditions or turn off after."))
            }
            if case .time = draft.start {} else {
                problems.append(String(localized: "A HomeKit time automation can only start at a time. Make a new one for anything else."))
            }
        }
        var kinds = Set<Int>()
        // Readings can hold together, such as light and temperature, or both ends of a range (F3c, N10).
        // So can several breaks, and several doors (F3f). One sensor can't be both occupied and vacant (F3.36, V3).
        var others = Set<String>()
        for condition in draft.conditions {
            let isNew = switch condition {
            case .reading(let id, let above, _, _): others.insert("\(id) \(above)").inserted
            case .contact(let id, _), .someoneHere(let id), .vacant(let id), .noMotion(let id), .television(let id, _): others.insert(id).inserted
            case .outside(let from, let to): others.insert("\(from.minutes) \(to.minutes)").inserted
            case .between, .dark, .anyoneHome, .days, .setInHome: kinds.insert(condition.kind).inserted
            }
            if !isNew {
                problems.append(String(localized: "Only If has the same kind of condition twice."))
            }
            switch condition {
            case .between(let from, let to):
                if !from.isValid || !to.isValid || from == to {
                    problems.append(String(localized: "Its time window needs two different times."))
                }
            case .reading(let id, _, let value, _):
                if vocabulary.sensor(id) == nil || !value.isFinite {
                    problems.append(String(localized: "Its reading condition isn't on a sensor in this room."))
                }
            case .days(let days):
                if days.isEmpty || !days.isSubset(of: Set(1...7)) { problems.append(String(localized: "Pick at least one day.")) }
            case .outside(let from, let to):
                // Past midnight it would read back as other hours.
                if !from.isValid || !to.isValid || from >= to { problems.append(String(localized: "Its break has to end after it starts, on the same day.")) }
            case .contact(let id, _):
                if vocabulary.contact(id) == nil { problems.append(String(localized: "Its contact sensor isn't in this room.")) }
            case .someoneHere(let id), .vacant(let id):
                if vocabulary.sensor(id)?.kind != .occupancy { problems.append(String(localized: "Its occupancy sensor isn't in this room.")) }
            case .noMotion(let id):
                if vocabulary.sensor(id)?.kind != .motion { problems.append(String(localized: "Its motion sensor isn't in this room.")) }
            case .television(let id, _):
                if vocabulary.television(id) == nil { problems.append(String(localized: "Its TV isn't in this room.")) }
            case .dark, .anyoneHome, .setInHome:
                break
            }
        }
        if isScene { return problems }
        if draft.steps.isEmpty { problems.append(String(localized: "Add something for it to do.")) }
        let channels = draft.steps.map(\.channelID)
        if Set(channels).count != channels.count { problems.append(String(localized: "Do sets the same device twice.")) }
        for step in draft.steps {
            guard let target = vocabulary.target(step.channelID) else {
                problems.append(String(localized: "A device it sets isn't in this room."))
                continue
            }
            if let level = step.level {
                if !target.hasLevel { problems.append(String(localized: "\(target.name) has no level to set.")) }
                if !(1...100).contains(level) { problems.append(String(localized: "\(target.name)'s level isn't 1–100%.")) }
                if step.on == false { problems.append(String(localized: "\(target.name) can't be off at a level.")) }
            }
            if step.mode != nil {
                if !target.hasMode { problems.append(String(localized: "\(target.name) has no Auto or Manual to set.")) }
                if step.on == false { problems.append(String(localized: "\(target.name) can't be off in Auto or Manual.")) }
            }
            if step.swing != nil, target.swing == nil {
                problems.append(String(localized: "\(target.name) has no Oscillate to set."))
            }
            if step.reversed != nil, target.reversed == nil {
                problems.append(String(localized: "\(target.name) has no Direction to set."))
            }
            // A humidifier's target and Mute (22).
            if let goal = step.target {
                if let range = target.humidifier?.targetRange, target.humidifier?.target != nil {
                    if !range.contains(goal) {
                        problems.append(String(localized: "\(target.name)'s target isn't \(range.lowerBound)–\(range.upperBound)%."))
                    }
                } else {
                    problems.append(String(localized: "\(target.name) has no target humidity to set."))
                }
            }
            if step.mute != nil, target.humidifier?.mute == nil {
                problems.append(String(localized: "\(target.name) has no Mute to set."))
            }
            // A shade's position (F3.19).
            if let position = step.position {
                if target.kind != .shade {
                    problems.append(String(localized: "\(target.name) has no position to set."))
                } else if !(0...100).contains(position) {
                    problems.append(String(localized: "\(target.name)'s position isn't 0–100%."))
                }
            } else if target.kind == .shade, step.on != nil {
                problems.append(String(localized: "\(target.name) opens and closes, it doesn't turn on or off."))
            }
            // A lock only locks, and a garage door only closes (F3.32, L2).
            if let secured = step.secured {
                if target.kind.secured != secured { problems.append(String(localized: "\(target.name) can't be locked or closed.")) }
            } else if target.kind.secured != nil {
                problems.append(String(localized: "\(target.name) can only be locked or closed."))
            }
            if step.on == nil, step.level == nil, step.mode == nil, step.swing == nil, step.reversed == nil,
               step.target == nil, step.mute == nil, step.position == nil, step.secured == nil {
                problems.append(String(localized: "\(target.name) has nothing to set."))
            }
        }
        if let minutes = draft.turnOffAfterMinutes, !turnOffAfterRange.contains(minutes) {
            problems.append(String(localized: "Turn off after is 1 minute to 4 hours."))
        }
        // Each problem once.
        var seen = Set<String>()
        return problems.filter { seen.insert($0).inserted }
    }

    /// The draft's devices and sensors that aren't responding, by name. `keepsActions`: what it sets isn't
    /// written, so only what starts it and what it needs count (F3.14, A3).
    static func notResponding(_ draft: AutomationDraft, _ vocabulary: AutomationVocabulary, keepsActions: Bool = false) -> [String] {
        var names: [String] = []
        switch draft.start {
        case .presence(let id, _, _), .reading(let id, _, _):
            if let sensor = vocabulary.sensor(id), !sensor.reachable { names.append(sensor.name) }
        case .button(let id, _):
            if let button = vocabulary.button(id), !button.reachable { names.append(button.name) }
        case .power(let id, _):
            if let target = vocabulary.target(id), !target.reachable { names.append(target.name) }
        case .time, .sun, .lastPersonLeaves, .unknown:
            break
        }
        for case .reading(let id, _, _, _) in draft.conditions {
            if let sensor = vocabulary.sensor(id), !sensor.reachable, !names.contains(sensor.name) { names.append(sensor.name) }
        }
        for case .someoneHere(let id) in draft.conditions {
            if let sensor = vocabulary.sensor(id), !sensor.reachable, !names.contains(sensor.name) { names.append(sensor.name) }
        }
        for case .vacant(let id) in draft.conditions {
            if let sensor = vocabulary.sensor(id), !sensor.reachable, !names.contains(sensor.name) { names.append(sensor.name) }
        }
        for case .noMotion(let id) in draft.conditions {
            if let sensor = vocabulary.sensor(id), !sensor.reachable, !names.contains(sensor.name) { names.append(sensor.name) }
        }
        for case .contact(let id, _) in draft.conditions {
            if let sensor = vocabulary.contact(id), !sensor.reachable, !names.contains(sensor.name) { names.append(sensor.name) }
        }
        for case .television(let id, _) in draft.conditions {
            if let tv = vocabulary.television(id), !tv.reachable, !names.contains(tv.name) { names.append(tv.name) }
        }
        for step in keepsActions ? [] : draft.steps {
            if let target = vocabulary.target(step.channelID), !target.reachable, !names.contains(target.name) { names.append(target.name) }
        }
        return names
    }

    // MARK: Overlaps

    /// Other automations that are on, start at the same time as the draft in a way their
    /// conditions don't rule out, and set some of the same devices; one line for each.
    static func overlaps(_ draft: AutomationDraft, others: [RoomAutomation], in vocabulary: AutomationVocabulary) -> [AutomationCheck] {
        let mine = Dictionary(draft.steps.map { ($0.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        return others.compactMap { other in
            guard other.id != draft.triggerID, other.isEnabled, let theirs = other.draft,
                  startsTogether(draft.start, theirs.start),
                  !excludeEachOther(draft.conditions, theirs.conditions) else { return nil }
            let shared = theirs.steps.filter { mine[$0.channelID] != nil }
            guard !shared.isEmpty else { return nil }
            let same = shared.filter {
                $0.on == mine[$0.channelID]?.on && $0.level == mine[$0.channelID]?.level && $0.mode == mine[$0.channelID]?.mode
                    && $0.swing == mine[$0.channelID]?.swing && $0.reversed == mine[$0.channelID]?.reversed
                    && $0.position == mine[$0.channelID]?.position && $0.secured == mine[$0.channelID]?.secured
            }
            let different = shared.filter { step in !same.contains(step) }
            var clauses: [String] = []
            if !same.isEmpty { clauses.append(String(localized: "also \(actions(same, vocabulary))")) }
            if !different.isEmpty { clauses.append(String(localized: "\(actions(different, vocabulary)) instead")) }
            return AutomationCheck(kind: .overlaps, text: "\(AccentNames.shown(other.name)) \(clauses.joined(separator: String(localized: ", and "))).",
                                   related: [other.id])
        }
    }

    /// Whether two starts can fire together: the same presence change in the room, times within
    /// half an hour, the same sun event, the same button press, the same reading crossing, or the same
    /// device turning on or off.
    static func startsTogether(_ a: AutomationDraft.Start, _ b: AutomationDraft.Start) -> Bool {
        switch (a, b) {
        case (.presence(_, let one, _), .presence(_, let two, _)): one == two
        case (.time(let one), .time(let two)):
            min(abs(one.minutes - two.minutes), 1440 - abs(one.minutes - two.minutes)) <= 30
        case (.sun(let one, _), .sun(let two, _)): one == two
        case (.button(let one, let p1), .button(let two, let p2)): one == two && p1 == p2
        case (.reading(let one, let above1, _), .reading(let two, let above2, _)): one == two && above1 == above2
        case (.power(let one, let on1), .power(let two, let on2)): one == two && on1 == on2
        case (.lastPersonLeaves, .lastPersonLeaves): true
        default: false
        }
    }

    /// Whether two sets of conditions can never both hold: dark and daylight, someone and no one
    /// home or in the room, a door open and closed, hours that don't meet (their breaks left out), days that don't meet.
    static func excludeEachOther(_ a: [AutomationDraft.Condition], _ b: [AutomationDraft.Condition]) -> Bool {
        func hours(_ conditions: [AutomationDraft.Condition]) -> Set<Int> {
            conditions.reduce(Set(0..<1440)) { left, condition in
                switch condition {
                case .between(let from, let to): left.intersection(minutes(from, to))
                case .outside(let from, let to): left.subtracting(minutes(from, to))
                default: left
                }
            }
        }
        if hours(a).isDisjoint(with: hours(b)) { return true }
        for one in a {
            for two in b {
                switch (one, two) {
                case (.dark(let x), .dark(let y)) where x != y: return true
                case (.anyoneHome(let x), .anyoneHome(let y)) where x != y: return true
                case (.contact(let x, let open), .contact(let y, let other)) where x == y && open != other: return true
                case (.television(let x, let on), .television(let y, let other)) where x == y && on != other: return true
                case (.someoneHere, .vacant), (.vacant, .someoneHere): if one.isOpposite(of: two) { return true }
                case (.days(let x), .days(let y)) where x.isDisjoint(with: y): return true
                default: break
                }
            }
        }
        return false
    }

    /// The minutes of a day a window covers, past midnight when `to` is earlier.
    static func minutes(_ from: TimeOfDay, _ to: TimeOfDay) -> Set<Int> {
        if from.minutes <= to.minutes { return Set(from.minutes..<to.minutes) }
        return Set(from.minutes..<1440).union(0..<to.minutes)
    }

    /// "turns off Left Lamp and Right Lamp, and sets Purifier to 100%".
    private static func actions(_ steps: [AutomationDraft.Step], _ vocabulary: AutomationVocabulary) -> String {
        var off: [String] = [], on: [String] = [], levels: [String] = []
        var closed: [String] = [], open: [String] = [], locked: [String] = []
        for step in steps {
            let name = vocabulary.target(step.channelID)?.name ?? String(localized: "a device")
            if let position = step.position {
                if position <= 0 { closed.append(name) } else if position >= 100 { open.append(name) } else {
                    levels.append(String(localized: "sets \(name) to \(position)% open"))
                }
            } else if let secured = step.secured {
                if secured == .locked { locked.append(name) } else { closed.append(name) }
            } else if step.on == false {
                off.append(name)
            } else if step.mode == .auto {
                levels.append(String(localized: "sets \(name) to Auto"))
            } else if let level = step.level {
                levels.append(String(localized: "sets \(name) to \(level)%"))
            } else {
                on.append(name)
            }
        }
        var parts: [String] = []
        if !off.isEmpty { parts.append(String(localized: "turns off \(list(off))")) }
        if !on.isEmpty { parts.append(String(localized: "turns on \(list(on))")) }
        if !closed.isEmpty { parts.append(String(localized: "closes \(list(closed))")) }
        if !open.isEmpty { parts.append(String(localized: "opens \(list(open))")) }
        if !locked.isEmpty { parts.append(String(localized: "locks \(list(locked))")) }
        parts += levels
        return list(parts)
    }

    static func list(_ names: [String]) -> String {
        names.formatted(.list(type: .and))
    }
}

// MARK: Summaries (A8)

/// A summary is written once when an automation is saved and stored with the description it was
/// written from. It's shown only while that description still matches, and written again only
/// when the automation changes (its description differs) or someone taps Regenerate.
nonisolated enum SummaryRule {
    static func isCurrent(storedFingerprint: String?, description: String) -> Bool {
        storedFingerprint == description
    }

    static func needsWriting(storedFingerprint: String?, description: String, regenerate: Bool = false) -> Bool {
        regenerate || !isCurrent(storedFingerprint: storedFingerprint, description: description)
    }

    /// The text to show for a stored summary: nil when it was written for something else, so a
    /// stale sentence never describes a changed automation.
    static func shown(text: String?, storedFingerprint: String?, description: String) -> String? {
        guard let text, isCurrent(storedFingerprint: storedFingerprint, description: description) else { return nil }
        let cleaned = clean(text)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// One plain sentence from a model's answer (12c): no markdown, bullets or line breaks, and
    /// only the first sentence when it wrote more. Stored summaries written before this are
    /// cleaned the same way when shown.
    static func clean(_ text: String) -> String {
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        lines = lines.map { line in
            var line = line
            while let first = line.first, "-*•#>".contains(first) { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            return line
        }
        var joined = lines.joined(separator: " ")
        for mark in ["**", "__", "`"] { joined = joined.replacingOccurrences(of: mark, with: "") }
        joined = joined.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        // The first sentence: up to the first ". " followed by a capital letter.
        if let range = joined.range(of: #"[.!?](?=\s+[A-Z])"#, options: .regularExpression) {
            joined = String(joined[..<range.upperBound])
        }
        if let first = joined.first, first.isLowercase { joined = first.uppercased() + joined.dropFirst() }
        return joined
    }
}

// MARK: Air quality (17)

/// HomeKit's air quality, 1 (excellent) to 5 (poor), as a When: "Fair or worse" starts when it
/// reaches 3 or more (a threshold at or above 3), "Good or better" when it's back to 1–2 (a range
/// from 1, so an unknown 0 never starts it).
nonisolated enum AirQualityLevels {
    static let range = 1...5

    /// The start's states, worst first.
    static let states: [(above: Bool, value: Double)] = [
        (true, 3), (true, 4), (true, 5), (false, 2), (false, 1),
    ]

    /// Fixed English words for the description the model gets: "Fair or worse".
    static func text(above: Bool, value: Double) -> String {
        let level = min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
        let word = ["excellent", "good", "fair", "inferior", "poor"][level - 1]
        if above { return level == range.upperBound ? word : "\(word) or worse" }
        return level == range.lowerBound ? word : "\(word) or better"
    }

    /// The chip's words, in the user's language: "Fair or Worse", "Good or Better", "Poor".
    static func label(above: Bool, value: Double) -> String {
        let level = min(max(Int(value.rounded()), range.lowerBound), range.upperBound)
        let word = PurifierLogic.airQualityName(level) ?? ""
        if above { return level == range.upperBound ? word : String(localized: "\(word) or Worse") }
        return level == range.lowerBound ? word : String(localized: "\(word) or Better")
    }
}
