#if DEBUG
import Foundation
import SwiftData

/// `-sampleLocks <rows|open|leaving|noTime|several|done|moved|refused|shared|sharedDone>` with `-sampleHome -room Hall`
/// (F3.32, F3.33, F53): the Hall's Entry Lock and the Bedroom's bedtime, for the rows that lock up. All made up;
/// nothing leaves the sample home.
enum SampleLocks {
    enum State: String, CaseIterable {
        /// Lock Up at Night and Lock Up When Everyone Leaves waiting.
        case rows
        /// The first open, and the second.
        case open, leaving
        /// The first open where no room has a bedtime, and where two bedrooms have one.
        case noTime, several
        /// Both added.
        case done
        /// The first added, then the Bedroom's bedtime moved.
        case moved
        /// HomeKit refuses the first.
        case refused
        /// The lock shows in the Bedroom, along its day, and the Living Room too; and with both added.
        case shared, sharedDone

        var isShared: Bool { self == .shared || self == .sharedDone }
    }

    static let roomName = "Hall"

    static var state: State? {
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleLocks").flatMap(State.init)
    }

    /// As the Bedroom's own Bedtime automation has it, and a later one.
    static let bedtime = TimeOfDay(hour: 22, minute: 30), later = TimeOfDay(hour: 23, minute: 0)
    static let guestName = "Guest Room", guestScene = "Guest Bedtime"

    /// The second bedroom of `several`.
    static func guestRoom() -> RoomSnapshot {
        RoomSnapshot(id: "sample-guest", name: guestName, sensors: [], scenes: [RoomScene(id: "guest-bedtime", name: guestScene, kind: .other)],
                     lights: [SampleStandardSet.device("guest-lamp", "Bedside Lamp", .light, level: 40)], air: [], media: [])
    }

    /// Brings the Hall to the state asked for, through the same code as the buttons.
    static func start(_ store: SampleHomeStore, suggestions: SuggestionStore, usage: UsageLibrary, context: ModelContext) async {
        guard let state, let room = store.room?.id else { return }
        let standard = StandardSetStore.shared, bedroom = UsageID.room("Bedroom")
        if state != .noTime {
            usage.setBedtime(UsageID.scene("Bedtime"), in: bedroom)
            usage.setBedtimeTime(bedtime, in: bedroom)
        }
        if state == .several {
            usage.setBedtime(UsageID.scene(guestScene), in: UsageID.room(guestName))
            usage.setBedtimeTime(later, in: UsageID.room(guestName))
        }
        func read() -> StandardRoom? { standard.read(store, bedtimes: usage.knownBedtimes, place: nil, in: context) }
        func make(_ up: LockUp) async {
            // `-sampleLivingRoom` beside it may be adding its own.
            for _ in 0..<100 where suggestions.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            guard let plan = read()?.plan(.lockUp(up)) else { return }
            await standard.make(plan, in: store, suggestions: suggestions, read: read) { _, _ in }
        }
        switch state {
        case .rows, .shared: break
        case .open, .noTime, .several: standard.show(.lockUp(.lockNight), in: room)
        case .leaving: standard.show(.lockUp(.lockLeaving), in: room)
        case .done, .sharedDone:
            await make(.lockNight)
            await make(.lockLeaving)
        case .moved:
            await make(.lockNight)
            standard.finishPlain(in: room)
            usage.setBedtimeTime(later, in: bedroom)
        case .refused:
            store.refusesAfter = 0
            await make(.lockNight)
        }
    }
}
#endif
