import Foundation

// F3.36 - Vacant at Day Start: Vacant only runs as the room empties during its hours, so what was left on
// before they start stays on. This row adds a second automation that runs Vacant's own scene once, as its
// hours start, if the room is vacant by then. Pure: `StandardSetMaker` writes it, the way `SharedScene` does
// for Lights at Dusk.

nonisolated extension StandardRoom {
    /// The room's Vacant, while its hours start in the morning and this app can read all of it and change its
    /// scene, and nothing else runs that (V5, V6). One that Home's own actions are in counts: those move first.
    func vacantOwner(_ items: [Item]) -> Item? {
        guard hasDay, !isMotionRoom, !lacks(.dayStart), sensorID != nil, !items.contains(where: { $0.kind == .vacantAtStart }) else { return nil }
        let named = items.filter { $0.kind == .vacant }
        // One made in the Home app has its name only once it's moved.
        let all = named.isEmpty ? items.filter { $0.isInUse && $0.kind == nil && begins($0, false) }.filter(needsConverting) : named
        guard all.count == 1, let owner = all.first, owner.lock == .unlocked, owner.now.isEnabled else { return nil }
        guard owner.now.allStarts.count == 1, begins(owner, false), let hours = owner.hours, hours.isValid, hours.from.minutes < BedroomDay.noon else { return nil }
        guard owner.now.limits.isEmpty, owner.now.alsoSets.isEmpty, owner.now.securing.isEmpty, !owner.now.hasUnread, !owner.draft.steps.isEmpty,
              !owner.draft.conditions.contains(where: { if case .setInHome = $0 { true } else { false } }) else { return nil }
        return needsConverting(owner) || owner.now.sceneID != nil && owner.draft.sceneName != nil && owner.now.sharedWith == nil ? owner : nil
    }

    func vacantAtStart(_ tweak: StandardTweak, _ items: [Item], _ owner: Item) -> StandardPlan? {
        guard !needsConverting(owner), let hours = owner.hours, let sensor = sensorID, let id = owner.now.sceneID, let scene = owner.draft.sceneName else { return nil }
        var plan = plan(.vacantAtStart, .empty, tweak)
        plan.under = owner.id
        let time = tweak.time ?? hours.from
        plan.time = time
        if time.minutes >= BedroomDay.noon { plan.problem = String(localized: "Choose a time before noon.") }
        // A closed door can mean that someone's asleep (V4). With two, nothing says which one is the way in.
        var only: [AutomationDraft.Condition] = [.vacant(sensorID: sensor)]
        if doors.count == 1, let door = doors.first {
            let isIncluded = tweak.lights[door.id] ?? true
            plan.door = .init(id: door.id, text: String(localized: "\(door.name) Open"), isIncluded: isIncluded)
            if isIncluded { only.append(.contact(sensorID: door.id, open: true)) }
        } else {
            plan.notes = [String(localized: "The sensor can read vacant while someone lies still.")]
        }
        new(.vacantAtStart, .time(time), only, owner.draft.steps, &plan, share: SceneShare(sceneID: id, ownerID: owner.id, name: scene))
        plan.basis = basis([owner])
        plan.title = String(localized: "Run Vacant at \(SuggestionText.time(time))")
        return plan
    }
}

nonisolated extension StandardPlan {
    /// Whether it's about this automation, also while everything on it is left out (F3.36, V6).
    func mayChange(_ id: String) -> Bool {
        row == .convert(id) || row == .add(id) || row == .oneVacant || changes.contains { $0.id == id } || lights.contains { $0.id == id }
            || row == .purifierAuto && basis[id] != nil
    }
}
