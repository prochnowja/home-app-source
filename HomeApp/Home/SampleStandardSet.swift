#if DEBUG
import Foundation
import SwiftData

/// `-sampleStandardSet <convert|lights|newDevices|done|failed|fans|fansDone>` with `-sampleHome -room "Living Room"`
/// (W2a, H19): the Living Room with an occupancy sensor and a home's usual mix of automations, all
/// made up. Nothing leaves the sample home.
enum SampleStandardSet {
    enum State: String, CaseIterable {
        /// Nothing done: three automations made in the Home app to convert.
        case convert
        /// Those converted: Turn On Lights and Turn Off Lights to set up.
        case lights
        /// Both set up, then a Desk Lamp and a Tower Fan turned up.
        case newDevices
        /// Turn Off Lights just set up, with its line and Undo.
        case done
        /// Turn Off Lights refused partway, with everything put back.
        case failed
        /// Both lights ones set up, and the Ceiling Fan left on in the evening (W3).
        case fans
        /// Turn Off Fans just set up, with its line and Undo.
        case fansDone
    }

    static let roomName = "Living Room"

    static var state: State? {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleStandardSet").flatMap(State.init)
    }

    static let sensor = "standard-occupancy", strip = "standard-strip", glow = "standard-glow", purifier = "standard-purifier", humidifier = "standard-humidifier"
    static let desk = "standard-desk", tower = "standard-tower"
    /// The ones made in the Home app.
    static let homeMade: Set<String> = ["standard-occupied", "standard-vacant", "standard-lamp"]

    /// The Living Room with what the mockup's room has.
    static func room(_ room: RoomSnapshot) -> RoomSnapshot {
        guard room.name == roomName, let lamp = room.lights.first?.channels.first?.id, let fan = room.air.first?.channels.first?.id else { return room }
        var room = room
        room.sensors.append(SensorReading(id: sensor, kind: .occupancy, value: 1, sensorName: "Presence Sensor", updated: .now))
        room.lights += [device(strip, "Light Strip", .light, level: 80), device(glow, "Humidifier Light", .light, level: 30)]
        room.air += [device(purifier, "Purifier", .purifier, level: 20),
                     device(humidifier, "Humidifier", .humidifier, level: nil, humidifier: HumidifierState(target: 50, current: 41))]
        let vocabulary = AutomationVocabulary(room: room)
        room.automations += drafts(lamp: lamp, fan: fan).map { SampleHomeStore.automation($0, enabled: true, in: vocabulary) }
        return room
    }

    static func device(_ id: String, _ name: String, _ kind: Device.Kind, level: Int?, humidifier: HumidifierState? = nil) -> Device {
        Device(id: id + "-device", name: name, kind: kind, reachable: true, unreachableSince: nil,
               channels: [Channel(id: id, name: name, isOn: kind != .light, level: level, purifier: kind == .purifier ? PurifierState() : nil, humidifier: humidifier)])
    }

    static func drafts(lamp: String, fan: String) -> [AutomationDraft] {
        func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
        func off(_ ids: String...) -> [AutomationDraft.Step] { ids.map { .init(channelID: $0, on: false) } }
        return [
            AutomationDraft(triggerID: "standard-occupied", name: "Room Occupied", start: .presence(sensorID: sensor, detected: true),
                            steps: [.init(channelID: lamp, on: true, level: 70), .init(channelID: strip, on: true, level: 40),
                                    .init(channelID: fan, on: true, level: 50), .init(channelID: purifier, on: true, level: 20)]),
            AutomationDraft(triggerID: "standard-vacant", name: "Room Vacant", start: .presence(sensorID: sensor, detected: false),
                            conditions: [.between(time(8, 30), time(20, 10))],
                            steps: off(lamp, strip, glow, fan, humidifier) + [.init(channelID: purifier, on: true, level: 60)]),
            AutomationDraft(triggerID: "standard-lamp", name: "Floor Lamp Off When Empty", start: .presence(sensorID: sensor, detected: false),
                            conditions: [.between(time(6), time(20, 38))], steps: off(lamp, glow)),
            AutomationDraft(triggerID: "standard-evening", name: "Evening", start: .time(time(20, 10)),
                            steps: [.init(channelID: lamp, on: true, level: 65), .init(channelID: strip, on: true, level: 65), .init(channelID: purifier, on: true, level: 20)]),
            AutomationDraft(triggerID: "standard-everything", name: "Everything Off", start: .power(channelID: lamp, on: false),
                            conditions: [.between(time(18), time(23, 59))], steps: off(strip, glow, fan)),
        ]
    }

    /// Brings the room to the state asked for, through the same code as the buttons.
    static func start(_ store: SampleHomeStore, suggestions: SuggestionStore, usage: UsageLibrary, context: ModelContext) async {
        guard let state, let room = store.room?.id else { return }
        let standard = StandardSetStore.shared
        func read() -> StandardRoom? { StandardRoom.read(store, choices: standard.choices(in: room), bedtimes: usage.knownBedtimes, in: context) }
        func make(_ row: StandardRow) async {
            guard let plan = read()?.plan(row) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        }
        store.homeMade = state == .convert ? homeMade : []
        standard.revision += 1
        switch state {
        case .convert, .lights: break
        case .newDevices:
            await make(.lightsOff)
            await make(.lightsOn)
            standard.finishPlain(in: room)
            standard.change(room) { choices in
                choices.known = store.room.map(StandardRoom.deviceIDs)
                choices.knownSince = .distantPast
            }
            store.add(lights: [device(desk, "Desk Lamp", .light, level: 55)], air: [device(tower, "Tower Fan", .fan, level: 40)])
        case .done: await make(.lightsOff)
        case .failed:
            // The new one saves, and the first old one doesn't.
            store.refusesAfter = 1
            await make(.lightsOff)
        case .fans, .fansDone:
            await make(.lightsOff)
            await make(.lightsOn)
            standard.finishPlain(in: room)
            guard let fan = store.room?.air.first?.channels.first?.id else { return }
            standard.keepFans([fan: fanUse], of: [fan], in: room)
            if state == .fansDone { await make(.fansOff) }
        }
    }

    /// As if a run had found it: left on four evenings after Room Vacant's hours, and one short trip.
    static var fanUse: FanUse {
        func time(_ hour: Int, _ minute: Int, day: Int, minutes: Int) -> FanUse.Time { .init(second: (hour * 60 + minute) * 60, weekday: day, seconds: minutes * 60) }
        return FanUse(recorded: 6 * 86_400, times: [time(20, 20, day: 2, minutes: 50), time(20, 35, day: 3, minutes: 40), time(21, 5, day: 5, minutes: 45),
                                                    time(20, 15, day: 6, minutes: 45), time(20, 50, day: 7, minutes: 4)])
    }
}
#endif
