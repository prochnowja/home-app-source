import Foundation

/// A HomeKit service with reported state and, for some kinds, a distinct target state.
nonisolated struct RoomFixture: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        case shade, garageDoor, lock, outlet, contact, button, vacuum
    }

    enum ShadeMotion: Sendable {
        case opening, closing
    }

    struct Vacuum: Equatable, Sendable {
        enum State: Sendable {
            case stopped, running, paused, error, seekingCharger, charging, docked
        }

        enum Command: Hashable, Sendable {
            case start, pause, resume, dock
        }

        struct Area: Identifiable, Equatable, Sendable {
            let id: UInt32
            let name: String
            var mapName: String? = nil
        }

        enum AreaCleaningResult: Sendable, Equatable {
            case started, unavailable, selectionFailed, startFailed
        }

        /// What it does to the floor (26), from the RVC Clean Mode's standard tags, in the order a tap goes through them.
        enum CleaningType: CaseIterable, Hashable, Sendable {
            case vacuum, mop, vacuumAndMop
        }

        /// How far a run is with one area (26), where the vacuum reports it.
        enum AreaProgress: Equatable, Sendable {
            case waiting, cleaning, skipped, done
        }

        /// Why it needs help (26), from the RVC Operational State's Operational Error.
        enum Problem: Equatable, Sendable {
            case stuck, dustBinFull, dustBinMissing, waterTankEmpty, waterTankMissing, dockNotFound, other
        }

        var state: State?
        var commands: [Command]
        var areas: [Area] = []
        var selectedAreaIDs: [UInt32]? = nil
        var canSelectAreas = false
        /// It has areas, but hasn't reported all of them yet: a plain Start would clean whichever it had selected last (26).
        var awaitingAreas = false
        // Each of these only where the vacuum reports it (26).
        /// The types it can be set to; empty when it can't be set.
        var cleaningTypes: [CleaningType] = []
        var cleaningType: CleaningType? = nil
        var currentAreaID: UInt32? = nil
        var areaProgress: [UInt32: AreaProgress] = [:]
        /// 0–100.
        var battery: Int? = nil
        /// As the vacuum reports it, never judged from the level.
        var lowBattery = false
        var problem: Problem? = nil

        func containsAreas(_ ids: [UInt32]) -> Bool {
            let requested = Set(ids)
            return !requested.isEmpty && requested.count == ids.count && requested.isSubset(of: areas.map(\.id))
        }
    }

    let id: String
    let name: String
    let kind: Kind
    var reachable: Bool
    var state: Int? = nil
    var target: Int? = nil
    var writable = false
    var obstructed = false
    /// When the app saw a contact sensor's (35), garage door's or lock's (24) state change; nil when it didn't see it change
    /// (it changed while the app wasn't running), so no time is guessed.
    var since: Date? = nil
    /// The accessory's battery, 0–100, where it has a battery service (35).
    var battery: Int? = nil
    /// The accessory reports a low battery (StatusLowBattery; 25), never judged from its level.
    /// Only filled for a shade, a lock (24) and a remote (27).
    var lowBattery = false
    /// How many buttons a remote has that the app can show as keys (27); 0 for anything else.
    var buttonCount = 0
    /// A shade's PositionState (25): which way it's moving; nil when stopped or not reported.
    var motion: ShadeMotion? = nil
    /// A shade that can be stopped partway: its HoldPosition can be written (25).
    var canHold = false
    /// A shade's own step in percent, where its position has one (25).
    var positionStep: Double? = nil
    /// A lock's `LockMechanismLastKnownAction` (35), where exposed.
    var lockAction: Int? = nil

    func permits(_ requested: Int) -> Bool {
        guard reachable, writable else { return false }
        switch kind {
        case .shade: return (0...100).contains(requested) && (!obstructed || state.map { requested > $0 } == true)
        case .garageDoor: return requested == 0 || (requested == 1 && !obstructed)
        case .lock, .outlet: return (0...1).contains(requested)
        case .contact, .button, .vacuum: return false
        }
    }

    /// A target can remain set after an accessory stops moving or jams.
    func hasReachedOrIsMoving(to requested: Int) -> Bool {
        if kind == .garageDoor {
            return state == requested || (state == 2 && requested == 0) || (state == 3 && requested == 1)
        }
        return state == requested
    }
}
