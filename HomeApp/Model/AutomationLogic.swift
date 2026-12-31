import Foundation

/// How long Pause Automations lasts (A12).
nonisolated enum PauseChoice: CaseIterable, Sendable {
    case oneHour, threeHours, tomorrowMorning
}

/// How turning an automation on or off went.
nonisolated enum TriggerUpdate: Equatable, Sendable {
    case done
    /// HomeKit didn't make the change; worth trying again.
    case failed
    /// The home no longer has it.
    case missing
}

/// Where a saved automation stands (34): Play, Pause or Stop. HomeKit only has on and off; a
/// pause is off with an end this app stored, so it turns it back on then.
nonisolated enum AutomationState: Equatable, Sendable {
    /// On.
    case running
    /// Off until `until`, by its own Pause or the room's Pause All.
    case paused(until: Date)
    /// Off with nothing stored: it stays off until Play (also one turned off in Apple Home).
    case stopped

    enum Kind: CaseIterable, Sendable {
        case play, pause, stop
    }

    var kind: Kind {
        switch self {
        case .running: .play
        case .paused: .pause
        case .stopped: .stop
        }
    }
}

/// A room's stored pauses, read once from its `RoomLights`: Pause All's list and end, and each
/// automation paused on its own with its end (34).
nonisolated struct AutomationPauses: Equatable, Sendable {
    var roomTriggerIDs: [String] = []
    var roomUntil: Date?
    var triggers: [String: Date] = [:]

    var isEmpty: Bool { roomTriggerIDs.isEmpty && triggers.isEmpty }
}

/// The Automations sheet and Pause, worked out from plain values. Pure, so each rule is tested
/// without HomeKit.
nonisolated enum AutomationLogic {
    // MARK: Pause (A12)

    /// When a pause chosen at `now` ends: in 1 or 3 hours, or at the next 7 AM.
    static func pauseEnd(_ choice: PauseChoice, now: Date, calendar: Calendar = .current) -> Date {
        switch choice {
        case .oneHour: now.addingTimeInterval(3600)
        case .threeHours: now.addingTimeInterval(3 * 3600)
        case .tomorrowMorning:
            calendar.nextDate(after: now, matching: DateComponents(hour: 7, minute: 0, second: 0),
                              matchingPolicy: .nextTime) ?? now.addingTimeInterval(12 * 3600)
        }
    }

    /// What a pause turns off: only automations that act on this room alone (C4) and are on
    /// now, so one already off is never turned on at the end, and a shared one ("Leave Home"
    /// turning off every light) keeps running for the rest of the home.
    static func toPause(_ automations: [RoomAutomation]) -> [String] {
        automations.filter { $0.isEnabled && !$0.alsoElsewhere }.map(\.id)
    }

    /// Whether an automation acts on this room alone (C4): every accessory its actions write to
    /// is in the room. `targets` has one entry per action, the accessory's UUID, or nil for an
    /// action with no accessory to place (a shortcut, a write HomeKit can't trace), which could
    /// act anywhere, so it counts as elsewhere.
    static func isRoomOnly(targets: [String?], room: Set<String>) -> Bool {
        targets.allSatisfy { $0.map(room.contains) ?? false }
    }

    /// The stored list after pausing again: what was already paused, then what this pause turned
    /// off, each once.
    static func paused(existing: [String], adding new: [String]) -> [String] {
        var seen = Set<String>()
        return (existing + new).filter { seen.insert($0).inserted }
    }

    /// Whether the pause is over and the stored automations should go back on.
    static func shouldResume(pausedUntil: Date?, now: Date) -> Bool {
        guard let pausedUntil else { return false }
        return now >= pausedUntil
    }

    /// After Resume: the automations still to turn back on, so a later resume tries them again.
    /// Only one HomeKit turned on is dropped. One it couldn't find stays too, since that's also
    /// what HomeKit says before the home has loaded; `existing` drops it once that's known (C5).
    static func stillPaused(_ ids: [String], results: [String: TriggerUpdate]) -> [String] {
        ids.filter { results[$0] != .done }
    }

    /// The stored pause without automations deleted from the home (C5). `triggerIDs` is every
    /// automation in the home once HomeKit has loaded them; before that (nil) nothing is dropped,
    /// since missing and not yet loaded look the same.
    static func existing(_ paused: [String], triggerIDs: Set<String>?) -> [String] {
        guard let triggerIDs else { return paused }
        return paused.filter(triggerIDs.contains)
    }

    // MARK: Play, Pause, Stop (34)

    /// An automation's state: on is Play; off with a pause stored (its own first, else the
    /// room's) is Pause until then; off with nothing stored is Stop.
    static func state(of automation: RoomAutomation, pauses: AutomationPauses) -> AutomationState {
        if automation.isEnabled { return .running }
        if let until = pauses.triggers[automation.id] { return .paused(until: until) }
        if let until = pauses.roomUntil, pauses.roomTriggerIDs.contains(automation.id) { return .paused(until: until) }
        return .stopped
    }

    /// One stored per-automation pause: "<trigger UUID> <end as whole seconds since 1970>".
    static func encodePause(_ triggerID: String, until: Date) -> String {
        "\(triggerID) \(Int64(until.timeIntervalSince1970.rounded()))"
    }

    /// The stored per-automation pauses by trigger; an entry that can't be read is left out, and
    /// of two for one trigger the later wins.
    static func decodePauses(_ entries: [String]) -> [String: Date] {
        var pauses: [String: Date] = [:]
        for entry in entries {
            if let pause = decodePause(entry) { pauses[pause.id] = pause.until }
        }
        return pauses
    }

    private static func decodePause(_ entry: String) -> (id: String, until: Date)? {
        guard let space = entry.lastIndex(of: " "), let seconds = Int64(entry[entry.index(after: space)...]) else { return nil }
        let id = String(entry[..<space])
        return id.isEmpty ? nil : (id, Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// The stored list with this automation's pause set to `until`, or removed for nil.
    static func settingPause(_ entries: [String], triggerID: String, until: Date?) -> [String] {
        var kept = removingPauses(entries, triggerIDs: [triggerID])
        if let until { kept.append(encodePause(triggerID, until: until)) }
        return kept
    }

    /// The stored list without these automations' pauses.
    static func removingPauses(_ entries: [String], triggerIDs: Set<String>) -> [String] {
        entries.filter { entry in decodePause(entry).map { !triggerIDs.contains($0.id) } ?? false }
    }

    /// Every stored end still to resume: the room's (while it has automations to turn back on)
    /// and each automation's.
    static func resumeTimes(_ pauses: AutomationPauses) -> [Date] {
        let room = pauses.roomTriggerIDs.isEmpty ? [] : [pauses.roomUntil].compactMap { $0 }
        return room + Array(pauses.triggers.values)
    }

    /// The automations whose own pause is over at `now`, earliest end first.
    static func duePauses(_ triggers: [String: Date], now: Date) -> [String] {
        triggers.filter { $0.value <= now }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map(\.key)
    }

    // MARK: Automations sheet (A11)

    /// The sheet's sections in the mockup's order, each by name; empty sections left out.
    static func sections(_ automations: [RoomAutomation]) -> [(group: RoomAutomation.Group, automations: [RoomAutomation])] {
        RoomAutomation.Group.allCases.compactMap { group in
            let members = automations.filter { $0.group == group }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return members.isEmpty ? nil : (group, members)
        }
    }
}
