import Foundation

// F43 - Suggestion Counts on Rooms, step 2: the lights someone switches on by hand and leaves on as the
// room empties, for its Vacant (L1 to L4). Code decides them all, from the recording and the home as it is.

/// The trips out of the room one light was left on for, over the last 7 days. Which of them count is worked
/// out later, since the automations can change.
nonisolated struct LightTrips: Equatable, Sendable {
    struct Trip: Equatable, Sendable {
        /// When the room emptied with it on, in seconds since 1970, so one trip is counted once for two lights.
        var start: Int
        var time: FanUse.Time
    }
    var trips: [Trip] = []

    init(_ trips: [Trip]) { self.trips = trips }

    /// Nil on too little recording, or where it could never be enough. A trip that's still going on isn't one yet.
    init?(_ use: SuggestionUse) {
        guard use.isLongEnough else { return nil }
        let left = use.stretches.filter { $0.began == .leftOn && $0.range.count >= LeftOnBar.leastTime && $0.range.upperBound < use.window.upperBound }
        guard LeftOnTrips(left.map(\.range)).isEnough else { return nil }
        trips = left.map { stretch in
            let parts = use.calendar.dateComponents([.hour, .minute, .second, .weekday], from: Date(timeIntervalSince1970: TimeInterval(stretch.range.lowerBound)))
            return Trip(start: stretch.range.lowerBound, time: .init(second: (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0), weekday: parts.weekday ?? 1, seconds: stretch.range.count))
        }
    }
}

/// A light that's left on often and long enough, and the trips that say so.
nonisolated struct LightLeftOn: Equatable, Sendable {
    var id: String
    var name: String
    var trips: [Range<Int>]

    /// "Left on 4 times, 2 h 10 min": each trip once, however many of the lights were on for it (F3b, R11).
    static func text(_ lights: [LightLeftOn]) -> String {
        let trips = LeftOnTrips(lights.flatMap(\.trips))
        return String(localized: "Left on \(UsageText.times(trips.count)), \(UsageText.duration(trips.seconds))")
    }

    /// The same for each, as a fan's row says it.
    static func say(_ lights: [LightLeftOn]) -> String {
        StandardRoom.leftOn(lights.map { light in
            let trips = LeftOnTrips(light.trips)
            return (light.name, FanLeftOn(starts: trips.trips.map(\.lowerBound), seconds: trips.seconds))
        })
    }
}

nonisolated extension StandardRoom {
    /// The lights that meet `LeftOnBar` with only the trips one with these conditions would have caught, and
    /// that no automation in use turns off then. Time that someone may be asleep never counts (L1, L3).
    /// `hours`: those it may get when more goes in, since a light that's meant to be on then doesn't go in either.
    func lightsLeftOn(_ conditions: [AutomationDraft.Condition], orAt hours: SuggestionHours?? = nil, _ items: [Item]) -> [LightLeftOn] {
        // Until the night is known there's no telling when someone's asleep.
        guard hasDay, let night = night.start, let use, !use.leftOn.isEmpty else { return [] }
        var minutes = SuggestionHours.minutes(conditions), runs = minutes, breaks: [Set<Int>] = [], open: [Range<Int>]?
        for condition in conditions {
            switch condition {
            case .between, .days: continue
            case .outside(let from, let to):
                breaks.append(AutomationChecks.minutes(from, to))
                minutes.subtract(AutomationChecks.minutes(from, to))
            // Only a trip that began with the room's one door open is one Vacant would have caught (F3.37, K14).
            case .contact(let id, true) where doors.map(\.id) == [id] && use.shutDoor?.open != nil: open = use.shutDoor?.open
            // Whether another door was open then, or anything else, isn't known.
            case .dark, .anyoneHome, .reading, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: return []
            }
        }
        if let hours { runs.formUnion(hours?.minutes ?? SuggestionHours.allDay) }
        // A bedroom's night lasts until its wake-up.
        if isBedroom, let day = day(items) { minutes.formIntersection(day.minutes) }
        let used = home.automations.filter { $0.isEnabled || $0.pausedUntil != nil }
        return lights.compactMap { light in
            guard let own = use.leftOn[light.id], !isHandled(light, used), !isMeantToBeOn(light, used, runs),
                  // Dismissed as a new light for when it's empty, it isn't asked about again as this.
                  !choices.dismissedDevices.contains(Self.key(light.id, on: false)) else { return nil }
            let trips = own.trips.compactMap { trip -> Range<Int>? in
                let time = trip.time
                guard open?.contains(where: { $0.contains(trip.start) }) != false, minutes.contains(time.minute), time.sinceDay < night * 60,
                      conditions.allSatisfy({ if case .days(let days) = $0 { days.contains(time.weekday) } else { true } }) else { return nil }
                // Up to the night, or a nap.
                let stops = breaks.compactMap { $0.map(FanDay.since).filter { $0 * 60 > time.sinceDay }.min() } + [night]
                let seconds = min(time.seconds, (stops.min() ?? night) * 60 - time.sinceDay)
                return seconds >= LeftOnBar.leastTime ? trip.start..<trip.start + seconds : nil
            }
            return LeftOnTrips(trips).isEnough ? LightLeftOn(id: light.id, name: light.name, trips: trips) : nil
        }
    }

    /// Whether something turns it off already as the room empties, or a while after it came on, or could:
    /// by any of the room's sensors, whether or not it's in the room's list, or in a way this app can't read.
    private func isHandled(_ light: SuggestionLight, _ used: [HomeAutomations.Automation]) -> Bool {
        let channels = Set(light.channelIDs + [light.id]), sensors = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id))
        return used.contains { automation in
            let empties = automation.allStarts.contains { if case .presence(let id, false, _) = $0 { sensors.contains(id) } else { false } }
            if empties, automation.hasUnread { return true }
            if empties || !automation.hasStart, !steps(automation.draft, on: false, channels).isEmpty { return true }
            return automation.draft.turnOffAfterMinutes != nil && !steps(automation.draft, on: true, channels).isEmpty
        }
    }

    /// Whether an automation turns it on in a way Vacant would undo: by the clock, the sun, the light level or
    /// another room, for whoever is there. One that comes on only after Vacant's last hour isn't in its way, but
    /// nothing before 4 AM is told from the morning. `runs`: the minutes of the day Vacant may run.
    private func isMeantToBeOn(_ light: SuggestionLight, _ used: [HomeAutomations.Automation], _ runs: Set<Int>) -> Bool {
        let channels = Set(light.channelIDs + [light.id]), own = Set(room.sensors.filter { $0.kind.isPresence }.map(\.id))
        let last = runs.map(FanDay.since).max() ?? 1439
        func isAfter(_ since: Int) -> Bool { since > last && since < FanDay.since(4 * 60) }
        return used.contains { automation in
            guard !steps(automation.draft, on: true, channels).isEmpty,
                  // At dusk for someone who's there already, Vacant is right to turn it off again.
                  !automation.draft.conditions.contains(where: { if case .someoneHere = $0 { true } else { false } }) else { return false }
            guard automation.hasStart, !automation.allStarts.isEmpty else { return true }
            return automation.allStarts.contains { start in
                switch start {
                case .time(let time): !isAfter(FanDay.since(time))
                case .sun(.sunset, let offset): !isAfter(FanDay.since(BedroomDay.earliestSunset) + offset)
                case .presence(let id, let detected, _): !detected || !own.contains(id)
                // By a hand, or along with something else that is.
                case .button, .power: false
                // The room is empty as someone comes home or goes, so Vacant only turns it off once someone was there.
                case .lastPersonLeaves, .unknown(HomeAutomations.people): false
                case .sun(.sunrise, _), .reading, .unknown: true
                }
            }
        }
    }
}
