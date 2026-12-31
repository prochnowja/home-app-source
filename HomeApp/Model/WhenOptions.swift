import Foundation

/// When as two chips: the device (or the clock or the sun) on the left, and
/// its state on the right ("Detects Motion", "Rises Above 50 lux", "Double Press"). These are
/// the choices each chip's popover offers, and the rule for keeping the state when the device
/// changes.
nonisolated enum WhenOptions {
    /// What the left chip picks.
    enum Source: Hashable, Sendable {
        case presence(String)
        case reading(String)
        case button(String)
        case time
        case sun
    }

    /// Every source the room offers: its presence sensors, readings, buttons, then the clock and
    /// the sun. A HomeKit time automation can only start at a time (B2).
    static func sources(_ vocabulary: AutomationVocabulary, isTimer: Bool) -> [Source] {
        if isTimer { return [.time] }
        return vocabulary.presence.map { .presence($0.id) } + vocabulary.readings.map { .reading($0.id) }
            + vocabulary.airQuality.map { .reading($0.id) } + vocabulary.buttons.map { .button($0.id) } + [.time, .sun]
    }

    static func source(of start: AutomationDraft.Start) -> Source? {
        switch start {
        case .presence(let id, _, _): .presence(id)
        case .reading(let id, _, _): .reading(id)
        case .button(let id, _): .button(id)
        case .time: .time
        case .sun: .sun
        // Kept as it is, never picked (F3b, R17).
        case .power, .lastPersonLeaves, .unknown: nil
        }
    }

    /// The states the right chip offers for the current start: each a whole start. The clock and
    /// the sun have their own controls (a time, an offset) instead of a list.
    /// A button's are the presses it supports, and the one the automation already has (27).
    static func states(of start: AutomationDraft.Start, vocabulary: AutomationVocabulary) -> [AutomationDraft.Start] {
        switch start {
        case .presence(let id, _, _): [.presence(sensorID: id, detected: true), .presence(sensorID: id, detected: false)]
        case .reading(let id, _, let value): [.reading(sensorID: id, above: true, value: value), .reading(sensorID: id, above: false, value: value)]
        case .button(let id, let current):
            AutomationDraft.ButtonPress.allCases
                .filter { $0 == current || (vocabulary.button(id)?.presses ?? AutomationDraft.ButtonPress.allCases).contains($0) }
                .map { .button(buttonID: id, press: $0) }
        case .time, .sun, .power, .lastPersonLeaves, .unknown: []
        }
    }

    /// The start after picking `source`: the same state on a device of the same kind (another
    /// motion sensor still detects motion), otherwise that device's first state.
    static func start(for source: Source, from current: AutomationDraft.Start,
                      vocabulary: AutomationVocabulary) -> AutomationDraft.Start {
        switch (source, current) {
        case (.presence(let id), .presence(_, let detected, let wait)):
            return .presence(sensorID: id, detected: detected, waitMinutes: wait)
        case (.presence(let id), _):
            return .presence(sensorID: id, detected: true)
        case (.reading(let id), .reading(let old, let above, let value)):
            let kind = vocabulary.sensor(id)?.kind
            let keeps = kind != nil && kind == vocabulary.sensor(old)?.kind
            return .reading(sensorID: id, above: keeps ? above : true,
                            value: keeps ? value : AutomationOptions.defaultValue(kind))
        case (.reading(let id), _):
            return .reading(sensorID: id, above: true, value: AutomationOptions.defaultValue(vocabulary.sensor(id)?.kind))
        case (.button(let id), .button(let old, let press)) where id == old:
            return .button(buttonID: id, press: press)
        case (.button(let id), _):
            // The same press on another button, if that one supports it (27).
            let presses = vocabulary.button(id)?.presses ?? AutomationDraft.ButtonPress.allCases
            let press: AutomationDraft.ButtonPress = if case .button(_, let press) = current { press } else { .single }
            return .button(buttonID: id, press: presses.contains(press) ? press : presses.first ?? .single)
        case (.time, .time):
            return current
        case (.time, _):
            return .time(TimeOfDay(hour: 21, minute: 0))
        case (.sun, .sun):
            return current
        case (.sun, _):
            return .sun(.sunset, offsetMinutes: 0)
        }
    }
}

/// Starting values that the chips and the When options share.
nonisolated enum AutomationOptions {
    /// A step moved to another device: on or off stays; a level stays only if the device has
    /// one, and a purifier's mode only if the new one has Auto / Manual.
    static func step(_ step: AutomationDraft.Step, movedTo target: AutomationVocabulary.Target) -> AutomationDraft.Step {
        // A shade opens or closes (F3.19): what turned on opens, what turned off closes, and back.
        if target.kind == .shade {
            return AutomationDraft.Step(channelID: target.id, position: step.position ?? (step.on == false ? 0 : 100))
        }
        // A lock locks and a garage door closes, whatever the step did before (F3.32, L2).
        if let secured = target.kind.secured { return AutomationDraft.Step(channelID: target.id, secured: secured) }
        var moved = AutomationDraft.Step(channelID: target.id, on: step.on ?? step.position.map { $0 > 0 } ?? true)
        if target.hasLevel, step.on != false { moved.level = step.level }
        if target.hasMode, step.on != false { moved.mode = step.mode }
        // A fan's toggles (18) go along where the new one has them, else start from its own.
        if step.on != false {
            if target.swing != nil { moved.swing = step.swing ?? target.swing }
            if target.reversed != nil { moved.reversed = step.reversed ?? target.reversed }
            // A humidifier's target and Mute (22) go along to another humidifier, inside its range.
            if let humidifier = target.humidifier {
                if humidifier.target != nil {
                    moved.target = step.target.map { min(max($0, humidifier.targetRange.lowerBound), humidifier.targetRange.upperBound) }
                }
                if humidifier.mute != nil { moved.mute = step.mute }
            }
        }
        return moved
    }

    /// A fan step's toggle flipped in its popover (18): only that one is set. A step that sets
    /// neither (an existing one made before 18 or in Home) shows the fan's own state, and keeps
    /// setting nothing it wasn't told to (review of 18).
    static func settingFanToggle(_ step: AutomationDraft.Step, _ toggle: FanToggle, _ on: Bool) -> AutomationDraft.Step {
        var step = step
        switch toggle {
        case .oscillate: step.swing = on
        case .direction: step.reversed = on
        case .childLock, .light: break  // room popover only
        case .mute: step.mute = on  // a humidifier's (22)
        }
        return step
    }

    /// A device's step as it is now (15, like Apple Home): on or off, its level while on, and a
    /// light's color or white while on (not Adaptive, which can't be set). Used when a device is
    /// added to Do and by Use Current Settings.
    static func currentStep(_ target: AutomationVocabulary.Target) -> AutomationDraft.Step {
        // A shade is where it is, or closed when that isn't known (F3.19).
        if target.kind == .shade { return AutomationDraft.Step(channelID: target.id, position: target.reachable ? target.position ?? 0 : 0) }
        if let secured = target.kind.secured { return AutomationDraft.Step(channelID: target.id, secured: secured) }
        // Not responding: its state isn't known, so it turns on, as before.
        guard target.reachable else { return AutomationDraft.Step(channelID: target.id, on: true) }
        var step = AutomationDraft.Step(channelID: target.id, on: target.isOn)
        guard target.isOn else { return step }
        // A fan's Oscillate and Direction as they are (18), so the step's toggles start there.
        step.swing = target.swing
        step.reversed = target.reversed
        // A humidifier's target and Mute as they are (22).
        step.target = target.humidifier?.target
        step.mute = target.humidifier?.mute
        // A purifier in Auto chooses its own speed: the step is Auto, without one (17).
        if target.hasMode, let mode = target.mode {
            step.mode = mode
            if mode == .auto { return step }
        }
        if target.hasLevel { step.level = target.level }
        if let color = target.color, color.mode != .adaptive { step.color = color.choice }
        return step
    }

    static func defaultValue(_ kind: SensorReading.Kind?) -> Double {
        switch kind {
        case .lightLevel: 20
        case .temperature: 20
        case .humidity: 40
        // Fair or worse (17).
        case .airQuality: 3
        default: 0
        }
    }
}
