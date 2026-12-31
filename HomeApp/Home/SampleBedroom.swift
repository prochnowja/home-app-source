#if DEBUG
import Foundation
import SwiftData

/// `-sampleBedroom <state>` with `-sampleHome -room Bedroom` (F3a, T15): the mockup's bedroom, all made
/// up, with its bedtime scene tagged. `-sampleBedroomSun <winter|summer|none>` sets the sun's times.
/// Nothing leaves the sample home.
enum SampleBedroom {
    enum State: String, CaseIterable {
        /// As found: a mixed Occupied and two for the empty room, their actions already in scenes.
        case found
        /// That, with one row open.
        case goodMorning, lights, vacant
        /// The Purifier isn't set as someone comes in yet, and that row is open.
        case purifier
        /// Room Vacant was made in the Home app, and its move is open.
        case move
        /// Every row added.
        case setUp
        /// No light sensor, and Turn On Lights When Dark is open.
        case noLightSensor
        /// A Good Morning scene that's run by hand at about 7:40 AM (F3b): that, with Start the Day
        /// open, and with Run at a Set Time… tapped.
        case byHand, startDay, setTime
        /// Three that start in other ways: a light turning off and a remote's button, each in its
        /// device's popover (F3c, N7), and nothing this app can see, at the end. With it one that a remote in
        /// another room starts, and a scene to run by hand (F3.29, T16, T17).
        case otherStarts
        /// Its sensor reports motion too, and Dim Lights starts from that at or below 12 lux, with the
        /// Light Strip's move to it open (F3c, N10 to N12).
        case motion
        /// Room Occupied has a condition this app can't read (N13).
        case unread
        /// One Vacant, which sets the Purifier to 60%, with Set the Purifier to Auto open (N15).
        case purifierAuto
        /// That, with a child lock it keeps (F3d, P1).
        case childLock
        /// That, with a start this app can't see, so a line says why there's no row (F3d, P3).
        case whyNotAuto
        /// Room Occupied turns the Humidifier on by day, with Run the Humidifier Only at Night open (F3d, P4).
        case nightHumidifier
        /// The bedtime scene has no time, and its usual one is offered (N5, N6); or none is chosen.
        case noTime, noScene
        /// The lights have an automation of their own and the air another (F3f): Add Break open over the
        /// rail; a Nap that's on; and one that's stopped.
        case addBreak, breakOn, breakStopped
        /// The same as `addBreak`, with New Automation open for an automation (F3.29, T9).
        case newAutomation
        /// The Nap as it was before a break made two automations, with Use Two Automations in its popover (F3i).
        case breakOld
        /// That, with a door sensor and Keep Lights Off When the Door Is Shut open; and one that waits,
        /// its lights still beside the Purifier.
        case doorShut, doorWaits
        /// The lights' own one still says after sunset, beside a Nap and the door, with its light level row
        /// open (F3h).
        case afterSunset
        /// The Floor Lamp comes on only with Bedtime, so it's found as a night light, with the vacant row that
        /// turns it off in the morning open (F3k, L2, L4).
        case nightLight
        /// Split Main and Accent Lights open, by itself and beside a Nap (F3k, L8, L10).
        case split, splitBreak
        /// The same lights with a TV in Apple Home: Go by the TV open, the split closed beside it; and added (F3.21, B1).
        case tv, tvDone
        /// Its main and accent lights have an automation each, with Turn On Accent Lights at Dusk open, and added (F3m).
        case dusk, duskDone
        /// Split already, with levels, a light limit, a fan and a missing light that differ, and Match the Template
        /// open; and added (F3.28, B7).
        case match, matchDone
        /// The same with both ending at 10 PM, after the 8 PM bedtime (F3.28, B18).
        case pastBedtime
        /// Two automations turn its lights on, one of them a fan too, with Split Main and Accent Lights open (F3.28, B2).
        case combine
        /// Its Vacant does everything, in a scene of this app: Run Vacant at 6:30 AM waiting, open, open in a room with
        /// a door sensor, and added there (F3.36).
        case vacantStart, vacantStartOpen, vacantStartDoor, vacantStartDone
        /// A Vacant that turns its lights off with the door shut too: Keep Lights On When the Door Is Shut waiting, open
        /// with what was recorded, open with nothing recorded, and Vacant with 7 days before and since (F3.37).
        case vacantDoor, vacantDoorOpen, vacantDoorUnrecorded, vacantDoorSince

        /// Nonisolated: the sample usage asks from the background.
        nonisolated static let withMorning: Set<String> = ["byHand", "startDay", "setTime", "nightLight"]
    }

    nonisolated static var hasMorning: Bool {
        ProcessInfo.processInfo.arguments.contains("-sampleHome") && UserDefaults.standard.string(forKey: "sampleBedroom").map(State.withMorning.contains) == true
    }

    static var state: State? {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleBedroom").flatMap(State.init)
    }

    static var sun: BedroomDay.Sun? {
        func time(_ hour: Int, _ minute: Int) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
        return switch UserDefaults.standard.string(forKey: "sampleBedroomSun") {
        case "summer": .init(rise: time(5, 52), set: time(20, 41))
        case "none": nil
        default: .init(rise: time(7, 12), set: time(17, 4))
        }
    }

    static let sensor = "bedroom-occupancy", lux = "bedroom-lux", lamp = "bedroom-lamp", strip = "bedroom-strip", ceiling = "bedroom-ceiling", glow = "bedroom-glow", morning = "bedroom-morning"
    static let dim = "bedroom-dim", motion = "bedroom-motion", accessory = "bedroom-presence-sensor"
    static let fan = "bedroom-fan", purifier = "bedroom-purifier", humidifier = "bedroom-humidifier", scene = "bedroom-bedtime"
    static let occupied = "bedroom-occupied", vacant = "bedroom-vacant", lampOff = "bedroom-lamp-off", night = "bedroom-night"

    static func room(lightSensor: Bool = true, setsPurifier: Bool = true) -> RoomSnapshot {
        var room = SampleHomeStore.bedroom()
        func light(_ id: String, _ name: String, _ level: Int, on: Bool = true) -> Device {
            Device(id: id + "-device", name: name, kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: id, name: name, isOn: on, level: level)])
        }
        room.sensors = [SensorReading(id: sensor, kind: .occupancy, value: 1, sensorName: "Presence Sensor", updated: .now),
                        SensorReading(id: "bedroom-temperature", kind: .temperature, value: 21, sensorName: "Presence Sensor", updated: .now)]
            + (lightSensor ? [SensorReading(id: lux, kind: .lightLevel, value: 140, sensorName: "Presence Sensor", updated: .now)] : [])
        room.lights = [light(lamp, "Floor Lamp", 50), light(strip, "Light Strip", 50), light(ceiling, "Ceiling Light", 80, on: false), light(glow, "Humidifier Light", 20)]
        // The Humidifier's own, not one that lights the room (F42).
        room.lights[3].channels[0].hardware = .anothersOwn
        room.air = [
            Device(id: fan + "-device", name: "Ceiling Fan", kind: .fan, reachable: true, unreachableSince: nil, channels: [Channel(id: fan, name: "Ceiling Fan", isOn: false, level: 25)]),
            Device(id: purifier + "-device", name: "Purifier", kind: .purifier, reachable: true, unreachableSince: nil,
                   channels: [Channel(id: purifier, name: "Purifier", isOn: true, level: 20, purifier: PurifierState(mode: .manual))]),
            Device(id: humidifier + "-device", name: "Humidifier", kind: .humidifier, reachable: true, unreachableSince: nil,
                   channels: [Channel(id: humidifier, name: "Humidifier", isOn: false, level: nil, humidifier: HumidifierState(target: 45, current: 41))]),
        ]
        (room.media, room.fixtures, room.lightGroups, room.buttons, room.automationScenes) = ([], [], [], [], [])
        room.scenes = [RoomScene(id: scene, name: "Bedtime", kind: .sleep, lastRun: .now.addingTimeInterval(-20 * 3600))]
        room.homeScenes = room.scenes
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = drafts.map { draft in
            var draft = draft
            if !setsPurifier, draft.triggerID == occupied { draft.steps.removeAll { $0.channelID == purifier } }
            return SampleHomeStore.automation(draft, enabled: true, in: vocabulary)
        }
        return room
    }

    static let reading = "bedroom-reading", livingRemote = "living-remote-press"

    /// Another room, with a one-button remote that starts something here (F3.29, T18).
    static var livingRoom: RoomSnapshot {
        RoomSnapshot(id: "living-room", name: "Living Room", sensors: [], scenes: [], lights: [], air: [], media: [],
                     fixtures: [RoomFixture(id: "living-remote", name: "Living Room Remote", kind: .button, reachable: true, buttonCount: 1)],
                     buttons: [RoomButton(id: livingRemote, name: "Living Room Remote", accessoryID: "living-remote", serviceID: "living-remote-service")])
    }

    static let bedtimeSteps: [AutomationDraft.Step] = [lamp, strip, ceiling].map { .init(channelID: $0, on: true, level: 65) }
        + [.init(channelID: purifier, on: true, level: 20, mode: .manual), .init(channelID: fan, on: true, level: 25), .init(channelID: humidifier, on: true)]

    static var drafts: [AutomationDraft] {
        func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
        func off(_ ids: String...) -> [AutomationDraft.Step] { ids.map { .init(channelID: $0, on: false) } }
        let day = AutomationDraft.Condition.between(time(6, 30), time(20))
        var bedtime = AutomationDraft(triggerID: night, name: "Bedtime", start: .time(time(20)), steps: bedtimeSteps)
        bedtime.lockedScene = "Bedtime"
        return [
            AutomationDraft(triggerID: occupied, name: "Room Occupied", start: .presence(sensorID: sensor, detected: true), conditions: [day],
                            steps: [.init(channelID: lamp, on: true, level: 50), .init(channelID: strip, on: true, level: 50), .init(channelID: purifier, on: true, level: 20, mode: .manual)]),
            AutomationDraft(triggerID: vacant, name: "Room Vacant", start: .presence(sensorID: sensor, detected: false), conditions: [day],
                            steps: off(strip, ceiling, fan) + [.init(channelID: purifier, on: true, level: 60, mode: .manual)]),
            AutomationDraft(triggerID: lampOff, name: "Floor Lamp Off When Empty", start: .presence(sensorID: sensor, detected: false),
                            conditions: [.between(time(6), time(20, 38))], steps: off(lamp, glow)),
            bedtime,
        ]
    }

    /// A sensor that reports motion as well, or another one that does.
    static func addMotion(to room: inout RoomSnapshot, sameAccessory: Bool = true) {
        for index in room.sensors.indices { room.sensors[index].accessoryID = accessory }
        room.sensors.append(SensorReading(id: motion, kind: .motion, value: 0, sensorName: "Presence Sensor", updated: .now, accessoryID: sameAccessory ? accessory : "bedroom-other-sensor"))
    }

    /// The one that turns the Floor Lamp on when it's dark, as another app made it.
    static let dimLights = AutomationDraft(triggerID: dim, name: "Dim Lights", start: .presence(sensorID: motion, detected: true),
                                           conditions: [.between(TimeOfDay(hour: 9, minute: 0), TimeOfDay(hour: 20, minute: 0)), .reading(sensorID: lux, above: false, value: 12, orEqual: true)], steps: [.init(channelID: lamp, on: true, level: 30)])

    /// The Ceiling Light is the main one, beside the two that have color (F3k, L8).
    static func withMainLight(_ room: inout RoomSnapshot) {
        for index in room.lights.indices where [lamp, strip].contains(room.lights[index].channels[0].id) {
            room.lights[index].channels[0].color = LightColor(supportsColor: true, whiteRange: 2200...6500, mode: .white)
        }
        change(&room) { drafts in
            for index in drafts.indices where drafts[index].triggerID == lights { drafts[index].steps.append(.init(channelID: ceiling, on: true, level: 80)) }
        }
    }

    /// Then the two with color in an automation of their own, at any light level (F3k, L9).
    static func splitAccents(_ room: inout RoomSnapshot) {
        let name = StandardKind.secondaryLights.name(in: room.name), scene = StandardKind.secondaryLights.sceneName(in: room.name)
        change(&room) { drafts in
            guard let index = drafts.firstIndex(where: { $0.triggerID == lights }) else { return }
            var accent = drafts[index]
            (accent.triggerID, accent.name, accent.sceneName) = (accents, name, scene)
            accent.conditions.removeAll(where: StandardRoom.isLight)
            accent.steps.removeAll { $0.channelID == ceiling }
            drafts[index].steps.removeAll { $0.channelID != ceiling }
            // As the template has it (F3.28), so only the state's own row is open.
            for step in drafts[index].steps.indices { drafts[index].steps[step].level = BedroomTemplate.mainLevel }
            drafts.append(accent)
        }
    }

    /// Only Bedtime turns the Floor Lamp on, and nothing turns it off (F3k, L2, L4).
    static func withNightLight(_ room: inout RoomSnapshot) {
        change(&room) { drafts in
            for index in drafts.indices where [lights, vacant].contains(drafts[index].triggerID) { drafts[index].steps.removeAll { $0.channelID == lamp } }
            for index in drafts.indices where drafts[index].triggerID == lights { drafts[index].steps.append(.init(channelID: ceiling, on: true, level: 80)) }
            for index in drafts.indices where drafts[index].triggerID == vacant { drafts[index].steps.append(.init(channelID: humidifier, on: false)) }
        }
    }

    /// A light the room's own two leave out, one only turned "on", one dimmer, another limit, and a fan (F3.28).
    static func differ(_ room: inout RoomSnapshot) {
        addCloset(&room)
        change(&room) { drafts in
            for index in drafts.indices where drafts[index].triggerID == lights {
                drafts[index].conditions = drafts[index].conditions.map { if case .reading = $0 { .reading(sensorID: lux, above: false, value: 12) } else { $0 } }
                drafts[index].steps = [.init(channelID: ceiling, on: true), .init(channelID: fan, on: true, level: 25)]
            }
            for index in drafts.indices where drafts[index].triggerID == accents {
                for step in drafts[index].steps.indices where drafts[index].steps[step].channelID == strip { drafts[index].steps[step].level = 30 }
            }
        }
    }

    /// Its main and accent lights' automations end at 10 PM (F3.28, B18).
    static func endLate(_ room: inout RoomSnapshot) {
        change(&room) { drafts in
            for index in drafts.indices where [lights, accents].contains(drafts[index].triggerID) {
                drafts[index].conditions = drafts[index].conditions.map { if case .between(let from, _) = $0 { .between(from, TimeOfDay(hour: 22, minute: 0)) } else { $0 } }
            }
        }
    }

    /// The lights in two automations, at different limits (F3.28).
    static func inTwo(_ room: inout RoomSnapshot) {
        change(&room) { drafts in
            guard let index = drafts.firstIndex(where: { $0.triggerID == lights }) else { return }
            var other = drafts[index]
            (other.triggerID, other.name, other.sceneName) = (evening, "Evening Lights", nil)
            other.conditions = other.conditions.map { if case .reading = $0 { .reading(sensorID: lux, above: false, value: 30) } else { $0 } }
            other.steps = [.init(channelID: ceiling, on: true, level: 80), .init(channelID: strip, on: true, level: 70)]
            drafts[index].steps = [.init(channelID: lamp, on: true, level: 40), .init(channelID: fan, on: true, level: 25)]
            drafts.append(other)
        }
    }

    /// One more plain light, on or off only.
    static func addCloset(_ room: inout RoomSnapshot) {
        room.lights.append(Device(id: closet + "-device", name: "Closet Light", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: closet, name: "Closet Light", isOn: false, level: nil)]))
        change(&room) { drafts in
            for index in drafts.indices where drafts[index].triggerID == vacant { drafts[index].steps.append(.init(channelID: closet, on: false)) }
        }
    }

    private static func change(_ room: inout RoomSnapshot, _ change: (inout [AutomationDraft]) -> Void) {
        var drafts = room.automations.compactMap(\.draft)
        change(&drafts)
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = drafts.map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
    }

    nonisolated static let lights = "bedroom-lights", accents = "bedroom-accents", door = "bedroom-door", closet = "bedroom-closet", evening = "bedroom-evening"
    static let nap = StandardBreak(label: "Nap", from: TimeOfDay(hour: 12, minute: 30), to: TimeOfDay(hour: 15, minute: 0), stops: [lights])

    /// The room after its rows are added: Lights, Air and Everything, each by itself (F3f).
    static func split(_ room: inout RoomSnapshot, nap isOn: Bool = false) {
        let name = room.name, day = AutomationDraft.Condition.between(TimeOfDay(hour: 6, minute: 30), TimeOfDay(hour: 20, minute: 0))
        change(&room) { drafts in
            drafts.removeAll { $0.triggerID == lampOff }
            for index in drafts.indices {
                if drafts[index].triggerID == occupied {
                    drafts[index].name = StandardKind.occupied.name(in: name)
                    drafts[index].steps.removeAll { $0.channelID != purifier }
                }
                if drafts[index].triggerID == vacant {
                    drafts[index].name = StandardKind.vacant.name(in: name)
                    drafts[index].steps = [lamp, strip, ceiling, glow, fan].map { .init(channelID: $0, on: false) } + [.init(channelID: purifier, on: true, mode: .auto)]
                }
            }
            drafts.append(AutomationDraft(triggerID: lights, name: StandardKind.darkLights.name(in: name), start: .presence(sensorID: sensor, detected: true),
                                          conditions: [day, .reading(sensorID: lux, above: false, value: 20)] + (isOn ? [self.nap.condition] : []),
                                          steps: [.init(channelID: lamp, on: true, level: 50), .init(channelID: strip, on: true, level: 50)]))
        }
    }

    /// The lights as the first Turn On Lights row made them, only while the door is open (F3h).
    static func waitForSunset(_ drafts: inout [AutomationDraft]) {
        for index in drafts.indices where drafts[index].triggerID == lights {
            drafts[index].name = StandardKind.lightsOn.name(in: "Bedroom")
            drafts[index].conditions = drafts[index].conditions.map { if case .reading = $0 { .dark(true) } else { $0 } } + [.contact(sensorID: door, open: true)]
        }
    }

    static let television = RoomTelevision(id: "bedroom-tv", name: "Example TV", reachable: true)

    static func addDoor(_ room: inout RoomSnapshot) {
        room.fixtures.append(RoomFixture(id: door, name: "Bedroom Door", kind: .contact, reachable: true, state: 1, since: .now.addingTimeInterval(-3600)))
    }

    static func store(_ access: HomeAccess) -> SampleHomeStore {
        var room = room(lightSensor: state != .noLightSensor, setsPurifier: state != .purifier)
        switch state {
        case .motion:
            addMotion(to: &room)
            change(&room) { drafts in
                for index in drafts.indices where drafts[index].triggerID == occupied { drafts[index].steps.removeAll { $0.channelID == lamp } }
                drafts.append(dimLights)
            }
        case .unread:
            change(&room) { drafts in
                for index in drafts.indices where drafts[index].triggerID == occupied { drafts[index].conditions.append(.setInHome(index: 0, fingerprint: "sample")) }
            }
        case .purifierAuto, .childLock, .whyNotAuto, .nightHumidifier:
            change(&room) { drafts in
                drafts.removeAll { $0.triggerID == lampOff }
                for index in drafts.indices where drafts[index].triggerID == vacant {
                    drafts[index].steps += [lamp, glow, humidifier].map { .init(channelID: $0, on: false) }
                    if state == .childLock {
                        for step in drafts[index].steps.indices where drafts[index].steps[step].channelID == purifier { drafts[index].steps[step].other = "Lock Physical Controls 1" }
                    }
                    if state == .whyNotAuto {
                        drafts[index].start = .unknown(AutomationMapping.unseenStart)
                        drafts[index].unsupported = [String(localized: "what starts it")]
                    }
                }
                if state == .nightHumidifier {
                    for index in drafts.indices where drafts[index].triggerID == occupied { drafts[index].steps.append(.init(channelID: humidifier, on: true)) }
                }
            }
        case .noTime, .noScene: change(&room) { $0.removeAll { $0.triggerID == night } }
        case .addBreak, .newAutomation, .breakOn, .breakOld, .breakStopped, .doorShut:
            split(&room, nap: state == .breakOn || state == .breakOld)
            if state == .breakOn, let index = room.automations.firstIndex(where: { $0.id == lights }) { room.automations[index].form = BreakForm(labels: [nap.id: nap.label]) }
            if state == .doorShut { addDoor(&room) }
        case .doorWaits: addDoor(&room)
        case .nightLight:
            split(&room)
            withNightLight(&room)
        case .split, .splitBreak, .tv, .tvDone:
            split(&room, nap: state == .splitBreak)
            withMainLight(&room)
            if state == .tv || state == .tvDone { room.televisions = [television] }
            if state == .splitBreak, let index = room.automations.firstIndex(where: { $0.id == lights }) { room.automations[index].form = BreakForm(labels: [nap.id: nap.label]) }
        case .dusk, .duskDone:
            split(&room)
            withMainLight(&room)
            splitAccents(&room)
        case .match, .matchDone, .pastBedtime:
            split(&room)
            withMainLight(&room)
            splitAccents(&room)
            differ(&room)
            if state == .pastBedtime { endLate(&room) }
        case .combine:
            split(&room)
            withMainLight(&room)
            inTwo(&room)
        case .vacantStart, .vacantStartOpen, .vacantStartDoor, .vacantStartDone:
            split(&room)
            change(&room) { drafts in
                for index in drafts.indices where drafts[index].triggerID == vacant {
                    drafts[index].sceneName = StandardKind.vacant.sceneName(in: "Bedroom")
                    drafts[index].steps.append(.init(channelID: humidifier, on: false))
                }
            }
            if state == .vacantStartDoor || state == .vacantStartDone { addDoor(&room) }
        case .vacantDoor, .vacantDoorOpen, .vacantDoorUnrecorded, .vacantDoorSince:
            split(&room)
            addDoor(&room)
            change(&room) { drafts in
                for index in drafts.indices where drafts[index].triggerID == vacant {
                    drafts[index].steps.append(.init(channelID: humidifier, on: false))
                    if state == .vacantDoorSince { drafts[index].conditions.append(.contact(sensorID: door, open: true)) }
                }
            }
        case .afterSunset:
            split(&room, nap: true)
            addDoor(&room)
            change(&room, waitForSunset)
        default: break
        }
        if hasMorning {
            room.scenes.insert(RoomScene(id: morning, name: "Good Morning", kind: .wakeUp, lastRun: .now.addingTimeInterval(-8 * 3600)), at: 0)
            room.homeScenes = room.scenes
        }
        if state == .otherStarts {
            let whole = SampleHomeStore.bedroom()
            room.fixtures = whole.fixtures.filter { $0.id == SampleHomeStore.bedroomRemoteID }
            room.buttons = whole.buttons.filter { $0.accessoryID == SampleHomeStore.bedroomRemoteID }
            let vocabulary = AutomationVocabulary(room: room)
            // As this room reads it: only the whole home knows the remote.
            var remote = AutomationDraft(triggerID: "bedroom-remote-start", name: "Remote Double Press", start: .unknown(AutomationMapping.unreadableStart), steps: [.init(channelID: purifier, on: true, mode: .auto)])
            remote.unsupported = [String(localized: "a start set in Home")]
            var unseen = AutomationDraft(triggerID: "bedroom-unseen", name: "Old Routine", start: .unknown(AutomationMapping.unseenStart), steps: [.init(channelID: ceiling, on: false)])
            unseen.unsupported = [String(localized: "what starts it")]
            room.automations += [AutomationDraft(triggerID: "bedroom-lamp-start", name: "Morning Lamp", start: .power(channelID: lamp, on: false),
                                                 conditions: [.between(TimeOfDay(hour: 5, minute: 0), TimeOfDay(hour: 9, minute: 0))], steps: [.init(channelID: strip, on: true, level: 40)]),
                                 AutomationDraft(triggerID: "bedroom-button-start", name: "Remote Fan", start: .button(buttonID: room.buttons.first?.id ?? "", press: .single),
                                                 steps: [.init(channelID: fan, on: true, level: 50)]),
                                 remote, unseen].map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
            room.scenes.append(RoomScene(id: reading, name: "Reading", kind: .other, lastRun: .now.addingTimeInterval(-50 * 3600)))
            room.homeScenes = room.scenes
        }
        let store = SampleHomeStore(access: access, room: room)
        store.sceneSteps = [scene: bedtimeSteps, morning: [.init(channelID: state == .nightLight ? ceiling : lamp, on: true, level: 40), .init(channelID: humidifier, on: false)]]
        if state == .otherStarts {
            store.sceneSteps?[reading] = [.init(channelID: lamp, on: true, level: 60)]
            store.otherRooms = [livingRoom]
            store.startsElsewhere = ["bedroom-remote-start": .button(buttonID: livingRemote, press: .double)]
        }
        if state == .move { store.homeMade = [vacant] }
        return store
    }

    /// What was recorded for Keep Lights On When the Door Is Shut (F3.37), made up. Nil in the other states.
    static var use: RoomDayUse? {
        guard let state, [.vacantDoor, .vacantDoorOpen, .vacantDoorUnrecorded, .vacantDoorSince].contains(state) else { return nil }
        var shut = ShutDoorUse(), use = RoomDayUse()
        if state == .vacantDoorUnrecorded { shut.missing = .door } else {
            let days = UsageDate.last(29, endingWith: .now, calendar: .current).dropLast().map(\.range)
            shut.days = days
            shut.week = (days.suffix(7).first?.lowerBound ?? 0)..<(days.last?.upperBound ?? 0)
            /// So many full days ago, at this time.
            func at(_ ago: Int, _ hour: Int, _ minute: Int) -> Int { days[days.count - ago].lowerBound + (hour * 60 + minute) * 60 }
            if state == .vacantDoorSince {
                shut.changed = days[days.count - 8]
                shut.outs = [(14, 9, 40, 4), (12, 16, 5, 2), (11, 13, 20, 7), (10, 17, 45, 3), (9, 15, 10, 5)].map { .init(at: at($0.0, $0.1, $0.2), after: $0.3 * 60) }
                shut.left = [at(3, 14, 30)]
            } else {
                shut.outs = [(6, 10, 15, 4), (5, 15, 50, 2), (3, 13, 35, 3), (2, 16, 10, 2), (1, 17, 20, 6)].map { .init(at: at($0.0, $0.1, $0.2), after: $0.3 * 60) }
                shut.left = [at(4, 11, 5)]
            }
        }
        use.shutDoor = shut
        return use
    }

    /// Brings the room to the state asked for, through the same code as the buttons.
    static func start(_ store: SampleHomeStore, suggestions: SuggestionStore, usage: UsageLibrary, context: ModelContext) async {
        guard let state, let room = store.room?.id else { return }
        let standard = StandardSetStore.shared
        func read() -> StandardRoom? { StandardRoom.read(store, choices: standard.choices(in: room), bedtimes: usage.knownBedtimes, use: state == .duskDone ? RoomDayUse() : nil, sun: sun, in: context) }
        switch state {
        case .found, .byHand, .otherStarts, .unread, .noTime, .noScene, .whyNotAuto, .addBreak, .newAutomation, .vacantStart, .vacantDoor, .vacantDoorSince: break
        case .vacantDoorOpen, .vacantDoorUnrecorded: standard.show(.vacantDoor, in: room)
        case .vacantStartOpen, .vacantStartDoor: standard.show(.vacantAtStart, in: room)
        case .vacantStartDone:
            guard let plan = read()?.plan(.vacantAtStart) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        case .breakOn, .breakOld: standard.change(room) { $0.breaks = [nap] }
        case .afterSunset:
            standard.change(room) { $0.breaks = [nap] }
            standard.show(.lightLevel, in: room)
        case .breakStopped: standard.change(room) { ($0.breaks, $0.stoppedBreaks) = ([nap], [nap.id]) }
        case .nightLight: standard.show(.oneVacant, in: room)
        case .split: standard.show(.splitLights, in: room)
        case .splitBreak:
            standard.change(room) { $0.breaks = [nap] }
            standard.show(.splitLights, in: room)
        case .tv: standard.show(.goByTV, in: room)
        case .tvDone:
            guard let plan = read()?.plan(.goByTV) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        case .dusk: standard.show(.dusk, in: room)
        case .duskDone:
            guard let plan = read()?.plan(.dusk) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        case .match, .pastBedtime: standard.show(.matchTemplate, in: room)
        case .matchDone:
            guard let plan = read()?.plan(.matchTemplate) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        case .combine: standard.show(.splitLights, in: room)
        case .doorShut, .doorWaits: standard.show(.doorShut, in: room)
        case .motion: standard.show(.moveLights(dim), in: room)
        case .purifierAuto, .childLock: standard.show(.purifierAuto, in: room)
        case .nightHumidifier: standard.show(.nightHumidifier, in: room)
        case .startDay:
            // Its row needs the usual time, which its room's list reads as well.
            if let snapshot = store.room { await standard.readMorning(of: snapshot, in: store.homeAutomations(), usage: usage) }
            standard.show(.startDay, in: room)
        case .setTime: standard.askGoodMorning(morning, in: room)
        case .goodMorning: standard.show(.goodMorning, in: room)
        case .lights, .noLightSensor: standard.show(.darkLights, in: room)
        case .purifier: standard.show(.quietPurifier, in: room)
        case .vacant: standard.show(.oneVacant, in: room)
        case .move: standard.show(.convert(vacant), in: room)
        case .setUp:
            for row in [StandardRow.goodMorning, .darkLights, .quietPurifier, .oneVacant] {
                guard let plan = read()?.plan(row) else { continue }
                await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
            }
            standard.finishPlain(in: room)
        }
    }
}
#endif
