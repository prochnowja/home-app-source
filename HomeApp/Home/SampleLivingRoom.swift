#if DEBUG
import Foundation
import SwiftData

/// `-sampleLivingRoom <found|dark|vacant|purifier|setUp|hours|dusk|duskDone|sunset|split|splitDark|splitDone|splitNoTV|splitAnyHour|accents|accentsWarning|oneScene|oneSceneDone|tv|tvDone|noStart|scenes|sceneOpen|scenesWaiting|shade|shadeEarly|shadeTime|shadeKept|shadeDone|leftOn|leftOnOpen|leftOnDone|silent>` with `-sampleHome -room "Living Room"`
/// (F3g, S13): the Living Room along its day, with an occupancy sensor, a light sensor and no bedtime,
/// all made up. Nothing leaves the sample home.
enum SampleLivingRoom {
    enum State: String, CaseIterable {
        /// As found: the lights go by sunset, and two run when it's empty.
        case found
        /// That, with one row open.
        case dark, vacant, purifier
        /// Those three added.
        case setUp
        /// Then the room is used longer than its automations run, with Match the Hours open.
        case hours
        /// Or most evenings someone is there as it gets dark, with Turn On Lights at Dusk open, and added.
        case dusk, duskDone
        /// That with Close Shade added too, both in the Sunset card (F3n).
        case sunset
        /// With a Fan Light and a TV (N2 to N5): Split Main and Accent Lights open, that with When Dark
        /// picked, added, and open where Apple Home doesn't have the TV.
        case split, splitDark, splitDone, splitNoTV
        /// Open without any TV, where the lights came on at any hour (F3l, O2, O3).
        case splitAnyHour
        /// Split, with the Reading Lamp on a lamp dimmer still among the main lights, and the row that moves it
        /// open (F42, A6).
        case accents
        /// That without a TV, where the main lights stop at 6:30 PM and the accent ones don't: the row warns (F42, A11).
        case accentsWarning
        /// Split before the TV was in Apple Home, so its main light stops at 6:30 PM, with Go by the TV open,
        /// and added (F3.21).
        case tv, tvDone
        /// Split, with a Lights at Dusk that has a scene of its own and other levels, and Use One Accent Lights
        /// Scene open, and added (F3o).
        case oneScene, oneSceneDone
        /// An automation that HomeKit gives without a start (N6).
        case noStart
        /// Scenes that are run by hand (F3.17): at their usual times and under Available Scenes, that with
        /// Watch TV open, and before the recorder saves such runs.
        case scenes, sceneOpen, scenesWaiting
        /// The Window Shade (F3.19), with Close Shade open: nothing closes it, Porch Lights does an hour
        /// before sunset, that at a time, and one that can't be changed; then added.
        case shade, shadeEarly, shadeTime, shadeKept, shadeDone
        /// All set up, with a Table Lamp that's switched on by hand and often left on (F43, L1): its row closed,
        /// open, and added.
        case leftOn, leftOnOpen, leftOnDone
        /// As found, with a sensor that never detected anyone: a line says so, and nothing it starts is offered (F46).
        case silent

        var hasTableLamp: Bool { [.leftOn, .leftOnOpen, .leftOnDone].contains(self) }
        var closesEarly: Bool { [.shadeEarly, .shadeTime, .shadeKept, .shadeDone].contains(self) }
        var hasScenes: Bool { [.scenes, .sceneOpen, .scenesWaiting].contains(self) }
        var isSplit: Bool { [.split, .splitDark, .splitDone, .splitNoTV, .splitAnyHour, .accents, .accentsWarning, .tv, .tvDone, .oneScene, .oneSceneDone].contains(self) }
    }

    static let roomName = "Living Room"

    static var state: State? {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleLivingRoom").flatMap(State.init)
    }

    static let sun = BedroomDay.Sun(rise: TimeOfDay(hour: 7, minute: 12), set: TimeOfDay(hour: 17, minute: 4))

    /// The sensor as the sample's record has it.
    nonisolated static let accessory = "00000000-0000-0000-0000-000000001301"
    nonisolated static let sensor = "living-occupancy", lux = "living-lux", lamp = "living-lamp", strip = "living-strip", purifier = "living-purifier", fan = "living-fan"
    nonisolated static let fanLight = "living-fan-light", reading = "living-reading", tv = "living-tv", unseen = "living-unseen"
    nonisolated static let occupied = "living-occupied", vacant = "living-vacant", stripOff = "living-strip-off", evening = "living-evening", accents = "living-accents", dusk = "living-dusk"

    /// What a made-up record says; nil where the sample's own is read.
    static var use: RoomDayUse? {
        var use = state.flatMap(use)
        if !isSetUp { use?.leftOn = [:] }
        return use
    }
    /// Its automations are added, so the Table Lamp is left on beside them and doesn't go in with the rest.
    private static var isSetUp = false

    static func use(_ state: State) -> RoomDayUse? {
        var use = RoomDayUse()
        (use.days, use.first, use.last) = (24, 5 * 60 + 45, 22 * 60 + 45)
        switch state {
        case .hours: use.missed = [5 * 60 + 50, 6 * 60 + 5, 6 * 60 + 10, 22 * 60 + 15, 22 * 60 + 20]
        case .dusk, .duskDone, .sunset: use.evenings = .init(recorded: 14, unlit: 8, bySunset: 6)
        case .split, .splitDark, .splitDone, .splitNoTV, .splitAnyHour, .accents, .accentsWarning, .tv, .tvDone, .oneScene, .oneSceneDone: use.lights = splitUse
        case .leftOn, .leftOnOpen, .leftOnDone: use.leftOn = [table: tableTrips()]
        case .silent:
            use = RoomDayUse()
            use.silentDays = 5
        case .found, .dark, .vacant, .purifier, .setUp, .noStart, .scenes, .sceneOpen, .scenesWaiting, .shade, .shadeEarly, .shadeTime, .shadeKept, .shadeDone: return nil
        }
        return use
    }

    /// How often each light is used: the Fan Light when it's dark, the Reading Lamp hardly ever.
    static let splitUse: [String: LightRole.Use] = [fanLight: .init(days: 24, used: 19, dark: 17), reading: .init(days: 24, used: 1, dark: 1),
                                                    lamp: .init(days: 24, used: 24, dark: 20), strip: .init(days: 24, used: 24, dark: 20)]

    /// Four trips out of the room with the Table Lamp on, 2 h 10 min in all.
    static let table = "living-table"
    static func tableTrips(_ trips: [(daysAgo: Int, hour: Int, minutes: Int)] = [(1, 9, 45), (2, 14, 25), (4, 10, 40), (5, 16, 20)]) -> LightTrips {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        return LightTrips(trips.compactMap { trip in
            guard let day = calendar.date(byAdding: .day, value: -trip.daysAgo, to: today), let start = calendar.date(bySettingHour: trip.hour, minute: 0, second: 0, of: day) else { return nil }
            return .init(start: Int(start.timeIntervalSince1970), time: .init(second: trip.hour * 3600, weekday: calendar.component(.weekday, from: start), seconds: trip.minutes * 60))
        })
    }
    static func withTableLamp(_ room: RoomSnapshot) -> RoomSnapshot {
        var room = room
        room.lights.append(SampleStandardSet.device(table, "Table Lamp", .light, level: 70))
        return room
    }

    /// The same room with lights that have color, two that don't, and a TV in Apple Home.
    static func withMainLight(_ room: RoomSnapshot, hasTV: Bool = true) -> RoomSnapshot {
        var room = room
        for index in room.lights.indices { room.lights[index].channels[0].color = LightColor(supportsColor: true, whiteRange: 2200...6500, mode: .white) }
        room.lights += [SampleStandardSet.device(fanLight, "Fan Light", .light, level: 100), SampleStandardSet.device(reading, "Reading Lamp", .light, level: 60)]
        if hasTV { room.televisions = [RoomTelevision(id: tv, name: "Example TV", reachable: true)] }
        return room
    }

    /// The Reading Lamp plugged into a lamp dimmer (F42, A2).
    static func withLampDimmer(_ room: RoomSnapshot) -> RoomSnapshot {
        var room = room
        for index in room.lights.indices where room.lights[index].channels[0].id == reading { room.lights[index].channels[0].hardware = .lampDimmer }
        return room
    }

    /// The fan was to come on when it's warm, and nothing says what starts it any more.
    static let withoutStart = {
        var draft = AutomationDraft(triggerID: unseen, name: "High Temperature", start: .unknown(AutomationMapping.unseenStart), steps: [.init(channelID: fan, on: true, level: 75)])
        draft.unsupported = [AutomationMapping.missingStart]
        return draft
    }()

    /// Closes the shade too early, with lights that stay (F3.19).
    static let porch = "living-porch"
    static func closingEarly(_ shade: String) -> AutomationDraft {
        var draft = AutomationDraft(triggerID: porch, name: "Porch Lights", start: .sun(.sunset, offsetMinutes: -60),
                                    steps: [.init(channelID: lamp, on: true, level: 40), .init(channelID: strip, on: true, level: 30), .init(channelID: shade, position: 0)])
        if state == .shadeKept { draft.lockedScene = "Evening Porch" }
        return draft
    }

    /// Made-up scenes and what they set: one for most evenings, one that's hardly run, one run at any hour,
    /// and one that sets a single value.
    static let watching = "living-watch-tv"
    static let scenes: [(id: String, name: String, steps: [AutomationDraft.Step])] = [
        (watching, "Watch TV", [.init(channelID: lamp, on: true, level: 20), .init(channelID: strip, on: true, level: 60), .init(channelID: fan, on: false)]),
        ("living-puzzle", "Puzzle Night", [.init(channelID: lamp, on: true, level: 100), .init(channelID: strip, on: false)]),
        ("living-reading-scene", "Quiet Reading", [.init(channelID: lamp, on: true, level: 70), .init(channelID: strip, on: true, level: 30)]),
        ("living-lamp-off", "Lamp Off", [.init(channelID: lamp, on: false)]),
    ]

    /// Their likely runs in the sample's record, as days ago and a time; read from the background.
    nonisolated static var sceneRuns: [(name: String, daysAgo: Int, hour: Int, minute: Int)] {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome"),
              ["scenes", "sceneOpen"].contains(UserDefaults.standard.string(forKey: "sampleLivingRoom")) else { return [] }
        return madeUpRuns
    }
    nonisolated static var madeUpRuns: [(name: String, daysAgo: Int, hour: Int, minute: Int)] {
        [(1, 19, 4), (2, 18, 52), (4, 19, 21), (5, 18, 47), (6, 19, 9)].map { ("Watch TV", $0.0, $0.1, $0.2) }
            + [("Puzzle Night", 2, 15, 30)]
            + [(1, 9, 15), (3, 14, 40), (5, 21, 5)].map { ("Quiet Reading", $0.0, $0.1, $0.2) }
    }
    /// The sample's record is as it was before the recorder saved such runs (H11).
    nonisolated static var isBeforeLikelyRuns: Bool {
        ProcessInfo.processInfo.arguments.contains("-sampleHome") && UserDefaults.standard.string(forKey: "sampleLivingRoom") == "scenesWaiting"
    }

    static func room(_ room: RoomSnapshot) -> RoomSnapshot {
        guard room.name == roomName else { return room }
        var room = room
        room.sensors = [SensorReading(id: sensor, kind: .occupancy, value: 1, sensorName: "Presence Sensor", updated: .now, accessoryID: accessory),
                        SensorReading(id: lux, kind: .lightLevel, value: 85, sensorName: "Presence Sensor", updated: .now, accessoryID: accessory)]
        room.lights = [SampleStandardSet.device(lamp, "Floor Lamp", .light, level: 55), SampleStandardSet.device(strip, "Light Strip", .light, level: 40)]
        room.air = [Device(id: fan + "-device", name: "Ceiling Fan", kind: .fan, reachable: true, unreachableSince: nil, channels: [Channel(id: fan, name: "Ceiling Fan", isOn: false, level: 25)]),
                    Device(id: purifier + "-device", name: "Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                           channels: [Channel(id: purifier, name: "Purifier", isOn: true, level: 40, purifier: PurifierState(mode: .auto))])]
        room.automationScenes = []
        if let state, state.hasScenes { room.scenes = scenes.map { RoomScene(id: $0.id, name: $0.name, kind: .other) } }
        if let state, state.isSplit { room = withMainLight(room, hasTV: ![.splitNoTV, .splitAnyHour, .accentsWarning].contains(state)) }
        if state == .accents || state == .accentsWarning { room = withLampDimmer(room) }
        if state?.hasTableLamp == true { room = withTableLamp(room) }
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = ((state == .oneScene || state == .oneSceneDone ? twoSceneDrafts : state == .tv || state == .tvDone ? splitDrafts : state == .accentsWarning ? warningDrafts : state == .splitAnyHour ? anyHourDrafts : drafts) + (state == .noStart ? [withoutStart] : []) + (state?.closesEarly == true ? StandardRoom.shades(room).prefix(1).map { closingEarly($0.id) } : [])).map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
        return room
    }

    static var drafts: [AutomationDraft] {
        func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
        let day = AutomationDraft.Condition.between(time(6, 30), time(22))
        return [
            AutomationDraft(triggerID: occupied, name: "Room Occupied", start: .presence(sensorID: sensor, detected: true), conditions: [day, .dark(true)],
                            steps: [.init(channelID: lamp, on: true, level: 55), .init(channelID: strip, on: true, level: 40)]),
            AutomationDraft(triggerID: vacant, name: "Room Vacant", start: .presence(sensorID: sensor, detected: false), conditions: [day],
                            steps: [.init(channelID: lamp, on: false), .init(channelID: fan, on: false)]),
            AutomationDraft(triggerID: stripOff, name: "Light Strip Off When Empty", start: .presence(sensorID: sensor, detected: false), conditions: [day],
                            steps: [.init(channelID: strip, on: false)]),
            AutomationDraft(triggerID: evening, name: "Movie Lights", start: .time(time(20, 30)), steps: [.init(channelID: lamp, on: true, level: 20)]),
        ]
    }

    /// The same, with lights that come on at any hour after sunset.
    static var anyHourDrafts: [AutomationDraft] {
        var drafts = drafts
        drafts[0].conditions = [.dark(true)]
        return drafts
    }

    /// The same day, split without a TV: the main light until 6:30 PM, the accent ones until 10 PM (F3.21).
    static var splitDrafts: [AutomationDraft] {
        let from = TimeOfDay(hour: 6, minute: 30), start = AutomationDraft.Start.presence(sensorID: sensor, detected: true)
        return [
            AutomationDraft(triggerID: occupied, name: StandardKind.darkLights.name(in: roomName), start: start,
                            conditions: [.between(from, StandardRoom.mainEnd), .reading(sensorID: lux, above: false, value: 20)], steps: [.init(channelID: fanLight, on: true, level: 100)]),
            AutomationDraft(triggerID: accents, name: StandardKind.secondaryLights.name(in: roomName), start: start, conditions: [.between(from, TimeOfDay(hour: 22, minute: 0))],
                            steps: [.init(channelID: lamp, on: true, level: 55), .init(channelID: strip, on: true, level: 40)]),
        ] + drafts.dropFirst()
    }

    /// Split by the TV, with the accents at dusk in a scene of its own: the Light Strip at another level, and the
    /// accent lights' scene under the name it had before (F3o).
    static var twoSceneDrafts: [AutomationDraft] {
        var drafts = splitDrafts
        drafts[0].conditions = [.between(TimeOfDay(hour: 6, minute: 30), TimeOfDay(hour: 22, minute: 0)), .reading(sensorID: lux, above: false, value: 20), .television(id: tv, on: false)]
        (drafts[0].sceneName, drafts[1].sceneName) = (StandardKind.darkLights.sceneName(in: roomName), "\(roomName) Secondary Lights")
        var atDusk = AutomationDraft(triggerID: dusk, name: StandardKind.dusk.name(in: roomName), start: .sun(.sunset, offsetMinutes: 0), conditions: [.someoneHere(sensorID: sensor)],
                                     steps: [.init(channelID: lamp, on: true, level: 55), .init(channelID: strip, on: true, level: 25)])
        atDusk.sceneName = StandardKind.dusk.sceneName(in: roomName)
        drafts.insert(atDusk, at: 2)
        return drafts
    }

    /// Split the same way, with the Reading Lamp among the main lights and accent ones that run at any hour.
    static var warningDrafts: [AutomationDraft] {
        var drafts = splitDrafts
        drafts[0].steps.append(.init(channelID: reading, on: true, level: 60))
        drafts[1].conditions = []
        return drafts
    }

    /// Brings the room to the state asked for, through the same code as the buttons.
    static func start(_ store: SampleHomeStore, suggestions: SuggestionStore, usage: UsageLibrary, context: ModelContext) async {
        guard let state, let room = store.room?.id else { return }
        let standard = StandardSetStore.shared
        // The Mac's Apple TV is on the room's card, so its rows know it too (F3l, O1).
        standard.setBridgeTVs(Set(MediaBridgeRooms.televisions(SampleHomeStore.mediaFeed).values))
        func read() -> StandardRoom? { StandardRoom.read(store, choices: standard.choices(in: room), bedtimes: usage.knownBedtimes, use: standard.uses[room], sun: sun, in: context) }
        func make(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) async {
            guard let plan = read()?.plan(row, tweak) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        }
        switch state {
        case .found, .noStart, .scenes, .sceneOpen, .scenesWaiting, .silent: break
        case .shade, .shadeEarly, .shadeTime, .shadeKept, .shadeDone:
            for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await make(row) }
            standard.finishPlain(in: room)
            // As one made in the Home app, whose other actions move to a scene.
            if state == .shadeEarly || state == .shadeTime || state == .shadeDone { store.homeMade = [porch] }
            if state == .shadeTime { standard.tweak(.closeShade, in: room) { $0.time = StandardRoom.usualShut } }
            if state == .shadeDone { await make(.closeShade) } else { standard.show(.closeShade, in: room) }
        case .dark: standard.show(.darkLights, in: room)
        case .vacant: standard.show(.oneVacant, in: room)
        case .purifier: standard.show(.quietPurifier, in: room)
        case .tv, .tvDone, .accentsWarning:
            for row in [StandardRow.quietPurifier, .oneVacant] { await make(row) }
            standard.finishPlain(in: room)
            standard.setUse(use, in: room)
            if state == .tvDone { await make(.goByTV) } else { standard.show(state == .tv ? .goByTV : .moveAccents, in: room) }
        case .oneScene, .oneSceneDone:
            for row in [StandardRow.quietPurifier, .oneVacant] { await make(row) }
            standard.finishPlain(in: room)
            standard.setUse(use, in: room)
            if state == .oneSceneDone { await make(.oneScene) } else { standard.show(.oneScene, in: room) }
        case .split, .splitDark, .splitDone, .splitNoTV, .splitAnyHour, .accents:
            await make(.darkLights)
            standard.finishPlain(in: room)
            standard.setUse(use, in: room)
            if state == .splitDark { standard.tweak(.splitLights, in: room) { $0.secondaryInDark = true } }
            if state == .accents {
                // Picked as Main for the split, then back to Automatic.
                standard.tweak(.splitLights, in: room) { $0.roles[reading] = .main }
                await make(.splitLights, standard.tweaks[room]?[.splitLights] ?? StandardTweak())
                standard.finishPlain(in: room)
                standard.setLightRole(nil, of: reading, in: room)
                standard.show(.moveAccents, in: room)
            } else if state == .splitDone { await make(.splitLights) } else { standard.show(.splitLights, in: room) }
        case .setUp, .hours, .dusk, .duskDone, .sunset, .leftOn, .leftOnOpen, .leftOnDone:
            for row in [StandardRow.darkLights, .quietPurifier, .oneVacant] { await make(row) }
            standard.finishPlain(in: room)
            isSetUp = true
            standard.setUse(use, in: room)
            if state == .hours { standard.show(.matchHours, in: room) }
            if state == .dusk { standard.show(.dusk, in: room) }
            if state == .duskDone { await make(.dusk) }
            if state == .sunset { for row in [StandardRow.dusk, .closeShade] { await make(row) } }
            if state == .leftOnOpen { standard.show(.oneVacant, in: room) }
            if state == .leftOnDone { await make(.oneVacant) }
        }
    }
}
#endif
