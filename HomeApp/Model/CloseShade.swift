import Foundation

// F3.19 - Close Shades in a Room's Day: the row that closes a room's shades at sunset, and takes them out
// of an automation that closes them earlier. Pure, like the day's other rows: `StandardSetMaker` writes it.

nonisolated extension StandardRoom {
    /// The shades this app can move.
    static func shades(_ room: RoomSnapshot) -> [RoomFixture] { room.fixtures.filter { $0.kind == .shade && $0.writable } }

    /// When it closes them at a time instead, until another is picked (D5).
    static let usualShut = TimeOfDay(hour: 18, minute: 0)

    /// An automation that closes some of the shades every day.
    struct Closing {
        var item: Item
        var steps: [AutomationDraft.Step]
        /// What starts it before sunset, from noon on. Empty for one at sunset or later.
        var early: [AutomationDraft.Start]
    }

    /// The row, or its dismissed one (D2).
    func shadeRows(_ tweaks: [StandardRow: StandardTweak], dismissed: Bool) -> [StandardPlan] {
        guard choices.dismissed.contains(.closeShade) == dismissed else { return [] }
        return [closeShade(dismissed ? StandardTweak() : tweaks[.closeShade] ?? StandardTweak(), items)].compactMap(\.self)
    }

    func closeShade(_ tweak: StandardTweak, _ items: [Item]) -> StandardPlan? {
        guard hasDay, !lacks(.shades), !items.contains(where: { $0.kind == .closeShade }) else { return nil }
        let all = vocabulary.targets.filter { !$0.hidden && $0.kind == .shade }, ids = Set(all.map(\.id))
        let closings = items.compactMap { closing($0, ids) }
        let early = closings.filter { !$0.early.isEmpty }, tooSoon = Set(early.flatMap(\.steps).map(\.channelID))
        let done = Set(closings.filter(\.early.isEmpty).flatMap(\.steps).map(\.channelID)).subtracting(tooSoon)
        let shades = all.filter { !done.contains($0.id) }
        guard !shades.isEmpty else { return nil }

        let isSeveral = shades.count > 1
        var plan = plan(.closeShade, .time, tweak)
        plan.title = isSeveral ? String(localized: "Close Shades") : String(localized: "Close Shade")
        let shutsAt = shut(tweak)
        plan.isAtSunset = shutsAt == nil
        plan.time = shutsAt
        if let time = shutsAt, time.minutes < BedroomDay.noon { plan.problem = String(localized: "Choose a time from noon on.") }
        // Every day, with nobody home too (D6).
        new(.closeShade, shutsAt.map { .time($0) } ?? .sun(.sunset, offsetMinutes: 0), [], shades.map { .init(channelID: $0.id, position: 0) }, &plan, isSeveral: isSeveral)

        let when = Self.shut(at: shutsAt), who = Self.the(shades.map(\.name))
        plan.say = [isSeveral ? String(localized: "\(who) close \(when) every day.") : String(localized: "\(who) closes \(when) every day.")]
        for closing in early { takeOut(closing, isSeveral: isSeveral, from: &plan) }
        // What's turned off comes last, as in the other rows (G25).
        plan.changes = plan.changes.filter { $0.kind != .turnOff } + plan.changes.filter { $0.kind == .turnOff }
        plan.basis = basis(early.map(\.item))
        // In the sunset's card its title has said when (F3n, O2).
        plan.closed = closed(shutsAt == nil && sun != nil ? String(localized: "every day") : when, early, plan, isSeveral: isSeveral)
        return plan
    }

    /// Nil unless it closes one of them on every day, by a time or the sun: a button, a temperature, a start
    /// or a condition this app can't read isn't that, and neither is one that's stopped (D2).
    private func closing(_ item: Item, _ shades: Set<String>) -> Closing? {
        let steps = item.now.draft.steps.filter { shades.contains($0.channelID) && $0.position == 0 }
        guard item.isInUse, !steps.isEmpty, item.now.limits.allSatisfy({ $0 == HomeAutomations.endInHome }) else { return nil }
        /// Before sunset, and nil in the morning.
        func isEarly(_ start: AutomationDraft.Start) -> Bool? {
            switch start {
            case .sun(.sunset, let offset): return offset < 0
            case .time(let time):
                // The evening goes on past midnight.
                if time.minutes < Self.lateEvening { return false }
                return time.minutes < BedroomDay.noon ? nil : time.minutes < (sun?.set.minutes ?? Self.evening)
            default: return nil
            }
        }
        let starts = item.now.allStarts
        guard starts.allSatisfy({ start in switch start { case .sun, .time: true; default: false } }) else { return nil }
        let early = starts.filter { isEarly($0) == true }, conditions = item.now.draft.conditions
        if !early.isEmpty {
            let isDaily = conditions.allSatisfy { condition in
                switch condition {
                case .between, .dark, .anyoneHome: true
                case .reading, .days, .outside, .contact, .someoneHere, .vacant, .noMotion, .television, .setInHome: false
                }
            }
            return isDaily ? Closing(item: item, steps: steps, early: early) : nil
        }
        // One that may not run, or opens them again, doesn't leave them closed.
        guard starts.contains(where: { isEarly($0) == false }), conditions.isEmpty, item.now.limits.isEmpty, item.now.draft.turnOffAfterMinutes == nil else { return nil }
        return Closing(item: item, steps: steps, early: [])
    }

    /// Until then it's still the evening before.
    private static let lateEvening = 4 * 60

    // MARK: Closed too early (D3, D4)

    private func takeOut(_ closing: Closing, isSeveral: Bool, from plan: inout StandardPlan) {
        let item = closing.item, name = item.name, when = SuggestionText.list(closing.early.map(Self.early))
        plan.say.append(isSeveral ? String(localized: "\(name) closes them \(when) now.") : String(localized: "\(name) closes it \(when) now."))
        let isLast = closing.steps.count == item.now.draft.steps.count && item.now.alsoSets.isEmpty && item.now.securing.isEmpty && !item.now.hasUnread && !item.draft.changesOtherRooms
        if let why = whyLeft(closing, isLast: isLast) {
            plan.kept.append(.init(id: item.id, name: name, why: why))
            return
        }
        // With nothing else to do it's turned off, not deleted, so it can come back (G18).
        guard !isLast else {
            plan.changes.append(.init(id: item.id, name: name, kind: .turnOff, draft: item.draft, isOn: false))
            plan.lines.append(.init(mark: .changes, text: String(localized: "Turns off \(name), which has nothing left to do")))
            return
        }
        var draft = item.now.draft
        draft.steps.removeAll { closing.steps.contains($0) }
        plan.changes.append(.init(id: item.id, name: name, kind: .takeShade(closing.steps), draft: draft))
        if needsConverting(item) {
            plan.say.append(String(localized: "\(name) was made in the Home app, so its other actions go into a scene as they are."))
            plan.lines.append(.init(mark: .adds, text: String(localized: "Adds the scene \(freeSceneName(String(localized: "\(name) Actions")))")))
        }
        let isOnlyLights = item.now.alsoSets.isEmpty && item.now.securing.isEmpty && !item.now.hasUnread && !draft.steps.isEmpty
            && draft.steps.allSatisfy { home.vocabulary.target($0.channelID)?.shown == .light }
        let rest = isOnlyLights ? String(localized: "Its lights stay as they are") : String(localized: "Everything else it does stays as it is")
        plan.lines.append(.init(mark: .removes, text: closing.steps.count == 1 ? String(localized: "Takes the shade out of \(name). \(rest)") : String(localized: "Takes the shades out of \(name). \(rest)")))
    }

    /// Why the shade stays in it, and what to do about that; nil when it can be taken out with the rest
    /// certain to stay as it is.
    private func whyLeft(_ closing: Closing, isLast: Bool) -> String? {
        let item = closing.item, now = item.now
        let still = closing.steps.count == 1 ? String(localized: "It still closes the shade.") : String(localized: "It still closes the shades.")
        if choices.locks[item.id] == true { return String(localized: "Locked, so it’s left as it is. \(still)") }
        if !now.isEnabled { return "\(paused(item)) \(still)" }
        if isLast { return nil }
        let why: String? = if let scene = now.draft.lockedScene {
            String(localized: "It runs the scene \(scene), which this app didn’t make.")
        } else if !now.hasOneScene {
            String(localized: "It’s more than one scene or automation in HomeKit.")
        } else if closing.steps.contains(where: { $0.other != nil }) {
            String(localized: "It sets something else on the shade that this app can’t read.")
        } else if !needsConverting(item) {
            // Only the shade goes from a scene of this app's, so nothing is copied.
            nil
        } else if now.hasUnread {
            String(localized: "It has an action this app can’t copy.")
        } else if let secured = now.securing.first(where: { $0.isSecured != true }) {
            // HomeKit can ask before a copy of one of these runs.
            String(localized: "It has an action this app can’t be sure to copy: \(secured.text).")
        } else { nil }
        guard let why else { return nil }
        return closing.steps.count == 1 ? String(localized: "\(why) Take the shade out of it in the Home app.") : String(localized: "\(why) Take the shades out of it in the Home app.")
    }

    /// "at sunset", "at 6 PM".
    static func shut(at time: TimeOfDay?) -> String {
        time.map { String(localized: "at \(SuggestionText.time($0))") } ?? String(localized: "at sunset")
    }

    /// "an hour before sunset", "at 4:30 PM".
    static func early(_ start: AutomationDraft.Start) -> String {
        switch start {
        case .sun(_, let offset): String(localized: "\(before(offset)) before sunset")
        case .time(let time): String(localized: "at \(SuggestionText.time(time))")
        default: ""
        }
    }

    private static func before(_ offset: Int) -> String {
        abs(offset) == 60 ? String(localized: "an hour") : Duration.seconds(abs(offset) * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// The line on the folded row: "At sunset, not an hour before", or "Every day, not an hour before".
    private func closed(_ when: String, _ early: [Closing], _ plan: StandardPlan, isSeveral: Bool) -> String {
        let when = when.prefix(1).uppercased() + when.dropFirst()
        if let kept = plan.kept.first {
            return isSeveral ? String(localized: "\(when). \(kept.name) still closes them earlier") : String(localized: "\(when). \(kept.name) still closes it earlier")
        }
        let starts = Set(early.flatMap(\.early).map(Self.early))
        guard let only = starts.first else { return when }
        guard starts.count == 1 else { return String(localized: "\(when), not earlier") }
        if plan.isAtSunset == true, case .sun(_, let offset)? = early.first?.early.first { return String(localized: "\(when), not \(Self.before(offset)) before") }
        return String(localized: "\(when), not \(only)")
    }
}

nonisolated extension StandardPlan.Change.Kind {
    /// The shades that go out of it, where that's all that changes.
    var shades: [AutomationDraft.Step] { if case .takeShade(let steps) = self { steps } else { [] } }
}

nonisolated extension BedroomDay {
    /// With a place at this time for the row that's waiting there, where the line has got to by then (F3.19, D2).
    /// It's the same place at another time, so the open row stays open as it moves. At sunset it's in the
    /// sunset's card instead (F3n, O3).
    func addingShade(at time: TimeOfDay) -> BedroomDay { inserting(Stop(part: .shade, time: time)) }
}

nonisolated extension HomeAutomations {
    /// An end that isn't Turn Off After, which stays whatever else changes.
    static let endInHome = String(localized: "an end set in Home")
}
