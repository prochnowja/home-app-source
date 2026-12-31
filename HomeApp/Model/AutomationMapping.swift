import Foundation

/// A HomeKit automation as plain values, the shape `HMEventTrigger` and `HMTimerTrigger` take:
/// its events, end events, weekdays, predicates and the writes of its action set. `HomeKitStore`
/// turns this into HomeKit objects and reads HomeKit objects back into it, so what it means is
/// tested here (A11) and the HomeKit layer stays a thin translation.
nonisolated struct TriggerPlan: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        /// `HMCharacteristicEvent` on occupancy or motion: 1 for detected, 0 for not.
        case presence(characteristicID: String, detected: Bool)
        /// `HMCharacteristicEvent` on a button's input event: 0 single, 1 double, 2 long.
        case button(characteristicID: String, press: Int)
        /// A service's Power State or Active changing, by the service (F3b, R17).
        case power(serviceID: String, on: Bool)
        /// `HMCharacteristicThresholdRangeEvent`: going at or above `minimum`, or at or below `maximum`.
        case threshold(characteristicID: String, minimum: Double?, maximum: Double?)
        /// `HMCalendarEvent` with an hour and minute.
        case calendar(TimeOfDay)
        /// `HMSignificantTimeEvent`, with an offset in minutes (negative before).
        case significant(AutomationDraft.Sun, offsetMinutes: Int)
        /// `HMDurationEvent`, as an end event: "Turn Off After".
        case duration(seconds: Int)
        /// `HMPresenceEvent`, the last of the home's people leaving (F3.33).
        case lastPersonLeaves
    }

    enum Predicate: Equatable, Sendable {
        /// `predicateForEvaluatingTriggerOccurringBetweenDate`.
        case between(TimeOfDay, TimeOfDay)
        /// Between sunset and sunrise (true), or sunrise and sunset (false).
        case dark(Bool)
        /// `predicateForEvaluatingTrigger(withPresence:)`: anyone home (true) or no one (false).
        case presence(atHome: Bool)
        /// `predicateForEvaluatingTrigger(_:relatedBy:toValue:)`, greater or less than, or with
        /// `orEqual` at least or at most (F3c, N10).
        case characteristic(id: String, above: Bool, value: Double, orEqual: Bool = false)
        /// A contact sensor's state, by its service: open (1) or closed (0) (F3f, X4).
        case contact(serviceID: String, open: Bool)
        /// An occupancy sensor that detects someone, by its characteristic (F3g, S8).
        case occupied(id: String)
        /// One that detects no one (F3.36, V3).
        case vacant(id: String)
        /// A motion sensor that detects nothing, by its characteristic (F30, M10).
        case noMotion(id: String)
        /// A television's Active, by its service: on (1) or off (0) (F3g, N5).
        case television(serviceID: String, on: Bool)
        /// A condition set in Home or another app that this app can't read (12b): kept as it is
        /// on save. `index` is its place in the trigger's AND (-1: the whole predicate), and
        /// `fingerprint` its canonical form, checked again before it's written back.
        case preserved(index: Int, fingerprint: String)
    }

    enum Field: Sendable {
        /// Power State, or Active: 1 or 0.
        case power
        /// Brightness or Rotation Speed, 0–100 of its range.
        case level
        /// A light's Hue (degrees) and Saturation (percent), and its white in kelvin (written as
        /// mireds inside the characteristic's range) (15).
        case hue
        case saturation
        case kelvin
        /// A purifier's `TargetAirPurifierState`: 0 manual, 1 auto (17).
        case mode
        /// A fan's `SwingMode`: 1 oscillating (18).
        case swing
        /// A fan's `RotationDirection`, its raw value as HomeKit stores it (18): 1 counter-clockwise
        /// (Air Down), 0 clockwise (Air Up), as `FanDirection` maps it (18b).
        case direction
        /// A humidifier's `RelativeHumidityHumidifierThreshold`, in percent (22).
        case target
        /// A humidifier's `Mute`: 1 muted (22).
        case mute
        /// A window covering's `TargetPosition` (F3.19), in percent: 0 closed, 100 open.
        case position
        /// A lock's `TargetLockMechanismState`, 1 secured, and a garage door's `TargetDoorState`, 1 closed
        /// (F3.32). Never anything else: see `LockWrites`.
        case lock
        case door
    }

    /// One `HMCharacteristicWriteAction`, by the service it writes to.
    struct Write: Hashable, Sendable {
        var channelID: String
        var field: Field
        var value: Int
    }

    var name: String
    /// An `HMTimerTrigger`: one `.calendar` event, repeating daily, nothing else.
    var isTimer = false
    var events: [Event] = []
    var endEvents: [Event] = []
    /// Calendar weekdays (`recurrences`); nil runs every day.
    var weekdays: [Int]?
    var predicates: [Predicate] = []
    var writes: [Write] = []
    /// Writes on the room's services to other characteristics, kept as they are, by service.
    var otherWrites: [String: String] = [:]
    /// Services whose color actions are kept as they are (in `otherWrites`), not changed by a save.
    var keptColor: Set<String> = []
    /// HomeKit gave a start this app can't read, apart from giving none at all (F3b, R18).
    var hasUnreadStart = false
    /// Parts read that this app can't edit.
    var unsupported: [String] = []
    var changesOtherRooms = false
    /// The scene its actions are when this app doesn't own that action set: Do is read-only.
    var lockedScene: String?
    /// The app's own scene for its actions, by name (15h); nil for a set Home keeps or none yet.
    var sceneName: String?
}

/// How a break is kept in HomeKit (F3f, X1): beside the hours, a second window from the break's end to its
/// start, across midnight. Both have to hold, so it runs in its hours but not in the break. Checked on a
/// real home: HomeKit saves the two windows and gives them back the same.
nonisolated enum AutomationBreaks {
    /// `hasHours`: whether it has hours besides. Without them one window past midnight would read as its
    /// hours, so there's a second that starts a minute sooner. The two hold together exactly when the first does.
    static func windows(_ from: TimeOfDay, _ to: TimeOfDay, hasHours: Bool) -> [TriggerPlan.Predicate] {
        hasHours ? [.between(to, from)] : [.between(to, from), .between(sooner(to), from)]
    }

    private static func sooner(_ time: TimeOfDay) -> TimeOfDay {
        let minute = (time.minutes + 1439) % 1440
        return TimeOfDay(hour: minute / 60, minute: minute % 60)
    }

    /// The conditions with every window that's a break read as one. A single window is always hours.
    static func reading(_ conditions: [AutomationDraft.Condition]) -> [AutomationDraft.Condition] {
        var all = conditions
        func window(_ condition: AutomationDraft.Condition) -> (from: TimeOfDay, to: TimeOfDay)? { if case .between(let from, let to) = condition { (from, to) } else { nil } }
        func isPastMidnight(_ condition: AutomationDraft.Condition) -> Bool { window(condition).map { $0.to < $0.from } ?? false }
        // Those of one without hours.
        for index in all.indices.reversed() where isPastMidnight(all[index]) {
            guard index < all.count, let own = window(all[index]),
                  let twin = all.firstIndex(where: { window($0).map { $0.to == own.to && $0.from == sooner(own.from) } == true }) else { continue }
            all[index] = .outside(own.to, own.from)
            all.remove(at: twin)
        }
        guard all.count(where: \.isHours) > 1 else { return all }
        // Its hours are the window within one day; when all go past midnight, as with a late bedtime, the first.
        let within = all.indices.filter { all[$0].isHours && !isPastMidnight(all[$0]) }
        // Two sets of hours within the day are no break.
        guard within.count <= 1, let hours = within.first ?? all.firstIndex(where: \.isHours) else { return all }
        for index in all.indices where index != hours {
            if let own = window(all[index]) { all[index] = .outside(own.to, own.from) }
        }
        return all
    }
}

/// What this app may ask an automation or a scene to do to a lock or a garage door: lock it, or close it
/// (F3.32, L2). Every action it makes is asked about here just before HomeKit gets it, whatever built it.
nonisolated enum LockWrites {
    /// A lock's secured and a garage door's closed, in HomeKit's target states.
    static let secured = 1

    enum Target: Sendable { case lock, garageDoor }

    struct Refused: LocalizedError, Equatable {
        var errorDescription: String? { String(localized: "This app never makes an automation that unlocks or opens a door.") }
    }

    /// Nil for `target` is any other device, which this says nothing about.
    static func allows(_ target: Target?, value: Double?) -> Bool { target == nil || value == Double(secured) }

    static func check(_ target: Target?, value: Double?) throws(Refused) {
        guard allows(target, value: value) else { throw Refused() }
    }

    /// The same for a plan's writes, before anything is saved.
    static func allows(_ writes: [TriggerPlan.Write]) -> Bool {
        writes.allSatisfy { write in
            switch write.field {
            case .lock: allows(.lock, value: Double(write.value))
            case .door: allows(.garageDoor, value: Double(write.value))
            case .power, .level, .hue, .saturation, .kelvin, .mode, .swing, .direction, .target, .mute, .position: true
            }
        }
    }
}

nonisolated enum AutomationMapping {
    /// What an automation says for its start when HomeKit gives one this app can't read, and when it
    /// gives none (F3b, R18). Neither says it doesn't run: Home may well start it.
    static let unreadableStart = String(localized: "This app can’t read what starts this")
    static let unseenStart = String(localized: "This app can’t see what starts this")
    /// What's said to be missing from one of those.
    static let missingStart = String(localized: "what starts it")

    /// What HomeKit is asked to store for a draft. Levels go before power, so a light turned on
    /// comes up at its level; a step that turns something off sets only the power.
    /// `airQuality`: the room's air quality characteristics, whose "or better" is a range from 1,
    /// so an unknown reading (0) never starts it (17).
    /// `purifiers`: the room's air purifier services. A purifier step that's on at a speed sets
    /// only its mode (if it has one) and speed, not `Active`, which a Matter purifier takes as
    /// "on, high" whatever the speed (17b); a speed above 0 already turns it on. Nor Manual
    /// (`TargetAirPurifierState` = 0) beside that speed (17c): in one action set HomeKit runs them
    /// in no set order, and Manual on its own can bring a Matter purifier up at High, after the
    /// speed. The speed says Manual already.
    static func plan(for draft: AutomationDraft, airQuality: Set<String> = [], purifiers: Set<String> = []) -> TriggerPlan {
        var plan = TriggerPlan(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines), isTimer: draft.isTimer)
        switch draft.start {
        case .presence(let id, let detected, _): plan.events = [.presence(characteristicID: id, detected: detected)]
        case .time(let time): plan.events = [.calendar(time)]
        case .sun(let sun, let offset): plan.events = [.significant(sun, offsetMinutes: offset)]
        case .reading(let id, let above, let value):
            let floor: Double? = !above && airQuality.contains(id) ? Double(AirQualityLevels.range.lowerBound) : nil
            plan.events = [.threshold(characteristicID: id, minimum: above ? value : floor, maximum: above ? nil : value)]
        case .button(let id, let press): plan.events = [.button(characteristicID: id, press: press.rawValue)]
        case .power(let id, let on): plan.events = [.power(serviceID: id, on: on)]
        case .lastPersonLeaves: plan.events = [.lastPersonLeaves]
        case .unknown: break
        }
        if let minutes = draft.turnOffAfterMinutes { plan.endEvents = [.duration(seconds: minutes * 60)] }
        let hasHours = draft.conditions.contains(where: \.isHours)
        // Its hours go before its breaks, whatever order they were added in: when all of them pass
        // midnight, the first is read as the hours.
        let conditions = draft.conditions.contains(where: \.isBreak) ? draft.conditions.filter(\.isHours) + draft.conditions.filter { !$0.isHours } : draft.conditions
        for condition in conditions {
            switch condition {
            case .between(let from, let to): plan.predicates.append(.between(from, to))
            case .dark(let dark): plan.predicates.append(.dark(dark))
            case .anyoneHome(let home): plan.predicates.append(.presence(atHome: home))
            case .reading(let id, let above, let value, let orEqual): plan.predicates.append(.characteristic(id: id, above: above, value: value, orEqual: orEqual))
            case .setInHome(let index, let fingerprint): plan.predicates.append(.preserved(index: index, fingerprint: fingerprint))
            case .days(let days): plan.weekdays = days.sorted()
            case .outside(let from, let to): plan.predicates += AutomationBreaks.windows(from, to, hasHours: hasHours)
            case .contact(let id, let open): plan.predicates.append(.contact(serviceID: id, open: open))
            case .someoneHere(let id): plan.predicates.append(.occupied(id: id))
            case .vacant(let id): plan.predicates.append(.vacant(id: id))
            case .noMotion(let id): plan.predicates.append(.noMotion(id: id))
            case .television(let id, let on): plan.predicates.append(.television(serviceID: id, on: on))
            }
        }
        for step in draft.steps {
            // A purifier's mode before its speed, as the room view writes them (17).
            let purifierSpeed = purifiers.contains(step.channelID) && (step.level ?? 0) > 0 && step.on != false
            if let mode = step.mode, step.on != false, !(mode == .manual && purifierSpeed) {
                plan.writes.append(.init(channelID: step.channelID, field: .mode, value: mode.rawValue))
            }
            // A fan's Oscillate and Direction (18), while it's on.
            if let swing = step.swing, step.on != false {
                plan.writes.append(.init(channelID: step.channelID, field: .swing, value: swing ? 1 : 0))
            }
            if let reversed = step.reversed, step.on != false {
                plan.writes.append(.init(channelID: step.channelID, field: .direction, value: FanDirection.rawValue(airUp: reversed)))
            }
            // A humidifier's target and Mute (22), while it's on.
            if let target = step.target, step.on != false {
                plan.writes.append(.init(channelID: step.channelID, field: .target, value: target))
            }
            if let mute = step.mute, step.on != false {
                plan.writes.append(.init(channelID: step.channelID, field: .mute, value: mute ? 1 : 0))
            }
            // A shade's position (F3.19).
            if let position = step.position {
                plan.writes.append(.init(channelID: step.channelID, field: .position, value: position))
            }
            // A lock or a garage door (F3.32).
            if let secured = step.secured {
                plan.writes.append(.init(channelID: step.channelID, field: secured == .locked ? .lock : .door, value: LockWrites.secured))
            }
            if let level = step.level, step.on != false {
                plan.writes.append(.init(channelID: step.channelID, field: .level, value: level))
            }
            if step.on != false {
                switch step.color {
                case let .color(hue, saturation):
                    plan.writes.append(.init(channelID: step.channelID, field: .hue, value: Int(hue.rounded())))
                    plan.writes.append(.init(channelID: step.channelID, field: .saturation, value: Int(saturation.rounded())))
                case .white(let kelvin):
                    plan.writes.append(.init(channelID: step.channelID, field: .kelvin, value: kelvin))
                case .adaptive, nil:
                    break
                }
            }
            if let on = step.on, !(on && purifiers.contains(step.channelID) && (step.level ?? 0) > 0) {
                plan.writes.append(.init(channelID: step.channelID, field: .power, value: on ? 1 : 0))
            }
            if let other = step.other { plan.otherWrites[step.channelID] = other }
        }
        plan.unsupported = draft.unsupported
        plan.changesOtherRooms = draft.changesOtherRooms
        plan.lockedScene = draft.lockedScene
        plan.sceneName = draft.sceneName.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        return plan
    }

    /// Whether a Home-made `SwingMode` or `RotationDirection` action reads in as a step's toggle
    /// (18): only on a fan, and only a 0 or 1; nil keeps it as "Also Sets" (a purifier's, as
    /// before 18, so an automation that re-saved before still does).
    static func fanToggleField(_ field: TriggerPlan.Field, onFan: Bool, value: Double?) -> TriggerPlan.Field? {
        guard onFan, field == .swing || field == .direction, value == 0 || value == 1 else { return nil }
        return field
    }

    /// Whether a Home-made threshold or `Mute` action reads in as a humidifier step's value (22):
    /// only on a humidifier, a target from 0 to 100 or a Mute of 0 or 1; nil keeps it as "Also Sets".
    static func humidifierField(_ field: TriggerPlan.Field, onHumidifier: Bool, value: Double?) -> TriggerPlan.Field? {
        guard onHumidifier, let value else { return nil }
        switch field {
        case .target: return (0...100).contains(value) ? .target : nil
        case .mute: return value == 0 || value == 1 ? .mute : nil
        default: return nil
        }
    }

    /// Whether a Home-made `TargetPosition` action reads in as a shade's step (F3.19): only on a window
    /// covering, and only 0 to 100; nil keeps it as "Also Sets". A motorized door's stays what it was, said
    /// with the locks.
    static func shadeField(onShade: Bool, value: Double?) -> TriggerPlan.Field? {
        guard onShade, let value, (0...100).contains(value) else { return nil }
        return .position
    }

    /// Whether an automation's action on a lock or a garage door reads in as a step (F3.32): only one that
    /// locks or closes it. Nil keeps it as it is, so one that unlocks or opens is said in words, and an
    /// automation with one can't be saved from here (L2).
    static func securedField(isLock: Bool, value: Double?) -> TriggerPlan.Field? {
        value == Double(LockWrites.secured) ? (isLock ? .lock : .door) : nil
    }

    /// A plan's writes as they're compared to decide whether a save is refused: a purifier's
    /// `Active` = 1 and Manual beside a speed above 0 left out, since they read the same as the
    /// speed alone (17b, 17c). So a save that changes nothing isn't refused when its scene is
    /// locked. A set the app may change compares its writes exactly instead, so any save strips
    /// those stale actions (`stalePurifierWrites`).
    static func comparableWrites(_ plan: TriggerPlan, purifiers: Set<String>) -> Set<TriggerPlan.Write> {
        let stale = stalePurifierWrites(plan, purifiers: purifiers)
        return Set(plan.writes.filter { !stale.contains($0) })
    }

    /// The plan with the actions left just as HomeKit has them, when the draft asks for the same steps as
    /// the automation reads with now (F3.14, A1). A step doesn't show everything a scene from Home can set,
    /// such as a level beside off, so its own writes could differ though nobody changed them. Only for a
    /// scene this app may not change.
    static func keepingActions(_ plan: TriggerPlan, of before: TriggerPlan, for draft: AutomationDraft, purifiers: Set<String>, purifierModes: Set<String>) -> TriggerPlan {
        guard before.lockedScene != nil, plan.sceneName == nil else { return plan }
        // HomeKit gives the actions in no order, and what one device is set to is joined up.
        func plain(_ steps: [AutomationDraft.Step]) -> [AutomationDraft.Step] {
            steps.map { step in
                var step = step
                step.other = step.other.map { $0.components(separatedBy: ", ").sorted().joined(separator: ", ") }
                return step
            }.sorted { $0.channelID < $1.channelID }
        }
        let now = self.draft(from: before, triggerID: draft.triggerID, purifiers: purifiers, purifierModes: purifierModes).steps
        guard plain(now) == plain(draft.steps) else { return plan }
        var plan = plan
        (plan.writes, plan.otherWrites, plan.keptColor) = (before.writes, before.otherWrites, before.keptColor)
        return plan
    }

    /// A purifier's `Active` = 1 and Manual beside its speed above 0 (17b, 17c): what an
    /// automation saved before those fixes may still hold, and what a save or the launch
    /// cleanup takes out.
    static func stalePurifierWrites(_ plan: TriggerPlan, purifiers: Set<String>) -> Set<TriggerPlan.Write> {
        let fast = Set(plan.writes.filter { $0.field == .level && $0.value > 0 && purifiers.contains($0.channelID) }.map(\.channelID))
        return Set(plan.writes.filter { fast.contains($0.channelID)
            && (($0.field == .power && $0.value == 1) || ($0.field == .mode && $0.value == PurifierMode.manual.rawValue)) })
    }

    /// A color read from HomeKit that a step can't show as it is goes back to "Also Sets", so
    /// reading and saving again changes nothing (15b): a Hue without a Saturation (or the other
    /// way round), or any color on a step that turns the light off.
    static func keepingUnpairedColor(_ plan: TriggerPlan) -> TriggerPlan {
        var plan = plan
        let colorFields: [TriggerPlan.Field] = [.hue, .saturation, .kelvin]
        for channelID in Set(plan.writes.map(\.channelID)) {
            let mine = plan.writes.filter { $0.channelID == channelID }
            let hasHue = mine.contains { $0.field == .hue }, hasSaturation = mine.contains { $0.field == .saturation }
            let off = mine.contains { $0.field == .power && $0.value == 0 }
            let loose = mine.filter { write in
                guard colorFields.contains(write.field) else { return false }
                if off { return true }
                return (write.field == .hue && !hasSaturation) || (write.field == .saturation && !hasHue)
            }
            guard !loose.isEmpty else { continue }
            plan.writes.removeAll { loose.contains($0) }
            plan.keptColor.insert(channelID)
            let text = loose.map { write in
                switch write.field {
                case .hue: "Hue \(write.value)"
                case .saturation: "Saturation \(write.value)"
                default: LightColor.kelvinText(write.value)
                }
            }.joined(separator: ", ")
            plan.otherWrites[channelID] = [plan.otherWrites[channelID], text].compactMap(\.self).joined(separator: ", ")
        }
        return plan
    }

    /// The draft card's view of an automation read from HomeKit. Anything it can't show as When,
    /// Only If and Do is kept in `unsupported`, which stops it being saved from here.
    /// `purifiers`: the room's air purifier services, whose speed above 0 with no power reads as
    /// on at that speed (17b). `purifierModes`: those with Auto / Manual, whose speed with no
    /// mode reads as Manual (17c), as the step was made.
    static func draft(from plan: TriggerPlan, triggerID: String?, airQuality: Set<String> = [],
                      purifiers: Set<String> = [], purifierModes: Set<String> = []) -> AutomationDraft {
        var unsupported = plan.unsupported
        let start: AutomationDraft.Start
        if plan.events.count == 1, let event = plan.events.first, let mapped = self.start(event, airQuality: airQuality) {
            start = mapped
        } else if plan.events.isEmpty {
            start = .unknown(plan.hasUnreadStart ? unreadableStart : unseenStart)
            // One it can't read has already said what kind it is.
            if !plan.hasUnreadStart { unsupported.append(missingStart) }
        } else {
            start = .unknown(String(localized: "one of several things happens"))
            unsupported.append(String(localized: "more than one start"))
        }
        var turnOffAfter: Int?
        for event in plan.endEvents {
            if case .duration(let seconds) = event, seconds % 60 == 0, turnOffAfter == nil {
                turnOffAfter = seconds / 60
            } else {
                unsupported.append(String(localized: "an end other than Turn Off After"))
            }
        }
        var conditions: [AutomationDraft.Condition] = AutomationBreaks.reading(plan.predicates.map { predicate in
            switch predicate {
            case .between(let from, let to): .between(from, to)
            case .dark(let dark): .dark(dark)
            case .presence(let home): .anyoneHome(home)
            case .characteristic(let id, let above, let value, let orEqual): .reading(sensorID: id, above: above, value: value, orEqual: orEqual)
            case .contact(let id, let open): .contact(sensorID: id, open: open)
            case .occupied(let id): .someoneHere(sensorID: id)
            case .vacant(let id): .vacant(sensorID: id)
            case .noMotion(let id): .noMotion(sensorID: id)
            case .television(let id, let on): .television(id: id, on: on)
            case .preserved(let index, let fingerprint): .setInHome(index: index, fingerprint: fingerprint)
            }
        })
        if let weekdays = plan.weekdays, Set(weekdays) != Set(1...7) { conditions.append(.days(Set(weekdays))) }

        var steps: [AutomationDraft.Step] = []
        var hues: [String: Double] = [:], saturations: [String: Double] = [:]
        for write in plan.writes {
            let index = steps.firstIndex { $0.channelID == write.channelID } ?? {
                steps.append(.init(channelID: write.channelID))
                return steps.count - 1
            }()
            switch write.field {
            case .power: steps[index].on = write.value != 0
            case .level: steps[index].level = write.value
            case .hue: hues[write.channelID] = Double(write.value)
            case .saturation: saturations[write.channelID] = Double(write.value)
            case .kelvin: steps[index].color = .white(kelvin: write.value)
            case .mode: steps[index].mode = PurifierMode(rawValue: write.value) ?? .manual
            case .swing: steps[index].swing = write.value != 0
            case .direction: steps[index].reversed = FanDirection.airUp(rawValue: write.value)
            case .target: steps[index].target = write.value
            case .mute: steps[index].mute = write.value != 0
            case .position: steps[index].position = write.value
            case .lock: steps[index].secured = .locked
            case .door: steps[index].secured = .closed
            }
        }
        for index in steps.indices {
            let id = steps[index].channelID
            if hues[id] != nil || saturations[id] != nil {
                steps[index].color = .color(hue: hues[id] ?? 0, saturation: saturations[id] ?? 100)
            }
        }
        for (channelID, other) in plan.otherWrites.sorted(by: { $0.key < $1.key }) {
            if let index = steps.firstIndex(where: { $0.channelID == channelID }) {
                steps[index].other = other
            } else {
                unsupported.append(other)
            }
        }
        // A purifier's speed without a power is on at that speed (17b).
        for index in steps.indices where steps[index].on == nil && purifiers.contains(steps[index].channelID)
            && (steps[index].level ?? 0) > 0 {
            steps[index].on = true
        }
        // A speed with no mode is Manual, on a purifier that has Auto / Manual (17c).
        for index in steps.indices where steps[index].mode == nil && steps[index].on != false
            && purifierModes.contains(steps[index].channelID) && (steps[index].level ?? 0) > 0 {
            steps[index].mode = .manual
        }
        // Off with a level (or a color) reads as off.
        for index in steps.indices where steps[index].on == false {
            steps[index].level = nil
            steps[index].color = nil
            steps[index].mode = nil
            steps[index].swing = nil
            steps[index].reversed = nil
            steps[index].target = nil
            steps[index].mute = nil
        }
        return AutomationDraft(triggerID: triggerID, name: plan.name, start: start, conditions: conditions, steps: steps,
                               turnOffAfterMinutes: turnOffAfter, isTimer: plan.isTimer, unsupported: unsupported,
                               changesOtherRooms: plan.changesOtherRooms, lockedScene: plan.lockedScene, sceneName: plan.sceneName)
    }

    /// "Hue 30 Saturation 40", "2700K", for the sample home's read-only list.
    private static func colorText(_ color: LightColorChoice) -> String {
        switch color {
        case let .color(hue, saturation): "Hue \(Int(hue)) Saturation \(Int(saturation))"
        case .white(let kelvin): LightColor.kelvinText(kelvin)
        case .adaptive: "Adaptive"
        }
    }

    static func start(_ event: TriggerPlan.Event, airQuality: Set<String>) -> AutomationDraft.Start? {
        switch event {
        // Air quality "or better": 1 up to the level (17).
        case .threshold(let id, let minimum?, let maximum?)
            where airQuality.contains(id) && minimum == Double(AirQualityLevels.range.lowerBound):
            .reading(sensorID: id, above: false, value: maximum)
        case .presence(let id, let detected): .presence(sensorID: id, detected: detected)
        case .button(let id, let press): AutomationDraft.ButtonPress(rawValue: press).map { .button(buttonID: id, press: $0) }
        case .power(let id, let on): .power(channelID: id, on: on)
        case .lastPersonLeaves: .lastPersonLeaves
        case .threshold(let id, let minimum?, nil): .reading(sensorID: id, above: true, value: minimum)
        case .threshold(let id, nil, let maximum?): .reading(sensorID: id, above: false, value: maximum)
        case .threshold: nil
        case .calendar(let time): .time(time)
        case .significant(let sun, let offset): .sun(sun, offsetMinutes: offset)
        case .duration: nil
        }
    }

    /// The list row's plain values for an automation the sample home saves: its writes in this
    /// room, as `HomeKitStore` reads them.
    static func actions(of draft: AutomationDraft, in vocabulary: AutomationVocabulary) -> [AutomationAction] {
        draft.steps.map { step in
            AutomationAction(channelID: step.channelID, targetName: vocabulary.target(step.channelID)?.name ?? "",
                             on: step.on, level: step.on == false ? nil : step.level,
                             detail: [step.other, step.position.map { "Target Position \($0)" }, step.secured?.rawValue.capitalized, step.on == false ? nil : step.color.map(colorText)].compactMap(\.self)
                                 .joined(separator: ", ").nilIfEmpty)
        }
    }
}

/// Which action sets this app may change (M1/M2, review of 12). It owns a set only if it made
/// the set for an automation (recorded when saved) and no other automation runs that set; a
/// trigger-owned set (made by the Home app for one automation) is that automation's own too.
/// Any other set (a scene someone named, or one shared) is read-only: never renamed, and its
/// actions are never changed from here.
nonisolated enum ActionSetOwnership {
    /// The recorded sets that exactly one automation runs.
    static func owned(recorded: Set<String>, triggersPerSet: [String: Int]) -> Set<String> {
        recorded.filter { triggersPerSet[$0] == 1 }
    }

    static func canChange(setID: String, isTriggerOwned: Bool, owned: Set<String>) -> Bool {
        isTriggerOwned || owned.contains(setID)
    }

    /// The sets that go with an automation this app takes away: its own that nothing else runs,
    /// never one only Home may change, or another scene it runs (P4, T9).
    static func removable(_ sets: [(id: String, isTriggerOwned: Bool)], recorded: Set<String>, triggersPerSet: [String: Int]) -> Set<String> {
        owned(recorded: recorded, triggersPerSet: triggersPerSet).intersection(sets.filter { !$0.isTriggerOwned }.map(\.id))
    }

    /// Whether a save writes the automation's actions again.
    static func changesActions(from before: TriggerPlan, to plan: TriggerPlan) -> Bool { Set(plan.writes) != Set(before.writes) }

    /// Whether that moves them into a scene, because they're in a set only Home may change (15f; P4, T7).
    static func movesActions(isTriggerOwned: Bool, from before: TriggerPlan, to plan: TriggerPlan) -> Bool {
        isTriggerOwned && changesActions(from: before, to: plan)
    }

    /// What an update can't apply, checked before anything is written, so a save never reports
    /// success for a change HomeKit didn't get; nil when every change can be applied.
    static func unappliedChange(from before: TriggerPlan, to plan: TriggerPlan, isTimer: Bool,
                                ownsActions: Bool, hasActionSet: Bool, purifiers: Set<String> = []) -> String? {
        if isTimer {
            if plan.events != before.events {
                guard plan.events.count == 1, case .calendar = plan.events[0] else {
                    return String(localized: "A HomeKit time automation can only start at a time.")
                }
            }
            if plan.endEvents != before.endEvents || plan.predicates != before.predicates || plan.weekdays != before.weekdays {
                return String(localized: "A HomeKit time automation can't have conditions or turn off after.")
            }
        }
        let actionsChanged = AutomationMapping.comparableWrites(plan, purifiers: purifiers)
            != AutomationMapping.comparableWrites(before, purifiers: purifiers) || plan.otherWrites != before.otherWrites
            || plan.sceneName != before.sceneName
        if actionsChanged, !hasActionSet { return String(localized: "It has no actions this app can change.") }
        if actionsChanged, !ownsActions {
            return String(localized: "Its actions are the scene \(before.lockedScene ?? ""). Change them in the Home app.")
        }
        return nil
    }
}

/// What came of Save Off or Turn On.
nonisolated enum AutomationSaveResult: Equatable, Sendable {
    /// `actionSetID`: the action set this app made for a new automation, recorded so it's known
    /// as the app's own (only the app's own sets are renamed or have their actions changed).
    case saved(triggerID: String, actionSetID: String? = nil)
    /// It wasn't saved, for a reason found before anything was written, or a new one that was taken away again.
    case failed(String)
    /// HomeKit refused a step, and what the save had changed was put back as far as HomeKit said.
    /// Only reading the home again shows that nothing changed.
    case refused(String)
    /// HomeKit didn't save it, and part of it stayed; the text says so. `actionSetID`: a set this
    /// app made that the automation keeps, recorded as a saved one's is.
    case partly(String, actionSetID: String? = nil)

    var savedTrigger: String? { if case .saved(let id, _) = self { id } else { nil } }

    /// The action set this app made that the automation has now.
    var madeActionSet: String? {
        switch self {
        case .saved(_, let id), .partly(_, let id): id
        case .failed, .refused: nil
        }
    }
}

/// What came of taking away an automation this app made (P4, Undo).
nonisolated enum AutomationRemoval: Equatable, Sendable {
    /// `leftScene`: its scene, when HomeKit wouldn't remove that too.
    case removed(leftScene: String?)
    case failed(String)
    /// It wasn't in the home.
    case missing
}

nonisolated private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
