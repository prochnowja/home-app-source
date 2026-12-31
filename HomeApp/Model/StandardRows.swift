import Foundation

// W2a - Standard Set, round 2: the purple rows in a room's groups (H1 to H4, H8), the devices that
// are new to a room (H12 to H15), and which usage suggestions a row already covers (H9).

/// One row that isn't done yet.
nonisolated enum StandardRow: Hashable, Sendable {
    /// Convert to Scene, by automation (H11).
    case convert(String)
    case lightsOff, lightsOn
    /// New devices for this automation (H13).
    case add(String)
    /// Turn Off Fans for the room (W3, K7).
    case fansOff
    /// Longer hours for the Turn Off Fans there is, by its ID (W3, K14).
    case fansLonger(String)
    /// Its end moved to the room's bedtime (W3, K22).
    case fansBedtime(String)
    /// A bedroom's, one for each part of its day (F3a, T7 to T10).
    case goodMorning, darkLights, quietPurifier, oneVacant
    /// The room's automations start when Good Morning is usually run (F3b, R5).
    case startDay
    /// Lights that come on at any light level, into the automation there is for the dark, by its ID (F3c, N12).
    case moveLights(String)
    /// A purifier on Auto when the room is empty, not at a speed (F3c, N15).
    case purifierAuto
    /// A humidifier out of the automations that turn it on by day (F3d, P4).
    case nightHumidifier
    /// The lights come on only while the door is open (F3f, X5).
    case doorShut
    /// Vacant runs only while the door is open (F3.37, K1).
    case vacantDoor
    /// A bedroom's lights by the room's light level, not sunset (F3h, Y1).
    case lightLevel
    /// A night light out of what turns it on as someone comes in (F3k, L3).
    case nightLights
    /// An accent light out of the main lights' automation, into the accents' (F42, A6).
    case moveAccents
    /// A split room's main lights by the TV, not a time, and a bedroom's lights only while it's off (F3.21).
    case goByTV
    /// Lights at Dusk on the accent lights' own scene (F3o).
    case oneScene
    /// A bedroom's lights to the template's levels and light limit (F3.28, B7).
    case matchTemplate
    /// The occupied automations' hours, out to when a shared room is really used (F3g, S7).
    case matchHours
    /// The lights at sunset, for whoever is there already (F3g, S8).
    case dusk
    /// The room's one automation for its lights, into one for the main and one for the accent ones (F3g, N4).
    case splitLights
    /// The room's shades closed at sunset, and out of an automation that closes them earlier (F3.19).
    case closeShade
    /// Vacant's scene, once as its hours start, if the room is vacant by then (F3.36).
    case vacantAtStart
    /// The lights that stayed on after the last motion, off at a set time (F30, M8).
    case lightsLeftOn
    /// A scene that's run by hand, at a set time, by its ID (F3.17, H4). There only while it's asked for.
    case sceneTime(String)
    /// The room's locks locked, or its garage doors closed, at the bedtime or as the last person leaves (F3.32, F3.33).
    case lockUp(LockUp)
    /// That one's time to the bedtime as it is now, by its ID (F3.32, L4).
    case lockTime(String)
    /// A break in the day, as it's added, changed, stopped, played or deleted (F3f, X7 to X12). It's
    /// asked for on the timeline, so it's never among the rows.
    case dayBreak(BreakEdit)
    /// The device types that were added to the room's template, for a part of the day (F3.38, E8).
    case types(TemplatePart)

    /// It makes one of the room's automations.
    var setsUp: StandardKind? {
        switch self {
        case .lightsOff: .lightsOff
        case .lightsOn: .lightsOn
        case .fansOff: .fansOff
        case .goodMorning: .goodMorning
        case .darkLights: .darkLights
        case .quietPurifier: .occupied
        case .oneVacant: .vacant
        case .dusk: .dusk
        case .splitLights: .secondaryLights
        case .closeShade: .closeShade
        case .lightsLeftOn: .lightsLeftOn
        case .vacantAtStart: .vacantAtStart
        case .lockUp(let up): up.kind
        case .convert, .add, .fansLonger, .fansBedtime, .startDay, .matchHours, .moveLights, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .nightLights, .moveAccents, .goByTV, .oneScene, .matchTemplate, .sceneTime, .lockTime, .dayBreak, .types: nil
        }
    }

    /// Whether it changes only hours or conditions and leaves what the automations do alone, whoever made
    /// their scenes and whether or not the devices respond (F3.14, A1, A3).
    var keepsActions: Bool { isWhenOnly || self == .matchHours || isLockTime }

    /// It's about the room's locks or garage doors (F3.32), so a room that shows one of them has it too (F53, S5).
    var isForLocks: Bool { if case .lockUp = self { true } else { isLockTime } }
    private var isLockTime: Bool { if case .lockTime = self { true } else { false } }

    /// One of a bedroom's (F3a).
    var isBedrooms: Bool { self == .startDay || self == .matchHours || sceneID != nil || edit != nil || ask != nil || setsUp?.isBedrooms == true }

    /// The scene it would run at a set time (F3.17).
    var sceneID: String? { if case .sceneTime(let id) = self { id } else { nil } }

    var edit: BreakEdit? { if case .dayBreak(let edit) = self { edit } else { nil } }

    /// It changes only when automations run, not what they do.
    var isWhenOnly: Bool { self == .doorShut || self == .vacantDoor || self == .lightLevel || self == .goByTV || edit != nil }

    /// What it asks about each device, one at a time (F3c).
    var ask: StandardAsk? {
        switch self {
        case .moveLights: .dark
        case .purifierAuto: .auto
        case .nightHumidifier: .night
        case .doorShut: .door
        case .vacantDoor: .vacantDoor
        case .lightLevel: .light
        case .nightLights: .nightLight
        case .moveAccents: .accent
        case .goByTV: .tv
        case .oneScene: .oneScene
        case .matchTemplate: .template
        case .types(let part): part.ask
        default: nil
        }
    }

    /// It's about no light, so it does nothing any light suggestion would (W3, F3a).
    var isForLights: Bool {
        switch self {
        case .fansOff, .fansLonger, .fansBedtime, .goodMorning, .quietPurifier, .startDay, .matchHours, .dusk, .closeShade, .lightsLeftOn, .vacantAtStart, .purifierAuto, .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .goByTV, .sceneTime, .lockUp, .lockTime, .dayBreak, .types: false
        case .convert, .lightsOff, .lightsOn, .add, .darkLights, .oneVacant, .moveLights, .splitLights, .nightLights, .moveAccents, .matchTemplate: true
        case .oneScene: false
        }
    }
}

nonisolated extension StandardRoom {
    // MARK: Which rows there are

    /// The rows to show, group by group: one setup row at a time in each, Convert to Scene first
    /// (H8), and beside it the new devices.
    func rows(_ tweaks: [StandardRow: StandardTweak] = [:]) -> [StandardPlan] { allRows(tweaks).filter(canRun) }

    /// Those a sensor that never detects anyone would start are among them.
    private func allRows(_ tweaks: [StandardRow: StandardTweak]) -> [StandardPlan] {
        withOutside(otherRows(tweaks), tweaks, dismissed: false) + lockRows(tweaks, dismissed: false).map(\.withShownNames)
    }

    private func otherRows(_ tweaks: [StandardRow: StandardTweak]) -> [StandardPlan] {
        guard !isOnlyLocks else { return [] }
        if hasDay {
            return (bedroomRows(tweaks, dismissed: false)
                + tweaks.filter(\.value.isAsked).compactMap { row, tweak in row.sceneID.flatMap { sceneTime($0, tweak) } }).map { sayingWhoFollows($0).withShownNames }
        }
        let items = items, byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), fans = fanLook(items)
        var plans: [StandardPlan] = []
        for (group, members) in Self.groups(room.automations) {
            if let item = members.lazy.compactMap({ byID[$0.id] }).first(where: { $0.lock == .unlocked && canConvert($0) }) {
                plans.append(convert(item, items))
            } else if let on = Self.isOccupied(group) {
                if !choices.dismissed.contains(.lights(on: on)) { plans += [lights(on: on, tweaks[on ? .lightsOn : .lightsOff] ?? StandardTweak(), items)].compactMap(\.self) }
                // Its fans wait for the same conversions (W3, K11).
                if !on, !choices.dismissed.contains(.fansOff) { plans += [fansOff(tweaks[.fansOff] ?? StandardTweak(), items, fans)].compactMap(\.self) }
            }
            if let on = Self.isOccupied(group) {
                if !on { plans += fanHours(tweaks, items, fans, dismissed: false) }
                plans += adds(on: on, dismissed: false, tweaks, items, fans)
            }
        }
        return plans
    }

    /// The ones that were dismissed and could be there again (H16).
    func dismissedRows() -> [StandardPlan] { allDismissedRows().filter(canRun) }

    private func allDismissedRows() -> [StandardPlan] {
        withOutside(otherDismissedRows(), [:], dismissed: true) + lockRows([:], dismissed: true).map(\.withShownNames)
    }

    /// With what Outside's template adds, which needs no sensor (F3.38, E8).
    private func withOutside(_ plans: [StandardPlan], _ tweaks: [StandardRow: StandardTweak], dismissed: Bool) -> [StandardPlan] {
        guard isOutside, !templates.isUnedited else { return plans }
        var plans = plans
        addTypes(to: &plans, tweaks, items, dismissed: dismissed)
        return plans.map(\.withShownNames)
    }

    private func otherDismissedRows() -> [StandardPlan] {
        guard !isOnlyLocks else { return [] }
        if hasDay { return bedroomRows(dismissed: true).map { sayingWhoFollows($0).withShownNames } }
        let items = items, byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), fans = fanLook(items)
        return Self.groups(room.automations).flatMap { group, members -> [StandardPlan] in
            var plans = members.compactMap { byID[$0.id] }.filter(isLeftToHome).map { convert($0, items) }
            guard let on = Self.isOccupied(group) else { return plans }
            if choices.dismissed.contains(.lights(on: on)) { plans += [lights(on: on, StandardTweak(), items)].compactMap(\.self) }
            if !on {
                if choices.dismissed.contains(.fansOff) { plans += [fansOff(StandardTweak(), items, fans)].compactMap(\.self) }
                plans += fanHours([:], items, fans, dismissed: true)
            }
            return plans + adds(on: on, dismissed: true, [:], items, fans)
        }
    }

    /// The row as it is now, for its tap.
    func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) -> StandardPlan? {
        if let edit = row.edit { return breakPlan(edit) }
        return rows([row: tweak]).first { $0.row == row }
    }

    /// Locked by someone's own choice while its actions are the Home app's: it's changed there (H11).
    func isLeftToHome(_ item: Item) -> Bool { item.lock == .locked && choices.locks[item.id] == true && canConvert(item) }

    /// The list's groups in order, empty ones included. The one for the lights comes first in its
    /// group, then the one for the fans.
    static func groups(_ automations: [RoomAutomation], isSecond: (RoomAutomation) -> Bool = { _ in false }, isFirst: (RoomAutomation) -> Bool = { _ in false }) -> [(group: RoomAutomation.Group, automations: [RoomAutomation])] {
        let sections = AutomationLogic.sections(automations)
        return RoomAutomation.Group.allCases.map { group in
            let members = sections.first { $0.group == group }?.automations ?? []
            let rest = members.filter { !isFirst($0) }
            return (group, members.filter(isFirst) + rest.filter(isSecond) + rest.filter { !isSecond($0) })
        }
    }

    /// Whether the group's automations start as someone comes in, or as the room empties; nil for the others.
    static func isOccupied(_ group: RoomAutomation.Group) -> Bool? {
        switch group {
        case .someoneHere: true
        case .empty: false
        case .time, .buttons, .other: nil
        }
    }

    /// Whether this starts with one of the room's occupancy sensors, or in a bedroom the motion of one, and
    /// at which change.
    func isOccupied(_ start: AutomationDraft.Start) -> Bool? {
        guard case .presence(let sensor, let detected, _) = start, presence.contains(sensor) else { return nil }
        return detected
    }

    /// The standard one that does all a stopped one did, which says so on its row (H4).
    func replacement(for item: Item, _ items: [Item]) -> StandardKind? {
        guard !item.isInUse, let on = isOccupied(item.draft.start), !item.draft.steps.isEmpty, item.now.alsoSets.isEmpty, item.now.securing.isEmpty, !item.now.hasUnread else { return nil }
        // Its lights, or its fans (W3), or a bedroom's part of the day (F3a).
        let bedrooms: [StandardKind] = !hasDay ? [] : on ? [.darkLights, .occupied, .secondaryLights] : [.vacant]
        return ([.lights(on: on), .fansOff] + bedrooms).lazy.compactMap { kind in items.first { $0.id != item.id && $0.kind == kind && $0.now.isEnabled } }.first { standard in
            item.draft.steps.allSatisfy { step in step.turnsOn == on && standard.draft.steps.contains { $0.channelID == step.channelID && $0.turnsOn == on } }
        }?.kind
    }

    // MARK: New devices (H12 to H15)

    /// Everything a look at the room can know a light, fan, purifier or humidifier by: its
    /// services and accessories, hidden ones, plugs and switches included, so showing one, or
    /// showing it as something else, doesn't make it new. An accessory that hasn't said what it is
    /// yet counts too.
    static func deviceIDs(_ room: RoomSnapshot) -> Set<String> {
        (room.lights + room.air).reduce(into: Set(room.fixtures.map(\.id) + room.accessoryIdentities.map(\.id.uuidString))) { ids, device in
            ids.formUnion(owners(device) + device.channels.map(\.id))
        }
    }

    /// A fan's row has an ID of its own ("<accessory>-air"), so its accessory's counts beside it.
    private static func owners(_ device: Device) -> [String] { [device.id, FanLight.accessoryID(device)] + device.sourceAccessoryIDs }

    /// What's kept about a new device, for each change of the sensor.
    static func key(_ device: String, on: Bool) -> String { "\(on ? "on" : "off")/\(device)" }

    private func isNew(_ channels: [String]) -> Bool {
        guard let known = choices.known else { return false }
        let owners = (room.lights + room.air).filter { $0.channels.contains { channels.contains($0.id) } }.flatMap(Self.owners)
        return !channels.isEmpty && known.isDisjoint(with: channels + owners)
    }

    /// A new device: its first service, its name, all its services, and whether it's a light.
    struct Newcomer {
        var id: String
        var name: String
        var channels: [String]
        var light: SuggestionLight?
        var target: AutomationVocabulary.Target?
        /// The times a fan was left on, whether it's new or not (W3, K14).
        var leftOn: FanLeftOn?

        var isFan: Bool { leftOn != nil || (target?.shownAs ?? target?.kind) == .fan }
    }

    func isAir(_ target: AutomationVocabulary.Target) -> Bool {
        [.fan, .purifier, .humidifier].contains(target.shownAs ?? target.kind) && !lights.contains { $0.channelIDs.contains(target.id) }
    }

    private var newcomers: [Newcomer] {
        guard choices.known != nil else { return [] }
        return lights.filter { isNew($0.channelIDs) }.map { Newcomer(id: $0.id, name: $0.name, channels: $0.channelIDs, light: $0) }
            + vocabulary.targets.filter { !$0.hidden && isAir($0) && isNew([$0.id]) }.map { Newcomer(id: $0.id, name: $0.name, channels: [$0.id], target: $0) }
    }

    /// Where a new light goes, and a new fan, purifier or humidifier (H13); nil with none or several.
    /// Once the room has Turn Off Fans, that's where a fan goes and nothing else does (W3, K15).
    private func home(for device: Newcomer, on: Bool, _ items: [Item]) -> Item? {
        if hasDay, let found = bedroomHome(for: device, on: on, items) { return found.item }
        let isFansOff = !on && device.light == nil && device.isFan && items.contains { $0.kind == .fansOff }
        let same = items.filter { item in
            guard item.isInUse, item.lock == .unlocked, isOccupied(item.draft.start) == on else { return false }
            if device.light != nil { return item.kind == .lights(on: on) }
            if isFansOff || item.kind == .fansOff { return isFansOff && item.kind == .fansOff }
            return item.draft.steps.contains { step in vocabulary.target(step.channelID).map(isAir) ?? false }
        }
        return same.count == 1 ? same.first : nil
    }

    /// Those its automation sets already, however that came about: they aren't new any more (H12).
    var settled: Set<String> {
        let items = items, new = newcomers
        guard !new.isEmpty else { return [] }
        return [true, false].reduce(into: []) { keys, on in
            for device in new {
                guard let item = home(for: device, on: on, items), item.draft.steps.contains(where: { device.channels.contains($0.channelID) }) else { continue }
                keys.insert(Self.key(device.id, on: on))
            }
        }
    }

    func adds(on: Bool, dismissed: Bool, _ tweaks: [StandardRow: StandardTweak], _ items: [Item], _ fans: FanLook) -> [StandardPlan] {
        var found: [(item: Item, devices: [Newcomer])] = []
        // Never on for someone coming in (F3k, L3).
        let night = on ? nightChannels : [], resting = on ? restingLights(items) : []
        let leftOn = on ? [] : fansToAdd(items, fans)
        for device in leftOn + newcomers.filter({ new in !leftOn.contains { $0.id == new.id } }) {
            let key = Self.key(device.id, on: on)
            guard isOffered(device, on: on), night.isDisjoint(with: device.channels), !resting.contains(device.id),
                  // Dismissed as a light that's left on, it isn't asked about again as a new one (F43, L4).
                  on || !choices.leftAlone.contains(StandardAsk.vacant.key(device.id)) else { continue }
            // A fan that was left on is asked about again (W3, K14). A new one that Turn Off Fans' own
            // row is about isn't asked about twice (K15).
            guard device.leftOn != nil || !choices.handled.contains(key), !(!on && isInFansOff(device, items, fans)), choices.dismissedDevices.contains(key) == dismissed,
                  // One that's paused or has to be converted first waits for that.
                  let item = home(for: device, on: on, items), item.now.isEnabled, !needsConverting(item),
                  // Nothing goes into one that could run after bedtime (K20 to K22), nor a fan that's
                  // turned on in the evening while it runs (K14).
                  item.kind != .fansOff && !(isBedroom && !on && device.isFan) || canGrow(item) && turnsOn(device.channels, within: item) == nil,
                  !item.draft.steps.contains(where: { device.channels.contains($0.channelID) }) else { continue }
            if let index = found.firstIndex(where: { $0.item.id == item.id }) { found[index].devices.append(device) } else { found.append((item, [device])) }
        }
        return found.map { add($0.devices, to: $0.item, on: on, tweaks[.add($0.item.id)] ?? StandardTweak()) }
    }

    private func add(_ devices: [Newcomer], to item: Item, on: Bool, _ tweak: StandardTweak) -> StandardPlan {
        var plan = StandardPlan(row: .add(item.id), group: on ? .someoneHere : .empty, under: item.id, roomID: room.id, roomName: room.name, tweak: tweak)
        // The level its other lights have, when that's one level (H14).
        let levels = Set(item.draft.steps.filter { step in step.turnsOn == true && lights.contains { $0.channelIDs.contains(step.channelID) } }.map(\.level))
        let level = levels.count == 1 ? levels.first ?? nil : nil
        var steps: [AutomationDraft.Step] = []
        for device in devices {
            var step = AutomationDraft.Step(channelID: device.id, on: on)
            if on, let light = device.light {
                step = usual(light, on: true, tweak)
                // One that's picked goes before the others' (F49, B4).
                // In a bedroom or an interior room it's the template's (F3.28, B15; F3.30, I11).
                if light.hasLevel, !isBedroom, !isInterior, editedLevel(templateRole(of: light, isAutomated: true).role) == nil, let level { step.level = tweak.levels[device.id] ?? level } else { plan.defaults.insert(device.id) }
            } else if on, var target = device.target {
                target.isOn = true
                step = AutomationOptions.currentStep(target)
                if let level = step.level, !(1...100).contains(level) { step.level = nil }
                plan.defaults.insert(device.id)
            }
            let isIncluded = tweak.lights[device.id] ?? true
            if isIncluded { steps.append(step) }
            plan.lights.append(.init(id: device.id, name: device.name, isIncluded: isIncluded, text: AutomationText.step(step, vocabulary), isLeftOn: device.leftOn != nil,
                                     level: on && device.light != nil ? step.level : nil))
        }
        if !steps.isEmpty {
            var draft = item.draft
            draft.steps += steps
            plan.changes = [.init(id: item.id, name: item.name, kind: .add, draft: draft)]
        }
        plan.basis = basis([item])
        plan.title = if devices.count == 1 { String(localized: "Add \(devices[0].name)") } else if devices.allSatisfy({ $0.light != nil }) {
            String(localized: "Add \(devices.count) Lights")
        } else if devices.allSatisfy(\.isFan) { String(localized: "Add \(devices.count) Fans") } else {
            String(localized: "Add \(devices.count) Devices")
        }
        plan.say = say(devices, item, on: on, plan)
        plan.isFound = devices.contains { $0.leftOn != nil }
        plan.subtitle = String(localized: "To \(StandardKind.shownName(item.listed, in: room.name, known: choices.standard))")
        return plan
    }

    private func say(_ devices: [Newcomer], _ item: Item, on: Bool, _ plan: StandardPlan) -> [String] {
        let who = Self.the(devices.map(\.name)), isOne = devices.count == 1
        let by = StandardKind.shownName(item.listed, in: room.name, known: choices.standard), when = when(item)
        guard on else {
            let left = devices.filter { $0.leftOn != nil }
            if !left.isEmpty {
                return [Self.leftOn(left.map { ($0.name, $0.leftOn ?? FanLeftOn()) }), isOne ? String(localized: "\(by) can turn it off too, \(when).") : String(localized: "\(by) can turn them off too, \(when).")]
            }
            if isOne, isNeverTurnedOff(devices[0].channels) {
                return [String(localized: "\(who) is new in this room, and nothing turns it off."), String(localized: "\(by) can, \(when).")]
            }
            return isOne ? [String(localized: "\(who) is new in this room."), String(localized: "\(by) can turn it off too, \(when).")]
                : [String(localized: "\(who) are new in this room."), String(localized: "\(by) can turn them off too, \(when).")]
        }
        guard isOne, let text = plan.lights.first?.text else {
            return [String(localized: "\(who) are new in this room."), String(localized: "\(by) can turn them on too, \(when).")]
        }
        return [String(localized: "\(who) is new in this room."), String(localized: "\(by) can turn it on too, \(when)."), String(localized: "It sets \(text).")]
    }

    /// "6 AM to 8:10 PM", "after sunset", with whatever else has to hold.
    private func when(_ item: Item) -> String {
        let hours = SuggestionText.stretches(item.draft.conditions)
        let others = OnlyIf(item.draft.conditions).others.map { item.draft.conditions[$0] }.compactMap { condition -> String? in
            switch condition {
            case .between: nil
            case .outside(let from, let to): SuggestionText.notDuring(from, to)
            case .dark(true): String(localized: "after sunset")
            default: String(localized: "only if \(AutomationText.condition(condition, vocabulary))")
            }
        }
        let parts = [hours].compactMap(\.self) + others
        return parts.isEmpty ? String(localized: "at any hour") : parts.joined(separator: ", ")
    }

    /// Whether it's certain that no automation in use turns it off.
    func isNeverTurnedOff(_ channels: [String]) -> Bool {
        home.automations.allSatisfy { automation in
            guard automation.isEnabled || automation.pausedUntil != nil else { return true }
            return automation.hasStart && !automation.hasUnread && !automation.draft.steps.contains { channels.contains($0.channelID) && $0.turnsOn == false }
        }
    }

    // MARK: What a row covers (H9)

    /// The usage suggestions a setup row, a new device's row or the standard automation does
    /// already: the same start, and any of the same lights. A light the row starts with left out
    /// isn't one of them, so what's suggested about it still shows. One that would convert a
    /// Home-made automation waits for that one's own row (H11).
    /// `on`: only what's done already for that change of the sensor.
    func covered(_ suggestions: [Suggestion], on only: Bool? = nil) -> Set<UUID> {
        let open = suggestions.filter { $0.isOpen && $0.roomID == room.id }
        // The rows of a room that only senses motion do nothing a suggestion would (F30, M7; F3.30, I7).
        guard !open.isEmpty, !isMotionRoom, !isOnlyLocks else { return [] }
        // Each came from the room looking empty all along (F46). Nothing does them already, though.
        if isSilent, only == nil { return Set(open.map(\.id)) }
        let items = items
        struct Side {
            var standard: Item?
            /// The lights of the row that's waiting, and of new devices' rows.
            var waiting: Set<String> = []
            var added: Set<String> = []
        }
        func side(_ on: Bool) -> Side {
            var side = Side(standard: items.first { $0.kind == .lights(on: on) })
            if hasDay {
                side.standard = items.first { $0.kind == (on ? .darkLights : .vacant) } ?? side.standard
                let kind: StandardKind = on ? .darkLights : .vacant
                // Once the vacant one was dismissed it's still there for another light (F43, L6).
                let isDismissed = choices.dismissed.contains(kind)
                if let row = on ? (isDismissed ? nil : darkLights(StandardTweak(), items)) : oneVacant(StandardTweak(), items, for: isDismissed ? .newLights : .all) {
                    side.waiting = Set(row.lights.filter(\.isIncluded).map(\.id)).union(lights.filter { light in row.lights.contains { $0.id == light.id && $0.isIncluded } }.flatMap(\.channelIDs))
                }
                if on, isBedroom, let dark = darkOne(items), let row = moveLights(StandardTweak(), into: dark, items, dismissed: false) {
                    let ids = Set(row.lights.map(\.id))
                    side.waiting.formUnion(ids.union(lights.filter { ids.contains($0.id) }.flatMap(\.channelIDs)))
                }
                side.added = Set(adds(on: on, dismissed: false, [:], items, FanLook()).flatMap { $0.lights.map(\.id) })
                return side
            }
            // Behind a Convert row it still waits.
            if side.standard == nil, !choices.dismissed.contains(.lights(on: on)), let row = lights(on: on, StandardTweak(), items) {
                let included = Set(row.lights.filter(\.isIncluded).map(\.id))
                side.waiting = Set(lights.filter { included.contains($0.id) }.flatMap(\.channelIDs))
            }
            side.added = Set(adds(on: on, dismissed: false, [:], items, FanLook()).flatMap { $0.lights.map(\.id) })
            return side
        }
        let sides = [true: side(true), false: side(false)], night = nightChannels
        // A bedroom's secondary lights have one that turns them on (F3k, L11).
        let own = isBedroom ? items.first { $0.kind == .secondaryLights && $0.isInUse } : nil
        let secondaryID = own?.id, secondary = Set(own?.draft.steps.map(\.channelID) ?? [])
        // A bedroom's Home-made ones have a row only when a part of its day needs one (F3a, T11).
        let moves: Set<String>? = hasDay ? Set(rows().compactMap { if case .convert(let id) = $0.row { id } else { nil } }) : nil
        return Set(open.filter { suggestion in
            guard let draft = suggestion.draft else { return false }
            if only == nil, draft.isMoving, items.contains(where: { $0.id == draft.automationID && needsConverting($0) && moves?.contains($0.id) != false }) { return true }
            guard let on = isOccupied(draft, items), only == nil || only == on, let side = sides[on] else { return false }
            let lights = Set(draft.facts.flatMap(\.light.channelIDs))
            // From before the light was a night light (F3k, L3).
            if on, !lights.isDisjoint(with: night) || !lights.isDisjoint(with: secondary) && draft.automationID != secondaryID { return true }
            if !lights.isDisjoint(with: side.waiting) || !lights.isDisjoint(with: side.added) { return true }
            guard let standard = side.standard, draft.automationID != standard.id else { return false }
            return standard.draft.steps.contains { lights.contains($0.channelID) }
        }.map(\.id))
    }

    /// The change of the room's sensor that what it's about starts with; nil for any other start,
    /// or a scene that also runs from one.
    private func isOccupied(_ draft: SuggestionDraft, _ items: [Item]) -> Bool? {
        for change in draft.changes {
            switch change {
            case .new(let start, _, _): return isOccupied(start)
            case .add(let id, _), .hours(let id, _), .turnOn(let id): return items.first { $0.id == id }.flatMap { isOccupied($0.draft.start) }
            case .scene(let id, _):
                let runners = home.scenes.first { $0.id == id }?.runBy ?? []
                let starts = Set(runners.map { id in home.automations.first { $0.id == id }.flatMap { isOccupied($0.draft.start) } })
                return starts.count == 1 ? starts.first ?? nil : nil
            }
        }
        return nil
    }
}
