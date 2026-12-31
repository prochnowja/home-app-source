#if DEBUG
import Foundation

/// `-sampleMarkedChange <result|early|noChange|noSpeed>` with `-sampleHome` (F47): the Bedroom's humidifier
/// with a change marked, and air to go with it. Days are numbered as in `SampleUsage`: today is 7.
nonisolated enum SampleMarkedChange: String {
    /// Lower after Distilled Water; the Office's and the Kitchen's have changes too.
    case result
    /// Its first night.
    case early
    /// About the same after; the purifier's mode and its filter changed as well.
    case noChange
    /// The purifier at another speed since.
    case noSpeed

    static let state = UserDefaults.standard.string(forKey: "sampleMarkedChange").flatMap(Self.init)

    private var day: Int { self == .early ? 5 : -8 }

    /// Each mark's service, day and kind.
    private var marks: [(service: Int, day: Int, kind: MarkedChangeKind)] {
        let others: [(service: Int, day: Int, kind: MarkedChangeKind)] = switch self {
        case .result: [(2121, -10, .newFilter), (6122, -8, .cleaned), (122, -60, .tapWater)]
        case .noChange: [(121, day + 1, .newFilter)]
        case .early, .noSpeed: []
        }
        return others + [(122, day, .distilledWater)]
    }

    func changes(now: Date, calendar: Calendar, id: (Int) -> String) -> [MarkedChange] {
        marks.compactMap { mark in
            calendar.date(byAdding: .day, value: mark.day - 7, to: now).map {
                MarkedChange(id: "sample-\(mark.service)-\(mark.day)", device: UsageID.home(id(mark.service)), day: MarkedChange.day($0, calendar), kind: mark.kind.rawValue, name: nil, at: 0)
            }
        }
    }

    /// It mists for 15 minutes of each hour of the night.
    private func isMisting(_ hour: Double) -> Bool { (hour < 8 || hour >= 20) && hour.truncatingRemainder(dividingBy: 1) < 0.25 }

    /// The Bedroom's humidifier, purifier and PM2.5 as they are for this; nil for anything else.
    func values(_ service: Int, _ day: Int) -> [String: [(hour: Double, value: Double)]]? {
        switch service {
        case 122:
            let hours = (0..<24).filter { isMisting(Double($0)) }.map(Double.init)
            return ["active": [(0, 1)], "targetHumidity": [(0, 45)], "humidifierActivity": [(0, hours.contains(0) ? 2 : 1)] + hours.flatMap { [($0, 2.0), ($0 + 0.25, 1.0)] }.filter { $0.0 > 0 }]
        case 121:
            return ["active": [(0, 1)], "purifierActivity": [(0, 2)], "speed": [(0, self == .noSpeed && day >= self.day ? 60 : 30)],
                    "purifierMode": [(0, self == .noChange && day >= self.day ? 0 : 1)]]
        default: return nil
        }
    }

    func pm25(_ service: Int) -> (@Sendable (_ day: Int, _ hour: Double) -> Double)? {
        // The Office's filter was old.
        if self == .result, service == 2124 { return { day, hour in hour < 8 || hour > 18 ? 2.5 : (day < -10 ? 8 : 5) + 1.5 * sin(hour / 2) } }
        guard service == 182 else { return nil }
        return { day, hour in
            let some = Double((day * 5 % 7 + 7) % 7) / 2 + sin(hour * 2)
            guard isMisting(hour) else { return 6 + some }
            return (day < self.day ? 46 : self == .noChange ? 44.5 : 9) + 2 * some
        }
    }
}
#endif
