import Foundation
import HomeKit

// 15e - Diagnose Save (Setup only): what HomeKit says about an automation the app can't save,
// as text that can be screenshotted. Read-only checks, then probes that put back what they change:
// A updates each brightness action to the value it already has; B adds a throwaway scene of the
// app's own with the same lights, changes and removes its actions; C adds that scene to the
// automation and takes it off again; the throwaway scene is deleted at the end.

extension HomeKitStore {
    func diagnoseSave(triggerID: String) async -> String? {
        guard let home else { return "No home." }
        guard let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == triggerID }) else {
            return "The automation isn't in the home any more."
        }
        var lines: [String] = []
        let access = home.homeAccessControl(for: home.currentUser)
        lines.append("Home: primary \(home.isPrimary ? "yes" : "no"), you are admin \(access.isAdministrator ? "yes" : "no")")
        let kind = trigger is HMEventTrigger ? "event" : trigger is HMTimerTrigger ? "timer" : String(describing: type(of: trigger))
        lines.append("Automation: \(kind), \(trigger.isEnabled ? "on" : "off"), \(trigger.actionSets.count) action set(s)")
        let owned = changeableActionSetIDs(in: home), pairs = breakPairs(in: home), parts = pairs.ids(of: triggerID).count
        // A break's are counted as the one they are (F3i).
        if parts > 1 { lines.append("Its breaks make it \(parts) automations in HomeKit; this is the first") }
        var brightness: [HMCharacteristicWriteAction<NSCopying>] = []
        for set in trigger.actionSets {
            let shared = pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }.filter { $0.actionSets.contains(set) }.count
            lines.append("Set \"\(set.name)\": \(Self.setType(set.actionSetType)), made by this app \(owned.contains(set.uniqueIdentifier.uuidString) ? "yes" : "no"), used by \(shared) automation(s), \(set.actions.count) action(s)")
            for case let action as HMCharacteristicWriteAction<NSCopying> in set.actions {
                let characteristic = action.characteristic
                let service = characteristic.service, accessory = service?.accessory
                let bridged = accessory?.isBridged == true ? " bridged" : ""
                let matter = accessory?.matterNodeID != nil ? " Matter" : ""
                lines.append("· \(service?.name ?? accessory?.name ?? "?")\(bridged)\(matter) [\(Self.shortType(service?.serviceType))]: \(characteristic.localizedDescription) [\(Self.shortType(characteristic.characteristicType))] = \(action.targetValue) {\(Self.properties(characteristic))}")
                if characteristic.characteristicType == HMCharacteristicTypeBrightness { brightness.append(action) }
            }
        }

        // Scenes this app made that no automation uses (left from an earlier save); listed, not deleted.
        let unused = home.actionSets.filter { set in
            recordedActionSetIDs.contains(set.uniqueIdentifier.uuidString) && !home.triggers.contains { $0.actionSets.contains(set) }
        }
        lines.append("Unused scenes this app made: \(unused.isEmpty ? "none" : unused.map { "\"\($0.name)\"" }.joined(separator: ", "))")

        // A: the same value again, on every brightness action (no real change).
        lines.append("A · update each brightness action to its own value:")
        for action in brightness {
            let name = action.characteristic.service?.name ?? "?"
            lines.append("  \(name): \(await Self.attempt { try await action.updateTargetValue(action.targetValue) })")
        }

        // B: a throwaway scene of the app's own, with the same brightness actions.
        lines.append("B · throwaway scene of this app's own:")
        let setName = "Home App Diagnostic \(Int(Date.now.timeIntervalSince1970) % 100_000)"
        var scratch: HMActionSet?
        lines.append("  make scene: \(await Self.attempt { scratch = try await home.addActionSet(named: setName) })")
        if let scratch {
            for action in brightness {
                let characteristic = action.characteristic
                let name = characteristic.service?.name ?? "?"
                let copy = HMCharacteristicWriteAction(characteristic: characteristic, targetValue: action.targetValue)
                let added = await Self.attempt { try await scratch.addAction(copy) }
                var line = "  \(name): add \(added)"
                if added == "ok" {
                    let old = Self.number(action.targetValue) ?? 50
                    let other = NSNumber(value: Int(old) >= 100 ? 99 : Int(old) + 1)
                    line += ", change \(await Self.attempt { try await copy.updateTargetValue(other) })"
                    line += ", remove \(await Self.attempt { try await scratch.removeAction(copy) })"
                }
                lines.append(line)
            }
            // C: the throwaway scene on the automation and off again.
            let on = await Self.attempt { try await trigger.addActionSet(scratch) }
            var line = "C · add throwaway scene to the automation: \(on)"
            if on == "ok" { line += ", take it off: \(await Self.attempt { try await trigger.removeActionSet(scratch) })" }
            lines.append(line)
            let removed = await Self.attempt { try await home.removeActionSet(scratch) }
            lines.append("  delete throwaway scene: \(removed)\(removed == "ok" ? "" : " (delete \"\(setName)\" in Home)")")
        }
        rebuildAfterOwnChange()
        let text = lines.joined(separator: "\n")
        Log.debug("diagnose save:\n\(text)")
        return text
    }

    /// "ok", or the error's domain, code and words.
    private static func attempt(_ call: () async throws -> Void) async -> String {
        do {
            try await call()
            return "ok"
        } catch {
            let error = error as NSError
            return "\(error.domain == HMErrorDomain ? "HMError" : error.domain) \(error.code) (\(error.localizedDescription))"
        }
    }

    private static func setType(_ type: String) -> String {
        switch type {
        case HMActionSetTypeTriggerOwned: "trigger-owned (made in Home for this automation)"
        case HMActionSetTypeUserDefined: "user-defined scene"
        case HMActionSetTypeWakeUp: "Good Morning"
        case HMActionSetTypeSleep: "Good Night"
        case HMActionSetTypeHomeDeparture: "Leave Home"
        case HMActionSetTypeHomeArrival: "Arrive Home"
        default: type
        }
    }

    /// The short HAP type ("8" for Brightness) from Apple's UUID form, else the type as it is.
    private static func shortType(_ type: String?) -> String {
        guard let type else { return "?" }
        let suffix = "-0000-1000-8000-0026BB765291"
        guard type.hasSuffix(suffix), let value = Int(type.dropLast(suffix.count), radix: 16) else { return type }
        return String(value, radix: 16, uppercase: true)
    }

    private static func properties(_ characteristic: HMCharacteristic) -> String {
        let names: [(String, String)] = [
            (HMCharacteristicPropertyReadable, "read"), (HMCharacteristicPropertyWritable, "write"),
            (HMCharacteristicPropertySupportsEventNotification, "notify"), (HMCharacteristicPropertyHidden, "hidden"),
            (HMCharacteristicPropertyRequiresAuthorizationData, "auth"),
        ]
        return names.filter { characteristic.properties.contains($0.0) }.map(\.1).joined(separator: " ")
    }
}
