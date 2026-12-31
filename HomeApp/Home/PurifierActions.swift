import Foundation
import HomeKit

// 17c - Purifier Actions. Automations saved before 17b and 17c can still hold a purifier's
// Active = 1 or Manual beside its speed; in one action set HomeKit runs them in no set order, and
// either one after the speed can bring a Matter purifier up at High (an AiDot, for one, when a scene
// runs again at the speed it's already at). Once, for the Setup role, the app takes them out of
// every scene and automation action set in the home, Home's own scenes too, keeping an undo log
// and noting each set HomeKit refuses. The readout lists what
// HomeKit holds for every automation and scene that sets a purifier.

/// Which of an action set's purifier actions are stale (17c), without HomeKit, so it's tested.
nonisolated enum PurifierActionCleanup {
    enum Kind: String, Codable, Sendable {
        /// `Active`.
        case active = "Active"
        /// `TargetAirPurifierState`.
        case mode = "Mode"
        /// `RotationSpeed`.
        case speed = "Speed"
        case other = "Other"
    }

    struct Action: Equatable, Sendable {
        /// The characteristic's UUID.
        var id: String
        var serviceID: String
        var kind: Kind
        var value: Double?
    }

    /// The characteristic IDs to take out: on a purifier whose speed is set above 0, its
    /// `Active` = 1 and its Manual (0). A purifier the set turns off, or puts in Auto, keeps them (review of 17c).
    static func stale(_ actions: [Action], purifiers: Set<String>) -> Set<String> {
        // A purifier the set puts in Auto keeps its actions, as the app's own Auto step does.
        let auto = Set(actions.filter { $0.kind == .mode && $0.value == Double(PurifierMode.auto.rawValue) }.map(\.serviceID))
        let fast = Set(actions.filter { $0.kind == .speed && ($0.value ?? 0) > 0 && purifiers.contains($0.serviceID) }.map(\.serviceID))
            .subtracting(auto)
        return Set(actions.filter { action in
            guard fast.contains(action.serviceID), let value = action.value else { return false }
            switch action.kind {
            case .active: return value != 0
            case .mode: return value == Double(PurifierMode.manual.rawValue)
            case .speed, .other: return false
            }
        }.map(\.id))
    }

    /// One action taken out, kept on this device so it can be put back.
    struct Removed: Codable, Equatable, Sendable {
        var setID: String
        var setName: String
        var characteristicID: String
        var serviceName: String
        var kind: Kind
        var value: Double
    }

    /// A set HomeKit wouldn't let the app change, with its error.
    struct Refused: Codable, Equatable, Sendable {
        var setName: String
        /// The set, to show its automation's name now; nil in ones noted before 17d.
        var setID: String? = nil
        var error: String
    }

    static let doneKey = "purifierActionCleanup17cDone"
    static let logKey = "purifierActionCleanup17cLog"
    static let refusedKey = "purifierActionCleanup17cRefused"

    static func loadRefused(_ defaults: UserDefaults = .standard) -> [Refused] {
        guard let data = defaults.data(forKey: refusedKey) else { return [] }
        return (try? JSONDecoder().decode([Refused].self, from: data)) ?? []
    }

    static func saveRefused(_ refused: [Refused], _ defaults: UserDefaults = .standard) {
        if refused.isEmpty {
            defaults.removeObject(forKey: refusedKey)
        } else if let data = try? JSONEncoder().encode(refused) {
            defaults.set(data, forKey: refusedKey)
        }
    }

    static func loadLog(_ defaults: UserDefaults = .standard) -> [Removed] {
        guard let data = defaults.data(forKey: logKey) else { return [] }
        return (try? JSONDecoder().decode([Removed].self, from: data)) ?? []
    }

    static func saveLog(_ log: [Removed], _ defaults: UserDefaults = .standard) {
        if log.isEmpty {
            defaults.removeObject(forKey: logKey)
        } else if let data = try? JSONEncoder().encode(log) {
            defaults.set(data, forKey: logKey)
        }
    }

    /// "Bedroom Night Actions: took out Purifier's Active = 1".
    static func line(_ removed: Removed) -> String {
        "\(removed.setName): took out \(removed.serviceName)'s \(removed.kind.rawValue) = \(Int(removed.value))"
    }
}

extension HomeKitStore {
    /// The once-only cleanup (17c), for the Setup role, once the home has loaded. One pass, never
    /// repeated at launch (leave the sets HomeKit refused as they are):
    /// what HomeKit refuses is noted for the readout, not tried again at each launch (the
    /// readout's Run Cleanup Again does).
    func cleanUpPurifierActionsIfNeeded() {
        guard AppRole.current == .setup, home != nil,
              !UserDefaults.standard.bool(forKey: PurifierActionCleanup.doneKey) else { return }
        Task { await runPurifierCleanup() }
    }

    /// Runs the cleanup now; false if it was already running or there's no home.
    @discardableResult
    func runPurifierCleanup() async -> Bool {
        guard !purifierCleanupRunning, let home else { return false }
        purifierCleanupRunning = true
        await cleanUpPurifierActions(in: home)
        UserDefaults.standard.set(true, forKey: PurifierActionCleanup.doneKey)
        purifierCleanupRunning = false
        return true
    }

    private func cleanUpPurifierActions(in home: HMHome) async {
        let purifiers = Self.purifierIDs(in: home.accessories)
        var log = PurifierActionCleanup.loadLog()
        var refused: [PurifierActionCleanup.Refused] = []
        // Every set: the app's own, Home's scenes, and Home's automation sets, which HomeKit
        // has refused before (HMError 80); a refusal is noted, never a reason to stop.
        let sets = home.actionSets + home.triggers.flatMap(\.actionSets).filter { !home.actionSets.contains($0) }
        for set in sets {
            let writes = set.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
            let stale = PurifierActionCleanup.stale(writes.map(Self.cleanupAction), purifiers: purifiers)
            for action in writes where stale.contains(action.characteristic.uniqueIdentifier.uuidString) {
                let item = Self.cleanupAction(action)
                do {
                    try await set.removeAction(action)
                    log.append(.init(setID: set.uniqueIdentifier.uuidString, setName: Self.displayName(set, in: home),
                                     characteristicID: item.id, serviceName: action.characteristic.service?.name ?? "?",
                                     kind: item.kind, value: item.value ?? 0))
                    Log.setupDebug("purifier cleanup: took out \(item.kind.rawValue) = \(Int(item.value ?? 0))")
                } catch {
                    let code = (error as NSError).code
                    refused.append(.init(setName: Self.displayName(set, in: home), setID: set.uniqueIdentifier.uuidString, error: "\(error.localizedDescription) (\(code))"))
                    Log.setupDebug("purifier cleanup: HomeKit refused taking out \(item.kind.rawValue): error \(code)")
                }
            }
        }
        PurifierActionCleanup.saveLog(log)
        PurifierActionCleanup.saveRefused(refused)
        rebuildAfterOwnChange()
    }

    /// Puts back everything the cleanup took out (17c), and clears its log. False if HomeKit
    /// refused any, which stay in the log.
    func undoPurifierCleanup() async -> Bool {
        guard let home else { return false }
        var left: [PurifierActionCleanup.Removed] = []
        let characteristics = Dictionary(home.accessories.flatMap(\.services).flatMap(\.characteristics)
            .map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        for removed in PurifierActionCleanup.loadLog() {
            let sets = home.actionSets + home.triggers.flatMap(\.actionSets)
            guard let set = sets.first(where: { $0.uniqueIdentifier.uuidString == removed.setID }),
                  let characteristic = characteristics[removed.characteristicID] else {
                left.append(removed)
                continue
            }
            do {
                try await set.addAction(HMCharacteristicWriteAction(characteristic: characteristic,
                                                                    targetValue: NSNumber(value: removed.value) as NSCopying))
            } catch {
                left.append(removed)
            }
        }
        PurifierActionCleanup.saveLog(left)
        rebuildAfterOwnChange()
        return left.isEmpty
    }

    /// The readout (17c, Setup only): every automation, then every scene, whose actions set a
    /// purifier, with each of its actions. HomeKit keeps a set's actions unordered and runs them
    /// in no set order, so they're listed by device; "stale" marks what the cleanup would take out.
    func purifierActionsReadout() -> String {
        guard let home else { return "No home." }
        let purifiers = Self.purifierIDs(in: home.accessories)
        let owned = ownedActionSetIDs(in: home)
        func touches(_ set: HMActionSet) -> Bool {
            set.actions.contains { action in
                guard let write = action as? HMCharacteristicWriteAction<NSCopying>,
                      let id = write.characteristic.service?.uniqueIdentifier.uuidString else { return false }
                return purifiers.contains(id)
            }
        }
        func describe(_ set: HMActionSet) -> [String] {
            let kind = set.actionSetType == HMActionSetTypeTriggerOwned ? "made in Home"
                : owned.contains(set.uniqueIdentifier.uuidString) ? "this app's" : "a scene"
            var lines = ["  Set \"\(Self.displayName(set, in: home))\" (\(kind))"]
            let writes = set.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
            let stale = PurifierActionCleanup.stale(writes.map(Self.cleanupAction), purifiers: purifiers)
            let sorted = writes.sorted {
                ($0.characteristic.service?.name ?? "", $0.characteristic.localizedDescription)
                    < ($1.characteristic.service?.name ?? "", $1.characteristic.localizedDescription)
            }
            for write in sorted {
                let service = write.characteristic.service
                let matter = service?.accessory?.matterNodeID != nil ? " (Matter)" : ""
                let mark = stale.contains(write.characteristic.uniqueIdentifier.uuidString) ? "  ← stale" : ""
                lines.append("  · \(service?.name ?? "?")\(matter): \(write.characteristic.localizedDescription) = \(write.targetValue)\(mark)")
            }
            if set.actions.count > writes.count { lines.append("  · and \(set.actions.count - writes.count) other action(s)") }
            return lines
        }
        var lines: [String] = []
        let triggers = breakPairs(in: home).once(home.triggers) { $0.uniqueIdentifier.uuidString }.filter { $0.actionSets.contains(where: touches) }.sorted { $0.name < $1.name }
        lines.append(triggers.isEmpty ? "No automation sets a purifier." : "Automations:")
        for trigger in triggers {
            lines.append("\(trigger.name) (\(trigger.isEnabled ? "on" : "off"))")
            for set in trigger.actionSets { lines += describe(set) }
        }
        let used = Set(home.triggers.flatMap(\.actionSets).map(\.uniqueIdentifier))
        let scenes = home.actionSets.filter { !used.contains($0.uniqueIdentifier) && touches($0) }.sorted { $0.name < $1.name }
        if !scenes.isEmpty {
            lines.append("")
            lines.append("Scenes no automation runs:")
            for set in scenes { lines += describe(set) }
        }
        let log = PurifierActionCleanup.loadLog()
        lines.append("")
        let done = UserDefaults.standard.bool(forKey: PurifierActionCleanup.doneKey)
        lines.append(log.isEmpty ? (done ? "Cleanup: nothing to take out." : "Cleanup: not run yet.") : "Cleanup took out:")
        lines += log.map { "· " + PurifierActionCleanup.line($0) }
        let refused = PurifierActionCleanup.loadRefused()
        if !refused.isEmpty {
            lines.append("HomeKit refused:")
            let sets = home.actionSets + home.triggers.flatMap(\.actionSets)
            lines += refused.map { item in
                // Noted before 17d: found by the set's own name, which for Home's sets is an ID.
                let set = item.setID.flatMap { id in sets.first { $0.uniqueIdentifier.uuidString == id } }
                    ?? sets.first { !item.setName.isEmpty && $0.name == item.setName }
                let name = set.map { Self.displayName($0, in: home) } ?? item.setName
                return "· \(name): \(item.error)"
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A set's name, or for one Home made for an automation (whose own name is blank or an ID),
    /// "<automation>'s own actions" (17d).
    static func displayName(_ set: HMActionSet, in home: HMHome) -> String {
        guard set.actionSetType == HMActionSetTypeTriggerOwned || set.name.isEmpty else { return set.name }
        let owner = home.triggers.first { $0.actionSets.contains(set) }?.name ?? "An automation"
        return "\(owner)'s own actions"
    }

    private static func cleanupAction(_ write: HMCharacteristicWriteAction<NSCopying>) -> PurifierActionCleanup.Action {
        let characteristic = write.characteristic
        let kind: PurifierActionCleanup.Kind = switch characteristic.characteristicType {
        case HMCharacteristicTypeActive: .active
        case HMCharacteristicTypeTargetAirPurifierState: .mode
        case HMCharacteristicTypeRotationSpeed: .speed
        default: .other
        }
        return .init(id: characteristic.uniqueIdentifier.uuidString,
                     serviceID: characteristic.service?.uniqueIdentifier.uuidString ?? "",
                     kind: kind, value: (write.targetValue as? NSNumber)?.doubleValue)
    }
}
