import Foundation

// F30 - Timeline for a Room with Only a Motion Sensor: which rooms those are (M1), and the one row they have
// (M7 to M9). A motion sensor says when someone moved, never that the room is empty. Pure, like the other
// rooms' rows.

/// What the room's motion was like over the recorded days: how long each stretch without any was, for what a
/// Turn Off After would do (F30, M13). Only lengths, no times.
nonisolated struct MotionPauses: Equatable, Sendable {
    /// How many days they're from, those without any motion included, and how many had some.
    var days = 0
    var moved = 0
    /// How long there was motion, in seconds.
    var motion = 0
    /// Between two motions of one day, in seconds.
    var gaps: [Int] = []

    /// How often the room goes quiet for this long on a usual day, and for how many hours it counts as in
    /// use. Nil without enough days.
    func usual(after minutes: Int) -> (times: Double, hours: Double)? {
        guard days >= RoomDayUse.Rule.leastDays, moved > 0, minutes > 0 else { return nil }
        let bridged = gaps.filter { $0 < minutes * 60 }
        // The last motion of a day is followed by quiet too.
        return (Double(gaps.count - bridged.count + moved) / Double(days), Double(motion + bridged.reduce(0, +)) / 3600 / Double(days))
    }

    /// "On a usual day the room would go quiet for 10 min about 18 times, and count as in use for about 5.5 hours."
    func text(after minutes: Int) -> String? {
        guard let usual = usual(after: minutes) else { return nil }
        let count = max(Int(usual.times.rounded()), 1), half = (usual.hours * 2).rounded() / 2
        let times = count == 1 ? String(localized: "once") : String(localized: "\(count) times")
        let long = half < 1 ? String(localized: "\(max(Int((usual.hours * 12).rounded()) * 5, 5)) minutes")
            : half == 1 ? String(localized: "1 hour") : String(localized: "\(half.formatted(.number.precision(.fractionLength(0...1)))) hours")
        return String(localized: "On a usual day the room would go quiet for \(minutes) min about \(times), and count as in use for about \(long).")
    }
}

nonisolated extension StandardRoom {
    // MARK: Where (M1)

    /// The motion sensors that say how the room is used: not a camera's or a doorbell's.
    static func motion(_ room: RoomSnapshot) -> Set<String> { Set(room.sensors.filter { $0.kind == .motion && !$0.isCameras }.map(\.id)) }

    /// It has a sensor for whether someone's there, or one that at least detects them moving.
    static func sensesPeople(_ room: RoomSnapshot) -> Bool { !occupancy(room).isEmpty || !motion(room).isEmpty }

    /// A room with a motion sensor, no occupancy sensor and no bedtime. With an occupancy sensor it's a shared room (M2).
    static func isMotionRoom(_ room: RoomSnapshot, _ night: RoomNight) -> Bool { night == .usual && occupancy(room).isEmpty && !motion(room).isEmpty }
    var isMotionRoom: Bool { usesTemplate && Self.isMotionRoom(room, night) }

    /// Whether it can have a timeline: with an occupancy sensor, or as a motion room. One with only motion and a
    /// bedtime stays as it was.
    static func canHaveDay(_ room: RoomSnapshot, in home: HomeAutomations?, _ bedtimes: UsageBedtimes?) -> Bool {
        if !occupancy(room).isEmpty { return true }
        guard let home, bedtimes != nil else { return false }
        return isMotionRoom(room, RoomNight.of(room, in: home, bedtimes))
    }

    /// How long without motion ends a visit, in minutes: the longest Turn Off After of what motion starts (M5).
    /// `usual`: where none says.
    static func motionGap(_ room: RoomSnapshot, usual: Int = RoomDayUse.Rule.motionGap) -> Int {
        let sensors = motion(room)
        return room.automations.compactMap { automation in
            guard automation.isEnabled, let draft = automation.draft, case .presence(let id, true, _) = draft.start, sensors.contains(id) else { return nil }
            return draft.turnOffAfterMinutes
        }.max() ?? usual
    }

    // MARK: Turn On Lights When Dark (F3.35)

    /// The room's lights with motion while it's dark, and off again after the last motion, which is what Occupied and
    /// Vacant do together elsewhere. Only where motion turns none of them on yet.
    func motionLights(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard isMotionRoom, isInterior, !lacks(.motionOnly), !isSilent, !isMainResting(items), let sensor = sensorID else { return nil }
        let never = nightChannels.union(fanChannels), resting = restingLights(items)
        let own = lights.filter { never.isDisjoint(with: $0.channelIDs) && !isPart($0) && !resting.contains($0.id) && choices.lightRoles[$0.id] != .leftOut && mayComeOn($0) }
        let channels = Set(own.flatMap(\.channelIDs))
        guard !own.isEmpty, !items.contains(where: { item in
            item.kind == .darkLights || item.isInUse && begins(item, true) && !steps(item.draft, on: true, channels).isEmpty
        }) else { return nil }

        var plan = plan(.darkLights, .someoneHere, tweak), added: [AutomationDraft.Step] = []
        for light in own {
            let step = usual(light, on: true, tweak), isIncluded = tweak.lights[light.id] ?? true
            plan.defaults.insert(light.id)
            if isIncluded { added.append(step) }
            plan.lights.append(.init(id: light.id, name: light.name, isIncluded: isIncluded,
                                     text: step.level.map { String(localized: "\(light.name) at \($0)%") } ?? String(localized: "\(light.name) on"), level: step.level))
        }
        let dark: AutomationDraft.Condition
        if let known = darkLevel(items) {
            let lux = tweak.lux ?? templateLux
            plan.lux = lux
            dark = .reading(sensorID: known.sensor, above: false, value: lux)
        } else { dark = .dark(true) }
        let minutes = tweak.turnOffAfter ?? templateGap
        plan.turnOffAfter = minutes
        new(.darkLights, .presence(sensorID: sensor, detected: true), [dark], added, &plan)
        plan.new?.turnOffAfterMinutes = minutes

        plan.title = String(localized: "Turn On Lights When Dark")
        let names = plan.lights.filter(\.isIncluded).map(\.name), who = Self.the(names), isOne = names.count == 1
        let when = plan.lux.map { String(localized: "it’s darker than \($0.formatted(.number.precision(.fractionLength(0)))) lux") } ?? String(localized: "it’s after sunset")
        if names.isEmpty {
            plan.say = [String(localized: "This turns lights on when there’s motion and \(when). Choose the lights under Devices.")]
        } else if plan.lux == nil, !tweak.isAfterSunset {
            plan.say = [String(localized: "This room has no light sensor. \(who) can come on after sunset instead: choose that first.")]
        } else {
            plan.say = [isOne ? String(localized: "\(who) comes on when there’s motion and \(when), and goes off \(minutes) min after the last motion.")
                : String(localized: "\(who) come on when there’s motion and \(when), and go off \(minutes) min after the last motion.")]
        }
        // Someone may be up at night. Its hours can be set once it's there, as in a shared room.
        plan.notes.append(String(localized: "It runs at any hour, so the lights come on at night too."))
        return plan
    }

    // MARK: Turn Off Lights Left On (M8, M9)

    /// Off at a set time, if nothing moves then, for the lights that were still on.
    func lightsLeftOnLate(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        let sensors = room.sensors.map(\.id).filter(Self.motion(room).contains)
        guard isMotionRoom, !lacks(.lightsOff), !isSilent, !sensors.isEmpty, let late = use?.late, let last = use?.last, !items.contains(where: { $0.kind == .lightsLeftOn }) else { return nil }
        let night = nightChannels, own = mainLights.filter { night.isDisjoint(with: $0.channelIDs) }
        let handled = own.filter { isTurnedOff($0, after: last) }.map(\.id), left = own.filter { !handled.contains($0.id) && late.lights[$0.id]?.isEmpty == false }
        guard left.reduce(into: Set<Int>(), { $0.formUnion(late.lights[$1.id] ?? []) }).count >= RoomDayUse.Rule.leastNights else { return nil }

        let usual = RoomDayUse.time(late.minutes), time = tweak.time ?? usual, at = SuggestionText.time(time)
        var plan = plan(.lightsLeftOn, .time, tweak)
        plan.title = String(localized: "Turn Off Lights Left On")
        plan.time = time
        plan.lights = own.map { .init(id: $0.id, name: $0.name, isIncluded: tweak.lights[$0.id] ?? true, text: String(localized: "\($0.name) off")) }
        let included = own.filter { tweak.lights[$0.id] ?? true }
        new(.lightsLeftOn, .time(time), sensors.map { .noMotion(sensorID: $0) }, included.map { .init(channelID: $0.id, on: false) }, &plan)

        let names = Self.the(included.map(\.name))
        let what = switch included.count {
        case 0: ""
        case 1: String(localized: "\(names.inSentence) turns off")
        case own.count: included.count == 2 ? String(localized: "both lights turn off") : String(localized: "all \(included.count) lights turn off")
        default: String(localized: "\(names.inSentence) turn off")
        }
        if !included.isEmpty { plan.say = [String(localized: "At \(at), if there’s no motion, \(what).")] }
        plan.say.append(Self.leftOnText(left.map { (Self.the([$0.name]), late.lights[$0.id]?.count ?? 0, late.nights[$0.id] ?? 0) }, at: SuggestionText.time(usual)))
        plan.closed = String(localized: "At \(at), if there’s no motion")
        return plan
    }

    /// "The Reading Lamp was still on at 10:15 PM with no motion for 30 min on 4 of 14 nights." What was
    /// recorded, at the time it was looked at, whatever time is picked.
    private static func leftOnText(_ lights: [(name: String, nights: Int, of: Int)], at time: String) -> String {
        let sorted = lights.enumerated().sorted { ($1.element.nights, $0.offset) < ($0.element.nights, $1.offset) }.map(\.element)
        guard let first = sorted.first else { return "" }
        let start = String(localized: "\(first.name) was still on at \(time) with no motion for \(RoomDayUse.Rule.quiet / 60) min on \(first.nights) of \(first.of) nights")
        guard sorted.count > 1 else { return "\(start)." }
        return String(localized: "\(start), and \(SuggestionText.list(sorted.dropFirst().map { $0.of == first.of ? String(localized: "\($0.name.inSentence) on \($0.nights)") : String(localized: "\($0.name.inSentence) on \($0.nights) of \($0.of)") })).")
    }

    /// Whether an automation in use turns it off at a set time after the last motion already.
    private func isTurnedOff(_ light: SuggestionLight, after last: Int) -> Bool {
        let channels = Set(light.channelIDs + [light.id])
        return home.automations.contains { automation in
            guard automation.isEnabled || automation.pausedUntil != nil, !steps(automation.draft, on: false, channels).isEmpty else { return false }
            return automation.allStarts.contains { if case .time(let time) = $0 { (time.minutes < RoomDayUse.Rule.dayStart ? time.minutes + 1440 : time.minutes) >= last } else { false } }
        }
    }
}
