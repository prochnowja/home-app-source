import Foundation
import HomeKit

// 12 - Room Automations and Builder: HomeKit triggers read into `TriggerPlan` and written from
// it. Only `saveAutomation` writes, and only when someone taps Save Off or Turn On (A7), or Make
// Change, Add Automation or Undo on a suggestion (P4), whose Undo also has `removeAutomation`. It
// writes only this room's accessories, and leaves alone anything it didn't read (another room's
// writes, a scene's actions, other values on a service), refusing to save instead.

extension HomeKitStore {
    // MARK: Reading

    /// A trigger as plain values, with anything this app can't show or change noted in
    /// `unsupported` so its draft can't be saved over it.
    /// `ownedSets`: the action sets this app made and only one automation runs
    /// (`ActionSetOwnership`); any other set's actions read as a locked scene.
    static func plan(of trigger: HMTrigger, room objects: [HMAccessory], ownedSets: Set<String>) -> TriggerPlan {
        let accessories = Set(objects.map(\.uniqueIdentifier))
        var plan = TriggerPlan(name: trigger.name)
        let inRoom: (HMCharacteristic) -> Bool = { characteristic in
            characteristic.service?.accessory.map { accessories.contains($0.uniqueIdentifier) } ?? false
        }

        if let timer = trigger as? HMTimerTrigger {
            plan.isTimer = true
            let parts = Calendar.current.dateComponents([.hour, .minute], from: timer.fireDate)
            plan.events = [.calendar(TimeOfDay(hour: parts.hour ?? 0, minute: parts.minute ?? 0))]
            if let recurrence = timer.recurrence, recurrence != DateComponents(day: 1) {
                plan.unsupported.append(String(localized: "its own repeat"))
            } else if timer.recurrence == nil {
                plan.unsupported.append(String(localized: "runs once"))
            }
        } else if let trigger = trigger as? HMEventTrigger {
            for event in trigger.events {
                if let mapped = Self.event(event, inRoom: inRoom) {
                    plan.events.append(mapped)
                } else {
                    plan.unsupported.append(Self.unsupportedName(of: event))
                    plan.hasUnreadStart = true
                }
            }
            for event in trigger.endEvents {
                if let duration = event as? HMDurationEvent {
                    plan.endEvents.append(.duration(seconds: Int(duration.duration.rounded())))
                } else {
                    plan.unsupported.append(HomeAutomations.endInHome)
                }
            }
            if let recurrences = trigger.recurrences {
                plan.weekdays = recurrences.compactMap(\.weekday).sorted()
            }
            if trigger.executeOnce { plan.unsupported.append(String(localized: "runs once")) }
            if let predicate = trigger.predicate {
                // What this app can't read is kept as it is, not a reason to refuse (12b).
                plan.predicates = Self.conditions(of: predicate, characteristics: Self.conditionCharacteristics(in: objects))
                if plan.predicates.contains(where: { if case .preserved = $0 { true } else { false } }) {
                    Log.debug("automation condition kept as set in Home: \(Self.canonical(predicate))")
                }
            }
        } else {
            plan.unsupported.append(String(localized: "a kind of automation this app doesn't know"))
            plan.hasUnreadStart = true
        }

        if trigger.actionSets.count > 1 { plan.unsupported.append(String(localized: "more than one scene")) }
        for set in trigger.actionSets {
            if !ActionSetOwnership.canChange(setID: set.uniqueIdentifier.uuidString,
                                             isTriggerOwned: set.actionSetType == HMActionSetTypeTriggerOwned, owned: ownedSets) {
                plan.lockedScene = set.name
            } else if set.actionSetType != HMActionSetTypeTriggerOwned {
                plan.sceneName = set.name
            }
            read(set.actions, into: &plan, readsLocks: true, inRoom: inRoom)
        }
        return AutomationMapping.keepingUnpairedColor(plan)
    }

    /// What an action set writes, added to `plan`: an automation's own, or a scene's (P4).
    private static func readActions(of set: HMActionSet, into plan: inout TriggerPlan, inRoom: (HMCharacteristic) -> Bool) {
        read(set.actions, into: &plan, inRoom: inRoom)
    }

    /// `readsLocks`: a lock that's locked and a garage door that's closed read in as steps (F3.32), for an
    /// automation. A scene's stay as they were, named with what it keeps.
    static func read(_ actions: Set<HMAction>, into plan: inout TriggerPlan, readsLocks: Bool = false, inRoom: (HMCharacteristic) -> Bool) {
        for action in actions {
            guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
                plan.unsupported.append(String(localized: "an action other than setting a device"))
                continue
            }
            let characteristic = write.characteristic
            guard let service = characteristic.service, inRoom(characteristic) else {
                plan.changesOtherRooms = true
                continue
            }
            let channelID = service.uniqueIdentifier.uuidString
            let value = Self.number(write.targetValue)
            switch characteristic.characteristicType {
            case HMCharacteristicTypePowerState, HMCharacteristicTypeActive:
                plan.writes.append(.init(channelID: channelID, field: .power, value: (value ?? 0) != 0 ? 1 : 0))
            case HMCharacteristicTypeBrightness, HMCharacteristicTypeRotationSpeed:
                plan.writes.append(.init(channelID: channelID, field: .level,
                                         value: value.map { Self.percent($0, of: characteristic) } ?? 0))
            case HMCharacteristicTypeHue:
                plan.writes.append(.init(channelID: channelID, field: .hue, value: Int((value ?? 0).rounded())))
            case HMCharacteristicTypeSaturation:
                plan.writes.append(.init(channelID: channelID, field: .saturation, value: Int((value ?? 0).rounded())))
            case HMCharacteristicTypeColorTemperature where value.flatMap(LightColor.kelvin(mireds:)) != nil:
                plan.writes.append(.init(channelID: channelID, field: .kelvin, value: LightColor.kelvin(mireds: value!)!))
            // A purifier's mode is a step value now (17), so one made in Home reads into it.
            case HMCharacteristicTypeTargetAirPurifierState where value.flatMap({ PurifierMode(rawValue: Int($0)) }) != nil:
                plan.writes.append(.init(channelID: channelID, field: .mode, value: Int(value!)))
            // A fan's Oscillate and Direction are step values (18), so ones made in Home read in;
            // on anything else (a purifier) they stay "Also Sets", as before 18 (review of 18).
            case HMCharacteristicTypeSwingMode
                where AutomationMapping.fanToggleField(.swing, onFan: Self.isFanService(service), value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .swing, value: Int(value!)))
            case HMCharacteristicTypeRotationDirection
                where AutomationMapping.fanToggleField(.direction, onFan: Self.isFanService(service), value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .direction, value: Int(value!)))
            // A humidifier's target and Mute are step values (22), so ones made in Home read in;
            // anywhere else they stay "Also Sets".
            case HMCharacteristicTypeHumidifierThreshold
                where AutomationMapping.humidifierField(.target, onHumidifier: Self.isHumidifierService(service), value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .target, value: Int(value!.rounded())))
            case HMCharacteristicTypeMute
                where AutomationMapping.humidifierField(.mute, onHumidifier: Self.isHumidifierService(service), value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .mute, value: Int(value!)))
            // A shade's position is a step value (F3.19); a motorized door's stays with the locks.
            case HMCharacteristicTypeTargetPosition
                where AutomationMapping.shadeField(onShade: service.serviceType == HMServiceTypeWindowCovering, value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .position, value: Int(value!.rounded())))
            // Only locked or closed: one that unlocks or opens stays what it was, said in words (F3.32, L2).
            case HMCharacteristicTypeTargetLockMechanismState where readsLocks && AutomationMapping.securedField(isLock: true, value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .lock, value: LockWrites.secured))
            case HMCharacteristicTypeTargetDoorState where readsLocks && AutomationMapping.securedField(isLock: false, value: value) != nil:
                plan.writes.append(.init(channelID: channelID, field: .door, value: LockWrites.secured))
            default:
                let detail = "\(characteristic.localizedDescription) \(write.targetValue)"
                plan.otherWrites[channelID] = [plan.otherWrites[channelID], detail].compactMap(\.self).joined(separator: ", ")
            }
        }
    }

    // MARK: The whole home (P4)

    /// Every automation and scene in the home with everything it sets, named as this room would,
    /// for Suggest Changes. It reads what HomeKit already has and writes nothing.
    func homeAutomations(around roomID: String) -> HomeAutomations? {
        guard let home, triggerIDs != nil, let room = room(id: roomID) else { return nil }
        let objects = home.accessories, owned = ownedActionSetIDs(in: home), pairs = breakPairs(in: home), shared = sharedActionSets(in: home)
        let changeable = owned.union(shared.keys)
        // One that a break makes two of is still one (F3i, Z11).
        let triggers = pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }
        let laters = home.triggers.filter { $0.name.contains(BreakNames.joint) }.map { (id: $0.uniqueIdentifier.uuidString, name: $0.name) }
        let purifiers = Self.purifierIDs(in: objects), airQuality = Self.airQualityIDs(in: objects)
        let purifierModes = Self.purifierModeIDs(in: objects)
        let devices = Dictionary(objects.flatMap { accessory in accessory.services.map { ($0.uniqueIdentifier.uuidString, accessory.name) } },
                               uniquingKeysWith: { first, _ in first })
        // Locks, doors and security systems, which are always said, and in words (P4, R2).
        func securing(_ sets: [HMActionSet]) -> [String: HomeAutomations.Securing] {
            var found: [String: HomeAutomations.Securing] = [:]
            for case let write as HMCharacteristicWriteAction<NSCopying> in sets.flatMap(\.actions) {
                guard let service = write.characteristic.service, let new = Self.securing(write, name: devices[service.uniqueIdentifier.uuidString]) else { continue }
                let id = service.uniqueIdentifier.uuidString
                // Set twice, by two scenes: the one that opens it counts.
                if found[id] == nil || new.isSecured != true { found[id] = new }
            }
            return found
        }
        func sorted(_ securing: [String: HomeAutomations.Securing]) -> [HomeAutomations.Securing] { securing.values.sorted { $0.text < $1.text } }
        // What a set writes to another device that has no step of its own (a thermostat), by name.
        func alsoSets(_ plan: TriggerPlan, _ securing: [String: HomeAutomations.Securing]) -> [HomeAutomations.Other] {
            plan.otherWrites.filter { id, _ in securing[id] == nil && !plan.writes.contains { $0.channelID == id } }
                .map { HomeAutomations.Other(serviceID: $0.key, text: "\(devices[$0.key] ?? String(localized: "a device")): \($0.value)") }
                .sorted { $0.text < $1.text }
        }
        // An action that sets no device (a shortcut), or one HomeKit can't trace to a device.
        func hasUnread(_ sets: [HMActionSet]) -> Bool {
            sets.contains { set in
                set.actions.contains { ($0 as? HMCharacteristicWriteAction<NSCopying>)?.characteristic.service?.accessory == nil }
            }
        }
        let automations = triggers.map { trigger in
            let id = trigger.uniqueIdentifier.uuidString, plan = Self.plan(of: trigger, room: objects, ownedSets: changeable)
            let events = (trigger as? HMEventTrigger)?.events
            var automation = HomeAutomations.Automation(
                id: id, name: trigger.name, isEnabled: trigger.isEnabled,
                draft: AutomationMapping.draft(from: plan, triggerID: id, airQuality: airQuality, purifiers: purifiers, purifierModes: purifierModes),
                sensorIDs: Set(plan.events.compactMap { if case .presence(let id, _) = $0 { id } else { nil } }),
                // One with a start this app can't show (people arriving) still has one.
                hasStart: events?.isEmpty != true)
            automation.starts = plan.events.compactMap { AutomationMapping.start($0, airQuality: airQuality) }
            automation.otherStarts = (events ?? []).filter { event in
                Self.event(event) { $0.service?.accessory != nil }.flatMap { AutomationMapping.start($0, airQuality: airQuality) } == nil
            }.map(Self.unsupportedName)
            automation.unusualStarts = (events ?? []).compactMap(Self.unusualStart)
            automation.limits = Self.limits(of: trigger)
            if let ends = (trigger as? HMEventTrigger)?.endEvents, !ends.isEmpty, ends.count > 1 || automation.draft.turnOffAfterMinutes == nil {
                automation.limits.append(HomeAutomations.endInHome)
            }
            let secured = securing(trigger.actionSets)
            automation.securing = sorted(secured)
            automation.alsoSets = alsoSets(plan, secured)
            automation.hasUnread = hasUnread(trigger.actionSets)
            automation.hasHomeActions = trigger.actionSets.first?.actionSetType == HMActionSetTypeTriggerOwned
            automation.hasOneScene = trigger.actionSets.count == 1 && pairs.groups[id] == nil
            // Not while it runs another besides, as one that's being moved does (F3o).
            if trigger.actionSets.count == 1, let set = trigger.actionSets.first?.uniqueIdentifier.uuidString, changeable.contains(set) {
                automation.sceneID = set
                automation.sharedWith = shared[set]?.first { $0 != id }
            }
            automation.canPair = Self.canPair(trigger) && plan.unsupported.isEmpty && plan.events.count == 1
            automation.inTheWay = pairs.inTheWay(of: trigger.name, among: laters.filter { $0.id != id })
            if let group = pairs.groups[id] {
                automation.draft = group.whole(automation.draft)
                automation.form = group.form
                automation.isEnabled = isOn(trigger, pairs, in: home)
            }
            return automation
        }
        var runBy: [String: [String]] = [:]
        for trigger in triggers {
            for set in trigger.actionSets { runBy[set.uniqueIdentifier.uuidString, default: []].append(trigger.uniqueIdentifier.uuidString) }
        }
        // Not an automation's own actions, which are listed with it.
        let scenes = home.actionSets.filter { $0.actionSetType != HMActionSetTypeTriggerOwned && !owned.contains($0.uniqueIdentifier.uuidString) }
            .map { set in
                var plan = TriggerPlan(name: set.name)
                Self.readActions(of: set, into: &plan) { $0.service?.accessory != nil }
                let id = set.uniqueIdentifier.uuidString, secured = securing([set])
                return HomeAutomations.Scene(id: id, name: set.name, steps: AutomationMapping.draft(from: plan, triggerID: nil).steps, runBy: runBy[id] ?? [],
                                             alsoSets: alsoSets(plan, secured), securing: sorted(secured), hasUnread: hasUnread([set]))
            }
        return HomeAutomations(automations: automations, scenes: scenes,
                               vocabulary: .home(around: room, rooms: rooms + [unassigned].compactMap(\.self), names: devices),
                               roomServiceIDs: Set(objects.filter { $0.room?.uniqueIdentifier.uuidString == roomID }
                                   .flatMap { $0.services.map(\.uniqueIdentifier.uuidString) }),
                               buttonNames: DeviceStarts.buttonNames(rooms + [unassigned].compactMap(\.self), here: roomID))
    }

    /// What an action does to a lock, a door or a security system; nil for anything else.
    static func securing(_ write: HMCharacteristicWriteAction<NSCopying>, name: String? = nil) -> HomeAutomations.Securing? {
        guard let kind = securingKind(write.characteristic) else { return nil }
        var target = number(write.targetValue)
        // A motorized door's position: 0 is closed, anything else is open.
        if write.characteristic.characteristicType == HMCharacteristicTypeTargetPosition { target = target.map { $0 == 0 ? 1 : 0 } }
        return .init(name: name ?? String(localized: "a device"), kind: kind, target: target, serviceID: write.characteristic.service?.uniqueIdentifier.uuidString)
    }

    /// Which of the things that keep a home secure this sets; nil for anything else.
    private static func securingKind(_ characteristic: HMCharacteristic) -> HomeAutomations.Securing.Kind? {
        switch characteristic.characteristicType {
        case HMCharacteristicTypeTargetLockMechanismState: .lock
        case HMCharacteristicTypeTargetDoorState: .door
        case HMCharacteristicTypeTargetPosition where characteristic.service?.serviceType == HMServiceTypeDoor: .door
        case HMCharacteristicTypeTargetSecuritySystemState: .alarm
        default: nil
        }
    }

    /// What keeps a trigger to fewer times than its start and conditions say.
    private static func limits(of trigger: HMTrigger) -> [String] {
        if let timer = trigger as? HMTimerTrigger {
            guard let recurrence = timer.recurrence else { return [HomeAutomations.once] }
            return recurrence == DateComponents(day: 1) ? [] : [String(localized: "its own repeat")]
        }
        guard let trigger = trigger as? HMEventTrigger else { return [String(localized: "a kind of automation this app doesn't know")] }
        return trigger.executeOnce ? [HomeAutomations.once] : []
    }

    private static func event(_ event: HMEvent, inRoom: (HMCharacteristic) -> Bool) -> TriggerPlan.Event? {
        if let change = event as? HMCharacteristicEvent<NSCopying> {
            let characteristic = change.characteristic
            guard inRoom(characteristic), let value = number(change.triggerValue) else { return nil }
            let id = characteristic.uniqueIdentifier.uuidString
            switch characteristic.characteristicType {
            case HMCharacteristicTypeOccupancyDetected, HMCharacteristicTypeMotionDetected:
                return .presence(characteristicID: id, detected: value != 0)
            case HMCharacteristicTypeInputEvent:
                return .button(characteristicID: id, press: Int(value))
            // A light, switch, outlet or fan turning on or off (F3b, R17).
            case HMCharacteristicTypePowerState, HMCharacteristicTypeActive:
                guard let service = characteristic.service, Self.powerStarts.contains(service.serviceType) else { return nil }
                return .power(serviceID: service.uniqueIdentifier.uuidString, on: value != 0)
            default:
                return nil
            }
        }
        if let range = event as? HMCharacteristicThresholdRangeEvent {
            guard inRoom(range.characteristic) else { return nil }
            return .threshold(characteristicID: range.characteristic.uniqueIdentifier.uuidString,
                              minimum: range.thresholdRange.minValue?.doubleValue,
                              maximum: range.thresholdRange.maxValue?.doubleValue)
        }
        if let calendar = event as? HMCalendarEvent {
            let parts = calendar.fireDateComponents
            // Only a daily time: a date or a weekday in it is something else.
            guard parts.year == nil, parts.month == nil, parts.day == nil, let hour = parts.hour else { return nil }
            return .calendar(TimeOfDay(hour: hour, minute: parts.minute ?? 0))
        }
        if let sun = event as? HMSignificantTimeEvent {
            let offset = sun.offset.map { ($0.hour ?? 0) * 60 + ($0.minute ?? 0) } ?? 0
            switch sun.significantEvent {
            case .sunrise: return .significant(.sunrise, offsetMinutes: offset)
            case .sunset: return .significant(.sunset, offsetMinutes: offset)
            default: return nil
            }
        }
        // Only the last of everyone in the home leaving (F3.33): anyone arriving, or some people only, is
        // still said as people arriving or leaving.
        if let presence = event as? HMPresenceEvent, presence.presenceEventType == .lastExit, presence.presenceUserType == .homeUsers {
            return .lastPersonLeaves
        }
        return nil
    }

    /// The services whose turning on or off this app reads as a start (F3b, R17).
    private static let powerStarts: Set<String> = [HMServiceTypeLightbulb, HMServiceTypeSwitch, HMServiceTypeOutlet,
                                                   HMServiceTypeFan, HMServiceTypeVentilationFan]

    /// One that `event` leaves out, which a row can still name (F3.29, T18).
    private static func unusualStart(_ event: HMEvent) -> HomeAutomations.UnusualStart? {
        guard let change = event as? HMCharacteristicEvent<NSCopying>, let service = change.characteristic.service else { return nil }
        let value = number(change.triggerValue)
        return switch change.characteristic.characteristicType {
        case HMCharacteristicTypeInputEvent where value == nil: .anyPress(buttonID: change.characteristic.uniqueIdentifier.uuidString)
        // 0 is contact, which is closed.
        case HMCharacteristicTypeContactState: value.map { .contact(sensorID: service.uniqueIdentifier.uuidString, open: $0 != 0) }
        default: nil
        }
    }

    private static func unsupportedName(of event: HMEvent) -> String {
        switch event {
        case is HMPresenceEvent: HomeAutomations.people
        case is HMLocationEvent: HomeAutomations.location
        default: String(localized: "a start set in Home")
        }
    }

    /// The services of these accessories that an automation's start and conditions read (31): a
    /// light or relay whose power starts it, a sensor it checks. Its actions aren't included.
    static func watchedServiceIDs(of trigger: HMTrigger, in accessories: Set<UUID>) -> Set<String> {
        guard let trigger = trigger as? HMEventTrigger else { return [] }
        var characteristics: [HMCharacteristic] = []
        for event in trigger.events + trigger.endEvents {
            if let change = event as? HMCharacteristicEvent<NSCopying> {
                characteristics.append(change.characteristic)
            } else if let range = event as? HMCharacteristicThresholdRangeEvent {
                characteristics.append(range.characteristic)
            }
        }
        if let predicate = trigger.predicate {
            characteristics += characteristicConstants(in: predicate)
        }
        return Set(characteristics.compactMap { characteristic in
            guard let service = characteristic.service, let accessory = service.accessory,
                  accessories.contains(accessory.uniqueIdentifier) else { return nil }
            return service.uniqueIdentifier.uuidString
        })
    }

    /// Every characteristic a predicate compares, wherever HomeKit put it in the expression.
    private static func characteristicConstants(in predicate: NSPredicate) -> [HMCharacteristic] {
        if let compound = predicate as? NSCompoundPredicate {
            return compound.subpredicates.compactMap { $0 as? NSPredicate }.flatMap(characteristicConstants)
        }
        guard let comparison = predicate as? NSComparisonPredicate else { return [] }
        return [comparison.leftExpression, comparison.rightExpression].flatMap(characteristicConstants)
    }

    private static func characteristicConstants(in expression: NSExpression) -> [HMCharacteristic] {
        switch expression.expressionType {
        case .constantValue:
            if let characteristic = expression.constantValue as? HMCharacteristic { return [characteristic] }
            if let array = expression.constantValue as? [Any] {
                return array.flatMap { item -> [HMCharacteristic] in
                    if let nested = item as? NSExpression { return characteristicConstants(in: nested) }
                    return (item as? HMCharacteristic).map { [$0] } ?? []
                }
            }
            return []
        case .aggregate:
            return (expression.collection as? [NSExpression] ?? []).flatMap(characteristicConstants)
        case .function:
            // `operand` and `arguments` are defined for a function expression only.
            return ([expression.operand] + (expression.arguments ?? [])).flatMap(characteristicConstants)
        default:
            return []
        }
    }

    /// The room's air purifier services, by UUID (17b).
    static func purifierIDs(in accessories: [HMAccessory]) -> Set<String> {
        Set(accessories.flatMap(\.services).filter { $0.serviceType == HMServiceTypeAirPurifier }.map(\.uniqueIdentifier.uuidString))
    }

    /// The room's air purifiers with Auto / Manual (`TargetAirPurifierState`), by service UUID (17c).
    static func purifierModeIDs(in accessories: [HMAccessory]) -> Set<String> {
        Set(accessories.flatMap(\.services).filter { service in
            service.serviceType == HMServiceTypeAirPurifier
                && service.characteristics.contains { $0.characteristicType == HMCharacteristicTypeTargetAirPurifierState }
        }.map(\.uniqueIdentifier.uuidString))
    }

    /// The room's air quality characteristics, by UUID (17).
    static func airQualityIDs(in accessories: [HMAccessory]) -> Set<String> {
        Set(accessories.flatMap(\.services).flatMap(\.characteristics)
            .filter { $0.characteristicType == HMCharacteristicTypeAirQuality }.map(\.uniqueIdentifier.uuidString))
    }

    /// The characteristics a condition may compare: the room's light level, temperature and
    /// humidity readings, its contact sensors (F3f, X4), its occupancy sensors (F3g, S8), its motion
    /// sensors (F30, M10) and its televisions' power (N5).
    static func conditionCharacteristics(in accessories: [HMAccessory]) -> [HMCharacteristic] {
        accessories.flatMap(\.services).flatMap(\.characteristics).filter {
            [HMCharacteristicTypeCurrentLightLevel, HMCharacteristicTypeCurrentTemperature,
             HMCharacteristicTypeCurrentRelativeHumidity, HMCharacteristicTypeContactState, HMCharacteristicTypeOccupancyDetected, HMCharacteristicTypeMotionDetected].contains($0.characteristicType) || isTelevisionPower($0)
        }
    }

    /// Whether a TV is on. Many other services have the same characteristic.
    static func isTelevisionPower(_ characteristic: HMCharacteristic) -> Bool {
        characteristic.characteristicType == HMCharacteristicTypeActive && characteristic.service?.serviceType == HMServiceTypeTelevision
            && characteristic.service?.accessory.map(isTelevision) == true
    }

    /// An Apple TV and a receiver can have a television's service too. A condition on one of those stays
    /// as it was set in Home.
    nonisolated static func isTelevision(_ accessory: HMAccessory) -> Bool {
        Device.MediaHardware(manufacturer: accessory.manufacturer, model: accessory.model) != .appleTV
            && accessory.category.categoryType != HMAccessoryCategoryTypeAudioReceiver
    }

    /// The conditions a HomeKit predicate stands for, only when the predicate this app would build
    /// for them reads exactly the same; nil when any part doesn't match. A time window is itself
    /// two comparisons joined by AND, so in an AND two neighbouring parts may read as one window.
    static func predicates(matching predicate: NSPredicate, characteristics: [HMCharacteristic]) -> [TriggerPlan.Predicate]? {
        if let single = match(predicate, characteristics: characteristics) { return [single] }
        guard let compound = predicate as? NSCompoundPredicate, compound.compoundPredicateType == .and else { return nil }
        let parts = compound.subpredicates.compactMap { $0 as? NSPredicate }
        guard parts.count == compound.subpredicates.count else { return nil }
        var all: [TriggerPlan.Predicate] = []
        var index = 0
        while index < parts.count {
            if let matched = predicates(matching: parts[index], characteristics: characteristics) {
                all += matched
                index += 1
            } else if index + 1 < parts.count,
                      let window = match(NSCompoundPredicate(andPredicateWithSubpredicates: [parts[index], parts[index + 1]]),
                                         characteristics: characteristics) {
                all.append(window)
                index += 2
            } else {
                return nil
            }
        }
        return all
    }

    /// Every condition in a predicate: those this app reads, and each top-level part it can't
    /// read kept as `.preserved` (the whole predicate when it isn't an AND), so a condition set in
    /// Home or another app never stops the rest from being edited (12b).
    static func conditions(of predicate: NSPredicate, characteristics: [HMCharacteristic]) -> [TriggerPlan.Predicate] {
        if let all = predicates(matching: predicate, characteristics: characteristics) { return all }
        guard let compound = predicate as? NSCompoundPredicate, compound.compoundPredicateType == .and,
              compound.subpredicates.allSatisfy({ $0 is NSPredicate }) else {
            return [.preserved(index: -1, fingerprint: canonical(predicate))]
        }
        let parts = compound.subpredicates.compactMap { $0 as? NSPredicate }
        var all: [TriggerPlan.Predicate] = []
        var index = 0
        while index < parts.count {
            if let matched = predicates(matching: parts[index], characteristics: characteristics) {
                all += matched
                index += 1
            } else if index + 1 < parts.count,
                      let window = match(NSCompoundPredicate(andPredicateWithSubpredicates: [parts[index], parts[index + 1]]),
                                         characteristics: characteristics) {
                all.append(window)
                index += 2
            } else {
                all.append(.preserved(index: index, fingerprint: canonical(parts[index])))
                index += 1
            }
        }
        return all
    }

    /// The part of the trigger's predicate a `.preserved` condition stands for, only while it
    /// still reads as it did when opened.
    static func preservedPart(index: Int, fingerprint: String, of original: NSPredicate?) -> NSPredicate? {
        guard let original else { return nil }
        let part: NSPredicate?
        if index < 0 {
            part = original
        } else if let compound = original as? NSCompoundPredicate, compound.compoundPredicateType == .and,
                  index < compound.subpredicates.count {
            part = compound.subpredicates[index] as? NSPredicate
        } else {
            part = nil
        }
        return part.flatMap { canonical($0) == fingerprint ? $0 : nil }
    }

    private static func match(_ predicate: NSPredicate, characteristics: [HMCharacteristic]) -> TriggerPlan.Predicate? {
        let form = canonical(predicate)
        // Two conditions this app can't read in full look the same, so neither is taken for one it can.
        guard !form.contains(unread) else { return nil }
        var candidates: [TriggerPlan.Predicate] = [.presence(atHome: true), .presence(atHome: false), .dark(true), .dark(false)]
        let dates = dateComponents(in: predicate)
        if dates.count == 2, let from = time(dates[0]), let to = time(dates[1]) {
            candidates.append(.between(from, to))
        }
        for value in numbers(in: predicate) {
            for characteristic in characteristics {
                if characteristic.characteristicType == HMCharacteristicTypeContactState {
                    if value == 0 || value == 1, let service = characteristic.service { candidates.append(.contact(serviceID: service.uniqueIdentifier.uuidString, open: value == 1)) }
                    continue
                }
                if isTelevisionPower(characteristic) {
                    if value == 0 || value == 1, let service = characteristic.service { candidates.append(.television(serviceID: service.uniqueIdentifier.uuidString, on: value == 1)) }
                    continue
                }
                let id = characteristic.uniqueIdentifier.uuidString
                if characteristic.characteristicType == HMCharacteristicTypeOccupancyDetected {
                    if value == 0 || value == 1 { candidates.append(value == 1 ? .occupied(id: id) : .vacant(id: id)) }
                    continue
                }
                // Only "no motion": motion as a condition is kept as it's set in Home.
                if characteristic.characteristicType == HMCharacteristicTypeMotionDetected {
                    if value == 0 { candidates.append(.noMotion(id: id)) }
                    continue
                }
                for orEqual in [false, true] {
                    candidates += [.characteristic(id: id, above: true, value: value, orEqual: orEqual), .characteristic(id: id, above: false, value: value, orEqual: orEqual)]
                }
            }
        }
        let byID = Dictionary(characteristics.map { ($0.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        return candidates.first { self.predicate($0, characteristics: byID).map(canonical) == form }
    }

    /// A predicate written out by value. `predicateFormat` prints objects such as date components
    /// by address, so two equal predicates built apart never read the same through it. Nothing here
    /// may hold an address: a suggestion compares it after the app was closed and opened (P4, T6).
    static func canonical(_ predicate: NSPredicate) -> String {
        if let compound = predicate as? NSCompoundPredicate {
            let parts = compound.subpredicates.map { ($0 as? NSPredicate).map(canonical) ?? "\($0)" }
            return "(\(compound.compoundPredicateType.rawValue): " + parts.joined(separator: ", ") + ")"
        }
        if let comparison = predicate as? NSComparisonPredicate {
            return "[\(canonical(comparison.leftExpression)) \(comparison.predicateOperatorType.rawValue).\(comparison.comparisonPredicateModifier.rawValue).\(comparison.options.rawValue) \(canonical(comparison.rightExpression))]"
        }
        return stable(predicate.predicateFormat)
    }

    private static let unread = BreakPairs.unread

    /// What something prints, unless that has an address in it, which is another one each launch.
    private static func stable(_ text: String, _ kind: String = "text") -> String {
        text.contains(/0x[0-9a-fA-F]+/) ? "\(unread)\(kind))" : text
    }

    private static func canonical(_ expression: NSExpression) -> String {
        switch expression.expressionType {
        case .constantValue: return canonical(value: expression.constantValue)
        case .aggregate: return "{" + (expression.collection as? [NSExpression] ?? []).map(canonical).joined(separator: ", ") + "}"
        case .function: return expression.function + "(" + (expression.arguments ?? []).map(canonical).joined(separator: ", ") + ")"
        case .keyPath: return "#" + expression.keyPath
        default: return stable(expression.description)
        }
    }

    private static func canonical(value: Any?) -> String {
        switch value {
        case nil: return "nil"
        case let parts as NSDateComponents:
            let components = parts as DateComponents
            return "time(\(components.hour ?? -1):\(components.minute ?? -1) w\(components.weekday ?? -1))"
        case let characteristic as HMCharacteristic: return "characteristic(\(characteristic.uniqueIdentifier.uuidString))"
        case let number as NSNumber: return "n(\(number.doubleValue))"
        case let array as [Any]: return "[" + array.map { ($0 as? NSExpression).map(canonical) ?? canonical(value: $0) }.joined(separator: ", ") + "]"
        case let event as HMSignificantTimeEvent:
            return "sun(\(event.significantEvent.rawValue) \(event.offset?.hour ?? 0):\(event.offset?.minute ?? 0))"
        case let event as HMPresenceEvent: return "presence(\(event.presenceEventType.rawValue) \(event.presenceUserType.rawValue))"
        case let object?: return stable(String(describing: object), "\(type(of: object))")
        }
    }

    private static func dateComponents(in predicate: NSPredicate) -> [DateComponents] {
        constants(in: predicate).compactMap { ($0 as? NSDateComponents).map { $0 as DateComponents } ?? ($0 as? DateComponents) }
    }

    private static func numbers(in predicate: NSPredicate) -> [Double] {
        constants(in: predicate).compactMap { ($0 as? NSNumber)?.doubleValue }
    }

    /// Every constant value in a predicate's comparisons, in order.
    private static func constants(in predicate: NSPredicate) -> [Any] {
        if let compound = predicate as? NSCompoundPredicate {
            return compound.subpredicates.compactMap { $0 as? NSPredicate }.flatMap(constants)
        }
        guard let comparison = predicate as? NSComparisonPredicate else { return [] }
        return [comparison.leftExpression, comparison.rightExpression].flatMap(constants)
    }

    private static func constants(in expression: NSExpression) -> [Any] {
        switch expression.expressionType {
        case .constantValue:
            if let array = expression.constantValue as? [Any] { return array.flatMap { ($0 as? NSExpression).map(constants) ?? [$0] } }
            return expression.constantValue.map { [$0] } ?? []
        case .aggregate:
            return (expression.collection as? [NSExpression] ?? []).flatMap(constants)
        default:
            return []
        }
    }

    private static func time(_ parts: DateComponents) -> TimeOfDay? {
        guard let hour = parts.hour else { return nil }
        return TimeOfDay(hour: hour, minute: parts.minute ?? 0)
    }

    // MARK: Building

    /// HomeKit's predicate for conditions; nil for none. Nil also if a characteristic is gone,
    /// which the caller treats as a failure (`ok` false).
    /// `original`: the trigger's predicate now, for the conditions kept as set in Home.
    static func predicate(_ plans: [TriggerPlan.Predicate], characteristics: [String: HMCharacteristic],
                          original: NSPredicate? = nil) -> (NSPredicate?, ok: Bool) {
        var parts: [NSPredicate] = []
        for plan in plans {
            let part: NSPredicate? = if case .preserved(let index, let fingerprint) = plan {
                preservedPart(index: index, fingerprint: fingerprint, of: original)
            } else {
                predicate(plan, characteristics: characteristics)
            }
            guard let part else { return (nil, false) }
            parts.append(part)
        }
        switch parts.count {
        case 0: return (nil, true)
        case 1: return (parts[0], true)
        default: return (NSCompoundPredicate(andPredicateWithSubpredicates: parts), true)
        }
    }

    private static func predicate(_ plan: TriggerPlan.Predicate, characteristics: [String: HMCharacteristic]) -> NSPredicate? {
        switch plan {
        case .between(let from, let to):
            return HMEventTrigger.predicateForEvaluatingTriggerOccurringBetweenDate(
                with: DateComponents(hour: from.hour, minute: from.minute), secondDateWith: DateComponents(hour: to.hour, minute: to.minute))
        case .dark(let dark):
            let sunrise = HMSignificantTimeEvent(significantEvent: .sunrise, offset: nil)
            let sunset = HMSignificantTimeEvent(significantEvent: .sunset, offset: nil)
            return HMEventTrigger.predicate(forEvaluatingTriggerOccurringBetweenSignificantEvent: dark ? sunset : sunrise,
                                            secondSignificantEvent: dark ? sunrise : sunset)
        case .presence(let atHome):
            return HMEventTrigger.predicateForEvaluatingTrigger(
                withPresence: HMPresenceEvent(presenceEventType: atHome ? .atHome : .notAtHome, presenceUserType: .homeUsers))
        case .characteristic(let id, let above, let value, let orEqual):
            guard let characteristic = characteristics[id] else { return nil }
            let relation: NSComparisonPredicate.Operator = orEqual ? (above ? .greaterThanOrEqualTo : .lessThanOrEqualTo) : above ? .greaterThan : .lessThan
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: relation, toValue: NSNumber(value: value))
        case .contact(let serviceID, let open):
            // By its service, as its squircle has it.
            guard let characteristic = characteristics.values.first(where: {
                $0.service?.uniqueIdentifier.uuidString == serviceID && $0.characteristicType == HMCharacteristicTypeContactState
            }) else { return nil }
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: .equalTo, toValue: NSNumber(value: open ? 1 : 0))
        case .occupied(let id):
            guard let characteristic = characteristics[id], characteristic.characteristicType == HMCharacteristicTypeOccupancyDetected else { return nil }
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: .equalTo, toValue: NSNumber(value: 1))
        case .vacant(let id):
            guard let characteristic = characteristics[id], characteristic.characteristicType == HMCharacteristicTypeOccupancyDetected else { return nil }
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: .equalTo, toValue: NSNumber(value: 0))
        case .noMotion(let id):
            guard let characteristic = characteristics[id], characteristic.characteristicType == HMCharacteristicTypeMotionDetected else { return nil }
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: .equalTo, toValue: NSNumber(value: 0))
        case .television(let serviceID, let on):
            guard let characteristic = characteristics.values.first(where: {
                $0.service?.uniqueIdentifier.uuidString == serviceID && isTelevisionPower($0)
            }) else { return nil }
            return HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: .equalTo, toValue: NSNumber(value: on ? 1 : 0))
        case .preserved:
            return nil
        }
    }

    /// HomeKit events for a plan's events; nil if a characteristic is gone or can't notify (HomeKit
    /// throws an exception for one that can't, so it's checked first).
    static func events(_ plans: [TriggerPlan.Event], characteristics: [String: HMCharacteristic]) -> [HMEvent]? {
        var events: [HMEvent] = []
        for plan in plans {
            func notifying(_ id: String) -> HMCharacteristic? {
                characteristics[id].flatMap {
                    $0.properties.contains(HMCharacteristicPropertySupportsEventNotification) ? $0 : nil
                }
            }
            switch plan {
            case .presence(let id, let detected):
                guard let characteristic = notifying(id) else { return nil }
                let value: NSNumber = characteristic.characteristicType == HMCharacteristicTypeMotionDetected
                    ? NSNumber(value: detected) : NSNumber(value: detected ? 1 : 0)
                events.append(HMCharacteristicEvent(characteristic: characteristic, triggerValue: value as NSCopying))
            case .button(let id, let press):
                guard let characteristic = notifying(id) else { return nil }
                events.append(HMCharacteristicEvent(characteristic: characteristic, triggerValue: NSNumber(value: press) as NSCopying))
            case .power(let serviceID, let on):
                // By its service, as a step names it: its own power is what's watched (F3b, R17).
                guard let characteristic = characteristics.values.first(where: {
                    $0.service?.uniqueIdentifier.uuidString == serviceID
                        && [HMCharacteristicTypePowerState, HMCharacteristicTypeActive].contains($0.characteristicType)
                }), characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) else { return nil }
                let value: NSNumber = characteristic.characteristicType == HMCharacteristicTypePowerState
                    ? NSNumber(value: on) : NSNumber(value: on ? 1 : 0)
                events.append(HMCharacteristicEvent(characteristic: characteristic, triggerValue: value as NSCopying))
            case .threshold(let id, let minimum, let maximum):
                guard let characteristic = notifying(id) else { return nil }
                let range: HMNumberRange
                switch (minimum, maximum) {
                case (let low?, let high?): range = HMNumberRange(minValue: NSNumber(value: low), maxValue: NSNumber(value: high))
                case (let low?, nil): range = HMNumberRange(minValue: NSNumber(value: low))
                case (nil, let high?): range = HMNumberRange(maxValue: NSNumber(value: high))
                case (nil, nil): return nil
                }
                events.append(HMCharacteristicThresholdRangeEvent(characteristic: characteristic, thresholdRange: range))
            case .calendar(let time):
                events.append(HMCalendarEvent(fire: DateComponents(hour: time.hour, minute: time.minute)))
            case .significant(let sun, let offset):
                let components: DateComponents? = offset == 0 ? nil : DateComponents(hour: offset / 60, minute: offset % 60)
                events.append(HMSignificantTimeEvent(significantEvent: sun == .sunrise ? .sunrise : .sunset, offset: components))
            case .duration(let seconds):
                events.append(HMDurationEvent(duration: TimeInterval(seconds)))
            case .lastPersonLeaves:
                events.append(HMPresenceEvent(presenceEventType: .lastExit, presenceUserType: .homeUsers))
            }
        }
        return events
    }

    // MARK: Saving (A7)

    /// Creates or changes the automation from the draft, in the room `roomID`, then turns it on
    /// or leaves it off. A new automation's action set, trigger and link are made in that order and
    /// taken away again if a later step fails, so nothing half-made stays in the home.
    /// An automation a break divides is several (F3i): what's asked for is all of it, by the first's ID, and
    /// `form` says which breaks divide it, or nil for as it is now.
    /// `sharing`: a new one runs this scene of the accent lights' automation, which isn't written (F3o).
    func saveAutomation(_ draft: AutomationDraft, enable: Bool, form: BreakForm? = nil, sharing share: SceneShare? = nil, roomID: String) async -> AutomationSaveResult {
        guard let home, let room = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }) else {
            return .failed(String(localized: "The room isn't in the home."))
        }
        guard draft.unsupported.isEmpty, !draft.changesOtherRooms else {
            return .failed(String(localized: "Change this automation in the Home app."))
        }
        let purifiers = Self.purifierIDs(in: room.accessories)
        let plan = AutomationMapping.plan(for: draft, airQuality: Self.airQualityIDs(in: room.accessories), purifiers: purifiers)
        guard LockWrites.allows(plan.writes) else { return .failed(LockWrites.Refused().localizedDescription) }
        let name = plan.name
        forgetBreakPairs()
        let pairs = breakPairs(in: home), ids = draft.triggerID.map(pairs.ids) ?? []
        let others = home.triggers.filter { !ids.contains($0.uniqueIdentifier.uuidString) }
        if others.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            return .failed(String(localized: "Another automation is named \(name)."))
        }

        // The room's own services and characteristics, by UUID.
        var services: [String: HMService] = [:]
        var characteristics: [String: HMCharacteristic] = [:]
        for accessory in room.accessories {
            for service in accessory.services {
                services[service.uniqueIdentifier.uuidString] = service
                for characteristic in service.characteristics {
                    characteristics[characteristic.uniqueIdentifier.uuidString] = characteristic
                }
            }
        }
        guard let events = Self.events(plan.events, characteristics: characteristics),
              let endEvents = Self.events(plan.endEvents, characteristics: characteristics) else {
            return .failed(String(localized: "A device it needs isn't in this room any more."))
        }
        let there = ids.compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }, existing = there.first
        let airQuality = Self.airQualityIDs(in: room.accessories)
        let now = existing.map { trigger in
            let draft = AutomationMapping.draft(from: Self.plan(of: trigger, room: room.accessories, ownedSets: []), triggerID: draft.triggerID, airQuality: airQuality)
            return pairs.groups[trigger.uniqueIdentifier.uuidString]?.whole(draft) ?? draft
        }
        let chosen = StandardSetStore.shared.choices(in: roomID).breaks
        // Only a bedroom with a timeline has breaks to divide by.
        let bedtimes = StandardSetStore.shared.bedtimes
        let isBedroom = draft.conditions.contains(where: \.isBreak) && self.room(id: roomID).flatMap { snapshot in
            homeAutomations(around: roomID).map { StandardRoom.isBedroom(snapshot, RoomNight.of(snapshot, in: $0, bedtimes)) }
        } == true
        let form = BreakForm.saving(draft, over: now, now: draft.triggerID.map(pairs.form) ?? .one, asked: form,
                                    canPair: existing.map(Self.canPair) ?? true, divides: isBedroom) { id in chosen.first { $0.id == id }?.label }
        let save = PartsSave(room: room.accessories, characteristics: characteristics, draft: draft, plan: plan, there: there, form: form,
                             purifiers: purifiers, airQuality: airQuality)
        let written: PartsWrite?
        do { written = try partsWrite(save, pairs, in: home) } catch { return .failed(error.localizedDescription) }
        guard let parts = written else {
            return .failed(String(localized: "Its conditions changed in the Home app, or a sensor they need isn't in this room any more. Open it again."))
        }
        let predicate = parts.firstPredicate
        guard let writes = Self.writeActions(plan.writes, services: services) else {
            return .failed(String(localized: "A device it sets isn't in this room any more."))
        }
        let recurrences = plan.weekdays.map { $0.map { DateComponents(weekday: $0) } }
        var owner: HMTrigger?, shared: HMActionSet?
        if let share {
            guard draft.triggerID == nil, let found = sceneOwner(share, in: home), SharedScene.isPair([draft.start], Self.starts(of: found.trigger, in: home)) else {
                return .failed(Self.notShareable)
            }
            (owner, shared) = found
        }
        let before = Set(home.triggers.map(\.uniqueIdentifier.uuidString))

        let result: AutomationSaveResult
        if draft.triggerID != nil {
            guard let trigger = existing else {
                return .failed(String(localized: "The automation is no longer in the home."))
            }
            let id = trigger.uniqueIdentifier.uuidString
            if let both = sharedActionSets(in: home).values.first(where: { $0.contains(id) }), let other = home.triggers.first(where: { both.contains($0.uniqueIdentifier.uuidString) && $0 != trigger }),
               let why = SharedScene.whyNoStart(draft.start, was: Self.starts(of: trigger, in: home), other: Self.starts(of: other, in: home)) { return .failed(why) }
            let owned = changeableActionSetIDs(in: home)
            let before = Self.plan(of: trigger, room: room.accessories, ownedSets: owned)
            guard before.unsupported.isEmpty, !before.changesOtherRooms else {
                return .failed(String(localized: "Change this automation in the Home app."))
            }
            let set = trigger.actionSets.first
            // Only its hours or conditions change: a scene this app didn't make stays exactly as it is, also
            // where a step doesn't show all of it (F3.14, A1).
            var asked = AutomationMapping.keepingActions(plan, of: before, for: draft, purifiers: purifiers, purifierModes: Self.purifierModeIDs(in: room.accessories))
            let ownsSet = set.map {
                ActionSetOwnership.canChange(setID: $0.uniqueIdentifier.uuidString,
                                             isTriggerOwned: $0.actionSetType == HMActionSetTypeTriggerOwned, owned: owned)
            } ?? false
            // Refuse before writing anything, rather than save part of it and say it's saved.
            if let reason = ActionSetOwnership.unappliedChange(from: before, to: asked, isTimer: trigger is HMTimerTrigger,
                                                               ownsActions: ownsSet, hasActionSet: set != nil,
                                                               purifiers: purifiers) {
                return .failed(reason)
            }
            asked.predicates = parts.first.predicates
            if parts.isPlain {
                result = await update(trigger, from: before, to: asked, events: events, endEvents: endEvents, predicate: predicate,
                                      recurrences: recurrences, writes: writes, renamesSet: ownsSet, enable: enable)
            } else {
                let asked = asked, isOurs = set.map { isOurs($0, in: home) } ?? false
                result = await write(parts, save, first: trigger, in: home, isOurs: isOurs, enable: enable) { [weak self] journal in
                    // Never a set only Home may change, so nothing moves here.
                    _ = try await self?.writeScene(of: trigger, from: before, to: asked, writes: writes, renamesSet: ownsSet, journal: journal)
                }
            }
        } else {
            let made = await create(parts.first, in: home, events: events, endEvents: endEvents, predicate: predicate,
                                    recurrences: recurrences, writes: writes, sharing: shared, enable: enable && parts.isPlain)
            if !parts.isPlain, case .saved(let id, let setID) = made, let first = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == id }) {
                result = await addParts(parts, save, to: first, setID: setID, before: before, madeScene: shared == nil, in: home, enable: enable)
            } else {
                result = made
            }
        }
        forgetBreakPairs()
        if let share, let owner, let shared {
            let result = await finishSharing(result, share, owner, shared, before: before, in: home)
            rebuildAfterOwnChange()
            return result
        }
        if case .saved = result { Log.debug("automation saved") } else { Log.debug("automation not saved") }
        // The app's own from now on, so it reads right at once; it's stored with its summary.
        if let made = result.madeActionSet, let trigger = result.savedTrigger ?? draft.triggerID {
            noteMade(madeSets(in: home).filter { $0.id == made && $0.trigger == trigger })
            recordedActionSets[made] = trigger
        }
        rebuildAfterOwnChange()
        return result
    }

    /// The later automations of a new one with a break (F3i). It isn't on until they're there, and all of it
    /// goes again when HomeKit refuses one.
    private func addParts(_ parts: PartsWrite, _ save: PartsSave, to first: HMTrigger, setID: String?, before: Set<String>, madeScene: Bool, in home: HMHome, enable: Bool) async -> AutomationSaveResult {
        let message: String
        switch await write(parts, save, first: first, in: home, isOurs: true, enable: enable) {
        case .saved(let id, _): return .saved(triggerID: id, actionSetID: setID)
        case .failed(let text), .refused(let text), .partly(let text, _): message = text
        }
        // Any later one that couldn't be taken away again goes with it. Only what this save made: the accent
        // lights' automation can run the scene too, and then the scene stays (F3o).
        let set = setID.flatMap { id in home.actionSets.first { $0.uniqueIdentifier.uuidString == id } }
        let made = takeAway(first, set, before: before, in: home)
        for trigger in made { try? await home.removeTrigger(trigger) }
        if madeScene, let set { try? await home.removeActionSet(set) }
        let left = home.triggers.first(where: made.contains)?.name, scene = !madeScene ? nil : home.actionSets.first { $0 == set }?.name
        return left == nil && scene == nil ? .failed(message) : AutomationSaveText.notMade(error: message, leftAutomation: left, leftScene: scene)
    }

    /// What a save made, to take away again.
    func takeAway(_ first: HMTrigger, _ set: HMActionSet?, before: Set<String>, in home: HMHome) -> [HMTrigger] {
        let ids = SharedScene.madeBySave(first: first.uniqueIdentifier.uuidString,
                                         home.triggers.map { trigger in (trigger.uniqueIdentifier.uuidString, set.map(trigger.actionSets.contains) == true) }, before: before)
        return home.triggers.filter { ids.contains($0.uniqueIdentifier.uuidString) }
    }

    /// Whether saving this would move the actions of an automation made in Home into a scene
    /// (`moveActions`), asked before the save (P4, T7). Reads only.
    func movesActions(saving draft: AutomationDraft, roomID: String) -> Bool {
        guard let home, let room = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == roomID }),
              let id = draft.triggerID.map(breakPairs(in: home).first),
              let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == id }) else { return false }
        let plan = AutomationMapping.plan(for: draft, airQuality: Self.airQualityIDs(in: room.accessories), purifiers: Self.purifierIDs(in: room.accessories))
        return ActionSetOwnership.movesActions(isTriggerOwned: trigger.actionSets.first?.actionSetType == HMActionSetTypeTriggerOwned,
                                               from: Self.plan(of: trigger, room: room.accessories, ownedSets: changeableActionSetIDs(in: home)), to: plan)
    }

    /// Takes away an automation this app made, and the actions it made for it (P4, Undo). Any
    /// other scene it runs stays.
    func removeAutomation(triggerID: String, actionSetID: String?) async -> AutomationRemoval {
        guard let home else { return .missing }
        forgetBreakPairs()
        let pairs = breakPairs(in: home), parts = pairs.ids(of: triggerID).compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
        guard let trigger = parts.first else { return .missing }
        let removable = ActionSetOwnership.removable(
            trigger.actionSets.map { ($0.uniqueIdentifier.uuidString, $0.actionSetType == HMActionSetTypeTriggerOwned) },
            recorded: ownedActionSetIDs(in: home).union([actionSetID].compactMap(\.self)),
            // A break's automations are one here (F3i, Z4b).
            triggersPerSet: Dictionary(pairs.once(home.triggers) { $0.uniqueIdentifier.uuidString }.flatMap { $0.actionSets.map { ($0.uniqueIdentifier.uuidString, 1) } }, uniquingKeysWith: +))
        let sets = trigger.actionSets.filter { removable.contains($0.uniqueIdentifier.uuidString) }
        defer { rebuildAfterOwnChange() }
        if let why = await removeParts(parts, in: home) {
            Log.debug("automation not removed: \(why)")
            return .failed(why)
        }
        var left: String?
        for set in sets {
            do { try await home.removeActionSet(set) } catch { left = set.name }
        }
        Log.debug("automation removed\(left == nil ? "" : ", its scene stayed")")
        return .removed(leftScene: left)
    }

    /// A new automation that runs a scene there is (F3a, T7). The scene is only attached: nothing in
    /// it is read into a copy, written or renamed, and a failed save takes away the trigger alone.
    func saveAutomation(_ draft: AutomationDraft, running sceneID: String, roomID: String) async -> AutomationSaveResult {
        guard let home, home.rooms.contains(where: { $0.uniqueIdentifier.uuidString == roomID }) else {
            return .failed(String(localized: "The room isn't in the home."))
        }
        guard draft.triggerID == nil, case .time(let time) = draft.start, time.isValid else { return .failed(String(localized: "It needs a time to start at.")) }
        guard let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == sceneID }), set.actionSetType != HMActionSetTypeTriggerOwned else {
            return .failed(String(localized: "The scene is no longer in the home."))
        }
        // This app would take a scene it made for an automation for that one's own actions.
        guard !recordedActionSetIDs.contains(sceneID), !changeableActionSetIDs(in: home).contains(sceneID) else {
            return .failed(String(localized: "This app keeps an automation’s actions in \(set.name). Pick another scene."))
        }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !home.triggers.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            return .failed(String(localized: "Another automation is named \(name)."))
        }
        let triggers = Set(home.triggers.map(\.uniqueIdentifier))
        /// HomeKit can say no and have done it.
        func made() -> HMTrigger? { home.triggers.first { !triggers.contains($0.uniqueIdentifier) && $0.name == name } }
        defer { rebuildAfterOwnChange() }
        do {
            let new = HMEventTrigger(name: name, events: [HMCalendarEvent(fire: DateComponents(hour: time.hour, minute: time.minute))],
                                     end: nil, recurrences: nil, predicate: nil)
            try await home.addTrigger(new)
            // Before it runs it, so it's never read as this app's own (F3.14).
            attachMade(new, to: set)
            try await new.addActionSet(set)
            try await new.enable(true)
            Log.debug("automation for a scene saved")
            return .saved(triggerID: new.uniqueIdentifier.uuidString, actionSetID: nil)
        } catch {
            if let trigger = made() { try? await home.removeTrigger(trigger) }
            return AutomationSaveText.notMade(error: error.localizedDescription, leftAutomation: made()?.name, leftScene: nil)
        }
    }

    /// Takes away the trigger and nothing else, whatever this app knows about the scene it runs (F3a, T7).
    func removeAutomationOnly(triggerID: String) async -> AutomationRemoval {
        guard let home else { return .missing }
        forgetBreakPairs()
        let parts = breakPairs(in: home).ids(of: triggerID).compactMap { id in home.triggers.first { $0.uniqueIdentifier.uuidString == id } }
        guard !parts.isEmpty else { return .missing }
        defer { rebuildAfterOwnChange() }
        if let why = await removeParts(parts, in: home) { return .failed(why) }
        return .removed(leftScene: nil)
    }

    /// A scene's new name (F3c, N3), and nothing else about it. HomeKit has the last word, and its
    /// reason is what's said.
    func renameScene(_ id: String, to name: String) async -> String? {
        guard let home, let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == id }) else { return String(localized: "This scene isn’t in the home any more.") }
        guard set.actionSetType == HMActionSetTypeUserDefined else { return String(localized: "This is one of Apple Home’s own scenes, so its name stays.") }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Its own name isn't in its way: only one of them is left out, in case another is called the same.
        var taken = Self.namesInUse(home)
        if let own = taken.firstIndex(of: set.name) { taken.remove(at: own) }
        if let problem = SceneNames.problem(name, taken: taken) { return problem }
        guard name != set.name else { return nil }
        defer { rebuildAfterOwnChange() }
        do {
            try await set.updateName(name)
            return nil
        } catch {
            // HomeKit can say no and have done it.
            if set.name == name { return nil }
            Log.debug("scene not renamed: \(error.localizedDescription)")
            return error.localizedDescription
        }
    }

    /// The write actions for a plan's writes, each fitted to its characteristic's range; nil if a
    /// service or its characteristic is missing.
    static func writeActions(_ writes: [TriggerPlan.Write], services: [String: HMService])
        -> [(characteristic: HMCharacteristic, value: NSNumber)]? {
        var actions: [(characteristic: HMCharacteristic, value: NSNumber)] = []
        for write in writes {
            guard let service = services[write.channelID] else { return nil }
            // A color HomeKit won't take from an automation (not writable) is left out rather
            // than refused at save (15b).
            if [.hue, .saturation, .kelvin].contains(write.field) {
                let type = write.field == .hue ? HMCharacteristicTypeHue
                    : write.field == .saturation ? HMCharacteristicTypeSaturation : HMCharacteristicTypeColorTemperature
                guard let field = characteristic(type, in: service), field.properties.contains(HMCharacteristicPropertyWritable) else {
                    Log.debug("automation save: left out a color the light doesn't take")
                    continue
                }
            }
            switch write.field {
            case .power:
                guard let characteristic = power(service) else { return nil }
                let value = characteristic.characteristicType == HMCharacteristicTypePowerState
                    ? NSNumber(value: write.value != 0) : NSNumber(value: write.value != 0 ? 1 : 0)
                actions.append((characteristic, value))
            case .level:
                guard let characteristic = level(service) else { return nil }
                actions.append((characteristic, fitted(write.value, to: characteristic)))
            case .hue:
                guard let characteristic = characteristic(HMCharacteristicTypeHue, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: min(max(write.value, 0), 360))))
            case .saturation:
                guard let characteristic = characteristic(HMCharacteristicTypeSaturation, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: min(max(write.value, 0), 100))))
            case .kelvin:
                guard let step = colorSteps(.white(kelvin: write.value), service: service).first else { return nil }
                actions.append(step)
            case .mode:
                guard let characteristic = characteristic(HMCharacteristicTypeTargetAirPurifierState, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: write.value)))
            case .swing:
                guard let characteristic = characteristic(HMCharacteristicTypeSwingMode, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: write.value != 0 ? 1 : 0)))
            case .direction:
                guard let characteristic = characteristic(HMCharacteristicTypeRotationDirection, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: write.value != 0 ? 1 : 0)))
            case .target:
                guard let characteristic = characteristic(HMCharacteristicTypeHumidifierThreshold, in: service) else {
                    return nil
                }
                let (range, step) = humidifierTargetLimits(characteristic)
                actions.append((characteristic, NSNumber(value: HumidifierLogic.fittedTarget(write.value, range: range, step: step))))
            case .mute:
                guard let characteristic = characteristic(HMCharacteristicTypeMute, in: service) else { return nil }
                actions.append((characteristic, NSNumber(value: write.value != 0)))
            case .position:
                guard service.serviceType == HMServiceTypeWindowCovering,
                      let characteristic = characteristic(HMCharacteristicTypeTargetPosition, in: service) else { return nil }
                actions.append((characteristic, fitted(write.value, to: characteristic)))
            case .lock, .door:
                // Only these two values are ever made, and only these are written (F3.32, L2).
                let isLock = write.field == .lock
                guard LockWrites.allows(isLock ? .lock : .garageDoor, value: Double(write.value)),
                      service.serviceType == (isLock ? HMServiceTypeLockMechanism : HMServiceTypeGarageDoorOpener),
                      let characteristic = characteristic(isLock ? HMCharacteristicTypeTargetLockMechanismState : HMCharacteristicTypeTargetDoorState, in: service),
                      characteristic.properties.contains(HMCharacteristicPropertyWritable) else { return nil }
                actions.append((characteristic, NSNumber(value: LockWrites.secured)))
            }
        }
        return actions
    }

    /// The one way this app makes an action that sets a device, for an automation or a scene: it refuses one
    /// that would unlock a lock or open a garage door, whatever asked for it (F3.32, L2). Only what was there
    /// already is put back without it, after a save that failed.
    static func setAction(_ characteristic: HMCharacteristic, to value: NSCopying) throws -> HMCharacteristicWriteAction<NSCopying> {
        try LockWrites.check(lockTarget(characteristic), value: number(value))
        return HMCharacteristicWriteAction(characteristic: characteristic, targetValue: value)
    }

    /// Which of the two it sets the state of, if either.
    private static func lockTarget(_ characteristic: HMCharacteristic) -> LockWrites.Target? {
        switch characteristic.characteristicType {
        case HMCharacteristicTypeTargetLockMechanismState: .lock
        case HMCharacteristicTypeTargetDoorState: .garageDoor
        default: nil
        }
    }

    private func create(_ plan: TriggerPlan, in home: HMHome, events: [HMEvent], endEvents: [HMEvent], predicate: NSPredicate?,
                        recurrences: [DateComponents]?, writes: [(characteristic: HMCharacteristic, value: NSNumber)],
                        sharing shared: HMActionSet? = nil, enable: Bool) async -> AutomationSaveResult {
        // HomeKit gives third-party apps no trigger-owned action set, so the actions go in a set
        // of their own, named after the automation (names must be unique in the home).
        // A name typed at the top of Do (15h), else the automation's own; the next free one if
        // HomeKit calls it similar.
        let candidates = plan.sceneName.map { SceneNames.candidates(exactly: $0, taken: Self.namesInUse(home)) }
            ?? [Self.uniqueName(plan.name, taken: Set(home.actionSets.map(\.name)))] + SceneNames.candidates(for: plan.name, taken: Self.namesInUse(home))
        let sets = Set(home.actionSets.map(\.uniqueIdentifier)), triggers = Set(home.triggers.map(\.uniqueIdentifier))
        /// HomeKit can say no and have done it: what's in the home now that wasn't, under these names.
        func newSet() -> HMActionSet? { shared != nil ? nil : home.actionSets.first { !sets.contains($0.uniqueIdentifier) && candidates.contains($0.name) } }
        func newTrigger() -> HMTrigger? { home.triggers.first { !triggers.contains($0.uniqueIdentifier) && $0.name == plan.name } }
        var made: HMActionSet?, added: HMTrigger?
        do {
            if shared == nil { try await Self.firstFreeName(candidates) { made = try await home.addActionSet(named: $0) } }
            guard let set = shared ?? made else { throw CocoaError(.featureUnsupported) }
            for write in shared == nil ? writes : [] {
                try await set.addAction(Self.setAction(write.characteristic, to: write.value as NSCopying))
            }
            let new = HMEventTrigger(name: plan.name, events: events, end: endEvents.isEmpty ? nil : endEvents,
                                     recurrences: recurrences, predicate: predicate)
            try await home.addTrigger(new)
            added = new
            try await new.addActionSet(set)
            if enable { try await new.enable(true) }
            return .saved(triggerID: new.uniqueIdentifier.uuidString, actionSetID: set.uniqueIdentifier.uuidString)
        } catch {
            // Take away what was made, so a failed save leaves the home as it was, or say what stayed.
            if let trigger = added ?? newTrigger() { try? await home.removeTrigger(trigger) }
            if let set = made ?? newSet() { try? await home.removeActionSet(set) }
            return AutomationSaveText.notMade(error: error.localizedDescription, leftAutomation: newTrigger()?.name, leftScene: newSet()?.name)
        }
    }

    private func update(_ trigger: HMTrigger, from before: TriggerPlan, to plan: TriggerPlan, events: [HMEvent], endEvents: [HMEvent],
                        predicate: NSPredicate?, recurrences: [DateComponents]?,
                        writes: [(characteristic: HMCharacteristic, value: NSNumber)], renamesSet: Bool,
                        enable: Bool) async -> AutomationSaveResult {
        let id = trigger.uniqueIdentifier.uuidString, wasOn = trigger.isEnabled
        // Each change HomeKit takes is noted with how to take it back, so a refusal part way
        // leaves the automation as it was rather than half changed (15b).
        let journal = SaveJournal()
        do {
            if plan.name != trigger.name {
                let old = trigger.name
                try await journal.run(String(localized: "rename it"), isDone: { trigger.name == plan.name }) { try await trigger.updateName(plan.name) } undo: {
                    try await trigger.updateName(old)
                }
            }
            if let timer = trigger as? HMTimerTrigger {
                // `unappliedChange` has already refused anything but a new time.
                if plan.events != before.events, case .calendar(let time)? = plan.events.first {
                    let old = timer.fireDate
                    try await journal.run(String(localized: "change its time")) { try await timer.updateFireDate(Self.nextDate(at: time)) } undo: {
                        try await timer.updateFireDate(old)
                    }
                }
            } else if let event = trigger as? HMEventTrigger {
                if plan.events != before.events {
                    let old = event.events
                    try await journal.run(String(localized: "change what starts it")) { try await event.updateEvents(events) } undo: {
                        try await event.updateEvents(old)
                    }
                }
                if plan.endEvents != before.endEvents {
                    let old = event.endEvents
                    try await journal.run(String(localized: "change Turn Off After")) { try await event.updateEndEvents(endEvents) } undo: {
                        try await event.updateEndEvents(old)
                    }
                }
                if plan.predicates != before.predicates {
                    let old = event.predicate
                    try await journal.run(String(localized: "change its conditions")) { try await event.updatePredicate(predicate) } undo: {
                        try await event.updatePredicate(old)
                    }
                }
                if plan.weekdays != before.weekdays {
                    let old = event.recurrences
                    try await journal.run(String(localized: "change its days")) { try await event.updateRecurrences(recurrences) } undo: {
                        try await event.updateRecurrences(old)
                    }
                }
            }
            let movedTo = try await writeScene(of: trigger, from: before, to: plan, writes: writes, renamesSet: renamesSet, journal: journal)
            // Last, once its actions are the new ones: turned on any sooner, it could run Home's, or
            // both. One this save wasn't to turn on or off stays as someone set it meanwhile (P4).
            if enable != wasOn, trigger.isEnabled != enable {
                try await journal.run(enable ? String(localized: "turn it on") : String(localized: "turn it off"), isDone: { trigger.isEnabled == enable }) {
                    try await trigger.enable(enable)
                } undo: {
                    try await trigger.enable(wasOn)
                }
            }
            return .saved(triggerID: id, actionSetID: movedTo)
        } catch {
            let failed = journal.failedStep ?? String(localized: "save it")
            let undone = await journal.rollBack()
            Log.debug("automation save stopped at \(failed); rolled back: \(undone)")
            return AutomationSaveText.refused(step: failed, error: error.localizedDescription, rolledBack: undone, left: journal.left, kept: journal.kept)
        }
    }

    /// What a save changes about the scene the automation runs: its name and its actions. The set they moved
    /// into, when Home kept them.
    private func writeScene(of trigger: HMTrigger, from before: TriggerPlan, to plan: TriggerPlan, writes: [(characteristic: HMCharacteristic, value: NSNumber)],
                            renamesSet: Bool, journal: SaveJournal) async throws -> String? {
        // The scene's own name, as typed at the top of Do (15h).
        if renamesSet, let set = trigger.actionSets.first, set.actionSetType != HMActionSetTypeTriggerOwned,
           let name = plan.sceneName, name != before.sceneName, let home {
            let old = set.name
            let taken = Self.namesInUse(home).filter { $0 != old }
            try await journal.run(String(localized: "rename its scene"), isDone: { set.name != old }) {
                try await Self.firstFreeName(SceneNames.candidates(exactly: name, taken: taken)) { try await set.updateName($0) }
            } undo: {
                try await set.updateName(old)
            }
        }
        // A white or color chosen on a step replaces a color kept as set in Home (15f).
        let chosenColor = Set(plan.writes.filter { [.hue, .saturation, .kelvin].contains($0.field) }.map(\.channelID))
        let keptColor = before.keptColor.subtracting(chosenColor)
        var movedTo: String?
        let renamingHomes = plan.sceneName != nil && plan.sceneName != before.sceneName
        // Compared exactly (17c), so any save of a set the app may change takes out a
        // purifier's stale Active = 1 or Manual beside its speed, even when nothing else changed.
        if renamesSet, let set = trigger.actionSets.first, ActionSetOwnership.changesActions(from: before, to: plan)
            || (set.actionSetType == HMActionSetTypeTriggerOwned && renamingHomes) {
            if set.actionSetType == HMActionSetTypeTriggerOwned {
                movedTo = try await moveActions(of: trigger, from: set, to: writes, keeping: Set(plan.otherWrites.keys),
                                                keptColor: keptColor, name: plan.name, sceneName: plan.sceneName,
                                                journal: journal)
            } else {
                try await updateActions(of: set, to: writes, keeping: Set(plan.otherWrites.keys), keptColor: keptColor,
                                        journal: journal)
            }
        }
        return movedTo
    }

    /// An automation made in Home keeps its actions in a set only Home may change: HomeKit
    /// refuses this app any change to it ("Missing entitlement for API" on an iPad,
    /// 2026-12-12, for removing as well as changing an action). So the new actions go in a set of
    /// this app's own, as for an automation made here: the actions it keeps are copied in, the new
    /// set is added to the automation, and Home's set is taken off it last. Returns the new set's
    /// ID, recorded as the app's own. Each step is journaled, so a refusal leaves it as it was
    /// (`ActionsMove`).
    private func moveActions(of trigger: HMTrigger, from old: HMActionSet,
                             to writes: [(characteristic: HMCharacteristic, value: NSNumber)],
                             keeping: Set<String>, keptColor: Set<String>, name: String, sceneName: String?,
                             journal: SaveJournal) async throws -> String {
        guard let home else { throw CocoaError(.featureUnsupported) }
        let services = Set(writes.compactMap { $0.characteristic.service?.uniqueIdentifier.uuidString }).union(keeping)
        let actions = old.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
        let existing = actions.map { action in
            let characteristic = action.characteristic
            let serviceID = characteristic.service?.uniqueIdentifier.uuidString ?? ""
            let keptAsIs = keptColor.contains(serviceID) && Self.colorTypes.contains(characteristic.characteristicType)
            return ActionChanges.Existing(id: characteristic.uniqueIdentifier.uuidString, value: Self.number(action.targetValue),
                                          managed: Self.managedTypes.contains(characteristic.characteristicType) && !keptAsIs,
                                          serviceSet: services.contains(serviceID))
        }
        // Home's actions this save leaves as they are (a color set in Home, other values),
        // copied over with the steps' writes.
        let carried = ActionChanges.carried(existing: existing,
                                            wanted: Set(writes.map(\.characteristic.uniqueIdentifier.uuidString)))
        let kept: [(HMCharacteristic, NSCopying)] = actions
            .filter { carried.contains($0.characteristic.uniqueIdentifier.uuidString) }
            .map { ($0.characteristic, $0.targetValue) }
        var made: HMActionSet?
        // Not the automation's own name: HomeKit counts that as "a similar name".
        let candidates = sceneName.map { SceneNames.candidates(exactly: $0, taken: Self.namesInUse(home)) }
            ?? SceneNames.candidates(for: name, taken: Self.namesInUse(home))
        let new = writes.map { ($0.characteristic, $0.value as NSCopying) } + kept
        let sets = Set(home.actionSets.map(\.uniqueIdentifier)), homes = Self.contents(old)
        try await ActionsMove(
            make: { try await Self.firstFreeName(candidates) { made = try await home.addActionSet(named: $0) } },
            remove: { if let made { try await home.removeActionSet(made) } },
            actions: new.map { characteristic, value in
                (Self.label(String(localized: "set"), characteristic), {
                    guard let made else { throw CocoaError(.featureUnsupported) }
                    try await made.addAction(Self.setAction(characteristic, to: value))
                })
            },
            attach: { if let made { try await trigger.addActionSet(made) } },
            detach: { if let made { try await trigger.removeActionSet(made) } },
            takeOffHomes: { try await trigger.removeActionSet(old) },
            putBackHomes: { try await trigger.addActionSet(old) },
            made: {
                // HomeKit can say no and have made it.
                made = made ?? home.actionSets.first { !sets.contains($0.uniqueIdentifier) && candidates.contains($0.name) }
                return made.flatMap { set in home.actionSets.contains { $0.uniqueIdentifier == set.uniqueIdentifier } ? (set.uniqueIdentifier.uuidString, set.name) : nil }
            },
            runsNew: { made.map { set in trigger.actionSets.contains { $0.uniqueIdentifier == set.uniqueIdentifier } } ?? false },
            runsHomes: {
                // On the automation, and with everything that was in it: HomeKit may empty it once it's off.
                trigger.actionSets.first { $0.uniqueIdentifier == old.uniqueIdentifier }.map { Self.contents($0) == homes } ?? false
            }
        ).run(in: journal)
        guard let set = made else { throw CocoaError(.featureUnsupported) }
        return set.uniqueIdentifier.uuidString
    }

    /// What a set does, to tell whether it still has all of it. By what each action sets, since
    /// HomeKit may give them new IDs.
    static func contents(_ set: HMActionSet) -> [String] {
        set.actions.map { action in
            guard let write = action as? HMCharacteristicWriteAction<NSCopying> else { return "other" }
            return "\(write.characteristic.uniqueIdentifier) \(value(write.targetValue))"
        }.sorted()
    }

    /// A value written out in full, a number or not, to tell two of them apart.
    static func value(_ value: Any) -> String {
        number(value).map { "\($0)" } ?? (value as? Data)?.base64EncodedString() ?? "\(value)"
    }

    /// Makes the action set's power, level, color and mode writes match; other values (a fan's
    /// mode on a service that's still set) are kept, and every action on a service no longer set
    /// goes. Each change is journaled so it can be taken back.
    private func updateActions(of set: HMActionSet, to writes: [(characteristic: HMCharacteristic, value: NSNumber)],
                               keeping: Set<String>, keptColor: Set<String>, journal: SaveJournal) async throws {
        let services = Set(writes.compactMap { $0.characteristic.service?.uniqueIdentifier.uuidString }).union(keeping)
        let actions = set.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
        let existing = actions.map { action in
            let characteristic = action.characteristic
            let serviceID = characteristic.service?.uniqueIdentifier.uuidString ?? ""
            // A color kept as set in Home (shown as Also Sets) isn't the step's to remove.
            let keptAsIs = keptColor.contains(serviceID) && Self.colorTypes.contains(characteristic.characteristicType)
            return ActionChanges.Existing(id: characteristic.uniqueIdentifier.uuidString, value: Self.number(action.targetValue),
                                          managed: Self.managedTypes.contains(characteristic.characteristicType) && !keptAsIs,
                                          serviceSet: services.contains(serviceID))
        }
        let wanted = Dictionary(writes.map { ($0.characteristic.uniqueIdentifier.uuidString, $0.value.doubleValue) },
                                uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(actions.map { ($0.characteristic.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let newWrites = Dictionary(writes.map { ($0.characteristic.uniqueIdentifier.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        /// What the set does to it now, for a step HomeKit refused that may have gone through.
        func has(_ characteristic: HMCharacteristic, _ value: NSNumber? = nil) -> Bool {
            set.actions.contains { action in
                guard let action = action as? HMCharacteristicWriteAction<NSCopying>,
                      action.characteristic.uniqueIdentifier == characteristic.uniqueIdentifier else { return false }
                return value == nil || Self.number(action.targetValue) == value?.doubleValue
            }
        }
        for op in ActionChanges.ops(existing: existing, wanted: wanted) {
            switch op {
            case .remove(let id), .replace(let id):
                guard let action = byID[id] else { continue }
                let characteristic = action.characteristic, oldValue = action.targetValue
                try await journal.run(Self.label(String(localized: "remove"), characteristic), isDone: { !has(characteristic) }) {
                    try await set.removeAction(action)
                } undo: {
                    try await set.addAction(HMCharacteristicWriteAction(characteristic: characteristic, targetValue: oldValue))
                }
                guard case .replace = op, let write = newWrites[id] else { continue }
                let replacement = try Self.setAction(characteristic, to: write.value as NSCopying)
                try await journal.run(Self.label(String(localized: "change"), characteristic), isDone: { has(characteristic, write.value) }) {
                    try await set.addAction(replacement)
                } undo: {
                    try await set.removeAction(replacement)
                }
            case .add(let id):
                guard let write = newWrites[id] else { continue }
                let action = try Self.setAction(write.characteristic, to: write.value as NSCopying)
                try await journal.run(Self.label(String(localized: "set"), write.characteristic), isDone: { has(write.characteristic) }) {
                    try await set.addAction(action)
                } undo: {
                    try await set.removeAction(action)
                }
            }
        }
    }

    /// The characteristics a Do step sets, and so may change or remove.
    static let managedTypes: Set<String> = [
        HMCharacteristicTypePowerState, HMCharacteristicTypeActive, HMCharacteristicTypeBrightness,
        HMCharacteristicTypeRotationSpeed, HMCharacteristicTypeHue, HMCharacteristicTypeSaturation,
        HMCharacteristicTypeColorTemperature, HMCharacteristicTypeTargetAirPurifierState,
        HMCharacteristicTypeTargetLockMechanismState, HMCharacteristicTypeTargetDoorState,
    ]

    static let colorTypes: Set<String> = [HMCharacteristicTypeHue, HMCharacteristicTypeSaturation, HMCharacteristicTypeColorTemperature]

    /// "set Book Shelf Left's Hue", for a refusal and the log.
    static func label(_ verb: String, _ characteristic: HMCharacteristic) -> String {
        let device = characteristic.service?.name ?? characteristic.service?.accessory?.name ?? String(localized: "a device")
        return "\(verb) \(device)'s \(characteristic.localizedDescription)"
    }

    /// Every name HomeKit checks a new one against.
    static func namesInUse(_ home: HMHome) -> [String] {
        home.actionSets.map(\.name) + home.triggers.map(\.name) + home.rooms.map(\.name) + home.zones.map(\.name)
            + home.accessories.map(\.name) + home.serviceGroups.map(\.name)
    }

    /// Tries each name in turn while HomeKit says a similar one exists.
    static func firstFreeName(_ candidates: [String], _ use: (String) async throws -> Void) async throws {
        for (index, name) in candidates.enumerated() {
            do {
                try await use(name)
                return
            } catch let error as NSError where error.domain == HMErrorDomain
                        && error.code == HMError.Code.objectWithSimilarNameExistsInHome.rawValue && index < candidates.count - 1 {
                Log.debug("automation save: name taken, trying the next")
            }
        }
    }

    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var n = 2
        while taken.contains("\(name) \(n)") { n += 1 }
        return "\(name) \(n)"
    }

    private static func nextDate(at time: TimeOfDay) -> Date {
        Calendar.current.nextDate(after: .now, matching: DateComponents(hour: time.hour, minute: time.minute, second: 0),
                                  matchingPolicy: .nextTime) ?? .now
    }
}

/// The HomeKit changes a save has made, each with how to take it back (15b). `run` records the
/// step it's on, so a refusal can say which one in plain words.
final class SaveJournal {
    typealias Change = () async throws -> Void

    /// Something left in place on purpose, because taking it back could lose the automation's actions.
    nonisolated struct Kept: Equatable, Sendable {
        /// The app's own scene that stays.
        var actionSetID: String
        /// Why, in a sentence.
        var note: String
    }

    private struct Step {
        var label: String
        var undo: Change
        var isDone: (() -> Bool)?
        var keeps: (() -> Kept?)?
    }

    private var steps: [Step] = []
    private(set) var failedStep: String?
    /// What couldn't be taken back.
    private(set) var left: [String] = []
    private(set) var kept: Kept?

    /// `isDone`: whether the home reads as if the step went through. It's asked when HomeKit
    /// refuses, since it can say no and have done it, and again after taking it back.
    /// `keeps`: asked just before taking it back; anything but nil leaves it in place.
    func run(_ label: String, isDone: (() -> Bool)? = nil, keeps: (() -> Kept?)? = nil, _ change: Change, undo: @escaping Change) async throws {
        let step = Step(label: label, undo: undo, isDone: isDone, keeps: keeps)
        do {
            try await change()
            Log.debug("automation save: \(label): done")
            steps.append(step)
        } catch {
            let code = (error as NSError).code, domain = (error as NSError).domain
            Log.debug("automation save: \(label): refused (\(domain) \(code)) \(error.localizedDescription)")
            failedStep = label
            if isDone?() == true { steps.append(step) }
            throw error
        }
    }

    /// Takes back every change made, newest first; true if all of them went.
    func rollBack() async -> Bool {
        var undone: [(step: Step, isBack: Bool)] = []
        for step in steps.reversed() {
            if let kept = step.keeps?() {
                self.kept = kept
                continue
            }
            var isBack = true
            do {
                try await step.undo()
            } catch {
                Log.debug("automation save: couldn't take back \(step.label): \(error.localizedDescription)")
                isBack = false
            }
            undone.append((step, isBack))
        }
        // Looked at last: a set HomeKit wouldn't take off is off once it's deleted.
        left = undone.filter { $0.step.isDone?() ?? !$0.isBack }.map(\.step.label)
        steps = []
        return left.isEmpty && kept == nil
    }
}

/// Moving a Home-made automation's actions into a scene of the app's own (15f), step by step, and
/// what may be taken back when a step is refused (P4, T5). Once Home's set is off the automation,
/// the new one is the only copy of its actions, so it's taken off or deleted only while Home's is
/// seen on the automation with all it had.
struct ActionsMove {
    typealias Step = SaveJournal.Change
    /// Makes the new set, and deletes it.
    var make: Step
    var remove: Step
    var actions: [(label: String, add: Step)]
    /// Puts the new set on the automation, and takes it off.
    var attach: Step
    var detach: Step
    var takeOffHomes: Step
    var putBackHomes: Step
    /// As the home reads now: the new set while there is one, and which sets the automation runs.
    var made: () -> (id: String, name: String)?
    var runsNew: () -> Bool
    /// Home's set, with every action it had.
    var runsHomes: () -> Bool

    func run(in journal: SaveJournal) async throws {
        let keeps: () -> SaveJournal.Kept? = {
            guard !runsHomes(), let new = made() else { return nil }
            return .init(actionSetID: new.id, note: String(localized: "The actions set in Home can’t be seen back on it, so it keeps the new ones, in the scene \(new.name)."))
        }
        try await journal.run(String(localized: "make a scene for its actions"), isDone: { made() != nil }, keeps: keeps, make, undo: remove)
        // Taken back with the whole set.
        for action in actions { try await journal.run(action.label, action.add) {} }
        try await journal.run(String(localized: "give it the new actions"), isDone: runsNew, keeps: keeps, attach, undo: detach)
        try await journal.run(String(localized: "take off the actions set in Home"), isDone: { !runsHomes() }, takeOffHomes, undo: putBackHomes)
    }
}

/// What a refused save says (15b): which step HomeKit refused, its reason, and what of the change
/// stayed. That nothing changed is only for whoever reads the home again to say (P4, T5).
nonisolated enum AutomationSaveText {
    static var nothingChanged: String { String(localized: "Nothing was changed.") }

    /// `left`: the steps that had worked and couldn't be taken back. `kept`: what stays on purpose.
    static func refused(step: String, error: String, rolledBack: Bool, left: [String] = [], kept: SaveJournal.Kept? = nil) -> AutomationSaveResult {
        if rolledBack { return .refused(String(localized: "HomeKit wouldn't \(step) (\(error)).")) }
        let text = left.isEmpty ? String(localized: "HomeKit wouldn't \(step) (\(error)), and part of the change stayed.")
            : String(localized: "HomeKit wouldn't \(step) (\(error)), and wouldn't take these back: \(left.joined(separator: ", ")).")
        return .partly([text, kept?.note, String(localized: "Check this automation in the Home app.")].compactMap(\.self).joined(separator: " "),
                       actionSetID: kept?.actionSetID)
    }

    /// A new automation HomeKit refused, with any part of it that's still in the home.
    static func notMade(error: String, leftAutomation: String?, leftScene: String?) -> AutomationSaveResult {
        let left = [leftAutomation.map { String(localized: "the automation \($0)") }, leftScene.map { String(localized: "the scene \($0)") }].compactMap(\.self)
        guard !left.isEmpty else { return .failed(String(localized: "HomeKit didn't save it: \(error)")) }
        return .partly(String(localized: "HomeKit didn't save it (\(error)), and these stayed in the home: \(left.joined(separator: ", ")). Remove them in the Home app."))
    }
}

/// How an action set's actions change to match a save (15c). HomeKit refuses
/// `updateTargetValue` from this app ("Missing entitlement for API", on an iPad),
/// so a changed value is never updated in place: its action is replaced (removed, then added).
nonisolated enum ActionChanges {
    struct Existing: Equatable, Sendable {
        /// The characteristic's UUID.
        var id: String
        var value: Double?
        /// A power, level or color action a step sets (not one kept as set in Home).
        var managed: Bool
        /// Its service is still set by a step, or kept for its other values.
        var serviceSet: Bool
    }

    enum Op: Equatable, Sendable {
        case replace(String)
        case remove(String)
        case add(String)
    }

    /// Moving an automation made in Home to a set of the app's own (15f): the existing actions
    /// that go along unchanged, besides the steps' own writes. Everything `ops` would remove stays behind.
    static func carried(existing: [Existing], wanted: Set<String>) -> Set<String> {
        Set(existing.filter { !wanted.contains($0.id) && !$0.managed && $0.serviceSet }.map(\.id))
    }

    static func ops(existing: [Existing], wanted: [String: Double]) -> [Op] {
        var ops: [Op] = []
        var present = Set<String>()
        for action in existing {
            if let value = wanted[action.id] {
                present.insert(action.id)
                // HomeKit stores what it was given (a hue of 33.5 from Home); only a real change is written.
                if let old = action.value, abs(old - value) <= 0.5 { continue }
                ops.append(.replace(action.id))
            } else if action.managed || !action.serviceSet {
                ops.append(.remove(action.id))
            }
        }
        for id in wanted.keys.sorted() where !present.contains(id) { ops.append(.add(id)) }
        return ops
    }
}

/// The name of a scene this app keeps an automation's actions in (15g): "<automation> Actions",
/// then " 2" to " 5", skipping any HomeKit would call similar (case, spaces and punctuation
/// ignored). HomeKit refuses the automation's own name for it.
nonisolated enum SceneNames {
    static let tries = 5

    static func candidates(for name: String, taken: [String]) -> [String] {
        candidates(exactly: "\(name) \(String(localized: "Actions"))", taken: taken)
    }

    /// A name typed for the scene: as typed, then " 2" to " 5".
    static func candidates(exactly base: String, taken: [String]) -> [String] {
        let used = Set(taken.map(key))
        let all = [base] + (2...(tries + 20)).map { "\(base) \($0)" }
        return Array(all.filter { !used.contains(key($0)) }.prefix(tries))
    }

    /// Why a scene can't be called this (F3c, N3); nil when nothing here speaks against it.
    static func problem(_ name: String, taken: [String]) -> String? {
        let own = key(name)
        if own.isEmpty { return String(localized: "Type a name with letters or numbers.") }
        return taken.first { key($0) == own }.map { String(localized: "The home already has something called \($0). Choose another name.") }
    }

    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }
}
