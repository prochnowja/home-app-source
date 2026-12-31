#if DEBUG
import Foundation
import SwiftData

/// `-sampleMotionRoom <found|open|done|hours|stops|fewDays|silent|match|matchShared|matchDone|start|started>` with `-sampleHome -room "Den"` (F30, M15): a
/// Den with a motion sensor and no occupancy sensor, added to the sample home. All made up; nothing leaves it.
enum SampleMotionRoom {
    enum State: String, CaseIterable {
        /// Its lights come on with motion at any hour, and the row for the ones left on waits.
        case found
        /// That row open, and added.
        case open, done
        /// The lights have hours, so they're on the line.
        case hours
        /// With one that starts as motion stops too.
        case stops
        /// Too few days recorded for a usual time.
        case fewDays
        /// The sensor never detected any motion.
        case silent
        /// Match the Template open (F3.30), with a limit that's different too; with an occupancy sensor instead of the
        /// motion one, split and with Lights at Dusk; and that one added.
        case match, matchShared, matchDone
        /// Nothing turns its lights on, with the row for that open, and added (F3.35).
        case start, started

        /// It has an occupancy sensor, so it's a shared room.
        var isShared: Bool { self == .matchShared || self == .matchDone }
    }

    static let roomName = "Den"

    static var state: State? {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleMotionRoom").flatMap(State.init)
    }

    static let sun = BedroomDay.Sun(rise: TimeOfDay(hour: 7, minute: 51), set: TimeOfDay(hour: 16, minute: 47))

    nonisolated static let accessory = "00000000-0000-0000-0000-000000001401"
    nonisolated static let sensor = "den-motion", lux = "den-lux", reading = "den-reading", table = "den-table", fairy = "den-fairy"
    nonisolated static let occupancy = "den-occupancy", shelf = "den-shelf", accents = "den-accents", sunset = "den-sunset", vacant = "den-vacant"
    nonisolated static let lights = "den-lights", dusk = "den-afternoon", stopped = "den-stopped"

    /// What a made-up record says.
    static var use: RoomDayUse? { state.map(use) }

    static func use(_ state: State) -> RoomDayUse {
        var use = RoomDayUse()
        switch state {
        case .fewDays: use.days = 3
        case .silent: use.silentDays = 5
        case .matchShared, .matchDone: (use.days, use.first, use.last) = (24, 6 * 60 + 30, 21 * 60 + 45)
        case .found, .open, .done, .hours, .stops, .match, .start, .started:
            (use.days, use.first, use.last) = (7, 6 * 60, 21 * 60 + 45)
            use.late = .init(minutes: 22 * 60 + 15, nights: [reading: 7, table: 7, fairy: 7], lights: [reading: [2, 5]])
            use.pauses = pauses
        }
        return use
    }

    /// Seven days like the mockup's: quiet for 10 min 18 times a day, 13 for 15 and 7 for 30.
    static let pauses: MotionPauses = {
        let day = Array(repeating: 40 * 60, count: 6) + Array(repeating: 20 * 60, count: 6) + Array(repeating: 12 * 60, count: 5) + Array(repeating: 5 * 60, count: 30)
        return MotionPauses(days: 7, moved: 7, motion: 7 * 3 * 3600, gaps: Array(repeating: day, count: 7).flatMap(\.self))
    }()

    static func room(_ state: State? = state) -> RoomSnapshot {
        var room = RoomSnapshot(id: "sample-den", name: roomName,
                                sensors: [SensorReading(id: sensor, kind: .motion, value: 0, sensorName: "Motion Sensor", updated: .now, accessoryID: accessory),
                                          SensorReading(id: lux, kind: .lightLevel, value: 14, sensorName: "Motion Sensor", updated: .now, accessoryID: accessory)],
                                scenes: [RoomScene(id: "den-movie", name: "Movie Night", kind: .other)],
                                lights: [SampleStandardSet.device(reading, "Reading Lamp", .light, level: 50), SampleStandardSet.device(table, "Table Lamp", .light, level: 30),
                                         SampleStandardSet.device(fairy, "Fairy Lights", .light, level: nil)],
                                air: [], media: [])
        if state?.isShared == true {
            room.sensors[0] = SensorReading(id: occupancy, kind: .occupancy, value: 1, sensorName: "Presence Sensor", updated: .now, accessoryID: accessory)
            var strip = SampleStandardSet.device(shelf, "Shelf Lights", .light, level: 30)
            strip.channels[0].color = LightColor(supportsColor: true, whiteRange: 2200...6500, mode: .white)
            room.lights = [room.lights[0], strip]
        }
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = drafts(state).map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
        return room
    }

    static func drafts(_ state: State? = nil) -> [AutomationDraft] {
        if state?.isShared == true { return sharedDrafts }
        if state == .start || state == .started { return [] }
        func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
        let hours: [AutomationDraft.Condition] = state == .hours ? [.between(time(6, 30), time(21, 30))] : []
        var lit = AutomationDraft(triggerID: lights, name: "Lights When Dark", start: .presence(sensorID: sensor, detected: true), conditions: hours + [.reading(sensorID: lux, above: false, value: state == .match ? 30 : 20)],
                                  steps: [.init(channelID: reading, on: true, level: 50), .init(channelID: table, on: true, level: 30), .init(channelID: fairy, on: true)])
        lit.turnOffAfterMinutes = 10
        return [lit, AutomationDraft(triggerID: dusk, name: "Fairy Lights at Dusk", start: .time(time(15, 45)), steps: [.init(channelID: fairy, on: true)])]
            + (state == .stops ? [AutomationDraft(triggerID: stopped, name: "Table Lamp Off", start: .presence(sensorID: sensor, detected: false), steps: [.init(channelID: table, on: false)])] : [])
    }

    /// Split, with the main light too bright and waiting for the wrong level, and accents that are dimmer at dusk (F3.30).
    static var sharedDrafts: [AutomationDraft] {
        let start = AutomationDraft.Start.presence(sensorID: occupancy, detected: true)
        var main = AutomationDraft(triggerID: lights, name: StandardKind.darkLights.name(in: roomName), start: start, conditions: [.reading(sensorID: lux, above: false, value: 30)], steps: [.init(channelID: reading, on: true, level: 100)])
        var accent = AutomationDraft(triggerID: accents, name: StandardKind.secondaryLights.name(in: roomName), start: start, steps: [.init(channelID: shelf, on: true, level: 30)])
        var atDusk = AutomationDraft(triggerID: sunset, name: StandardKind.dusk.name(in: roomName), start: .sun(.sunset, offsetMinutes: 0), conditions: [.someoneHere(sensorID: occupancy)], steps: [.init(channelID: shelf, on: true, level: 20)])
        (main.sceneName, accent.sceneName, atDusk.sceneName) = (StandardKind.darkLights.sceneName(in: roomName), StandardKind.secondaryLights.sceneName(in: roomName), StandardKind.dusk.sceneName(in: roomName))
        return [main, accent, atDusk, AutomationDraft(triggerID: vacant, name: StandardKind.vacant.name(in: roomName), start: .presence(sensorID: occupancy, detected: false),
                                                      steps: [.init(channelID: reading, on: false), .init(channelID: shelf, on: false)])]
    }

    /// Brings the room to the state asked for, through the same code as the buttons.
    static func start(_ store: SampleHomeStore, suggestions: SuggestionStore, usage: UsageLibrary, context: ModelContext) async {
        guard let state, let room = store.room?.id else { return }
        let standard = StandardSetStore.shared
        standard.setUse(use, in: room)
        func read() -> StandardRoom? { StandardRoom.read(store, choices: standard.choices(in: room), bedtimes: usage.knownBedtimes, use: standard.uses[room], sun: sun, in: context) }
        // Sunset keeps its own scene, or Match the Template would wait for that row.
        if state.isShared, let plan = read()?.plan(.oneScene) { standard.dismiss(plan) }
        switch state {
        case .found, .hours, .stops, .fewDays, .silent: break
        case .open: standard.show(.lightsLeftOn, in: room)
        case .match, .matchShared: standard.show(.matchTemplate, in: room)
        case .start: standard.show(.darkLights, in: room)
        case .done, .matchDone, .started:
            guard let plan = read()?.plan(state == .done ? .lightsLeftOn : state == .started ? .darkLights : .matchTemplate) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        }
    }
}
#endif
