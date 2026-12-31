import Foundation

// 26 - Robot Vacuum Popover: what each
// button, room and word says for what the vacuum reports. Nothing here writes.

/// The right button: one for the whole run.
nonisolated enum VacuumButton: Equatable, Sendable {
    case start(enabled: Bool)
    case pause, resume
    /// On its way back; a tap pauses it where the vacuum allows that.
    case returning(pauses: Bool)
    /// It accepts docking, but not pausing or resuming.
    case dock

    /// What a tap sends.
    var command: RoomFixture.Vacuum.Command? {
        switch self {
        case .start(let enabled): enabled ? .start : nil
        case .pause: .pause
        case .resume: .resume
        case .returning(let pauses): pauses ? .pause : nil
        case .dock: .dock
        }
    }

    var title: String {
        switch self {
        case .start: String(localized: "Start")
        case .pause: String(localized: "Pause")
        case .resume: String(localized: "Resume")
        case .returning: String(localized: "Returning")
        case .dock: String(localized: "Dock")
        }
    }
}

/// A room on the popover's line.
nonisolated struct VacuumRoom: Identifiable, Equatable, Sendable {
    enum Mark: Equatable, Sendable {
        /// Before a run: picked for it, or not.
        case picked, unpicked
        /// During one.
        case cleaning, done, waiting, skipped
    }

    enum ID: Hashable, Sendable {
        case wholeHome, area(UInt32)
    }

    let id: ID
    let name: String
    let mark: Mark

    var blue: Bool { mark == .picked || mark == .cleaning }
}

nonisolated enum VacuumLogic {
    typealias Vacuum = RoomFixture.Vacuum

    /// nil when the vacuum accepts none of them now.
    static func button(_ vacuum: Vacuum) -> VacuumButton? {
        // Some room is always picked (26b), so it only waits for the vacuum to finish listing them.
        if vacuum.commands.contains(.start) { return .start(enabled: !vacuum.awaitingAreas) }
        if vacuum.state == .seekingCharger { return .returning(pauses: vacuum.commands.contains(.pause)) }
        if vacuum.commands.contains(.pause) { return .pause }
        if vacuum.commands.contains(.resume) { return .resume }
        return vacuum.commands.contains(.dock) ? .dock : nil
    }

    /// Whether holding the right button docks it.
    static func holds(_ button: VacuumButton?, _ vacuum: Vacuum) -> Bool {
        (button == .pause || button == .resume) && vacuum.commands.contains(.dock)
    }

    /// Out cleaning, paused, or on its way back.
    static func busy(_ vacuum: Vacuum) -> Bool {
        [.running, .paused, .seekingCharger].contains(vacuum.state)
    }

    // MARK: Cleaning type

    /// Only a vacuum that says what it's set to and can be set to another has the left button.
    static func offersType(_ vacuum: Vacuum) -> Bool {
        vacuum.cleaningType != nil && vacuum.cleaningTypes.count > 1
    }

    /// The type a tap moves to.
    static func nextType(after type: Vacuum.CleaningType, in types: [Vacuum.CleaningType]) -> Vacuum.CleaningType? {
        guard let index = types.firstIndex(of: type) else { return types.first }
        let next = types[(index + 1) % types.count]
        return next == type ? nil : next
    }

    // MARK: Rooms

    /// What's picked when the popover opens: what the vacuum has selected, shown so a start never
    /// uses it unseen. Nothing selected is the whole home to a Matter vacuum.
    static func firstPicks(_ vacuum: Vacuum) -> Set<UInt32> {
        picks(Set(vacuum.selectedAreaIDs ?? []), in: vacuum)
    }

    /// Only areas it still reports; none left is the whole home (26b).
    static func picks(_ picked: Set<UInt32>, in vacuum: Vacuum) -> Set<UInt32> {
        let all = Set(vacuum.areas.map(\.id))
        let kept = picked.intersection(all)
        return kept.isEmpty ? all : kept
    }

    /// The picks as the vacuum takes them: only areas it still reports, in its order.
    static func areaIDs(_ picked: Set<UInt32>, in vacuum: Vacuum) -> [UInt32] {
        vacuum.areas.map(\.id).filter(picked.contains)
    }

    static func isWholeHome(_ picked: Set<UInt32>, in vacuum: Vacuum) -> Bool {
        vacuum.areas.count > 1 && areaIDs(picked, in: vacuum).count == vacuum.areas.count
    }

    /// The picks after a tap. A room tapped while the whole home is picked leaves only that room,
    /// and unpicking the last one goes back to the whole home (26b).
    static func toggled(_ room: VacuumRoom.ID, _ picked: Set<UInt32>, in vacuum: Vacuum) -> Set<UInt32> {
        switch room {
        case .wholeHome: Set(vacuum.areas.map(\.id))
        case .area(let id): isWholeHome(picked, in: vacuum) ? [id] : picks(picked.symmetricDifference([id]), in: vacuum)
        }
    }

    /// While it cleans or is paused, only this run's rooms; otherwise the ones to pick from.
    static func showsRun(_ vacuum: Vacuum) -> Bool {
        vacuum.state == .running || vacuum.state == .paused
    }

    /// Empty for a vacuum without areas to pick.
    static func rooms(_ vacuum: Vacuum, picked: Set<UInt32>) -> [VacuumRoom] {
        guard vacuum.canSelectAreas else { return [] }
        if showsRun(vacuum) {
            let run = areaIDs(Set(vacuum.selectedAreaIDs ?? []), in: vacuum)
            let areas = run.isEmpty ? vacuum.areas : vacuum.areas.filter { run.contains($0.id) }
            let reports = vacuum.currentAreaID != nil || areas.contains { vacuum.areaProgress[$0.id] != nil }
            return areas.map { area in
                VacuumRoom(id: .area(area.id), name: vacuum.areas.label(area), mark: reports ? mark(area.id, vacuum) : .cleaning)
            }
        }
        let whole = isWholeHome(picked, in: vacuum)
        let areas = vacuum.areas.map { area in
            VacuumRoom(id: .area(area.id), name: vacuum.areas.label(area), mark: !whole && picked.contains(area.id) ? .picked : .unpicked)
        }
        guard vacuum.areas.count > 1 else { return areas }
        return [VacuumRoom(id: .wholeHome, name: String(localized: "Whole Home"), mark: whole ? .picked : .unpicked)] + areas
    }

    private static func mark(_ id: UInt32, _ vacuum: Vacuum) -> VacuumRoom.Mark {
        if let current = vacuum.currentAreaID, current == id { return .cleaning }
        switch vacuum.areaProgress[id] {
        // The current area says which one it's in, where it's reported.
        case .cleaning: return vacuum.currentAreaID == nil ? .cleaning : .waiting
        case .done: return .done
        case .skipped: return .skipped
        case .waiting, nil: return .waiting
        }
    }

    // MARK: Words

    /// "Cleaning Office · 82%"; only the battery on its way back, since the button says so.
    static func status(_ vacuum: Vacuum?) -> String? {
        guard let vacuum else { return nil }
        let parts = [word(vacuum), vacuum.battery.map { $0.formatted(.percent.scale(1)) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func word(_ vacuum: Vacuum) -> String? {
        switch vacuum.state {
        case .running:
            if let id = vacuum.currentAreaID, let area = vacuum.areas.first(where: { $0.id == id }) {
                return String(localized: "Cleaning \(area.name)")
            }
            return String(localized: "Cleaning")
        case .seekingCharger: return nil
        case .error: return title(vacuum.problem ?? .other)
        case .stopped: return String(localized: "Stopped")
        case .paused: return String(localized: "Paused")
        case .charging: return String(localized: "Charging")
        case .docked: return String(localized: "Docked")
        case nil: return String(localized: "Status Unavailable")
        }
    }

    // MARK: Warnings

    /// `checked` is whether it has been asked yet; asked and silent is No Response.
    static func warnings(_ vacuum: Vacuum?, checked: Bool, failed: AccessoryWarning?) -> [AccessoryWarning] {
        guard let vacuum else { return checked ? [.noResponse] : [] }
        var warnings: [AccessoryWarning] = []
        if vacuum.lowBattery { warnings.append(.lowBattery(level: vacuum.battery)) }
        if vacuum.problem != nil || vacuum.state == .error {
            let problem = vacuum.problem ?? .other
            warnings.append(AccessoryWarning(kind: .needsAttention, title: title(problem), detail: detail(problem)))
        }
        if let failed { warnings.append(failed) }
        return warnings
    }

    static func title(_ problem: Vacuum.Problem) -> String {
        switch problem {
        case .stuck: String(localized: "Stuck")
        case .dustBinFull: String(localized: "Dust Bin Full")
        case .dustBinMissing: String(localized: "Dust Bin Missing")
        case .waterTankEmpty: String(localized: "Water Tank Empty")
        case .waterTankMissing: String(localized: "Water Tank Missing")
        case .dockNotFound: String(localized: "Can’t Find Its Dock")
        case .other: String(localized: "Needs Attention")
        }
    }

    private static func detail(_ problem: Vacuum.Problem) -> String {
        switch problem {
        case .stuck: String(localized: "Move it to an open spot.")
        case .dustBinFull: String(localized: "Empty the dust bin.")
        case .dustBinMissing: String(localized: "Put the dust bin back in.")
        case .waterTankEmpty: String(localized: "Fill the water tank.")
        case .waterTankMissing: String(localized: "Put the water tank back in.")
        case .dockNotFound: String(localized: "Clear the way to the dock, or carry it back.")
        case .other: String(localized: "Check the vacuum.")
        }
    }

    static func failed(_ command: Vacuum.Command, detail: String? = nil) -> AccessoryWarning {
        let title = switch command {
        case .start: String(localized: "Couldn’t Start")
        case .pause: String(localized: "Couldn’t Pause")
        case .resume: String(localized: "Couldn’t Resume")
        case .dock: String(localized: "Couldn’t Dock")
        }
        return .failed(title, detail: detail ?? String(localized: "The vacuum didn’t accept it. Try again."))
    }

    static let failedLink = AccessoryWarning.failed(String(localized: "Couldn’t Link the Room"),
                                                    detail: String(localized: "Nothing was saved. Try again."))

    static let failedType = AccessoryWarning.failed(String(localized: "Couldn’t Change Cleaning Type"),
                                                    detail: String(localized: "The vacuum didn’t accept it. Try again."))
}

extension RoomFixture.Vacuum.CleaningType {
    nonisolated var title: String {
        switch self {
        case .vacuum: String(localized: "Vacuum")
        case .mop: String(localized: "Mop")
        case .vacuumAndMop: String(localized: "Vacuum & Mop")
        }
    }
}
