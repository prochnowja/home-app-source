import Foundation
import HomeKit

// F31 - Light Trends (M1 to M3): each automation as text to compare with how it was, whichever app
// it was made in. The recording Mac hashes this and keeps the hashes. It only reads.

extension HomeKitStore {
    /// Every automation in the home; nil until they've loaded.
    func automationLook() -> AutomationLook? {
        guard let home, triggerIDs != nil else { return nil }
        let pairs = breakPairs(in: home)
        return AutomationLook(home: home.uniqueIdentifier.uuidString, items: pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }.map { trigger in
            pairs.groups[trigger.uniqueIdentifier.uuidString].map { Self.look(Self.look(trigger), as: $0) } ?? Self.look(trigger)
        })
    }

    /// One that a break divides, by its first automation's look: the hours it would have as one with a second
    /// window (F3f, X1), so that only another break or other hours are a change (F3i).
    static func look(_ first: AutomationLook.Item, as group: BreakPairs.Group) -> AutomationLook.Item {
        func hours(_ hours: SuggestionHours?, _ breaks: [BreakSplit.Gap]) -> [String] {
            let windows = (hours.map { [TriggerPlan.Predicate.between($0.from, $0.to)] } ?? []) + breaks.flatMap { AutomationBreaks.windows($0.from, $0.to, hasHours: hours != nil) }
            return Self.predicate(windows, characteristics: [:]).0.map(comparisons) ?? []
        }
        var item = first
        let own = Set(hours(group.windows.first, group.kept))
        item.hours = first.hours.filter { !own.contains($0) } + hours(group.hours, group.gaps + group.kept)
        item.window = nil
        return item
    }

    /// Whether it's on isn't in it, so turning one on or off, or pausing it, isn't a change.
    static func look(_ trigger: HMTrigger) -> AutomationLook.Item {
        var item = AutomationLook.Item(id: trigger.uniqueIdentifier.uuidString, name: trigger.name)
        if let timer = trigger as? HMTimerTrigger {
            let time = Calendar.current.dateComponents([.hour, .minute], from: timer.fireDate)
            item.start = ["time(\(time.hour ?? -1):\(time.minute ?? -1))"]
            item.days = [timer.recurrence.map { "every(\(components($0)))" } ?? "once"]
        } else if let trigger = trigger as? HMEventTrigger {
            item.start = trigger.events.map(look)
            if let days = trigger.recurrences, !days.isEmpty, Set(days.compactMap(\.weekday)).count < 7 { item.days = days.map(components) }
            if trigger.executeOnce { item.days.append("once") }
            // An end is what it does later: Turn Off After.
            item.sets = trigger.endEvents.map { "end " + look($0) }
            let parts = trigger.predicate.map(comparisons) ?? []
            item.hours = parts.filter(isTimeOfDay)
            item.conditions = parts.filter { !isTimeOfDay($0) }
            item.window = window(trigger.predicate, hours: item.hours, events: trigger.events)
        } else {
            item.start = ["unknown"]
        }
        // What it sets, whichever scene that's in, so moving the same actions to another isn't a change.
        item.sets += trigger.actionSets.flatMap(\.actions).map { action in
            guard let write = action as? HMCharacteristicWriteAction<NSCopying> else { return "other(\(type(of: action)))" }
            return write.characteristic.uniqueIdentifier.uuidString + "=" + look(write.targetValue)
        }
        return item
    }

    private static func look(_ event: HMEvent) -> String {
        switch event {
        case let event as HMCharacteristicEvent<NSCopying>:
            "is(\(event.characteristic.uniqueIdentifier.uuidString) \(event.triggerValue.map { look($0) } ?? "any"))"
        case let event as HMCharacteristicThresholdRangeEvent:
            "crosses(\(event.characteristic.uniqueIdentifier.uuidString) \(event.thresholdRange.minValue.map { look($0) } ?? "") \(event.thresholdRange.maxValue.map { look($0) } ?? ""))"
        case let event as HMCalendarEvent: "time(\(components(event.fireDateComponents)))"
        case let event as HMSignificantTimeEvent: "sun(\(event.significantEvent.rawValue) \(event.offset.map(components) ?? ""))"
        case let event as HMDurationEvent: "after(\(Int(event.duration.rounded())))"
        case let event as HMPresenceEvent: "presence(\(event.presenceEventType.rawValue) \(event.presenceUserType.rawValue))"
        // Not where it is, only which way.
        case let event as HMLocationEvent: "location(\(event.region?.notifyOnEntry == true) \(event.region?.notifyOnExit == true))"
        default: "other(\(type(of: event)))"
        }
    }

    /// A number to two places: HomeKit can give the same one back with less in it.
    private static func look(_ value: Any) -> String {
        guard let number = number(value) else { return value as? String ?? (value as? Data)?.base64EncodedString() ?? "other" }
        return rounded(number)
    }

    private static func rounded(_ number: Double) -> String { String((number * 100).rounded() / 100) }

    private static func components(_ parts: DateComponents) -> String {
        [("y", parts.year), ("m", parts.month), ("w", parts.weekOfYear), ("d", parts.day), ("wd", parts.weekday), ("h", parts.hour), ("min", parts.minute)]
            .compactMap { name, value in value.flatMap { $0 == 0 && name != "h" && name != "min" ? nil : "\(name)\($0)" } }.joined(separator: " ")
    }

    // MARK: Conditions

    /// Everything that has to hold, one by one, with nested ANDs flattened and any other part's
    /// pieces in order, so the same conditions read the same however HomeKit arranges them.
    static func comparisons(_ predicate: NSPredicate) -> [String] {
        guard let compound = predicate as? NSCompoundPredicate else {
            return [canonical(predicate).replacing(/n\((-?[0-9.]+(?:e[-+]?[0-9]+)?)\)/) { "n(\(Double($0.1).map(rounded) ?? String($0.1)))" }]
        }
        let parts = compound.subpredicates.compactMap { $0 as? NSPredicate }
        if compound.compoundPredicateType == .and { return parts.flatMap(comparisons) }
        return ["(\(compound.compoundPredicateType.rawValue): " + parts.map { comparisons($0).sorted().joined(separator: ", ") }.sorted().joined(separator: "; ") + ")"]
    }

    /// Hours, sunrise and sunset are all compared with now, and nothing else is.
    static func isTimeOfDay(_ comparison: String) -> Bool { comparison.contains("now()") }

    /// The hours when they can be said: all day, or one stretch between two times. An automation
    /// that starts at a time, or at sunrise or sunset, doesn't run "all day", so it has none.
    static func window(_ predicate: NSPredicate?, hours: [String], events: [HMEvent]) -> AutomationHours? {
        guard !events.contains(where: { $0 is HMCalendarEvent || $0 is HMSignificantTimeEvent }) else { return nil }
        guard !hours.isEmpty, let predicate else { return .allDay }
        let found = conditions(of: predicate, characteristics: []).compactMap { if case .between(let from, let to) = $0 { (from, to) } else { nil } }
        guard found.count == 1, let (from, to) = found.first,
              let alone = Self.predicate([.between(from, to)], characteristics: [:]).0, Set(comparisons(alone)) == Set(hours) else { return nil }
        return AutomationHours(from: from.minutes, to: to.minutes)
    }
}
