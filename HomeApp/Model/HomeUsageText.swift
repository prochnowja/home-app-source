import Foundation

/// Home Usage's words and numbers (P3d), kept from the views so they can be tested.
nonisolated enum HomeUsageText {
    /// "2 h 39 min", or "1.2 times" for doors.
    static func amount(_ value: Double, _ kind: HomeUsageKind) -> String {
        kind.isCounted ? times(value) : UsageText.duration(whole(value))
    }

    static func spokenAmount(_ value: Double, _ kind: HomeUsageKind) -> String {
        kind.isCounted ? times(value) : UsageText.spoken(whole(value))
    }

    /// Averages are to the minute; seconds are for what happened once.
    private static func whole(_ seconds: Double) -> Int { seconds < 59.5 ? Int(seconds.rounded()) : Int((seconds / 60).rounded()) * 60 }

    /// For VoiceOver: "2 hours, 39 minutes per day".
    static func spokenPerDay(_ value: Double, _ kind: HomeUsageKind) -> String { String(localized: "\(spokenAmount(value, kind)) per day") }

    static func times(_ value: Double) -> String {
        let value = (value * 10).rounded() / 10
        return value == 1 ? String(localized: "1 time") : String(localized: "\(number(value)) times")
    }

    /// How many rooms this many seconds of an hour are: "1.8 rooms".
    private static func rooms(_ seconds: Double) -> String {
        let count = number(seconds / 3600)
        return count == number(1) ? String(localized: "1 room") : String(localized: "\(count) rooms")
    }

    private static func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }

    /// "▲ 1 h 5 min"
    static func change(_ value: Double, _ kind: HomeUsageKind) -> String { (value > 0 ? "▲ " : "▼ ") + amount(abs(value), kind) }

    static func spokenChange(_ value: Double, _ kind: HomeUsageKind) -> String {
        let amount = spokenAmount(abs(value), kind)
        return value > 0 ? String(localized: "up \(amount)") : String(localized: "down \(amount)")
    }

    /// Under the overview's number for the main lights: "Accent 5 h 10 min" (F41, U3).
    static func secondary(_ value: Double) -> String { String(localized: "Accent \(amount(value, .lights))") }

    static func spokenSecondary(_ value: Double) -> String { String(localized: "accent lights \(spokenPerDay(value, .lights))") }

    // MARK: The grid

    /// How much a square's color stands for: "2.3 on at once", "42 min of the hour", "1.2 times an hour".
    /// No kind is a room in use.
    static func perHour(_ value: Double, _ kind: HomeUsageKind?, isOne: Bool = false) -> String {
        switch kind {
        case .doors: String(localized: "\(times(value)) an hour")
        case _ where isOne, .heating where value <= 3600, nil where value <= 3600: String(localized: "\(UsageText.duration(whole(value))) of the hour")
        case nil: String(localized: "\(rooms(value)) in use at once")
        default: value < 180 ? String(localized: "under 0.1 on at once") : String(localized: "\(number(value / 3600)) on at once")
        }
    }

    static func square(_ square: HomeUsage.Square, _ kind: HomeUsageKind?, isOne: Bool = false) -> String {
        switch square {
        case .amount(let value): perHour(value, kind, isOne: isOne)
        case .nothing where kind == nil: String(localized: "Not in use")
        case .nothing: kind?.isCounted == true ? String(localized: "Nothing opened") : String(localized: "Nothing on")
        case .notRecorded: String(localized: "Not recorded")
        case .pending: String(localized: "Not on this device yet")
        case .skipped: String(localized: "The clocks skipped this hour")
        case .unmatched: String(localized: "No days match")
        }
    }

    /// A whole row for VoiceOver: the hour with the most.
    static func row(_ squares: [HomeUsage.Square], _ kind: HomeUsageKind?, _ calendar: Calendar, isOne: Bool = false) -> String {
        let amounts = squares.map { if case .amount(let value) = $0 { value } else { 0.0 } }
        guard let most = amounts.max(), most > 0, let hour = amounts.firstIndex(of: most) else {
            return square(squares.contains(.nothing) ? .nothing : squares.first ?? .notRecorded, kind)
        }
        return String(localized: "Most \(hours(hour, calendar)), \(perHour(most, kind, isOne: isOne))")
    }

    /// A row that's read as one thing, so it also says how much of it wasn't recorded.
    static func wholeRow(_ squares: [HomeUsage.Square], _ kind: HomeUsageKind?, _ calendar: Calendar, isOne: Bool = false) -> String {
        whole(row(squares, kind, calendar, isOne: isOne), squares)
    }

    /// Adds how many of a row's hours say nothing.
    static func whole(_ row: String, _ squares: [HomeUsage.Square]) -> String {
        let missing = squares.count { $0 == .notRecorded }, unmatched = squares.count { $0 == .unmatched }
        var words = [row]
        if missing > 0, missing < squares.count { words.append(missing == 1 ? String(localized: "1 hour not recorded") : String(localized: "\(missing) hours not recorded")) }
        if unmatched > 0, unmatched < squares.count { words.append(unmatched == 1 ? String(localized: "No days match at 1 hour") : String(localized: "No days match at \(unmatched) hours")) }
        return words.joined(separator: ". ")
    }

    // MARK: A room's patterns (R1 to R11)

    /// A row of the card for VoiceOver, whatever its type. `lights` are what they add in each hour.
    static func wholeRow(_ squares: [HomeUsage.Square], _ type: HomeUsageType, _ calendar: Calendar, isOne: Bool = false, lights: [Double?]? = nil) -> String {
        guard type == .shade || type == .brightness else { return wholeRow(squares, type.kind, calendar, isOne: isOne) }
        let levels = squares.map { if case .amount(let value) = $0 { value } else { 0.0 } }
        guard let most = levels.max(), most > 0, let hour = levels.firstIndex(of: most) else {
            let square = squares.contains(.nothing) ? HomeUsage.Square.nothing : squares.first ?? .notRecorded
            return whole(square == .nothing ? (type == .shade ? String(localized: "Shut") : String(localized: "Dark")) : self.square(square, nil), squares)
        }
        if type == .shade { return whole(String(localized: "Most open \(hours(hour, calendar)), \(percent(most))"), squares) }
        var row = String(localized: "Brightest \(hours(hour, calendar)), \(lux(most))")
        if let added = lights?[hour] ?? nil, let text = fromLights(added) { row += ", " + text }
        return whole(row, squares)
    }

    // MARK: Doors and locks (F21)

    /// A row of doors or locks for VoiceOver: the hour with the most, and what was left open (D10).
    /// `isOne` is a door's or lock's own row, which has its name already.
    static func openRow(_ strip: HomeUsageTogether.Strip, _ type: HomeUsageType, _ usage: HomeUsage, isOne: Bool = false) -> String {
        let isLock = type == .locks, amounts = strip.squares.map { if case .amount(let value) = $0 { value } else { 0.0 } }
        var row: String
        if let most = amounts.max(), most > 0, let hour = amounts.firstIndex(of: most) {
            let hours = hours(hour, usage.calendar), amount = inHour(most, .lights)
            row = isLock ? String(localized: "Unlocked most \(hours), \(amount) of the hour") : String(localized: "Open most \(hours), \(amount) of the hour")
        } else if strip.squares.contains(.nothing) {
            row = isLock ? String(localized: "Locked") : String(localized: "Closed")
        } else { row = square(strip.squares.first ?? .notRecorded, nil) }
        row = whole(row, strip.squares)
        guard let latest = strip.left.last else { return row }
        var left = isLock ? String(localized: "Left unlocked") : String(localized: "Left open")
        if strip.left.count > 1 { left += " " + UsageText.times(strip.left.count) + ", " + String(localized: "the latest") }
        if !isOne { left += " " + latest.device }
        if let span = span(latest, usage, isWide: true) { left += ", " + span }
        return row + ". " + left
    }

    /// "Tue 9:30 PM to Wed 7:04 AM", or with dates where a weekday could be another week's. Only the
    /// end that was seen; nil when neither was.
    static func span(_ left: HomeUsageLeft, _ usage: HomeUsage, isWide: Bool = false) -> String? {
        let calendar = usage.calendar, first = usage.clock.days[usage.shown.lowerBound].range.lowerBound
        // This morning's weekday is also the first day's, which only its start tells apart.
        let isToday = left.start == nil && left.end ?? first >= usage.clock.days[usage.shown.upperBound - 1].range.upperBound
        let hasDates = usage.range != .week || left.cells.count > 6 * 24 || (left.start ?? first) < first || isToday
        func time(_ second: Int, withDay: Bool = true) -> String {
            let date = Date(timeIntervalSince1970: TimeInterval(second))
            var style = Date.FormatStyle.dateTime.hour().minute()
            style.timeZone = calendar.timeZone
            style.locale = calendar.locale ?? .autoupdatingCurrent
            let time = date.formatted(style)
            guard withDay else { return time }
            if hasDates { return String(localized: "\(self.date(date, calendar, isWide: isWide)), \(time)") }
            let days = isWide ? calendar.standaloneWeekdaySymbols : calendar.shortStandaloneWeekdaySymbols
            return "\(days[calendar.component(.weekday, from: date) - 1]) \(time)"
        }
        switch (left.start, left.end) {
        case (let start?, let end?):
            let isSameDay = calendar.isDate(Date(timeIntervalSince1970: TimeInterval(start)), inSameDayAs: Date(timeIntervalSince1970: TimeInterval(end)))
            return String(localized: "\(time(start)) to \(time(end, withDay: !isSameDay))")
        case (let start?, nil): return String(localized: "From \(time(start))")
        case (nil, let end?): return String(localized: "Until \(time(end))")
        case (nil, nil): return nil
        }
    }

    /// Under a door's or a lock's name: the latest time it was left open, and of how many. For the
    /// whole home it says which one.
    static func left(_ line: HomeUsageTogether.Moment.Line, _ usage: HomeUsage) -> String? {
        guard let left = line.left else { return nil }
        let span = span(left.latest, usage) ?? (line.type == .locks ? String(localized: "Left unlocked") : String(localized: "Left open"))
        let named = line.device == nil ? "\(left.latest.device), \(span)" : span
        return left.count == 1 ? named : String(localized: "\(named), the latest of \(left.count)")
    }

    /// Under a light's name in a room with both kinds (F41, U4).
    static func lightKind(_ line: HomeUsageTogether.Moment.Line) -> String? {
        line.device != nil && HomeUsageType.lightKinds.contains(line.type) ? line.type.title : nil
    }

    // MARK: The Doors page (F54)

    /// "Unlocked 5 h 12 min", or "Open 45 min" where there's no lock.
    static func lead(_ numbers: HomeUsageDoorPage.Numbers, isSpoken: Bool = false) -> String {
        guard let lead = numbers.lead else { return numbers.hasLocks && numbers.openings != nil ? String(localized: "Lock not recorded") : square(.notRecorded, nil) }
        // Where it takes two lines, the time stays in one piece.
        let time = isSpoken ? spokenAmount(lead, .locks) : amount(lead, .locks).replacingOccurrences(of: " ", with: "\u{A0}")
        return numbers.hasLocks ? String(localized: "Unlocked \(time)") : String(localized: "Open \(time)")
    }

    /// "2.3 openings"
    static func openings(_ value: Double) -> String {
        let count = number(value)
        return count == number(1) ? String(localized: "1 opening") : String(localized: "\(count) openings")
    }

    /// Under the main number: "2.3 openings", or why there are none to count.
    static func openings(_ numbers: HomeUsageDoorPage.Numbers, perDay: Bool = false) -> String? {
        guard numbers.hasSensors else { return String(localized: "No door sensor") }
        // Without a lock the main number says it.
        guard let openings = numbers.openings else { return numbers.lead == nil ? nil : String(localized: "Door not recorded") }
        return perDay ? String(localized: "\(self.openings(openings)) per day") : self.openings(openings)
    }

    static func spoken(_ numbers: HomeUsageDoorPage.Numbers) -> String {
        let lead = numbers.lead == nil ? lead(numbers) : String(localized: "\(lead(numbers, isSpoken: true)) per day")
        return [lead, openings(numbers, perDay: true)].compactMap(\.self).joined(separator: ", ")
    }

    /// "Open 3 min", "Closed", or why it isn't known.
    static func open(_ state: HomeUsageDoorMoment.State) -> String {
        switch state {
        case .on(let seconds): String(localized: "Open \(inHour(Double(seconds), .locks))")
        case .off: String(localized: "Closed")
        case .unknown(let square): self.square(square, nil)
        }
    }

    /// "Unlocked 60 min", "Locked", or why it isn't known. `isBeside` a door's own state, it says which isn't.
    static func unlocked(_ state: HomeUsageDoorMoment.State, isBeside: Bool = false) -> String {
        switch state {
        case .on(let seconds): String(localized: "Unlocked \(inHour(Double(seconds), .locks))")
        case .off: String(localized: "Locked")
        case .unknown(.notRecorded) where isBeside: String(localized: "Lock not recorded")
        case .unknown(let square): self.square(square, nil)
        }
    }

    /// Of the hour, when it isn't all of it.
    static func recorded(_ seconds: Int?) -> String? { seconds.map { String(localized: "\($0 / 60) min of it recorded") } }

    /// An hour of all the doors for VoiceOver: "Open 3 min, Unlocked 60 min".
    static func hour(_ moment: HomeUsageDoorMoment) -> String {
        if let empty = moment.empty { return square(empty, nil) }
        let states = [moment.all.open, moment.all.unlocked].compactMap(\.self)
        guard states.contains(where: { if case .unknown = $0 { false } else { true } }) else { return square(.notRecorded, nil) }
        return [moment.all.open.map { state in
            if case .unknown = state { String(localized: "Door not recorded") } else { open(state) }
        }, moment.all.unlocked.map { unlocked($0, isBeside: moment.all.open != nil) }, recorded(moment.all.recorded)].compactMap(\.self).joined(separator: ", ")
    }

    /// A day's bar for VoiceOver: "Unlocked 5 hours, 45 minutes, from 4:00 PM to 9:45 PM. Open 6 minutes,
    /// 3 openings. 2 hours not recorded".
    static func day(_ day: HomeUsageDoorDay, _ calendar: Calendar) -> String {
        guard day.through > 0 else { return square(.pending, nil) }
        guard day.isRecorded else { return square(.notRecorded, nil) }
        let isWhole = day.unknownTime < 60 && day.through == 24
        var words: [String] = []
        if let time = day.unlockedTime, time > 0 {
            let stretches = day.unlocked.map { stretch in
                let from = clock(time: stretch.lowerBound, calendar, minutes: 1), to = clock(time: stretch.upperBound, calendar, minutes: 1)
                return from == to ? String(localized: "at \(from)") : String(localized: "from \(from) to \(to)")
            }
            words.append(String(localized: "Unlocked \(spokenAmount(Double(time), .locks)), \(stretches.joined(separator: ", "))"))
        } else if day.unlockedTime != nil, isWhole { words.append(String(localized: "Locked")) }
        if let time = day.openTime, time > 0 {
            let open = String(localized: "Open \(spokenAmount(Double(time), .locks))")
            words.append(day.openings > 0 ? "\(open), \(openings(Double(day.openings)))" : open)
        } else if day.openTime != nil, isWhole { words.append(String(localized: "Closed")) }
        // Closed and locked are only said of a day that's known.
        if words.isEmpty { words.append(day.unlockedTime == nil ? String(localized: "No openings recorded") : String(localized: "Nothing recorded open or unlocked")) }
        if day.unknownTime >= 60 { words.append(String(localized: "\(spokenAmount(Double(day.unknownTime), .locks)) not recorded")) }
        if day.through < 24 { words.append(String(localized: "The rest isn’t on this device yet")) }
        return words.joined(separator: ". ")
    }

    /// A door's bars for 30 or 90 days in short, for VoiceOver: "Unlocked on 28 of 30 days. Open on 27 of
    /// 30 days. 1 day not recorded. 2 days recorded in part".
    static func days(_ row: HomeUsageDoorPage.Row) -> String {
        let days = row.days
        var words: [String] = []
        // What was never recorded isn't none; its number says so.
        if row.numbers.unlocked != nil { words.append(String(localized: "Unlocked on \(days.count { $0.unlockedTime ?? 0 > 0 }) of \(days.count) days")) }
        if row.numbers.open != nil { words.append(String(localized: "Open on \(days.count { $0.openTime ?? 0 > 0 }) of \(days.count) days")) }
        let missing = days.count { $0.through > 0 && !$0.isRecorded }, partly = days.count { $0.isRecorded && $0.unknownTime >= 60 }
        if missing > 0 { words.append(missing == 1 ? String(localized: "1 day not recorded") : String(localized: "\(missing) days not recorded")) }
        if partly > 0 { words.append(partly == 1 ? String(localized: "1 day recorded in part") : String(localized: "\(partly) days recorded in part")) }
        if days.contains(where: { $0.through < 24 }) { words.append(String(localized: "The rest isn’t on this device yet")) }
        return words.joined(separator: ". ")
    }

    static func title(_ moment: HomeUsageDoorMoment, _ calendar: Calendar) -> String {
        String(localized: "\(weekday(moment.weekday, calendar)), \(hours(moment.hour, calendar))")
    }

    static func percent(_ level: Double) -> String { (level / 100).formatted(.percent.precision(.fractionLength(0))) }

    static func lux(_ value: Double) -> String { String(localized: "\(value.formatted(.number.precision(.fractionLength(0)))) lux") }

    /// Nil when they add nothing to speak of.
    static func fromLights(_ lux: Double) -> String? {
        lux < 0.5 ? nil : String(localized: "about \(lux.formatted(.number.precision(.fractionLength(0)))) from lights")
    }

    /// "at 80%", "about 95 from lights", "on 1 of 7 days".
    static func detail(_ line: HomeUsageTogether.Moment.Line) -> String? {
        if let days = line.days { return days.on < days.of ? String(localized: "on \(days.on) of \(days.of) days") : nil }
        guard let level = line.level, line.amount != nil else { return nil }
        return line.type == .brightness ? fromLights(level) : String(localized: "at \(percent(level))")
    }

    /// "13 hours match, on 6 of 7 days".
    static func match(_ match: HomeUsageTogether.Match) -> String {
        switch match.hours {
        case 0: String(localized: "No hours match")
        case 1: String(localized: "1 hour matches, on 1 of \(match.of) days")
        default: String(localized: "\(match.hours) hours match, on \(match.days) of \(match.of) days")
        }
    }

    /// A time of day in hours, to 5 minutes: it's an average, for about where the home is. What happened once
    /// is to the minute.
    static func clock(time hours: Double, _ calendar: Calendar, minutes: Double = 5) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.timeZone = .gmt
        style.locale = calendar.locale ?? .autoupdatingCurrent
        return Date(timeIntervalSince1970: (hours * 60 / minutes).rounded() * minutes * 60).formatted(style)
    }

    /// 0 is Monday.
    static func weekday(_ weekday: Int, _ calendar: Calendar) -> String { calendar.standaloneWeekdaySymbols[(weekday + 1) % 7] }

    static func shortWeekday(_ weekday: Int, _ calendar: Calendar) -> String { calendar.shortStandaloneWeekdaySymbols[(weekday + 1) % 7] }

    /// "8 to 9 PM", "11 AM to 12 PM", or "20 to 21" on a 24-hour clock.
    static func hours(_ hour: Int, _ calendar: Calendar) -> String {
        let from = clock(hour, calendar), to = clock(hour + 1, calendar)
        let half = from.drop { $0.isNumber }
        if !half.isEmpty, to.hasSuffix(half) { return String(localized: "\(String(from.dropLast(half.count))) to \(to)") }
        return String(localized: "\(from) to \(to)")
    }

    /// An hour of any day: a fixed one without a clock change.
    static func clock(_ hour: Int, _ calendar: Calendar) -> String {
        let utc = TimeZone.gmt
        var style = Date.FormatStyle.dateTime.hour()
        style.timeZone = utc
        style.locale = calendar.locale ?? .autoupdatingCurrent
        return Date(timeIntervalSince1970: TimeInterval(hour % 24 * 3600)).formatted(style)
    }

    // MARK: The popover

    static func title(_ moment: HomeUsage.Moment, _ calendar: Calendar) -> String {
        String(localized: "\(weekday(moment.weekday, calendar)), \(hours(moment.hour, calendar))")
    }

    /// "Dec 21", or "Average of 4 Sundays".
    static func when(_ moment: HomeUsage.Moment, _ calendar: Calendar) -> String {
        if let day = moment.day { return date(day, calendar) }
        let name = weekday(moment.weekday, calendar)
        return moment.averaged == 1 ? String(localized: "One \(name)") : String(localized: "Average of \(moment.averaged) \(name)s")
    }

    /// "Dec 21", "Average of 7 days", or why there's nothing.
    static func when(_ moment: HomeUsageTogether.Moment, _ calendar: Calendar) -> String {
        if let day = moment.day { return moment.isMatch ? String(localized: "\(date(day, calendar)), the one day that matches") : date(day, calendar) }
        if moment.isMatch {
            return moment.averaged == 0 ? String(localized: "No days match at this hour") : String(localized: "Average of \(moment.averaged) days that match")
        }
        return moment.averaged == 0 ? square(moment.isPending ? .pending : .notRecorded, nil) : String(localized: "Average of \(moment.averaged) days")
    }

    /// "Dec 21"; for VoiceOver "December 21".
    static func date(_ day: Date, _ calendar: Calendar, isWide: Bool = false) -> String {
        var style = Date.FormatStyle.dateTime.month(isWide ? .wide : .abbreviated).day()
        style.timeZone = calendar.timeZone
        return day.formatted(style)
    }

    /// "Desk Lamp", "Room in Use", or a type for the whole home.
    static func name(_ line: HomeUsageTogether.Moment.Line, isRoom: Bool) -> String {
        line.device ?? (isRoom && line.type == .inUse ? String(localized: "Room in Use") : line.type.spokenTitle)
    }

    /// "42 min", "Open 9 min", or for several "2.3 on at once" and "1.8 rooms".
    static func value(_ line: HomeUsageTogether.Moment.Line) -> String {
        guard let amount = line.amount else { return square(.notRecorded, line.type.kind) }
        switch line.type {
        case .shade: return amount < 1 ? String(localized: "Shut") : String(localized: "Open \(inHour(amount, .lights))")
        case .brightness: return lux(amount)
        case .doors: return amount > 0 ? String(localized: "Open \(inHour(amount, .lights))") : String(localized: "Closed")
        case .locks: return amount > 0 ? String(localized: "Unlocked \(inHour(amount, .lights))") : String(localized: "Locked")
        case .inUse where amount < 1: return String(localized: "Vacant")
        default: break
        }
        guard let kind = line.type.kind else { return amount > 3600 ? rooms(amount) : inHour(amount, .lights) }
        return amount > 3600 && !kind.isCounted && line.device == nil ? perHour(amount, kind) : inHour(amount, kind)
    }

    /// Minutes, since it's within one hour.
    static func inHour(_ value: Double, _ kind: HomeUsageKind) -> String {
        if kind.isCounted { return times(value) }
        // An average can be next to nothing, which isn't none.
        if value > 0, value < 0.5 { return String(localized: "under 1 sec") }
        return value < 59.5 ? String(localized: "\(Int(value.rounded())) sec") : String(localized: "\(Int((value / 60).rounded())) min")
    }

    /// "Scene: Reading", or "Scene: Reading, 3 of 4 times"; nil for one that's gone (H7).
    static func scene(_ scene: HomeUsage.Moment.Scene?, _ names: UsageSceneNames) -> String? {
        guard let scene, let name = names[scene.key] else { return nil }
        return scene.count == scene.checked ? String(localized: "Scene: \(name)")
            : String(localized: "Scene: \(name), \(scene.count) of \(scene.checked) times")
    }

    // MARK: What's missing

    /// Leaving a device out can move an average either way; doors are added up, so it only makes
    /// theirs lower, as missing hours do for any. A device's own page says "total" (`UsageText.uncounted`).
    static func uncounted(_ missing: Int, of count: Int, _ kind: HomeUsageKind) -> String? {
        switch missing {
        case ...0: nil
        case 1 where kind.isCounted: String(localized: "1 of its \(count) devices isn’t recorded, so the average may be too low.")
        case _ where kind.isCounted: String(localized: "\(missing) of its \(count) devices aren’t recorded, so the average may be too low.")
        case 1: String(localized: "1 of its \(count) devices isn’t recorded, so the average may be off.")
        default: String(localized: "\(missing) of its \(count) devices aren’t recorded, so the average may be off.")
        }
    }

    static var missesHours: String { String(localized: "Some hours weren’t recorded, so the average may be too low.") }

    static func empty(_ reason: HomeUsageReport.Empty) -> String {
        switch reason {
        case .noDevices: String(localized: "No devices here have usage.")
        case .firstDay: String(localized: "Home Usage shows full days, so the first one shows tomorrow.")
        case .nothingRecorded: String(localized: "Nothing was recorded on these days.")
        }
    }

    // MARK: Trends (F31)

    static func name(_ part: HomeUsagePart) -> String {
        switch part {
        case .occupied: String(localized: "Occupied")
        case .vacant: String(localized: "Vacant")
        default: String(localized: "All")
        }
    }

    /// "Last 7 days 56 minutes less than average" (F50, E6). At 7 Days it's against the 7 before.
    static func spokenTrend(_ value: Double, _ range: HomeUsageRange, _ kind: HomeUsageKind) -> String {
        spokenTrend(spokenAmount(abs(value), kind), isMore: value > 0, range)
    }

    static func spokenTrend(_ amount: String, isMore: Bool, _ range: HomeUsageRange) -> String {
        switch (range, isMore) {
        case (.week, true): String(localized: "\(amount) more than the 7 days before")
        case (.week, false): String(localized: "\(amount) less than the 7 days before")
        case (_, true): String(localized: "Last 7 days \(amount) more than average")
        case (_, false): String(localized: "Last 7 days \(amount) less than average")
        }
    }

    /// "27 minutes per day, Last 7 days 56 minutes less than average".
    static func spoken(perDay: Double?, trend: Double?, _ range: HomeUsageRange, _ kind: HomeUsageKind) -> String {
        guard let perDay else { return square(.notRecorded, kind) }
        return [spokenPerDay(perDay, kind), trend.map { spokenTrend($0, range, kind) }].compactMap(\.self).joined(separator: ", ")
    }

    /// Beside a card's title while a bar is picked (F50, E4): "Sun, Jan 25", or "Jan 25 to Jan 31".
    static func picked(_ bar: HomeUsageTrend.Bar, _ calendar: Calendar, isSpoken: Bool = false) -> String {
        guard bar.days.count == 1 else { return days(bar, calendar, isSpoken: isSpoken) }
        let weekday = (calendar.component(.weekday, from: bar.start) + 5) % 7
        return "\(isSpoken ? self.weekday(weekday, calendar) : shortWeekday(weekday, calendar)), \(days(bar, calendar, isSpoken: isSpoken))"
    }

    /// "Jan 25", or "Jan 25 to Jan 31" for a week.
    static func days(_ bar: HomeUsageTrend.Bar, _ calendar: Calendar, isSpoken: Bool = false) -> String {
        let start = date(bar.start, calendar, isWide: isSpoken)
        return bar.days.count == 1 ? start : String(localized: "\(start) to \(date(bar.end, calendar, isWide: isSpoken))")
    }

    /// "Vacant 1 hour, Occupied 2 hours, 5 minutes". `shown` are the parts' places in the bar.
    static func spoken(_ bar: HomeUsageTrend.Bar, _ parts: [HomeUsagePart], _ shown: [Int], _ kind: HomeUsageKind) -> String {
        guard let values = bar.values else { return square(bar.isPending ? .pending : .notRecorded, kind) }
        return zip(parts, shown).map { "\(name($0)) \(spokenAmount(values[$1], kind))" }.joined(separator: ", ")
    }

    /// "Added January 25", "Changed March 10".
    static func when(_ mark: HomeUsageTrend.Mark, _ calendar: Calendar) -> String {
        let day = date(mark.date, calendar, isWide: true)
        return mark.mark.changed == nil ? String(localized: "Added \(day)") : String(localized: "Changed \(day)")
    }

    /// "Room Empty, added January 25".
    static func spoken(_ mark: HomeUsageTrend.Mark, _ calendar: Calendar) -> String {
        let day = date(mark.date, calendar, isWide: true)
        return mark.mark.changed == nil ? String(localized: "\(AccentNames.shown(mark.automation.name)), added \(day)") : String(localized: "\(AccentNames.shown(mark.automation.name)), changed \(day)")
    }

    /// What changed: "Now runs all day. Before, 6 PM to 11 PM." when both can be said, else "Hours
    /// changed". Nil for one that was added.
    static func changed(_ mark: AutomationMark, _ calendar: Calendar) -> String? {
        guard var parts = mark.changed, !parts.isEmpty else { return mark.changed == nil ? nil : String(localized: "Changed") }
        var hours: String?
        if let before = mark.before, let after = mark.after {
            hours = String(localized: "Now runs \(self.hours(after, calendar)). Before, \(self.hours(before, calendar)).")
            parts.removeAll { $0 == .hours }
        }
        let names = parts.map { part in
            switch part {
            case .start: String(localized: "what starts it")
            case .hours: String(localized: "hours")
            case .conditions: String(localized: "conditions")
            case .days: String(localized: "days")
            case .sets: String(localized: "what it sets")
            }
        }
        guard !names.isEmpty else { return hours }
        let list = names.formatted(.list(type: .and).locale(calendar.locale ?? .autoupdatingCurrent)), first = list.prefix(1).uppercased() + list.dropFirst()
        return hours.map { String(localized: "\($0) \(first) also changed.") } ?? String(localized: "\(first) changed")
    }

    /// "all day", "6 PM to 11 PM", "6:30 PM to 11 PM".
    static func hours(_ hours: AutomationHours, _ calendar: Calendar) -> String {
        guard let from = hours.from, let to = hours.to else { return String(localized: "all day") }
        func time(_ minutes: Int) -> String {
            guard minutes % 60 != 0 else { return clock(minutes / 60, calendar) }
            var style = Date.FormatStyle.dateTime.hour().minute()
            style.timeZone = .gmt
            style.locale = calendar.locale ?? .autoupdatingCurrent
            return Date(timeIntervalSince1970: TimeInterval(minutes * 60)).formatted(style)
        }
        return String(localized: "\(time(from)) to \(time(to))")
    }

    /// The change between two amounts that are both shown, so it's the difference of what's read.
    static func change(from before: Double, to after: Double, _ kind: HomeUsageKind) -> String { change(difference(before, after, kind), kind) }

    static func spokenChange(from before: Double, to after: Double, _ kind: HomeUsageKind) -> String { spokenChange(difference(before, after, kind), kind) }

    private static func difference(_ before: Double, _ after: Double, _ kind: HomeUsageKind) -> Double {
        kind.isCounted ? after - before : Double(whole(after) - whole(before))
    }

    static func spoken(from before: Double, to after: Double, _ kind: HomeUsageKind) -> String {
        String(localized: "from \(spokenAmount(before, kind)) to \(spokenAmount(after, kind))")
    }
}
