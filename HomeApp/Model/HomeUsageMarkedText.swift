import Foundation

/// The words for a marked change (F47). They say what the air was before and after, never why (M10).
nonisolated extension HomeUsageText {
    static func name(_ setting: HomeUsageMarkedChange.Setting) -> String {
        switch setting {
        case .misting: String(localized: "Misting")
        case .notMisting: String(localized: "Not Misting")
        case .fanOn: String(localized: "Fan On")
        }
    }

    /// "▼ 41.2", "No Clear Change", "1 of 3 nights".
    static func result(_ result: HomeUsageMarkedChange.Result, _ setting: HomeUsageMarkedChange.Setting) -> String {
        switch result {
        case .full(let by): return by.map { change($0, .airQuality) } ?? String(localized: "No Clear Change")
        case .waiting(let count): return setting == .misting ? String(localized: "\(count) of \(HomeUsageMarkedChange.leastDays) nights") : String(localized: "\(count) of \(HomeUsageMarkedChange.leastDays) days")
        case .notEnough: return String(localized: "Not Enough Recorded")
        case .noSpeed: return String(localized: "No Shared Speed")
        }
    }

    /// Why there's no result, where that isn't only a matter of days (M7); nil otherwise.
    static func why(_ comparison: HomeUsageMarkedChange.Comparison) -> String? {
        guard comparison.result == .noSpeed else { return nil }
        guard comparison.purifier?.before != nil, comparison.purifier?.after != nil else { return String(localized: "The purifier doesn’t report its speed, which the air depends on.") }
        return String(localized: "The purifier didn’t run at the same speed for long enough before and after.")
    }

    static var noReading: String { String(localized: "This room has no PM2.5 reading to compare.") }
    static var notShown: String { String(localized: "This change isn’t on the days shown.") }

    static func spoken(_ comparison: HomeUsageMarkedChange.Comparison, _ setting: HomeUsageMarkedChange.Setting) -> String {
        var words: [String] = []
        if let before = comparison.before { words.append(String(localized: "Before, \(spokenValue(before, .airQuality))")) }
        if let after = comparison.after { words.append(String(localized: "After, \(spokenValue(after, .airQuality))")) }
        switch comparison.result {
        case .full(let by?): words.append(by < 0 ? String(localized: "\(number(-by, .airQuality)) lower") : String(localized: "\(number(by, .airQuality)) higher"))
        case .full(nil), .waiting, .notEnough, .noSpeed: words.append(result(comparison.result, setting))
        }
        return (words + [why(comparison)].compactMap(\.self)).joined(separator: ". ")
    }

    /// Each day, for VoiceOver.
    static func spoken(_ bars: [HomeUsageChange.Bar], _ reading: HomeUsageReading, _ calendar: Calendar) -> String {
        bars.filter { $0.side != .during && !$0.isLeftOut }.map { "\(date($0.date, calendar, isWide: true)): \($0.value.map { spokenValue($0, reading) } ?? String(localized: "No reading"))" }.joined(separator: ". ")
    }

    /// A purifier's speed; "Fan Off" while it's on with its fan stopped. Several, where the room has more.
    static func speed(_ speeds: [Int]?) -> String {
        guard let speeds, !speeds.isEmpty else { return square(.notRecorded, nil) }
        return speeds.map { $0 == 0 ? String(localized: "Fan Off") : (Double($0) / 100).formatted(.percent.precision(.fractionLength(0))) }.formatted(.list(type: .and))
    }

    static func modes(_ modes: HomeUsageMarkedChange.Modes) -> String {
        func name(_ mode: Int) -> String { mode == 1 ? String(localized: "Auto") : String(localized: "Manual") }
        return String(localized: "\(name(modes.before)), then \(name(modes.after))")
    }

    /// Its icon on By Day: "Distilled Water, January 31".
    static func spoken(_ change: HomeUsageMarkedChange, _ calendar: Calendar) -> String { "\(change.mark.title), \(date(change.date, calendar, isWide: true))" }
}
