import Foundation
import HomeKit

// 27 - Button and Remote Popovers: a key makes its automation's changes itself. HomeKit can't send a
// button press, and an action set that belongs to its trigger can't be run by an app, so those
// changes are written one by one, from the trigger's own action sets. Only `writeValue` and
// `executeActionSet` are used here: nothing is turned on, edited or made in HomeKit.

extension HomeKitStore {
    /// The presses of this room's buttons that start it (27); nil when none does.
    func buttonStart(of trigger: HMTrigger, in accessories: Set<UUID>) -> ButtonStart? {
        guard let event = trigger as? HMEventTrigger else { return nil }
        var presses: Set<ButtonStart.Press> = []
        for case let change as HMCharacteristicEvent<NSCopying> in event.events
        where change.characteristic.characteristicType == HMCharacteristicTypeInputEvent {
            guard let accessory = change.characteristic.service?.accessory, accessories.contains(accessory.uniqueIdentifier) else { continue }
            let buttonID = change.characteristic.uniqueIdentifier.uuidString
            presses.formUnion(Remote.presses(startingAt: Self.number(change.triggerValue)).map { .init(buttonID: buttonID, press: $0) })
        }
        guard !presses.isEmpty else { return nil }
        return ButtonStart(presses: presses, canRun: runSteps(of: trigger) != nil,
                           turnsOffAfter: event.endEvents.contains { $0 is HMDurationEvent })
    }

    func runAutomation(triggerID: String) async -> AutomationRunResult {
        guard let defaultRoomID else { return .refused }
        return await runAutomation(triggerID: triggerID, roomID: defaultRoomID)
    }

    /// Runs one of the room's button automations, checked again as HomeKit has it now.
    func runAutomation(triggerID: String, roomID: String) async -> AutomationRunResult {
        guard let home, let room = room(id: roomID),
              (room.automations + room.watchingAutomations).contains(where: { $0.id == triggerID && $0.buttonStart != nil }),
              let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == triggerID }),
              isOn(trigger, breakPairs(in: home), in: home), let steps = runSteps(of: trigger) else { return .refused }
        let writes = Dictionary(trigger.actionSets.flatMap(Self.writeActions).map { ($0.characteristic.uniqueIdentifier.uuidString, $0.characteristic) },
                                uniquingKeysWith: { first, _ in first })
        var failed: Set<String> = [], worked = true
        for (step, set) in zip(steps, trigger.actionSets) {
            switch step {
            case .scene(let id):
                let ok = await withCheckedContinuation { continuation in
                    home.executeActionSet(set) { error in continuation.resume(returning: error == nil) }
                }
                if ok {
                    ranAt[id] = .now
                } else {
                    worked = false
                    // HomeKit doesn't say which devices failed; these are the ones it can't reach.
                    failed.formUnion(Self.writeActions(set).compactMap { $0.characteristic.service?.accessory }
                        .filter { !$0.isReachable }.map(\.name))
                }
            case .writes(let services):
                let values = Dictionary(Self.writeActions(set).compactMap { action in
                    (action.targetValue as? NSNumber).map { (action.characteristic.uniqueIdentifier.uuidString, $0) }
                }, uniquingKeysWith: { first, _ in first })
                let names = await Self.make(services, characteristics: writes, values: values)
                if !names.isEmpty { worked = false }
                failed.formUnion(names)
            }
        }
        Log.debug("ran a button's automation: \(worked ? "done" : "failed")")
        rebuild()
        settle(writes.values.compactMap(\.service))
        return worked ? .ran : .failed(failed.sorted())
    }

    /// Each service's writes in order, the services at once, as the app's own writes; the names of
    /// accessories that didn't respond.
    private static func make(_ services: [[String]], characteristics: [String: HMCharacteristic],
                             values: [String: NSNumber]) async -> Set<String> {
        let timeout = writeTimeout
        return await withTaskGroup(of: String?.self) { group in
            for ids in services {
                let steps = ids.compactMap { id in characteristics[id].flatMap { found in values[id].map { (found, $0) } } }
                let name = steps.first?.0.service?.accessory?.name ?? String(localized: "A device")
                group.addTask {
                    for (characteristic, value) in steps {
                        guard await write(value, to: characteristic, timeout: timeout) else { return name }
                    }
                    return nil
                }
            }
            var failed: Set<String> = []
            for await name in group { if let name { failed.insert(name) } }
            return failed
        }
    }

    /// A purifier, fan or humidifier can change on its own after a write, so it's read again, as
    /// after the app's other writes (17, 18, 22).
    private func settle(_ services: [HMService]) {
        var seen: Set<UUID> = []
        for service in services where seen.insert(service.uniqueIdentifier).inserted {
            guard service.serviceType == HMServiceTypeAirPurifier || Self.isFanService(service) || Self.isHumidifierService(service),
                  let accessoryID = service.accessory?.uniqueIdentifier else { continue }
            let serviceID = service.uniqueIdentifier
            Task { [weak self] in
                try? await Task.sleep(for: Self.settleDelay)
                guard let self, let accessory = self.knownAccessory(accessoryID),
                      let service = accessory.services.first(where: { $0.uniqueIdentifier == serviceID }) else { return }
                self.reread(service, of: accessory, label: "after a key")
            }
        }
    }

    private func runSteps(of trigger: HMTrigger) -> [AutomationRunPlan.Step]? {
        let sets = trigger.actionSets
        let accessories = sets.flatMap(Self.writeActions).compactMap { $0.characteristic.service?.accessory }
        return AutomationRunPlan.steps(sets.map(Self.runSet), purifiers: Self.purifierIDs(in: accessories))
    }

    private static func writeActions(_ set: HMActionSet) -> [HMCharacteristicWriteAction<NSCopying>] {
        set.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
    }

    private static func runSet(_ set: HMActionSet) -> AutomationRunPlan.ActionSet {
        let writes = writeActions(set)
        return .init(id: set.uniqueIdentifier.uuidString, isTriggerOwned: set.actionSetType == HMActionSetTypeTriggerOwned,
                     writes: writes.map { write in
                         let kind: AutomationRunPlan.Kind = switch write.characteristic.characteristicType {
                         case HMCharacteristicTypePowerState:
                             .powerState(isFan: write.characteristic.service.map(Self.isFanService) ?? false)
                         case HMCharacteristicTypeActive: .active
                         case HMCharacteristicTypeTargetAirPurifierState, HMCharacteristicTypeTargetFanState,
                              HMCharacteristicTypeTargetHeatingCooling, HMCharacteristicTypeTargetHumidifierDehumidifierState: .mode
                         case HMCharacteristicTypeRotationSpeed: .speed
                         default: .other
                         }
                         return .init(id: write.characteristic.uniqueIdentifier.uuidString,
                                      serviceID: write.characteristic.service?.uniqueIdentifier.uuidString ?? "",
                                      kind: kind, value: number(write.targetValue))
                     },
                     hasOther: writes.count < set.actions.count)
    }
}
