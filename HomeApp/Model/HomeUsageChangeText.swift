import Foundation

/// The words for what changed (F50). They say what was left on before and after, never why (C12).
nonisolated extension HomeUsageText {
    /// "Room Empty", "Room Empty and Bedtime", "Room Empty and 2 more".
    static func name(_ change: HomeUsageChange, _ calendar: Calendar) -> String {
        let names = change.automations.map(\.shortName)
        if names.count > 2 { return String(localized: "\(names[0]) and \(names.count - 1) more") }
        return names.formatted(.list(type: .and).locale(calendar.locale ?? .autoupdatingCurrent))
    }

    /// "Added Jan 20", "Changed Jan 20 to Jan 22".
    static func when(_ change: HomeUsageChange, _ calendar: Calendar, isSpoken: Bool = false) -> String {
        let first = date(change.marks[0].date, calendar, isWide: isSpoken), last = date(change.marks[change.marks.count - 1].date, calendar, isWide: isSpoken)
        let days = first == last ? first : String(localized: "\(first) to \(last)")
        return change.marks.allSatisfy { $0.mark.changed == nil } ? String(localized: "Added \(days)") : String(localized: "Changed \(days)")
    }

    /// "▼ 41 min", "No Clear Change", "3 of 7 days".
    static func result(_ change: HomeUsageChange) -> String {
        switch change.result {
        case .full(let by), .early(let by):
            guard by != nil, let from = change.from, let to = change.to else { return String(localized: "No Clear Change") }
            return self.change(from: from, to: to, .lights)
        case .waiting(let days): return String(localized: "\(days) of \(HomeUsageChanges.leastDays) days")
        case .notEnough: return String(localized: "Not Enough Recorded")
        }
    }

    /// Under that: "Left On", "Left On · Early", "Early"; nil when it says everything.
    static func resultNote(_ change: HomeUsageChange) -> String? {
        switch change.result {
        case .full(let by): by == nil ? nil : String(localized: "Left On")
        case .early(let by): by == nil ? String(localized: "Early") : String(localized: "Left On · Early")
        case .waiting, .notEnough: nil
        }
    }

    static func spokenResult(_ change: HomeUsageChange) -> String {
        switch change.result {
        case .full(let by), .early(let by):
            var words = [String(localized: "No clear change in what’s left on")]
            if by != nil, let from = change.from, let to = change.to { words = [String(localized: "Left on \(spokenChange(from: from, to: to, .lights)) per day")] }
            if case .early = change.result { words.append(String(localized: "early")) }
            return words.joined(separator: ", ")
        case .waiting(let days): return String(localized: "\(days) of \(HomeUsageChanges.leastDays) days recorded since")
        case .notEnough: return String(localized: "Not enough recorded")
        }
    }

    /// The change by hour, narrowed or not; "No Clear Change" where the whole one has none either.
    static func change(_ sides: HomeUsageChanges.Compared, of change: HomeUsageChange) -> String {
        guard change.result.change != nil || !change.result.isEarly, HomeUsageRule.change(from: sides.before, to: sides.after, counted: false) != nil else { return String(localized: "No Clear Change") }
        return self.change(from: sides.before, to: sides.after, .lights)
    }

    static func name(_ days: HomeUsageChangeFilter.Days) -> String {
        switch days {
        case .all: String(localized: "All Days")
        case .weekdays: String(localized: "Weekdays")
        case .weekends: String(localized: "Weekends")
        }
    }

    static func name(_ hours: HomeUsageChangeFilter.Hours) -> String {
        switch hours {
        case .all: String(localized: "All Hours")
        case .dark: String(localized: "After Dark")
        case .daytime: String(localized: "Daytime")
        }
    }

    /// The line chart for VoiceOver, whose hours are read one at a time under it.
    static func spoken(_ sides: HomeUsageChanges.Compared) -> String {
        String(localized: "Before, \(spokenPerDay(sides.before, .lights)). After, \(spokenPerDay(sides.after, .lights))")
    }

    static var nothingChanged: String { String(localized: "Nothing changed on these days.") }
    static var noDaysMatch: String { String(localized: "Not enough recorded on days like these, before and after.") }

    /// Every day of a change, for VoiceOver.
    static func spoken(_ bars: [HomeUsageChange.Bar], _ calendar: Calendar) -> String {
        bars.compactMap { bar in
            guard bar.side != .during else { return nil }
            let value = bar.value.map { spokenAmount($0, .lights) } ?? square(bar.isPending ? .pending : .notRecorded, .lights)
            return "\(date(bar.date, calendar, isWide: true)): \(value)"
        }
        .joined(separator: ". ")
    }
}
