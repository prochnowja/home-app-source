import Foundation

// F46 - Sensors That Never Detect Anyone: a room's occupancy sensor can be in Apple Home and never detect
// anyone, as a thermostat's may. Nothing it starts would run, so those rows aren't offered. Pure.

nonisolated extension StandardRoom {
    /// None of the room's occupancy sensors, or motion sensors where it only has those, detected anyone in all that's recorded. Not before enough is.
    var isSilent: Bool { use?.silentDays != nil }

    /// Whether a row does something in such a room: only one that starts at a time or with the sun.
    func canRun(_ plan: StandardPlan) -> Bool {
        guard isSilent else { return true }
        return switch plan.row {
        case .goodMorning, .closeShade, .oneScene, .sceneTime, .lockUp, .lockTime, .dayBreak: true
        // Moving its actions is only worth it where something else starts it.
        case .convert(let id): home.automations.first { $0.id == id }.map { $0.allStarts.allSatisfy { isOccupied($0) == nil } } ?? true
        // Another sensor can turn its lights on, such as one that only senses motion.
        case .nightLights: plan.changes.contains { change in home.automations.first { $0.id == change.id }?.allStarts.contains { isOccupied($0) == nil } == true }
        case .lightsOff, .lightsOn, .add, .fansOff, .fansLonger, .fansBedtime, .darkLights, .quietPurifier, .oneVacant, .startDay, .moveLights, .purifierAuto,
             .nightHumidifier, .doorShut, .vacantDoor, .lightLevel, .moveAccents, .goByTV, .matchHours, .dusk, .splitLights, .matchTemplate, .lightsLeftOn, .vacantAtStart: false
        case .types(let part): part == .bedtime || isOutside
        }
    }

    /// What the top of its Automations says instead. Nil once it was dismissed; the rows stay away.
    var silentNotice: String? {
        guard let days = use?.silentDays, !choices.dismissedSilence else { return nil }
        var names: [String] = []
        for sensor in room.sensors where (isMotionRoom ? sensor.kind == .motion && !sensor.isCameras : sensor.kind == .occupancy) && !names.contains(sensor.sensorName) { names.append(sensor.sensorName) }
        guard let name = names.first else { return nil }
        if isMotionRoom {
            return names.count == 1
                ? String(localized: "\(name) hasn’t detected any motion in \(days) days of recording. Automations that start when there’s motion won’t run.")
                : String(localized: "The motion sensors haven’t detected any motion in \(days) days of recording. Automations that start when there’s motion won’t run.")
        }
        return names.count == 1
            ? String(localized: "\(name) hasn’t detected anyone in \(days) days of recording. Automations that start when someone comes in or the room empties won’t run.")
            : String(localized: "The occupancy sensors haven’t detected anyone in \(days) days of recording. Automations that start when someone comes in or the room empties won’t run.")
    }
}
