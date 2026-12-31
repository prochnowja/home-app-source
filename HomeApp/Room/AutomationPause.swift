import SwiftData
import SwiftUI

/// For 1 Hour, For 3 Hours, Until Tomorrow Morning, each with the time it ends.
struct PauseChoices: View {
    let choose: (PauseChoice) -> Void

    var body: some View {
        ForEach(PauseChoice.allCases, id: \.self) { choice in
            Button { choose(choice) } label: {
                Text(choice.title)
                Text("Until \(AutomationLogic.pauseEnd(choice, now: .now).formatted(date: .omitted, time: .shortened))")
            }
        }
    }
}

/// Pause All and Resume All (A12; the room's ••• menu since 34) and the paused line's Resume, and
/// each automation's Play, Pause and Stop (34). Operations in a room are serialized so a manual
/// resume cannot overlap the timed one; one automation's are too.
@MainActor enum AutomationPause {
    private static var runningRooms: Set<String> = []
    private static var runningTriggers: Set<String> = []

    /// Turns off the room's own automations that are on (never a shared one, C4), and stores
    /// exactly those HomeKit turned off, with when they go back on. They're stored (and saved) before the first is turned
    /// off, so if the app stops partway, the next resume still turns them back on; each was on
    /// before, so turning one on that never went off changes nothing. Then the list is trimmed
    /// to what HomeKit turned off.
    static func pause(_ choice: PauseChoice, store: any HomeStore, existing: RoomLights?, context: ModelContext) async {
        guard let room = store.room, runningRooms.insert(room.id).inserted else { return }
        defer { runningRooms.remove(room.id) }
        let until = AutomationLogic.pauseEnd(choice, now: .now)
        let before = existing?.pausedTriggerIDs ?? []
        let toPause = AutomationLogic.toPause(room.automations)
        let saved = RoomLightsEditing.setPause(AutomationLogic.paused(existing: before, adding: toPause), until: until,
                                               roomID: room.id, existing: existing, in: context)
        RoomLightsEditing.save(context)
        var turnedOff: [String] = []
        for id in toPause {
            if await store.setEnabled(false, triggerID: id) == .done { turnedOff.append(id) }
        }
        RoomLightsEditing.setPause(AutomationLogic.paused(existing: before, adding: turnedOff), until: until,
                                   roomID: room.id, existing: saved, in: context)
        // One with a pause of its own (on again early, in Apple Home) now ends with the room's.
        RoomLightsEditing.removeTriggerPausesEverywhere(Set(turnedOff), in: context)
        RoomLightsEditing.save(context)
    }

    /// Turns back on only the stored automations. Any HomeKit didn't turn on stay stored, so
    /// the next resume tries them again.
    static func resume(store: any HomeStore, existing: RoomLights?, context: ModelContext) async {
        guard let existing, let room = store.room, !existing.pausedTriggerIDs.isEmpty,
              runningRooms.insert(room.id).inserted else { return }
        defer { runningRooms.remove(room.id) }
        let ids = existing.pausedTriggerIDs
        var results: [String: TriggerUpdate] = [:]
        for id in ids { results[id] = await store.setEnabled(true, triggerID: id) }
        let left = AutomationLogic.existing(AutomationLogic.stillPaused(ids, results: results), triggerIDs: store.triggerIDs)
        RoomLightsEditing.setPause(left, until: existing.pausedUntil, roomID: room.id, existing: existing, in: context)
        RoomLightsEditing.save(context)
    }

    /// Drops automations deleted from the home from the stored pauses (C5; each one's own, 34),
    /// once HomeKit has loaded the home's automations; before that, nothing. With nothing left
    /// to resume, the room's pause ends and the paused line clears. Skipped while a pause or
    /// resume runs, which sets the list itself.
    static func dropDeleted(store: any HomeStore, existing: RoomLights?, context: ModelContext) {
        guard let existing, let triggerIDs = store.triggerIDs, !runningRooms.contains(existing.roomID) else { return }
        var changed = false
        let left = AutomationLogic.existing(existing.pausedTriggerIDs, triggerIDs: triggerIDs)
        if left != existing.pausedTriggerIDs {
            RoomLightsEditing.setPause(left, until: existing.pausedUntil, roomID: existing.roomID, existing: existing, in: context)
            changed = true
        }
        let gone = Set(AutomationLogic.decodePauses(existing.triggerPauses).keys).subtracting(triggerIDs).subtracting(runningTriggers)
        if !gone.isEmpty {
            RoomLightsEditing.removeTriggerPauses(gone, existing: existing)
            changed = true
        }
        if changed { RoomLightsEditing.save(context) }
    }

    // MARK: One automation (34)

    /// Play: turns it on. On a paused one that ends its pause now (its own, or its place in the
    /// room's). Writes HomeKit once; if HomeKit refuses, nothing stored changes.
    @discardableResult
    static func play(_ automation: RoomAutomation, store: any HomeStore, existing: RoomLights?,
                     context: ModelContext) async -> TriggerUpdate {
        await set(automation, on: true, store: store, existing: existing, context: context)
    }

    /// Stop: turns it off with nothing stored, so it stays off until Play. On a paused one that
    /// drops its pause. Writes HomeKit once; if HomeKit refuses, nothing stored changes.
    @discardableResult
    static func stop(_ automation: RoomAutomation, store: any HomeStore, existing: RoomLights?,
                     context: ModelContext) async -> TriggerUpdate {
        await set(automation, on: false, store: store, existing: existing, context: context)
    }

    private static func set(_ automation: RoomAutomation, on: Bool, store: any HomeStore, existing: RoomLights?,
                            context: ModelContext) async -> TriggerUpdate {
        guard runningTriggers.insert(automation.id).inserted else { return .failed }
        defer { runningTriggers.remove(automation.id) }
        let result = await store.setEnabled(on, triggerID: automation.id)
        if result == .done {
            RoomLightsEditing.forgetPaused(automation.id, existing: existing, in: context)
        }
        return result
    }

    /// Pause: turns it off until the choice's end, when the app turns it back on. The end is
    /// stored once, in this room's record (any other room's entry for a shared one goes), and
    /// saved before HomeKit is asked, as Pause All's is, so the app stopping partway
    /// still turns it back on; if HomeKit refuses, the stored end is taken back. Writes HomeKit once.
    @discardableResult
    static func pause(_ automation: RoomAutomation, _ choice: PauseChoice, now: Date = .now, store: any HomeStore,
                      existing: RoomLights?, context: ModelContext) async -> TriggerUpdate {
        guard let roomID = store.room?.id, runningTriggers.insert(automation.id).inserted else { return .failed }
        defer { runningTriggers.remove(automation.id) }
        let until = AutomationLogic.pauseEnd(choice, now: now)
        let saved = RoomLightsEditing.setTriggerPause(automation.id, until: until, roomID: roomID, existing: existing, in: context)
        RoomLightsEditing.save(context)
        let result = await store.setEnabled(false, triggerID: automation.id)
        if result == .done {
            // Its own end now, not the room's.
            if saved.pausedTriggerIDs.contains(automation.id) {
                RoomLightsEditing.setPause(saved.pausedTriggerIDs.filter { $0 != automation.id }, until: saved.pausedUntil,
                                           roomID: roomID, existing: saved, in: context)
            }
        } else {
            RoomLightsEditing.removeTriggerPausesEverywhere([automation.id], in: context)
        }
        RoomLightsEditing.save(context)
        return result
    }

    /// Turns back on what's due at `now`: the room's pause once it ends, then each automation's
    /// own whose end has passed. One HomeKit didn't turn on stays stored, so the next run tries
    /// it again (and one deleted from the home drops out, `dropDeleted`).
    static func resumeDue(store: any HomeStore, existing: RoomLights?, context: ModelContext, now: Date = .now) async {
        guard let existing else { return }
        if !existing.pausedTriggerIDs.isEmpty, AutomationLogic.shouldResume(pausedUntil: existing.pausedUntil, now: now) {
            await resume(store: store, existing: existing, context: context)
        }
        let due = AutomationLogic.duePauses(AutomationLogic.decodePauses(existing.triggerPauses), now: now)
        var resumed: Set<String> = []
        for id in due where runningTriggers.insert(id).inserted {
            if await store.setEnabled(true, triggerID: id) == .done { resumed.insert(id) }
            runningTriggers.remove(id)
        }
        guard !resumed.isEmpty else { return }
        // Only those turned on, from the list as it is now (a Pause tapped meanwhile stays).
        let current = AutomationLogic.decodePauses(existing.triggerPauses)
        RoomLightsEditing.removeTriggerPauses(resumed.filter { (current[$0] ?? .distantFuture) <= now }, existing: existing)
        RoomLightsEditing.save(context)
    }
}

extension PauseChoice {
    var title: String {
        switch self {
        case .oneHour: String(localized: "For 1 Hour")
        case .threeHours: String(localized: "For 3 Hours")
        case .tomorrowMorning: String(localized: "Until Tomorrow Morning")
        }
    }
}

extension RoomAutomation.Group {
    var title: String {
        switch self {
        case .someoneHere: String(localized: "When Occupied")
        case .empty: String(localized: "When Vacant")
        case .time: String(localized: "At a Time")
        case .buttons: String(localized: "Buttons")
        case .other: String(localized: "Other Triggers")
        }
    }

    var systemImage: String {
        switch self {
        case .someoneHere: "figure.walk"
        case .empty: "figure.walk.departure"
        case .time: "clock"
        case .buttons: "button.programmable"
        case .other: "gearshape"
        }
    }
}

extension AutomationAction {
    /// "On", "Off", "70%", or HomeKit's own detail for anything else.
    var summary: String {
        if let level, on != false { return "\(level)%" }
        if let on { return on ? String(localized: "On") : String(localized: "Off") }
        return detail ?? "–"
    }
}
