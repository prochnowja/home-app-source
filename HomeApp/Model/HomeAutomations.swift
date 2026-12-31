import Foundation

/// The whole home's automations and scenes as Suggest Changes reads them (P4, S5): each with
/// everything it sets, in any room, so a light's facts can name an automation another room lists.
/// Read only; nothing here can be written back.
nonisolated struct HomeAutomations: Equatable, Sendable {
    /// Something an automation or scene sets that isn't a step here ("Thermostat: Target Temperature 20").
    struct Other: Equatable, Codable, Sendable {
        var serviceID: String
        var text: String
    }

    /// A lock, door, garage door or security system it sets, always said in words (P4, R2, R9).
    struct Securing: Equatable, Codable, Sendable {
        enum Kind: Codable, Sendable { case lock, door, alarm }

        var name: String
        var kind: Kind
        /// Locked, closed or armed; nil when what it's set to can't be read.
        var isSecured: Bool?
        /// The device's service, so it's known which one it is (F3.33, E3). Nil in one kept from before.
        var serviceID: String?

        init(name: String, kind: Kind, isSecured: Bool?, serviceID: String? = nil) {
            self.name = name
            self.kind = kind
            self.isSecured = isSecured
            self.serviceID = serviceID
        }

        /// From HomeKit's target state: a lock's 1 is secured, a door's 1 is closed, and a
        /// security system's 3 is disarmed, the others being ways to arm it.
        init(name: String, kind: Kind, target: Double?, serviceID: String? = nil) {
            let isSecured: Bool? = switch (kind, target) {
            case (_, nil): nil
            case (.lock, 0), (.door, 0), (.alarm, 3): false
            case (.lock, 1), (.door, 1), (.alarm, 0), (.alarm, 1), (.alarm, 2): true
            default: nil
            }
            self.init(name: name, kind: kind, isSecured: isSecured, serviceID: serviceID)
        }

        /// "Front Door locked", "Garage Door closed".
        var text: String {
            switch (kind, isSecured) {
            case (.lock, true?): String(localized: "\(name) locked")
            case (.lock, false?): String(localized: "\(name) unlocked")
            case (.door, true?): String(localized: "\(name) closed")
            case (.door, false?): String(localized: "\(name) opened")
            case (.alarm, true?): String(localized: "\(name) armed")
            case (.alarm, false?): String(localized: "\(name) turned off")
            case (_, nil): String(localized: "\(name) set in a way this app can’t read")
            }
        }
    }

    struct Automation: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var isEnabled: Bool
        var draft: AutomationDraft
        /// The occupancy and motion sensors that start it, whichever change it waits for.
        var sensorIDs: Set<String> = []
        /// False when HomeKit returned it without a start, so what it does when can't be known.
        var hasStart = true
        /// Each of its starts this app can show, when it has several (`draft.start` is then unknown).
        var starts: [AutomationDraft.Start] = []
        /// The kinds of start it also has that this app can't show ("people arriving or leaving").
        var otherStarts: [String] = []
        /// Those of them that a device's name can be given for, only to show it (F3.29, T18).
        var unusualStarts: [UnusualStart] = []
        /// What Home keeps it to that isn't an Only If ("runs once").
        var limits: [String] = []
        /// What it sets that isn't a step here, locks and doors apart.
        var alsoSets: [Other] = []
        var securing: [Securing] = []
        /// It has an action this app can't read, such as a shortcut, which could set anything.
        var hasUnread = false
        /// Made in the Home app, with its actions in a set only that app may change: changing them
        /// here moves them into a scene (P4, T7).
        var hasHomeActions = false
        /// Its actions are all in one scene, and it's one automation in HomeKit, so a shade can be taken out
        /// with the rest as they are (F3.19, D4).
        var hasOneScene = true
        /// The scene with its actions, where this app made it and may change it, and the other automation that
        /// runs the same one: a room's accent lights and its Lights at Dusk (F3o).
        var sceneID: String?
        var sharedWith: String?
        /// How its breaks are kept: this one can be several in HomeKit (F3i).
        var form = BreakForm.one
        /// A break can divide it: it starts by an event and runs one scene that others can run too (F3i, Z4).
        var canPair = true
        /// Another automation has the name one of its parts would, so no break can until that's gone (F3i, Z5).
        var inTheWay: String?
        /// Its room leaves it alone, so nothing suggests changing it (W2a, G6).
        var isLocked = false
        /// It's the bedroom's Vacant, and runs only while the door is open (F3.37).
        var waitsForDoor = false
        /// The room's one automation for its lights, when it's that (W2a, H10).
        var standard: StandardKind?
        /// When a scheduled one turns its lights on in the evening, which its hours aren't
        /// stretched past (W2a, H10).
        var evenings: [TimeOfDay] = []
        /// When this app turns it back on, if it's off only because it was paused here (34).
        var pausedUntil: Date?

        /// Something this app can't read starts it, such as people leaving (W2a, G29).
        var startsUnknown: Bool { allStarts.contains { if case .unknown = $0 { true } else { false } } }

        /// Everything that starts it, what can't be shown included, by its kind where that's known.
        var allStarts: [AutomationDraft.Start] {
            var all = starts
            if all.isEmpty { if case .unknown = draft.start {} else { all = [draft.start] } }
            all += otherStarts.map { .unknown($0) }
            return all.isEmpty ? [.unknown("")] : all
        }
    }

    /// The limit of one that Home turns off after it has run.
    static let once = String(localized: "runs once")
    /// The start this app can't show that's someone coming home, or going.
    static let people = String(localized: "people arriving or leaving")
    static let location = String(localized: "a location")

    /// A start that no automation made here can have, which a row can still name (F3.29, T18).
    enum UnusualStart: Equatable, Sendable {
        /// Any press of a button, by its input event.
        case anyPress(buttonID: String)
        /// A door or window opening or closing, by the sensor's service.
        case contact(sensorID: String, open: Bool)
    }

    struct Scene: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var steps: [AutomationDraft.Step]
        /// The automations that run it, by ID.
        var runBy: [String] = []
        var alsoSets: [Other] = []
        var securing: [Securing] = []
        /// As an automation's.
        var hasUnread = false
    }

    var automations: [Automation] = []
    var scenes: [Scene] = []
    /// The home's devices by name: the room's own as they are, another room's with their room.
    var vocabulary: AutomationVocabulary
    /// The services of this room's accessories, those the room doesn't show included.
    var roomServiceIDs: Set<String> = []
    /// The room's night lights, which nothing turns on as someone comes in, and its secondary lights where
    /// those have an automation of their own, by service (F3k, L3, L11). As `locking` marks them.
    var nightLights: Set<String> = []
    var secondaryLights: Set<String> = []
    /// What each button in the home is called on a row, by its input event (F3.29, T18).
    var buttonNames: [String: String] = [:]

    /// With the pauses this app has stored, every room's: an automation that's off for one comes
    /// back on by itself, by the rule the Automations list shows it by.
    func marking(_ pauses: [AutomationPauses]) -> HomeAutomations {
        var home = self
        for index in home.automations.indices where !home.automations[index].isEnabled {
            let id = home.automations[index].id
            home.automations[index].pausedUntil = pauses.compactMap { pauses in
                pauses.triggers[id] ?? (pauses.roomTriggerIDs.contains(id) ? pauses.roomUntil : nil)
            }.max()
        }
        return home
    }
}

nonisolated extension HomeAutomations {
    /// With this room's devices as it shows them (F62), which reading the home doesn't know.
    func showing(_ room: RoomSnapshot, _ choices: RoomChoices, _ saved: SavedState) -> HomeAutomations {
        let here = AutomationVocabulary(room: room, hidden: choices.hiddenChannelIDs, shownAs: RoomArrangement.plugs(in: room, choices: choices, saved: saved))
        let shown = Dictionary(here.targets.map { ($0.id, $0.shownAs) }, uniquingKeysWith: { first, _ in first })
        var home = self
        for index in home.vocabulary.targets.indices {
            if let shownAs = shown[home.vocabulary.targets[index].id] { home.vocabulary.targets[index].shownAs = shownAs }
        }
        return home
    }
}

nonisolated extension AutomationVocabulary {
    /// This room's names, with the other rooms' devices and sensors after them ("Pendant Lights in
    /// Kitchen"), and `names` for services no room lists (a lock).
    static func home(around room: RoomSnapshot, rooms: [RoomSnapshot], names: [String: String] = [:]) -> AutomationVocabulary {
        var home = AutomationVocabulary(room: room)
        for other in rooms where other.id != room.id {
            let theirs = AutomationVocabulary(room: other)
            func named(_ name: String) -> String { String(localized: "\(name) in \(other.name)") }
            for var target in theirs.targets where home.target(target.id) == nil {
                target.name = named(target.name)
                home.targets.append(target)
            }
            for var button in theirs.buttons where home.button(button.id) == nil {
                button.name = named(button.name)
                home.buttons.append(button)
            }
            func added(_ sensors: [Sensor]) -> [Sensor] {
                sensors.filter { home.sensor($0.id) == nil }.map { sensor in
                    var sensor = sensor
                    sensor.name = named(sensor.name)
                    return sensor
                }
            }
            home.presence += added(theirs.presence)
            home.readings += added(theirs.readings)
            home.airQuality += added(theirs.airQuality)
            home.televisions += theirs.televisions.filter { home.television($0.id) == nil }.map { .init(id: $0.id, name: named($0.name), reachable: $0.reachable) }
            home.contacts += theirs.contacts.filter { home.contact($0.id) == nil }.map { .init(id: $0.id, name: named($0.name), reachable: $0.reachable) }
        }
        for (id, name) in names.sorted(by: { $0.key < $1.key }) where home.target(id) == nil {
            home.targets.append(Target(id: id, name: name, kind: .outlet, reachable: true, hasLevel: false, hidden: true))
        }
        return home
    }
}
