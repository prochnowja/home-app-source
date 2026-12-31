import SwiftData
import SwiftUI

/// Another room's lock on this room's card (F53): the same squircle, popover and question before it locks an
/// open door, through its own room's store, so it's the same lock everywhere (S2). One combined with a door is
/// that door here too (S4).
struct SharedLockShortcut: View {
    let shared: SharedLock
    let writes: RoomLightWrites
    let storeForRoom: (String) -> (any HomeStore)?

    @Environment(\.modelContext) private var context

    var body: some View {
        Group {
            if let door = shared.door {
                if let store = storeForRoom(door.room.id) {
                    let existing = RoomLightsEditing.find(door.room.id, in: RoomLightsEditing.all(in: context))
                    ContactShortcut(sensor: door.sensor, context: ContactContext(
                        room: door.room, choices: RoomLightsEditing.choices(of: existing), existing: existing,
                        doorLocks: RoomDoorLocks(combined: [door.sensor.id: door.combined]), store: store, storeForRoom: storeForRoom))
                }
            } else if let store = storeForRoom(shared.lock.roomID), let room = store.room {
                RoomFixtureControl(fixture: shared.lock.fixture, store: store, shortcut: true)
                    .environment(\.deviceRoom, DeviceRoomContext.make(
                        room: room, existing: RoomLightsEditing.find(room.id, in: RoomLightsEditing.all(in: context)), store: store, writes: writes, context: context))
            }
        }
        // Its automations are its own room's, whose builder isn't here.
        .environment(\.openAutomation, nil)
    }
}
