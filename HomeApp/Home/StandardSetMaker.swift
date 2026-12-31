import Foundation
import SwiftData
import SwiftUI

// W2a - Standard Set: writing a row, putting it back, and Undo (G23 to G28). The only place a row
// reaches the home, and only from its own button, its Add or Undo. Each automation goes through
// `HomeStore.saveAutomation`, which puts back its own parts when HomeKit refuses one; this puts back
// the automations before it, and says what the home really reads afterwards.

/// What a row came to: one line under the automation it's about (H7).
nonisolated struct StandardResult: Equatable, Sendable, Identifiable {
    enum State: Equatable, Sendable {
        case done
        case undone
        /// Nothing in the home is different.
        case unchanged
        /// Something may be different that shouldn't be. The lines say what.
        case left
    }

    /// One automation as it was, and as the row left it.
    struct Change: Equatable, Sendable {
        var id: String
        var name: String
        var draft: AutomationDraft
        var wasOn: Bool
        var before: SuggestionReading
        /// How its breaks were kept (F3i).
        var form = BreakForm.one
        /// Nil for one that didn't go through.
        var after: SuggestionReading?
        /// Its actions went into a scene, which stays.
        var madeScene = false
        /// What that scene is called, which may not be what was asked for.
        var scene: String?
        /// The shades that went out of it. Only they go back in, since the rest never changed (F3.19, D3).
        var shades: [AutomationDraft.Step] = []
        /// The accent lights' scene it went onto. Undo makes its own again (F3o).
        var share: SceneShare?
    }

    /// How to take it back.
    struct Undo: Equatable, Sendable {
        struct New: Equatable, Sendable {
            var id: String
            var name: String
            var actionSetID: String?
            var after: SuggestionReading
            /// It runs a scene that was there before, which nothing here touches (F3a, T7).
            var runsScene = false
            /// The accent lights' scene it runs, which stays theirs (F3o).
            var share: SceneShare?
        }

        var new: New?
        var changes: [Change]
        /// The devices there was nothing more to say about after it, which are new again (H12).
        var handled: Set<String> = []
    /// The ones left out of it, which are asked about again (F3c).
        var leftOut: Set<String> = []
        /// What each changed automation was known as, before (F3a).
        var kinds: [String: StandardKind] = [:]
        /// Which bedtime each got its time from, before (F3.32, L4).
        var lockTimes: [String: LockTime] = [:]
        var ids: Set<String> { Set(changes.map(\.id) + [new?.id].compactMap(\.self)) }
    }

    var id = UUID()
    /// Nil for one the app closed in the middle of.
    var row: StandardRow?
    /// Where it shows: in this group's card, under this automation while it's listed.
    var group: RoomAutomation.Group?
    var under: String?
    /// The locks and garage doors it was about (F3.32), for the rooms that show one of them too (F53).
    var locks: [String] = []
    var state: State
    /// "Set up", "Desk Lamp added".
    var done = ""
    var lines: [String] = []
    var undo: Undo?

    /// Undo was tapped and did nothing.
    var isStuck = false

    /// Whether the automation it's under is listed where it shows. Vacant at Day Start is in the same card as
    /// Vacant, though a time starts it (F3.36, V9).
    func isUnderOne(of automations: [RoomAutomation]) -> Bool {
        automations.contains { $0.id == under && ($0.group == group || row == .vacantAtStart) }
    }

    var isCareful: Bool { isStuck || state == .unchanged || state == .left }
    /// One line, that goes when something else changes. The rest stay until they're dismissed.
    var isPlain: Bool { !isCareful && lines.isEmpty }

    var title: String {
        if isStuck { return String(localized: "Not Undone") }
        return switch state {
        case .done: done
        case .undone: String(localized: "Undone")
        case .unchanged: String(localized: "Not Changed")
        case .left: String(localized: "Needs a Look")
        }
    }
}

extension StandardPlan {
    /// Whether the row can say that Add changes the home (W3, A3, A6). Not a conversion, which can't
    /// be undone, nor with nothing included or hours that aren't valid, nor a scene, whose time is a guess (F3a, T7; F3.17).
    var addsAsShown: Bool {
        switch row {
        case .convert, .goodMorning, .sceneTime: false
        // Its + opens it, whatever is different (F3.28, B11).
        case .matchTemplate: false
        // Those are read first (F42, A13), and so is how bright a new light comes on (F49, B4).
        // So is what a plug powers, until it was switched on or off here (F3.38, E8).
        default: isReady && warnings.isEmpty && !hasNewLevel && !lights.contains { $0.isPlug && tweak.lights[$0.id] == nil }
        }
    }

    /// The same at the tap, with the home asked too: not when Home-made actions would move.
    /// Nor when an automation goes on closing the shades too early, which the opened row says (F3.19, D4).
    func addsNow(in home: any HomeStore) -> Bool { addsAsShown && !(row == .closeShade && !kept.isEmpty) && !changes.contains { home.movesActions(saving: $0.draft) } }
}

nonisolated extension StandardPlan {
    /// How what's kept about its devices is named.
    var keys: Set<String> { [.goodMorning, .startDay, .matchHours, .dusk, .closeShade, .lightsLeftOn, .splitLights, .vacantAtStart].contains(row) || row.edit != nil || row.ask != nil || row.isForLocks ? [] : Set(lights.map { StandardRoom.key($0.id, on: isOccupied) }) }
    /// How what it asks about each of its devices is kept (F3c).
    var askKeys: Set<String> { Set(row.ask.map { ask in lights.map { ask.key($0.id) } + waits.map(ask.key) } ?? []) }
    /// The lights a scene or a hand leaves on, by how their being dismissed is kept (F3k, L5; F43, L4).
    var lightKeys: Set<String> { Set(lights.filter { $0.isFromScene || $0.isLeftOn || $0.isRest }.map { StandardAsk.vacant.key($0.id) }) }
    /// The device types' part of it, kept by device whichever row they're in (F3.38, E8).
    func typeKeys(_ isWanted: (Light) -> Bool = { _ in true }) -> Set<String> { Set(lights.compactMap { light in light.part.flatMap { isWanted(light) ? $0.ask.key(light.id) : nil } }) }
    /// The ones left out of it, which aren't asked about again: a purifier or humidifier that would have been
    /// part of what happens when the room is empty too (N14; F3d, P5), and a light a scene or a hand leaves on (F3k, L5; F43, L4).
    var leftOut: Set<String> {
        let types = typeKeys { !$0.isIncluded }
        guard let ask = row.ask ?? (row == .oneVacant ? .vacant : nil) else { return types }
        return types.union(lights.filter { !$0.isIncluded && (ask != .vacant || $0.isAir || $0.isFromScene || $0.isLeftOn || $0.isRest) }.map { ask.key($0.id) })
    }
}

extension StandardRoom {
    /// The room as it reads now, with every room's pauses and this room's choices. Nil before
    /// HomeKit has loaded, and where there's nothing to set up (G1).
    /// `bedtimes`: every room's tagged scenes; nil until they're read, and then no fan row shows (W3).
    @MainActor static func read(_ store: any HomeStore, choices: StandardRoomChoices, bedtimes: UsageBedtimes?, firstLights: [Int] = [], usualMorning: BedroomMorning? = nil, use: RoomDayUse? = nil, sun: BedroomDay.Sun? = nil, lockBedroom: String? = nil, templates: RoomTemplates = .init(), in context: ModelContext, role: AppRole = .current) -> StandardRoom? {
        guard let room = store.room, role == .setup else { return nil }
        // Outdoors a type that was added needs no sensor either (F3.38, E8).
        let hasTypes = hasOutsideTypes(room, templates)
        guard sensesPeople(room) || !locks(room).isEmpty || hasTypes else { return nil }
        let all = RoomLightsEditing.all(in: context), existing = RoomLightsEditing.find(room.id, in: all)
        let lights = DeviceRoomContext.make(room: room, existing: existing, store: store, writes: RoomLightWrites(), context: context).suggestions(role: role)?.lights ?? []
        let isRest = isShown(room, lights: lights, role: role), hidden = Set(existing?.hiddenChannelIDs ?? [])
        let locks = locks(room, hidden: hidden, shared: RoomLightsEditing.sharedElsewhere(from: room, rooms: store.homeRooms, all: all))
        guard isRest || !locks.isEmpty || hasTypes,
              let marked = store.homeAutomations()?.marking(all.map { RoomLightsEditing.pauses(of: $0) }) else { return nil }
        let kinds = RoomLightsEditing.choices(of: existing), home = marked.showing(room, kinds, RoomLightsEditing.state(of: existing))
        var read = StandardRoom(room: room, home: home, lights: lights, vocabulary: AutomationVocabulary(room: room, existing: existing),
                            alwaysMoves: alwaysMoves(room, store), choices: choices,
                            fans: SuggestionFan.all(in: room, choices: RoomLightsEditing.choices(of: existing)), night: RoomNight.of(room, in: home, bedtimes), firstLights: firstLights, usualMorning: usualMorning,
                            bedtimeKey: bedtimes?.scene(in: UsageID.room(room.name)), morningKey: bedtimes?.morning(in: UsageID.room(room.name)))
        (read.use, read.sun) = (use, sun)
        #if DEBUG
        // `-sampleStandardSet` shows W2a's and W3's own rows, as a room that still asks for a bedtime has them.
        if SampleStandardSet.state != nil { read.usesTemplate = false }
        #endif
        // The locks need neither lights nor a sensor (F3.32, W3).
        (read.locks, read.lockBedtimes, read.chosenBedroom) = (locks, locks.isEmpty && !hasTypes ? nil : LockBedtime.all(store.homeRooms, in: home, bedtimes), lockBedroom)
        // With only motion it's a day or nothing (F30, M1).
        read.isOnlyLocks = !isRest || occupancy(room).isEmpty && !read.isMotionRoom
        guard !read.isOnlyLocks || !locks.isEmpty || hasTypes else { return nil }
        (read.templates, read.isOutside) = (templates, isOutside(room, isBedroom: read.isBedroom))
        read.doors = doors(read.vocabulary, kinds)
        return read
    }

    /// Outdoors or the garage, as Rooms' own sections have it until someone moves the card (E6).
    nonisolated static func isOutside(_ room: RoomSnapshot, isBedroom: Bool = false) -> Bool { RoomTemplateGroup.automatic(for: room, hasBedtime: isBedroom, hasBridgeTV: false) { 0 } == .outside }

    /// Whether Outside's template has something to add in it (E8).
    nonisolated static func hasOutsideTypes(_ room: RoomSnapshot, _ templates: RoomTemplates) -> Bool {
        !templates.isUnedited && !room.lights.isEmpty && (templates.has(.outside, .lightsSunset) || templates.has(.outside, .lightsBedtime)) && isOutside(room)
    }

    @MainActor static func alwaysMoves(_ room: RoomSnapshot, _ store: any HomeStore) -> Set<String> {
        Set(room.automations.filter { $0.draft.map(store.movesActions) ?? false }.map(\.id))
    }
}

extension StandardSetStore {
    /// The room with everything read again.
    typealias Read = () -> StandardRoom?

    /// Add on the folded row (W3, A2, A3): just what the opened row's button does, or the row opened
    /// when there's something to know first.
    func add(_ shown: StandardPlan, in home: any HomeStore, role: AppRole = .current, suggestions: SuggestionStore, read: Read,
             record: SuggestionStore.RecordActions, forgetPause: (_ triggerID: String) -> Void = { _ in }) async {
        guard role == .setup, !suggestions.isBusy else { return }
        guard shown.addsNow(in: home) else {
            return withAnimation(.snappy) {
                suggestions.opened = nil
                open(shown.row, in: shown.roomID)
            }
        }
        suggestions.finishPlain(in: shown.roomID)
        await make(shown, in: home, role: role, suggestions: suggestions, read: read, record: record, forgetPause: forgetPause)
    }

    /// The row's button: writes what it shows, all of it or none of it. A conversion can't be taken
    /// back (G12).
    func make(_ shown: StandardPlan, in home: any HomeStore, role: AppRole = .current, suggestions: SuggestionStore, read: Read,
              record: SuggestionStore.RecordActions, forgetPause: (_ triggerID: String) -> Void = { _ in }) async {
        let ids = Set(shown.changes.map(\.id)), room = shown.roomID
        guard role == .setup, shown.isReady, suggestions.beginStep(ids) else { return }
        writing[room] = shown.row
        defer {
            suggestions.endStep()
            writing[room] = nil
            revision += 1
        }
        forgetRefusal(of: shown.row, in: room)
        func result(_ state: StandardResult.State, _ lines: [String]) -> StandardResult {
            // A break's is said beside it, not in a group's card.
            StandardResult(row: shown.row, group: shown.row.edit == nil ? shown.group : nil, under: shown.under, locks: shown.locks, state: state, lines: lines)
        }
        /// Nothing is written, so the last one's Undo stays beside it.
        func refuse(_ line: String) { add(result(.unchanged, [line, AutomationSaveText.nothingChanged]), in: room) }

        // Everything it's about, as it is now (G24).
        guard home.room?.id == room, let before = read(), before.room.id == room else {
            return refuse(String(localized: "The home isn’t ready yet. Try again in a moment."))
        }
        guard let plan = before.plan(shown.row, shown.shownTweak), plan.matches(shown) else {
            return refuse(String(localized: "The room’s automations changed since this was shown. Look at it again."))
        }
        let items = Dictionary(before.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// Its name in Apple Home, where what's said here may send someone; the row shows an old one as it's called now (F42, A1).
        func real(_ change: StandardPlan.Change) -> String { items[change.id]?.now.name ?? change.name }
        guard plan.changes.allSatisfy({ change in items[change.id].map { item in
            // Only its part in this room is listed here, and a shade comes out of the home's own reading.
            change.kind.shades.isEmpty ? SuggestionReading.isCurrent(item.listed, item.now) : SuggestionReading.isCurrent(item.listed, item.now, in: before.home.services(in: before.room))
        } ?? false }) else {
            home.refresh()
            return refuse(String(localized: "The home isn’t ready yet. Try again in a moment."))
        }
        // What the editor would stop a save for, on every one before the first is written. One that only
        // loses a shade isn't written from its steps, which may be in other rooms (F3.19, D3).
        let drafts = [plan.new].compactMap(\.self) + plan.changes.filter(\.kind.shades.isEmpty).map(\.draft)
        /// It asks for the steps the automation has, so nothing it does is written (F3.14, A1, A3).
        // Match the Template can change only the light limit of one (F3.30, I6).
        let canKeepActions = plan.row.keepsActions || plan.row == .matchTemplate && before.isInterior
        func keepsActions(_ draft: AutomationDraft) -> Bool { canKeepActions && draft.triggerID.flatMap { items[$0]?.draft.steps } == draft.steps }
        for draft in drafts {
            let names = (home.automationNames ?? [:]).filter { $0.key != draft.triggerID }.map(\.value)
            // What a scene that's there sets isn't this automation's to check, and may be in other rooms.
            let problems = AutomationChecks.problems(draft, before.vocabulary, otherNames: names, isScene: plan.scene != nil || draft.lockedScene != nil && keepsActions(draft))
            guard problems.isEmpty else { return refuse("\(draft.name): \(problems.joined(separator: " "))") }
        }
        var silent: [String] = []
        for name in (plan.scene == nil ? drafts : []).flatMap({ AutomationChecks.notResponding($0, before.vocabulary, keepsActions: keepsActions($0)) }) where !silent.contains(name) { silent.append(name) }
        guard silent.isEmpty else { return refuse(String(localized: "Not responding: \(SuggestionText.list(silent)). Try again when it is.")) }
        // The card says which ones move into a scene; if it didn't, this wasn't that tap.
        if let moving = plan.changes.first(where: { $0.kind != .move && $0.kind.shades.isEmpty && home.movesActions(saving: $0.draft) }) {
            return refuse(String(localized: "Changing \(real(moving)) would also move its actions into a scene, which this didn’t say."))
        }

        let open = suggestions.suggestions(in: room, role: role), setsUp = plan.row.setsUp ?? plan.typeKind
        finishPlain(in: room)
        change(room) { $0.unfinished = drafts.isEmpty ? nil : ([plan.new?.name] + plan.changes.map(real)).compactMap(\.self) }
        defer { change(room) { $0.unfinished = nil } }
        func now(_ id: String, like before: SuggestionReading? = nil) -> SuggestionReading? { read()?.home.automations.first { $0.id == id }.map { SuggestionReading($0, like: before) } }

        let isConversion = if case .convert = plan.row { true } else { false }
        var new: StandardResult.Undo.New?, done: [StandardResult.Change] = [], failure: String?
        /// HomeKit said part of it stayed, whatever the automations read.
        var isPartly = false
        if let draft = plan.new {
            let result = if let scene = plan.scene { await home.saveAutomation(draft, running: scene.id) } else if let share = plan.share { await home.saveAutomation(draft, sharing: share, form: before.form(saving: draft, over: nil)) } else { await home.saveAutomation(draft, enable: true, form: before.form(saving: draft, over: nil)) }
            if let set = result.madeActionSet, let id = result.savedTrigger { record(id, set) }
            switch result {
            case .saved(let id, let set):
                let reading = now(id)
                new = .init(id: id, name: draft.name, actionSetID: set, after: reading ?? Self.asked(draft), runsScene: plan.scene != nil, share: plan.share)
                suggestions.addToStep(id)
                // No light leaves an old automation before the new one is seen to have it (G25).
                if reading.map({ Self.isAsked($0, draft, runsScene: plan.scene != nil) }) != true {
                    failure = String(localized: "HomeKit said it saved \(draft.name), but it doesn’t read as asked.")
                }
            case .failed(let message), .refused(let message): failure = message
            case .partly(let message, _): (failure, isPartly) = (message, true)
            }
        }
        /// The new one has the lights only as long as it reads as it was made (G25).
        func isNewWorking() -> Bool {
            guard let made = new else { return true }
            guard now(made.id) != made.after else { return true }
            failure = String(localized: "\(made.name) was changed while this was being saved.")
            return false
        }
        for change in plan.changes where failure == nil {
            guard isNewWorking() else { break }
            guard let item = items[change.id] else { break }
            var was = SuggestionReading(item.now), old = item.draft
            let name = item.now.name
            // The other one of a shared scene has just been given its new steps (F3o).
            if let other = done.first(where: { $0.id == item.now.sharedWith }), let steps = other.after?.steps, steps != other.before.steps {
                was.steps = steps
                // Undo puts the scene back with the other one, so here only its limit goes back (F3.30, I4).
                if plan.row == .matchTemplate, let shared = plan.changes.first(where: { $0.id == other.id }) { old.steps = shared.draft.steps }
            }
            // Someone else can change one while the others are written.
            guard now(change.id, like: was) == was else {
                failure = String(localized: "\(name) was changed while this was being saved.")
                break
            }
            let result = if change.kind == .share { if let share = plan.share { await home.shareScene(share, with: change.id) } else { AutomationSaveResult.failed(AutomationSaveText.nothingChanged) } } else if change.kind.shades.isEmpty { await home.saveAutomation(change.draft, enable: change.isOn, form: before.form(saving: change.draft, over: item, asked: change.form)) } else {
                await home.takeOut(change.kind.shades, triggerID: change.id)
            }
            if let set = result.madeActionSet { record(change.id, set) }
            var made = StandardResult.Change(id: change.id, name: name, draft: old, wasOn: item.now.isEnabled, before: was, form: item.now.form, madeScene: change.kind != .share && result.madeActionSet != nil, shades: change.kind.shades, share: change.kind == .share ? plan.share : nil)
            switch result {
            case .saved:
                let reading = now(change.id, like: was)
                var asked = item.now
                (asked.name, asked.draft.name, asked.draft.steps, asked.isEnabled) = (change.draft.name, change.draft.name, change.draft.steps, change.isOn)
                if change.kind == .edit {
                    // Only what's different is asked for: the room keeps a condition on another room's sensor
                    // by its place, and the home reads what it says (F3f).
                    let was = item.draft.conditions, new = change.draft.conditions
                    asked.draft.conditions = asked.draft.conditions.filter { !was.contains($0) || new.contains($0) } + new.filter { !was.contains($0) }
                }
                // Only when it starts (F3.32, L4).
                if change.kind == .time { asked.draft.start = change.draft.start }
                if change.kind == .hours {
                    // Its hours, with whatever else has to hold as it was (W3).
                    func isHours(_ condition: AutomationDraft.Condition) -> Bool { if case .between = condition { true } else { false } }
                    asked.draft.conditions = change.draft.conditions.filter(isHours) + asked.draft.conditions.filter { !isHours($0) }
                }
                // Use Two Automations asks for nothing else (F3i, Z10).
                let isKeptAsAsked = plan.row.edit?.usesTwo != true || change.form?.ids == home.homeAutomations()?.automations.first { $0.id == change.id }?.form.ids
                let isShared = change.kind != .share || Self.runs(plan.share, change.id, in: home)
                if isKeptAsAsked, isShared, Self.isClose(reading, SuggestionReading(asked), before.vocabulary) { made.after = reading } else {
                    failure = String(localized: "HomeKit said it saved \(name), but it doesn’t read as asked.")
                }
            case .failed(let message), .refused(let message): failure = "\(name): \(message)"
            case .partly(let message, _): (failure, isPartly) = ("\(name): \(message)", true)
            }
            // Without the shade it may do nothing in this room, and then only the home has it.
            if made.madeScene { made.scene = (home.room?.automations.first { $0.id == change.id }?.draft ?? read()?.home.automations.first { $0.id == change.id }?.draft)?.sceneName }
            done.append(made)
        }
        if failure == nil { _ = isNewWorking() }

        guard let failure else {
            suggestions.forget(automations: ids.union([plan.share?.ownerID].compactMap(\.self)))
            // A pause stored for one that's off for good now would turn it back on.
            for change in plan.changes where change.kind == .turnOff { forgetPause(change.id) }
            let handled = plan.keys.subtracting(choices(in: room).handled), kinds = choices(in: room).standard.filter { kind in plan.changes.contains { $0.id == kind.key } }
            let lockTimes = choices(in: room).lockTimes.filter { time in plan.changes.contains { $0.id == time.key } }
            // With what was picked other than the template has it (F3.28, B12).
            let leftOut = plan.leftOut.union(before.onPurpose(plan, new: new?.id)).subtracting(choices(in: room).leftAlone)
            change(room) { choices in
                choices.leftAlone.formUnion(leftOut)
                if let edit = plan.row.edit { StandardRoom.keep(edit, plan, in: &choices) }
                if let new, let setsUp { choices.standard[new.id] = setsUp }
                if let new, plan.row == .darkLights || plan.row == .splitLights { StandardRoom.follow(new.id, from: ids, in: &choices) }
                choices.standard.merge(plan.kinds) { $1 }
                // Which bedtime its time is from, or none for one picked by hand (F3.32, L4).
                if plan.row.isForLocks, let id = new?.id ?? plan.changes.first?.id { choices.lockTimes[id] = plan.link }
                // Made for a light a scene or a hand leaves on, whatever else was dismissed with the row stays so (F3k, L5).
                if let setsUp, plan.row.setsUp != nil, !plan.isAboutLights { choices.dismissed.remove(setsUp) }
                // One left out was a choice, and so was another time, so neither is asked about again
                // right away (F3b, R5).
                if plan.row == .startDay {
                    let isMoved = (before.usualRuns?.time).map { usual in plan.time.map { abs($0.minutes - usual.minutes) >= StandardRoom.leastMove } == true } == true
                    if isMoved || plan.lights.contains(where: { !$0.isIncluded }) { choices.dismissedDay = before.usualRuns?.time.minutes }
                } else if plan.row == .matchHours {
                    if plan.tweak.hours != nil || plan.lights.contains(where: { !$0.isIncluded }) { choices.dismissedMatch = before.use?.usual }
                } else if !isConversion, plan.row.ask == nil, plan.row.edit == nil {
                    // A new device left out of a row for several can be brought back (H16), and so
                    // can a fan that was left on, which would be offered right away (W3, K14). A light in the vacant row is kept with the others there.
                    let out = Set(plan.lights.filter { !$0.isIncluded && (setsUp == nil || plan.row == .fansOff && $0.isLeftOn) }.map { StandardRoom.key($0.id, on: plan.isOccupied) })
                    choices.handled.formUnion(plan.keys.subtracting(out))
                    choices.dismissedDevices.formUnion(out)
                }
            }
            // What the automation, as it was saved, does already (H9).
            if !isConversion, plan.row.isForLights { suggestions.forget(read()?.covered(open, on: plan.isOccupied) ?? []) }
            forgetTweaks(plan.row, in: room)
            if opened[room] == plan.row { fold(room) }
            // The break itself shows it, with Play, Stop and Delete Break to change it again (F3f, X10).
            if plan.row.edit != nil {
                guard !plan.kept.isEmpty else { return }
                var made = result(.done, plan.kept.map { String(localized: "\($0.name) is left out. \($0.why)") })
                made.done = plan.title
                return add(made, in: room)
            }
            var made = result(.done, isConversion ? [] : Self.scenes(done) + (plan.row == .closeShade ? plan.kept.map { "\(items[$0.id]?.now.name ?? $0.name): \($0.why)" } : []))
            made.done = plan.doneText
            if let new { made.under = new.id }
            if case .lockTime(let id) = plan.row { made.under = id }
            if !isConversion { made.undo = .init(new: new, changes: done, handled: handled, leftOut: leftOut, kinds: kinds, lockTimes: lockTimes) }
            add(made, in: room)
            return
        }
        /// Scenes in the home that weren't, and that nothing else names.
        func newScenes() -> [String] {
            let were = Set(before.home.scenes.map(\.id)), mine = done.compactMap(\.scene)
            return (read()?.home.scenes ?? []).filter { !were.contains($0.id) && !mine.contains($0.name) && $0.id != plan.share?.sceneID && !failure.contains($0.name) }
                .map { String(localized: "The scene \($0.name) is new in the home.") }
        }
        if isConversion {
            // What moved stays there (G12).
            var lines = [failure]
            if let last = done.last { lines += Self.difference(last.name, now(last.id), last.before, before.vocabulary) }
            let scenes = newScenes()
            lines += scenes
            let isSame = !isPartly && scenes.isEmpty && done.allSatisfy { now($0.id) == $0.before && !$0.madeScene }
            if isSame { lines.append(AutomationSaveText.nothingChanged) } else { suggestions.forget(automations: ids) }
            add(result(isSame ? .unchanged : .left, lines), in: room)
            return
        }
        var left = await putBack(done, main: plan.row == .moveAccents ? plan.changes.last?.id : nil, in: home, read: read, vocabulary: before.vocabulary, record: record).flatMap(\.lines)
        if let new {
            // Its lights may not be in the old ones again, so it stays with them.
            if left.isEmpty { left += await remove(new, in: home, read: read) } else {
                left.append(Self.stays(new.name, for: setsUp))
                change(room) { $0.standard[new.id] = setsUp }
            }
        } else if let draft = plan.new, let after = read()?.home.automations, after.contains(where: { $0.name == draft.name }) {
            left.append(String(localized: "\(draft.name) is in the home, unfinished. Remove it in the Home app."))
        }
        if read() == nil { left.append(String(localized: "The home can’t be read again to check.")) }
        left += newScenes()
        if !left.isEmpty { suggestions.forget(automations: ids) }
        let scenes = Self.scenes(done), isSame = left.isEmpty && scenes.isEmpty && !isPartly
        var lines = [failure] + left + scenes
        if isSame { lines.append(AutomationSaveText.nothingChanged) } else if left.isEmpty {
            lines.insert(String(localized: "The automations do what they did before."), at: 1)
        }
        add(result(isSame ? .unchanged : .left, lines), in: room)
    }

    /// Undo (G26): the old automations first, then the new one away. If anyone changed one of them
    /// since, it does nothing.
    func undo(_ id: UUID, of room: String, in home: any HomeStore, role: AppRole = .current, suggestions: SuggestionStore, read: Read,
              record: SuggestionStore.RecordActions) async {
        guard role == .setup, var result = results[room]?.first(where: { $0.id == id }), let undo = result.undo, suggestions.beginStep(undo.ids) else { return }
        writing[room] = result.row
        defer {
            suggestions.endStep()
            writing[room] = nil
            revision += 1
        }
        func stay(_ line: String) {
            (result.lines, result.isStuck) = ([line], true)
            replace(result, in: room)
        }
        guard home.room?.id == room, let before = read(), before.room.id == room else {
            return stay(String(localized: "The home isn’t ready yet. Try Undo again in a moment."))
        }
        let items = Dictionary(before.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let expected = undo.changes.map { ($0.id, $0.name, $0.after) } + [undo.new].compactMap(\.self).map { ($0.id, $0.name, $0.after) }
        for (id, name, after) in expected {
            guard let now = before.home.automations.first(where: { $0.id == id }) else {
                return stay(String(localized: "\(name) isn’t in the home any more, so Undo did nothing."))
            }
            let share = undo.changes.first { $0.id == id }?.share ?? (undo.new?.id == id ? undo.new?.share : nil)
            guard SuggestionReading(now, like: after) == after, share == nil || Self.runs(share, id, in: home) else { return stay(String(localized: "\(name) was changed since, so Undo did nothing.")) }
        }
        // The scene would go with the last one that runs it, and Undo never takes Vacant's (F3.36, V8).
        if result.row == .vacantAtStart, let owner = undo.new?.share?.ownerID, items[owner] == nil {
            return stay(String(localized: "Vacant isn’t in the home any more, so Undo did nothing."))
        }
        // One that lost a shade may not be in this room's list any more, and goes by the home alone.
        guard undo.changes.allSatisfy({ change in !change.shades.isEmpty || items[change.id].map { SuggestionReading.isCurrent($0.listed, $0.now) } ?? false }) else {
            home.refresh()
            return stay(String(localized: "The home isn’t ready yet. Try Undo again in a moment."))
        }

        change(room) { $0.unfinished = expected.map(\.1) }
        defer { change(room) { $0.unfinished = nil } }
        let failed = await putBack(undo.changes, main: result.row == .moveAccents ? undo.changes.last?.id : nil, in: home, read: read, vocabulary: before.vocabulary, record: record)
        var left = failed.flatMap(\.lines), new = undo.new
        if let made = undo.new {
            if left.isEmpty {
                left = await remove(made, in: home, read: read)
                if read()?.home.automations.contains(where: { $0.id == made.id }) == false { new = nil }
            } else {
                left.append(Self.stays(made.name, for: result.row?.setsUp))
            }
        }
        suggestions.forget(automations: undo.ids)
        let scenes = Self.scenes(undo.changes)
        guard !left.isEmpty else {
            change(room) { choices in
                // The rest that were left out are asked about again with it (F3b, R5).
                if result.row == .startDay { choices.dismissedDay = nil }
                if result.row == .matchHours { choices.dismissedMatch = nil }
                for id in [undo.new?.id].compactMap(\.self) { (choices.standard[id], choices.lockTimes[id]) = (nil, nil) }
                for change in undo.changes { (choices.standard[change.id], choices.lockTimes[change.id]) = (undo.kinds[change.id], undo.lockTimes[change.id]) }
                choices.handled.subtract(undo.handled)
                choices.dismissedDevices.subtract(undo.handled)
                choices.leftAlone.subtract(undo.leftOut)
            }
            // Vacant's is under Vacant again (F3.36).
            if let new = undo.new { result.under = result.row == .vacantAtStart ? new.share?.ownerID : nil }
            (result.state, result.lines, result.undo, result.isStuck) = (.undone, scenes, nil, false)
            replace(result, in: room)
            return
        }
        // Undo again takes up what's still as the step left it.
        let rest = undo.changes.filter { change in failed.contains { $0.id == change.id } }
        let after = read()?.home.automations ?? []
        let isWhole = rest.allSatisfy { change in after.contains { $0.id == change.id && SuggestionReading($0, like: change.after) == change.after } }
        if new == nil, let made = undo.new { change(room) { ($0.standard[made.id], $0.lockTimes[made.id]) = (nil, nil) } }
        change(room) { choices in
            for change in undo.changes where !rest.contains(where: { $0.id == change.id }) { (choices.standard[change.id], choices.lockTimes[change.id]) = (undo.kinds[change.id], undo.lockTimes[change.id]) }
        }
        if new == nil, let gone = undo.new { result.under = result.row == .vacantAtStart ? gone.share?.ownerID : nil }
        (result.state, result.lines, result.isStuck) = (.left, [String(localized: "Undo didn’t finish.")] + left + scenes, false)
        result.undo = isWhole && (new != nil || !rest.isEmpty) ? .init(new: new, changes: rest, handled: undo.handled, leftOut: undo.leftOut, kinds: undo.kinds, lockTimes: undo.lockTimes) : nil
        replace(result, in: room)
    }

    // MARK: Taking it back

    private struct Left {
        var id: String
        var lines: [String]
    }

    /// Each as it was, newest first, and what isn't. `main`: the automation a moved accent came out of (F42, A6).
    /// Until that one turns it on again, the accents' keeps it, so no light is left without one.
    private func putBack(_ changes: [StandardResult.Change], main: String? = nil, in home: any HomeStore, read: Read, vocabulary: AutomationVocabulary,
                         record: SuggestionStore.RecordActions) async -> [Left] {
        var left: [Left] = []
        for change in changes.reversed() {
            func now() -> SuggestionReading? { read()?.home.automations.first { $0.id == change.id }.map { SuggestionReading($0, like: change.before) } }
            /// Its breaks are kept as they were too (F3i, Z9).
            func form() -> BreakForm? { home.homeAutomations()?.automations.first { $0.id == change.id }?.form }
            let reading = now()
            // On the accent lights' scene it can read just as it did (F3o).
            let isShared = Self.runs(change.share, change.id, in: home)
            if reading == change.before, form() == change.form, !isShared { continue }
            // Changed by someone else on the way: it's theirs now.
            if let after = change.after, let reading, reading != after {
                left.append(Left(id: change.id, lines: [String(localized: "\(change.name) was changed meanwhile, so it was left as it is.")]))
                continue
            }
            if let main, main != change.id, let reading {
                let had = Set(change.before.steps.map(\.channelID)), added = Set(reading.steps.map(\.channelID)).subtracting(had), all = read()?.home.automations ?? []
                let back = Set(all.first { $0.id == main && $0.isEnabled }?.draft.steps.filter { $0.turnsOn == true }.map(\.channelID) ?? [])
                if !added.isSubset(of: back) {
                    let names = SuggestionText.list(reading.steps.map(\.channelID).filter(added.contains).map { vocabulary.target($0)?.name ?? "" }.filter { !$0.isEmpty })
                    left.append(Left(id: change.id, lines: [String(localized: "\(change.name) keeps \(names), so nothing is left without an automation.")]))
                    continue
                }
            }
            var draft = change.draft
            // The scene its actions are in now, which stays.
            if change.share == nil { draft.sceneName = home.room?.automations.first { $0.id == change.id }?.draft?.sceneName }
            let result = if let share = change.share {
                // It never went onto it, or came off since.
                if isShared { await home.unshareScene(share, from: change.id, draft: draft) } else { AutomationSaveResult.failed(AutomationSaveText.nothingChanged) }
            } else if change.shades.isEmpty { await home.saveAutomation(draft, enable: change.wasOn, form: change.form) } else { await home.putBack(change.shades, triggerID: change.id) }
            if let set = result.madeActionSet { record(change.id, set) }
            let after = now()
            guard !Self.isClose(after, change.before, vocabulary) || Self.runs(change.share, change.id, in: home) else {
                if let form = form(), form.ids != change.form.ids {
                    left.append(Left(id: change.id, lines: [change.form.ids.isEmpty ? String(localized: "\(change.name) does what it did, as two automations in HomeKit.")
                        : String(localized: "\(change.name) does what it did, as one automation in HomeKit.")]))
                }
                continue
            }
            let message: [String] = switch result {
            case .saved: []
            case .failed(let message), .refused(let message), .partly(let message, _): [message]
            }
            left.append(Left(id: change.id, lines: message + Self.difference(change.name, after, change.before, vocabulary)))
        }
        return left
    }

    /// Takes the new one away, and says what stayed.
    private func remove(_ new: StandardResult.Undo.New, in home: any HomeStore, read: Read) async -> [String] {
        if let now = read()?.home.automations.first(where: { $0.id == new.id }), SuggestionReading(now) != new.after {
            return [String(localized: "\(new.name) was changed meanwhile, so it stays in the home.")]
        }
        let result = if let share = new.share { await home.removeAutomation(triggerID: new.id, unsharing: share) } else { new.runsScene ? await home.removeAutomationOnly(triggerID: new.id) : await home.removeAutomation(triggerID: new.id, actionSetID: new.actionSetID) }
        guard let after = read()?.home else { return [String(localized: "The home can’t be read again to check. Look for \(new.name) in the Home app.")] }
        guard !after.automations.contains(where: { $0.id == new.id }) else {
            let why: String = if case .failed(let message) = result { " (\(message))" } else { "" }
            return [String(localized: "\(new.name) is still in the home\(why). Remove it in the Home app.")]
        }
        var scene = new.share == nil ? after.scenes.first { $0.id == new.actionSetID }?.name : nil
        if case .removed(let left?) = result { scene = left }
        return scene.map { [String(localized: "\(new.name) was removed, but its scene \($0) stayed. Remove it in the Home app.")] } ?? []
    }

    /// Whether it's on the accent lights' scene now (F3o).
    private static func runs(_ share: SceneShare?, _ id: String, in home: any HomeStore) -> Bool {
        guard let share else { return false }
        return home.homeAutomations()?.automations.first { $0.id == id }?.sceneID == share.sceneID
    }

    // MARK: What it says

    private static func difference(_ name: String, _ now: SuggestionReading?, _ before: SuggestionReading, _ vocabulary: AutomationVocabulary) -> [String] {
        guard let now else { return [String(localized: "\(name) can’t be read. Check it in the Home app.")] }
        guard now != before else { return [] }
        let differences = now.differences(from: before, vocabulary)
        return [differences.isEmpty ? String(localized: "\(name) doesn’t read as it did. Check it in the Home app.")
            : String(localized: "Left changed in \(name): \(SuggestionText.list(differences)).")]
    }

    /// The same, but for how HomeKit rounds what a device is set to when it's written again: a
    /// level to the device's own step, a white or a color to whole numbers.
    static func isClose(_ now: SuggestionReading?, _ asked: SuggestionReading, _ vocabulary: AutomationVocabulary) -> Bool {
        guard var now else { return false }
        guard now.steps.count == asked.steps.count else { return false }
        for (index, (step, other)) in zip(now.steps, asked.steps).enumerated() where step.channelID == other.channelID {
            if let a = step.level, let b = other.level, (a == 0) == (b == 0),
               Double(abs(a - b)) <= max(1, (vocabulary.target(step.channelID)?.levelStep ?? 1) / 2) { now.steps[index].level = b }
            let isSameColor: Bool = switch (step.color, other.color) {
            case (.white(let a)?, .white(let b)?): abs(a - b) <= 50
            case (.color(let a, let c)?, .color(let b, let d)?): abs(a - b) <= 1 && abs(c - d) <= 1
            default: false
            }
            if isSameColor { now.steps[index].color = other.color }
        }
        return now == asked
    }

    private static func scenes(_ changes: [StandardResult.Change]) -> [String] {
        let made = changes.filter(\.madeScene), names = made.map(\.name)
        if made.count == 1, let scene = made[0].scene { return [String(localized: "The actions of \(names[0]) stay in the scene \(scene).")] }
        guard !names.isEmpty else { return [] }
        return [names.count == 1 ? String(localized: "The actions of \(names[0]) stay in a scene of their own.")
            : String(localized: "The actions of \(SuggestionText.list(names)) stay in scenes of their own.")]
    }

    private static func stays(_ name: String, for kind: StandardKind?) -> String {
        kind?.lockUp != nil ? String(localized: "\(name) stays in the home, so the door still has an automation.")
            : kind == .fansOff ? String(localized: "\(name) stays in the home, so its fans still have an automation.")
            : kind?.isBedrooms == true && kind != .darkLights && kind != .dusk && kind != .secondaryLights && kind != .lightsLeftOn ? String(localized: "\(name) stays in the home, so its devices still have an automation.")
            : String(localized: "\(name) stays in the home, so its lights still have an automation.")
    }

    /// Whether the new one reads as asked, but for how HomeKit rounds a level or a color.
    private static func isAsked(_ reading: SuggestionReading, _ draft: AutomationDraft, runsScene: Bool) -> Bool {
        let asked = asked(draft)
        // What the scene does is the scene's; that this runs it is what was asked.
        if runsScene { return reading.isEnabled && reading.starts == asked.starts && reading.conditions.isEmpty && reading.hours == nil && reading.lockedScene == draft.lockedScene }
        return reading.isEnabled && reading.starts == asked.starts && reading.hours == asked.hours && reading.conditions.count == asked.conditions.count
            && reading.steps.map(\.channelID) == asked.steps.map(\.channelID) && reading.steps.map(\.on) == asked.steps.map(\.on)
            && reading.steps.map(\.position) == asked.steps.map(\.position) && reading.steps.map(\.secured) == asked.steps.map(\.secured)
            && reading.turnOffAfter == asked.turnOffAfter
    }

    private static func asked(_ draft: AutomationDraft) -> SuggestionReading {
        SuggestionReading(HomeAutomations.Automation(id: "", name: draft.name, isEnabled: true, draft: draft))
    }
}

nonisolated extension StandardPlan {
    /// The line after it (H7).
    var doneText: String {
        switch row {
        case .convert: return isBedrooms ? String(localized: "Moved to a scene") : String(localized: "Converted to a scene")
        case .lightsOff, .lightsOn, .fansOff: return String(localized: "Set up")
        case .goodMorning, .darkLights, .quietPurifier, .oneVacant, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .sceneTime, .goByTV, .lockUp, .types: return new == nil && row == .darkLights ? String(localized: "Goes by the light level") : String(localized: "Added")
        case .splitLights: return String(localized: "Split into Main and Accent")
        case .fansLonger, .fansBedtime, .matchHours: return String(localized: "Hours changed")
        case .startDay: return time.map { String(localized: "The day starts at \(SuggestionText.time($0))") } ?? String(localized: "Hours changed")
        case .moveLights, .moveAccents: return String(localized: "Moved")
        case .lockTime: return time.map { String(localized: "Changed to \(SuggestionText.time($0))") } ?? String(localized: "Time changed")
        case .oneScene: return String(localized: "Uses the accent lights’ scene")
        case .matchTemplate: return String(localized: "Matches the template")
        case .purifierAuto: return String(localized: "Set to Auto")
        case .nightHumidifier: return String(localized: "Runs only at night")
        case .nightLights: return String(localized: "No longer comes on when someone comes in")
        case .lightLevel: return String(localized: "Goes by the light level")
        case .doorShut: return String(localized: "Comes on only with the door open")
        case .vacantDoor: return String(localized: "Runs only with the door open")
        case .dayBreak: return String(localized: "Changed")
        case .add:
            let names = lights.filter(\.isIncluded).map(\.name)
            return names.count < 3 ? String(localized: "\(SuggestionText.list(names)) added") : String(localized: "\(names.count) devices added")
        }
    }
}
