import Foundation

// 27 - Button and Remote Popovers: a remote's buttons as keys
// that do what the real ones do. Worked out from plain values, so each rule is tested without HomeKit.

/// The button presses that start an automation, and whether it can run from a key.
nonisolated struct ButtonStart: Equatable, Sendable {
    struct Press: Hashable, Sendable {
        /// The input event characteristic's UUID (`RoomButton.id`).
        var buttonID: String
        var press: AutomationDraft.ButtonPress
    }

    var presses: Set<Press>
    /// Every one of its actions sets a device, so the app can make the same changes.
    var canRun = true
    /// It has a Turn Off After, which only the home hub can do.
    var turnsOffAfter = false
}

/// One button on the remote, with what its presses do.
nonisolated struct RemoteKey: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// No automation on any of its presses.
        case notSetUp
        /// Every automation on it is off or paused.
        case off
        /// Those that are on have an action the app can't make.
        case cannotRun
        /// It presses.
        case live
    }

    let button: RoomButton
    /// "Button 2", or the button's own name; the device's for a one-button device.
    let name: String
    /// Its ••• popover's title: the same, or "Presses" for a one-button device.
    let settingsTitle: String
    /// Each supported press, with its automations by name.
    let presses: [AutomationDraft.ButtonPress: [RoomAutomation]]

    var id: String { button.id }

    /// The presses it supports, single first.
    var supported: [AutomationDraft.ButtonPress] {
        AutomationDraft.ButtonPress.allCases.filter { button.presses.contains($0) }
    }

    func automations(_ press: AutomationDraft.ButtonPress) -> [RoomAutomation] { presses[press] ?? [] }

    /// What a press runs: its automations that are on, each only if every action can be made.
    func runs(_ press: AutomationDraft.ButtonPress) -> [RoomAutomation] {
        automations(press).filter { $0.isEnabled && $0.buttonStart?.canRun == true }
    }

    /// The presses that run something.
    var live: [AutomationDraft.ButtonPress] { supported.filter { !runs($0).isEmpty } }

    var state: State {
        let all = supported.flatMap(automations)
        if all.isEmpty { return .notSetUp }
        if !live.isEmpty { return .live }
        return all.contains(where: \.isEnabled) ? .cannotRun : .off
    }

    /// Whose icon and name the key shows: the single press's, else the double's, else the long's;
    /// of several on one press, one that's on.
    var face: RoomAutomation? {
        guard let shown = supported.lazy.map(automations).first(where: { !$0.isEmpty }) else { return nil }
        return shown.first(where: \.isEnabled) ?? shown.first
    }
}

/// A remote or button and its keys, in the order they're on the remote.
nonisolated struct Remote: Equatable, Sendable {
    let keys: [RemoteKey]

    var isSingle: Bool { keys.count == 1 }

    init(fixture: RoomFixture, room: RoomSnapshot) {
        let buttons = Self.ordered(room.buttons.filter { $0.accessoryID == fixture.id })
        // By the buttons' services: the fixture's own ID is the accessory's, which no automation names.
        let automations = DeviceAutomations.using(Set(buttons.map(\.serviceID)), in: room)
        // The remote's own numbers where every button has one.
        let labels = buttons.compactMap(\.labelIndex)
        let numbered = labels.count == buttons.count && Set(labels).count == labels.count
        keys = buttons.enumerated().map { index, button in
            let number = numbered ? labels[index] : index + 1
            let title = button.ownName ?? String(localized: "Button \(number)")
            let single = buttons.count == 1
            return RemoteKey(
                button: button, name: single ? fixture.name : title,
                settingsTitle: single ? String(localized: "Presses") : title,
                presses: Dictionary(button.presses.map { press in
                    (press, automations.filter { $0.buttonStart?.presses.contains(.init(buttonID: button.id, press: press)) == true })
                }, uniquingKeysWith: { first, _ in first }))
        }
    }

    /// Whether an accessory shows as a remote: a camera's or doorbell's button never does.
    static func isRemote(hasSwitch: Bool, isCamera: Bool, isDoorbell: Bool) -> Bool { hasSwitch && !isCamera && !isDoorbell }

    /// In label order; a button without a label keeps its service's place, after those with one.
    static func ordered(_ buttons: [RoomButton]) -> [RoomButton] {
        buttons.enumerated().sorted {
            ($0.element.labelIndex ?? .max, $0.offset) < ($1.element.labelIndex ?? .max, $1.offset)
        }.map(\.element)
    }

    /// A button's own name: not empty, not the accessory's, and not shared with another of its buttons.
    static func ownName(_ name: String, accessory: String, all: [String]) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != accessory, all.count(where: { $0 == name }) == 1 else { return nil }
        return name
    }

    /// The presses an input event's `validValues` allow; all three when it gives none.
    static func presses(validValues: [Int]?) -> [AutomationDraft.ButtonPress] {
        let presses = AutomationDraft.ButtonPress.allCases.filter { validValues?.contains($0.rawValue) == true }
        return presses.isEmpty ? AutomationDraft.ButtonPress.allCases : presses
    }

    /// The presses a start on this value means; HomeKit's "any change" is every press.
    static func presses(startingAt value: Double?) -> [AutomationDraft.ButtonPress] {
        guard let value else { return AutomationDraft.ButtonPress.allCases }
        return AutomationDraft.ButtonPress(rawValue: Int(value)).map { [$0] } ?? []
    }
}

/// How the app makes an automation's changes itself: HomeKit can't send a button press, and won't let
/// an app run an action set that belongs to its trigger.
nonisolated enum AutomationRunPlan {
    enum Kind: Equatable, Sendable {
        /// A light's, switch's or outlet's `PowerState`.
        case power
        /// `Active`, or a fan's `PowerState`.
        case active
        /// What it runs by (Auto, Manual, Heat), before its speed or temperature.
        case mode
        case speed, other

        /// A fan goes on before its speed (`FanLogic.writeOrder`); a light's power goes after its level.
        static func powerState(isFan: Bool) -> Kind { isFan ? .active : .power }
    }

    struct Write: Equatable, Sendable {
        /// The characteristic's UUID.
        var id: String
        var serviceID: String
        var kind: Kind
        /// Nil when it isn't a number.
        var value: Double?
    }

    struct ActionSet: Equatable, Sendable {
        var id: String
        /// Made by HomeKit for its automation alone, so an app can't run it.
        var isTriggerOwned: Bool
        var writes: [Write]
        /// It also has an action that isn't setting a device.
        var hasOther = false
    }

    enum Step: Equatable, Sendable {
        /// Run the scene with this ID.
        case scene(String)
        /// Each service's writes in order, by characteristic ID; the services at once.
        case writes([[String]])
    }

    /// Nil when the app can't make every change, so nothing is run in part.
    static func steps(_ sets: [ActionSet], purifiers: Set<String>) -> [Step]? {
        guard !sets.isEmpty, sets.allSatisfy({ !$0.hasOther && !$0.writes.isEmpty }) else { return nil }
        var steps: [Step] = []
        for set in sets {
            // A purifier's speed goes without the "on" or Manual beside it (17b, 17c).
            let stale = PurifierActionCleanup.stale(set.writes.map(cleanup), purifiers: purifiers)
            guard set.isTriggerOwned || !stale.isEmpty else {
                steps.append(.scene(set.id))
                continue
            }
            // The app only writes numbers itself.
            guard set.writes.allSatisfy({ $0.value != nil }) else { return nil }
            var services: [String] = []
            for write in set.writes where !services.contains(write.serviceID) { services.append(write.serviceID) }
            steps.append(.writes(services.map { service in
                set.writes.filter { $0.serviceID == service && !stale.contains($0.id) }.enumerated()
                    .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
                    .map(\.element.id)
            }))
        }
        return steps
    }

    /// As the app's own writes: a light comes up at its new level, so its power is last; anything
    /// with `Active` goes on first, then its mode, and off last.
    private static func rank(_ write: Write) -> Int {
        switch write.kind {
        case .active: write.value == 0 ? 3 : 0
        case .mode: 1
        case .speed, .other: 2
        case .power: 3
        }
    }

    private static func cleanup(_ write: Write) -> PurifierActionCleanup.Action {
        let kind: PurifierActionCleanup.Kind = switch write.kind {
        case .active: .active
        case .mode: .mode
        case .speed: .speed
        case .power, .other: .other
        }
        return .init(id: write.id, serviceID: write.serviceID, kind: kind, value: write.value)
    }
}

/// What came of running an automation from a key.
nonisolated enum AutomationRunResult: Equatable, Sendable {
    case ran
    /// These devices didn't respond; empty when HomeKit didn't say which.
    case failed([String])
    /// It was turned off or changed meanwhile, so nothing was run.
    case refused
}
