import Foundation

// F3.38 - Room Template Editor: what the rooms' suggestions start from, by template and rule. Only what someone
// changed is kept, so with nothing edited every room gets exactly the rows it had (E7), and a default that a later
// build changes reaches the rest. Pure: `RoomTemplateStore` keeps it, and nothing here writes to Apple Home (E12).

/// The page's tabs: the whole home, then the four templates (E1).
nonisolated enum TemplatePage: String, CaseIterable, Identifiable, Sendable {
    case home, bedroom, common, interior, outside

    var id: Self { self }

    /// The iPad's list has room for the section's own name.
    var name: String { group?.name ?? String(localized: "Whole Home") }
    var shortName: String {
        switch self {
        case .home: String(localized: "Home")
        case .bedroom: String(localized: "Bedrooms")
        case .common: String(localized: "Common")
        case .interior: String(localized: "Interior")
        case .outside: String(localized: "Outside")
        }
    }

    var group: RoomTemplateGroup? {
        switch self {
        case .home: nil
        case .bedroom: .bedroom
        case .common: .common
        case .interior: .interior
        case .outside: .outside
        }
    }
}

/// A part of the day a template says something about, in the room timeline's order.
nonisolated enum TemplatePart: String, CaseIterable, Hashable, Sendable {
    case leaving, occupied, sunset, vacant, bedtime

    var name: String {
        switch self {
        case .leaving: String(localized: "When Everyone Leaves")
        case .occupied: String(localized: "When Occupied")
        case .sunset: String(localized: "At Sunset")
        case .vacant: String(localized: "When Vacant")
        case .bedtime: String(localized: "Bedtime")
        }
    }
}

/// What a rule is for, where a room or the home may not have one (E3).
nonisolated enum TemplateDevice: CaseIterable, Sendable {
    case light, fan, purifier, humidifier, plug, shade, lock, garage
    /// A door sensor, which some rules go by.
    case door
}

/// One value of a rule. The raw value is what's saved, so it never changes.
nonisolated enum TemplateValue: String, CaseIterable, Sendable {
    /// Percent. 0 is a common area's Usual Level: what the home sets the light to elsewhere.
    case level, speed
    case lux
    /// 1 on, 0 off.
    case turns
    /// A purifier: 1 Auto, 0 off.
    case auto
    /// 1 only while the TV is off, 0 whether or not it's on.
    case tv
    /// 1 only when it's dark, 0 at any light level.
    case dark
    /// Minutes after sunset.
    case after
    /// When the shades close, in minutes since midnight, 0 at sunset.
    case shut
    /// Minutes without motion.
    case gap
    /// When the main lights stop, in minutes since midnight.
    case end
}

/// One rule. The raw value is what's saved, so it never changes.
nonisolated enum TemplateRule: String, CaseIterable, Identifiable, Sendable {
    // When Occupied
    case mainLights, mainEnd, accentLights, motionOnly, door, purifiers, nightHumidifier
    // At Sunset
    case dusk, shades
    // When Vacant
    case lightsOff, vacantDoor, fansOff, purifiersAuto, humidifiersOff, dayStart
    // Device types that can be added (E8)
    case fansOn, plugsOn, humidifiersOn, plugsSunset, plugsOff, lightsSunset, lightsBedtime
    // The whole home's (E10)
    case lockLeaving, garageLeaving, lockNight, garageNight

    var id: Self { self }

    var name: String {
        switch self {
        case .mainLights: String(localized: "Main Lights")
        case .mainEnd: String(localized: "Main Lights if the TV Can’t Be Read")
        case .accentLights, .dusk: String(localized: "Accent Lights")
        case .motionOnly: String(localized: "Rooms With Only Motion")
        case .door: String(localized: "Lights Wait for the Door")
        case .purifiers, .purifiersAuto: String(localized: "Purifiers")
        case .nightHumidifier: String(localized: "Humidifiers Only at Night")
        case .shades: String(localized: "Shades")
        case .lightsOff, .lightsSunset, .lightsBedtime: String(localized: "Lights")
        case .fansOff, .fansOn: String(localized: "Fans")
        case .humidifiersOff, .humidifiersOn: String(localized: "Humidifiers")
        case .vacantDoor: String(localized: "Keep Lights On When the Door Is Shut")
        case .dayStart: String(localized: "Run Again as the Day Starts")
        case .plugsOn, .plugsSunset, .plugsOff: String(localized: "Plugs")
        case .lockLeaving, .lockNight: String(localized: "Lock Doors")
        case .garageLeaving, .garageNight: String(localized: "Close Garage Doors")
        }
    }

    var device: TemplateDevice? {
        switch self {
        case .mainLights, .mainEnd, .accentLights, .motionOnly, .dayStart, .dusk, .lightsOff, .lightsSunset, .lightsBedtime: .light
        case .fansOff, .fansOn: .fan
        case .purifiers, .purifiersAuto: .purifier
        case .nightHumidifier, .humidifiersOff, .humidifiersOn: .humidifier
        case .plugsOn, .plugsSunset, .plugsOff: .plug
        case .shades: .shade
        case .door, .vacantDoor: .door
        case .lockLeaving, .lockNight: .lock
        case .garageLeaving, .garageNight: .garage
        }
    }

    /// The values it has, as its chips show them.
    func values(on page: TemplatePage) -> [TemplateValue] {
        switch self {
        // A bedroom's or a common area's can have a TV. An interior room never does.
        case .mainLights: page == .interior ? [.level, .lux] : [.level, .lux, .tv]
        case .mainEnd: [.end]
        case .accentLights: [.level, .dark]
        case .motionOnly: [.gap]
        case .purifiers: [.speed]
        case .dusk: [.after]
        case .shades: [.shut]
        case .purifiersAuto: [.auto]
        case .fansOn: [.turns, .speed]
        case .fansOff, .humidifiersOff, .plugsOn, .humidifiersOn, .plugsSunset, .plugsOff, .lightsSunset, .lightsBedtime: [.turns]
        case .door, .vacantDoor, .nightHumidifier, .lightsOff, .dayStart, .lockLeaving, .garageLeaving, .lockNight, .garageNight: []
        }
    }

    /// Today's, from where it always was. The one place that says so (E7).
    func usual(_ value: TemplateValue, on page: TemplatePage) -> Int {
        switch value {
        case .level: page == .common ? 0 : self == .accentLights ? BedroomTemplate.accentLevel : BedroomTemplate.mainLevel
        case .speed: self == .fansOn ? 30 : StandardRoom.quietSpeed
        case .lux: Int(BedroomTemplate.lux)
        case .turns: [.fansOn, .plugsOn, .humidifiersOn, .plugsSunset, .lightsSunset].contains(self) ? 1 : 0
        case .auto, .tv: 1
        case .dark, .after, .shut: 0
        case .gap: RoomDayUse.Rule.motionGap
        case .end: StandardRoom.mainEnd.minutes
        }
    }
}

nonisolated extension TemplatePage {
    /// The parts of the day it has.
    var parts: [TemplatePart] {
        switch self {
        case .home: [.leaving, .bedtime]
        case .bedroom: [.occupied, .sunset, .vacant, .bedtime]
        case .common, .interior: [.occupied, .sunset, .vacant]
        case .outside: [.sunset, .bedtime]
        }
    }

    /// The rules a part has until one is removed.
    func rules(in part: TemplatePart) -> [TemplateRule] {
        switch (self, part) {
        case (.home, .leaving): [.lockLeaving, .garageLeaving]
        case (.home, .bedtime): [.lockNight, .garageNight]
        case (.bedroom, .occupied): [.mainLights, .accentLights, .door, .purifiers, .nightHumidifier]
        case (.common, .occupied): [.mainLights, .mainEnd, .accentLights, .purifiers]
        case (.interior, .occupied): [.mainLights, .accentLights, .motionOnly, .purifiers]
        case (.bedroom, .sunset), (.common, .sunset), (.interior, .sunset): [.dusk, .shades]
        case (.bedroom, .vacant): [.lightsOff, .vacantDoor, .fansOff, .purifiersAuto, .humidifiersOff, .dayStart]
        // Those two are part of Vacant in every room with a day already, so the page says so (E7).
        case (.common, .vacant), (.interior, .vacant): [.lightsOff, .purifiersAuto, .humidifiersOff]
        default: []
        }
    }

    /// The device types that can be added there (E8).
    func types(in part: TemplatePart) -> [TemplateRule] {
        switch (self, part) {
        case (.bedroom, .occupied), (.common, .occupied), (.interior, .occupied): [.fansOn, .plugsOn, .humidifiersOn]
        case (.bedroom, .sunset), (.common, .sunset), (.interior, .sunset): [.plugsSunset]
        case (.bedroom, .vacant): [.plugsOff]
        case (.common, .vacant), (.interior, .vacant): [.fansOff, .plugsOff]
        case (.outside, .sunset): [.lightsSunset]
        case (.outside, .bedtime): [.lightsBedtime]
        default: []
        }
    }

    /// Whether it has the rule with nothing edited; nil where it can't have it.
    func starts(with rule: TemplateRule) -> Bool? {
        // Its default is a value of its own (F3.37).
        if rule == .vacantDoor { return self == .bedroom ? BedroomTemplate.vacantWaitsForDoor : nil }
        if parts.contains(where: { rules(in: $0).contains(rule) }) { return true }
        return parts.contains { types(in: $0).contains(rule) } ? false : nil
    }
}

/// What was changed, each with when, so two devices' changes come together value by value (E11).
nonisolated struct RoomTemplates: Codable, Equatable, Sendable {
    /// Goes up when an older version couldn't read what this writes.
    static let current = 1

    struct Entry: Codable, Equatable, Sendable {
        /// Nil is back to the default.
        var value: Int?
        /// Seconds since 1970.
        var at: Int
    }

    private(set) var version = current
    /// By "bedroom/mainLights/level", and "bedroom/shades/on" for whether the rule is there. One this version doesn't
    /// know stays as it is.
    private(set) var entries: [String: Entry] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        guard version == Self.current else { throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "another version") }
        entries = try values.decode([String: Entry].self, forKey: .entries)
    }

    private static func key(_ page: TemplatePage, _ rule: TemplateRule, _ value: TemplateValue?) -> String { "\(page.rawValue)/\(rule.rawValue)/\(value?.rawValue ?? "on")" }

    /// Nothing is other than its default.
    var isUnedited: Bool { entries.values.allSatisfy { $0.value == nil } }

    /// The changed value; nil at the default.
    func edited(_ page: TemplatePage, _ rule: TemplateRule, _ value: TemplateValue) -> Int? {
        entries.isEmpty ? nil : entries[Self.key(page, rule, value)]?.value
    }

    func value(_ page: TemplatePage, _ rule: TemplateRule, _ value: TemplateValue) -> Int { edited(page, rule, value) ?? rule.usual(value, on: page) }

    func has(_ page: TemplatePage, _ rule: TemplateRule) -> Bool {
        guard let starts = page.starts(with: rule) else { return false }
        return entries.isEmpty ? starts : entries[Self.key(page, rule, nil)]?.value.map { $0 != 0 } ?? starts
    }

    /// Whether anything of this template was changed, for Reset This Template.
    func isEdited(_ page: TemplatePage) -> Bool { entries.contains { $0.key.hasPrefix(page.rawValue + "/") && $0.value.value != nil } }

    // MARK: Changing it

    /// `new`: nil for the default, which is also what a value that is the default is kept as.
    mutating func set(_ page: TemplatePage, _ rule: TemplateRule, _ value: TemplateValue, to new: Int?, at now: Date) {
        keep(new == rule.usual(value, on: page) ? nil : new, Self.key(page, rule, value), now)
    }

    /// A removed rule keeps its values, for when it's put back.
    mutating func set(_ page: TemplatePage, _ rule: TemplateRule, isOn: Bool, at now: Date) {
        guard let starts = page.starts(with: rule) else { return }
        keep(isOn == starts ? nil : isOn ? 1 : 0, Self.key(page, rule, nil), now)
    }

    mutating func reset(_ page: TemplatePage, at now: Date) {
        for (key, entry) in entries where key.hasPrefix(page.rawValue + "/") && entry.value != nil { keep(nil, key, now) }
    }

    private mutating func keep(_ value: Int?, _ key: String, _ now: Date) {
        let was = entries[key]
        guard was?.value != value else { return }
        // Always after what it takes the place of, whatever the other device's clock said.
        entries[key] = Entry(value: value, at: max(Int(now.timeIntervalSince1970), (was?.at ?? 0) + 1))
    }

    /// Both devices' changes: for each value the later one. The same either way round.
    func merged(with other: RoomTemplates) -> RoomTemplates {
        var merged = self
        merged.entries.merge(other.entries) { mine, theirs in
            (mine.at, mine.value ?? -1) >= (theirs.at, theirs.value ?? -1) ? mine : theirs
        }
        return merged
    }
}

// MARK: - In a room

nonisolated extension StandardRoom {
    /// The template its suggestions go by (E6): what it is to them, not the section its card was moved to.
    var page: TemplatePage { isOutside ? .outside : isBedroom ? .bedroom : isInterior ? .interior : .common }

    /// Nil with the default, so an unedited template changes nothing.
    func edited(_ rule: TemplateRule, _ value: TemplateValue) -> Int? { templates.isUnedited ? nil : templates.edited(page, rule, value) }
    /// Its template had the rule, and someone removed it (E9).
    func lacks(_ rule: TemplateRule) -> Bool {
        guard !templates.isUnedited else { return false }
        let page = page
        return page.starts(with: rule) == true && !templates.has(page, rule)
    }
    /// Someone added the device type (E8).
    func gains(_ rule: TemplateRule) -> Bool {
        guard !templates.isUnedited else { return false }
        let page = page
        return page.starts(with: rule) == false && templates.has(page, rule)
    }

    // MARK: Its values

    /// How bright one of these comes on in a bedroom or an interior room.
    func templateLevel(_ role: LightRole) -> Int { editedLevel(role) ?? BedroomTemplate.level(for: role) }
    func editedLevel(_ role: LightRole) -> Int? { edited(BedroomTemplate.isAccent(role) ? .accentLights : .mainLights, .level) }
    /// Dark is below this.
    var templateLux: Double { edited(.mainLights, .lux).map(Double.init) ?? BedroomTemplate.lux }
    var templateSpeed: Int { edited(.purifiers, .speed) ?? Self.quietSpeed }
    var templateGap: Int { edited(.motionOnly, .gap) ?? RoomDayUse.Rule.motionGap }
    /// When the main lights stop where there's a TV that can't be read.
    var templateEnd: TimeOfDay { edited(.mainEnd, .end).map(RoomDayUse.time) ?? Self.mainEnd }
    /// The times that say so on an automation: it may have been made before the value was changed.
    var mainEnds: Set<TimeOfDay> { [Self.mainEnd, templateEnd] }
    /// The accent lights wait for the dark too.
    var accentsInDark: Bool { edited(.accentLights, .dark) == 1 }
    /// The main lights only come on while the TV is off.
    var goesByTV: Bool { edited(.mainLights, .tv) != 0 }
    /// When the shades close; nil at sunset.
    func shut(_ tweak: StandardTweak) -> TimeOfDay? { tweak.time ?? (tweak.isAtSunset ? nil : edited(.shades, .shut).map(RoomDayUse.time)) }
    /// A purifier goes off as the room empties, not to Auto.
    var turnsPurifiersOff: Bool { edited(.purifiersAuto, .auto) == 0 }

    // MARK: Which lights and devices

    /// The services of those that may not.
    var removedLights: Set<String> { templates.isUnedited ? [] : Set(lights.filter { !mayComeOn($0) }.flatMap(\.channelIDs)) }

    /// Whether a row may turn it on: not one of a kind whose rule was removed (E9).
    func mayComeOn(_ light: SuggestionLight) -> Bool {
        guard !templates.isUnedited else { return true }
        return !lacks(BedroomTemplate.isAccent(templateRole(of: light, isAutomated: true).role) ? .accentLights : .mainLights)
    }

    /// Whether what empties the room turns these off, as it always did. A type that was added, or is turned on
    /// instead, is `typed`'s.
    var turnsFansOff: Bool { !lacks(.fansOff) && edited(.fansOff, .turns) != 1 }
    var turnsHumidifiersOff: Bool { !lacks(.humidifiersOff) && edited(.humidifiersOff, .turns) != 1 }

    /// Whether a new device is still offered for this change of the sensor (H12): not one whose rule was removed, nor one
    /// an added type is about already.
    func isOffered(_ device: Newcomer, on: Bool) -> Bool {
        guard !templates.isUnedited else { return true }
        if let light = device.light { return on ? mayComeOn(light) : !lacks(.lightsOff) }
        if device.isFan { return on ? !gains(.fansOn) : turnsFansOff && !gains(.fansOff) }
        return switch device.target?.shown {
        case .purifier: !lacks(on ? .purifiers : .purifiersAuto)
        case .humidifier: on ? !gains(.humidifiersOn) : turnsHumidifiersOff
        default: true
        }
    }
}
