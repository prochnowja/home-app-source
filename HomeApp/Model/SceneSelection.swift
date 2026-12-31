import Foundation

/// Whether a scene's action matches its accessory's value now (16, A6). Lights report values a
/// little off from what was set, so brightness and saturation match within 1, hue within 2 (around
/// the circle, so 359° and 0° are 1 apart; F3e, L11) and color temperature within 2 mired; every
/// other value (power, positions) must be the one set.
nonisolated enum SceneMatch {
    enum Value: Sendable {
        case brightness, hue, saturation, colorTemperature, other
    }

    static func tolerance(_ value: Value) -> Double {
        switch value {
        case .brightness, .saturation: 1
        // HomeKit keeps a scene's 29° as 29.000001, and a pale light set to it reports 28 or 27.
        case .hue: 2.001
        case .colorTemperature: 2
        // Only float noise; whole-number values match exactly.
        case .other: 0.001
        }
    }

    /// A number the scene sets against the one the accessory reports; nil (not read yet) never matches.
    static func matches(target: Double, current: Double?, value: Value) -> Bool {
        guard let current else { return false }
        return difference(target, current, value) <= tolerance(value)
    }

    /// Whether two scenes' values can't be told apart: for a hue, when one reading could match both
    /// (F3e, L11).
    static func isSame(_ target: Double, _ other: Double?, value: Value) -> Bool {
        guard let other else { return false }
        return difference(target, other, value) <= tolerance(value) * (value == .hue ? 2 : 1)
    }

    private static func difference(_ a: Double, _ b: Double, _ value: Value) -> Double {
        guard value == .hue else { return abs(a - b) }
        let apart = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(apart, 360 - apart)
    }

    /// A scene is active when it has actions and every one matches.
    static func isActive(_ matches: [Bool]) -> Bool {
        !matches.isEmpty && matches.allSatisfy { $0 }
    }
}

/// Which scene the room's selector shows, and how its rows read (16).
nonisolated enum SceneSelection {
    /// The symbol shown when no scene is active (A3).
    static let noSceneSymbol = "circle.dashed"

    /// The active scene that ran last (A2); nil when none is active. An active scene with no
    /// run time (set by hand to match) comes after any that ran.
    static func shown(_ scenes: [RoomScene]) -> RoomScene? {
        scenes.filter(\.isActive).max { a, b in
            (a.lastRun ?? .distantPast) < (b.lastRun ?? .distantPast)
        }
    }

    /// VoiceOver's label for the selector (A7).
    static func accessibilityLabel(_ shown: RoomScene?, automationScenes: [RoomScene] = []) -> String {
        guard let shown else { return String(localized: "No Scene") }
        guard automationScenes.contains(where: { $0.id == shown.id }) else { return String(localized: "Scene: \(AccentNames.shown(shown.name))") }
        return String(localized: "Scene: \(automationLabel(shown.name)), from an automation")
    }

    /// An app-made scene's row label: its name without " Actions" (and " 2" to " 5", 15g).
    static func automationLabel(_ name: String) -> String {
        let suffix = " " + String(localized: "Actions")
        var base = name
        if let range = base.range(of: #" \d+$"#, options: .regularExpression),
           base[..<range.lowerBound].hasSuffix(suffix) {
            base = String(base[..<range.lowerBound])
        }
        guard base.hasSuffix(suffix), base.count > suffix.count else { return name }
        return String(base.dropLast(suffix.count))
    }

    /// A section's rows: active ones first, then the most recently run (the mockup's order).
    static func rows(_ scenes: [RoomScene]) -> [RoomScene] {
        scenes.enumerated().sorted { a, b in
            if a.element.isActive != b.element.isActive { return a.element.isActive }
            let (x, y) = (a.element.lastRun ?? .distantPast, b.element.lastRun ?? .distantPast)
            return x != y ? x > y : a.offset < b.offset
        }
        .map(\.element)
    }

    /// A row's second line when it isn't active: "Ran 9:41 AM" today, "Ran yesterday", the
    /// weekday within the week, else the date; nil if it never ran.
    static func ranText(_ date: Date?, now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "Ran \(date.formatted(date: .omitted, time: .shortened))")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Ran yesterday")
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= weekAgo {
            return String(localized: "Ran \(date.formatted(.dateTime.weekday(.wide)))")
        }
        return String(localized: "Ran \(date.formatted(.dateTime.month(.abbreviated).day()))")
    }
}
