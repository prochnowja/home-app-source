import Foundation

// What a device's Usage page says (P3, V2; option A), worked out
// from the blocks. Pure, so its numbers are tested; `DeviceUsagePage` only draws it.

/// The device a Usage page is about, with this device's own choices already applied (V2b): a wall
/// switch and its relay are one device, and Show As says what kind it is.
nonisolated struct UsageSubject: Equatable, Codable, Sendable {
    enum Kind: Equatable, Codable, Sendable {
        case light, powerSwitch, fan, purifier, humidifier, thermostat, contact, lock, garage, shade, media
    }

    var kind: Kind
    /// This device's HomeKit service IDs: the device's own, its relay's, or all of a group's.
    var services: [String]
    /// The lock combined with a door.
    var lock: String? = nil
    /// The media bridge's ID, for a TV or speaker it reports.
    var bridgeID: String? = nil
    /// The accessory of a TV or speaker that only HomeKit reports.
    var mediaAccessory: String? = nil
    /// A fan's or purifier's step, which names its speeds.
    var step: Double? = nil
}

nonisolated extension UsageSubject {
    /// The device as this iPad or iPhone shows it: its relay counts as part of it, and Show As has
    /// already made it a light, a fan or a switch. Nil for what has no usage: a button, a vacuum.
    static func make(_ device: Device, in room: RoomSnapshot, choices: RoomChoices) -> UsageSubject? {
        // A fixture and a thermostat have their service's ID, as their stand-in device does.
        if let fixture = room.fixtures.first(where: { $0.id == device.id }) {
            switch fixture.kind {
            case .shade: return UsageSubject(kind: .shade, services: [fixture.id])
            case .garageDoor: return UsageSubject(kind: .garage, services: [fixture.id])
            case .lock: return UsageSubject(kind: .lock, services: [fixture.id])
            case .contact: return contact(fixture.id, lock: nil)
            case .button, .vacuum: return nil
            case .outlet: break
            }
        }
        if room.thermostats.contains(where: { $0.id == device.id }) { return UsageSubject(kind: .thermostat, services: [device.id]) }
        let kind: Kind
        switch device.kind {
        case .light: kind = .light
        case .outlet, .powerSwitch: kind = .powerSwitch
        case .fan: kind = .fan
        case .purifier: kind = .purifier
        case .humidifier: kind = .humidifier
        case .shade: kind = .shade
        case .lock: kind = .lock
        case .garageDoor: kind = .garage
        case .television, .speaker:
            let prefix = "media-bridge:"
            guard device.id.hasPrefix(prefix) else { return UsageSubject(kind: .media, services: [], mediaAccessory: device.id) }
            return UsageSubject(kind: .media, services: [], bridgeID: String(device.id.dropFirst(prefix.count)))
        }
        let relay = RoomArrangement.relay(of: device, in: room, choices: choices)
        return UsageSubject(kind: kind, services: (device.channels + (relay?.channels ?? [])).map(\.id), step: device.channels.first?.levelStep)
    }

    static func contact(_ id: String, lock: String?) -> UsageSubject { UsageSubject(kind: .contact, services: [id], lock: lock) }
}

nonisolated enum UsageChart: Equatable, Sendable {
    enum Tone: Equatable, Sendable { case light, powerSwitch, air, water, media, open, heat, cool }

    /// A day from midnight to midnight; taller is brighter or faster.
    struct Strip: Equatable, Sendable {
        struct Piece: Equatable, Sendable {
            var range: Range<Int>
            /// Nil when it was on at a level nobody recorded.
            var level: Double?
        }

        var title: String
        var tone: Tone
        var day: Range<Int>
        var levels: [Piece]
        /// Not recorded: hatched.
        var gaps: [Range<Int>]
        /// Nothing's known after this yet.
        var through: Int
        var spoken: String

        /// The pieces to draw. A whole time on that's shorter than `least` is widened to it, so a
        /// door opened for seconds can be seen, as one piece at the level it held longest. A short
        /// piece within a longer time on keeps its own width: widened, it would claim time it
        /// didn't have.
        func drawn(least: Int) -> [Piece] {
            var spells: [[Piece]] = []
            for piece in levels {
                if let end = spells.last?.last?.range.upperBound, piece.range.lowerBound <= end {
                    spells[spells.count - 1].append(piece)
                } else {
                    spells.append([piece])
                }
            }
            return spells.enumerated().flatMap { index, spell -> [Piece] in
                let start = spell[0].range.lowerBound, end = spell[spell.count - 1].range.upperBound
                guard end - start < least, let longest = spell.max(by: { $0.range.count < $1.range.count }) else { return spell }
                let next = index + 1 < spells.count ? spells[index + 1][0].range.lowerBound : day.upperBound
                return [Piece(range: start..<max(end, min(start + least, next)), level: longest.level)]
            }
        }
    }

    struct Line: Equatable, Sendable {
        struct Point: Equatable, Sendable {
            var second: Int
            var value: Double
            /// Points on either side of a gap aren't joined.
            var part: Int
        }

        var title: String
        var tone: Tone
        var day: Range<Int>
        var points: [Point]
        var gaps: [Range<Int>]
        var spoken: String
    }

    /// Seven days.
    struct Bars: Equatable, Sendable {
        struct Day: Equatable, Sendable {
            var start: Int
            var value: Double
            /// "5.1"; nil when nothing was recorded that day.
            var label: String?
            /// Nothing from that day has reached this device yet, which isn't the same as not recorded.
            var isPending = false
        }

        var title: String
        var tone: Tone
        var days: [Day]
        var spoken: String
    }

    case strip(Strip), line(Line), bars(Bars)
}

nonisolated struct UsagePage: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var title: String
        var value: String
        var id: String { title }
    }

    enum Span: String, CaseIterable, Sendable { case today, week }

    var total: String
    var caption: String
    var charts: [UsageChart]
    var rows: [Row]
    /// Said when part of the device isn't counted.
    var note: String?
}

/// Why there's no page to show.
nonisolated enum UsageProblem: Equatable, Sendable {
    /// Two devices have the same room, name and type.
    case duplicate
    /// The Mac has nothing for this device.
    case notRecorded
}

/// Text for lengths of time, the same everywhere.
nonisolated enum UsageText {
    /// "2 h 39 min", "45 min", "20 sec".
    static func duration(_ seconds: Int) -> String {
        if seconds > 0, seconds < 60 { return String(localized: "\(seconds) sec") }
        let minutes = Int((Double(seconds) / 60).rounded())
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return String(localized: "\(rest) min") }
        return rest == 0 ? String(localized: "\(hours) h") : String(localized: "\(hours) h \(rest) min")
    }

    /// When something was last seen: "3 h ago", or the day after a day.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        return seconds < 24 * 3600 ? String(localized: "\(duration(seconds)) ago")
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// For VoiceOver: "2 hours, 39 minutes".
    static func spoken(_ seconds: Int) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds > 0 && seconds < 60 ? [.seconds] : [.hours, .minutes]
        // Rounded to the minute first, the way `duration` is, so both say the same.
        let rounded = seconds < 60 ? seconds : Int((Double(seconds) / 60).rounded()) * 60
        return Duration.seconds(rounded).formatted(.units(allowed: units, width: .wide))
    }

    static func times(_ count: Int) -> String { count == 1 ? String(localized: "1 time") : String(localized: "\(count) times") }

    /// Said beside a total that leaves some devices out; nil when it has them all.
    static func uncounted(_ missing: Int, of count: Int) -> String? {
        switch missing {
        case ...0: nil
        case 1: String(localized: "1 of its \(count) devices isn’t recorded, so the total may be too low.")
        default: String(localized: "\(missing) of its \(count) devices aren’t recorded, so the total may be too low.")
        }
    }
}

/// Makes the pages for one device.
nonisolated struct UsagePageMaker {
    let subject: UsageSubject
    let history: UsageHistory
    let heartbeat: UsageHeartbeat
    /// How this device gets its usage; nil on the Mac that records.
    let fetch: UsageFetch?
    let now: Date
    var calendar = Calendar.current

    /// The Mac's IDs for the device.
    let main: [String]
    private let companions: [String: [String]]
    private let lock: String?
    /// How many of its lights, or a switch and its relay, have nothing recorded, so the totals leave them out.
    let uncounted: Int

    /// Finds the device among the Mac's; throws why it can't.
    init(subject: UsageSubject, keys: UsageKeys, directory: UsageDirectory, history: UsageHistory, heartbeat: UsageHeartbeat,
         fetch: UsageFetch? = nil, now: Date, calendar: Calendar = .current) throws(Unavailable) {
        self.subject = subject
        self.history = history
        self.heartbeat = heartbeat
        self.fetch = fetch
        self.now = now
        self.calendar = calendar
        if let bridgeID = subject.bridgeID {
            main = [UsageID.media(bridgeID)]
            uncounted = 0
            companions = [:]
            lock = nil
        } else {
            let services = subject.mediaAccessory.map { keys.services(of: $0, kinds: ["television", "speaker"]) } ?? subject.services
            let matches = services.map { directory.match($0, in: keys) }
            let found = matches.compactMap { match -> UsageDirectory.Entry? in if case .found(let entry) = match { entry } else { nil } }
            // One part that can't be matched would leave its time out without a word.
            if matches.contains(.duplicate) { throw Unavailable(problem: .duplicate) }
            guard !found.isEmpty else { throw Unavailable(problem: .notRecorded) }
            main = found.map(\.id)
            // A TV's or speaker's services aren't all timed, so only a group's or a relay's count here.
            let recorded = found.count { entry in history.blocks.contains { $0.pieces[entry.id] != nil } }
            uncounted = subject.services.isEmpty ? 0 : services.count - recorded
            companions = Dictionary(grouping: ["filter", "airQualitySensor", "humiditySensor"].flatMap { kind in
                found.flatMap { directory.companions(of: $0, kind: kind) }
            }, by: \.kind).mapValues { $0.map(\.id) }
            if let service = subject.lock, case .found(let entry) = directory.match(service, in: keys) { lock = entry.id } else { lock = nil }
        }
        guard history.blocks.contains(where: { block in main.contains { block.pieces[$0] != nil } }) else { throw Unavailable(problem: .notRecorded) }
    }

    struct Unavailable: Error, Equatable { var problem: UsageProblem }

    // MARK: Shared

    /// When this device's log was last recording: the bridge's for a TV or speaker it reports.
    var lastSeen: Date? { subject.bridgeID == nil ? heartbeat.home : heartbeat.media }
    /// Whether this is the latest, and if not, whether the recorder is to blame (V4).
    var freshness: UsageFreshness { .make(lastSeen: lastSeen, heartbeat: heartbeat, fetch: fetch, now: now) }

    private var note: String? { UsageText.uncounted(uncounted, of: subject.services.count) }

    private var today: UsageDate { UsageDate(containing: now, calendar: calendar) }
    private var week: [UsageDate] { UsageDate.last(7, endingWith: now, calendar: calendar) }

    /// Up to here the time is either recorded or missing. After it there's nothing to say yet: a
    /// recorder that's a few minutes behind isn't a gap, and neither is what this device hasn't got.
    private var through: Int {
        let now = Int(now.timeIntervalSince1970)
        guard let lastSeen else { return now }
        if case .recorderLate = freshness { return now }
        return min(now, Int(lastSeen.timeIntervalSince1970))
    }

    private func soFar(_ day: Range<Int>) -> Range<Int> { day.lowerBound..<max(day.lowerBound, min(day.upperBound, through)) }

    private func isRecorded(_ activity: UsageWhat.Activity) -> Bool {
        history.blocks.contains { block in main.contains { id in activity.whats.contains { block.pieces[id]?[$0] != nil } } }
    }

    /// What this kind of device is timed and counted by.
    var activity: UsageWhat.Activity {
        switch subject.kind {
        case .light, .powerSwitch, .fan, .purifier: .on
        // Without its activity, all that's known is that it was on.
        case .humidifier: isRecorded(.misting) ? .misting : .on
        case .media: isRecorded(.playing) ? .playing : .on
        case .contact, .garage, .shade: .open
        case .lock: .unlocked
        case .thermostat: coolsMore ? .cooling : .heating
        }
    }

    private var coolsMore: Bool {
        let range = week[0].range.lowerBound..<today.range.upperBound
        return history.activity(.cooling, of: main).seconds(in: range) > history.activity(.heating, of: main).seconds(in: range)
    }

    private var isCounted: Bool { [.contact, .garage, .shade].contains(subject.kind) }

    private var tone: UsageChart.Tone {
        switch subject.kind {
        case .light: .light
        case .powerSwitch: .powerSwitch
        case .fan, .purifier: .air
        case .humidifier: .water
        case .media: .media
        case .contact, .garage, .shade, .lock: .open
        case .thermostat: activity == .cooling ? .cool : .heat
        }
    }

    /// "on", "misting", for the caption under the total.
    private func caption(_ activity: UsageWhat.Activity, week: Bool) -> String {
        switch (activity, week) {
        case (.on, false): String(localized: "on today")
        case (.playing, false): String(localized: "playing today")
        case (.open, false): String(localized: "opened today")
        case (.unlocked, false): String(localized: "unlocked today")
        case (.heating, false): String(localized: "heating today")
        case (.cooling, false): String(localized: "cooling today")
        case (.misting, false): String(localized: "misting today")
        case (.occupied, false): String(localized: "in use today")
        case (.on, true): String(localized: "a day on average")
        case (.playing, true): String(localized: "playing a day on average")
        case (.open, true): String(localized: "opened in 7 days")
        case (.unlocked, true): String(localized: "unlocked a day on average")
        case (.heating, true): String(localized: "heating a day on average")
        case (.cooling, true): String(localized: "cooling a day on average")
        case (.misting, true): String(localized: "misting a day on average")
        case (.occupied, true): String(localized: "in use a day on average")
        }
    }

    private func time(_ second: Int) -> String { date(second).formatted(style.hour().minute()) }
    private func weekday(_ second: Int) -> String { date(second).formatted(style.weekday(.wide)) }
    private func date(_ second: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(second)) }
    private var style: Date.FormatStyle { Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone) }

    func page(_ span: UsagePage.Span) -> UsagePage { span == .today ? todayPage() : weekPage() }

    // MARK: Today

    private func todayPage() -> UsagePage {
        let activity = activity, day = today.range
        let on = history.activity(activity, of: main)
        let seconds = on.seconds(in: day), count = on.count(in: day)
        var charts = [strip(on, activity: activity, title: stripTitle(activity), tone: tone, day: day)]
        var rows: [UsagePage.Row] = []
        func row(_ title: String, _ value: String?) { if let value { rows.append(.init(title: title, value: value)) } }

        switch subject.kind {
        case .light, .powerSwitch:
            row(String(localized: "Turned on"), UsageText.times(count))
            row(String(localized: "On since"), since(on))
            row(String(localized: "On while the room was empty"), emptySeconds(on, in: day).map(UsageText.duration))
        case .fan, .purifier:
            let speeds = UsageHistory.seconds(at: history.levels(of: main, during: .on), in: day).filter { $0.level > 0 }
            if speeds.count == 1 {
                // All day at one speed: its time is the total above.
                row(String(localized: "Speed"), FanSpeed.text(speeds[0].level, step: subject.step))
            } else {
                for speed in speeds.prefix(3) { row(speedTitle(speed.level), UsageText.duration(speed.seconds)) }
            }
            if rows.isEmpty { row(String(localized: "Turned on"), UsageText.times(count)) }
            row(String(localized: "On since"), subject.kind == .fan ? since(on) : nil)
            if subject.kind == .purifier {
                if let air = pm25(day) { charts.append(air) } else { row(String(localized: "Air quality"), airQuality(day)) }
                row(String(localized: "Filter left"), filterPieces.last.map { percent($0.value) })
            }
        case .humidifier:
            if let humidity = humidity(day) { charts.append(humidity) }
            if activity == .misting { row(String(localized: "On for"), isRecorded(.on) ? UsageText.duration(history.activity(.on, of: main).seconds(in: day)) : nil) }
            row(String(localized: "Target"), spread(values("targetHumidity", in: day), percent))
        case .thermostat:
            let other: UsageWhat.Activity = activity == .heating ? .cooling : .heating
            let also = history.activity(other, of: main).seconds(in: day)
            row(String(localized: "Longest run"), seconds > 0 ? UsageText.duration(on.longest(in: day)) : nil)
            row(other == .cooling ? String(localized: "Cooling") : String(localized: "Heating"), also > 0 ? UsageText.duration(also) : nil)
            row(String(localized: "Target"), spread(targets(day), temperature))
            row(String(localized: "Room"), spread(main.flatMap { history.averages($0, "temperature", in: day).map(\.value) }, temperature))
        case .contact, .garage, .shade:
            row(String(localized: "Last opened"), on.runs.last { $0.changed && day.contains($0.start) }.map { time($0.start) })
            row(String(localized: "Longest open"), seconds > 0 ? UsageText.duration(on.longest(in: day)) : nil)
            if let lock {
                let unlocked = history.activity(.unlocked, of: [lock])
                row(String(localized: "Unlocked for"), unlocked.recordedSeconds(in: day) > 0 ? UsageText.duration(unlocked.seconds(in: day)) : nil)
            }
        case .lock:
            row(String(localized: "Unlocked"), UsageText.times(count))
            row(String(localized: "Last unlocked"), on.runs.last { $0.changed && day.contains($0.start) }.map { time($0.start) })
            row(String(localized: "Longest unlocked"), seconds > 0 ? UsageText.duration(on.longest(in: day)) : nil)
        case .media:
            for app in apps(day) { row(app.app, UsageText.duration(app.seconds)) }
            if rows.isEmpty { row(activity == .playing ? String(localized: "Played") : String(localized: "Turned on"), UsageText.times(count)) }
        }
        // Nothing known about today isn't zero.
        if on.recordedSeconds(in: day) == 0, count == 0 {
            return UsagePage(total: "–", caption: day.lowerBound >= through ? String(localized: "nothing from today yet") : String(localized: "not recorded today"), charts: charts, rows: [], note: note)
        }
        return UsagePage(total: isCounted ? UsageText.times(count) : UsageText.duration(seconds),
                         caption: caption(activity, week: false), charts: charts, rows: rows, note: note)
    }

    private var hasLevels: Bool {
        main.contains { id in history.blocks.contains { block in UsageWhat.levels.contains { block.pieces[id]?[$0] != nil } } }
    }

    private func stripTitle(_ activity: UsageWhat.Activity) -> String {
        switch (subject.kind, activity) {
        case (.light, _) where hasLevels: return String(localized: "Brightness")
        case (.fan, _) where hasLevels, (.purifier, _) where hasLevels: return String(localized: "Speed")
        case (_, .on): return String(localized: "On")
        case (_, .playing): return String(localized: "Playing")
        case (_, .open): return String(localized: "Open")
        case (_, .unlocked): return String(localized: "Unlocked")
        case (_, .heating): return String(localized: "Heating")
        case (_, .cooling): return String(localized: "Cooling")
        case (_, .misting): return String(localized: "Misting")
        case (_, .occupied): return String(localized: "In Use")
        }
    }

    private func strip(_ on: UsageActivity, activity: UsageWhat.Activity, title: String, tone: UsageChart.Tone, day: Range<Int>) -> UsageChart {
        // Full height is on, for what has no levels. Where it has them but none is known, it says so.
        let showsLevels = activity == .on || activity == .open
        let levels = showsLevels ? history.levels(of: main, during: activity) : []
        let covered = UsageRanges.union(levels.map(\.range))
        let plain = on.runs.flatMap { UsageRanges.subtract(covered, from: $0.start..<max($0.end, $0.start + 1)) }
        let pieces = levels.map { UsageChart.Strip.Piece(range: $0.range, level: $0.level) }
            + plain.map { UsageChart.Strip.Piece(range: $0, level: showsLevels && hasLevels ? nil : 100) }
        let shown = pieces.compactMap { piece -> UsageChart.Strip.Piece? in
            let range = piece.range.clamped(to: day)
            return range.isEmpty ? nil : UsageChart.Strip.Piece(range: range, level: piece.level)
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        let gaps = on.gaps(in: soFar(day))
        var spoken = isCounted ? "\(UsageText.times(on.count(in: day))), \(UsageText.spoken(on.seconds(in: day)))" : UsageText.spoken(on.seconds(in: day))
        if let missing = missing(gaps) { spoken += ". " + missing }
        return .strip(.init(title: title, tone: tone, day: day, levels: shown, gaps: gaps, through: soFar(day).upperBound, spoken: spoken))
    }

    private func missing(_ gaps: [Range<Int>]) -> String? {
        let seconds = UsageRanges.seconds(gaps)
        return seconds >= 60 ? String(localized: "Not recorded for \(UsageText.spoken(seconds))") : nil
    }

    /// "8:18 PM", when it's still on, it was seen to turn on, and the recorder is up to date.
    private func since(_ on: UsageActivity) -> String? {
        guard freshness == .upToDate, let lastSeen, let run = on.runs.last, run.changed,
              run.end >= Int(lastSeen.timeIntervalSince1970) - 1 else { return nil }
        return run.start >= today.range.lowerBound ? time(run.start) : date(run.start).formatted(style.weekday(.abbreviated).hour().minute())
    }

    private func emptySeconds(_ on: UsageActivity, in range: Range<Int>) -> Int? {
        guard let empty = main.lazy.compactMap({ history.occupancy(around: $0)?.empty }).first, !empty.isEmpty else { return nil }
        return UsageRanges.seconds(UsageRanges.intersection(on.runs.map { UsageActivity.clip($0, range) }.filter { !$0.isEmpty }, empty))
    }

    /// "On high" on a fan with two or three speeds, else "On at 60%".
    private func speedTitle(_ level: Int) -> String {
        guard let name = FanSpeed.name(level, step: subject.step) else { return String(localized: "On at \(level)%") }
        return String(localized: "On \(name.lowercased())")
    }

    private func percent(_ value: Double) -> String { (value / 100).formatted(.percent.precision(.fractionLength(0))) }

    private func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    /// "68° to 71°", or the one value.
    private func spread(_ values: [Double], _ text: (Double) -> String) -> String? {
        guard let low = values.min().map(text), let high = values.max().map(text) else { return nil }
        return low == high ? low : String(localized: "\(low) to \(high)")
    }

    /// The values it had during `range`.
    private func values(_ what: String, in range: Range<Int>) -> [Double] {
        main.flatMap { history.pieces($0, what) }.filter { $0.start < range.upperBound && $0.end >= range.lowerBound }.map(\.value)
    }

    /// Auto keeps between two targets; heating or cooling alone has one.
    private func targets(_ range: Range<Int>) -> [Double] {
        let modes = values("thermostatMode", in: range)
        var targets: [Double] = []
        if modes.contains(3) { targets += values("heatTo", in: range) + values("coolTo", in: range) }
        if targets.isEmpty || modes.contains(where: { $0 == 1 || $0 == 2 }) { targets += values("targetTemperature", in: range) }
        return targets
    }

    private var filterPieces: [UsagePiece] {
        ((companions["filter"] ?? []) + main).lazy.map { history.pieces($0, "filterLife") }.first { !$0.isEmpty } ?? []
    }

    private func pm25(_ day: Range<Int>) -> UsageChart? {
        line((companions["airQualitySensor"] ?? []) + main, "pm25", title: String(localized: "PM2.5, µg/m³"), tone: .air, day: day) {
            $0.formatted(.number.precision(.fractionLength(0)))
        }
    }

    private func humidity(_ day: Range<Int>) -> UsageChart? {
        line(main + (companions["humiditySensor"] ?? []), "humidity", title: String(localized: "Room Humidity"), tone: .water, day: day, percent)
    }

    private func airQuality(_ day: Range<Int>) -> String? {
        let sensors = (companions["airQualitySensor"] ?? []) + main
        let values = sensors.flatMap { history.pieces($0, "airQuality") }
            .filter { $0.start < day.upperBound && $0.end >= day.lowerBound && $0.value > 0 }.map(\.value)
        return spread(values) { SensorReading(id: "", kind: .airQuality, value: $0, sensorName: "").text }
    }

    private func line(_ devices: [String], _ what: String, title: String, tone: UsageChart.Tone, day: Range<Int>,
                      _ text: (Double) -> String) -> UsageChart? {
        guard let averages = devices.lazy.map({ history.averages($0, what, in: day) }).first(where: { !$0.isEmpty }),
              let peak = averages.max(by: { $0.value < $1.value }), let low = averages.map(\.value).min() else { return nil }
        var points: [UsageChart.Line.Point] = []
        for average in averages {
            let part = points.last.map { average.second - $0.second > 2 * UsageBlock.slot ? $0.part + 1 : $0.part } ?? 0
            points.append(.init(second: average.second, value: average.value, part: part))
        }
        let slots = UsageRanges.union(averages.map { $0.second..<$0.second + UsageBlock.slot })
        // Averages come 5 minutes at a time, so shorter holes than that aren't gaps.
        let gaps = UsageRanges.subtract(slots, from: soFar(day)).filter { $0.count > UsageBlock.slot }
        let top = String(localized: "peak \(text(peak.value)) at \(time(peak.second))")
        var spoken = String(localized: "\(text(low)) to \(text(peak.value)), \(top)")
        if let missing = missing(gaps) { spoken += ". " + missing }
        return .line(.init(title: "\(title) (\(top))", tone: tone, day: day, points: points, gaps: gaps, spoken: spoken))
    }

    private func apps(_ range: Range<Int>) -> [(app: String, seconds: Int)] {
        main.first.map { history.apps(of: $0, in: range) } ?? []
    }

    // MARK: 7 Days

    private func weekPage() -> UsagePage {
        let activity = activity, days = week
        let range = days[0].range.lowerBound..<days[days.count - 1].range.upperBound
        let on = history.activity(activity, of: main)
        let each = days.map { day in
            (day: day.range, seconds: on.seconds(in: day.range), count: on.count(in: day.range), recorded: on.recordedSeconds(in: day.range) > 0)
        }
        // A day with nothing recorded isn't a day it was off, so it isn't in the average.
        let recorded = each.filter(\.recorded)
        let total = isCounted ? UsageText.times(each.reduce(0) { $0 + $1.count })
            : UsageText.duration(recorded.isEmpty ? 0 : each.reduce(0) { $0 + $1.seconds } / recorded.count)
        let bars = UsageChart.Bars(
            title: isCounted ? String(localized: "Times Opened") : weekTitle(activity), tone: tone,
            days: each.map { day in
                let hours = Double(day.seconds) / 3600
                let label = isCounted ? day.count.formatted() : hours.formatted(.number.precision(.fractionLength(0...1)))
                return .init(start: day.day.lowerBound, value: isCounted ? Double(day.count) : hours, label: day.recorded ? label : nil,
                             isPending: !day.recorded && day.day.lowerBound >= through)
            },
            spoken: each.map { day in
                let value = !day.recorded ? day.day.lowerBound >= through ? String(localized: "nothing yet") : String(localized: "not recorded") : isCounted ? UsageText.times(day.count) : UsageText.spoken(day.seconds)
                return "\(weekday(day.day.lowerBound)), \(value)"
            }.joined(separator: ". "))

        var rows: [UsagePage.Row] = []
        func row(_ title: String, _ value: String?) { if let value { rows.append(.init(title: title, value: value)) } }
        let longest = each.map { (day: $0.day, seconds: on.longest(in: $0.day)) }.max { $0.seconds < $1.seconds }
        let longestText = longest.flatMap { $0.seconds > 0 ? "\(UsageText.duration($0.seconds)), \(weekday($0.day.lowerBound))" : nil }
        switch subject.kind {
        case .light, .powerSwitch:
            row(String(localized: "Usually on"), usualTimes(on, days: recorded.map(\.day)))
            if subject.kind == .light {
                let levels = history.levels(of: main, during: .on).map { UsageLevel(range: $0.range, level: ($0.level / 5).rounded() * 5) }
                row(String(localized: "Usual brightness"), UsageHistory.seconds(at: levels, in: range).first.map { percent(Double($0.level)) })
            }
        case .fan, .purifier:
            row(String(localized: "Usual speed"), usualSpeed(range))
            row(String(localized: "Turned on"), UsageText.times(on.count(in: range)))
            if subject.kind == .purifier { row(String(localized: "Filter used this week"), filterUsed(range)) }
        case .humidifier:
            row(String(localized: "Target"), spread(values("targetHumidity", in: range), percent))
            let humidity = (main + (companions["humiditySensor"] ?? [])).lazy.map { history.averages($0, "humidity", in: range).map(\.value) }.first { !$0.isEmpty }
            row(String(localized: "Room humidity"), spread(humidity ?? [], percent))
        case .thermostat:
            let busiest = each.max { $0.seconds < $1.seconds }.flatMap { $0.seconds > 0 ? $0 : nil }
            row(String(localized: "Busiest day"), busiest.map { "\(weekday($0.day.lowerBound)), \(UsageText.duration($0.seconds))" })
            row(String(localized: "Target"), spread(targets(range), temperature))
        case .contact, .garage, .shade:
            row(String(localized: "Longest open"), longestText)
            if let lock { row(String(localized: "Left unlocked overnight"), nights(history.activity(.unlocked, of: [lock]), days: days)) }
        case .lock:
            row(String(localized: "Unlocked"), UsageText.times(on.count(in: range)))
            row(String(localized: "Longest unlocked"), longestText)
            row(String(localized: "Left unlocked overnight"), nights(on, days: days))
        case .media:
            for app in apps(range) { row(app.app, UsageText.duration(app.seconds)) }
            if rows.isEmpty { row(activity == .playing ? String(localized: "Played") : String(localized: "Turned on"), UsageText.times(on.count(in: range))) }
        }
        return UsagePage(total: total, caption: caption(activity, week: true), charts: [.bars(bars)], rows: rows, note: note)
    }

    private func weekTitle(_ activity: UsageWhat.Activity) -> String {
        switch activity {
        case .on, .open, .occupied: String(localized: "Hours On")
        case .playing: String(localized: "Hours Playing")
        case .unlocked: String(localized: "Hours Unlocked")
        case .heating: String(localized: "Hours Heating")
        case .cooling: String(localized: "Hours Cooling")
        case .misting: String(localized: "Hours Misting")
        }
    }

    /// The speed it ran at most, apart for the room empty and in use when those differ.
    private func usualSpeed(_ range: Range<Int>) -> String? {
        let levels = history.levels(of: main, during: .on).filter { $0.level > 0 }
        func usual(_ within: [Range<Int>]) -> String? {
            let inside = levels.flatMap { level in
                UsageRanges.intersection([level.range], within).map { UsageLevel(range: $0, level: level.level) }
            }
            return UsageHistory.seconds(at: inside, in: range).first.map { FanSpeed.text($0.level, step: subject.step) }
        }
        if let occupancy = main.first.flatMap(history.occupancy(around:)), let empty = usual(occupancy.empty),
           let occupied = usual(occupancy.occupied), empty != occupied {
            return String(localized: "\(empty) empty, \(occupied) occupied")
        }
        return usual([range])
    }

    /// Only what went down: a new filter puts it back up.
    private func filterUsed(_ range: Range<Int>) -> String? {
        let values = filterPieces.filter { $0.start < range.upperBound && $0.end >= range.lowerBound }.map(\.value)
        guard values.count > 1 else { return values.isEmpty ? nil : percent(0) }
        return percent(zip(values, values.dropFirst()).reduce(0) { $0 + max(0, $1.0 - $1.1) })
    }

    /// Nights it was unlocked at 3 AM, of those recorded then.
    private func nights(_ unlocked: UsageActivity, days: [UsageDate]) -> String? {
        let states = days.compactMap { day -> Bool? in
            day.night(calendar).flatMap(unlocked.isOn(at:))
        }
        guard !states.isEmpty else { return nil }
        let count = states.count(where: \.self)
        return count == 0 ? String(localized: "Never") : count == 1 ? String(localized: "1 night") : String(localized: "\(count) nights")
    }

    /// "6:30 AM and 5:15 PM": up to three times of day it was turned on, each within half an hour on
    /// more than half of the days recorded, and on at least three. Nothing when there's no such habit.
    private func usualTimes(_ on: UsageActivity, days: [Range<Int>]) -> String? {
        var starts = days.enumerated().flatMap { index, day in
            on.runs.filter { $0.changed && day.contains($0.start) }.map { run in
                let time = calendar.dateComponents([.hour, .minute], from: date(run.start))
                return (day: index, minute: (time.hour ?? 0) * 60 + (time.minute ?? 0))
            }
        }
        var usual: [Int] = []
        while usual.count < 3 {
            let best = starts.map { start in starts.filter { (0...60).contains($0.minute - start.minute) } }
                .max { Set($0.map(\.day)).count < Set($1.map(\.day)).count }
            guard let best, Set(best.map(\.day)).count >= 3, Set(best.map(\.day)).count * 2 > days.count else { break }
            let minutes = best.map(\.minute).sorted()
            usual.append(Int((Double(minutes[minutes.count / 2]) / 15).rounded()) * 15 % (24 * 60))
            starts.removeAll { (minutes[0] - 60...minutes[minutes.count - 1] + 60).contains($0.minute) }
        }
        let texts = usual.sorted().compactMap { minute in
            calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: days.last.map { date($0.lowerBound) } ?? now)?
                .formatted(style.hour().minute())
        }
        return texts.isEmpty ? nil : texts.formatted(.list(type: .and))
    }
}
