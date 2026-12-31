import Foundation

// F3.28 - Bring Bedrooms to the Template: what every bedroom's lights start from, which of its automations are
// its own two for them, and the row that brings those to it. The split itself is in BedroomSplit. Pure, like the
// other rows: `StandardSetMaker` writes it, all or nothing.

/// The values, all in one place. A starting point: nothing is set to them without a tap.
nonisolated enum BedroomTemplate {
    /// How bright a main light comes on when it's dark, and an accent one whenever someone comes in, in percent.
    static let mainLevel = 70, accentLevel = 50
    /// Dark is below this many lux.
    static let lux = 20.0
    /// Vacant waits for the room's one door to be open: behind a shut one someone may be sitting still or asleep (F3.37, K5).
    static let vacantWaitsForDoor = true
    /// A level this close is the same: a dimmer rounds to its own steps.
    static let slack = 2

    static func isAccent(_ role: LightRole) -> Bool { [.secondary, .nightLight].contains(role) }
    static func level(for role: LightRole) -> Int { isAccent(role) ? accentLevel : mainLevel }
    static func isSame(_ level: Int?, _ other: Int) -> Bool { level.map { abs($0 - other) <= slack } ?? false }
    static func isSame(_ lux: Double, _ other: Double) -> Bool { abs(lux - other) < 0.5 }

    /// "Ceiling Fan" or "Fan Relay", not "Fan Light" (B4).
    static func saysFan(_ name: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.suffix(2)
        return words.last == "fan" || words.elementsEqual(["fan", "relay"])
    }

    /// One way a bedroom differs, which is also how it's remembered: by the kind of difference and the device (B12).
    enum Difference: String, Sendable {
        case addMain = "add.main", addAccent = "add.accent", level, dusk, lux, hours, fan, other

        func id(_ device: String) -> String { "\(rawValue)/\(device)" }
        func key(_ device: String) -> String { StandardAsk.template.key(id(device)) }
        /// What it's about.
        static func device(_ id: String) -> String { id.firstIndex(of: "/").map { String(id[id.index(after: $0)...]) } ?? id }
    }
}

nonisolated extension StandardRoom {
    // MARK: What each light and fan is

    /// The room's fans, by what they're shown as. One that Apple Home has as a light counts by its name too, until
    /// someone says it's a main or an accent light (B4).
    var fanChannels: Set<String> {
        func isNamed(_ id: String, _ name: String) -> Bool { BedroomTemplate.saysFan(name) && ![.main, .secondary].contains(choices.lightRoles[id]) }
        let shown = fans.flatMap(\.channelIDs) + vocabulary.targets.filter { ($0.shownAs ?? $0.kind) == .fan }.map(\.id)
        let named = lights.filter { isNamed($0.id, $0.name) }.flatMap(\.channelIDs) + vocabulary.targets.filter { $0.kind == .light && $0.shownAs == nil && isNamed($0.id, $0.name) }.map(\.id)
        return Set(shown + named)
    }

    /// The same as `role`, but a plain white light that too little is recorded of is a main one (B5).
    func templateRole(of light: SuggestionLight, isAutomated: Bool, picks: Bool = true) -> LightRole.Decision {
        var found = role(of: light, isAutomated: isAutomated, picks: picks)
        if found.reason == .unknown { found.role = .main }
        return found
    }

    /// How bright a light comes on in a bedroom (B15), or an interior room (F3.30, I11).
    func templateLevel(for light: SuggestionLight) -> Int { templateLevel(templateRole(of: light, isAutomated: true).role) }

    /// It's part of another device, such as a humidifier's night light.
    func isPart(_ light: SuggestionLight) -> Bool { isAnothersOwn(light) || vocabulary.target(light.id)?.hardware == .anothersOwn }

    // MARK: When they end (B18)

    /// These hours, ending at the room's bedtime, so nothing turns its lights on again after its bedtime scene. As
    /// they are in a room without one, and where they start only after it.
    func untilBedtime(_ hours: SuggestionHours?) -> SuggestionHours? {
        guard isBedroom, let hours, let bedtime = night.bedtime?.time else { return hours }
        // On one evening's clock: a start before 4 AM is still the night before, as a bedtime before 6 AM is.
        let start = hours.from.minutes + (hours.from.minutes < 4 * 60 ? 1440 : 0), end = bedtime.minutes + (bedtime.minutes < FanDay.start ? 1440 : 0)
        // Hours that run through bedtime are cut there, whenever they start.
        return start < end || hours.minutes.contains(bedtime.minutes) ? SuggestionHours(from: hours.from, to: bedtime) : hours
    }

    /// "Ends at bedtime, 9 PM.", where that isn't when these automations end now.
    func bedtimeNote(_ hours: SuggestionHours?, from now: [SuggestionHours?]) -> [String] {
        guard isBedroom, let hours, hours.to == night.bedtime?.time, now.contains(where: { $0?.to != hours.to }) else { return [] }
        return [String(localized: "Ends at bedtime, \(SuggestionText.time(hours.to)).")]
    }

    // MARK: Its automations for someone coming in

    /// One light an automation turns on: the room's own, or another device's.
    struct LitLight {
        var id: String
        var name: String
        var light: SuggestionLight?
        var steps: [AutomationDraft.Step]
    }

    /// The lights it turns on, but for the fans.
    func litLights(_ draft: AutomationDraft, _ fans: Set<String>) -> [LitLight] {
        var found: [LitLight] = []
        for step in draft.steps where step.turnsOn == true && !fans.contains(step.channelID) {
            let light = lights.first { $0.channelIDs.contains(step.channelID) }, target = vocabulary.target(step.channelID)
            guard light != nil || target.map({ ($0.shownAs ?? $0.kind) == .light }) == true else { continue }
            let id = light?.id ?? step.channelID
            if let index = found.firstIndex(where: { $0.id == id }) { found[index].steps.append(step) } else {
                found.append(.init(id: id, name: light?.name ?? target?.name ?? "", light: light, steps: [step]))
            }
        }
        return found
    }

    /// Whether turning lights and fans on is all it does.
    func onlyTurnsOn(_ item: Item, _ fans: Set<String>) -> Bool {
        func only(_ step: AutomationDraft.Step) -> AutomationDraft {
            var draft = item.draft
            draft.steps = [step]
            return draft
        }
        return !item.draft.steps.isEmpty && item.now.alsoSets.isEmpty && item.now.securing.isEmpty && !item.now.hasUnread && item.draft.steps.allSatisfy { step in
            step.turnsOn == true && (fans.contains(step.channelID) || !litLights(only(step), fans).isEmpty)
        }
    }

    /// Both run as someone comes in, by the same sensor.
    func isBySame(_ a: Item, _ b: Item) -> Bool {
        guard case .presence(let one, true, _) = a.draft.start, case .presence(let other, true, _) = b.draft.start else { return false }
        return isSame(one, other)
    }

    /// The room's own two for its lights, by what they do and not what they're called (B7): one that turns on only
    /// main lights and one that turns on only accents. `byName`: once there's one, a mixed one counts by its name.
    struct OwnLights {
        var main: Item?
        var accent: Item?
        var isSplit: Bool { main != nil && accent != nil }
    }

    func ownLights(_ items: [Item], byName: Bool = true) -> OwnLights {
        let fans = fanChannels, night = nightChannels
        let lit = items.filter { $0.isInUse && isOccupied($0.draft.start) == true && (onlyTurnsOn($0, fans) || [.darkLights, .secondaryLights].contains($0.kind)) }
        /// What it's for: another device's own light says so only where there's nothing else.
        func only(_ item: Item) -> LightRole? {
            let all = litLights(item.draft, fans).filter { !night.contains($0.id) }, own = all.filter { $0.light.map { !isPart($0) } ?? false }
            let roles = Set(own.compactMap { $0.light.map { role(of: $0, isAutomated: true).role == .main ? LightRole.main : .secondary } })
            return roles.count == 1 ? roles.first : own.isEmpty && !all.isEmpty ? .secondary : nil
        }
        func first(_ role: LightRole, _ kind: StandardKind, with other: Item?) -> Item? {
            func rank(_ item: Item) -> (Int, Int, String, String) { (item.kind == kind ? 0 : 1, -item.draft.steps.count, item.name, item.id) }
            return lit.filter { item in only(item) == role && other.map { isBySame($0, item) } != false }.min { rank($0) < rank($1) }
        }
        var own = OwnLights()
        own.main = first(.main, .darkLights, with: nil)
        own.accent = first(.secondary, .secondaryLights, with: own.main)
        guard byName else { return own }
        // One with a light in it that someone left there is still what it's called, once there are two.
        if own.accent == nil { own.accent = lit.first { $0.kind == .secondaryLights && $0.id != own.main?.id } }
        if own.main == nil, own.accent != nil { own.main = lit.first { $0.kind == .darkLights && $0.id != own.accent?.id } }
        return own
    }

    /// Why one that turns lights on as someone comes in can't be joined with the others, or do without one of its lights.
    func whyNotJoined(_ item: Item, _ fans: Set<String>) -> String? {
        if let why = whyStays(item, Set(item.draft.steps.map(\.channelID))) { return why }
        if item.now.allStarts.count != 1 { return String(localized: "Left as it is, because something else starts it.") }
        if item.draft.turnOffAfterMinutes != nil { return String(localized: "Left as it is, because it has a Turn Off After.") }
        if !item.now.limits.isEmpty || item.draft.conditions.count(where: \.isHours) > 1 || item.draft.conditions.contains(where: { if case .setInHome = $0 { true } else { false } }) {
            return String(localized: "Left as it is, because it has other conditions.")
        }
        return onlyTurnsOn(item, fans) ? nil : String(localized: "Left as it is, because it also does something else.")
    }

    // MARK: Match the Template (B7 to B13)

    /// `added`: the lights another row adds already.
    func matchTemplate(_ tweak: StandardTweak, _ items: [Item], dismissed: Bool, besides added: Set<String> = []) -> StandardPlan? {
        // A room without a bedtime only has its levels and limits looked at (F3.30).
        if isInterior { return matchInterior(tweak, items, dismissed: dismissed) }
        let own = ownLights(items)
        guard isBedroom, own.main != nil || own.accent != nil else { return nil }
        // A kind of light whose rule was removed isn't looked at (F3.38, E9).
        let hasMain = own.main != nil && !lacks(.mainLights), hasAccent = own.accent != nil && !lacks(.accentLights)
        let fans = fanChannels, night = nightChannels
        var plan = plan(.matchTemplate, .someoneHere, tweak), read = [own.main, own.accent].compactMap(\.self)
        /// What each one is from then on.
        var drafts: [String: AutomationDraft] = [:]
        func draft(_ item: Item) -> AutomationDraft { drafts[item.id] ?? item.draft }
        func keep(_ item: Item, _ why: String) {
            if !read.contains(where: { $0.id == item.id }) { read.append(item) }
            if !plan.kept.contains(where: { $0.id == item.id }) { plan.kept.append(.init(id: item.id, name: timelineName(item), why: why)) }
        }
        /// Whether this can be changed there. One that can't is left as it is, with why (B13). The one at dusk is
        /// locked only once someone locks it, since only its lights' levels change.
        func canChange(_ item: Item) -> Bool {
            var asked = item
            if item.kind == .dusk, item.lock == .locked, choices.locks[item.id] != true { asked.lock = .unlocked }
            guard let why = whyStays(asked, Set(item.draft.steps.map(\.channelID))) else { return true }
            keep(item, why)
            return false
        }
        /// One difference, unless it was left on purpose (B12). Whether it's to be changed.
        func differs(_ id: String, _ name: String, _ text: String, level: Int? = nil, now: String? = nil) -> Bool {
            if let known = plan.lights.first(where: { $0.id == id }) { return known.isIncluded }
            guard choices.leftAlone.contains(StandardAsk.template.key(id)) == dismissed else { return false }
            let isIncluded = tweak.lights[id] ?? true
            plan.lights.append(.init(id: id, name: name, isIncluded: isIncluded, text: text, level: level, now: now))
            return isIncluded
        }

        // How bright each of its lights comes on, at dusk too where that has a scene of its own (B9).
        let dusk = lacks(.dusk) ? nil : items.first { $0.kind == .dusk && $0.isInUse && ($0.now.sharedWith == nil || ![own.main?.id, own.accent?.id].contains($0.now.sharedWith)) }
        for (item, isDusk) in [(own.main, false), (own.accent, false), (dusk, true)] {
            guard let item else { continue }
            for lit in litLights(item.draft, fans) {
                guard let light = lit.light, !isPart(light), night.isDisjoint(with: light.channelIDs), choices.lightRoles[light.id] != .leftOut, mayComeOn(light) else { continue }
                if isDusk, role(of: light, isAutomated: true).role != .secondary { continue }
                let usual = templateLevel(for: light), dim = lit.steps.filter { vocabulary.target($0.channelID)?.hasLevel == true }
                guard let other = dim.first(where: { !BedroomTemplate.isSame($0.level, usual) }), canChange(item) else { continue }
                let id = (isDusk ? BedroomTemplate.Difference.dusk : .level).id(light.id), level = tweak.levels[id] ?? usual
                let now = other.level.map { String(localized: "now \($0)%") } ?? String(localized: "now on"), name = isDusk ? String(localized: "\(light.name) at dusk") : light.name
                guard differs(id, name, String(localized: "\(name) at \(level)%, \(now)"), level: level, now: now) else { continue }
                var new = draft(item)
                for index in new.steps.indices where dim.contains(where: { $0.channelID == new.steps[index].channelID }) { new.steps[index].level = level }
                drafts[item.id] = new
            }
        }
        // Only what's listed of it can go stale.
        if let dusk, plan.lights.contains(where: { $0.id.hasPrefix(BedroomTemplate.Difference.dusk.id("")) }) { read.append(dusk) }

        // The lights nothing of its own turns on yet (B8).
        let coming = items.filter { item in item.isInUse && item.now.allStarts.contains { if case .presence(_, true, _) = $0 { true } else { false } } }
        let isOn = Set([own.main, own.accent].compactMap(\.self).flatMap { litLights($0.draft, fans) }.flatMap(\.steps).map(\.channelID))
        for light in comeOnLights where !isPart(light) && isOn.isDisjoint(with: light.channelIDs) && !added.contains(light.id) && !choices.dismissedDevices.contains(Self.key(light.id, on: true)) {
            func turnsOn(_ item: Item) -> Bool { !steps(item.draft, on: true, Set(light.channelIDs)).isEmpty }
            let others = coming.filter(turnsOn), role = templateRole(of: light, isAutomated: !others.isEmpty).role
            guard let item = role == .main ? own.main : role == .secondary ? own.accent : nil else { continue }
            // One that another turns on, which has to stay as it is, is that one's (B13).
            let unseen = items.filter { $0.isInUse && $0.draft.start == .unknown(AutomationMapping.unseenStart) && turnsOn($0) }
            if let other = (others + unseen).first(where: { !isBySame($0, item) || whyNotJoined($0, fans) != nil }) {
                keep(other, whyNotJoined(other, fans) ?? String(localized: "Another sensor starts it, and it turns on \(Self.the([light.name]).inSentence) already."))
                continue
            }
            guard canChange(item) else { continue }
            let id = (role == .main ? BedroomTemplate.Difference.addMain : .addAccent).id(light.id)
            var step = usual(light, on: true, StandardTweak())
            if step.level != nil { step.level = tweak.levels[id] ?? step.level }
            // Its color is the one it has now, which isn't the automations' business.
            plan.defaults.formUnion([id, light.id])
            guard differs(id, light.name, step.level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) comes on too"), level: step.level, now: String(localized: "new")) else { continue }
            drafts[item.id, default: item.draft].steps.append(step)
        }

        // How dark it has to be. By sunset has a row of its own.
        if let main = own.main, hasMain {
            for (index, condition) in main.draft.conditions.enumerated() {
                guard case .reading(let sensor, false, let now, _) = condition, vocabulary.sensor(sensor)?.kind == .lightLevel, !BedroomTemplate.isSame(now, templateLux), canChange(main) else { continue }
                func text(_ lux: Double) -> String { lux.formatted(.number.precision(.fractionLength(0))) }
                let lux = tweak.lux ?? templateLux
                guard differs(BedroomTemplate.Difference.lux.id(sensor), String(localized: "How dark"), String(localized: "Dark below \(text(lux)) lux, now \(text(now))")) else { continue }
                plan.lux = lux
                drafts[main.id, default: main.draft].conditions[index] = .reading(sensorID: sensor, above: false, value: lux)
            }
        }

        // They end at the bedtime scene, whether that's earlier or later than now (B18).
        var isAboutHours = false
        for item in [hasMain ? own.main : nil, hasAccent ? own.accent : nil].compactMap(\.self) where item.draft.conditions.count(where: \.isHours) <= 1 {
            guard let hours = untilBedtime(item.hours ?? day(items)), hours.isValid, hours != item.hours, canChange(item) else { continue }
            let name = timelineName(item), end = SuggestionText.time(hours.to)
            let text = item.hours.map { String(localized: "\(name) ends at bedtime, \(end), now \(SuggestionText.time($0.to))") }
                ?? String(localized: "\(name) runs \(SuggestionText.hours(hours)), now at any hour")
            guard differs(BedroomTemplate.Difference.hours.id(item.id), name, text) else { continue }
            isAboutHours = true
            var new = draft(item)
            new.conditions = Self.between(hours) + new.conditions.filter { !$0.isHours }
            drafts[item.id] = new
            // One with a break is written as two again.
            if !form(saving: new, over: item).ids.isEmpty, let other = item.now.inTheWay { plan.problem = BreakNames.InTheWay(name: other).errorDescription }
        }

        // No fan comes on for someone coming in, unless the template turns them on (F3.38, E8). What a hand, a button or
        // bedtime does stays.
        for item in gains(.fansOn) ? [] : coming {
            for step in item.draft.steps where step.turnsOn == true && fans.contains(step.channelID) {
                guard canChange(item) else { break }
                let fan = fanDevice(step.channelID)
                guard differs(BedroomTemplate.Difference.fan.id(fan.id), fan.name, String(localized: "\(fan.name) no longer comes on by itself")) else { continue }
                drafts[item.id, default: item.draft].steps.removeAll { $0.turnsOn == true && fan.channels.contains($0.channelID) }
            }
        }

        // Another one that does only what the room's own do is turned off.
        let mine = Set([own.main, own.accent].compactMap(\.self).flatMap { litLights(draft($0), fans) }.flatMap(\.steps).map(\.channelID))
        var off: [Item] = []
        for item in coming where !item.draft.steps.isEmpty {
            let left = draft(item).steps
            if left.isEmpty {
                off.append(item)
                continue
            }
            guard ![own.main?.id, own.accent?.id].contains(item.id), item.now.sharedWith == nil, left.allSatisfy({ $0.turnsOn == true && mine.contains($0.channelID) }), [own.main, own.accent].contains(where: { $0.map { isBySame($0, item) } == true }) else { continue }
            if let why = whyNotJoined(item, fans) {
                keep(item, why)
                continue
            }
            let name = timelineName(item)
            guard let missing = notCovered(item, by: [own.main, own.accent].compactMap(\.self).map { ($0, draft($0)) }, left) else {
                keep(item, String(localized: "Left as it is, because it comes on at other times than the others."))
                continue
            }
            guard differs(BedroomTemplate.Difference.other.id(item.id), name, String(localized: "\(name) turns off, since the others do the same")) else { continue }
            off.append(item)
            if !missing.minutes.isEmpty { plan.warnings.append(String(localized: "\(name) also runs from \(Self.texts(missing.minutes)). Nothing turns those lights on then once it’s off.")) }
            if missing.brighter { plan.warnings.append(String(localized: "\(name) also comes on when it isn’t as dark. The others don’t.")) }
            if missing.television { plan.warnings.append(String(localized: "\(name) also comes on when the TV is on. The others don’t.")) }
        }
        guard !plan.lights.isEmpty else { return nil }

        // What's turned off comes last, with its actions as they are.
        let known = [own.main, own.accent, dusk].compactMap(\.self), rest = coming.filter { item in !known.contains { $0.id == item.id } }
        plan.changes = (known + rest).filter { item in !off.contains { $0.id == item.id } && draft(item) != item.draft }.map { .init(id: $0.id, name: $0.name, kind: .edit, draft: draft($0)) }
            + off.map { .init(id: $0.id, name: $0.name, kind: .turnOff, draft: $0.draft, isOn: false) }
        plan.basis = basis(read + coming)
        for item in off where draft(item).steps.isEmpty { plan.lines.append(.init(mark: .removes, text: String(localized: "Turns off \(item.name), which has nothing left to do"))) }
        plan.title = String(localized: "Match the Template")
        plan.closed = plan.lights.count == 1 ? String(localized: "1 thing is different") : String(localized: "\(plan.lights.count) things are different")
        let mains = String(localized: "main lights come on at \(templateLevel(.main))% when it’s darker than \(templateLux.formatted(.number.precision(.fractionLength(0)))) lux")
        let accent = templateLevel(.secondary)
        // Lights that wait for the dark by the template aren't asked about, only new ones do (F3.38, E2).
        let accents = accentsInDark ? String(localized: "accent lights at \(accent)%") : String(localized: "accent lights at \(accent)% at any light level")
        let template: String? = hasMain && hasAccent ? String(localized: "In a bedroom, \(mains), and \(accents).") : hasMain ? String(localized: "In a bedroom, \(mains).")
            : !hasAccent ? nil : accentsInDark ? String(localized: "In a bedroom, accent lights come on at \(accent)%.") : String(localized: "In a bedroom, accent lights come on at \(accent)% at any light level.")
        plan.say = [template, String(localized: "These are different here. Everything else stays as it is.")].compactMap(\.self)
        if isAboutHours { plan.notes.append(String(localized: "Bedtime is when the room’s bedtime scene runs.")) }
        return plan
    }

    /// When another automation turns a light on and the room's own don't, light by light, for what the template itself
    /// leaves out: its hours, a brighter room and the TV. Nil where anything else is different, such as its days or a
    /// door, so it does something of its own.
    private func notCovered(_ item: Item, by own: [(item: Item, draft: AutomationDraft)], _ steps: [AutomationDraft.Step]) -> (minutes: Set<Int>, brighter: Bool, television: Bool)? {
        func level(_ condition: AutomationDraft.Condition) -> (sensor: String, value: Double)? {
            if case .reading(let sensor, false, let value, _) = condition, vocabulary.sensor(sensor)?.kind == .lightLevel { (sensor, value) } else { nil }
        }
        let its = item.draft.conditions
        var missing: (minutes: Set<Int>, brighter: Bool, television: Bool) = ([], false, false)
        for channel in Set(steps.map(\.channelID)) {
            guard let one = own.first(where: { $0.draft.steps.contains { $0.channelID == channel && $0.turnsOn == true } }), isBySame(one.item, item) else { return nil }
            missing.minutes.formUnion(Self.runs(its).subtracting(Self.runs(one.draft.conditions)))
            for condition in one.draft.conditions where !condition.isHours && !condition.isBreak && !its.contains(condition) {
                if let limit = level(condition) {
                    if !its.contains(where: { level($0).map { $0.sensor == limit.sensor && $0.value <= limit.value } == true }) { missing.brighter = true }
                } else if case .dark(true) = condition { missing.brighter = true } else if case .television(_, false) = condition { missing.television = true } else { return nil }
            }
        }
        return missing
    }

    /// The fan one of these belongs to, with its name and all its services.
    func fanDevice(_ channel: String) -> (id: String, name: String, channels: Set<String>) {
        if let fan = fans.first(where: { $0.channelIDs.contains(channel) }) { return (fan.id, fan.name, Set(fan.channelIDs)) }
        if let light = lights.first(where: { $0.channelIDs.contains(channel) }) { return (light.id, light.name, Set(light.channelIDs)) }
        return (channel, vocabulary.target(channel)?.name ?? "", [channel])
    }

    // MARK: On purpose (B12)

    /// The sensors whose limit that is.
    private static func lightSensors(in conditions: [AutomationDraft.Condition], at lux: Double) -> [String] {
        conditions.compactMap { if case .reading(let sensor, false, lux, _) = $0 { sensor } else { nil } }
    }

    /// What someone chose otherwise as they added a row, so Match the Template doesn't ask about it: a level or a
    /// limit that was picked, an accent light the split left out, and hours that don't end at bedtime (B18). `new`: the
    /// automation it made.
    func onPurpose(_ plan: StandardPlan, new: String? = nil) -> Set<String> {
        guard isBedroom || isInterior else { return [] }
        let isMatch = plan.row == .matchTemplate
        var keys: Set<String> = []
        for shown in plan.lights {
            let id = isMatch ? BedroomTemplate.Difference.device(shown.id) : shown.id
            guard let light = lights.first(where: { $0.id == id }) else { continue }
            if plan.row == .splitLights, shown.role == .leftOut { keys.insert(BedroomTemplate.Difference.addAccent.key(id)) }
            guard shown.isIncluded, let level = shown.level, !BedroomTemplate.isSame(level, shown.role.map(templateLevel) ?? templateLevel(for: light)) else { continue }
            let isDusk = plan.row == .dusk || isMatch && shown.id == BedroomTemplate.Difference.dusk.id(id)
            keys.insert((isDusk ? BedroomTemplate.Difference.dusk : .level).key(id))
        }
        if let lux = plan.tweak.lux, plan.lux == lux, !BedroomTemplate.isSame(lux, templateLux) {
            // An interior room can have several (F3.30, I10). A new automation says how dark too.
            let sensors = Self.lightSensors(in: plan.changes.flatMap(\.draft.conditions) + (isInterior ? plan.new?.conditions ?? [] : []), at: lux)
            keys.formUnion((isInterior ? sensors : Array(sensors.prefix(1))).map(BedroomTemplate.Difference.lux.key))
        }
        if [.splitLights, .darkLights].contains(plan.row), let hours = plan.tweak.hours, untilBedtime(hours) != hours {
            let split = plan.row == .splitLights ? plan.changes.filter { $0.kind == .edit }.map(\.id) : []
            keys.formUnion((split + [new].compactMap(\.self)).map(BedroomTemplate.Difference.hours.key))
        }
        return keys
    }
}
