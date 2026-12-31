import Foundation
import SwiftData

/// Reading and changing a room's saved lights (B5–B7). One `RoomLights` per room, made the first
/// time something is saved.
enum RoomLightsEditing {
    static func find(_ roomID: String, in all: [RoomLights]) -> RoomLights? {
        all.first { $0.roomID == roomID }
    }

    static func state(of roomLights: RoomLights?) -> SavedState {
        guard let roomLights else { return SavedState() }
        let entries = Dictionary(roomLights.lights.map { ($0.channelID, SavedState.Entry(isOn: $0.isOn, brightness: $0.brightness)) },
                                 uniquingKeysWith: { first, _ in first })
        return SavedState(entries: entries, excludedLightIDs: Set(roomLights.excludedLightIDs),
                          includedLightIDs: Set(roomLights.includedLightIDs))
    }

    /// "Save Current Lights as Room Lights": every light's channels as they are now, replacing
    /// what was saved. Which lights count (B7) is kept.
    static func saveCurrent(_ lights: [Device], roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        for old in roomLights.lights { context.delete(old) }
        roomLights.lights = lights.flatMap(\.channels).map { SavedLight(channelID: $0.id, isOn: $0.isOn, brightness: $0.level) }
        roomLights.savedAt = .now
    }

    /// "Use This as Its Room Level": only this light's channels, as they are now.
    static func useAsRoomLevel(_ light: Device, roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        for channel in light.channels {
            if let saved = roomLights.lights.first(where: { $0.channelID == channel.id }) {
                saved.isOn = channel.isOn
                saved.brightness = channel.level
            } else {
                roomLights.lights.append(SavedLight(channelID: channel.id, isOn: channel.isOn, brightness: channel.level))
            }
        }
        roomLights.savedAt = .now
    }

    /// The long-press menu's check (B7). A light counted by default is left out by adding it to
    /// `excludedLightIDs`; any other is added through `includedLightIDs`. A choice item 1 stored
    /// for a whole accessory moves onto the rows it now shows as (each in `lights`, the room's
    /// light rows) and onto every channel row of that accessory, hidden or shown as a fan too
    /// (from `accessories`, the room's light accessories; C6), so changing one row leaves the
    /// others as they were, and a hidden channel doesn't quietly become included later.
    static func setIncluded(_ light: Device, _ included: Bool, among lights: [Device] = [], accessories: [Device] = [],
                            roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        let stored = Set(light.sourceAccessoryIDs).filter {
            roomLights.excludedLightIDs.contains($0) || roomLights.includedLightIDs.contains($0)
        }
        if !stored.isEmpty {
            let before = state(of: roomLights)
            var seen: Set<String> = [light.id]
            let others = (lights + RoomArrangement.channelRows(accessories))
                .filter { !stored.isDisjoint(with: $0.sourceAccessoryIDs) && seen.insert($0.id).inserted }
                .map { ($0, RoomLightsLogic.isIncluded($0, before)) }
            roomLights.excludedLightIDs.removeAll(where: stored.contains)
            roomLights.includedLightIDs.removeAll(where: stored.contains)
            for (other, wasIncluded) in others { set(other, wasIncluded, in: roomLights) }
        }
        set(light, included, in: roomLights)
    }

    private static func set(_ light: Device, _ included: Bool, in roomLights: RoomLights) {
        let id = light.id
        roomLights.excludedLightIDs.removeAll { $0 == id }
        roomLights.includedLightIDs.removeAll { $0 == id }
        if light.roomLightByDefault, !included { roomLights.excludedLightIDs.append(id) }
        if !light.roomLightByDefault, included { roomLights.includedLightIDs.append(id) }
    }

    // MARK: Display choices (A2, A3, A10, A12)

    static func choices(of roomLights: RoomLights?) -> RoomChoices {
        guard let roomLights else { return RoomChoices() }
        return RoomChoices(hiddenChannelIDs: Set(roomLights.hiddenChannelIDs), fanChannelIDs: Set(roomLights.fanChannelIDs),
                           pinnedSceneIDs: Set(roomLights.pinnedSceneIDs), vacuumSceneIDs: Set(roomLights.vacuumSceneIDs),
                           relays: RelayPairs.decode(roomLights.relayPairs),
                           switchChannelIDs: Set(roomLights.switchChannelIDs),
                           contactKinds: ContactEntries.kinds(roomLights.contactKinds),
                           openAlerts: ContactEntries.minutes(roomLights.openAlerts),
                           doorLocks: ContactEntries.locks(roomLights.doorLocks),
                           sharedDevices: Set(roomLights.sharedDevices))
    }

    /// "Hide" and "Unhide" (A2): by channel, so one side of a relay can be hidden, or by
    /// accessory for a device with no channels (`RoomArrangement.hideIDs`).
    static func setHidden(_ channelIDs: [String], _ hidden: Bool, roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.hiddenChannelIDs.removeAll { channelIDs.contains($0) }
        if hidden { roomLights.hiddenChannelIDs += channelIDs }
    }

    /// Also Show In (F53), for the room it's shown in too. Nothing in HomeKit changes.
    static func setShared(_ deviceID: String, _ isShown: Bool, roomID: String, existing: RoomLights?, in context: ModelContext) {
        guard isShown || existing != nil else { return }
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.sharedDevices.removeAll { $0 == deviceID }
        if isShown { roomLights.sharedDevices.append(deviceID) }
    }

    /// Room ID → the devices from other rooms it shows. A room that's gone from the home isn't asked for
    /// again, so its choice goes with it (S7).
    static func shared(_ all: [RoomLights]) -> [String: [String]] {
        Dictionary(all.map { ($0.roomID, $0.sharedDevices) }, uniquingKeysWith: { first, _ in first }).filter { !$0.value.isEmpty }
    }

    /// The devices of this room that another room in the home shows too, picked there or combined with its door (35).
    static func sharedElsewhere(from room: RoomSnapshot, rooms: [RoomSnapshot], all: [RoomLights]) -> Set<String> {
        let ids = Set(rooms.map(\.id)).subtracting([room.id])
        let picked = Set(all.filter { ids.contains($0.roomID) }.flatMap(\.sharedDevices))
        let sensors = Set(room.fixtures.filter { $0.kind == .contact }.map(\.id))
        let doors = DoorLocks.active(rooms: rooms, pairs: DoorLocks.pairs(all.map { ($0.roomID, $0.doorLocks) })).filter { $0.value.roomID == room.id && !sensors.contains($0.key) }
        return picked.union(doors.values.map(\.id))
    }

    /// "Show as Fan" and "Show as Light" (A3).
    static func setFan(_ channelID: String, _ fan: Bool, roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.fanChannelIDs.removeAll { $0 == channelID }
        if fan { roomLights.fanChannelIDs.append(channelID) }
    }

    /// Show As Light, Fan or Switch (31): a fan in `fanChannelIDs`, a switch in
    /// `switchChannelIDs`, a light in neither.
    static func setShownAs(_ channelID: String, _ shownAs: ShownAs, roomID: String, existing: RoomLights?,
                           in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.fanChannelIDs.removeAll { $0 == channelID }
        roomLights.switchChannelIDs.removeAll { $0 == channelID }
        switch shownAs {
        case .light: break
        case .fan: roomLights.fanChannelIDs.append(channelID)
        case .powerSwitch: roomLights.switchChannelIDs.append(channelID)
        }
    }

    /// Add Relay… (A1) and Remove Relay (A3): pairs the switch with the relay, or with nil
    /// removes its relay. A channel is in one pair at most, so any other pair either one was in
    /// goes. Nothing else about either channel changes: the relay keeps its own Show As, hidden
    /// state and icon for when it comes back, and nothing is written to HomeKit.
    static func setRelay(_ relayID: String?, for switchID: String, roomID: String, existing: RoomLights?,
                         in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        let ids: Set<String> = relayID.map { [switchID, $0] } ?? [switchID]
        roomLights.relayPairs.removeAll { entry in
            RelayPairs.decode([entry]).contains { ids.contains($0.key) || ids.contains($0.value) }
        }
        if let relayID, relayID != switchID {
            roomLights.relayPairs.append(RelayPairs.encode(switchID: switchID, relayID: relayID))
        }
    }

    /// Each service's own choices, for the person's other devices (F50, E9). `rooms` has the room of each.
    static func shown(_ rooms: [String: String], in context: ModelContext) -> [ShownKeeper.Service] {
        let choices = Dictionary(all(in: context).map { ($0.roomID, choices(of: $0)) }, uniquingKeysWith: { first, _ in first })
        return rooms.map { service, room in
            let choices = choices[room] ?? RoomChoices()
            return ShownKeeper.Service(service: service, room: room, kind: shownAs(service, choices), relay: choices.relays[service])
        }
    }

    private static func shownAs(_ channelID: String, _ choices: RoomChoices) -> ShownAs {
        choices.fanChannelIDs.contains(channelID) ? .fan : choices.switchChannelIDs.contains(channelID) ? .powerSwitch : .light
    }

    /// Stores what was chosen on another device, unless it was changed here meanwhile. True when it did.
    static func apply(_ changes: [ShownKeeper.Change], in context: ModelContext) -> Bool {
        var isChanged = false
        for change in changes {
            let existing = find(change.room, in: all(in: context)), choices = choices(of: existing)
            switch change.part {
            case .kind(let from, let to):
                guard shownAs(change.service, choices) == from else { continue }
                setShownAs(change.service, to, roomID: change.room, existing: existing, in: context)
            case .relay(let from, let to):
                guard choices.relays[change.service] == from else { continue }
                setRelay(to, for: change.service, roomID: change.room, existing: existing, in: context)
            }
            isChanged = true
        }
        if isChanged { save(context) }
        return isChanged
    }

    // MARK: Contact sensors (35)

    /// Show As Door, Freezer, Window or Sensor (A1): stored in the room's choices, nothing in
    /// HomeKit changes. Sensor, the default, is stored as no entry.
    static func setContactKind(_ sensorID: String, _ kind: ContactKind, roomID: String, existing: RoomLights?,
                               in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        let entries = ContactEntries.setting(roomLights.contactKinds, id: sensorID, to: kind == .sensor ? nil : kind.rawValue)
        if entries != roomLights.contactKinds { roomLights.contactKinds = entries }
    }

    /// Alert When Open (A3): one of the stops, 0 for Off, stored even where it's the kind's
    /// default, so it stays put if the sensor's Show As changes later.
    static func setOpenAlert(_ sensorID: String, minutes: Int, roomID: String, existing: RoomLights?,
                             in context: ModelContext) {
        guard ContactLogic.alertStops.contains(minutes) else { return }
        let roomLights = existing ?? insert(roomID, in: context)
        let entries = ContactEntries.setting(roomLights.openAlerts, id: sensorID, to: String(minutes))
        if entries != roomLights.openAlerts { roomLights.openAlerts = entries }
    }

    /// Combine With Lock… (A5) with a lock, Separate Door and Lock (A7) with nil. A lock is with
    /// one door at most, so any other pair with the same lock goes, in this room's record or
    /// another's. Nothing is written to HomeKit.
    static func setDoorLock(_ lockID: String?, for sensorID: String, roomID: String, existing: RoomLights?,
                            in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        let withoutLock = { (entries: [String]) in
            entries.filter { entry in lockID == nil || ContactEntries.decode([entry]).values.first != lockID }
        }
        for other in all(in: context) where other !== roomLights {
            let entries = withoutLock(other.doorLocks)
            if entries != other.doorLocks { other.doorLocks = entries }
        }
        var entries = withoutLock(ContactEntries.setting(roomLights.doorLocks, id: sensorID, to: nil))
        if let lockID, lockID != sensorID { entries.append(ContactEntries.encode(sensorID, lockID)) }
        if entries != roomLights.doorLocks { roomLights.doorLocks = entries }
    }

    /// A scene's check in the Scenes submenu (A10). Unpinning also clears its vacuum mark (C3).
    static func setPinned(_ sceneID: String, _ pinned: Bool, roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.pinnedSceneIDs.removeAll { $0 == sceneID }
        if pinned {
            roomLights.pinnedSceneIDs.append(sceneID)
        } else {
            roomLights.vacuumSceneIDs.removeAll { $0 == sceneID }
        }
    }

    /// "Use Vacuum Symbol" in the Scenes submenu (C3), offered only for a pinned scene; a scene
    /// that isn't pinned is never marked.
    static func setVacuum(_ sceneID: String, _ vacuum: Bool, roomID: String, existing: RoomLights?, in context: ModelContext) {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.vacuumSceneIDs.removeAll { $0 == sceneID }
        if vacuum, roomLights.pinnedSceneIDs.contains(sceneID) { roomLights.vacuumSceneIDs.append(sceneID) }
    }

    /// Stores a pause (A12): the automations this app turns off and when they go back on. No
    /// IDs left means no pause. Returns the room's record, made if there wasn't one.
    @discardableResult
    static func setPause(_ triggerIDs: [String], until: Date?, roomID: String, existing: RoomLights?,
                         in context: ModelContext) -> RoomLights {
        let roomLights = existing ?? insert(roomID, in: context)
        roomLights.pausedTriggerIDs = triggerIDs
        roomLights.pausedUntil = triggerIDs.isEmpty ? nil : until
        return roomLights
    }

    /// The room's stored pauses (34): Pause All's, and each automation's own from every room's
    /// record (`all`), since an automation that also acts in other rooms is listed in each of
    /// them and shows the same state in all.
    static func pauses(of roomLights: RoomLights?, all: [RoomLights] = []) -> AutomationPauses {
        var triggers: [String: Date] = [:]
        for record in all + [roomLights].compactMap({ $0 }) {
            for (id, until) in AutomationLogic.decodePauses(record.triggerPauses) {
                triggers[id] = max(triggers[id] ?? until, until)
            }
        }
        guard let roomLights else { return AutomationPauses(triggers: triggers) }
        return AutomationPauses(roomTriggerIDs: roomLights.pausedTriggerIDs,
                                roomUntil: roomLights.pausedTriggerIDs.isEmpty ? nil : roomLights.pausedUntil,
                                triggers: triggers)
    }

    /// Every room's record, pending changes included.
    static func all(in context: ModelContext) -> [RoomLights] {
        (try? context.fetch(FetchDescriptor<RoomLights>())) ?? []
    }

    /// Stores one automation's own pause (34) in this room's record, and drops any other room's
    /// entry for it, so it's stored once; with nil, removes it from every room. Returns the
    /// room's record, made if there wasn't one.
    @discardableResult
    static func setTriggerPause(_ triggerID: String, until: Date?, roomID: String, existing: RoomLights?,
                                in context: ModelContext) -> RoomLights {
        let roomLights = existing ?? insert(roomID, in: context)
        for other in all(in: context) where other !== roomLights {
            removeTriggerPauses([triggerID], existing: other)
        }
        let entries = AutomationLogic.settingPause(roomLights.triggerPauses, triggerID: triggerID, until: until)
        if entries != roomLights.triggerPauses { roomLights.triggerPauses = entries }
        return roomLights
    }

    /// Drops these automations' own pauses (34) from one room's record, leaving the others.
    static func removeTriggerPauses(_ triggerIDs: Set<String>, existing: RoomLights?) {
        guard let roomLights = existing else { return }
        let entries = AutomationLogic.removingPauses(roomLights.triggerPauses, triggerIDs: triggerIDs)
        if entries != roomLights.triggerPauses { roomLights.triggerPauses = entries }
    }

    /// Drops these automations' own pauses (34) from every room's record.
    static func removeTriggerPausesEverywhere(_ triggerIDs: Set<String>, in context: ModelContext) {
        for record in all(in: context) { removeTriggerPauses(triggerIDs, existing: record) }
    }

    /// An automation switched by hand (Play or Stop, a device's Automations page) is no longer a
    /// pause's to turn back on: neither Pause All's nor its own (34), in any room, so no entry
    /// left elsewhere turns it back on later.
    static func forgetPaused(_ triggerID: String, existing: RoomLights?, in context: ModelContext) {
        var changed = false
        for record in all(in: context) + [existing].compactMap({ $0 }) {
            if record.pausedTriggerIDs.contains(triggerID) {
                record.pausedTriggerIDs.removeAll { $0 == triggerID }
                if record.pausedTriggerIDs.isEmpty { record.pausedUntil = nil }
                changed = true
            }
            if AutomationLogic.decodePauses(record.triggerPauses)[triggerID] != nil {
                removeTriggerPauses([triggerID], existing: record)
                changed = true
            }
        }
        if changed { save(context) }
    }

    /// Saves now rather than at SwiftData's next autosave, for what must outlast the app being
    /// stopped right after (the automations a pause has to turn back on).
    static func save(_ context: ModelContext) {
        do {
            try context.save()
        } catch {
            Log.debug("couldn't save: \(error.localizedDescription)")
        }
    }

    private static func insert(_ roomID: String, in context: ModelContext) -> RoomLights {
        let roomLights = RoomLights(roomID: roomID)
        context.insert(roomLights)
        return roomLights
    }
}
