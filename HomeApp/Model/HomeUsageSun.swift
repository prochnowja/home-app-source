import Foundation

/// About where the home is, for sunrise and sunset (R9): to a tenth of a degree, about 11 km, which
/// moves them by under a minute. Kept on this device only.
nonisolated struct HomeUsagePlace: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double

    init(latitude: Double, longitude: Double) {
        self.latitude = (latitude * 10).rounded() / 10
        self.longitude = (longitude * 10).rounded() / 10
    }
}

/// Sunrise and sunset on the days shown, worked out here from the place and the date (NOAA's solar
/// calculator equations), since HomeKit doesn't give them.
nonisolated struct HomeUsageSun: Equatable, Sendable {
    enum Day: Equatable, Sendable {
        /// From sunrise to sunset.
        case light(Range<Int>)
        /// Far enough north or south, the sun doesn't set, or doesn't rise.
        case always, never
    }

    /// Every day in the clock, also the ones before.
    let days: [Day]
    /// The average time of day over the days shown, in hours; nil when there's none.
    let sunrise: Double?
    let sunset: Double?

    init(_ place: HomeUsagePlace, days: [UsageDate], shown: Range<Int>, calendar: Calendar) {
        let days = days.map { Self.day($0, place, calendar) }
        self.days = days
        func average(_ bound: KeyPath<Range<Int>, Int>) -> Double? {
            let hours = days[shown].compactMap { day -> Double? in
                guard case .light(let range) = day else { return nil }
                let time = calendar.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: TimeInterval(range[keyPath: bound])))
                return Double(time.hour ?? 0) + Double(time.minute ?? 0) / 60 + Double(time.second ?? 0) / 3600
            }
            return hours.isEmpty ? nil : hours.reduce(0, +) / Double(hours.count)
        }
        sunrise = average(\.lowerBound)
        sunset = average(\.upperBound)
    }

    /// How much of a time was between sunrise and sunset.
    func seconds(_ day: Int, _ range: Range<Int>) -> Int {
        switch days[day] {
        case .light(let light): light.clamped(to: range).count
        case .always: range.count
        case .never: 0
        }
    }

    static func day(_ day: UsageDate, _ place: HomeUsagePlace, _ calendar: Calendar) -> Day {
        // The equations count from midnight UTC of the same date.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var gregorian = utc
        gregorian.timeZone = calendar.timeZone
        let date = gregorian.dateComponents([.year, .month, .day], from: day.start)
        let midnight = utc.date(from: date)?.timeIntervalSince1970 ?? day.start.timeIntervalSince1970
        // Noon there, in Julian centuries since 2000.
        let century = ((midnight + 43_200 - place.longitude * 240) / 86_400 + 2_440_587.5 - 2_451_545) / 36_525
        func sine(_ degrees: Double) -> Double { sin(degrees * .pi / 180) }
        func cosine(_ degrees: Double) -> Double { cos(degrees * .pi / 180) }
        let longitude = (280.46646 + century * (36_000.76983 + century * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let anomaly = 357.52911 + century * (35_999.05029 - 0.0001537 * century)
        let eccentricity = 0.016708634 - century * (0.000042037 + 0.0000001267 * century)
        let center = sine(anomaly) * (1.914602 - century * (0.004817 + 0.000014 * century)) + sine(2 * anomaly) * (0.019993 - 0.000101 * century)
            + sine(3 * anomaly) * 0.000289
        let node = 125.04 - 1934.136 * century
        let apparent = longitude + center - 0.00569 - 0.00478 * sine(node)
        let tilt = 23 + (26 + (21.448 - century * (46.815 + century * (0.00059 - century * 0.001813))) / 60) / 60 + 0.00256 * cosine(node)
        let declination = asin(sine(tilt) * sine(apparent)) * 180 / .pi
        let y = pow(tan(tilt / 2 * .pi / 180), 2)
        let equation = 4 * 180 / .pi * (y * sine(2 * longitude) - 2 * eccentricity * sine(anomaly) + 4 * eccentricity * y * sine(anomaly) * cosine(2 * longitude)
            - 0.5 * y * y * sine(4 * longitude) - 1.25 * eccentricity * eccentricity * sine(2 * anomaly))
        // The sun's upper edge on the horizon, bent by the air.
        let angle = (cosine(90.833) - sine(place.latitude) * sine(declination)) / (cosine(place.latitude) * cosine(declination))
        if angle < -1 { return .always }
        if angle > 1 { return .never }
        let half = acos(angle) * 180 / .pi * 240, noon = midnight + 43_200 - place.longitude * 240 - equation * 60
        return .light(Int((noon - half).rounded())..<Int((noon + half).rounded()))
    }
}
