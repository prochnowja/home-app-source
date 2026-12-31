import Foundation

// F3k - Night Lights: which of a bedroom's lights stay on through the night (L2), the row that takes one
// out of what turns lights on as someone comes in (L3), and the lights a scene leaves on (L4 to L6).
// Pure, like the other rows: `StandardSetMaker` writes them. No scene is changed here.

nonisolated extension StandardRoom {
    // MARK: Which lights are (L2)

    /// What the bedtime automation, or the tagged bedtime scene, turns on. Two scenes with the name can't be
    /// told apart, so both have to.
    var atBedtime: Set<String> {
        func on(_ steps: [AutomationDraft.Step]) -> Set<String> { Set(steps.filter { $0.turnsOn == true }.map(\.channelID)) }
        let own = items.filter(runsBedtime).reduce(into: Set<String>()) { $0.formUnion(on($1.draft.steps)) }
        let scenes = bedtimeScenes.map { scene in on(home.scenes.first { $0.id == scene.id }?.steps ?? []) }
        return scenes.first.map { first in own.union(scenes.dropFirst().reduce(first) { $0.intersection($1) }) } ?? own
    }

    /// What the morning turns on: its scene, and the automations that are its Good Morning.
    func inTheMorning(_ items: [Item]) -> Set<String> {
        let scene = morningScene.flatMap { own in home.scenes.first { $0.id == own.id }?.steps } ?? []
        return Set((scene + mornings(items).filter(\.isInUse).flatMap(\.draft.steps)).filter { $0.turnsOn == true }.map(\.channelID))
    }

    /// What anything in the home turns on as someone comes in, by whichever sensor, or by a start this app
    /// can't read, which could be that.
    private var asSomeoneComesIn: Set<String> {
        Set(home.automations.filter { automation in
            (automation.isEnabled || automation.pausedUntil != nil) && automation.allStarts.contains { start in
                switch start {
                case .presence(_, true, _), .unknown: true
                default: false
                }
            }
        }.flatMap(\.draft.steps).filter { $0.turnsOn == true }.map(\.channelID))
    }

    /// The lights the rule finds, whatever someone chose for them: the bedtime scene turns them on, and
    /// neither someone coming in nor the morning does. Another device's own light isn't one.
    var foundNightLights: Set<String> {
        guard isBedroom else { return [] }
        let items = items, bedtime = atBedtime, others = asSomeoneComesIn.union(inTheMorning(items))
        return Set(lights.filter { light in
            !isAnothersOwn(light) && !bedtime.isDisjoint(with: light.channelIDs) && others.isDisjoint(with: light.channelIDs)
        }.map(\.id))
    }

    /// The room's night lights: those chosen, then those found.
    var nightLights: [SuggestionLight] {
        let found = foundNightLights
        return lights.filter { light in
            LightRole.decide(hasColor: false, use: nil, isAutomated: false, isAtBedtime: found.contains(light.id), chosen: choices.lightRoles[light.id]).role == .nightLight
        }
    }

    /// Their services, and one that's chosen but isn't among the room's lights, such as a humidifier's.
    var nightChannels: Set<String> {
        Set(nightLights.flatMap(\.channelIDs)).union(choices.lightRoles.filter { $0.value == .nightLight }.keys)
    }

    /// The lights that may come on as someone comes in. In a bedroom never a fan that Apple Home has as a light (F3.28, B4).
    var comeOnLights: [SuggestionLight] {
        let night = isBedroom ? nightChannels.union(fanChannels) : nightChannels
        return lights.filter { night.isDisjoint(with: $0.channelIDs) && mayComeOn($0) }
    }

    // MARK: Out of what turns lights on (L3)

    /// One that was made a night light, out of the automations that turn it on as someone comes in.
    func nightLightsOut(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool) -> StandardPlan? {
        let night = nightLights.filter { choices.leftAlone.contains(StandardAsk.nightLight.key($0.id)) == dismissed }
        let channels = Set(night.flatMap(\.channelIDs))
        guard !channels.isEmpty else { return nil }
        let all = items.filter { item in
            item.isInUse && item.now.allStarts.contains { if case .presence(_, true, _) = $0 { true } else { false } } && !steps(item.draft, on: true, channels).isEmpty
        }
        var plan = plan(.nightLights, .someoneHere, tweak), able: [Item] = []
        for item in all {
            if let why = whyStays(item, channels) { plan.kept.append(.init(id: item.id, name: item.name, why: why)) } else { able.append(item) }
        }
        let found = night.filter { light in able.contains { !steps($0.draft, on: true, Set(light.channelIDs)).isEmpty } }
        guard !found.isEmpty else { return nil }
        for light in found {
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: tweak.lights[light.id] ?? true, text: String(localized: "\(light.name) only at night")))
        }
        let included = found.filter { light in plan.lights.contains { $0.id == light.id && $0.isIncluded } }, shown = included.isEmpty ? found : included
        plan.changes = takingOut(included.map(\.channelIDs), on: true, of: able)
        plan.lines = plan.changes.map { change in
            if change.kind == .turnOff { return .init(mark: .removes, text: String(localized: "Turns off \(change.name), which has nothing left to do")) }
            let out = included.filter { light in able.contains { $0.id == change.id && !steps($0.draft, on: true, Set(light.channelIDs)).isEmpty } }
            return .init(mark: .removes, text: String(localized: "Takes \(Self.the(out.map(\.name)).inSentence) out of \(change.name)"))
        }
        plan.basis = basis(all)
        let who = Self.the(shown.map(\.name)), isOne = shown.count == 1
        // One that was picked may not be in the bedtime scene, and then nothing turns it on.
        let bedtime = atBedtime, isAtBedtime = shown.allSatisfy { !bedtime.isDisjoint(with: $0.channelIDs) }
        plan.title = isAtBedtime ? String(localized: "Turn On \(who.inSentence) Only at Night") : String(localized: "Don’t Turn On \(who.inSentence) When Someone Comes In")
        // Said while the row is closed too, since its + makes it right away.
        plan.closed = plan.lines.count == 1 ? plan.lines[0].text : plan.lines.isEmpty ? nil : String(localized: "Changes \(SuggestionText.list(plan.changes.map(\.name)))")
        plan.say = [isOne ? String(localized: "\(who) is a night light, so it no longer comes on when someone comes in.")
            : String(localized: "\(who) are night lights, so they no longer come on when someone comes in.")]
        if isAtBedtime {
            plan.say.append(isOne ? String(localized: "Bedtime still turns it on.") : String(localized: "Bedtime still turns them on."))
        }
        plan.morning = morningNote(shown)
        return plan
    }

    // MARK: Off in the morning (L4 to L6)

    /// Why lights a scene turns on are left on: "The Floor Lamp comes on with Bedtime, and nothing turns it
    /// off in the morning."
    func whyLeftOn(_ channels: [(id: String, name: String)], _ items: [Item]) -> [String] {
        let bedtime = atBedtime, bedtimeName = bedtimeScenes.first?.name ?? String(localized: "bedtime"), morningName = morningScene?.name ?? String(localized: "Good Morning")
        let scene = morningScene.flatMap { own in home.scenes.first { $0.id == own.id } }
        /// Whether that's certain: the morning scene can turn it off, or an automation.
        func isLeft(_ id: String) -> Bool {
            isNeverTurnedOff([id]) && scene.map { scene in !scene.hasUnread && !scene.steps.contains { $0.channelID == id && $0.turnsOn == false } } != false
        }
        /// Nor as the room empties, by an automation that's no vacant one here: on another sensor, or by a
        /// start this app can't see.
        func isLeftWhenEmpty(_ id: String) -> Bool {
            !home.automations.contains { automation in
                (automation.isEnabled || automation.pausedUntil != nil) && (automation.hasUnread || automation.draft.steps.contains { $0.channelID == id && $0.turnsOn == false })
                    && automation.allStarts.contains { start in
                        switch start {
                        case .presence(_, false, _), .lastPersonLeaves, .unknown: true
                        default: false
                        }
                    }
            }
        }
        enum Why { case morning, empty, unsure }
        func why(_ id: String) -> Why { bedtime.contains(id) && isLeft(id) ? .morning : isLeftWhenEmpty(id) ? .empty : .unsure }
        func say(_ why: Why, _ scene: String, _ lights: [(id: String, name: String)]) -> String? {
            let names = lights.map(\.name)
            guard !names.isEmpty else { return nil }
            let who = Self.the(names), isOne = names.count == 1
            return switch why {
            case .morning: isOne ? String(localized: "\(who) comes on with \(scene), and nothing turns it off in the morning.") : String(localized: "\(who) come on with \(scene), and nothing turns them off in the morning.")
            case .empty: isOne ? String(localized: "\(who) comes on with \(scene), and nothing turns it off when the room is empty.")
                : String(localized: "\(who) come on with \(scene), and nothing turns them off when the room is empty.")
            case .unsure: isOne ? String(localized: "\(who) comes on with \(scene).") : String(localized: "\(who) come on with \(scene).")
            }
        }
        return [(true, bedtimeName), (false, morningName)].flatMap { isNight, scene in
            [Why.morning, .empty, .unsure].compactMap { kind in say(kind, scene, channels.filter { bedtime.contains($0.id) == isNight && why($0.id) == kind }) }
        }
    }

    /// That the Good Morning scene doesn't set these night lights, where it's known and can be read (L6).
    func morningNote(_ lights: [SuggestionLight]) -> MorningNote? {
        guard isBedroom, let own = morningScene, let scene = home.scenes.first(where: { $0.id == own.id }), !scene.hasUnread else { return nil }
        let missing = lights.filter { light in !scene.steps.contains { light.channelIDs.contains($0.channelID) } }
        guard !missing.isEmpty else { return nil }
        return MorningNote(text: String(localized: "\(own.name) doesn’t turn off \(Self.the(missing.map(\.name)).inSentence)."),
                           sceneID: own.id, channelIDs: missing.flatMap(\.channelIDs))
    }
}

/// What the Good Morning scene leaves on, and what Edit Scene adds to it as off (F3k, L6).
nonisolated struct MorningNote: Equatable, Sendable {
    var text: String
    var sceneID: String
    var channelIDs: [String]

    var request: SceneEditorRequest { .turningOff(channelIDs, in: sceneID) }
}
