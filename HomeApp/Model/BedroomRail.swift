import Foundation

/// Where on the rail a time is, and back (F3f, X7; F3.29, T5 and T10). The rail isn't to scale: between the
/// times on it, it goes straight.
nonisolated enum BedroomRail {
    struct Mark: Equatable, Sendable {
        var y: Double
        var minutes: Int
        /// The stop it's for; a break has two.
        var part: BedroomDay.Part?
    }

    /// `minutes` as it comes after `last`: past midnight it counts on from the day it's part of. One that's a
    /// little earlier, such as a sunset inside a break, is at the same time.
    static func after(_ minutes: Int, _ last: Int) -> Int {
        let same = last / 1440 * 1440 + minutes
        return same < last - 720 ? same + 1440 : max(same, last)
    }

    private static func line(_ marks: [Mark]) -> [Mark] {
        var last = 0
        return marks.sorted { $0.y < $1.y }.map { mark in
            last = after(mark.minutes, last)
            return Mark(y: mark.y, minutes: last, part: mark.part)
        }
    }

    /// The minute at a height, past 1440 for one past midnight. Nil without two marks.
    private static func place(at y: Double, _ marks: [Mark]) -> Int? {
        let marks = line(marks)
        guard let first = marks.first, let end = marks.last, marks.count > 1 else { return nil }
        if y <= first.y { return first.minutes }
        if y >= end.y { return end.minutes }
        guard let index = marks.firstIndex(where: { $0.y >= y }), index > 0 else { return nil }
        let a = marks[index - 1], b = marks[index]
        let part = b.y > a.y ? (y - a.y) / (b.y - a.y) : 0
        return a.minutes + Int((Double(b.minutes - a.minutes) * part).rounded())
    }

    /// The minute of the day at a height, for a break, which ends the day it starts.
    static func minute(at y: Double, _ marks: [Mark]) -> Int? { place(at: y, marks).map { min($0, 1439) } }

    // MARK: Press and hold (T10)

    /// How near a time that's shown a press has to be to mean it, in points, and what any other is rounded to.
    static let reach = 14.0, step = 15

    /// What a press at a height means: the time that's shown there, sunrise or sunset, or about when that is.
    static func hold(at y: Double, _ marks: [Mark]) -> BedroomHold? {
        guard let first = marks.min(by: { $0.y < $1.y }), let last = marks.max(by: { $0.y < $1.y }), let minute = minute(at: y, marks), let place = place(at: y, marks) else { return nil }
        let near = marks.min { abs($0.y - y) < abs($1.y - y) }.flatMap { abs($0.y - y) <= reach ? $0 : nil }
        // Past either end there's no other time than that one's.
        if let mark = near ?? (y <= first.y ? first : y >= last.y ? last : nil) {
            if case .sun(let sun) = mark.part { return BedroomHold(y: mark.y, minute: mark.minutes, start: .sun(sun, offsetMinutes: 0)) }
            return BedroomHold(y: mark.y, minute: mark.minutes, start: .time(StandardBreak.time(mark.minutes)))
        }
        let rounded = Int((Double(place) / Double(step)).rounded()) * step
        return BedroomHold(y: y, minute: minute, start: .time(StandardBreak.time(rounded % 1440)))
    }

    // MARK: When automations can run (T5)

    /// A bar on the line, or beside it where a break has its own.
    struct Bar: Equatable, Sendable {
        var y: ClosedRange<Double>
        var isBeside = false
    }

    /// The bars from where each stretch starts to where it ends, those that overlap as one. Only for stretches with
    /// one that's `playing`. `end`: the bottom of the line, for one that goes on past it.
    static func bars(_ stops: [BedroomDay.Stop], playing: Set<String>, _ marks: [Mark], end: Double) -> [Bar] {
        let line = line(marks)
        var joined: [ClosedRange<Double>] = []
        let all = stops.compactMap { stop -> ClosedRange<Double>? in
            guard case .stretch(let stretch) = stop.part, stop.automations.contains(where: { playing.contains($0.id) }),
                  let index = line.firstIndex(where: { $0.part == stop.part }) else { return nil }
            let start = line[index]
            let bottom = stretch.isOvernight ? end : y(of: start.minutes + stretch.length, Array(line[index...])) ?? end
            return start.y...max(start.y, bottom)
        }
        for bar in all.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = joined.last, bar.lowerBound <= last.upperBound { joined[joined.count - 1] = last.lowerBound...max(last.upperBound, bar.upperBound) } else { joined.append(bar) }
        }
        // A break has a bar of its own, on or stopped, and neither covers the other.
        let breaks = stops.compactMap { stop -> ClosedRange<Double>? in
            let own = marks.filter { $0.part == stop.part }.map(\.y)
            return stop.pause == nil || own.count != 2 ? nil : own.min()!...own.max()!
        }.sorted { $0.lowerBound < $1.lowerBound }
        return joined.flatMap { bar -> [Bar] in
            var parts: [Bar] = [], from = bar.lowerBound
            for pause in breaks where pause.lowerBound < bar.upperBound && pause.upperBound > from {
                if pause.lowerBound > from { parts.append(Bar(y: from...pause.lowerBound)) }
                let start = max(from, pause.lowerBound)
                from = min(bar.upperBound, pause.upperBound)
                parts.append(Bar(y: start...from, isBeside: true))
            }
            if from < bar.upperBound || parts.isEmpty { parts.append(Bar(y: from...bar.upperBound)) }
            return parts
        }
    }

    /// The height of a minute on a line that starts before it: what `minute(at:)` does, backwards. Nil past its end.
    private static func y(of minute: Int, _ line: [Mark]) -> Double? {
        guard let index = line.indices.dropFirst().first(where: { line[$0].minutes >= minute }) else { return nil }
        let a = line[index - 1], b = line[index]
        return b.minutes > a.minutes ? a.y + (b.y - a.y) * Double(minute - a.minutes) / Double(b.minutes - a.minutes) : b.y
    }
}

/// Where the rail was held, and when that is.
nonisolated struct BedroomHold: Equatable, Identifiable, Sendable {
    var y: Double
    /// For a break, which rounds it itself.
    var minute: Int
    /// For a new automation (F3.29, T10).
    var start: AutomationDraft.Start
    var id: Double { y }

    /// What VoiceOver's action starts from, and the button at the accessibility sizes, which have no line.
    static func usual(y: Double = 0) -> BedroomHold {
        let time = TimeOfDay(hour: 12, minute: 30)
        return BedroomHold(y: y, minute: time.minutes, start: .time(time))
    }
}
