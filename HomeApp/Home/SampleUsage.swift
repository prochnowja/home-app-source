import Foundation

/// The sample home's usage (P3, V5): eight made-up days for each kind of device that has a Usage
/// page, with a stretch each day that wasn't recorded and a whole day missing, and as many days
/// before those as Home Usage asks for (P3d). The numbers are the mockup's sort, not anyone's.
enum SampleUsage {
    /// `-sampleUsageOffline` with `-sampleHome` (debug): the recorder was last seen 3 hours ago.
    private static var offline: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleUsageOffline")
        #else
        false
        #endif
    }

    /// `-sampleHomeUsageEarly` with `-sampleHome` (debug): recording began three days ago (P3d, H9).
    private static var early: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleHomeUsageEarly")
        #else
        false
        #endif
    }

    /// `-sampleHomeUsageUnsplit` with `-sampleHome` (debug): the Living Room's lights don't add the
    /// same each time, so its brightness stays one color (Room Patterns, R5).
    nonisolated private static let unsplit: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleHomeUsageUnsplit")
        #else
        false
        #endif
    }()

    static func library() -> UsageLibrary {
        let library = makeLibrary()
        #if DEBUG
        // `-sampleBedtime` with `-sampleHome`: the Bedroom's Bedtime is its bedtime scene (F23a).
        if ProcessInfo.processInfo.arguments.contains("-sampleBedtime") || SampleBedroom.state.map({ $0 != .noScene }) == true { library.setBedtime(UsageID.scene("Bedtime"), in: UsageID.room("Bedroom")) }
        // `-sampleMarkedChange` (F47).
        if let state = SampleMarkedChange.state { library.mark(state.changes(now: .now, calendar: .current, id: id), at: .distantPast) }
        #endif
        return library
    }

    private static func makeLibrary() -> UsageLibrary {
        let offline = offline, early = early
        #if DEBUG
        if let days = SampleLargeHome.days { return UsageLibrary(keys: keys) { now, _ in snapshot(now: now, offline: offline, days: days + 1) } }
        #endif
        // `-sampleSuggest noUsage` and `shortRecord` (P4): nothing recorded, or only today.
        let state = SampleSuggestions.state
        if state == .noUsage { return UsageLibrary(keys: keys) { _, _ in UsageSnapshot() } }
        let days = state == .shortRecord ? 1 : early ? 4 : nil
        return UsageLibrary(keys: keys) { snapshot(now: $0, offline: offline, days: days ?? $1) }
    }

    nonisolated private static func id(_ n: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", n) }

    /// A service, its accessory and room, and what it does in a day.
    nonisolated private struct Service: Sendable {
        var id: Int
        var accessory: Int
        var room: Int
        var kind: String
        /// Kind of value, then the hour each value begins; the first from midnight. Days are
        /// numbered so today is 7, and the ones before the first eight are below 0.
        var day: @Sendable (_ day: Int) -> [String: [(hour: Double, value: Double)]] = { _ in [:] }
        /// Kind of value, then its 5-minute average on a day at an hour. Only for the days that are
        /// shown: there are a lot of them.
        var measured: [String: @Sendable (_ day: Int, _ hour: Double) -> Double] = [:]
        /// The same, also for the days before those, which a light's part of the brightness is learned from.
        var reported: [String: @Sendable (_ day: Int, _ hour: Double) -> Double] = [:]
    }

    // The Living Room: its shade is shut against the sun some afternoons, and a lamp is on behind it.

    nonisolated private static func floorLamp(_ day: Int) -> [(from: Double, to: Double, level: Double)] {
        (cycle(day, 3) == 0 ? [(13, 15.4, 55)] : []) + [(17, 22.8, 55)]
    }
    nonisolated private static let fanLight: [(from: Double, to: Double, level: Double)] = [(18, 22.6, 40)]

    /// How far open, from each hour.
    nonisolated private static func shade(_ day: Int) -> [(hour: Double, value: Double)] {
        cycle(day, 7) == 4 ? [(0, 0), (8 + shift(day), 80), (16.8, 0)] : [(0, 0), (7.5 + shift(day), 100), (12.7, 0), (15.6, 60), (17.2, 0)]
    }

    /// Daylight through the shade, and what each light adds.
    nonisolated private static func livingRoomLux(_ day: Int, _ hour: Double) -> Double {
        let open = (shade(day).last { $0.hour <= hour }?.value ?? 0) / 100, sky = [1, 0.9, 1, 0.8, 0.35, 1, 0.6][cycle(day, 7)]
        let sun = hour > 7.3 && hour < 16.6 ? pow(sin((hour - 7.3) / 9.3 * .pi), 0.7) * sky : 0
        func adds(_ service: Int, _ spells: [(from: Double, to: Double, level: Double)], _ lux: Double) -> Double {
            let isOn = drifted(service, spells, day).contains { hour >= $0.from + shift(day) && hour < $0.to + shift(day) }
            return !isOn ? 0 : unsplit ? lux * Double(1 + cycle(day * 5, 4)) / 2 : lux
        }
        return 1 + sun * (30 + 260 * open) + adds(1100, floorLamp(day), 45) + adds(1122, fanLight, 60)
    }

    /// On between these hours, at a level where it has one.
    nonisolated private static func spells(_ spells: [(from: Double, to: Double, level: Double)], shift: Double, power: String = "power",
                                           level: String? = "brightness") -> [String: [(hour: Double, value: Double)]] {
        // One that's on over midnight ends the day on and starts the next one so.
        var values: [String: [(hour: Double, value: Double)]] = [power: [(0, spells.first?.from == 0 ? 1 : 0)]]
        if let level { values[level] = [(0, spells.first?.level ?? 100)] }
        for spell in spells {
            if spell.from > 0 {
                values[power]?.append((spell.from + shift, 1))
                if let level { values[level]?.append((spell.from + shift, spell.level)) }
            }
            if spell.to < 24 { values[power]?.append((spell.to + shift, 0)) }
        }
        return values
    }

    /// A few minutes' difference from one day to the next.
    nonisolated private static func shift(_ day: Int) -> Double { Double(cycle(day * 37, 11) - 5) / 60 }

    /// Where a day falls in a cycle this long, before the first eight too.
    nonisolated private static func cycle(_ day: Int, _ length: Int) -> Int { ((day % length) + length) % length }

    /// How much longer the last spell ran before the first eight days, so Home Usage has changes to
    /// show (P3d): hours by service, more the longer ago.
    nonisolated private static let drift = [1100: -1.1, 114: -0.55, 115: -0.55, 2100: 0.7, 3100: 0.3, 2121: 1.2]

    /// When the sample home's automations were added or changed (F31, F50): less is left on after the
    /// Bedroom's and the Kitchen's first, the Office's first made no clear difference and more is left on
    /// since its second, which is early, and the Kitchen's second is still waiting. The Hall has no sensor,
    /// so its own isn't shown.
    nonisolated static let automationChanges: [(name: String, day: Int, mark: AutomationMark)] = [
        ("Room Empty", -58, AutomationMark(at: 0)),
        ("Office Off When Vacant", -35, AutomationMark(at: 0)),
        ("Kitchen Off When Vacant", -14, AutomationMark(at: 0, changed: [.hours], before: AutomationHours(from: 18 * 60, to: 23 * 60), after: .allDay)),
        ("Hall Light Off at Night", -11, AutomationMark(at: 0)),
        ("Office On When Occupied", 0, AutomationMark(at: 0)),
        ("Kitchen On When Occupied", 4, AutomationMark(at: 0)),
    ]

    /// On in the empty room, or until late, before the automation that stopped it: by service, the
    /// day it stopped and when it was on.
    nonisolated private static let leftOn: [Int: (until: Int, from: Double, to: Double)] = [
        114: (-58, 8.4, 11.2), 115: (-58, 8.4, 11.2), 6100: (-14, 13.4, 15.6), 3100: (-11, 22.4, 23.7),
    ]

    nonisolated private static func drifted(_ n: Int, _ hours: [(from: Double, to: Double, level: Double)],
                                            _ day: Int) -> [(from: Double, to: Double, level: Double)] {
        var hours = longer(n, hours, day)
        if let left = leftOn[n], day < left.until {
            hours = (hours + [(left.from, left.to, hours.last?.level ?? 100)]).sorted { $0.from < $1.from }
        }
        // The Office's stays on into the evening since the week began (F50).
        if n == 2100, day >= 0 { hours += [(18.2, 19.6, 70)] }
        return hours
    }

    nonisolated private static func longer(_ n: Int, _ hours: [(from: Double, to: Double, level: Double)],
                                           _ day: Int) -> [(from: Double, to: Double, level: Double)] {
        guard day < 0, let drift = drift[n], var last = hours.last, last.to < 24 else { return hours }
        // The Office's is the same on every day before, so its automation made no difference (F31).
        last.to += drift * (n == 2100 ? 1.2 : min(1 - Double(day) / 60, 2.5))
        return hours.dropLast() + [last]
    }

    nonisolated private static func light(_ n: Int, accessory: Int, room: Int, _ hours: [(from: Double, to: Double, level: Double)]) -> Service {
        Service(id: n, accessory: accessory, room: room, kind: "light") { spells(drifted(n, hours, $0), shift: shift($0)) }
    }

    /// In use between these hours.
    nonisolated private static func occupancy(_ n: Int, room: Int, _ hours: [(from: Double, to: Double)]) -> Service {
        Service(id: n, accessory: n, room: room, kind: "occupancySensor") { day in
            ["occupancy": [(0, 0)] + hours.flatMap { [($0.from + shift(day), 1), ($0.to + shift(day), 0)] }]
        }
    }

    nonisolated private static func plain(_ n: Int, accessory: Int, room: Int, kind: String, _ hours: [(from: Double, to: Double)]) -> Service {
        Service(id: n, accessory: accessory, room: room, kind: kind) { spells(hours.map { ($0.from, $0.to, 100) }, shift: shift($0), level: nil) }
    }

    nonisolated private static func fan(_ n: Int, accessory: Int, room: Int, kind: String = "fan",
                                        _ hours: [(from: Double, to: Double, level: Double)]) -> Service {
        Service(id: n, accessory: accessory, room: room, kind: kind) { spells(drifted(n, hours, $0), shift: shift($0), power: "active", level: "speed") }
    }

    /// The nights something was left open (F21): the Hall's lock into the second of the days shown, the
    /// garage door into the last, and once a month before. The recorder misses nothing on those.
    nonisolated private static func isLeft(_ evening: Int, _ day: Int) -> Bool { cycle(day, 30) == evening }
    nonisolated private static let lockEvening = 1, garageEvening = 5
    nonisolated private static func isNight(_ day: Int) -> Bool { [lockEvening, garageEvening].contains { isLeft($0, day - 1) } }

    /// Opened at these hours, for this many minutes. Left open from an hour in the evening until one
    /// the next morning on some.
    nonisolated private static func openings(_ what: String, open: Double, closed: Double, _ times: [(hour: Double, minutes: Double)],
                                             left: (evening: Int, from: Double, until: Double)? = nil, day: Int) -> [String: [(hour: Double, value: Double)]] {
        let until = left.flatMap { isLeft($0.evening, day - 1) ? $0.until : nil }, from = left.flatMap { isLeft($0.evening, day) ? $0.from : nil }
        var values: [(hour: Double, value: Double)] = until.map { [(0, open), ($0, closed)] } ?? [(0, closed)]
        for time in times.dropLast(cycle(day, 3)) {
            values += [(time.hour + shift(day), open), (time.hour + shift(day) + time.minutes / 60, closed)]
        }
        if let from { values.append((from, open)) }
        return [what: values]
    }

    nonisolated private static var services: [Service] {
        #if DEBUG
        if SampleLargeHome.isOn { return own + added }
        #endif
        return own
    }

    #if DEBUG
    /// Every device `-sampleLargeHome` records, which no two share.
    nonisolated static var largeHomeIDs: [Int] { (own + added).map(\.id) }

    /// `SampleLargeHome`'s lights, windows, occupancy sensors and temperatures.
    nonisolated private static let added: [Service] = SampleLargeHome.rooms.enumerated().flatMap { index, room in
        let from = 17 + Double(index % 4) / 2
        return (0..<(index % 3 == 0 ? 3 : 2)).map { n in
            light(room + 100 + n, accessory: room + 10 + n, room: room, [(6 + Double(n) / 2, 8, 60), (from, 22.2, 55)])
        } + [
            occupancy(room + 302, room: room, [(6.5, 7.5), (from, 21)]),
            // For the Air page's list and average of many rooms (F36).
            Service(id: room + 301, accessory: room + 31, room: room, kind: "temperatureSensor", measured: ["temperature": { 19 + Double(index) / 4 + sin($1 / 4) }]),
        ] + (index % 2 == 0 ? [
            Service(id: room + 103, accessory: room + 13, room: room, kind: "contactSensor") { openings("contact", open: 1, closed: 0, [(8, 20), (17, 15)], day: $0) },
        ] : [])
    }
    #endif

    /// When the Bedroom purifier's fan runs: most evenings, and every other morning.
    nonisolated private static func purifying(_ day: Int) -> [(from: Double, to: Double)] {
        (cycle(day, 2) == 0 ? [(8.6 + shift(day), 10.7)] : []) + (cycle(day, 7) == 3 ? [] : [(19.3 + shift(day), 22.9)])
    }

    /// The air was worse until the last week, for the Air card's arrow (F63).
    nonisolated private static func older(_ day: Int) -> Double { day < 0 ? 1.4 : 0 }

    /// Cooking in the evening, more some days than others, and less while the fan runs.
    nonisolated private static func bedroomAir(_ day: Int, _ hour: Double) -> Double {
        let cooking = (4 + Double(cycle(day * 3, 7)) * 1.5) * exp(-pow(hour - 18.5, 2))
        return 5 + older(day) + 2 * sin(hour / 3) + cooking - (purifying(day).contains { hour >= $0.from && hour < $0.to } ? 2 : 0)
    }

    nonisolated private static func livingRoomAir(_ day: Int, _ hour: Double) -> Double { 4 + older(day) + 2 * sin(hour / 5) + 9 * exp(-pow(hour - 18.5, 2) / 5) }
    /// Off, it repeats a number that isn't the room's.
    nonisolated private static func officeAir(_ hour: Double) -> Double { hour < 8 || hour > 18 ? 2.5 : 5 + 1.5 * sin(hour / 2) }

    /// A purifier's rating every few minutes, by how high its PM2.5 is, give or take what makes it go
    /// back and forth (F36).
    nonisolated private static func rated(_ day: Int, _ air: (Double) -> Double) -> [(hour: Double, value: Double)] {
        var values: [(hour: Double, value: Double)] = []
        for step in 0..<360 {
            let hour = Double(step) / 15, pm = air(hour) * (1 + Double(cycle(step * 7 + day * 3, 9) - 4) / 14)
            let zone: Double = pm < 4.5 ? 1 : pm < 7 ? 2 : pm < 9.5 ? 3 : pm < 13 ? 4 : 5
            if values.last?.value != zone { values.append((hour, zone)) }
        }
        return values
    }

    /// The Nursery's purifier says only Good or Poor, and goes between them every minute or two in the
    /// evening. Off, it repeats Poor, which doesn't count.
    nonisolated private static func goodOrPoor(_ day: Int) -> [(hour: Double, value: Double)] {
        var values: [(hour: Double, value: Double)] = [(0, 5), (7.05, 2)]
        for step in 0..<150 {
            let hour = 16.5 + Double(step) / 30, poor = 8 * exp(-pow(hour - 18.5, 2) / 1.5)
            let zone: Double = Double(cycle(step * 7 + day * 3, 10)) < poor ? 5 : 2
            if values.last?.value != zone { values.append((hour, zone)) }
        }
        return values + [(21.5, 2), (22, 5)]
    }

    nonisolated private static let own: [Service] = [
        // Bedroom
        light(111, accessory: 11, room: 1, [(6.6, 7.8, 80), (18.4, 22.1, 60)]),
        plain(191, accessory: 12, room: 1, kind: "switch", [(6.6, 7.8), (18.4, 22.1)]),
        plain(112, accessory: 11, room: 1, kind: "switch", [(0, 6.5), (21.5, 24)]),
        plain(192, accessory: 12, room: 1, kind: "switch", [(0, 6.5), (21.5, 24)]),
        light(114, accessory: 14, room: 1, [(6.5, 7.6, 60), (17.25, 22.5, 60)]),
        light(115, accessory: 15, room: 1, [(6.5, 7.6, 60), (17.25, 22.5, 60)]),
        light(116, accessory: 16, room: 1, [(7.1, 7.3, 100), (20.6, 20.8, 100)]),
        light(117, accessory: 22, room: 1, [(0, 6.4, 30), (21.6, 24, 30)]),
        light(118, accessory: 17, room: 1, [(20.5, 22.4, 60)]),
        light(119, accessory: 18, room: 1, [(20.7, 22.2, 80)]),
        plain(113, accessory: 13, room: 1, kind: "switch", [(8, 8.5)]),
        Service(id: 121, accessory: 21, room: 1, kind: "purifier") { day in
            // Always on, with its fan stopped most of the day (F34).
            spells([(0, 7.2, 25), (7.25, 17.6, 100), (17.6, 24, 25)], shift: shift(day), power: "active", level: "speed")
                .merging(["purifierActivity": [(0, 1)] + purifying(day).flatMap { [($0.from, 2), ($0.to, 1)] }]) { $1 }
        },
        Service(id: 181, accessory: 21, room: 1, kind: "filter") { ["filterLife": [(0, min(69 - Double($0) / 2, 100))]] },
        Service(id: 182, accessory: 21, room: 1, kind: "airQualitySensor", day: { day in ["airQuality": rated(day) { bedroomAir(day, $0) }] }, measured: ["pm25": bedroomAir]),
        Service(id: 302, accessory: 22, room: 1, kind: "temperatureSensor", measured: ["temperature": { _, hour in 20.3 - cos((hour - 5) / 12 * .pi) }]),
        // Its sensor is only in the home with `-sampleBedroomDoor`.
        Service(id: 194, accessory: 34, room: 1, kind: "contactSensor") { openings("contact", open: 1, closed: 0, [(7.1, 14), (10.8, 40), (17.4, 50)], day: $0) },
        Service(id: 122, accessory: 22, room: 1, kind: "humidifier", day: humidifier([(1, 2.5), (4.5, 6), (22, 23)], target: 45),
                measured: ["humidity": { 40 + 5 * sin($1 / 4) + Double(cycle($0, 3)) }]),
        Service(id: 301, accessory: 30, room: 1, kind: "occupancySensor") { day in
            ["occupancy": [(0, 1), (7.7 + shift(day), 0), (12, 1), (12.5, 0), (17.2, 1), (19.2, 0), (20.4, 1)]]
        },
        plain(131, accessory: 31, room: 1, kind: "television", [(20, 21.7)]),
        // Living Room
        Service(id: 1100, accessory: 1010, room: 1000, kind: "light") { spells(drifted(1100, floorLamp($0), $0), shift: shift($0)) },
        Service(id: 1301, accessory: 1301, room: 1000, kind: "occupancySensor") { day in
            let hours = (cycle(day, 2) == 0 ? [(7.0, 8.5), (12.9, 14.6)] : [(7.0, 7.5)]) + [(16.4, 21.6)]
            return ["occupancy": [(0, 0)] + hours.flatMap { [($0.0 + shift(day), 1), ($0.1 + shift(day), 0)] }]
        },
        Service(id: 1305, accessory: 1301, room: 1000, kind: "lightSensor", reported: ["lightLevel": { day, hour in
            // The average of its 5 minutes.
            (0..<5).reduce(0) { $0 + livingRoomLux(day, hour + (Double($1) + 0.5) / 60) } / 5
        }]),
        // An air quality sensor of its own, not a purifier's.
        Service(id: 1306, accessory: 1306, room: 1000, kind: "airQualitySensor", day: { day in ["airQuality": rated(day) { livingRoomAir(day, $0) }] }, measured: ["pm25": livingRoomAir]),
        fan(1121, accessory: 1021, room: 1000, [(12, 17, 50), (19, 22, 75)]),
        light(1122, accessory: 1021, room: 1000, fanLight),
        Service(id: 1012, accessory: 1012, room: 1000, kind: "thermostat", day: { day in
            let runs = [(0.5, 1.1), (3, 3.6), (5.5, 7 + Double(cycle(day, 4)) / 4), (9, 9.4), (16.8, 18.1), (20, 20.5)]
            return ["heatingCooling": [(0, 0)] + runs.flatMap { [($0.0, 1.0), ($0.1, 0.0)] },
                    "thermostatMode": [(0, 1)], "targetTemperature": [(0, 20), (5.5, 21.7), (22, 20)]]
        }, measured: ["temperature": { 20.5 + sin($1 / 3.5) }]),
        Service(id: 1102, accessory: 1032, room: 1000, kind: "shade") { ["position": shade($0)] },
        // Office
        light(2100, accessory: 2010, room: 2000, [(8.8, 12, 70), (13, 17.4, 70)]),
        occupancy(2301, room: 2000, [(8.7, 11.2), (13.1, 16.5)]),
        Service(id: 2121, accessory: 2021, room: 2000, kind: "purifier") { day in
            // Its fan stops over lunch while it's on, so there are hours to compare (F36, A4).
            var values = spells(drifted(2121, [(8, 18, 40)], day), shift: shift(day), power: "active", level: "speed")
            values["speed"]? += [(11.9, 0), (14.1, 40)]
            return values
        },
        // Off, it repeats a number that isn't the room's (F34, Q0).
        Service(id: 2124, accessory: 2021, room: 2000, kind: "airQualitySensor", day: { day in ["airQuality": rated(day, officeAir)] }, measured: ["pm25": { officeAir($1) }]),
        Service(id: 2122, accessory: 2022, room: 2000, kind: "humidifier", day: humidifier([(9, 10.2), (13, 14.5)], target: 50),
                measured: ["humidity": { 46 + 3 * sin($1 / 3) }]),
        light(2123, accessory: 2022, room: 2000, [(0, 6.5, 30), (21, 24, 30)]),
        // Hall
        light(3100, accessory: 3010, room: 3000, [(6.4, 8.3, 55), (17.1, 22, 55)]),
        Service(id: 3102, accessory: 3012, room: 3000, kind: "lock") { day in
            openings("lock", open: 0, closed: 1, [(7.35, 12), (8, 6), (15.55, 14), (17.45, 8), (18.15, 32)], left: (lockEvening, 21.5, 7.07), day: day)
        },
        Service(id: 3103, accessory: 3013, room: 3000, kind: "contactSensor") { day in
            openings("contact", open: 1, closed: 0, [(7.4, 3.6), (8.02, 3), (15.6, 7.2), (17.5, 3.6), (18.2, 11)], day: day)
        },
        // Outdoors
        light(4100, accessory: 4010, room: 4000, [(17.4, 22, 55)]),
        Service(id: 4102, accessory: 4012, room: 4000, kind: "garage") { openings("door", open: 0, closed: 1, [(7.9, 4), (17.6, 9)], left: (garageEvening, 22.67, 6.25), day: $0) },
        light(5100, accessory: 5010, room: 5000, [(17.4, 21, 55)]),
        light(7100, accessory: 7010, room: 7000, [(17.4, 22.5, 55)]),
        plain(5102, accessory: 5012, room: 5000, kind: "outlet", [(17.4, 22.5)]),
        // Kitchen
        light(6100, accessory: 6010, room: 6000, [(6.3, 8.6, 55), (11.8, 12.9, 55), (16.9, 21.3, 55)]),
        occupancy(6301, room: 6000, [(6.2, 8.1), (11.7, 12.8), (16.8, 19.6)]),
        Service(id: 6103, accessory: 6013, room: 6000, kind: "contactSensor") {
            // Twice in the days shown it wasn't shut for longer than a freezer's five minutes.
            openings("contact", open: 1, closed: 0, cycle($0, 30) == 0 ? [(13.08, 8)] : cycle($0, 30) == 4 ? [(12.1, 1), (18.67, 14), (19.5, 1)] : [(12.1, 1), (17.8, 2)], day: $0)
        },
        fan(6121, accessory: 6021, room: 6000, [(11.5, 13, 100), (17, 19.5, 66.67)]),
        Service(id: 6122, accessory: 6022, room: 6000, kind: "humidifier", day: humidifier([(6, 9), (18, 20.5)], target: 55),
                measured: ["humidity": { 49 + 6 * sin($1 / 4) }]),
        // Nursery, only in the home with `-sampleRatingRoom`: its purifier gives a rating and no PM2.5 (F36).
        Service(id: 21121, accessory: 21021, room: 21000, kind: "purifier") { day in
            spells([(7, 22, 50)], shift: 0, power: "active", level: "speed").merging(["purifierActivity": [(0, 0), (7, 1), (17.6 + shift(day), 2), (21.2, 1), (22, 0)]]) { $1 }
        },
        Service(id: 21124, accessory: 21021, room: 21000, kind: "airQualitySensor") { ["airQuality": goodOrPoor($0)] },
        occupancy(21301, room: 21000, [(7.2, 8.5), (16.6, 20)]),
        // Attic, only in the home with `-sampleSensorRoom`.
        Service(id: 20301, accessory: 20031, room: 20000, kind: "temperatureSensor", measured: ["temperature": { 24 - 3 * cos(($1 - 4) / 12 * .pi) }]),
        Service(id: 20302, accessory: 20031, room: 20000, kind: "humiditySensor", measured: ["humidity": { 54 + 4 * sin($1 / 4) }]),
    ]

    nonisolated private static func humidifier(_ misting: [(from: Double, to: Double)], target: Double)
        -> @Sendable (Int) -> [String: [(hour: Double, value: Double)]] {
        { day in
            ["active": [(0, 1)], "targetHumidity": [(0, target)],
             "humidifierActivity": [(0, 1)] + misting.flatMap { [($0.from + shift(day), 2), ($0.to + shift(day), 1)] }]
        }
    }

    /// The scene a room showed when something came on at this hour (P3d), by the sample home's own
    /// names; nil for a room without scenes.
    nonisolated private static func scene(_ room: Int, _ hour: Double, _ day: Int) -> String? {
        switch room {
        case 1: hour < 9 ? "Good Morning" : hour < 20 ? "Reading" : "Bedtime"
        case 1000 where hour >= 17: cycle(day, 4) == 0 ? "Bright" : "Movie Night"
        default: nil
        }
    }

    /// When the Bedroom's Bedtime ran that many days ago (F23a): a little after 8, later at weekends.
    nonisolated static func bedtime(_ daysAgo: Int, now: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)) ?? now
        let minute = [12, 5, 19, 8, 44, 51, 10][daysAgo % 7]
        return calendar.date(bySettingHour: 20, minute: minute, second: 0, of: day) ?? day
    }

    /// Bedtime's runs in the last week: two HomeKit had no time for, and one evening without.
    nonisolated private static func addRuns(now: Date, _ calendar: Calendar, _ blocks: inout UsageBlocks) {
        #if DEBUG
        let isBefore = SampleLivingRoom.isBeforeLikelyRuns
        #else
        let isBefore = false
        #endif
        for daysAgo in [6, 5, 4, 2, 1] {
            blocks.addRun(UsageID.scene("Bedtime"), at: Int(bedtime(daysAgo, now: now, calendar: calendar).timeIntervalSince1970),
                          isLikely: (daysAgo == 2 || daysAgo == 5) && !isBefore)
        }
        #if DEBUG
        // The Living Room's scenes that are run by hand (F3.17).
        for run in SampleLivingRoom.sceneRuns {
            guard let day = calendar.date(byAdding: .day, value: -run.daysAgo, to: calendar.startOfDay(for: now)),
                  let at = calendar.date(bySettingHour: run.hour, minute: run.minute, second: 0, of: day) else { continue }
            blocks.addRun(UsageID.scene(run.name), at: Int(at.timeIntervalSince1970), isLikely: true)
        }
        #endif
        // Good Morning, by hand at about 7:40 AM (F3b).
        guard SampleBedroom.hasMorning else { return }
        for daysAgo in 1...6 {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now)),
                  let at = calendar.date(bySettingHour: 7, minute: [41, 33, 46, 38, 52, 40, 29][daysAgo % 7], second: 0, of: day) else { continue }
            blocks.addRun(UsageID.scene("Good Morning"), at: Int(at.timeIntervalSince1970), isLikely: false)
        }
    }

    /// TVs and speakers from the sample home's media feed.
    nonisolated private static let media: [(id: String, spells: [(from: Double, to: Double, app: String?)])] = [
        ("sample-tv", [(16.5, 17.4, "Example Kids"), (20, 21.7, "Example TV")]), ("sample-left", [(7, 8.2, nil), (18, 19, nil)]),
        ("sample-right", [(7, 8.2, nil)]), ("sample-mini", [(12, 12.8, nil)]),
    ]

    nonisolated static var keys: UsageKeys {
        UsageKeys(services: Dictionary(uniqueKeysWithValues: services.map { service in
            (id(service.id), UsageKeys.Service(key: identity(service).key, accessory: id(service.accessory), kind: service.kind))
        }))
    }

    nonisolated private static func identity(_ service: Service) -> UsageServiceIdentity {
        UsageServiceIdentity(service: id(service.id), accessory: id(service.accessory), roomName: "Sample \(service.room)",
                             accessoryName: "Sample \(service.id)", serviceName: "", type: service.kind, kind: service.kind)
    }

    nonisolated static func snapshot(now: Date, offline: Bool, days: Int = 8, calendar: Calendar = .current) -> UsageSnapshot {
        let seen = offline ? now.addingTimeInterval(-3 * 3600) : now.addingTimeInterval(-120)
        let end = Int(seen.timeIntervalSince1970)
        var blocks = UsageBlocks()
        for (index, day) in UsageDate.last(days, endingWith: now, calendar: calendar).enumerated() {
            let number = index + 8 - days
            if number == 3 { continue }
            // Early each morning the recorder misses 40 minutes.
            let gap = isNight(number) ? day.range.lowerBound..<day.range.lowerBound : second(3, day)..<second(3.67, day)
            let recorded = UsageRanges.subtract([gap], from: day.range.clamped(to: 0..<max(end, 0)))
            for service in services {
                let device = UsageID.home(id(service.id))
                #if DEBUG
                let state = SampleMarkedChange.state, values = state?.values(service.id, number) ?? service.day(number)
                #else
                let values = service.day(number)
                #endif
                for (what, values) in values {
                    add(values.map { ($0.hour, $0.value, nil) }, device, what, day, recorded, room: id(service.room), &blocks)
                    guard what == "power" || what == "active" else { continue }
                    for value in values.dropFirst() where value.value == 1 {
                        guard let on = moment(value.hour, day, recorded) else { continue }
                        blocks.setScene(scene(service.room, value.hour, number).map(UsageID.scene) ?? UsageBlock.noScene, of: device, at: on)
                    }
                }
                var measured = number < 0 && index < days / 2 ? [:] : service.measured
                #if DEBUG
                if let pm25 = state?.pm25(service.id) { measured["pm25"] = pm25 }
                #endif
                for (what, value) in measured.merging(service.reported, uniquingKeysWith: { first, _ in first }) {
                    for range in recorded {
                        for at in stride(from: (range.lowerBound + 299) / 300 * 300, to: range.upperBound - 299, by: 300) {
                            blocks.setAverage(device, what, at: at, value(number, Double(at - day.range.lowerBound) / 3600))
                            blocks.setRoom(UsageID.home(id(service.room)), of: device, at: at)
                        }
                    }
                }
            }
            for player in media {
                let values = [(0, UsageWhat.isIdle, nil)] + player.spells.flatMap {
                    [($0.from + shift(number), UsageWhat.isPlaying, $0.app), ($0.to + shift(number), UsageWhat.isIdle, nil)]
                }
                add(values, UsageID.media(player.id), UsageWhat.playing, day, recorded, room: nil, &blocks)
            }
        }
        addRuns(now: now, calendar, &blocks)
        var directory = UsageDirectory()
        directory.update(with: services.map(identity))
        // At noon, on the days that were recorded.
        let marks = automationChanges.enumerated().map { index, change -> UsageAutomations.Entry in
            let day = UsageDate.last(8 - change.day, endingWith: now, calendar: calendar).first
            var mark = change.mark
            mark.at = day.map { second(12, $0) } ?? 0
            return .init(id: UsageID.home(id(9_000 + index)), key: UsageID.automation(change.name), marks: change.day >= 8 - days ? [mark] : [])
        }
        return UsageSnapshot(directory: directory, history: UsageHistory(Array(blocks.loaded.values)), heartbeat: UsageHeartbeat(home: seen, media: seen),
                             automations: UsageAutomations(entries: marks))
    }

    /// The second a value began, when that was recorded.
    nonisolated private static func moment(_ hour: Double, _ day: UsageDate, _ recorded: [Range<Int>]) -> Int? {
        let second = second(hour, day)
        return recorded.contains { $0.contains(second) } ? second : nil
    }

    nonisolated private static func second(_ hour: Double, _ day: UsageDate) -> Int { day.range.lowerBound + Int(hour * 3600) }

    nonisolated private static func add(_ values: [(hour: Double, value: Double, app: String?)], _ device: String, _ what: String, _ day: UsageDate,
                                        _ recorded: [Range<Int>], room: String?, _ blocks: inout UsageBlocks) {
        for (index, value) in values.enumerated() {
            let from = max(second(value.hour, day), day.range.lowerBound)
            let to = index + 1 < values.count ? second(values[index + 1].hour, day) : day.range.upperBound
            guard to > from else { continue }
            for range in UsageRanges.intersection([from..<to], recorded) {
                blocks.append(device, what, from: range.lowerBound, to: range.upperBound, value: value.value,
                              changed: index > 0 && range.lowerBound == from, app: value.app)
                guard let room else { continue }
                for block in UsageBlock.index(at: range.lowerBound)...UsageBlock.index(at: range.upperBound - 1) {
                    blocks.setRoom(UsageID.home(room), of: device, at: block * UsageBlock.seconds)
                }
            }
        }
    }
}
