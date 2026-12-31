import Foundation

/// A device's Automations page (31): every automation whose start, conditions or actions use one
/// of the device's channels or its relay's. Read only; only an automation's switch changes it.
nonisolated enum DeviceAutomations {
    /// The device's channels, and its relay's.
    static func channelIDs(of device: Device, relay: Device?) -> Set<String> {
        Set(device.channels.map(\.id) + (relay?.channels.map(\.id) ?? []))
    }

    /// The room's automations, and the others that watch it, that use any of these channels;
    /// each once, by name.
    static func using(_ ids: Set<String>, in room: RoomSnapshot) -> [RoomAutomation] {
        guard !ids.isEmpty else { return [] }
        var seen: Set<String> = []
        return (room.automations + room.watchingAutomations)
            .filter { !$0.channelIDs.isDisjoint(with: ids) && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What a popover says under an automation's name, a line each: `text`, and a condition this app can't
    /// read, as the room's list says it (F3c, N13).
    static func lines(_ text: String?, _ automation: RoomAutomation) -> [String] {
        [text, AutomationText.unreadCondition(automation.draft)].compactMap(\.self)
    }

    /// The automations a button starts, or a light, switch, outlet, fan or relay turning on or off, that
    /// the popover of that device lists in this room (F3c, N7): a button's under ••• for its press, a
    /// relay's on its Relay page, any other's under Automations. By what those popovers show, so one that
    /// can't be reached that way isn't here (N8): its device is hidden, or this app can't read what starts it.
    static func inPopovers(of room: RoomSnapshot, choices: RoomChoices, saved: SavedState) -> Set<String> {
        let arranged = RoomArrangement.arrange(room, choices), fixtures = RoomArrangement.fixtures(in: room, arranged: arranged, choices: choices, saved: saved)
        let presses = fixtures.filter { $0.kind == .button && $0.buttonCount > 0 }.flatMap { Remote(fixture: $0, room: room).keys }.flatMap { key in key.supported.flatMap(key.automations) }
        let underButtons = Set(presses.map(\.id))

        // The Lights sheet is reached from the room's own lights, and lists the others there too.
        let lights = RoomLightsLogic.included(arranged.lights, saved).isEmpty ? [] : arranged.lights
        var listed: [String: Set<String>] = [:]
        for device in lights + arranged.air.filter({ $0.kind == .fan }) + arranged.switches {
            let ids = channelIDs(of: device, relay: RoomArrangement.relay(of: device, in: room, choices: choices)), all = Set(using(ids, in: room).map(\.id))
            for id in ids { listed[id, default: []].formUnion(all) }
        }
        for outlet in fixtures where outlet.kind == .outlet { listed[outlet.id, default: []].formUnion(using([outlet.id], in: room).map(\.id)) }

        return Set(room.automations.filter { automation in
            switch automation.draft?.start {
            case .button?: underButtons.contains(automation.id)
            case .power(let id, _)?: listed[id]?.contains(automation.id) == true
            default: false
            }
        }.map(\.id))
    }
}
