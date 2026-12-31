import Foundation

// F3a - Bedroom Template: a bedroom's automations along its day (T1 to T6). Pure: what's on the
// rail, in what order, worked out from the room's own list so nothing is left out or shown twice.

/// When a bedroom's day starts, and what says so (T5).
nonisolated struct BedroomWakeUp: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// The Good Morning automation.
        case goodMorning
        /// When its Good Morning scene is usually run by hand (F3b, R4).
        case runs
        /// The start most of the automations for someone here, or no one, have.
        case shared
        case usual
    }

    var time: TimeOfDay
    var source: Source

    static let usual = TimeOfDay(hour: 6, minute: 0)

    /// When the first light was turned on between 5 and 10 AM, on each of these days that has one, in
    /// minutes since midnight (T7). One already on when recording began says nothing.
    static func firstLights(_ runs: [UsageRun], days: [UsageDate], calendar: Calendar) -> [Int] {
        days.compactMap { day in
            runs.filter { $0.changed && day.range.contains($0.start) }.compactMap { run -> Int? in
                let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(run.start)))
                let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                return (5 * 60..<10 * 60).contains(minutes) ? minutes : nil
            }.min()
        }
    }
}

/// When a Good Morning scene that's run by hand usually runs (F3b, R3): the middle of the first run
/// each day, from the runs the recorder keeps. One time for every day of the week.
nonisolated struct BedroomMorning: Equatable, Hashable, Sendable {
    /// Its scene, by HomeKit's ID.
    var sceneID: String
    var time: TimeOfDay
    /// How many of the days had a run.
    var days: Int

    /// How far back it looks, how many of the days have to have a run, and which hours count.
    static let lookBack = 28, leastDays = 5, hours = 4 * 60..<BedroomDay.noon

    /// Nil while fewer days than that have one, which says nothing.
    static func usual(_ scene: String, _ runs: [UsageSceneRun], days: [UsageDate], calendar: Calendar) -> BedroomMorning? {
        let firsts = days.compactMap { day in
            runs.filter { day.range.contains($0.at) }.compactMap { run -> Int? in
                let parts = calendar.dateComponents([.hour, .minute], from: run.date), minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                return hours.contains(minutes) ? minutes : nil
            }.min()
        }
        guard let time = StandardRoom.middle(of: firsts, least: leastDays) else { return nil }
        // Rounded up to noon, it wouldn't be a morning any more.
        return BedroomMorning(sceneID: scene, time: time.minutes < BedroomDay.noon ? time : TimeOfDay(hour: 11, minute: 55), days: firsts.count)
    }
}

/// When the room's bedtime scene is usually run (F3c, N6): the first run of each night from 5 PM to
/// 5:59 AM, over the last 28 nights, and the middle one of those. Only offered, never saved by itself.
nonisolated struct BedroomNight: Equatable, Sendable {
    var time: TimeOfDay
    /// How many of the nights had a run.
    var nights: Int

    static let lookBack = 28, leastNights = 5

    /// Nil while fewer nights than that have one.
    static func usual(_ runs: [UsageSceneRun], now: Date, calendar: Calendar) -> BedroomNight? {
        let today = calendar.startOfDay(for: now)
        var firsts: [Int: Int] = [:]
        for run in runs {
            let parts = calendar.dateComponents([.hour, .minute], from: run.date), minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            // Past midnight it's still the night before.
            guard run.date <= now, RoomBedtime.isPossible(minutes),
                  let evening = calendar.date(byAdding: .day, value: minutes < FanDay.start ? -1 : 0, to: calendar.startOfDay(for: run.date)),
                  let back = calendar.dateComponents([.day], from: evening, to: today).day, (0..<lookBack).contains(back) else { continue }
            firsts[back] = min(firsts[back] ?? .max, FanDay.since(minutes))
        }
        guard let middle = StandardRoom.middle(of: Array(firsts.values), least: leastNights) else { return nil }
        // Rounded up to 6 AM, it wouldn't be a night any more.
        let time = FanDay.time(middle.minutes)
        return BedroomNight(time: RoomBedtime.isPossible(time.minutes) ? time : TimeOfDay(hour: 5, minute: 55), nights: firsts.count)
    }

    /// "Usually around 9:40 PM."
    var text: String { String(localized: "Usually around \(SuggestionText.time(time)).") }
}

nonisolated struct BedroomDay: Equatable, Sendable {
    static let noon = 12 * 60
    /// The sunset moves through the year, and this is as early as one gets.
    static let earliestSunset = 16 * 60

    /// Today's times at the saved place.
    struct Sun: Equatable, Sendable {
        var rise: TimeOfDay
        var set: TimeOfDay

        init(rise: TimeOfDay, set: TimeOfDay) { (self.rise, self.set) = (rise, set) }

        /// Nil on a day the sun doesn't both rise and set.
        init?(_ place: HomeUsagePlace, on date: Date, calendar: Calendar) {
            guard case .light(let light) = HomeUsageSun.day(UsageDate(containing: date, calendar: calendar), place, calendar) else { return nil }
            func time(_ second: Int) -> TimeOfDay {
                let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(second)))
                return TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
            }
            self.init(rise: time(light.lowerBound), set: time(light.upperBound))
        }
    }

    enum Part: Hashable, Sendable {
        case goodMorning, someoneHere, empty, bedtime
        /// Others at a set time, by minute.
        case at(Int)
        /// Those a person starts, or a time that isn't known here.
        case other
        /// Those another device starts, after the timeline (F3.29, T16).
        case devices
        /// Sunrise or sunset, with what starts exactly then (F3n, O1).
        case sun(AutomationDraft.Sun)
        /// A break in the day (F3f, X9).
        case pause(String)
        /// When a room without a bedtime is first and last used (F3g, S2). Nothing runs then.
        case firstOccupied, lastOccupied
        /// The lights for whoever is there already as it gets dark (F3g, S8), where they start later than sunset.
        case dusk
        /// The row that closes the shades at a set time (F3.19, D2). Its automation stands with the others at that time.
        case shade
        /// A row that locks up at a time, or what one came to, by its place in the list (F3.32, W2). Its
        /// automation stands with the others at that time.
        case lock(String)
        /// The lights left on after the last motion: the row that turns them off, or its automation (F30, M8).
        case leftOn
        /// A scene that's run by hand, by its ID, when it usually is (F3.17, H1). Nothing runs then.
        case scene(String)
        /// From where an Occupied or Vacant automation with hours or a break starts, to where it ends (F3.29, T4).
        case stretch(DayStretch)
        /// The new automation that a hold on the line started (F3.29, T11).
        case draft
    }

    struct Stop: Equatable, Sendable, Identifiable {
        var part: Part
        /// Nil for All Day's.
        var time: TimeOfDay?
        var automations: [RoomAutomation] = []
        /// Which of its places this is for each automation, by ID: 0 for the first (F3f, X9; F3.29, T4).
        var sides: [String: Int] = [:]
        var pause: StandardRoom.DayBreak?
        /// A row that isn't added yet, or what one came to, is there too (F3n, O3).
        var isAwaited = false
        /// Sunrise or sunset with nothing at it: only the time (F3n, O5).
        var isMarker: Bool { if case .sun = part { automations.isEmpty && !isAwaited } else { false } }
        /// All Day and what other devices start are apart from the line (F3.29, T1, T16).
        var section: Section {
            switch part {
            case .someoneHere, .empty, .other: .allDay
            case .devices: .devices
            default: .line
            }
        }
        var id: Part { part }
    }

    /// The line's, in the order of the day, then All Day's, Occupied, Vacant and Other, and what other devices start.
    var stops: [Stop]
    var wakeUp: BedroomWakeUp
    /// Nil in a room that has none, which has these instead (F3g, S3).
    var bedtime: RoomBedtime?
    var ends: RoomDayEnds?

    /// Without those a device's popover lists, but for the ones to keep, such as one that's open (F3c, N7).
    /// Only those that devices start are ever there.
    func leavingOut(_ listed: Set<String>, except kept: Set<String> = []) -> BedroomDay {
        var day = self
        for index in day.stops.indices where day.stops[index].part == .devices { day.stops[index].automations.removeAll { listed.contains($0.id) && !kept.contains($0.id) } }
        day.stops.removeAll { $0.part == .devices && $0.automations.isEmpty }
        return day
    }

    /// Whether the line has today's sunset, for what starts then.
    var hasSunset: Bool { stops.contains { $0.part == .sun(.sunset) } }

    /// With the sunset's card there for a row that's waiting at it (F3n, O3).
    func awaitingSunset() -> BedroomDay {
        var day = self
        for index in day.stops.indices where day.stops[index].part == .sun(.sunset) { day.stops[index].isAwaited = true }
        return day
    }

    /// With a place for the rows at dusk, for the shades and for the lights left on, waiting or what they came to, and which place that
    /// is: the sunset's card, or their own while they're for later or a set time (F3n, O3, O4). None where today's
    /// sunset isn't known. `rows`: those of the three there are; `plans`: the room's, for when they'd start.
    func placing(_ rows: Set<StandardRow>, _ plans: [StandardPlan]) -> (day: BedroomDay, parts: [StandardRow: Part]) {
        var day = self, parts: [StandardRow: Part] = [:]
        if rows.contains(.dusk) {
            let offset = plans.first { $0.row == .dusk }?.sunsetOffset ?? 0
            day = day.addingDusk(after: offset)
            let part = offset == 0 ? Part.sun(.sunset) : .dusk
            if day.stops.contains(where: { $0.part == part }) { parts[.dusk] = part }
        }
        // At sunset, or where the one it goes into is (F3.38, E8).
        if rows.contains(.types(.sunset)) {
            day = day.stops.contains { $0.part == .dusk } ? day : day.awaitingSunset()
            parts[.types(.sunset)] = [Part.dusk, .sun(.sunset)].first { part in day.stops.contains { $0.part == part } }
        }
        if rows.contains(.closeShade) {
            if let time = plans.first(where: { $0.row == .closeShade })?.time {
                day = day.addingShade(at: time)
                parts[.closeShade] = .shade
            } else if hasSunset {
                day = day.awaitingSunset()
                parts[.closeShade] = .sun(.sunset)
            }
        }
        if rows.contains(.lightsLeftOn) {
            if !day.stops.contains(where: { $0.part == .leftOn }), let time = plans.first(where: { $0.row == .lightsLeftOn })?.time { day = day.inserting(Stop(part: .leftOn, time: time)) }
            if day.stops.contains(where: { $0.part == .leftOn }) { parts[.lightsLeftOn] = .leftOn }
        }
        return (day, parts)
    }

    /// With a place at dusk for a row that's waiting there, or for what one came to, unless there is one
    /// already or sunset isn't on the line (F3g, S8). `offset`: how long after sunset, in minutes (F3m, M4);
    /// at sunset itself that's the sunset's card (F3n, O3).
    func addingDusk(after offset: Int = 0) -> BedroomDay {
        guard offset != 0 else { return awaitingSunset() }
        guard !stops.contains(where: { $0.part == .dusk }), let sunset = stops.first(where: { $0.part == .sun(.sunset) })?.time else { return self }
        return inserting(Stop(part: .dusk, time: StandardBreak.time((sunset.minutes + offset) % 1440)))
    }

    /// What its row is called here. The one that gives the room its bedtime goes by what it's for
    /// (F3b, R7); its own name is on the open row, and everywhere else.
    func shownName(_ automation: RoomAutomation, in room: String, known: [String: StandardKind]) -> String {
        if stops.contains(where: { $0.part == .bedtime && $0.automations.contains { $0.id == automation.id } }) { return String(localized: "Get Ready for Bed") }
        return StandardKind.shownName(automation, in: room, known: known, isTimeline: true, isSplit: StandardKind.isSplit(stops.flatMap(\.automations), in: room, known: known))
    }
}

nonisolated extension StandardRoom {
    /// The room's automations along its day; nil where it has none (T1; F3g, S1).
    /// `scenes`: those run by hand that have a usual time, by ID, in the room's order (F3.17).
    func day(sun: BedroomDay.Sun?, scenes: [(id: String, time: TimeOfDay)] = []) -> BedroomDay? {
        guard hasDay else { return nil }
        let items = items, byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bedtime = isBedroom ? night.bedtime : nil, ends = bedtime == nil ? ends(items) : nil
        let wakeUp = ends.map { BedroomWakeUp(time: $0.first.time, source: .usual) } ?? wakeUp(items)
        // Only a bedroom has a Good Morning and a Bedtime.
        let mornings = bedtime == nil ? [] : Set(mornings(items).filter { Self.time($0) == wakeUp.time }.map(\.id))
        let nights = bedtime == nil ? [] : Set(items.filter { Self.time($0) == bedtime?.time && runsBedtime($0) }.map(\.id))

        // Each goes to one place, in the order the room lists them, but for one with hours or a break:
        // that's wherever it starts to run (F3.29, T4).
        let last = bedtime?.time ?? ends?.last.time ?? wakeUp.time, hours = SuggestionHours(from: wakeUp.time, to: last)
        var parts: [BedroomDay.Part: [RoomAutomation]] = [:]
        for automation in room.automations {
            var part = part(of: automation, byID[automation.id], mornings, nights, sun)
            // A second one stands with the others at its time.
            if case .at = part, byID[automation.id]?.kind == .lightsLeftOn, parts[.leftOn] == nil { part = .leftOn }
            let stretches = part == .someoneHere || part == .empty ? DayStretch.of(automation.draft?.conditions ?? [], isOccupied: part == .someoneHere, in: hours) : []
            for part in stretches.isEmpty ? [part] : stretches.map(BedroomDay.Part.stretch) { parts[part, default: []].append(automation) }
        }
        // The one that runs Vacant's scene at a time is in the When Vacant card that starts then, after it (F3.36, V9).
        for case .stretch(let stretch) in Array(parts.keys) where !stretch.isOccupied {
            let at = BedroomDay.Part.at(stretch.from.minutes), its = (parts[at] ?? []).filter { one in
                byID[one.id]?.kind == .vacantAtStart && parts[.stretch(stretch)]?.contains { $0.id == one.sharedWith } == true
            }
            guard !its.isEmpty else { continue }
            parts[.stretch(stretch), default: []] += its
            let rest = (parts[at] ?? []).filter { other in !its.contains { $0.id == other.id } }
            parts[at] = rest.isEmpty ? nil : rest
        }
        func stop(_ part: BedroomDay.Part, _ time: TimeOfDay? = nil) -> BedroomDay.Stop {
            if case .sun = part { return .init(part: part, time: time, automations: atSun(parts[part] ?? [])) }
            return .init(part: part, time: time, automations: ordered(parts[part] ?? []))
        }

        var stops = [stop(ends == nil ? .goodMorning : .firstOccupied, wakeUp.time), stop(ends == nil ? .bedtime : .lastOccupied, last)]
        stops += parts.keys.compactMap { if case .at(let minutes) = $0 { stop($0, StandardBreak.time(minutes)) } else { nil } }
        // Two at one time are always in the same order: Occupied first, then the one that ends first.
        let stretches = parts.keys.compactMap { if case .stretch(let stretch) = $0 { stretch } else { nil } }
            .sorted { ($0.isOccupied ? 0 : 1, $0.length) < ($1.isOccupied ? 0 : 1, $1.length) }
        stops += stretches.map { stop(.stretch($0), $0.from) }
        stops += scenes.map { .init(part: .scene($0.id), time: $0.time) } + breaks().map { .init(part: .pause($0.id), time: $0.value.from, pause: $0) }
        if let sun {
            if let dusk = parts[.dusk] {
                // At the time it checks (F3m, M4).
                let offset = dusk.lazy.compactMap { if case .sun(_, let offset)? = $0.draft?.start { offset } else { nil } }.first ?? 0
                stops.append(stop(.dusk, StandardBreak.time((sun.set.minutes + offset + 1440) % 1440)))
            }
            stops += [stop(.sun(.sunrise), sun.rise), stop(.sun(.sunset), sun.set)]
        }
        if let late = parts[.leftOn]?.first, case .time(let time)? = late.draft?.start { stops.append(stop(.leftOn, time)) }
        // Only what there is, where nothing says that someone's there or that the room is empty (F30, M3).
        stops += [BedroomDay.Part.someoneHere, .empty].filter { !isMotionRoom || parts[$0] != nil }.map { stop($0) } + [BedroomDay.Part.other, .devices].filter { parts[$0] != nil }.map { stop($0) }
        var day = BedroomDay(stops: stops, wakeUp: wakeUp, bedtime: bedtime, ends: ends)
        day.sort()
        return day
    }

    /// Those that go to their device's popover: not one a button starts that runs the room's Good Morning
    /// or bedtime scene, which is part of its day (F3c, N7, N8). None in a room without a timeline.
    func elsewhere(_ listed: Set<String>) -> Set<String> {
        guard hasDay else { return [] }
        let own = !isBedroom ? [] : [morningScene].compactMap(\.self) + (room.scenes + room.automationScenes).filter { UsageID.scene($0.name) == bedtimeKey }
        return Set(items.filter { item in
            guard listed.contains(item.id) else { return false }
            return !item.now.allStarts.contains(where: \.isButton) || !own.contains { RoomNight.runs(item.now, $0, in: home) }
        }.map(\.id))
    }

    private func part(of automation: RoomAutomation, _ item: Item?, _ mornings: Set<String>, _ nights: Set<String>, _ sun: BedroomDay.Sun?) -> BedroomDay.Part {
        if mornings.contains(automation.id) { return .goodMorning }
        if nights.contains(automation.id) { return .bedtime }
        switch automation.group {
        case .someoneHere: return .someoneHere
        case .empty: return .empty
        case .buttons, .other:
            let starts = item?.now.allStarts ?? [automation.draft?.start ?? .unknown("")]
            // Everyone leaving isn't something about this room's day (F3.33, W1).
            return starts.contains(where: DeviceStarts.isDevice) || starts.contains(.lastPersonLeaves) ? .devices : .other
        case .time: break
        }
        switch automation.draft?.start {
        case .time(let time)? where time.isValid: return .at(time.minutes)
        // At today's time, beside the marker it goes by. Without a place that isn't known.
        case .sun(let event, let offset)?:
            guard let sun else { return .other }
            // Only what starts exactly then is part of it, not one at a set time that's the same minute today (F3n, O4).
            if offset == 0 { return .sun(event) }
            if item?.kind == .dusk { return .dusk }
            let time = event == .sunrise ? sun.rise : sun.set
            return .at((time.minutes + offset + 1440) % 1440)
        default: return .other
        }
    }

    /// The bedroom's own ones first.
    private func ordered(_ automations: [RoomAutomation]) -> [RoomAutomation] {
        func rank(_ automation: RoomAutomation) -> Int {
            switch StandardKind.of(automation.id, automation.draft, in: room.name, known: choices.standard) {
            case .goodMorning, .darkLights, .vacant, .lightsOn, .lightsOff, .dusk: 0
            case .occupied, .vacantAtStart, .fansOff, .secondaryLights, .closeShade, .lightsLeftOn, .lockNight, .garageNight, .lockLeaving, .garageLeaving, .lightsBedtime: 1
            case .airOccupied, .airEmpty, nil: 2
            }
        }
        return automations.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The shades, then the lights at dusk, then the others as the room lists them (F3n, O1).
    private func atSun(_ automations: [RoomAutomation]) -> [RoomAutomation] {
        func rank(_ automation: RoomAutomation) -> Int {
            switch StandardKind.of(automation.id, automation.draft, in: room.name, known: choices.standard) {
            case .closeShade: 0
            case .dusk: 1
            default: 2
            }
        }
        return automations.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    private static func time(_ item: Item) -> TimeOfDay? { if case .time(let time) = item.draft.start { time } else { nil } }

    /// Whether it runs one of the scenes that make this the room's bedtime.
    func runsBedtime(_ item: Item) -> Bool {
        guard case .automation(let name) = night.bedtime?.source else { return false }
        return item.name == name && item.isInUse
    }

    // MARK: Wake-up (T5)

    /// From wake-up to bedtime, where the room's bedtime is known (F3b, R12).
    var wakingHours: SuggestionHours? {
        guard let bedtime = night.bedtime?.time else { return nil }
        let hours = SuggestionHours(from: wakeUp(items).time, to: bedtime)
        return hours.isValid ? hours : nil
    }

    /// The ones before noon that run a Good Morning scene, or are named for it, the first first.
    func mornings(_ items: [Item]) -> [Item] {
        items.filter { item in
            // The one at Vacant's start is before noon too (F3.36, V11).
            guard let time = Self.time(item), time.minutes < BedroomDay.noon, item.kind != .vacantAtStart else { return false }
            if let chosen = chosenMorning { return choices.standard[item.id] == .goodMorning || RoomNight.runs(item.now, chosen, in: home) }
            if item.kind == .goodMorning { return true }
            let name = item.name.lowercased()
            if ["good morning", "wake up", "wake-up", "wakeup"].contains(where: name.contains) { return true }
            if [item.draft.sceneName, item.draft.lockedScene].compactMap(\.self).contains(where: Self.saysMorning) { return true }
            return (room.scenes + room.homeScenes).contains { Self.saysMorning($0.name) && RoomNight.runs(item.now, $0, in: home) }
        }
        .sorted { (Self.time($0)?.minutes ?? 0, $0.id) < (Self.time($1)?.minutes ?? 0, $1.id) }
    }

    /// The room's Good Morning scene (F3b, R1).
    var morningScene: RoomScene? { Self.morningScene(room, in: home, chosen: morningKey, bedtime: bedtimeKey) }

    /// The one chosen for it (F3c, N1), while the room has it; nil where the names decide.
    var chosenMorning: RoomScene? { Self.chosenMorning(room, in: home, morningKey) }

    private static func chosenMorning(_ room: RoomSnapshot, in home: HomeAutomations, _ key: String?) -> RoomScene? {
        guard let key else { return nil }
        return (room.scenes + room.automationScenes).first { scene in UsageID.scene(scene.name) == key && home.scenes.contains { $0.id == scene.id } }
    }

    /// The choice always wins; without one it's by name, and never the room's bedtime scene. `chosen`
    /// and `bedtime` are the room's choices, as they're kept.
    static func morningScene(_ room: RoomSnapshot, in home: HomeAutomations, chosen: String?, bedtime: String?) -> RoomScene? {
        chosenMorning(room, in: home, chosen)
            ?? room.scenes.first { scene in saysMorning(scene.name) && scene.kind != .sleep && UsageID.scene(scene.name) != bedtime && home.scenes.contains { $0.id == scene.id } }
    }

    /// That scene, while no automation runs it: it's run by hand. A button is a hand too.
    func handScene(_ items: [Item]) -> RoomScene? {
        guard mornings(items).isEmpty, let scene = morningScene else { return nil }
        let runBy = home.scenes.first { $0.id == scene.id }?.runBy ?? []
        return home.automations.contains { runBy.contains($0.id) && !$0.allStarts.allSatisfy(\.isButton) } ? nil : scene
    }

    /// When it's usually run, once that's known (R3).
    var usualRuns: BedroomMorning? { usualMorning.flatMap { $0.sceneID == morningScene?.id ? $0 : nil } }

    func wakeUp(_ items: [Item]) -> BedroomWakeUp {
        let mornings = mornings(items)
        // One that's stopped still says when, unless another runs.
        if let time = (mornings.first(where: \.isInUse) ?? mornings.first).flatMap(Self.time) { return .init(time: time, source: .goodMorning) }
        if let usual = usualRuns { return .init(time: usual.time, source: .runs) }
        let starts = items.compactMap { item -> TimeOfDay? in
            guard item.isInUse, isOccupied(item.draft.start) != nil, let hours = item.hours, hours.from.minutes < BedroomDay.noon else { return nil }
            return hours.from
        }
        let counts = Dictionary(starts.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { .init(time: $0.key, source: .shared) } ?? .init(time: BedroomWakeUp.usual, source: .usual)
    }
}
