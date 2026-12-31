import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// P3d - Home Usage, H10: 90 full days and the 90 before, made up as the Mac would have stored them, read from
/// a store on disk and worked out off the main thread. It prints how long that took.
@MainActor
struct HomeUsageTimingTests {
    /// Repeats the same numbers every run.
    nonisolated private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    nonisolated private static let rooms = 14

    /// With `rated` each purifier also rates the air, many times a day, and measures it (F63).
    nonisolated private static func identities(rated: Bool) -> [UsageServiceIdentity] {
        func made(_ kind: String, _ count: Int) -> [UsageServiceIdentity] {
            (0..<count).map { n in
                UsageServiceIdentity(service: "\(kind)-\(n)", accessory: "\(kind)-\(n)", roomName: "Room \(n % rooms)", accessoryName: "\(kind) \(n)",
                                     serviceName: "", type: kind, kind: kind)
            }
        }
        return made("light", 48) + made("switch", 12) + made("purifier", 5) + made("fan", 6) + made("thermostat", 2) + made("contactSensor", 10)
            + made("motionSensor", rooms) + made("occupancySensor", rooms)
            + (rated ? (0..<5).map { n in
                UsageServiceIdentity(service: "air-\(n)", accessory: "purifier-\(n)", roomName: "Room \(n)", accessoryName: "purifier \(n)", serviceName: "",
                                     type: "airQualitySensor", kind: "airQualitySensor")
            } : [])
    }

    /// About 15,000 spans a day, most of them motion.
    @concurrent
    nonisolated private static func block(_ index: Int, rated: Bool) async throws -> (payload: Data, spans: Int) {
        var dice = Dice(state: UInt64(index)), block = UsageBlock(index: index), spans = 0
        func pieces(_ count: Int, _ values: (Int) -> Double) -> [UsagePiece] {
            let cuts = [block.start] + (0..<count - 1).map { _ in Int.random(in: block.start + 1..<block.end, using: &dice) }.sorted() + [block.end]
            spans += count
            return zip(cuts, cuts.dropFirst()).enumerated().map { UsagePiece(start: $1.0, end: $1.1, value: values($0), changed: $0 > 0) }
        }
        for (n, identity) in identities(rated: rated).enumerated() {
            let id = UsageID.home(identity.service)
            // An air quality sensor is in its purifier's room.
            let place = identity.kind == "airQualitySensor" ? identities(rated: false).firstIndex { $0.accessory == identity.accessory } ?? n : n
            block.rooms[id] = UsageID.home("room-\(place % rooms)")
            func toggles(_ count: Int) -> [UsagePiece] { pieces(count) { Double($0 % 2) } }
            switch identity.kind {
            case "light": block.pieces[id] = ["power": toggles(4), "brightness": pieces(5) { Double($0 * 20 % 100) }]
            case "switch": block.pieces[id] = ["power": toggles(3)]
            case "purifier", "fan": block.pieces[id] = ["active": toggles(3), "speed": pieces(4) { Double($0 * 25) }]
            case "thermostat": block.pieces[id] = ["heatingCooling": toggles(6)]
            case "contactSensor": block.pieces[id] = ["contact": toggles(7)]
            case "airQualitySensor": block.pieces[id] = ["airQuality": pieces(80) { Double($0 * 7 % 5 + 1) }]
            case "motionSensor": block.pieces[id] = ["motion": toggles(210)]
            default: block.pieces[id] = ["occupancy": toggles(9)]
            }
            for piece in block.pieces[id]?["power"] ?? [] where piece.changed && piece.value == 1 {
                block.scenes[id, default: [:]][piece.start - block.start] = UsageID.scene("Scene \(n % 6)")
            }
            block.averages[id] = identity.kind == "motionSensor"
                ? ["temperature": (0..<UsageBlock.slots).map { 20 + sin(Double($0) / 12) }]
                : identity.kind == "airQualitySensor" ? ["pm25": (0..<UsageBlock.slots).map { 6 + sin(Double($0) / 9) }] : nil
        }
        return (try UsagePayload.encode(block), spans)
    }

    @Test(arguments: [false, true]) func ninetyFullDaysAreReadOffTheMainThread(rated: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "HomeUsageTiming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let calendar = HomeUsageTests.calendar(), now = HomeUsageTests.date(3, 8, 12), identities = Self.identities(rated: rated)
        let days = HomeUsage.days(.quarter, now: now, calendar: calendar)
        let blocks = days[0].blocks.lowerBound - 1...days[179].blocks.upperBound
        var records: [(name: String, payload: Data)] = [], spans = 0
        try await withThrowingTaskGroup(of: (Int, Data, Int).self) { group in
            for index in blocks {
                group.addTask {
                    let made = try await Self.block(index, rated: rated)
                    return (index, made.payload, made.spans)
                }
            }
            for try await (index, payload, count) in group {
                records.append((UsageStore.blockName(index), payload))
                spans += count
            }
        }
        var directory = UsageDirectory()
        directory.update(with: identities)
        records.append((UsageStore.directoryName, try UsagePayload.encode(directory)))
        records.append((UsageStore.heartbeatName, try UsagePayload.encode(UsageHeartbeat(home: now, media: now))))

        let container = HomeData.container(url: folder.appending(path: "Test.store"))
        let store = await Task.detached { UsageStore(modelContainer: container) }.value
        try await store.received(records.map { .init(name: $0.name, payload: $0.payload, systemFields: Data([1])) }, deleted: [])
        var count = 0
        let devices = identities.compactMap { identity -> HomeUsageDevice? in
            let (kind, subject): (HomeUsageKind, UsageSubject.Kind)
            switch identity.kind {
            case "light", "switch": (kind, subject) = (.lights, .light)
            case "purifier": (kind, subject) = (.air, .purifier)
            case "fan": (kind, subject) = (.air, .fan)
            case "thermostat": (kind, subject) = (.heating, .thermostat)
            case "contactSensor": (kind, subject) = (.doors, .contact)
            default: return nil
            }
            count += 1
            return HomeUsageDevice(id: identity.service, name: identity.accessoryName, room: identity.roomName, roomID: identity.roomName, kind: kind,
                                   subject: UsageSubject(kind: subject, services: [identity.service]),
                                   // Both kinds of light, which is the most there is to work out (F41).
                                   isSecondary: kind == .lights && count.isMultiple(of: 2))
        }

        // The main thread ticks while it works; a long gap would mean it was held up.
        let clock = ContinuousClock()
        var longest = Duration.zero
        let ticking = Task { @MainActor in
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                longest = max(longest, clock.now - last)
                last = clock.now
            }
        }
        let start = clock.now
        let loaded = await HomeUsageLoader.load(store, range: .quarter, now: now, current: calendar)
        let read = clock.now - start
        let report = await HomeUsageLoader.report(devices, loaded, range: .quarter, keys: UsageKeys(identities), fetch: nil, now: now)
        let total = clock.now - start
        ticking.cancel()
        let bytes = records.reduce(0) { $0 + $1.payload.count }
        print("P3d 90 days\(rated ? ", rated air" : ""): \(total) (reading \(read)), \(spans) spans in \(blocks.count) blocks, \(bytes / 1024) KB; main thread's longest pause \(longest)")

        #expect(loaded.snapshot.history.blocks.count == blocks.count)
        #expect(report.kinds.map(\.kind) == [.lights, .air, .heating, .doors])
        #expect(report.pages[.lights]?.count == 3 && report.hasBothLights && report.hasUsage)
        #expect((!report.usage.rooms(.zones).isEmpty) == rated)
        #expect(longest < max(total / 2, .milliseconds(250)))
        // With two changes on each purifier, whose air is compared with it (F47).
        if rated {
            var marked = UsageMarkedChanges()
            for (n, device) in identities.filter({ $0.kind == "purifier" }).enumerated() {
                for (index, day) in [20270105 + n, 20270210 + n].enumerated() {
                    marked.set(MarkedChange(id: "\(n)-\(index)", device: UsageID.home(device.service), day: day, kind: "newFilter", at: 0), at: now)
                }
            }
            for round in 0..<2 {
                let plain = clock.now
                _ = await HomeUsageLoader.report(devices, loaded, range: .quarter, keys: UsageKeys(identities), fetch: nil, now: now)
                let between = clock.now
                let compared = await HomeUsageLoader.report(devices, loaded, range: .quarter, marked: marked, keys: UsageKeys(identities), fetch: nil, now: now)
                print("F47 90 days, round \(round): \(between - plain) without changes, \(clock.now - between) with \(compared.marked.count)")
                #expect(compared.marked.count == 10 && compared.marked.allSatisfy { !$0.comparisons.isEmpty })
            }
        }
        // One square's popover is worked out as it's tapped.
        let tap = clock.now
        let moment = report.usage.moment(.lights, .all, row: report.usage.rows[0], hour: 20)
        print("P3d one square: \(clock.now - tap)")
        #expect(!moment.lines.isEmpty && moment.lines.contains { $0.scene != nil })
    }
}
