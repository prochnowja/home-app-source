import SwiftData
import SwiftUI

/// Live pauses belong to the open app, even after leaving a room's detail screen. Also drops the
/// icon chosen for an automation deleted from the home (34), once HomeKit has loaded them.
struct HomePauseUpdates: View {
    let home: HomeKitStore
    @Query private var savedRooms: [RoomLights]

    var body: some View {
        ZStack {
            ForEach(home.rooms, id: \.id) { room in
                if let saved = RoomLightsEditing.find(room.id, in: savedRooms), !RoomLightsEditing.pauses(of: saved).isEmpty {
                    RoomPauseUpdates(store: home.store(for: room.id), saved: saved)
                }
            }
            Color.clear
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .onChange(of: home.triggerIDs, initial: true) { _, triggerIDs in
                    AutomationIcons.shared.dropDeleted(keeping: triggerIDs)
                }
        }
    }
}

/// Turns a room's paused automations back on at their ends while the app runs: Pause All's, and
/// each one paused on its own (34), several ends waited for in turn.
struct RoomPauseUpdates: View {
    let store: any HomeStore
    let saved: RoomLights

    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let pauses = RoomLightsEditing.pauses(of: saved)
        let watched = scenePhase == .active && store.access == .ready && !pauses.isEmpty ? pauses : nil
        Color.clear
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            // Starts again whenever what's stored changes (a pause added, one resumed).
            .task(id: watched) {
                guard let watched else { return }
                let times = AutomationLogic.resumeTimes(watched)
                // First anything already due (the app was closed at its end), then each end to come.
                var next = times.min()
                while let deadline = next, !Task.isCancelled {
                    let wait = deadline.timeIntervalSinceNow
                    if wait > 0 {
                        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    await AutomationPause.resumeDue(store: store, existing: saved, context: context)
                    // One HomeKit didn't turn on waits for the app's next start or a change.
                    next = times.filter { $0 > .now }.min()
                }
            }
            .onChange(of: DeletedCheck(triggerIDs: store.triggerIDs, paused: saved.pausedTriggerIDs,
                                       own: saved.triggerPauses), initial: true) {
                AutomationPause.dropDeleted(store: store, existing: saved, context: context)
            }
    }

    private struct DeletedCheck: Equatable {
        var triggerIDs: Set<String>?
        var paused: [String]
        var own: [String]
    }
}
