import Foundation

/// The Air Quality card's words and numbers (F34, F36), kept from the views so they can be tested.
nonisolated extension HomeUsageText {
    /// Temperatures are recorded in Celsius and shown in the device's own unit.
    private static func unit(_ locale: Locale) -> UnitTemperature { UnitTemperature(forLocale: locale, usage: .weather) }

    /// A recorded value in the unit it's shown in.
    static func shown(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale = .current) -> Double {
        reading == .temperature ? Measurement(value: value, unit: UnitTemperature.celsius).converted(to: unit(locale)).value : value
    }

    /// "5.2", "45%", "69.1°"; the scale's own numbers have no more digits than they need.
    static func number(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        let value = shown(value, reading, locale)
        switch reading {
        case .airQuality: return value.formatted(.number.precision(.fractionLength(1)).locale(locale))
        case .humidity: return (value / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        case .temperature: return value.formatted(.number.precision(.fractionLength(1)).locale(locale)) + "°"
        // The same rounding as the key's shares, which add up to it.
        case .zones: return (value.rounded(.toNearestOrEven) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
        }
    }

    /// Beside the number, smaller; nil where the number has its own.
    static func unit(_ reading: HomeUsageReading) -> String? {
        switch reading {
        case .airQuality: String(localized: "µg/m³")
        case .zones: String(localized: "good")
        case .humidity, .temperature: nil
        }
    }

    /// "5.2 µg/m³", "83% good"
    static func value(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        [number(value, reading, locale), unit(reading)].compactMap(\.self).joined(separator: "\u{00A0}")
    }

    static func spokenValue(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        switch reading {
        case .airQuality: String(localized: "\(number(value, reading, locale)) micrograms per cubic meter")
        case .humidity: number(value, reading, locale)
        case .temperature: String(localized: "\(shown(value, reading, locale).formatted(.number.precision(.fractionLength(1)).locale(locale))) degrees")
        case .zones: String(localized: "\(number(value, reading, locale)) good or better")
        }
    }

    /// The number on top, which says it's an average only to VoiceOver (Q8).
    static func spokenAverage(_ chart: HomeUsageReadingChart, _ locale: Locale = .current) -> String {
        guard let average = chart.average else { return none(chart) }
        let value = spokenValue(average, chart.reading, locale)
        // One room's share of its time isn't an average.
        if chart.reading == .zones, chart.rooms == nil { return chart.matching == nil ? value : String(localized: "\(value), for the hours that match") }
        return chart.matching == nil ? String(localized: "Average \(value)") : String(localized: "Average \(value), for the hours that match")
    }

    /// Why there's no number.
    static func none(_ chart: HomeUsageReadingChart) -> String {
        if !chart.hasMatch { return String(localized: "No hours match") }
        // A day that was picked, when its purifier may have been off.
        if chart.matching == nil { return String(localized: "No reading") }
        return chart.rooms?.used == 0 ? noRooms : square(.notRecorded, nil)
    }

    /// Hours match, but only in rooms without others to compare them with (F36, A4).
    private static var noRooms: String { String(localized: "No rooms to compare") }

    static func name(_ reading: HomeUsageReading) -> String {
        switch reading {
        case .airQuality: String(localized: "Air Quality")
        case .humidity: String(localized: "Humidity")
        case .temperature: String(localized: "Temperature")
        case .zones: String(localized: "Zones")
        }
    }

    /// The line's own label, short enough for the names' column, and what it's in.
    static func label(_ reading: HomeUsageReading, _ locale: Locale = .current) -> (name: String, detail: String) {
        switch reading {
        case .airQuality: (String(localized: "Quality"), String(localized: "PM2.5"))
        case .humidity: (String(localized: "Humidity"), String(localized: "percent"))
        case .temperature: (String(localized: "Temp"), unit(locale).symbol)
        case .zones: (String(localized: "Zones"), String(localized: "time in each"))
        }
    }

    // MARK: The Air page (F63)

    /// "▲ 5%", "▼ 0.8", in the unit the number beside it is in.
    static func change(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        (value > 0 ? "▲ " : "▼ ") + size(value, reading, locale)
    }

    private static func size(_ value: Double, _ reading: HomeUsageReading, _ locale: Locale) -> String {
        guard reading == .temperature else { return number(abs(value), reading, locale) }
        // A difference: 1 degree Celsius is 1.8 Fahrenheit, not 33.8.
        return abs(shown(value, reading, locale) - shown(0, reading, locale)).formatted(.number.precision(.fractionLength(1)).locale(locale)) + "°"
    }

    /// "Last 7 days 5% more than average".
    static func spokenTrend(_ value: Double, _ range: HomeUsageRange, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        spokenTrend(size(value, reading, locale), isMore: value > 0, range)
    }

    /// "86% good or better, Last 7 days 5% more than average".
    static func spoken(_ value: Double?, trend: Double?, _ range: HomeUsageRange, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        guard let value else { return square(.notRecorded, nil) }
        return [spokenValue(value, reading, locale), trend.map { spokenTrend($0, range, reading, locale) }].compactMap(\.self).joined(separator: ", ")
    }

    /// A day's or week's bar for VoiceOver.
    static func spoken(_ bar: HomeUsageAirDays.Bar, _ reading: HomeUsageReading, _ locale: Locale = .current) -> String {
        bar.value.map { spokenValue($0.number, reading, locale) } ?? (bar.span.isPending ? square(.pending, nil) : String(localized: "No reading"))
    }

    // MARK: Zones (F36)

    /// "Good", as everywhere else a rating shows.
    static func name(_ zone: HomeUsageZone) -> String { SensorReading(id: "", kind: .airQuality, value: Double(zone.rawValue), sensorName: "").text }

    /// These zones with their shares, "41%", or "<1%" for one that isn't quite none.
    static func shares(_ shares: HomeUsageZoneShares, of zones: [HomeUsageZone], _ locale: Locale = .current) -> [(zone: HomeUsageZone, share: String)] {
        func text(_ percent: Int) -> String { (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)) }
        let percents = shares.percents
        return zones.map { zone in
            let percent = percents[zone.rawValue - 1]
            return (zone, percent == 0 && shares[zone] > 0 ? "<" + text(1) : text(percent))
        }
    }

    // MARK: The rows and their icons

    static func name(_ kind: HomeUsageReadingRow.Kind) -> String {
        switch kind {
        case .purifier: String(localized: "Purifier")
        case .humidifier: String(localized: "Humidifier")
        case .heating: String(localized: "Heating")
        case .inUse: String(localized: "In Use")
        case .door: String(localized: "Door")
        }
    }

    /// What an icon is set to; nil is every hour.
    static func state(_ state: Bool?, _ row: HomeUsageReadingRow) -> String {
        guard let state else { return String(localized: "All Hours") }
        return switch row.kind {
        case .purifier where !row.isPower: state ? String(localized: "Fan On") : String(localized: "Fan Off")
        case .humidifier where !row.isPower: state ? String(localized: "Misting") : String(localized: "Not Misting")
        case .inUse: state ? String(localized: "Occupied") : String(localized: "Vacant")
        case .door: state ? String(localized: "Open") : String(localized: "Closed")
        case .purifier, .humidifier, .heating: state ? String(localized: "On") : String(localized: "Off")
        }
    }

    /// A row for VoiceOver: "Fan On most 6 to 7 PM, 42 min of the hour".
    static func row(_ lane: HomeUsageReadingChart.Lane, _ calendar: Calendar) -> String {
        let squares = lane.strip.squares, amounts = squares.map { if case .amount(let value) = $0 { value } else { 0.0 } }
        let row: String
        if let most = amounts.max(), most > 0, let hour = amounts.firstIndex(of: most) {
            row = String(localized: "\(state(true, lane.row)) most \(hours(hour, calendar)), \(inHour(most, .lights)) of the hour")
        } else { row = squares.contains(.nothing) ? state(false, lane.row) : square(squares.first ?? .notRecorded, nil) }
        return whole(row, squares)
    }

    /// The line for VoiceOver: its highest and lowest hours, and how many have no reading.
    static func line(_ hours: [Double?], _ reading: HomeUsageReading, _ calendar: Calendar, _ locale: Locale = .current) -> String {
        let known = hours.enumerated().compactMap { hour, value in value.map { (hour: hour, value: $0) } }
        guard let most = known.max(by: { $0.value < $1.value }), let least = known.min(by: { $0.value < $1.value }) else { return square(.notRecorded, nil) }
        var words = [String(localized: "Highest \(self.hours(most.hour, calendar)), \(spokenValue(most.value, reading, locale))"),
                     String(localized: "Lowest \(self.hours(least.hour, calendar)), \(spokenValue(least.value, reading, locale))")]
        let missing = hours.count - known.count
        if missing > 0 { words.append(missing == 1 ? String(localized: "1 hour without a reading") : String(localized: "\(missing) hours without a reading")) }
        return words.joined(separator: ". ")
    }

    // MARK: All rooms

    /// How many rooms the average is of, "Average of 2 of 3 rooms" when an icon leaves some out (F36,
    /// A2, A4); nil for one room's card, and for none, which the number says.
    static func rooms(_ rooms: HomeUsageReadingChart.Rooms?) -> String? {
        guard let rooms, rooms.used > 0 else { return nil }
        if rooms.used < rooms.of { return String(localized: "Average of \(rooms.used) of \(rooms.of) rooms") }
        return rooms.of == 1 ? String(localized: "Average of 1 room") : String(localized: "Average of \(rooms.of) rooms")
    }

    /// "worst at 6 PM", the hour with the least Good or better (Z5); nil when every hour is all of it.
    static func worst(_ room: HomeUsageReadingRoom, _ calendar: Calendar) -> String? {
        room.hours.enumerated().filter { $0.element != nil }.min { $0.element! < $1.element! }.flatMap {
            $0.element!.rounded(.toNearestOrEven) < 100 ? String(localized: "worst at \(clock($0.offset, calendar))") : nil
        }
    }

    /// "highest at 6 PM"
    static func highest(_ room: HomeUsageReadingRoom, _ calendar: Calendar) -> String? {
        room.hours.enumerated().filter { $0.element != nil }.max { $0.element! < $1.element! }.map { String(localized: "highest at \(clock($0.offset, calendar))") }
    }

    // MARK: The popover

    static func when(_ moment: HomeUsageReadingMoment, _ calendar: Calendar) -> String { moment.hasNoRooms ? noRooms : when(moment.when, calendar) }

    /// The reading, or why there's none (Q0).
    static func value(_ moment: HomeUsageReadingMoment, _ locale: Locale = .current) -> String {
        moment.value.map { value($0, moment.reading, locale) } ?? (moment.offDays > 0 ? String(localized: "Purifier off") : square(.notRecorded, nil))
    }

    /// The days that aren't in the reading beside it, or the rooms.
    static func off(_ moment: HomeUsageReadingMoment) -> String? {
        if let rooms = moment.rooms { return rooms.used < rooms.of ? self.rooms(rooms) : nil }
        return moment.value == nil || moment.offDays == 0 ? nil : String(localized: "Purifier off on \(moment.offDays) of \(moment.when.averaged) days")
    }

    static func name(_ line: HomeUsageReadingMoment.Line) -> String { line.row.isHome ? String(localized: "Home heating") : name(line.row.kind) }

    /// "Fan on 12 min", "Misting 21 min", "Vacant".
    static func value(_ line: HomeUsageReadingMoment.Line) -> String {
        guard let amount = line.amount else { return square(.notRecorded, nil) }
        guard amount > 0 else {
            return switch line.row.kind {
            case .purifier where !line.isOff: String(localized: "Fan off")
            case .humidifier where !line.row.isPower: String(localized: "Not misting")
            case .purifier: String(localized: "Off")
            default: state(false, line.row)
            }
        }
        let time = inHour(amount, .lights)
        return switch line.row.kind {
        case .purifier where !line.row.isPower: String(localized: "Fan on \(time)")
        case .humidifier where !line.row.isPower: String(localized: "Misting \(time)")
        case .inUse: String(localized: "Occupied \(time)")
        case .door: String(localized: "Open \(time)")
        case .purifier, .humidifier, .heating: String(localized: "On \(time)")
        }
    }
}
