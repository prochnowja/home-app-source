import SwiftData
import SwiftUI

// F53 - Show a Lock in More Than One Room: Also Show In › in a
// lock's popover, and in a door's that's combined with it. It's only where the app shows it: nothing in
// Apple Home changes, and the lock and its automations stay its own room's.

/// The rooms a device can show in, and which it does.
struct AlsoShowIn: Sendable {
    struct Place: Identifiable, Equatable, Sendable {
        var id: String
        var name: String
        var isOn: Bool
    }

    /// Its room in Apple Home, always on.
    var own: String
    var others: [Place]
    var set: @MainActor @Sendable (_ roomID: String, _ isOn: Bool) -> Void

    /// "None", the room's name, or how many.
    var value: String {
        let shown = others.filter(\.isOn)
        return switch shown.count {
        case 0: String(localized: "None")
        case 1: shown[0].name
        default: String(localized: "\(shown.count) Rooms")
        }
    }

    /// Only a lock has it now, only for Setup, and only where there's another room (S1). `room` is the one
    /// it's in, or for a door combined with its lock the door's, which is where both show.
    static func make(_ deviceID: String, kind: RoomFixture.Kind, room: RoomSnapshot, store: any HomeStore, context: ModelContext, role: AppRole = .current) -> AlsoShowIn? {
        guard role == .setup, kind == .lock else { return nil }
        let records = RoomLightsEditing.all(in: context)
        let others = store.homeRooms.filter { $0.id != room.id }.map { other in
            Place(id: other.id, name: other.name, isOn: RoomLightsEditing.find(other.id, in: records)?.sharedDevices.contains(deviceID) == true)
        }
        guard !others.isEmpty else { return nil }
        // Only used on the main actor, where the closure runs.
        nonisolated(unsafe) let context = context
        return AlsoShowIn(own: room.name, others: others) { roomID, isOn in
            RoomLightsEditing.setShared(deviceID, isOn, roomID: roomID, existing: RoomLightsEditing.find(roomID, in: RoomLightsEditing.all(in: context)), in: context)
            RoomLightsEditing.save(context)
        }
    }
}

/// Also Show In: its own room first, checked and fixed, then the home's others to turn on or off.
struct AlsoShowInPage: View {
    let places: AlsoShowIn
    let back: () -> Void

    @State private var changed: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Also Show In", back: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(places.own)
                            Text("Its room in Apple Home").font(.footnote)
                        }
                        Spacer(minLength: 8)
                        check
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isSelected)
                    ForEach(places.others) { place in
                        let isOn = changed[place.id] ?? place.isOn
                        Button {
                            changed[place.id] = !isOn
                            places.set(place.id, !isOn)
                        } label: {
                            HStack(spacing: 12) {
                                Text(place.name).foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if isOn { check.foregroundStyle(Theme.accent) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
        }
    }

    private var check: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
    }
}
