import Foundation

// F3b - Refine the Bedroom Template: what taking an automation away takes with it, said before
// it's done (R14 to R16). Pure; `StandardSetStore.delete` does it.

nonisolated struct AutomationDeletion: Equatable, Sendable {
    var id: String
    var name: String
    /// What goes with it, and what stays.
    var lines: [String]
    /// One of the lines says that its scene goes too. Otherwise the scene stays, whatever is known of it by
    /// the time it's confirmed (F3.14).
    var takesScene = false

    var title: String { String(localized: "Delete \(name)?") }
    var message: String { (lines + [String(localized: "This can’t be undone.")]).joined(separator: " ") }

    /// - Parameters:
    ///   - home: Nil while the home can't be read, when only what the row itself says is said.
    ///   - bedtimes: The rooms' bedtime scenes, in a room shown along its day; nil in any other.
    init(_ automation: RoomAutomation, in room: RoomSnapshot, home: HomeAutomations?, bedtimes: UsageBedtimes? = nil) {
        (id, name) = (automation.id, AccentNames.shown(automation.name))
        let item = home?.automations.first { $0.id == automation.id }, draft = item?.draft ?? automation.draft
        lines = []
        // Scenes of its own aren't in the home's list: only those it runs and others can.
        let scenes = home?.scenes.filter { $0.runBy.contains(automation.id) } ?? []
        var names = scenes.map(\.name)
        if let locked = draft?.lockedScene, !names.contains(locked) { names.append(locked) }
        if item?.hasHomeActions == true { lines.append(String(localized: "Its actions are kept inside it, so they go too.")) } else if let own = draft?.sceneName, !names.contains(own) {
            lines.append(String(localized: "Its actions are in the scene \(own), which goes with it."))
            takesScene = true
        }
        if names.count == 1 {
            lines.append(scenes.first.map { $0.runBy.count > 1 } == true ? String(localized: "The scene \(names[0]) stays, because another automation runs it too.")
                : String(localized: "The scene \(names[0]) stays."))
        } else if names.count > 1 {
            lines.append(String(localized: "The scenes \(SuggestionText.list(names)) stay."))
        }
        if automation.alsoElsewhere || draft?.changesOtherRooms == true { lines.append(String(localized: "It also acts in other rooms, which stops too.")) }
        if let bedtimes, let home, RoomNight.of(room, in: home, bedtimes).bedtime != nil {
            var after = home
            after.automations.removeAll { $0.id == automation.id }
            for index in after.scenes.indices { after.scenes[index].runBy.removeAll { $0 == automation.id } }
            if RoomNight.of(room, in: after, bedtimes).bedtime == nil {
                lines.append(String(localized: "It gives \(room.name) its bedtime, so the timeline goes back to the plain list."))
            }
        }
        lines = lines.map { AccentNames.shown($0, in: room.name) }
    }
}
