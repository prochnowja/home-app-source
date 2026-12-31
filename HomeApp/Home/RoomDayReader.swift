import Foundation

/// What a room's recorded use is read with (F3g, S4). It's read again when one of these changes.
nonisolated struct RoomUseRequest: Hashable, Sendable {
    /// This device's IDs of the accessories with an occupancy sensor there, or where there's none a motion sensor (F30, M5).
    var sensors: [String]
    /// The room's own lights. Empty for who doesn't change automations: only the times are for them.
    var lights: [SuggestionDevice]
    var hasLightSensor: Bool
    /// Darker than this, in lux, is dark.
    var limit: Double
    /// The lights that may be left on as the room empties: all of a room's with a day (F43, L1).
    var leftOn: [SuggestionDevice] = []
    /// The sensors only detect motion (F30, M5), and this long without any ends a visit, in minutes. Nil in any other room.
    var motionGap: Int?
    /// A bedroom's one door and its Vacant (F3.37); nil in any other room.
    var shutDoor: ShutDoorRequest?
}

extension RoomUseRequest {
    /// `standard`: nil for who doesn't change automations.
    init(_ room: RoomSnapshot, _ standard: StandardRoom?) {
        // Who doesn't change automations sees the day of a motion room too.
        let isByMotion = standard?.isMotionRoom ?? (StandardRoom.occupancy(room).isEmpty && !StandardRoom.motion(room).isEmpty)
        self.init(sensors: room.sensors.filter { isByMotion ? $0.kind == .motion && !$0.isCameras : $0.kind == .occupancy }.compactMap(\.accessoryID),
                  lights: standard?.mainLights.map { SuggestionDevice(id: $0.id, subject: $0.subject) } ?? [],
                  hasLightSensor: room.sensors.contains { $0.kind == .lightLevel }, limit: standard?.darkLimit ?? StandardRoom.usualLux,
                  leftOn: standard.map { $0.hasDay && !isByMotion ? $0.lights.map { SuggestionDevice(id: $0.id, subject: $0.subject) } : [] } ?? [],
                  motionGap: isByMotion ? StandardRoom.motionGap(room, usual: standard?.templateGap ?? RoomDayUse.Rule.motionGap) : nil, shutDoor: standard?.shutDoorRequest)
    }
}

extension UsageLibrary {
    /// When a room is usually first and last used, and what its lights did then, from the last 28 full
    /// days on this device. Empty without enough of them. Nothing is kept or sent.
    func roomUse(_ request: RoomUseRequest, place: HomeUsagePlace?, now: Date) async -> RoomDayUse {
        guard let (loaded, keys) = await loadForRooms(now) else { return RoomDayUse() }
        return await HomeUsageLoader.roomUse(request, loaded, keys: keys, place: place, now: now)
    }

    /// The same for several rooms from one load, with when each one's Good Morning scene is usually run
    /// (F43, C2). Nil with nothing recorded.
    func roomUses(_ wants: [String: RoomUseWant], now: Date) async -> [String: (use: RoomDayUse, morning: BedroomMorning?)]? {
        guard let (loaded, keys) = await loadForRooms(now) else { return nil }
        var found: [String: (use: RoomDayUse, morning: BedroomMorning?)] = [:]
        for (room, want) in wants {
            let use = await HomeUsageLoader.roomUse(want.request, loaded, keys: keys, place: want.place, now: now)
            var morning: BedroomMorning?
            if let scene = want.morning, want.isAlone { morning = await HomeUsageLoader.usualMorning(scene, loaded, ledger, now: now) }
            found[room] = (use, morning)
        }
        return found
    }

    private func loadForRooms(_ now: Date) async -> (HomeUsageLoader.Loaded, UsageKeys)? {
        let loaded: HomeUsageLoader.Loaded, keys: UsageKeys
        if let sample = sampleSource {
            keys = sample.keys
            loaded = await HomeUsageLoader.sample(sample.snapshot, range: .month, now: now)
        } else {
            guard let store = await openStore() else { return nil }
            keys = UsageKeys(identities())
            loaded = await HomeUsageLoader.load(store, current: .current) { UsageDate.last(RoomDayUse.Rule.lookBack + 1, endingWith: now, calendar: $0) }
        }
        return loaded.snapshot.isEmpty ? nil : (loaded, keys)
    }
}

nonisolated extension HomeUsageLoader {
    @concurrent
    static func roomUse(_ request: RoomUseRequest, _ loaded: Loaded, keys: UsageKeys, place: HomeUsagePlace?, now: Date) async -> RoomDayUse {
        let snapshot = loaded.snapshot, history = snapshot.history
        func maker(_ light: SuggestionDevice) -> UsagePageMaker? {
            (try? UsagePageMaker(subject: light.subject, keys: keys, directory: snapshot.directory, history: history, heartbeat: snapshot.heartbeat, now: now, calendar: loaded.calendar))
                .flatMap { $0.uncounted == 0 ? $0 : nil }
        }
        let lights = request.lights.map { maker($0)?.main }
        /// Nil for one that isn't recorded, or that can't be told from another.
        func recorded(_ accessory: String, _ kinds: Set<String>) -> [String?] {
            keys.services(of: accessory, kinds: kinds).map { service in
                if case .found(let entry) = snapshot.directory.match(service, in: keys) { entry.id } else { nil }
            }
        }
        var found = RoomDayUse()
        // Each on its own, so one that isn't recorded isn't hidden by another of the same accessory (F46).
        found.silentDays = RoomDayUse.silentDays(request.sensors.flatMap { accessory in
            let services = recorded(accessory, ["occupancySensor", "motionSensor"])
            return services.isEmpty ? [[]] : services.map { $0.map { history.pieces($0, "occupancy") + history.pieces($0, "motion") } ?? [] }
        })
        if let gap = request.motionGap {
            // Any of them says there's motion, and all of them that there's none. One that isn't recorded may
            // have seen someone, so then nothing is known.
            let sensors = request.sensors.map { recorded($0, ["motionSensor"]).map { $0.map { history.pieces($0, "motion") } ?? [] } }
            guard !sensors.isEmpty, sensors.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isEmpty) }) else { return found }
            let motion = UsageActivity.make(sensors.flatMap(\.self).map { .init(pieces: $0) { $0 != 0 } })
            var each: [String: RoomDayUse.Lights] = [:]
            for (light, services) in zip(request.lights, lights) {
                guard let services else { continue }
                let activity = history.activity(.on, of: services)
                each[light.id] = .init(on: activity.runs.map { $0.start..<$0.end }, recorded: activity.recorded)
            }
            let silentDays = found.silentDays
            found = RoomDayUse(motion: motion.runs.map { $0.start..<$0.end }, recorded: motion.recorded, gap: gap, lights: each, now: now, calendar: loaded.calendar)
            found.silentDays = silentDays
            return found
        }
        /// One or more services as they were on and recorded.
        func activity(_ what: UsageWhat.Activity, _ services: [String]) -> RoomDayUse.Lights {
            let activity = history.activity(what, of: services)
            return .init(on: activity.runs.map { $0.start..<$0.end }, recorded: activity.recorded)
        }
        /// From the same load as the rest (F3.37, K13).
        func shutDoor(_ use: UsageHistory.Occupancy?) -> ShutDoorUse? {
            request.shutDoor.map { asked in
                let lights = asked.lights.map { maker($0)?.main }
                return ShutDoorUse(occupancy: use, door: maker(asked.door).map { activity(.open, $0.main) }, lights: lights.contains { $0 == nil } ? nil : lights.compactMap(\.self).map { activity(.on, $0) },
                                   marks: snapshot.automations.marks(UsageID.automation(asked.automation)), now: now, calendar: loaded.calendar)
            }
        }
        found.shutDoor = shutDoor(nil)
        // The recorder's own ID for the room, by what's in it.
        let sensors = request.sensors.flatMap { recorded($0, ["occupancySensor", "motionSensor", "lightSensor"]) }.compactMap(\.self)
        guard let room = history.room(of: sensors) ?? history.room(of: lights.flatMap { $0 ?? [] }) else { return found }
        var rooms = UsageHistory.RoomUse()
        guard let use = history.occupancy(in: room, &rooms) else { return found }
        var own: RoomDayUse.Lights?
        let single = Dictionary(zip(request.lights, lights).compactMap { light, services in
            services.map { services -> (String, RoomDayUse.Lights) in
                let activity = history.activity(.on, of: services)
                return (light.id, .init(on: activity.runs.map { $0.start..<$0.end }, recorded: activity.recorded))
            }
        }, uniquingKeysWith: { first, _ in first })
        if !lights.isEmpty, !lights.contains(where: { $0 == nil }) {
            let each = lights.compactMap(\.self).map { history.activity(.on, of: $0) }
            own = .init(on: UsageRanges.union(each.flatMap(\.runs).map { $0.start..<$0.end }),
                        recorded: each.dropFirst().reduce(each[0].recorded) { UsageRanges.intersection($0, $1.recorded) })
        }
        let days = UsageDate.last(RoomDayUse.Rule.lookBack + 1, endingWith: now, calendar: loaded.calendar)
        let range = (days.first?.range.lowerBound ?? 0)..<(days.last?.range.upperBound ?? 0)
        let lux = request.hasLightSensor && !single.isEmpty && !range.isEmpty ? RoomLux(history, room: room, range: range) : nil
        let silentDays = found.silentDays
        found = RoomDayUse(occupied: use.occupied, empty: use.empty, lights: own, each: single, lux: lux, hasLightSensor: request.hasLightSensor, limit: request.limit,
                               place: place, now: now, calendar: loaded.calendar)
        (found.silentDays, found.shutDoor) = (silentDays, shutDoor(use))
        for light in request.leftOn {
            guard let maker = maker(light) else { continue }
            found.leftOn[light.id] = SuggestionUse.make(maker.main, history: history, &rooms, now: now, lastSeen: maker.lastSeen, calendar: loaded.calendar).flatMap(LightTrips.init)
        }
        return found
    }
}

extension HomeUsagePlace {
    /// Somewhere made up on the clock's own longitude, so a sample day is light at the usual hours.
    static var sample: HomeUsagePlace {
        HomeUsagePlace(latitude: 40, longitude: Double(TimeZone.current.secondsFromGMT() - Int(TimeZone.current.daylightSavingTimeOffset())) / 240)
    }
}
