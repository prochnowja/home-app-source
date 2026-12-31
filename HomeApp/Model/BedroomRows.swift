import Foundation

// F3a - Bedroom Template: the dashed rows of a room with a bedtime, one for each part of its day
// (T7 to T12). They take the place of W2a's and W3's setup rows there. Pure, like those: the plans
// are written by `StandardSetMaker`.

nonisolated extension StandardRoom {
    /// A room whose bedtime is known and that tells whether someone's there (T1).
    var isBedroom: Bool { usesTemplate && Self.isBedroom(room, night) }
    static func isBedroom(_ room: RoomSnapshot, _ night: RoomNight) -> Bool { night.bedtime != nil && !occupancy(room).isEmpty }

    /// It has its automations along its day: a bedroom, a shared room (F3g, S1), or one that only senses motion (F30, M1).
    var hasDay: Bool { isBedroom || isShared || isMotionRoom }

    // MARK: Which rows there are

    /// One for each part at most. One that would change what a Home-made automation does waits
    /// behind that one's move to a scene (T11).
    func bedroomRows(_ tweaks: [StandardRow: StandardTweak] = [:], dismissed: Bool) -> [StandardPlan] {
        let items = items
        var plans = dismissed ? items.filter(isLeftToHome).map { move($0, items) } : []
        func add(_ row: StandardRow, _ make: (StandardTweak, [Item]) -> StandardPlan?) {
            // Asked for from the scene's own row, it's there whether or not it was dismissed (F3b, R2).
            let isAsked = !dismissed && tweaks[row]?.isAsked == true
            guard let kind = row.setsUp, isAsked || choices.dismissed.contains(kind) == dismissed,
                  let plan = make(dismissed ? StandardTweak() : tweaks[row] ?? StandardTweak(), items) else { return }
            guard !dismissed, let item = firstToMove(plan, items) else { return plans.append(plan) }
            // Two parts can wait for the same one.
            if !plans.contains(where: { $0.row == .convert(item.id) }) { plans.append(move(item, items)) }
        }
        /// The ones about single devices, each kept by its device when it's dismissed (F3c).
        func ask(_ plan: StandardPlan?) {
            guard let plan else { return }
            guard !dismissed, let item = firstToMove(plan, items) else { return plans.append(plan) }
            if !plans.contains(where: { $0.row == .convert(item.id) }) { plans.append(move(item, items)) }
        }
        func askNightLights() { ask(nightLightsOut(dismissed ? StandardTweak() : tweaks[.nightLights] ?? StandardTweak(), items, dismissed: dismissed)) }
        func askAccents() { ask(moveAccents(dismissed ? StandardTweak() : tweaks[.moveAccents] ?? StandardTweak(), items, dismissed: dismissed)) }
        // While the split may still change whose lights those are, it waits (F3o).
        func askOneScene() {
            if dismissed || !plans.contains(where: { $0.row == .splitLights }) { ask(oneScene(StandardTweak(), items, dismissed: dismissed)) }
        }
        // It waits for every row that changes the same automations, and for a move one of those needs first (F3.28, B7).
        func askTemplate() {
            let isWaiting = plans.contains { plan in
                switch plan.row {
                case .splitLights, .darkLights, .moveLights, .moveAccents, .nightLights, .oneScene: true
                case .convert: plan.isOccupied
                default: false
                }
            }
            guard dismissed || !isWaiting else { return }
            let added = plans.reduce(into: Set<String>()) { if case .add = $1.row, $1.isOccupied { $0.formUnion($1.lights.map(\.id)) } }
            ask(matchTemplate(dismissed ? StandardTweak() : tweaks[.matchTemplate] ?? StandardTweak(), items, dismissed: dismissed, besides: added))
        }
        func addVacantRow() {
            add(.oneVacant) { oneVacant($0, $1) }
            // The lights a scene or a hand leaves on that were dismissed one by one (F3k, L5; F43, L4).
            // Another one is still asked about once the row itself was dismissed.
            if dismissed, !choices.dismissed.contains(.vacant), let plan = oneVacant(StandardTweak(), items, for: .dismissedLights) { plans.append(plan) }
            if !dismissed, choices.dismissed.contains(.vacant), tweaks[.oneVacant]?.isAsked != true { ask(oneVacant(tweaks[.oneVacant] ?? StandardTweak(), items, for: .newLights)) }
        }
        // Last, since it waits for every row that would change Vacant or its hours (F3.36, V6).
        func askVacantAtStart() {
            guard let owner = vacantOwner(items) else { return }
            // Not for the door on Vacant itself, which is a condition of its own there: either can come first (F3.37, K8).
            guard dismissed || !plans.contains(where: { $0.row != .vacantDoor && $0.mayChange(owner.id) }) else { return }
            if !dismissed, needsConverting(owner) {
                // Two rows never change it at once, so its move waits until that one is added or dismissed.
                guard !plans.contains(where: { $0.row == .vacantDoor }) else { return }
                // Its move to a scene is there only while this one is wanted.
                if !choices.dismissed.contains(.vacantAtStart) { plans.append(move(owner, items)) }
            } else { add(.vacantAtStart) { vacantAtStart($0, $1, owner) } }
        }
        // One that only senses motion never says that it's empty, so it has this one (F30, M7), and an interior one its
        // levels and limits beside it, with the move those need (F3.30, I7).
        if isMotionRoom {
            if !isInterior { plans = [] }
            // Where none turns its lights on yet, or it was deleted to start over (F3.35).
            if isInterior { add(.darkLights, motionLights) }
            add(.lightsLeftOn, lightsLeftOnLate)
            if isInterior { askTemplate() }
            return plans
        }
        // A shared room has these and no others (F3g, S5 to S8).
        if isShared {
            add(.splitLights, splitLights)
            // Both would change the same automation, and at dusk its lights are still mixed.
            let waits = !dismissed && plans.contains { $0.row == .splitLights }
            if !waits {
                add(.darkLights, darkLights)
                let byTV = dismissed ? StandardTweak() : tweaks[.goByTV] ?? StandardTweak()
                ask(goByTV(items, byTV, dismissed: dismissed) ?? goByTVInBedroom(items, byTV, dismissed: dismissed))
                askAccents()
                askNightLights()
            }
            add(.quietPurifier, quietPurifier)
            if isMatchDismissed == dismissed, let plan = matchHours(dismissed ? StandardTweak() : tweaks[.matchHours] ?? StandardTweak(), items) { plans.append(plan) }
            if !waits { add(.dusk, dusk) }
            askOneScene()
            plans += shadeRows(tweaks, dismissed: dismissed)
            addVacantRow()
            for on in [true, false] where dismissed || !plans.contains(where: { $0.isOccupied == on && $0.group != .time && !$0.row.isWhenOnly }) { plans += adds(on: on, dismissed: dismissed, tweaks, items, FanLook()) }
            if isInterior { askTemplate() }
            if !isOutside { addTypes(to: &plans, dismissed ? [:] : tweaks, items, dismissed: dismissed) }
            askVacantAtStart()
            return plans
        }
        // With a Good Morning scene the room does without an automation for it (F3b, R1).
        if morningScene == nil || tweaks[.goodMorning]?.isAsked == true { add(.goodMorning, goodMorning) }
        if let plan = startDay(dismissed ? StandardTweak() : tweaks[.startDay] ?? StandardTweak(), items), isDayDismissed == dismissed { plans.append(plan) }
        // As in a shared room, the others about the same automation wait for it (F3k, L8, L11), but for Go by the TV.
        add(.splitLights, splitLights)
        if dismissed || !plans.contains(where: { $0.row == .splitLights }) {
            add(.darkLights, darkLights)
            ask(lightLevel(dismissed ? StandardTweak() : tweaks[.lightLevel] ?? StandardTweak(), items, dismissed: dismissed))
            if let dark = darkOne(items) { ask(moveLights(dismissed ? StandardTweak() : tweaks[.moveLights(dark.id)] ?? StandardTweak(), into: dark, items, dismissed: dismissed)) }
            askAccents()
            askNightLights()
        }
        // Beside the split too, which may never be wanted. Either one takes the other away (F3.21, B4).
        ask(goByTVInBedroom(items, dismissed ? StandardTweak() : tweaks[.goByTV] ?? StandardTweak(), dismissed: dismissed))
        add(.quietPurifier, quietPurifier)
        plans += shadeRows(tweaks, dismissed: dismissed)
        ask(doorShut(dismissed ? StandardTweak() : tweaks[.doorShut] ?? StandardTweak(), items, dismissed: dismissed))
        ask(nightHumidifier(dismissed ? StandardTweak() : tweaks[.nightHumidifier] ?? StandardTweak(), items, dismissed: dismissed))
        addVacantRow()
        // One for each part at most: it waits while the row above may change the same automations.
        if dismissed || !plans.contains(where: { $0.group == .empty }) {
            ask(purifierAuto(dismissed ? StandardTweak() : tweaks[.purifierAuto] ?? StandardTweak(), items, dismissed: dismissed))
        }
        // A new device waits while the automation it would go into has a row of its own.
        for on in [true, false] where dismissed || !plans.contains(where: { $0.isOccupied == on && $0.row != .goodMorning && $0.row != .startDay && !$0.row.isWhenOnly }) {
            plans += adds(on: on, dismissed: dismissed, tweaks, items, FanLook())
        }
        askOneScene()
        askTemplate()
        // It takes levels and conditions from the ones that turn the lights on, so it waits while a row would change those (F3m, M1).
        // Not for Match the Template, which has the lights at dusk in its list too (F3.28, B9).
        let sources = dismissed ? [] : duskSources(items).all.map(\.id)
        if dismissed || !plans.contains(where: { plan in plan.row == .splitLights || plan.row != .matchTemplate && plan.changes.contains { sources.contains($0.id) } }) { add(.dusk, dusk) }
        if !isOutside { addTypes(to: &plans, dismissed ? [:] : tweaks, items, dismissed: dismissed) }
        // It waits for every row that would change Vacant (F3.37, K4).
        if let plan = vacantDoor(items, dismissed: dismissed), dismissed || !plans.contains(where: { other in plan.waits.contains(where: other.mayChange) }) { ask(plan) }
        askVacantAtStart()
        return plans
    }

    /// The first Home-made one whose actions this changes. Turning one off leaves them where they are.
    private func firstToMove(_ plan: StandardPlan, _ items: [Item]) -> Item? {
        plan.changes.lazy.filter { $0.kind != .turnOff }.compactMap { change in items.first { $0.id == change.id } }
            // Conditions can change without its actions, unless any save would move those (F3f, X5).
            .first { plan.row.isWhenOnly ? alwaysMoves.contains($0.id) : needsConverting($0) }
    }

    /// What the timeline calls it.
    func timelineName(_ item: Item) -> String { StandardKind.shownName(item.listed, in: room.name, known: choices.standard, isTimeline: true, isSplit: isSplit) }

    /// Whether everything it does is to a light, or to a fan, purifier or humidifier.
    private func does(_ draft: AutomationDraft, _ now: HomeAutomations.Automation, only isKind: (AutomationVocabulary.Target) -> Bool) -> Bool {
        !draft.steps.isEmpty && now.alsoSets.isEmpty && now.securing.isEmpty && !now.hasUnread
            && draft.steps.allSatisfy { vocabulary.target($0.channelID).map(isKind) ?? false }
    }

    /// The automations that start as someone comes in, or as the room empties, whatever else starts them.
    func begins(_ item: Item, _ on: Bool) -> Bool { item.now.allStarts.contains { isOccupied($0) == on } }

    /// The name one takes for its part of the day, unless it has that part already (T12).
    func rename(_ draft: inout AutomationDraft, _ item: Item, to kind: StandardKind, _ plan: inout StandardPlan) {
        plan.kinds[item.id] = kind
        let name = freeAutomationName(kind, besides: item.id)
        guard item.kind != kind, item.name != name else { return }
        draft.name = name
        plan.lines.append(.init(mark: .changes, text: String(localized: "Renames \(item.name) to \(name)")))
    }

    func freeAutomationName(_ kind: StandardKind, besides id: String? = nil, isSeveral: Bool = false) -> String {
        let name = (isMotionRoom ? kind.nameByMotion(in: room.name) : nil) ?? kind.name(in: room.name, isSeveral: isSeveral)
        let taken = home.automations.filter { $0.id != id }.map(\.name) + home.scenes.map(\.name)
        return SceneNames.candidates(exactly: name, taken: taken).first ?? name
    }

    /// What its scene is called here, before another one has that name.
    private func usualSceneName(_ kind: StandardKind, isSeveral: Bool = false) -> String? {
        (isMotionRoom ? kind.sceneNameByMotion(in: room.name) : nil) ?? kind.sceneName(in: room.name, isSeveral: isSeveral)
    }

    /// A new one for this part, with its actions in a scene named like the others (T12).
    func new(_ kind: StandardKind, _ start: AutomationDraft.Start, _ conditions: [AutomationDraft.Condition], _ steps: [AutomationDraft.Step],
                     _ plan: inout StandardPlan, isSeveral: Bool = false, share: SceneShare? = nil) {
        var draft = AutomationDraft(name: freeAutomationName(kind, isSeveral: isSeveral), start: start, conditions: conditions, steps: steps)
        draft.sceneName = usualSceneName(kind, isSeveral: isSeveral).map(freeSceneName)
        if let share { draft.sceneName = share.nameAfter }
        (plan.new, plan.share) = (draft, share)
        // The shades' can be at another time, so its line says when (F3.19, D5).
        let text: String = if kind == .closeShade { String(localized: "Adds \(draft.name), \(Self.shut(at: plan.time))") } else { String(localized: "Adds \(draft.name)") }
        plan.lines.append(.init(mark: .adds, text: text))
        if let share { plan.lines += [renameLine(share)].compactMap(\.self) } else if let scene = draft.sceneName {
            plan.lines.append(.init(mark: .adds, text: String(localized: "Adds the scene \(scene)")))
        }
    }

    func plan(_ row: StandardRow, _ group: RoomAutomation.Group, _ tweak: StandardTweak) -> StandardPlan {
        var plan = StandardPlan(row: row, group: group, roomID: room.id, roomName: room.name, tweak: tweak)
        plan.isBedrooms = true
        return plan
    }

    /// From wake-up to bedtime, or in a shared room from First to Last Occupied (F3g, S5).
    func day(_ items: [Item]) -> SuggestionHours? {
        if isShared || isMotionRoom { return ends(items).hours }
        return night.bedtime.map { SuggestionHours(from: wakeUp(items).time, to: $0.time) }
    }

    /// Where those are from.
    var dayNote: String {
        isShared ? String(localized: "The hours are from First to Last Occupied.") : String(localized: "The hours are from wake-up to bedtime.")
    }

    /// The hours of what happens when it's empty: any, where nobody sleeps (F3g, S5).
    func emptyHours(_ tweak: StandardTweak, _ items: [Item]) -> SuggestionHours? { tweak.hours ?? (isShared ? nil : day(items)) }
    func emptyNote(_ tweak: StandardTweak) -> [String] {
        tweak.hours != nil ? [] : [isShared ? String(localized: "It runs at any hour, since this room has no bedtime.") : dayNote]
    }

    /// "6 AM to 8 PM", or "at any hour".
    static func hoursText(_ hours: SuggestionHours?) -> String { hours.map { SuggestionText.hours($0) } ?? String(localized: "at any hour") }

    static func between(_ hours: SuggestionHours?) -> [AutomationDraft.Condition] { hours.map { [.between($0.from, $0.to)] } ?? [] }

    // MARK: Move to a Scene (T11)

    func move(_ item: Item, _ items: [Item]) -> StandardPlan {
        var plan = plan(.convert(item.id), item.listed.group, StandardTweak())
        plan.under = item.id
        var draft = item.draft
        let kind = part(of: item, items)
        if let kind {
            draft.sceneName = usualSceneName(kind).map(freeSceneName)
            rename(&draft, item, to: kind, &plan)
        } else {
            draft.sceneName = sceneName(item, items)
        }
        plan.changes = [.init(id: item.id, name: item.name, kind: .move, draft: draft)]
        plan.title = String(localized: "Move \(item.name) to a Scene")
        plan.say = [String(localized: "\(item.name) was made in the Home app. This app can change what it does only once its actions are in a scene.")]
        plan.basis = basis([item])
        return plan
    }

    /// The part of the day it does all of, for its names. Nil for one that's mixed, or when the part
    /// has one already.
    private func part(of item: Item, _ items: [Item]) -> StandardKind? {
        let kind: StandardKind? = switch isOccupied(item.draft.start) {
        case false?: .vacant
        case true? where does(item.draft, item.now, only: isAir): .occupied
        case true? where item.draft.conditions.contains(where: Self.isLight) && does(item.draft, item.now, only: { ($0.shownAs ?? $0.kind) == .light }): .darkLights
        default: nil
        }
        return kind.flatMap { kind in items.contains { $0.id != item.id && $0.kind == kind } ? nil : kind }
    }

    // MARK: Add Good Morning (T7)

    func goodMorning(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard mornings(items).isEmpty else { return nil }
        var plan = plan(.goodMorning, .time, tweak)
        plan.scenes = room.scenes.filter { scene in
            // Nor the one two automations share, which is theirs (F3o).
            scene.kind != .sleep && !home.automations.contains { $0.sceneID == scene.id } && home.scenes.contains { $0.id == scene.id } }.map { .init(id: $0.id, name: $0.name) }
        let purifiers = targets(.purifier).filter(\.hasMode), humidifiers = targets(.humidifier)
        plan.offersNewScene = !purifiers.isEmpty || !humidifiers.isEmpty
        // The one chosen for it comes first, then the one named for it (F3c, N1).
        if let own = morningScene, let index = plan.scenes.firstIndex(where: { $0.id == own.id }) { plan.scenes.insert(plan.scenes.remove(at: index), at: 0) }
        let named = plan.scenes.first { $0.id == morningScene?.id }
        guard named != nil || plan.offersNewScene else { return nil }
        plan.scene = switch tweak.scene {
        case .existing(let id)?: plan.scenes.first { $0.id == id } ?? named
        case .new? where plan.offersNewScene: nil
        default: named
        }

        // When (T5, T7).
        let wakeUp = wakeUp(items), recorded = Self.middle(of: firstLights)
        // When it's usually run comes before when the first light comes on (F3b, R4).
        let time = tweak.time ?? (wakeUp.source == .runs ? wakeUp.time : recorded ?? wakeUp.time)
        plan.time = time
        if time.minutes >= BedroomDay.noon { plan.problem = String(localized: "Choose a time before noon.") }
        if tweak.time == nil {
            plan.notes = [tweak.time == nil && wakeUp.source == .runs ? Self.usually(usualRuns)
                : recorded != nil ? String(localized: "\(SuggestionText.time(time)) is about when the first light comes on, over \(firstLights.count) recorded days.")
                : wakeUp.source == .shared ? String(localized: "\(SuggestionText.time(time)) is when most of the room’s automations start their day.")
                : String(localized: "Nothing says when the room wakes up, so \(SuggestionText.time(time)) is only a start.")]
        }

        let at = SuggestionText.time(time)
        plan.title = String(localized: "Add Good Morning")
        if let scene = plan.scene {
            let read = home.scenes.first { $0.id == scene.id }
            var draft = AutomationDraft(name: freeAutomationName(.goodMorning), start: .time(time), steps: read?.steps ?? [])
            draft.lockedScene = scene.name
            plan.new = draft
            plan.lines = [.init(mark: .adds, text: String(localized: "Adds \(draft.name)"))]
            plan.say = [String(localized: "At \(at) every day, the scene \(scene.name) runs. The scene itself stays as it is.")]
            // A lock or a door is always said.
            if let secured = read?.securing, !secured.isEmpty { plan.say.append(String(localized: "It also sets \(SuggestionText.list(secured.map(\.text))).")) }
        } else {
            var steps: [AutomationDraft.Step] = []
            for (target, isAuto) in purifiers.map({ ($0, true) }) + humidifiers.map({ ($0, false) }) {
                let isIncluded = tweak.lights[target.id] ?? true
                if isIncluded { steps.append(.init(channelID: target.id, on: isAuto, mode: isAuto ? .auto : nil)) }
                plan.lights.append(.init(id: target.id, name: target.name, isIncluded: isIncluded,
                                         text: isAuto ? String(localized: "\(target.name) to Auto") : String(localized: "\(target.name) off")))
            }
            new(.goodMorning, .time(time), [], steps, &plan)
            let auto = plan.lights.filter { light in light.isIncluded && purifiers.contains { $0.id == light.id } }.map(\.name)
            let off = plan.lights.filter { light in light.isIncluded && humidifiers.contains { $0.id == light.id } }.map(\.name)
            let does = [auto.isEmpty ? nil : auto.count == 1 ? String(localized: "\(Self.the(auto).inSentence) goes back to Auto") : String(localized: "\(Self.the(auto).inSentence) go back to Auto"),
                        off.isEmpty ? nil : off.count == 1 ? String(localized: "\(Self.the(off).inSentence) turns off") : String(localized: "\(Self.the(off).inSentence) turn off")].compactMap(\.self)
            plan.say = [does.isEmpty ? String(localized: "Choose what it does under Devices.") : String(localized: "At \(at) every day, \(does.joined(separator: String(localized: " and "))).")]
        }
        plan.basis = basis(items.filter { begins($0, true) || begins($0, false) })
        return plan
    }

    // MARK: Start the Day (F3b, R5)

    /// Starts this far from the usual time, in minutes, are worth moving; and it's asked again only
    /// once the usual time has moved as far.
    static let leastMove = 15

    private var isDayDismissed: Bool {
        guard let last = choices.dismissedDay, let usual = usualRuns else { return false }
        return abs(usual.time.minutes - last) < Self.leastMove
    }

    /// "Good Morning usually runs around 7:40 AM: 12 of the last 28 days had a run."
    static func usually(_ usual: BedroomMorning?) -> String {
        usual.map { String(localized: "It’s usually run around \(SuggestionText.time($0.time)), from \($0.days) of the last \(BedroomMorning.lookBack) days.") } ?? ""
    }

    func startDay(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard let usual = usualRuns, let scene = handScene(items) else { return nil }
        var plan = plan(.startDay, .time, tweak)
        let time = tweak.time ?? usual.time, at = SuggestionText.time(time)
        plan.time = time
        if time.minutes >= BedroomDay.noon { plan.problem = String(localized: "Choose a time before noon.") }

        // The ones for someone here, or no one, that start their day at another time.
        let late = items.filter { item in
            guard item.isInUse, begins(item, true) || begins(item, false), let hours = item.hours, hours.from.minutes < BedroomDay.noon else { return false }
            return abs(hours.from.minutes - usual.time.minutes) >= Self.leastMove
        }
        for item in late {
            guard let hours = item.hours else { continue }
            if let why = whyStays(item, hours, at: time) {
                plan.kept.append(.init(id: item.id, name: item.name, why: why))
                continue
            }
            let isIncluded = tweak.lights[item.id] ?? true, was = SuggestionText.time(hours.from)
            plan.lights.append(.init(id: item.id, name: item.name, isIncluded: isIncluded, text: String(localized: "\(item.name), now \(was)")))
            guard isIncluded, hours.from != time else { continue }
            var draft = item.draft
            draft.conditions = draft.conditions.map { if case .between(_, let end) = $0 { .between(time, end) } else { $0 } }
            plan.changes.append(.init(id: item.id, name: item.name, kind: .hours, draft: draft))
            plan.lines.append(.init(mark: .changes, text: String(localized: "\(item.name) starts at \(at), not \(was)")))
        }
        guard !plan.lights.isEmpty else { return nil }
        plan.title = String(localized: "Start the Day at \(at)")
        plan.say = [String(localized: "\(scene.name) usually runs around \(SuggestionText.time(usual.time)), from \(usual.days) of the last \(BedroomMorning.lookBack) days."),
                    plan.changes.isEmpty ? String(localized: "Choose which automations start then.")
                        : plan.changes.count == 1 ? String(localized: "\(plan.changes[0].name) starts then instead. When it ends stays as it is.")
                        : String(localized: "These automations start then instead. When they end stays as it is.")]
        plan.closed = plan.lines.count == 1 ? plan.lines[0].text : plan.lines.isEmpty ? nil : String(localized: "Moves the start of \(plan.lines.count) automations")
        plan.basis = basis(late)
        return plan
    }

    /// Why one's start isn't moved. `lock`: another than the usual one (F3.14).
    func whyStays(_ item: Item, _ hours: SuggestionHours, at time: TimeOfDay, lock: StandardLock? = nil) -> String? {
        switch lock ?? item.lock {
        case .fixed(let why): return String(localized: "Left as it is. \(why)")
        case .locked: return String(localized: "Locked, so it’s left as it is.")
        case .unlocked: break
        }
        if !item.now.isEnabled { return paused(item) }
        if item.draft.conditions.count(where: { if case .between = $0 { true } else { false } }) != 1 { return String(localized: "Left as it is, because it has more than one set of hours.") }
        // A save that would move its actions into a scene isn't only about its hours.
        if alwaysMoves.contains(item.id) { return String(localized: "Left as it is. It was made in the Home app, and changing its hours here would move its actions into a scene.") }
        // Past midnight and into the morning: starting before its end would leave only minutes of it.
        if hours.from.minutes > hours.to.minutes, time.minutes <= hours.to.minutes { return String(localized: "Left as it is, because it runs until \(SuggestionText.time(hours.to)) the next morning.") }
        if hours.from.minutes < hours.to.minutes, time.minutes >= hours.to.minutes { return String(localized: "Left as it is, because it ends at \(SuggestionText.time(hours.to)).") }
        return nil
    }

    /// A name with morning, wake or up in it, as whole words.
    static func saysMorning(_ name: String) -> Bool {
        !Set(["morning", "wake", "wakeup", "up"]).isDisjoint(with: name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// The middle one, to the nearest 5 minutes; nil for fewer days than `least`.
    static func middle(of mornings: [Int], least: Int = 3) -> TimeOfDay? {
        guard mornings.count >= least, !mornings.isEmpty else { return nil }
        let sorted = mornings.sorted(), half = sorted.count / 2
        let middle = sorted.count.isMultiple(of: 2) ? (sorted[half - 1] + sorted[half]) / 2 : sorted[half]
        let rounded = (middle + 2) / 5 * 5
        return TimeOfDay(hour: rounded / 60, minute: rounded % 60)
    }

    /// The devices of a kind the room shows.
    func targets(_ kind: Device.Kind) -> [AutomationVocabulary.Target] { vocabulary.targets.filter { !$0.hidden && ($0.shownAs ?? $0.kind) == kind } }

    /// It belongs to another device, and is out of the room's lights unless someone adds it (22).
    func isAnothersOwn(_ light: SuggestionLight) -> Bool {
        room.lights.contains { !$0.roomLightByDefault && $0.channels.contains { light.channelIDs.contains($0.id) } }
    }

    // MARK: Turn On Lights When Dark (T8)

    static let usualLux = 20.0

    func darkLights(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        // Never a night light, and a bedroom's secondary lights stay in the one they have (F3k, L3, L11).
        let secondary = isBedroom ? items.first { $0.kind == .secondaryLights && $0.isInUse }?.draft.steps.map(\.channelID) ?? [] : []
        // Nor a fan (F3.28, B4).
        let never = nightChannels.union(secondary).union(isBedroom ? fanChannels : []).union(removedLights), lights = self.lights.filter { never.isDisjoint(with: $0.channelIDs) }
        let channels = Set(lights.flatMap(\.channelIDs))
        // Those that go by sunset where the room can say how light it is (F3g, S6).
        let bySunset = goingBySunset(items, channels)
        guard !lacks(.mainLights) else { return nil }
        if let own = items.first(where: { $0.kind == .darkLights }) { return bySunset.contains(own.id) ? darkByLevel(own, tweak, items) : nil }
        // One of another name that's switched off is a choice too (F3.30, I8).
        guard !isMainResting(items) else { return nil }
        let resting = restingLights(items)
        guard !lights.isEmpty, let sensor = sensorID, !items.contains(where: { item in
            item.isInUse && begins(item, true) && item.draft.conditions.contains(where: Self.isDark) && !steps(item.draft, on: true, channels).isEmpty && !bySunset.contains(item.id)
        }) else { return nil }
        let source = source(for: .darkLights, sensor: sensor, channels, items)
        // One that has to stay as it is still turns them on.
        guard bySunset.isEmpty || source.items.contains(where: { bySunset.contains($0.id) }) else { return nil }
        var plan = plan(.darkLights, .someoneHere, tweak)
        // A light that belongs to another device, such as a humidifier's night light, comes along
        // when one of them turns it on (F3b, R9). The device itself stays.
        let own = source.items.flatMap(\.draft.steps).filter { $0.turnsOn == true && !channels.contains($0.channelID) && !never.contains($0.channelID) }.reduce(into: [AutomationVocabulary.Target]()) { found, step in
            guard let target = vocabulary.target(step.channelID), (target.shownAs ?? target.kind) == .light, !found.contains(where: { $0.id == target.id }) else { return }
            found.append(target)
        }

        // The lights, as those it takes them from set them.
        let taken = Dictionary(source.items.flatMap { steps($0.draft, on: true, channels.union(own.map(\.id))) }.map { ($0.channelID, Self.plain($0, on: true)) }, uniquingKeysWith: { first, _ in first })
        var added: [AutomationDraft.Step] = []
        for light in lights {
            var own = light.channelIDs.compactMap { taken[$0] }
            let isTaken = !own.isEmpty, isIncluded = tweak.lights[light.id] ?? isTaken
            // A humidifier's night light isn't one to turn on where nothing does (F3b, R9).
            if !isTaken, isAnothersOwn(light) || resting.contains(light.id) { continue }
            if !isTaken {
                own = [usual(light, on: true, tweak)]
                plan.defaults.insert(light.id)
            }
            if isIncluded { added += own }
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: own.compactMap(\.level).first.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on"),
                                     level: isTaken ? nil : own.compactMap(\.level).first))
        }
        for light in own {
            guard let step = taken[light.id] else { continue }
            let isIncluded = tweak.lights[light.id] ?? true
            if isIncluded { added.append(step) }
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: step.level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on")))
        }
        let included = (lights.map { (id: $0.id, name: $0.name, channelIDs: $0.channelIDs) } + own.map { (id: $0.id, name: $0.name, channelIDs: [$0.id]) })
            .filter { light in plan.lights.contains { $0.id == light.id && $0.isIncluded } }

        // Its hours: theirs, else the room's day. Any hour in a shared room without a TV where no light comes on as
        // someone comes in yet, so one does at night too (F3l, O4).
        let isAnyHour = isShared && !hasTV && source.items.isEmpty && !items.contains { item in
            item.isInUse && item.now.allStarts.contains { if case .presence(_, true, _) = $0 { true } else { false } } && !steps(item.draft, on: true, channels).isEmpty
        }
        // In a bedroom they end at bedtime, whatever the ones it takes them from do (F3.28, B18).
        let usesDay = source.items.isEmpty || isBedroom && source.hours == nil
        plan.hours = tweak.hours ?? (isAnyHour ? nil : usesDay ? day(items) : untilBedtime(source.hours))
        if tweak.hours == nil {
            plan.notes.append(isAnyHour ? String(localized: "It runs at any hour, so a light comes on at night too.") : usesDay ? dayNote
                : source.items.count == 1 ? String(localized: "The hours are the ones \(source.items[0].name) has now.")
                : String(localized: "The hours go from the earliest start to the latest end of \(SuggestionText.list(source.items.map(\.name)))."))
            if !usesDay, !isAnyHour { plan.notes += bedtimeNote(plan.hours, from: [source.hours]) }
        }

        // How dark: the room's light sensor, at the level something here goes by already.
        let light: AutomationDraft.Condition
        if let known = darkLevel(items) {
            let lux = tweak.lux ?? known.lux
            plan.lux = lux
            // "At or below" stays that while the level does (F3c, N10).
            light = .reading(sensorID: known.sensor, above: false, value: lux, orEqual: known.orEqual && lux == known.lux)
        } else {
            light = .dark(true)
        }
        new(.darkLights, .presence(sensorID: sensor, detected: true), Self.between(plan.hours) + [light] + source.holds, added, &plan)

        // What it takes them out of. One left with only air is the one for the air (T12).
        takeOut(included.map(\.channelIDs), of: source.items, items, &plan)
        plan.kept = source.kept
        plan.basis = basis(source.read)
        // Said while the row is closed too, since its + makes it right away (F3b, R8).
        let moved = included.filter { light in light.channelIDs.contains { taken[$0] != nil } }.map(\.name)
        if !moved.isEmpty, !plan.changes.isEmpty {
            let from = SuggestionText.list(plan.changes.map { change in items.first { $0.id == change.id }.map(timelineName) ?? change.name })
            plan.closed = moved.count > 2 ? String(localized: "Moves \(moved.count) lights out of \(from)") : String(localized: "Moves \(SuggestionText.list(moved)) out of \(from)")
        }

        if let lux = plan.lux, source.items.contains(where: { bySunset.contains($0.id) }) { plan.closed = Self.insteadOfSunset(lux) }

        plan.title = String(localized: "Turn On Lights When Dark")
        let names = included.map(\.name), who = Self.the(names), isOne = names.count == 1
        let dark = plan.lux.map { String(localized: "it’s darker than \($0.formatted(.number.precision(.fractionLength(0)))) lux") } ?? String(localized: "it’s after sunset")
        if names.isEmpty {
            plan.say = [String(localized: "This turns lights on when someone comes in and \(dark). Choose the lights under Devices.")]
        } else if plan.lux == nil, !tweak.isAfterSunset {
            plan.say = [String(localized: "This room has no light sensor. \(who) can come on after sunset instead: choose that first.")]
        } else {
            plan.say = [isOne ? String(localized: "\(who) comes on when someone comes in and \(dark).") : String(localized: "\(who) come on when someone comes in and \(dark).")]
        }
        if !source.items.isEmpty, !names.isEmpty {
            let left = plan.changes.filter { $0.kind != .turnOff }.map(\.name)
            plan.say.append((source.items.contains { bySunset.contains($0.id) } ? Self.bySunsetNow(isOne: isOne)
                : isOne ? String(localized: "Now it comes on in full daylight too.") : String(localized: "Now they come on in full daylight too."))
                + (left.isEmpty ? "" : " " + String(localized: "The rest of \(SuggestionText.list(left)) stays as it is.")))
        }
        return plan
    }

    /// These lights out of these automations, with what that does to each in words. One left with only
    /// air is the one for the air (T12).
    private func takeOut(_ lights: [[String]], of from: [Item], _ items: [Item], _ plan: inout StandardPlan) {
        var changes = takingOut(lights, on: true, of: from)
        for index in changes.indices {
            guard case .takeOut(let count) = changes[index].kind, let item = items.first(where: { $0.id == changes[index].id }) else {
                plan.lines.append(.init(mark: .removes, text: String(localized: "Turns off \(changes[index].name), which has nothing left to do")))
                continue
            }
            plan.lines.append(.init(mark: .removes, text: count == 1 ? String(localized: "Takes 1 light out of \(item.name)") : String(localized: "Takes \(count) lights out of \(item.name)")))
            guard does(changes[index].draft, item.now, only: isAir), !plan.kinds.values.contains(.occupied), !items.contains(where: { $0.id != item.id && $0.kind == .occupied }) else { continue }
            var draft = changes[index].draft
            rename(&draft, item, to: .occupied, &plan)
            changes[index].draft = draft
            changes[index].kind = .edit
        }
        plan.changes += changes
    }

    // MARK: Move a light into it (F3c, N12)

    /// The one that turns lights on when it's dark, where that's certain: nothing else has to hold, and
    /// it's one that can be changed. The room's own first, else the one with the most lights.
    func darkOne(_ items: [Item]) -> Item? {
        let channels = Set(lights.flatMap(\.channelIDs))
        return items.filter { item in
            item.isInUse && begins(item, true) && item.draft.conditions.contains(where: Self.isDark) && whyKept(item, for: .darkLights, channels) == nil
                && item.now.allStarts.count == 1 && !steps(item.draft, on: true, channels).isEmpty
        }.min { a, b in
            func rank(_ item: Item) -> (Int, Int, String, String) { (item.kind == .darkLights ? 0 : 1, -steps(item.draft, on: true, channels).count, item.name, item.id) }
            return rank(a) < rank(b)
        }
    }

    /// The lights another one turns on at any light level, into the one for the dark, each at the level
    /// it has there.
    func moveLights(_ tweak: StandardTweak, into dark: Item, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        func isLight(_ step: AutomationDraft.Step) -> Bool {
            lights.contains { $0.channelIDs.contains(step.channelID) } || vocabulary.target(step.channelID).map { ($0.shownAs ?? $0.kind) == .light } == true
        }
        // Never a night light, nor once they're split anything but a main one (F3k, L3, L11).
        guard !lacks(.mainLights) else { return nil }
        let night = (isBedroom ? nightChannels.union(fanChannels) : nightChannels).union(removedLights)
        // Another device's own light is an accent, unless someone says otherwise.
        let main: Set<String>? = hasSecondaryOne(items) || isBedroom && ownLights(items).isSplit ? Set(lights.filter { !isAnothersOwn($0) && role(of: $0, isAutomated: true).role == .main }.flatMap(\.channelIDs)).union(choices.lightRoles.filter { $0.value == .main }.keys) : nil
        func lit(_ item: Item) -> [AutomationDraft.Step] {
            item.draft.steps.filter { $0.turnsOn == true && isLight($0) && !night.contains($0.channelID) && main?.contains($0.channelID) != false }
        }
        let bright = items.filter { item in
            item.id != dark.id && item.kind != .secondaryLights && item.isInUse && begins(item, true) && !item.draft.conditions.contains(where: Self.isLight) && !lit(item).isEmpty
        }
        var plan = plan(.moveLights(dark.id), .someoneHere, tweak), from: [Item] = []
        for item in bright {
            if let why = whyNotMoved(item, lit(item), into: dark, with: from.flatMap(lit)) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } else { from.append(item) }
        }

        // Each light once: a lamp of two services is one, and a light that isn't among the room's own is
        // there by itself, such as a humidifier's.
        let taken = Dictionary(from.flatMap(lit).map { ($0.channelID, Self.plain($0, on: true)) }, uniquingKeysWith: { first, _ in first })
        var devices = lights.map { (id: $0.id, name: $0.name, channelIDs: $0.channelIDs.filter { taken[$0] != nil }) }.filter { !$0.channelIDs.isEmpty }
        for step in from.flatMap(lit) where !devices.contains(where: { $0.channelIDs.contains(step.channelID) }) {
            devices.append((id: step.channelID, name: vocabulary.target(step.channelID)?.name ?? "", channelIDs: [step.channelID]))
        }
        devices.removeAll { choices.leftAlone.contains(StandardAsk.dark.key($0.id)) != dismissed }
        guard !devices.isEmpty else { return nil }
        var moved: [(name: String, text: String, channelIDs: [String])] = []
        for device in devices {
            let level = device.channelIDs.compactMap { taken[$0]?.level }.first, isIncluded = tweak.lights[device.id] ?? true
            let text = level.map { String(localized: "\(device.name) at \($0)%") } ?? String(localized: "\(device.name) on")
            plan.lights.append(.init(id: device.id, name: device.name, isIncluded: isIncluded, text: text))
            if isIncluded { moved.append((device.name, text, device.channelIDs)) }
        }

        if !moved.isEmpty {
            // Before they're taken out, so nothing leaves an automation before the other has it.
            let new = moved.flatMap(\.channelIDs).filter { id in !dark.draft.steps.contains { $0.channelID == id } }.compactMap { taken[$0] }
            if !new.isEmpty {
                var draft = dark.draft
                draft.steps += new
                plan.changes = [.init(id: dark.id, name: dark.name, kind: .edit, draft: draft)]
                plan.lines = [.init(mark: .adds, text: String(localized: "Adds \(SuggestionText.list(moved.filter { light in new.contains { light.channelIDs.contains($0.channelID) } }.map(\.text))) to \(dark.name)"))]
            }
            takeOut(moved.map(\.channelIDs), of: from, items, &plan)
        }
        plan.basis = basis([dark] + bright)
        // The hours a light comes on now and won't any more: it takes on those of the other one.
        let left = Self.minutes(dark.hours)
        var fewer: [(hours: [SuggestionHours], names: [String])] = []
        for light in moved {
            let now = from.filter { lit($0).contains { light.channelIDs.contains($0.channelID) } }.reduce(into: Set<Int>()) { $0.formUnion(Self.minutes($1.hours)) }
            // Nor those of one that stays as it is and turns it on too.
            let still = bright.filter { item in !from.contains { $0.id == item.id } && item.now.isEnabled && lit(item).contains { light.channelIDs.contains($0.channelID) } }
                .reduce(into: left) { $0.formUnion(Self.minutes($1.hours)) }
            let hours = SuggestionHours.stretches(now.subtracting(still))
            guard !hours.isEmpty else { continue }
            if let index = fewer.firstIndex(where: { $0.hours == hours }) { fewer[index].names.append(light.name) } else { fewer.append((hours, [light.name])) }
        }
        func text(_ hours: [SuggestionHours]) -> String { SuggestionText.list(hours.map { SuggestionText.hours($0) }) }

        let names = moved.map(\.name), shown = names.isEmpty ? devices.map(\.name) : names
        let what = shown.count > 2 ? String(localized: "\(shown.count) Lights") : SuggestionText.list(shown), title = String(localized: "Turn On Lights When Dark")
        plan.title = String(localized: "Move \(what) to \(title)")
        let sources = SuggestionText.list(from.filter { item in plan.changes.contains { $0.id == item.id } }.map(timelineName))
        if !moved.isEmpty {
            // Said while the row is closed too, since its + makes it right away.
            let isAll = fewer.count == 1 && fewer[0].names.count == moved.count
            plan.closed = ([String(localized: "\(SuggestionText.list(moved.map(\.text))), out of \(sources)")] + fewer.map {
                isAll ? String(localized: "no longer \(text($0.hours))") : String(localized: "\(SuggestionText.list($0.names)) no longer \(text($0.hours))")
            }).joined(separator: ", ")
        }
        let who = Self.the(names), hours = SuggestionText.hours(dark.hours), isOne = names.count == 1
        plan.say = names.isEmpty ? [String(localized: "Choose the lights under Devices.")]
            : [isOne ? String(localized: "\(who) comes on when someone comes in and it’s dark, with the lights of \(dark.name). It keeps its brightness.")
                : String(localized: "\(who) come on when someone comes in and it’s dark, with the lights of \(dark.name). They keep their brightness."),
               isOne ? String(localized: "Now it comes on in full daylight too.") : String(localized: "Now they come on in full daylight too.")]
        plan.say += fewer.map { fewer in
            fewer.names.count == 1 ? String(localized: "\(Self.the(fewer.names)) no longer comes on from \(text(fewer.hours)).")
                : String(localized: "\(Self.the(fewer.names)) no longer come on from \(text(fewer.hours)).")
        }
        // With a break they're each stretch it runs, so that isn't said again below (F3.18).
        plan.notes = [String(localized: "The hours are the ones \(dark.name) has: \(SuggestionText.stretches(dark.draft.conditions) ?? hours).")]
        let divides = OnlyIf(dark.draft.conditions).gaps.map(\.condition)
        // What else has to hold there, which it didn't here (F3f, X13).
        let more = dark.draft.conditions.filter { condition in condition.isKept && !divides.contains(condition) && from.contains { !$0.draft.conditions.contains(condition) } }
        if !more.isEmpty { plan.notes.append(String(localized: "\(dark.name) runs only if \(SuggestionText.list(more.map(keptText))).")) }
        if from.contains(where: { startsFromMotion($0) != startsFromMotion(dark) }) { plan.notes.append(startNote(dark)) }
        return plan
    }

    /// Why a source keeps its lights: whatever moves may never come on at a time, from a sensor or in a
    /// way it didn't before. `others` are the lights that move already.
    private func whyNotMoved(_ item: Item, _ theirs: [AutomationDraft.Step], into dark: Item, with others: [AutomationDraft.Step]) -> String? {
        if let why = whyKept(item, for: .darkLights, Set(theirs.map(\.channelID))) { return why }
        guard item.now.allStarts.count == 1, case .presence(let mine, _, _) = item.draft.start, case .presence(let its, _, _) = dark.draft.start else {
            return String(localized: "Left as it is, because something else starts it.")
        }
        if !isSame(mine, its) { return String(localized: "Left as it is, because another sensor starts it.") }
        if !Self.minutes(dark.hours).isSubset(of: Self.minutes(item.hours)) {
            return String(localized: "Left as it is, because \(dark.name) also runs at other hours.")
        }
        // It would come on in a break, or with the door shut, when it doesn't now (F3f, X13).
        if !item.draft.conditions.filter(\.isKept).allSatisfy(dark.draft.conditions.contains) { return String(localized: "Left as it is, because its break or door is different.") }
        // Whatever the other one does with the light, turning it off included.
        return theirs.contains { step in (dark.draft.steps + others).contains { $0.channelID == step.channelID && $0 != step } }
            ? String(localized: "Left as it is, because it turns these lights on differently.") : nil
    }

    /// Any hour is the whole day.
    private static func minutes(_ hours: SuggestionHours?) -> Set<Int> { hours?.minutes ?? SuggestionHours.allDay }

    /// Which reading of the sensor one goes by, where the other goes by the other one (N11).
    private func startNote(_ item: Item) -> String {
        startsFromMotion(item) ? String(localized: "\(item.name) keeps its start: motion, not occupancy.") : String(localized: "\(item.name) keeps its start: occupancy, not motion.")
    }

    static func isDark(_ condition: AutomationDraft.Condition) -> Bool {
        switch condition {
        case .dark(let dark): dark
        case .reading(_, let above, _, _): !above
        case .between, .anyoneHome, .days, .outside, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: false
        }
    }

    /// The light sensor and level an automation here goes by already.
    func knownDark(_ items: [Item]) -> (sensor: String, lux: Double, orEqual: Bool)? {
        items.lazy.filter(\.isInUse).flatMap(\.draft.conditions).compactMap { condition in
            guard case .reading(let id, false, let value, let orEqual) = condition, vocabulary.sensor(id)?.kind == .lightLevel else { return nil }
            return (id, value, orEqual)
        }.first
    }

    /// That one, else the room's own light sensor at the usual level. Nil without a sensor.
    func darkLevel(_ items: [Item]) -> (sensor: String, lux: Double, orEqual: Bool)? {
        let known = knownDark(items) ?? vocabulary.readings.first { $0.kind == .lightLevel }.map { (sensor: $0.id, lux: Self.usualLux, orEqual: false) }
        // What was set in the template goes for every new one, whatever the ones there are go by (F3.38, E7).
        guard let known, let lux = edited(.mainLights, .lux) else { return known }
        return (known.sensor, Double(lux), false)
    }

    // MARK: Quiet the Purifier (T9)

    static let quietSpeed = 20

    func quietPurifier(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        let purifiers = targets(.purifier).filter { target in
            target.hasLevel && !items.contains { item in item.isInUse && begins(item, true) && item.draft.steps.contains { $0.channelID == target.id } }
        }
        guard !purifiers.isEmpty, !lacks(.purifiers), let sensor = sensorID else { return nil }
        var plan = plan(.quietPurifier, .someoneHere, tweak), steps: [AutomationDraft.Step] = []
        let speed = tweak.speed ?? templateSpeed
        plan.speed = speed
        for purifier in purifiers {
            // To the nearest speed it has, never off.
            let step = max(purifier.levelStep ?? 1, 1), level = Int(min(max((Double(speed) / step).rounded(), 1) * step, 100))
            let isIncluded = tweak.lights[purifier.id] ?? true
            if isIncluded { steps.append(.init(channelID: purifier.id, on: true, level: level, mode: purifier.hasMode ? .manual : nil)) }
            plan.lights.append(.init(id: purifier.id, name: purifier.name, isIncluded: isIncluded, text: String(localized: "\(purifier.name) at \(level)%")))
        }

        let able = airOnes(items)
        let when: SuggestionHours?
        if let item = able.first {
            when = item.hours
            if !steps.isEmpty {
                var draft = item.draft
                draft.steps += steps
                plan.lines.append(.init(mark: .adds, text: String(localized: "Adds \(SuggestionText.list(plan.lights.filter(\.isIncluded).map(\.text))) to \(item.name)")))
                if does(draft, item.now, only: isAir), !items.contains(where: { $0.id != item.id && $0.kind == .occupied }) { rename(&draft, item, to: .occupied, &plan) }
                plan.changes = [.init(id: item.id, name: item.name, kind: .edit, draft: draft)]
            }
            plan.basis = basis([item])
        } else {
            plan.hours = tweak.hours ?? day(items)
            when = plan.hours
            if tweak.hours == nil { plan.notes.append(dayNote) }
            new(.occupied, .presence(sensorID: sensor, detected: true), Self.between(plan.hours), steps, &plan)
        }
        let isOne = purifiers.count == 1, who = Self.the(purifiers.map(\.name))
        plan.title = isOne ? String(localized: "Quiet the Purifier") : String(localized: "Quiet the Purifiers")
        plan.closed = plan.lines.first?.text
        let level = plan.lights.first?.text.split(separator: " ").last.map(String.init) ?? "\(speed)%"
        plan.say = [isOne ? String(localized: "\(who) turns down to \(level) when someone comes in, \(SuggestionText.hours(when)), so it’s quieter.")
            : String(localized: "\(who) turn down when someone comes in, \(SuggestionText.hours(when)), so they’re quieter.")]
        return plan
    }

    /// Where the air goes: into the one for it, else the plain one that does the most. Not the secondary lights',
    /// which can be told to wait for the dark (F3g, N2).
    func airOnes(_ items: [Item]) -> [Item] {
        items.filter { item in
            item.kind != .secondaryLights &&
            item.isInUse && item.now.isEnabled && item.lock == .unlocked && isOccupied(item.draft.start) == true && item.now.limits.isEmpty && item.draft.turnOffAfterMinutes == nil
                // Never one that waits for a door: the air doesn't (F3f, X6).
                && item.draft.conditions.allSatisfy { $0.isHours || $0.isBreak }
        }.sorted { ($0.kind == .occupied ? 0 : 1, -$0.draft.steps.count, $0.name, $0.id) < ($1.kind == .occupied ? 0 : 1, -$1.draft.steps.count, $1.name, $1.id) }
    }

    /// The vacant ones this app can add to, the one that does the most first. The one whose scene Vacant at Day Start
    /// runs too stays the one (F3.36, V12).
    func vacantOnes(_ items: [Item], sensor: String) -> [Item] {
        items.filter { $0.isInUse && begins($0, false) && whyApart($0, sensor: sensor) == nil }
            .sorted { ($0.now.sharedWith == nil ? 1 : 0, -$0.draft.steps.count, $0.name, $0.id) < ($1.now.sharedWith == nil ? 1 : 0, -$1.draft.steps.count, $1.name, $1.id) }
    }

    // MARK: Use One Vacant, Add Vacant (T10)

    /// Why one that runs as the room empties can't be changed or joined with the others.
    private enum Apart {
        /// This app can't change it, with why as a sentence of its own.
        case fixed(String)
        case locked, paused, otherStart, otherConditions, turnOffAfter

        /// What follows "because", for one that nobody chose to leave alone (F3d, P3).
        var because: String? {
            switch self {
            case .fixed(let why): why.prefix(1).lowercased() + why.dropFirst()
            case .otherStart: String(localized: "something else starts it.")
            case .otherConditions: String(localized: "it has other conditions.")
            case .turnOffAfter: String(localized: "it has a Turn Off After.")
            case .locked, .paused: nil
            }
        }
    }

    private func apart(_ item: Item, sensor: String) -> Apart? {
        switch item.lock {
        case .fixed(let why): return .fixed(why)
        case .locked: return .locked
        case .unlocked: break
        }
        if !item.now.isEnabled { return .paused }
        guard case .presence(let start, false, _) = item.draft.start, isSame(start, sensor), item.now.allStarts.count == 1 else { return .otherStart }
        let isPlain = item.draft.conditions.allSatisfy { $0.isHours || $0.isKept }
        guard isPlain, item.draft.conditions.count(where: \.isHours) <= 1, item.now.limits.isEmpty else { return .otherConditions }
        return item.draft.turnOffAfterMinutes == nil ? nil : .turnOffAfter
    }

    private func whyApart(_ item: Item, sensor: String) -> String? {
        switch apart(item, sensor: sensor) {
        case .fixed(let why)?: String(localized: "Left as it is. \(why)")
        case .locked?: String(localized: "Locked, so it’s left as it is.")
        case .paused?: paused(item)
        case .otherStart?: String(localized: "Left as it is, because something else starts it.")
        case .otherConditions?: String(localized: "Left as it is, because it has other conditions.")
        case .turnOffAfter?: String(localized: "Left as it is, because it has a Turn Off After.")
        case nil: nil
        }
    }

    /// Why its actions can't go into another one.
    private func whyWhole(_ item: Item, into steps: [AutomationDraft.Step], of base: Item) -> String? {
        if !Self.keepsSame(item.draft.conditions, base.draft.conditions) { return String(localized: "Left as it is, because its break or door is different.") }
        if !item.now.alsoSets.isEmpty || !item.now.securing.isEmpty || item.now.hasUnread || item.draft.steps.contains(where: { $0.other != nil }) {
            return String(localized: "Left as it is, because it sets something this app can’t move.")
        }
        return item.draft.steps.contains { step in steps.contains { $0.channelID == step.channelID && $0 != step } }
            ? String(localized: "Left as it is, because it sets the same devices differently.") : nil
    }

    /// What the vacant row is there for: anything, or only the lights a scene or a hand leaves on, the ones
    /// that were dismissed or the ones that weren't (F3k, L5; F43, L4).
    enum VacantScope { case all, dismissedLights, newLights }

    func oneVacant(_ tweak: StandardTweak, _ items: [Item], for scope: VacantScope = .all) -> StandardPlan? {
        guard let sensor = sensorID, hasDay else { return nil }
        let all = items.filter { $0.isInUse && begins($0, false) }
        var plan = plan(.oneVacant, .empty, tweak)
        let able = vacantOnes(items, sensor: sensor)
        for item in all { if let why = whyApart(item, sensor: sensor) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } }
        // One that's locked, paused or can't be read does this, so there's no second one beside it.
        guard let base = able.first else { return all.isEmpty && scope == .all ? addVacant(plan, sensor, items) : nil }

        // The others go into the one that does the most, whole or not at all.
        var steps = base.draft.steps, joined: [Item] = [], count = 0, alike = 1
        for item in scope == .newLights ? [] : able.dropFirst() {
            if let why = whyWhole(item, into: steps, of: base) {
                plan.kept.append(.init(id: item.id, name: item.name, why: why))
                continue
            }
            alike += 1
            let news = item.draft.steps.filter { step in !steps.contains { $0.channelID == step.channelID } }
            var isWhole = true
            for step in news {
                let name = vocabulary.target(step.channelID)?.name ?? AutomationText.step(step, vocabulary), isIncluded = tweak.lights[step.channelID] ?? true
                plan.lights.append(.init(id: step.channelID, name: name, isIncluded: isIncluded, text: AutomationText.step(step, vocabulary)))
                if isIncluded { steps.append(step) } else { isWhole = false }
                count += isIncluded ? 1 : 0
            }
            // With something of it left out, it goes on doing that itself.
            if isWhole { joined.append(item) } else { plan.kept.append(.init(id: item.id, name: item.name, why: String(localized: "It stays on, for what’s left out."))) }
        }

        // What an automation turns on as someone comes in, a scene does, or a hand, and nothing turns off.
        let covered = Set(steps.map(\.channelID)).union(plan.lights.map(\.id)).union(all.flatMap(\.draft.steps).map(\.channelID))
        let turned = whenEmpty(items).filter { !covered.contains($0.step.channelID) }, byHand = lightsLeftOn(base.draft.conditions, orAt: .some(emptyHours(StandardTweak(), items)), items)
        let more = (turned + leftByHand(byHand, besides: covered.union(turned.map(\.step.channelID)))).filter { scope != .newLights || $0.isLight }
        let asked = more.filter { !isLeftAlone($0) }, isDismissed = choices.dismissed.contains(.vacant)
        // In a bedroom every other light and fan goes off too, whatever turns it on (F3.28, B14). Once the row was
        // dismissed those are part of it, not new.
        let isLate = pastBedtime(base.hours) != nil && tweak.hours == nil && asked.isEmpty && alike == 1
        let others = scope == .newLights || !isBedroom ? [] : rest(besides: covered.union(more.map(\.step.channelID)).union(isLate ? nightChannels : [])), isRestAsked = others.contains { !isLeftAlone($0.id) }
        switch scope {
        case .all: guard alike > 1 || !asked.isEmpty || isRestAsked || isDismissed && (more.contains(where: \.isLight) || !others.isEmpty) else { return nil }
        case .dismissedLights: guard more.contains(where: { $0.isLight && isLeftAlone($0) }) || others.contains(where: { isLeftAlone($0.id) }) else { return nil }
        case .newLights: guard !asked.isEmpty else { return nil }
        }
        // Then a dismissal is about those lights, not the row (F3k, L5).
        plan.isAboutLights = scope != .all || !isDismissed && alike == 1 && asked.allSatisfy(\.isLight)
        // Only those left on by hand say so (F43, L2).
        let asks = scope == .dismissedLights ? more.filter { $0.isLight && isLeftAlone($0) } : asked
        let isByHand = plan.isAboutLights && !asks.isEmpty && asks.allSatisfy(\.isLeftOn) && !others.contains { isLeftAlone($0.id) == (scope == .dismissedLights) }
        // A trip that says so is one in the hours there are, so those stay (F43, L1), as they do for a light that's only added.
        // Later ones stay too where only the other lights and fans are added, without the night lights (F3.28, B14).
        let keepsHours = plan.isAboutLights && tweak.hours == nil
            && (isBedroom && asks.isEmpty || (isByHand || isBedroom && asks.allSatisfy(\.isLeftOn)) && pastBedtime(base.hours) == nil)
        plan.hours = keepsHours ? base.hours : emptyHours(tweak, items)
        plan.problem = keepsHours ? nil : pastBedtime(plan.hours)
        count += include(more, tweak, &steps, &plan)
        if scope != .newLights { offerRest(items, besides: covered.union(more.map(\.step.channelID)), tweak, &steps, &plan, &count) }

        var draft = base.draft
        draft.steps = steps
        // Its break and door stay (F3f, X13).
        draft.conditions = Self.between(plan.hours) + draft.conditions.filter { !$0.isHours }
        if count > 0 { plan.lines.append(.init(mark: .adds, text: count == 1 ? String(localized: "Adds 1 device to \(base.name)") : String(localized: "Adds \(count) devices to \(base.name)"))) }
        if count > 0 || !joined.isEmpty {
            if plan.hours != base.hours {
                plan.lines.append(.init(mark: .changes, text: String(localized: "\(base.name) runs \(Self.hoursText(plan.hours)), not \(Self.hoursText(base.hours))")))
            }
            rename(&draft, base, to: .vacant, &plan)
            plan.changes = [.init(id: base.id, name: base.name, kind: .edit, draft: draft)]
                + joined.map { .init(id: $0.id, name: $0.name, kind: .turnOff, draft: $0.draft, isOn: false) }
            plan.lines += joined.map { .init(mark: .removes, text: String(localized: "Turns off \($0.name)")) }
        }
        plan.basis = basis(all)
        // What stops running is said first, then what's added (F3b, R8).
        let stopped = plan.lines.filter { $0.mark == .removes }
        plan.closed = stopped.count > 1 ? String(localized: "Turns off \(stopped.count) other automations") : stopped.first?.text ?? (count > 0 ? closed(plan, into: base, isNamed: isByHand) : plan.lines.first?.text)
        if isByHand { plan.leftOn = LightLeftOn.text(byHand.filter { light in plan.lights.contains { $0.id == light.id && $0.isLeftOn && $0.isIncluded } }) }

        let hours = Self.hoursText(plan.hours), does = Self.does(plan)
        plan.title = if alike > 1 { String(localized: "Use One Vacant") } else if !isByHand { String(localized: "Add to Vacant") } else {
            asks.count == 1 ? String(localized: "Add \(asks[0].name) to Vacant") : String(localized: "Add \(asks.count) Lights to Vacant")
        }
        plan.say = [does == nil ? String(localized: "\(base.name) does everything when the room is empty, \(hours).")
            : String(localized: "\(base.name) also \(does ?? "") when the room is empty, \(hours).")]
        if !joined.isEmpty {
            let names = SuggestionText.list(joined.map(\.name))
            plan.say.append(joined.count == 1 ? String(localized: "\(names) does part of that now, \(Self.hoursText(joined[0].hours)). It’s turned off, not deleted.")
                : String(localized: "\(names) do parts of that now. They’re turned off, not deleted."))
        }
        explainScenes(items, &plan)
        explainHand(byHand, &plan, isFirst: isByHand)
        if !keepsHours { plan.notes += emptyNote(tweak) }
        if joined.contains(where: { startsFromMotion($0) != startsFromMotion(base) }) { plan.notes.append(startNote(base)) }
        return plan
    }

    private func addVacant(_ start: StandardPlan, _ sensor: String, _ items: [Item]) -> StandardPlan? {
        var plan = start, steps: [AutomationDraft.Step] = [], count = 0
        let turned = whenEmpty(items), byHand = lightsLeftOn(Self.between(emptyHours(StandardTweak(), items)), items)
        let found = turned + leftByHand(byHand, besides: Set(turned.map(\.step.channelID)))
        plan.hours = emptyHours(plan.tweak, items)
        plan.problem = pastBedtime(plan.hours)
        _ = include(found, plan.tweak, &steps, &plan)
        offerRest(items, besides: Set(found.map(\.step.channelID)), plan.tweak, &steps, &plan, &count, lightsIncluded: leftOn(items.filter { $0.kind != .dusk }).isEmpty)
        guard !plan.lights.isEmpty else { return nil }
        plan.notes = emptyNote(plan.tweak)
        new(.vacant, .presence(sensorID: sensor, detected: false), Self.between(plan.hours), steps, &plan)
        plan.basis = basis(items.filter { begins($0, true) })
        plan.title = String(localized: "Add Vacant")
        let does = Self.does(plan)
        plan.say = [does == nil ? String(localized: "This gives the room one automation for when it’s empty. Choose what it does under Devices.")
            : String(localized: "When the room is empty, \(Self.hoursText(plan.hours)), it \(does ?? "").")]
        explainScenes(items, &plan)
        explainHand(byHand, &plan)
        return plan
    }

    /// "Turns off the Fan Light, in Everything", a count from three devices on, and its hours when
    /// they change, since its + makes it right away (F3g, S10). Where the title
    /// names the light, only its hours (F43, L2).
    private func closed(_ plan: StandardPlan, into base: Item, isNamed: Bool) -> String? {
        let included = plan.lights.filter(\.isIncluded), off = included.filter { $0.text == "\($0.name) off" }
        guard !included.isEmpty else { return nil }
        let isLights = included.allSatisfy { light in
            lights.contains { $0.id == light.id || $0.channelIDs.contains(light.id) } || vocabulary.target(light.id).map { ($0.shownAs ?? $0.kind) == .light } == true
        }
        let what = if included.count > 2 {
            off.count == included.count ? (isLights ? String(localized: "Turns off \(included.count) lights") : String(localized: "Turns off \(included.count) devices"))
                : String(localized: "Sets \(included.count) devices")
        } else {
            Self.does(plan).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        }
        let first = String(localized: "\(what), in \(timelineName(base))")
        guard plan.hours != base.hours else { return isNamed ? nil : first }
        let hours = plan.hours.map { String(localized: "Now runs \(SuggestionText.hours($0))") } ?? String(localized: "Now runs at any hour")
        return isNamed ? hours : first + ". " + hours
    }

    /// "turns off the Floor Lamp and sets Purifier in Auto", for what's included; nil for nothing.
    private static func does(_ plan: StandardPlan) -> String? {
        let included = plan.lights.filter(\.isIncluded), off = included.filter { $0.text == "\($0.name) off" }, sets = included.filter { $0.text != "\($0.name) off" }
        let parts = [off.isEmpty ? nil : String(localized: "turns off \(the(off.map(\.name)).inSentence)"),
                     sets.isEmpty ? nil : String(localized: "sets \(SuggestionText.list(sets.map(\.text)))")].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: String(localized: " and "))
    }

    private struct Left {
        var name: String
        var step: AutomationDraft.Step
        var isAir = false
        /// The bedtime or the morning scene turns it on (F3k, L4, L5).
        var isFromScene = false
        /// It's left on by hand (F43, L1).
        var isLeftOn = false
        /// Dismissed by itself, not with the row.
        var isLight: Bool { isFromScene || isLeftOn }
    }

    /// Off for the lights and fans an automation turns on as someone comes in, or the one at dusk does (F3m), and Auto for a purifier
    /// it turns down.
    private func leftOn(_ items: [Item]) -> [Left] {
        var found: [Left] = []
        for step in items.filter({ $0.isInUse && $0.draft.turnOffAfterMinutes == nil && (begins($0, true) || $0.kind == .dusk) }).flatMap(\.draft.steps) where !found.contains(where: { $0.step.channelID == step.channelID }) {
            guard let target = vocabulary.target(step.channelID) else { continue }
            switch target.shownAs ?? target.kind {
            // Not one whose rule was removed, or that the template has go on then (F3.38, E9).
            case .light where lacks(.lightsOff): break
            case .fan where !turnsFansOff: break
            case .purifier where lacks(.purifiersAuto) || turnsPurifiersOff: break
            case .light, .fan: if step.turnsOn == true { found.append(Left(name: target.name, step: .init(channelID: target.id, on: false))) }
            case .purifier: if step.on != false, step.level != nil, target.hasMode { found.append(Left(name: target.name, step: .init(channelID: target.id, on: true, mode: .auto), isAir: true)) }
            default: break
            }
        }
        return found
    }

    /// The lights the bedtime or the morning scene turns on, a night light too (F3k, L4, L5). Only where
    /// there's a morning to turn them off in: a room without a bedtime runs its vacant one at night as well.
    private func leftByScenes(_ items: [Item], besides: [Left]) -> [Left] {
        guard isBedroom, !lacks(.lightsOff) else { return [] }
        let on = atBedtime.union(inTheMorning(items)).subtracting(besides.map(\.step.channelID))
        return vocabulary.targets.filter { on.contains($0.id) && ($0.shownAs ?? $0.kind) == .light }
            .map { Left(name: $0.name, step: .init(channelID: $0.id, on: false), isFromScene: true) }
    }

    /// The lights a hand leaves on, but for those something above is about.
    private func leftByHand(_ found: [LightLeftOn], besides: Set<String>) -> [Left] {
        lacks(.lightsOff) ? [] : found.filter { light in besides.isDisjoint(with: (lights.first { $0.id == light.id }?.channelIDs ?? []) + [light.id]) }
            .map { Left(name: $0.name, step: .init(channelID: $0.id, on: false), isLeftOn: true) }
    }

    /// "The Table Lamp was left on 4 times in the last week, 2 h 10 min in all."
    private func explainHand(_ found: [LightLeftOn], _ plan: inout StandardPlan, isFirst: Bool = false) {
        let shown = found.filter { light in plan.lights.contains { $0.id == light.id && $0.isLeftOn && $0.isIncluded } }
        if !shown.isEmpty { plan.say.insert(LightLeftOn.say(shown), at: isFirst ? 0 : plan.say.count) }
    }

    /// Why those are there, and whether the morning scene could do it (F3k, L4, L6).
    private func explainScenes(_ items: [Item], _ plan: inout StandardPlan) {
        let shown = plan.lights.filter { $0.isFromScene && $0.isIncluded }
        plan.say += whyLeftOn(shown.map { ($0.id, $0.name) }, items)
        let night = nightLights.filter { light in plan.lights.contains { light.channelIDs.contains($0.id) } }
        plan.morning = morningNote(night)
    }

    /// That, every other purifier with Auto on Auto (F3c, N14), and off for a humidifier that something
    /// here turns on, bedtime included (F3d, P5).
    private func whenEmpty(_ items: [Item]) -> [Left] {
        let coming = leftOn(items), found = coming + leftByScenes(items, besides: coming)
        // Off by the template, each one goes off, with an Auto or without (F3.38).
        let isOff = turnsPurifiersOff
        return found + (lacks(.purifiersAuto) ? [] : targets(.purifier)).filter { target in (isOff || target.hasMode) && !found.contains { $0.step.channelID == target.id } }
            .map { Left(name: $0.name, step: isOff ? .init(channelID: $0.id, on: false) : .init(channelID: $0.id, on: true, mode: .auto), isAir: true) }
            + (turnsHumidifiersOff ? targets(.humidifier) : []).filter { target in
                runsAtBedtime(target.id) || items.contains { $0.isInUse && $0.draft.turnOffAfterMinutes == nil && !steps($0.draft, on: true, [target.id]).isEmpty }
            }.map { Left(name: $0.name, step: .init(channelID: $0.id, on: false), isAir: true) }
    }

    /// A purifier or humidifier that was left out before isn't asked about again, nor a light that a scene or a hand leaves on.
    private func isLeftAlone(_ left: Left) -> Bool { (left.isAir || left.isLight) && isLeftAlone(left.step.channelID) }
    private func isLeftAlone(_ device: String) -> Bool { choices.leftAlone.contains(StandardAsk.vacant.key(device)) }

    // MARK: Set the Purifier to Auto (F3c, N15)

    /// One that a vacant automation sets to a speed goes on Auto instead. One without Auto is left alone.
    func purifierAuto(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        guard !lacks(.purifiersAuto), !turnsPurifiersOff, let sensor = sensorID else { return nil }
        let purifiers = targets(.purifier).filter { $0.hasMode && choices.leftAlone.contains(StandardAsk.auto.key($0.id)) == dismissed }
        let all = items.filter { item in item.isInUse && begins(item, false) && purifiers.contains { speed($0, in: item) != nil } }
        var plan = plan(.purifierAuto, .empty, tweak), able: [Item] = []
        for item in all {
            if let why = whyApart(item, sensor: sensor) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } else { able.append(item) }
        }
        let found = purifiers.compactMap { purifier -> (target: AutomationVocabulary.Target, speeds: [Int])? in
            let speeds = able.compactMap { speed(purifier, in: $0) }
            return speeds.isEmpty ? nil : (purifier, speeds.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
        }
        guard !found.isEmpty else { return nil }
        var included: Set<String> = []
        for (target, speeds) in found {
            let isIncluded = tweak.lights[target.id] ?? true, now = SuggestionText.list(speeds.map { "\($0)%" })
            plan.lights.append(.init(id: target.id, name: target.name, isIncluded: isIncluded, text: String(localized: "\(target.name) to Auto, now \(now)")))
            if isIncluded { included.insert(target.id) }
        }
        for item in able {
            var draft = item.draft
            for (target, _) in found where included.contains(target.id) {
                guard let was = speed(target, in: item), let index = draft.steps.firstIndex(where: { $0.channelID == target.id }) else { continue }
                // Whatever else it sets there, such as a child lock, stays (F3d, P1, P2).
                draft.steps[index] = .init(channelID: target.id, on: true, other: draft.steps[index].other, mode: .auto)
                plan.lines.append(.init(mark: .changes, text: String(localized: "\(item.name) sets \(target.name) to Auto, not \(was)%")))
            }
            if draft != item.draft { plan.changes.append(.init(id: item.id, name: item.name, kind: .edit, draft: draft)) }
        }
        plan.basis = basis(all)
        let shown = plan.lights.contains(where: \.isIncluded) ? plan.lights.filter(\.isIncluded) : plan.lights, who = Self.the(shown.map(\.name))
        plan.title = String(localized: "Set \(who.inSentence) to Auto")
        let speeds = found.filter { purifier in shown.contains { $0.id == purifier.target.id } }.flatMap(\.speeds).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
        let now = SuggestionText.list(speeds.map { "\($0)%" }), by = SuggestionText.list((plan.changes.isEmpty ? able : able.filter { item in plan.changes.contains { $0.id == item.id } }).map(timelineName))
        plan.closed = String(localized: "Now \(now), in \(by)")
        plan.say = [shown.count == 1 ? String(localized: "\(who) stays at \(now) while the room is empty. On Auto it runs as much as the air needs.")
            : String(localized: "\(who) stay at \(now) while the room is empty. On Auto they run as much as the air needs.")]
        return plan
    }

    /// A purifier's speed there, while it isn't on Auto.
    private func speed(_ purifier: AutomationVocabulary.Target, in item: Item) -> Int? {
        item.draft.steps.first { $0.channelID == purifier.id && $0.on != false && $0.mode != .auto }?.level
    }

    // MARK: Why there's no Auto (F3d, P3)

    /// For each vacant automation that keeps a purifier at a speed and that this app can't change, why,
    /// by its ID. `plans`: the rows there are, which say it themselves.
    func whyNotAuto(_ plans: [StandardPlan]) -> [String: String] {
        // Nor is it offered where the sensor never detects anyone (F46).
        guard isBedroom, !isSilent, !lacks(.purifiersAuto), !turnsPurifiersOff, let sensor = sensorID else { return [:] }
        let items = items, all = targets(.purifier).filter(\.hasMode), asked = all.filter { !choices.leftAlone.contains(StandardAsk.auto.key($0.id)) }
        return items.reduce(into: [:]) { lines, item in
            let set = asked.filter { speed($0, in: item) != nil }
            guard !set.isEmpty, item.now.isEnabled, choices.locks[item.id] != true, isVacant(item, items),
                  !plans.contains(where: { plan in
                      plan.row == .convert(item.id) || plan.under == item.id && plan.row != .vacantAtStart && plan.row != .vacantDoor || plan.row != .vacantDoor && (plan.changes.contains { $0.id == item.id } || plan.kept.contains { $0.id == item.id })
                  }), let because = apart(item, sensor: sensor)?.because else { return }
            let who = all.count == 1 ? String(localized: "the purifier") : SuggestionText.list(set.map(\.name))
            lines[item.id] = String(localized: "Can’t set \(who) to Auto here, because \(because)")
        }
    }

    /// Whether it runs as the room empties. One whose start can't be seen or read counts by what it's
    /// called here, or, when nothing says what it's for, by being the only one that does a vacant one's work.
    private func isVacant(_ item: Item, _ items: [Item]) -> Bool {
        if begins(item, false) { return true }
        guard [AutomationMapping.unreadableStart, AutomationMapping.unseenStart].contains(where: { item.draft.start == .unknown($0) }),
              item.now.allStarts.allSatisfy({ if case .unknown = $0 { true } else { false } }) else { return false }
        if let kind = choices.standard[item.id] { return !kind.isOccupied && kind != .goodMorning && kind != .vacantAtStart }
        // The room's own name says nothing about when it runs.
        let words = Set([item.name, item.draft.sceneName, item.draft.lockedScene].compactMap(\.self).flatMap { $0.replacing(room.name, with: " ").lowercased().split { !$0.isLetter }.map(String.init) })
        guard words.isDisjoint(with: ["not", "occupied", "morning", "wake", "up", "night", "goodnight", "bed", "bedtime", "sleep", "nap", "evening"]) else { return false }
        if !words.isDisjoint(with: ["vacant", "empty", "unoccupied"]) { return true }
        guard item.now.otherStarts.isEmpty, !runsBedtimeScene(item) else { return false }
        let purifiers = targets(.purifier), channels = Set(lights.flatMap(\.channelIDs))
        func isLikely(_ item: Item) -> Bool {
            purifiers.contains { speed($0, in: item) != nil } && !steps(item.draft, on: false, channels).isEmpty && steps(item.draft, on: true, channels).isEmpty
        }
        // With one that's known to be the vacant one, this is something else.
        return !items.contains { $0.isInUse && begins($0, false) } && isLikely(item) && items.count { $0.isInUse && isLikely($0) } == 1
    }

    // MARK: Run the Humidifier Only at Night (F3d, P4)

    var bedtimeScenes: [RoomScene] { (room.scenes + room.automationScenes).filter { UsageID.scene($0.name) == bedtimeKey } }

    private func runsBedtimeScene(_ item: Item) -> Bool { bedtimeScenes.contains { RoomNight.runs(item.now, $0, in: home) } }

    /// Whether the room's bedtime automation, or its tagged bedtime scene, turns this on.
    private func runsAtBedtime(_ channel: String) -> Bool { atBedtime.contains(channel) }

    /// One that bedtime turns on, out of the automations that turn it on as someone comes in by day.
    func nightHumidifier(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        // Nor where the template turns them on by day (F3.38, E8).
        guard !lacks(.nightHumidifier), !gains(.humidifiersOn), let day = day(items), day.isValid else { return nil }
        let humidifiers = targets(.humidifier).filter { choices.leftAlone.contains(StandardAsk.night.key($0.id)) == dismissed && runsAtBedtime($0.id) }
        let channels = Set(humidifiers.map(\.id)), daytime = day.minutes
        // One that also runs at night may be what keeps it on then.
        let all = items.filter { item in
            item.isInUse && begins(item, true) && item.hours.map { $0.minutes.isSubset(of: daytime) } == true && !steps(item.draft, on: true, channels).isEmpty
        }
        var plan = plan(.nightHumidifier, .someoneHere, tweak), able: [Item] = []
        for item in all {
            if let why = whyStays(item, channels) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } else { able.append(item) }
        }
        let found = humidifiers.filter { target in able.contains { !steps($0.draft, on: true, [target.id]).isEmpty } }
        guard !found.isEmpty else { return nil }
        for target in found {
            plan.lights.append(.init(id: target.id, name: target.name, isIncluded: tweak.lights[target.id] ?? true, text: String(localized: "\(target.name) only at night")))
        }
        let included = plan.lights.filter(\.isIncluded), shown = included.isEmpty ? plan.lights : included, isOne = shown.count == 1
        plan.changes = takingOut(included.map { [$0.id] }, on: true, of: able)
        plan.lines = plan.changes.map { change in
            if change.kind == .turnOff { return .init(mark: .removes, text: String(localized: "Turns off \(change.name), which has nothing left to do")) }
            let out = included.filter { light in able.contains { $0.id == change.id && !steps($0.draft, on: true, [light.id]).isEmpty } }
            return .init(mark: .removes, text: String(localized: "Takes \(Self.the(out.map(\.name)).inSentence) out of \(change.name)"))
        }
        plan.basis = basis(all + items.filter(runsBedtime))
        plan.title = isOne && targets(.humidifier).count == 1 ? String(localized: "Run the Humidifier Only at Night") : String(localized: "Run \(Self.the(shown.map(\.name)).inSentence) Only at Night")
        // Said while the row is closed too, since its + makes it right away.
        plan.closed = plan.lines.count == 1 ? plan.lines[0].text : plan.lines.isEmpty ? nil : String(localized: "Changes \(SuggestionText.list(plan.changes.map(\.name)))")
        let who = Self.the(shown.map(\.name))
        plan.say = [isOne ? String(localized: "\(who) no longer comes on by day when someone comes in. Bedtime still turns it on.")
            : String(localized: "\(who) no longer come on by day when someone comes in. Bedtime still turns them on.")]
        return plan
    }

    /// Why one keeps its humidifier.
    func whyStays(_ item: Item, _ channels: Set<String>) -> String? {
        switch item.lock {
        case .fixed(let why): return String(localized: "Left as it is. \(why)")
        case .locked: return String(localized: "Locked, so it’s left as it is.")
        case .unlocked: break
        }
        if !item.now.isEnabled { return paused(item) }
        // Undo couldn't put that back.
        return steps(item.draft, on: true, channels).contains { $0.other != nil } ? String(localized: "Left as it is, because it sets something this app can’t move.") : nil
    }

    private func include(_ found: [Left], _ tweak: StandardTweak, _ steps: inout [AutomationDraft.Step], _ plan: inout StandardPlan) -> Int {
        var count = 0
        for left in found {
            let isIncluded = tweak.lights[left.step.channelID] ?? !isLeftAlone(left)
            plan.lights.append(.init(id: left.step.channelID, name: left.name, isIncluded: isIncluded, text: AutomationText.step(left.step, vocabulary), isLeftOn: left.isLeftOn, isAir: left.isAir, isFromScene: left.isFromScene))
            guard isIncluded else { continue }
            steps.append(left.step)
            count += 1
        }
        return count
    }

    /// The room's other lights and fans.
    private func rest(besides: Set<String>) -> [(id: String, name: String, channels: [String], isLight: Bool)] {
        ((lacks(.lightsOff) ? [] : lights).map { (id: $0.id, name: $0.name, channels: $0.channelIDs, isLight: true) } + (turnsFansOff ? fans : []).map { (id: $0.id, name: $0.name, channels: $0.services, isLight: false) })
            .filter { besides.isDisjoint(with: $0.channels) }
    }

    /// Those, left out until they're picked. A bedroom's are in from the start, but for a night light in one that
    /// runs after bedtime (F3.28, B14).
    private func offerRest(_ items: [Item], besides: Set<String>, _ tweak: StandardTweak, _ steps: inout [AutomationDraft.Step], _ plan: inout StandardPlan,
                           _ count: inout Int, lightsIncluded: Bool = false) {
        let night = isBedroom && pastBedtime(plan.hours) != nil ? nightChannels : []
        for device in rest(besides: besides.union(night)) where !plan.lights.contains(where: { device.channels.contains($0.id) }) {
            let isIncluded = tweak.lights[device.id] ?? (isBedroom ? !isLeftAlone(device.id) : device.isLight ? lightsIncluded : gains(.fansOff) && !choices.leftAlone.contains(StandardAsk.typeVacant.key(device.id)))
            plan.lights.append(.init(id: device.id, name: device.name, isIncluded: isIncluded, text: String(localized: "\(device.name) off"), isRest: isBedroom,
                                     part: !device.isLight && gains(.fansOff) ? .vacant : nil))
            guard isIncluded else { continue }
            steps += (device.isLight ? [device.id] : device.channels).map { .init(channelID: $0, on: false) }
            count += 1
        }
    }

    // MARK: New devices (H12)

    /// Where a new light, fan, purifier or humidifier goes in a bedroom. Nil when that's no different
    /// from any room.
    func bedroomHome(for device: Newcomer, on: Bool, _ items: [Item]) -> (item: Item?, Void)? {
        let same = items.filter { $0.isInUse && $0.lock == .unlocked && isOccupied($0.draft.start) == on }
        if !on { return (same.first { $0.kind == .vacant } ?? (same.count == 1 ? same.first : nil), ()) }
        // A humidifier runs at night, so it's never offered for the day (F3d, P6).
        if isBedroom, let target = device.target, (target.shownAs ?? target.kind) == .humidifier { return (nil, ()) }
        // No fan comes on for someone coming in, one that Apple Home has as a light included (F3.28, B4).
        if isBedroom, !fanChannels.isDisjoint(with: device.channels) { return (nil, ()) }
        guard device.light != nil else { return nil }
        // A night light never comes on for someone coming in (F3k, L3).
        if !nightChannels.isDisjoint(with: device.channels) { return (nil, ()) }
        // An accent goes with the accent lights, where they have an automation (F3g, N2).
        if let light = device.light, role(of: light, isAutomated: false).role == .secondary, let secondary = same.first(where: { $0.kind == .secondaryLights }) { return (secondary, ()) }
        // Nor does a bedroom's go to the main ones while its own can't take it (F3k, L11).
        if isBedroom, hasSecondaryOne(items), let light = device.light, role(of: light, isAutomated: false).role == .secondary { return (nil, ()) }
        return (same.first { $0.kind == .darkLights } ?? same.first { $0.kind == .lightsOn }, ())
    }
}

extension String {
    /// "The Purifier" as it's said after the first words of a sentence.
    nonisolated var inSentence: String { hasPrefix("The ") ? "the " + dropFirst(4) : self }
}
