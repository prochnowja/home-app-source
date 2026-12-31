import SwiftData
import SwiftUI

/// What a device's popover needs from its room (31) for Relay ›, Add Relay…, Show As › and
/// Automations ›: the room as HomeKit gives it, the room's stored choices, and the few things
/// those pages change. Set by the room card and the Lights sheet; a popover without it shows none
/// of those rows.
struct DeviceRoomContext: Sendable {
    var room: RoomSnapshot
    var choices: RoomChoices
    /// Writes through the room's writes, so a relay that doesn't respond shows in its failed chip.
    var write: @MainActor @Sendable ([ChannelWrite]) async -> Void
    /// An automation's switch, as in the room's Automations list: only `isEnabled` changes.
    var setEnabled: @MainActor @Sendable (Bool, String) async -> Void
    /// Show As (31): stored in the room's choices; nothing in HomeKit changes.
    var setShownAs: @MainActor @Sendable (String, ShownAs) -> Void
    /// Add Relay… with a relay, Remove Relay with nil, for a switch channel: stored in the room's
    /// choices; nothing in HomeKit changes (A6).
    var setRelay: @MainActor @Sendable (_ relayID: String?, _ switchID: String) -> Void
    /// Which lights count as the room's: an outlet outside them shows as an outlet (24).
    var saved = SavedState()
    /// A Switch's flip (24): after any write the room still has out; false when it didn't work.
    var flip: @MainActor @Sendable ([ChannelWrite]) async -> Bool = { _ in false }
    /// Every automation and scene in the home, read only, for Suggest Changes (P4).
    var home: @MainActor @Sendable () -> HomeAutomations? = { nil }
    /// Keeps what a run found for the room's fans on this device, and reads the room again (W3).
    var keepFans: @MainActor @Sendable ([String: FanUse], UsageBedtimes?) -> StandardRoom? = { _, _ in nil }
    /// The room's day, from wake-up to bedtime, where its bedtime is known (F3b, R12).
    var day: @MainActor @Sendable (UsageBedtimes?) -> SuggestionHours? = { _ in nil }
    /// Works out when the room's Good Morning scene is usually run, which that goes by.
    var readMorning: @MainActor @Sendable (UsageLibrary) async -> Void = { _ in }
    /// For Edit Scene on a night light's Kind page (F3k, L6).
    var store: @MainActor @Sendable () -> (any HomeStore)? = { nil }
    /// Also Show In (F53), by service; nil for what isn't offered it.
    var showsIn: @MainActor @Sendable (String) -> AlsoShowIn? = { _ in nil }
    /// The home's other humidifiers or purifiers, whichever that one is, for Also On (F47, M2).
    var alike: @MainActor @Sendable (MarkableDevice) -> [MarkableDevice] = { _ in [] }

    /// The room's devices, with this device's choices for what's hidden.
    var vocabulary: AutomationVocabulary {
        AutomationVocabulary(room: room, hidden: choices.hiddenChannelIDs, shownAs: RoomArrangement.plugs(in: room, choices: choices, saved: saved))
    }
}

/// Opens an automation in the room's builder (31), where the room has one (the room view).
struct OpenAutomation: Sendable {
    var open: @MainActor @Sendable (RoomAutomation) -> Void
}

extension EnvironmentValues {
    @Entry var deviceRoom: DeviceRoomContext? = nil
    @Entry var openAutomation: OpenAutomation? = nil
}

extension DeviceRoomContext {
    static func make(room: RoomSnapshot, existing: RoomLights?, store: any HomeStore, writes: RoomLightWrites,
                     context: ModelContext) -> DeviceRoomContext {
        // The store, the room's record and the context are only used on the main actor, where
        // these closures run.
        nonisolated(unsafe) let store = store
        nonisolated(unsafe) let existing = existing
        nonisolated(unsafe) let context = context
        let roomID = room.id
        return DeviceRoomContext(
            room: room, choices: RoomLightsEditing.choices(of: existing),
            write: { requests in await writes.send(requests, roomID: roomID, store: store) },
            setEnabled: { on, triggerID in
                if await store.setEnabled(on, triggerID: triggerID) == .done {
                    // Switched by hand, so a pause no longer turns it back on.
                    RoomLightsEditing.forgetPaused(triggerID, existing: existing, in: context)
                }
            },
            setShownAs: { channelID, shownAs in
                RoomLightsEditing.setShownAs(channelID, shownAs, roomID: roomID, existing: existing, in: context)
                RoomLightsEditing.save(context)
            },
            setRelay: { relayID, switchID in
                RoomLightsEditing.setRelay(relayID, for: switchID, roomID: roomID, existing: existing, in: context)
                RoomLightsEditing.save(context)
            },
            saved: RoomLightsEditing.state(of: existing),
            flip: { requests in await writes.sendInTurn(requests, roomID: roomID, store: store) },
            home: {
                // An automation this app paused is off only for now, whichever room paused it.
                store.homeAutomations()?.marking(RoomLightsEditing.all(in: context).map { RoomLightsEditing.pauses(of: $0) })
                    .locking(in: room, StandardSetStore.shared.choices(in: roomID), bedtimes: StandardSetStore.shared.bedtimes,
                             shown: RoomLightsEditing.choices(of: existing), saved: RoomLightsEditing.state(of: existing))
            },
            keepFans: { uses, bedtimes in
                let standard = StandardSetStore.shared
                let fans = SuggestionFan.all(in: room, choices: RoomLightsEditing.choices(of: existing)).map(\.id)
                standard.keepFans(uses, of: fans, in: roomID)
                let read = standard.read(store, bedtimes: bedtimes, place: StandardRoom.place(store), in: context)?.full
                if let read { standard.setRows(read.rows(), in: roomID) }
                return read
            },
            day: { bedtimes in
                let standard = StandardSetStore.shared
                return StandardRoom.read(store, choices: standard.choices(in: roomID), bedtimes: bedtimes, usualMorning: standard.usualMornings[roomID], use: standard.uses[roomID], in: context)?.full?.wakingHours
            },
            readMorning: { usage in await StandardSetStore.shared.readMorning(of: room, in: store.homeAutomations(), usage: usage) },
            store: { store },
            showsIn: { id in
                room.fixtures.first { $0.id == id }.flatMap { AlsoShowIn.make(id, kind: $0.kind, room: room, store: store, context: context) }
            },
            alike: { device in
                let saved = Dictionary(RoomLightsEditing.all(in: context).map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
                return store.homeRooms.flatMap { room in
                    let choices = RoomLightsEditing.choices(of: saved[room.id])
                    return RoomArrangement.arrange(room, choices).air.compactMap { MarkableDevice($0, in: room, choices: choices) }
                }
                .filter { $0.kind == device.kind && $0.id != device.id }
            })
    }

    /// An outlet that, shown as neither a fan nor a switch, is an outlet's squircle and not one of
    /// the room's lights (`RoomArrangement.fixtures`).
    func isPlainOutlet(_ device: Device) -> Bool {
        guard device.channels.count == 1, let channel = device.channels.first,
              room.fixtures.contains(where: { $0.id == channel.id && $0.kind == .outlet }) else { return false }
        var asLight = device
        asLight.roomLightByDefault = channel.lightByDefault
        return !RoomLightsLogic.isIncluded(asLight, saved)
    }

    /// Whether the room shows it as a light, on a plug or not (F62). A fixture's stand-in has a plug's kind too,
    /// and the room doesn't list that with its lights.
    func isLight(_ device: Device) -> Bool {
        guard !isPlainOutlet(device), RoomArrangement.isShownAsLight(device, saved) else { return false }
        return device.kind != .outlet || device.channels.allSatisfy { channel in room.lights.contains { $0.channels.contains { $0.id == channel.id } } }
    }

    /// Show As ›'s value: "Light", "Fan", "Switch", or "Outlet" (24).
    func shownAsText(_ device: Device) -> String {
        let shownAs = RoomArrangement.shownAs(device.channels[0], choices)
        return shownAs == .light && isPlainOutlet(device) ? String(localized: "Outlet") : shownAs.text
    }

    /// The device's relay as its own row, or nil.
    func relay(of device: Device) -> Device? {
        RoomArrangement.relay(of: device, in: room, choices: choices)
    }

    /// A fixture's or thermostat's service as a device (31): its own row where the room lists it
    /// (an outlet's row in Lights, so its popover offers Show As and Add Relay as that row's does),
    /// else a stand-in that only names its channel, for its automations.
    func device(service id: String, name: String) -> Device {
        let arranged = RoomArrangement.arrange(room, choices)
        if let row = (arranged.lights + arranged.air + arranged.switches).first(where: { $0.channels.map(\.id) == [id] }) {
            return row
        }
        return Device(id: id, name: name, kind: .outlet, reachable: true, unreachableSince: nil,
                      channels: [Channel(id: id, name: name, isOn: false, level: nil)])
    }

    /// The automations that use the device or its relay.
    func automations(of device: Device) -> [RoomAutomation] {
        DeviceAutomations.using(DeviceAutomations.channelIDs(of: device, relay: relay(of: device)), in: room)
    }

    /// The rooms it can show in too (F53), for a device that's one lock.
    @MainActor func alsoShowIn(_ device: Device) -> AlsoShowIn? { device.channels.count == 1 ? showsIn(device.channels[0].id) : nil }

    /// What its Usage page is about; nil where there's none, and for anyone but Setup (P3).
    func usage(of device: Device) -> UsageSubject? {
        AppRole.current == .setup ? UsageSubject.make(device, in: room, choices: choices) : nil
    }

    /// A light whose kind can be picked, main or accent (F41, U8): one light, for Setup, as its
    /// numbers and automations are.
    func pickableKind(of device: Device, role: AppRole = .current) -> LightKindChoice? {
        guard role == .setup, isLight(device), let light = SuggestionLight.make(device, in: room, choices: choices) else { return nil }
        let choices = StandardSetStore.shared.choices(in: room.id)
        let isAtBedtime = choices.nightLights.contains(light.id)
        return LightKindChoice(light: light.id, picked: choices.lightRoles[light.id], automatic: isAtBedtime ? .nightLight : .counted(device, chosen: [:]),
                               why: LightRole.why(device, isAtBedtime: isAtBedtime)?.text)
    }

    /// That the Good Morning scene doesn't turn this night light off (F3k, L6). It reads the home, so only
    /// the open page asks.
    func morningNote(for device: Device) -> MorningNote? {
        guard isLight(device), let light = SuggestionLight.make(device, in: room, choices: choices), let home = home() else { return nil }
        let bedtimes = StandardSetStore.shared.bedtimes, key = UsageID.room(room.name)
        return StandardRoom(room: room, home: home, lights: [light], vocabulary: home.vocabulary, night: RoomNight.of(room, in: home, bedtimes),
                            bedtimeKey: bedtimes?.scene(in: key), morningKey: bedtimes?.morning(in: key)).morningNote([light])
    }

    /// What Suggest Changes looks at from a light's popover (P4, S1): one light, for Setup only;
    /// nil for a group, whose members each have their own, and for anything that isn't a light.
    func suggestions(for device: Device, role: AppRole = .current) -> SuggestionRequest? {
        guard role == .setup, isLight(device), let light = SuggestionLight.make(device, in: room, choices: choices) else { return nil }
        return SuggestionRequest(room: suggestionRoom, lights: [light], isRoom: false, home: home, day: day, readMorning: readMorning)
    }

    /// The room, or in the sample home the one a launch argument asks for.
    private var suggestionRoom: RoomSnapshot { SampleSuggestions.room(room) }

    /// The same for the whole room, from its ••• menu: its lights one after another (S1a).
    func suggestions(role: AppRole = .current) -> SuggestionRequest? {
        guard role == .setup else { return nil }
        let lights = SuggestionLight.all(in: room, choices: choices, saved: saved, isOutlet: isPlainOutlet)
        return lights.isEmpty ? nil : SuggestionRequest(room: suggestionRoom, lights: lights, isRoom: true, home: home,
                                                        fans: SuggestionFan.all(in: room, choices: choices), keepFans: keepFans, day: day, readMorning: readMorning)
    }

    /// For the light Home Usage shows, by what its usage is about.
    func suggestions(for subject: UsageSubject, role: AppRole = .current) -> SuggestionRequest? {
        guard let light = suggestions(role: role)?.lights.first(where: { $0.subject == subject }) else { return nil }
        return SuggestionRequest(room: suggestionRoom, lights: [light], isRoom: false, home: home, day: day, readMorning: readMorning)
    }
}
