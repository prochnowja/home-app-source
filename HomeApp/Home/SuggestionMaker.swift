import Foundation
import SwiftUI

// P4 - Suggest Changes: Make Change, Add Automation and Undo (T4 to T9). The only place a
// suggestion reaches the home, and only from those buttons and the folded row's Add. It goes through the automation saving
// there is (`HomeStore.saveAutomation`), which puts back what HomeKit took before a refusal; this
// reads the home before and after, and says what's really different.

extension Suggestion {
    /// Whether the row can say that Add changes the home (W3, A3, A6). Not when there's something to
    /// know or do first: a warning, one made only in the Home app, nothing included, or hours that
    /// aren't valid. It asks the home nothing, since every folded row is drawn with it.
    var addsAsShown: Bool { draft?.isReady == true && cautions.isEmpty }

    /// The same at the tap, with the home asked too: not when a Home-made automation's actions would move.
    func addsNow(in home: any HomeStore) -> Bool {
        guard addsAsShown, let draft, draft.cautions.isEmpty else { return false }
        guard !draft.isNew else { return true }
        // The run may not have known that they'd move. One that's gone is `make`'s to refuse.
        guard let live = home.room?.automations.first(where: { $0.id == draft.automationID })?.draft, let new = draft.automation(from: live) else { return true }
        return !home.movesActions(saving: new)
    }
}

extension SuggestionStore {
    /// Add on the folded row (W3, A2, A3): just what the card's button does, or the card when
    /// there's something to know first. Refused, the card opens on what it says.
    func add(_ id: UUID, in home: any HomeStore, role: AppRole = .current, pauses: Pauses, shown: Shown = { _ in (RoomChoices(), SavedState()) }, record: RecordActions) async {
        guard role == .setup, !isBusy, let suggestion = self[id], suggestion.isOpen else { return }
        guard suggestion.addsNow(in: home) else { return withAnimation(.snappy) { opened = id } }
        await make(id, in: home, role: role, pauses: pauses, shown: shown, record: record)
        // Not over a card that was opened in another room meanwhile.
        guard self[id]?.outcome?.state == .unchanged, opened.flatMap({ self[$0] }).map({ $0.roomID == suggestion.roomID }) ?? true else { return }
        withAnimation(.snappy) { opened = id }
    }

    /// Notes the actions the app made for an automation, as the builder does after a save.
    typealias RecordActions = (_ triggerID: String, _ actionSetID: String) -> Void
    /// The pauses this app has stored, as a run reads the home with them.
    typealias Pauses = () -> [AutomationPauses]
    /// What a room shows its devices as, and which are its lights, as this app has them stored (F62).
    typealias Shown = (_ roomID: String) -> (choices: RoomChoices, saved: SavedState)

    /// Make Change or Add Automation: writes one automation (T5). Setup only, checked here and not
    /// just by the button (T4), and one at a time.
    func make(_ id: UUID, in home: any HomeStore, role: AppRole = .current, pauses: Pauses, shown: Shown = { _ in (RoomChoices(), SavedState()) }, record: RecordActions) async {
        guard role == .setup, let suggestion = self[id], suggestion.isOpen, let draft = suggestion.draft, draft.isReady, begin(id) else { return }
        defer { end() }
        let name = draft.name
        func read() -> HomeAutomations? { home.homeAutomations()?.marking(pauses()) }
        func refuse(_ line: String) { settle(id, SuggestionOutcome(state: .unchanged, lines: [line], isCareful: true)) }

        // The home as it is now (T6).
        guard let room = home.room, room.id == suggestion.roomID, let before = read() else {
            return refuse(String(localized: "The home isn’t ready yet. Try again in a moment."))
        }
        let (shownAs, saved) = shown(room.id)
        func locking() -> HomeAutomations {
            before.locking(in: room, StandardSetStore.shared.choices(in: room.id), bedtimes: StandardSetStore.shared.bedtimes, shown: shownAs, saved: saved)
        }
        var old: HomeAutomations.Automation?, live: RoomAutomation?
        if !draft.isNew {
            guard let now = before.automations.first(where: { $0.id == draft.automationID }) else {
                return refuse(String(localized: "\(name) isn’t in the home any more. Run Suggest Changes again."))
            }
            guard let baseline = draft.automation, SuggestionReading(baseline) == SuggestionReading(now) else {
                return refuse(String(localized: "\(name) was changed since this was suggested. Run Suggest Changes again."))
            }
            // Locked since, or a card from before this was asked (W2a, G6, G29).
            guard !locking().automations.contains(where: { $0.id == now.id && $0.isLocked }) else {
                return refuse(String(localized: "\(name) is locked, so it’s left as it is. Unlock it in the room’s automations to change it here."))
            }
            guard !now.startsUnknown else {
                return refuse(String(localized: "This app can’t read what starts \(name), so it’s left as it is. Change it in the Home app."))
            }
            guard let listed = room.automations.first(where: { $0.id == now.id }), listed.draft != nil else {
                return refuse(String(localized: "\(name) can’t be changed from this room. Change it in the Home app."))
            }
            // The room's own reading is what a save starts from; an older one would write over newer actions.
            guard SuggestionReading.isCurrent(listed, now) else {
                home.refresh()
                return refuse(String(localized: "The home isn’t ready yet. Try again in a moment."))
            }
            (old, live) = (now, listed)
        }
        // The room has one automation for this start, and never gets a second (W2a, H10).
        let isSecond = draft.changes.contains { change in
            guard case .new(.presence(_, let detected, _), _, _) = change else { return false }
            return locking().automations.contains { $0.standard == .lights(on: detected) }
        }
        guard !isSecond else {
            return refuse(String(localized: "The room has an automation for this already. Run Suggest Changes again."))
        }
        // Where there are Convert rows, that's the only tap that converts one (W2a, H11).
        // A bedroom only has them for what a part of its day needs (F3a, T11), so there the card's own
        // tap does, once it has said so. So does a shared room (F3g).
        let bedtimes = StandardSetStore.shared.bedtimes, night = RoomNight.of(room, in: before, bedtimes)
        let hasConvertRows = !StandardRoom.occupancy(room).isEmpty && night.bedtime == nil
            && !StandardRoom.isShared(room, in: before, night: night, morningKey: bedtimes?.morning(in: UsageID.room(room.name)), isDismissed: StandardSetStore.shared.choices(in: room.id).dismissedBedtime)
        if draft.isMoving, hasConvertRows {
            return refuse(String(localized: "\(name) was made in the Home app. Convert it to a scene first, from the row under it in the room’s automations."))
        }
        guard let new = draft.automation(from: live?.draft) else {
            return refuse(String(localized: "A light it sets isn’t in this room any more. Run Suggest Changes again."))
        }
        // Made a night light since (F3k, L3): never on for someone coming in.
        let nightLights = locking().nightLights
        func nightOn(_ draft: AutomationDraft?) -> Set<String> { Set(draft?.steps.filter { $0.turnsOn == true }.map(\.channelID) ?? []).intersection(nightLights) }
        let begins = [new.start] + (old?.allStarts ?? []), comesIn = begins.contains { if case .presence(_, true, _) = $0 { true } else { false } }
        guard !comesIn || nightOn(new).subtracting(old?.isEnabled == true ? nightOn(old?.draft) : []).isEmpty else {
            return refuse(String(localized: "That’s a night light now, so it doesn’t come on when someone comes in."))
        }
        // What the editor would stop a save for.
        let vocabulary = AutomationVocabulary(room: room)
        let names = (home.automationNames ?? [:]).filter { $0.key != new.triggerID }.map(\.value)
        let problems = AutomationChecks.problems(new, vocabulary, otherNames: names)
        guard problems.isEmpty else { return refuse(problems.joined(separator: " ")) }
        let silent = AutomationChecks.notResponding(new, vocabulary)
        guard silent.isEmpty else { return refuse(String(localized: "Not responding: \(SuggestionText.list(silent)). Try again when it is.")) }
        // T7 is said before the tap; if the card hadn't said it, this wasn't that tap.
        let isMoving = home.movesActions(saving: new)
        if isMoving, !draft.isMoving {
            if hasConvertRows {
                return refuse(String(localized: "\(name) was made in the Home app. Convert it to a scene first, from the row under it in the room’s automations."))
            }
            tweakWhileWriting(id) { $0.movesActions = true }
            return refuse(String(localized: "Changing \(name) would also move its actions into a scene. Tap \(draft.makeTitle) again to go ahead."))
        }

        settle(id, SuggestionOutcome(state: .making, lines: []))
        let result = await home.saveAutomation(new, enable: draft.isOn(now: live?.isEnabled ?? false))
        if let made = result.madeActionSet, let triggerID = new.triggerID ?? result.savedTrigger { record(triggerID, made) }
        let after = read()

        switch result {
        case .saved(let triggerID, let actionSetID):
            guard let now = after?.automations.first(where: { $0.id == triggerID }) else {
                return settle(id, SuggestionOutcome(state: .left, lines: [
                    String(localized: "HomeKit said it saved \(name), but it can’t be read back. Check it in the Home app.")], isCareful: true))
            }
            let reading = SuggestionReading(now), was = old.map { SuggestionReading($0) }
            var outcome = SuggestionOutcome(state: .made, lines: [Self.madeLine(draft)])
            outcome.undo = .init(triggerID: triggerID, isNew: draft.isNew, parts: draft.parts, before: live?.draft, wasOn: old?.isEnabled ?? false, reading: was,
                                 actionSetID: actionSetID, after: reading, madeScene: !draft.isNew && actionSetID != nil, form: old.flatMap { $0.form.ids == now.form.ids ? nil : $0.form })
            if outcome.undo?.madeScene == true { outcome.lines.append(String(localized: "Its actions are in a scene of their own now.")) }
            // Anything different beside what was asked for is someone else's: said here, and still a
            // change to the other cards (T6).
            let isJustThis = draft.isJustThis(now, from: old)
            if let was, reading == was {
                outcome = SuggestionOutcome(state: .unchanged, lines: [String(localized: "HomeKit said it saved this, but \(name) is as it was.")], isCareful: true)
            } else if !isJustThis {
                let differences = was.map { reading.differences(from: $0, before.vocabulary) } ?? []
                outcome.state = .left
                outcome.isCareful = true
                outcome.lines = [differences.isEmpty ? String(localized: "HomeKit saved \(name), but it doesn’t read as it does here. Check it in the Home app.")
                    : String(localized: "HomeKit saved \(name), but not just as asked. Now \(SuggestionText.list(differences)).")]
            }
            settle(id, outcome) { if isJustThis { $0.adopt(now, from: was) } }
        case .failed, .refused, .partly:
            settle(id, Self.refused(result, name, old, before, after))
        }
    }

    /// Undo (T9): takes away a new automation, or puts back only what this changed in one there
    /// already was. If anyone changed it since, it does nothing.
    func undo(_ id: UUID, in home: any HomeStore, role: AppRole = .current, pauses: Pauses, record: RecordActions) async {
        guard role == .setup, let suggestion = self[id], var made = suggestion.outcome, let undo = made.undo, begin(id) else { return }
        defer { end() }
        let name = undo.after.name
        func read() -> HomeAutomations? { home.homeAutomations()?.marking(pauses()) }
        /// Still as it was made, with why Undo didn't do it.
        func stay(_ line: String, canUndo: Bool = true) {
            made.lines = [made.lines.first, line].compactMap(\.self)
            made.isCareful = true
            if !canUndo { made.undo = nil }
            settle(id, made)
        }
        guard let room = home.room, room.id == suggestion.roomID, let before = read() else {
            return stay(String(localized: "The home isn’t ready yet. Try Undo again in a moment."))
        }
        guard let now = before.automations.first(where: { $0.id == undo.triggerID }) else {
            return stay(String(localized: "\(name) isn’t in the home any more, so there’s nothing to undo."), canUndo: false)
        }
        guard SuggestionReading(now) == undo.after else {
            return stay(String(localized: "\(name) was changed since, so Undo did nothing."))
        }
        let live = room.automations.first { $0.id == undo.triggerID }
        guard undo.isNew || live?.draft != nil && undo.before != nil else {
            return stay(String(localized: "\(name) can’t be changed from this room, so Undo did nothing."))
        }
        if !undo.isNew, let live, !SuggestionReading.isCurrent(live, now) {
            home.refresh()
            return stay(String(localized: "The home isn’t ready yet. Try Undo again in a moment."))
        }
        /// What's different from before the change, once it isn't known to be all back.
        func leave(_ message: String, _ after: HomeAutomations?) {
            var lines = [message]
            if after == nil { lines.append(String(localized: "The home can’t be read again to check.")) }
            if let now = after?.automations.first(where: { $0.id == undo.triggerID }) {
                let left = undo.reading.map { SuggestionReading(now).differences(from: $0, before.vocabulary) } ?? []
                if undo.isNew { lines.append(String(localized: "\(name) is still in the home.")) }
                if !left.isEmpty { lines.append(String(localized: "Still different: \(SuggestionText.list(left)).")) }
            }
            lines.append(String(localized: "Check \(name) in the Home app."))
            settle(id, SuggestionOutcome(state: .left, lines: lines, isCareful: true))
        }
        func isStillMade(_ after: HomeAutomations?) -> Bool {
            after?.automations.first { $0.id == undo.triggerID }.map { SuggestionReading($0) == undo.after } ?? false
        }

        var working = made
        working.state = .making
        settle(id, working)
        if undo.isNew {
            let result = await home.removeAutomation(triggerID: undo.triggerID, actionSetID: undo.actionSetID)
            let after = read()
            let isGone = after.map { home in !home.automations.contains { $0.id == undo.triggerID } }
            switch (result, isGone) {
            case (_, true?):
                // Gone, whatever HomeKit said. Its scene may not be: a refusal stops before that one.
                var scene = after?.scenes.first { $0.id == undo.actionSetID }?.name
                if case .removed(let left?) = result { scene = left }
                settle(id, scene.map { scene in
                    SuggestionOutcome(state: .unchanged, lines: [String(localized: "\(name) was removed, but its scene \(scene) stayed. Remove it in the Home app.")], isCareful: true)
                }) { $0.forget(undo.triggerID, after: undo.after) }
            case (.failed(let message), false?) where isStillMade(after):
                stay(String(localized: "HomeKit wouldn’t undo it (\(message))."))
            case (.failed(let message), _):
                leave(String(localized: "HomeKit wouldn’t undo it (\(message))."), after)
            case (.removed, _), (.missing, _):
                leave(String(localized: "HomeKit said it removed \(name), but that can’t be confirmed."), after)
            }
            return
        }
        guard let current = live?.draft, let was = undo.before else { return stay(String(localized: "Undo did nothing.")) }
        let result = await home.saveAutomation(undo.parts.putBack(current, from: was), enable: undo.parts.power ? undo.wasOn : now.isEnabled, form: undo.form)
        if let made = result.madeActionSet { record(undo.triggerID, made) }
        let after = read()
        switch result {
        case .saved(_, let actionSetID):
            guard let now = after?.automations.first(where: { $0.id == undo.triggerID }), let reading = undo.reading, SuggestionReading(now) == reading else {
                return leave(String(localized: "HomeKit said it put \(name) back, but it doesn’t read as it did."), after)
            }
            if let form = undo.form, form.ids != now.form.ids {
                return leave(form.ids.isEmpty ? String(localized: "\(name) does what it did, as two automations in HomeKit.")
                    : String(localized: "\(name) does what it did, as one automation in HomeKit."), after)
            }
            let scene = undo.madeScene || actionSetID != nil ? SuggestionOutcome(state: .unchanged, lines: [
                String(localized: "\(name) does what it did before. Its actions stay in a scene of their own.")]) : nil
            settle(id, scene) { $0.adopt(now, from: undo.after) }
        case .refused(let message) where isStillMade(after):
            stay(String(localized: "Undo didn’t work. \(message) \(AutomationSaveText.nothingChanged)"))
        case .failed(let message) where isStillMade(after):
            stay(String(localized: "Undo didn’t work. \(message)"))
        case .failed(let message), .refused(let message), .partly(let message, _):
            leave(String(localized: "Undo didn’t finish. \(message)"), after)
        }
    }

    /// "Room Empty changed: Night Light off."
    private static func madeLine(_ draft: SuggestionDraft) -> String {
        let change = SuggestionText.changes(draft.plan).first, lines = change?.lines ?? []
        return draft.isNew ? String(localized: "\(draft.name) was added, and it’s on.") : String(localized: "\(draft.name) changed: \(lines.joined(separator: ", ")).")
    }

    /// A save that didn't go through, by what the home reads now and not what the save said (T5).
    private static func refused(_ result: AutomationSaveResult, _ name: String, _ old: HomeAutomations.Automation?, _ before: HomeAutomations,
                                _ after: HomeAutomations?) -> SuggestionOutcome {
        var lines: [String], isAllBack = true
        switch result {
        case .failed(let message), .refused(let message): lines = [message]
        case .partly(let message, _): (lines, isAllBack) = ([message], false)
        case .saved: return SuggestionOutcome(state: .made, lines: [])
        }
        guard let after else {
            lines.append(String(localized: "The home can’t be read again to check. Look at \(name) in the Home app."))
            return SuggestionOutcome(state: .left, lines: lines, isCareful: true)
        }
        var left: [String] = []
        if let old {
            if let now = after.automations.first(where: { $0.id == old.id }) {
                let reading = SuggestionReading(now), was = SuggestionReading(old), differences = reading.differences(from: was, before.vocabulary)
                if !differences.isEmpty { left.append(String(localized: "Left changed in \(name): \(SuggestionText.list(differences)).")) }
                else if reading != was { left.append(String(localized: "\(name) doesn’t read as it did.")) }
            } else {
                left.append(String(localized: "\(name) isn’t in the home any more."))
            }
        } else {
            let ids = Set(before.automations.map(\.id))
            if after.automations.contains(where: { !ids.contains($0.id) && $0.name == name }) {
                left.append(String(localized: "\(name) is in the home, unfinished. Remove it in the Home app."))
            }
        }
        // A scene made for its actions that didn't go again, when that isn't said already.
        let scenes = Set(before.scenes.map(\.id))
        for scene in after.scenes where !scenes.contains(scene.id) && !lines[0].contains(scene.name) {
            left.append(String(localized: "The scene \(scene.name) is new in the home."))
        }
        if isAllBack, left.isEmpty {
            // Read again, and just as it was.
            if case .refused = result { lines[0] += " " + AutomationSaveText.nothingChanged }
            return SuggestionOutcome(state: .unchanged, lines: lines, isCareful: true)
        }
        return SuggestionOutcome(state: .left, lines: lines + left, isCareful: true)
    }
}
