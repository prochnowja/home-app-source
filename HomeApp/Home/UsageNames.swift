import HomeKit

/// Short, steady names for what the usage log stores (P3), instead of HomeKit's type IDs.
enum UsageNames {
    /// Every value in `HomeKitStore.shownTypes` has one (checked by a test).
    static let values: [String: String] = [
        HMCharacteristicTypePowerState: "power", HMCharacteristicTypeActive: "active",
        HMCharacteristicTypeBrightness: "brightness", HMCharacteristicTypeRotationSpeed: "speed",
        HMCharacteristicTypeOccupancyDetected: "occupancy", HMCharacteristicTypeMotionDetected: "motion",
        HMCharacteristicTypeCurrentTemperature: "temperature", HMCharacteristicTypeCurrentRelativeHumidity: "humidity",
        HMCharacteristicTypeAirQuality: "airQuality", HMCharacteristicTypeCurrentLightLevel: "lightLevel",
        HMCharacteristicTypePM2_5Density: "pm25",
        HMCharacteristicTypeTargetAirPurifierState: "purifierMode", HMCharacteristicTypeCurrentAirPurifierState: "purifierActivity",
        HMCharacteristicTypeFilterLifeLevel: "filterLife", HMCharacteristicTypeFilterChangeIndication: "filterChange",
        HMCharacteristicTypeLockPhysicalControls: "childLock",
        HMCharacteristicTypeTargetFanState: "fanMode", HMCharacteristicTypeSwingMode: "swing",
        HMCharacteristicTypeRotationDirection: "direction",
        HMCharacteristicTypeHumidifierThreshold: "targetHumidity",
        HMCharacteristicTypeCurrentHumidifierDehumidifierState: "humidifierActivity", HMCharacteristicTypeMute: "mute",
        HMCharacteristicTypeCurrentMediaState: "mediaState",
        HMCharacteristicTypeCurrentHeatingCooling: "heatingCooling", HMCharacteristicTypeTargetHeatingCooling: "thermostatMode",
        HMCharacteristicTypeTargetTemperature: "targetTemperature", HMCharacteristicTypeHeatingThreshold: "heatTo",
        HMCharacteristicTypeCoolingThreshold: "coolTo",
        HMCharacteristicTypeCurrentPosition: "position", HMCharacteristicTypeTargetPosition: "targetPosition",
        HMCharacteristicTypeCurrentDoorState: "door", HMCharacteristicTypeTargetDoorState: "targetDoor",
        HMCharacteristicTypeCurrentLockMechanismState: "lock", HMCharacteristicTypeTargetLockMechanismState: "targetLock",
        HMCharacteristicTypeContactState: "contact", HMCharacteristicTypeObstructionDetected: "obstruction",
        HMCharacteristicTypeLockMechanismLastKnownAction: "lockAction", HMCharacteristicTypeBatteryLevel: "battery",
        HMCharacteristicTypeHue: "hue", HMCharacteristicTypeSaturation: "saturation",
        HMCharacteristicTypeColorTemperature: "colorTemperature",
        AdaptiveLighting.activeTransitionCountType: "adaptiveLighting",
    ].reduce(into: [:]) { $0[$1.key.uppercased()] = $1.value }

    private static let devices: [String: String] = [
        HMServiceTypeLightbulb: "light", HMServiceTypeSwitch: "switch", HMServiceTypeOutlet: "outlet",
        HMServiceTypeFan: "fan", HMServiceTypeVentilationFan: "fan", HMServiceTypeAirPurifier: "purifier",
        HMServiceTypeFilterMaintenance: "filter", HMServiceTypeHumidifierDehumidifier: "humidifier",
        HMServiceTypeThermostat: "thermostat", HMServiceTypeHeaterCooler: "heaterCooler",
        HMServiceTypeDoor: "door", HMServiceTypeGarageDoorOpener: "garage", HMServiceTypeLockMechanism: "lock",
        HMServiceTypeContactSensor: "contactSensor", HMServiceTypeWindow: "window", HMServiceTypeWindowCovering: "shade",
        HMServiceTypeMotionSensor: "motionSensor", HMServiceTypeOccupancySensor: "occupancySensor",
        HMServiceTypeTemperatureSensor: "temperatureSensor", HMServiceTypeHumiditySensor: "humiditySensor",
        HMServiceTypeLightSensor: "lightSensor", HMServiceTypeAirQualitySensor: "airQualitySensor",
        HMServiceTypeBattery: "battery", HMServiceTypeTelevision: "television", HMServiceTypeSpeaker: "speaker",
    ]

    static func value(_ type: String) -> String? { values[type.uppercased()] }
    static func device(_ type: String) -> String { devices[type] ?? "other" }
}

nonisolated extension UsageRunWatch.Start {
    /// What starts an automation; none when HomeKit doesn't say.
    static func starts(_ trigger: HMTrigger) -> [Self] {
        if trigger is HMTimerTrigger { return [.time] }
        return (trigger as? HMEventTrigger)?.events.map(Self.init) ?? []
    }

    init(_ event: HMEvent) {
        self = switch event {
        case let change as HMCharacteristicEvent<NSCopying>:
            change.characteristic.characteristicType == HMCharacteristicTypeInputEvent ? .button : .device
        case is HMCharacteristicThresholdRangeEvent: .device
        case is HMCalendarEvent: .time
        case is HMSignificantTimeEvent: .sun
        case is HMPresenceEvent, is HMLocationEvent: .people
        default: .unknown
        }
    }
}
