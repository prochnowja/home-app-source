import Foundation
import HomeKit
import Matter
import Synchronization

/// Connects to Apple Home's Matter controller for vacuums that HomeKit lists without services.
final class MatterVacuums {
    private var controller: MTRDeviceController?
    private var homeID: UUID?
    private var devices: [UInt64: MTRDevice] = [:]
    private var writing: Set<UInt64> = []
    private let observer = DeviceObserver()

    isolated deinit { reset() }

    func reset() {
        for device in devices.values { device.remove(observer) }
        devices.removeAll()
        controller?.shutdown()
        controller = nil
        homeID = nil
    }

    func status(in home: HMHome, nodeID: UInt64) async -> RoomFixture.Vacuum? {
        guard let device = device(in: home, nodeID: nodeID) else { return nil }

        // The XPC device receives its first attribute report asynchronously.
        let deadline = ContinuousClock.now + .seconds(4)
        var latestReading: Reading?
        repeat {
            if Task.isCancelled || devices[nodeID] !== device { return nil }
            latestReading = await Self.read(ReadHandle(device: device))
            guard !Task.isCancelled, devices[nodeID] === device else { return nil }
            if let reading = latestReading, !reading.awaitingAreaReport { return reading.vacuum }
            try? await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        guard !Task.isCancelled, devices[nodeID] === device else { return nil }
        return latestReading?.vacuum
    }

    func send(_ command: RoomFixture.Vacuum.Command, in home: HMHome, nodeID: UInt64,
              validate: () -> Bool = { true }) async -> Bool {
        guard let device = device(in: home, nodeID: nodeID), writing.insert(nodeID).inserted else { return false }
        defer { writing.remove(nodeID) }
        guard let reading = await Self.read(ReadHandle(device: device)), !Task.isCancelled, devices[nodeID] === device,
              reading.vacuum.commands.contains(command), validate() else { return false }
        return await invoke(command, on: device, reading: reading)
    }

    func clean(_ areaIDs: [UInt32], in home: HMHome, nodeID: UInt64,
               validate: () -> Bool = { true }) async -> RoomFixture.Vacuum.AreaCleaningResult {
        guard validate(), let device = device(in: home, nodeID: nodeID),
              writing.insert(nodeID).inserted else { return .unavailable }
        defer { writing.remove(nodeID) }
        let handle = ReadHandle(device: device)
        guard let reading = await Self.read(handle), !Task.isCancelled, devices[nodeID] === device, validate(),
              reading.vacuum.canSelectAreas, reading.vacuum.commands.contains(.start),
              reading.vacuum.containsAreas(areaIDs) else { return .unavailable }

        guard await selectAreas(areaIDs, on: device, endpoint: reading.endpoint) else { return .selectionFailed }

        // Selection and start are distinct Matter commands. Start only after the device reports
        // the exact requested selection, since Start acts on whichever areas the device selected.
        let requested = Set(areaIDs)
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            let current = await Self.read(handle)
            guard !Task.isCancelled, devices[nodeID] === device, validate() else { return .startFailed }
            if let current {
                guard current.endpoint == reading.endpoint, current.vacuum.canSelectAreas,
                      current.vacuum.containsAreas(areaIDs),
                      current.vacuum.commands.contains(.start) else { return .startFailed }
                if current.vacuum.selectedAreaIDs.map(Set.init) == requested {
                    return await invoke(.start, on: device, reading: current) ? .started : .startFailed
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        return .startFailed
    }

    /// The RVC Clean Mode for the next run (26).
    func setCleaningType(_ type: RoomFixture.Vacuum.CleaningType, in home: HMHome, nodeID: UInt64,
                         validate: () -> Bool = { true }) async -> Bool {
        guard let device = device(in: home, nodeID: nodeID), writing.insert(nodeID).inserted else { return false }
        defer { writing.remove(nodeID) }
        guard let reading = await Self.read(ReadHandle(device: device)), !Task.isCancelled, devices[nodeID] === device,
              let mode = reading.cleanModes[type], validate(),
              let clean = MTRClusterRVCCleanMode(device: device, endpointID: NSNumber(value: reading.endpoint), queue: .main) else {
            return false
        }
        return await withCommandTimeout { finish in
            let params = MTRRVCCleanModeClusterChangeToModeParams()
            params.newMode = NSNumber(value: mode)
            params.serverSideProcessingTimeout = 5
            clean.changeToMode(with: params, expectedValues: nil, expectedValueInterval: nil) { response, error in
                finish(error == nil && response?.status.intValue == 0)
            }
        }
    }

    private func device(in home: HMHome, nodeID: UInt64) -> MTRDevice? {
        if homeID != home.uniqueIdentifier {
            reset()
            homeID = home.uniqueIdentifier
        }
        if let device = devices[nodeID] { return device }
        if controller == nil {
            guard let id = UUID(uuidString: home.matterControllerID) else { return nil }
            let parameters = MTRXPCDeviceControllerParameters(
                xpcConnectionBlock: home.matterStartupParametersXPCConnectBlock, uniqueIdentifier: id)
            controller = try? MTRDeviceController(parameters: parameters)
        }
        guard let controller else { return nil }
        let device = MTRDevice(nodeID: NSNumber(value: nodeID), controller: controller)
        device.add(observer, queue: .main, interestedPathsForAttributes: nil, interestedPathsForEvents: [])
        devices[nodeID] = device
        return device
    }

    private func withCommandTimeout(_ call: (@escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { continuation in
            let pending = Mutex<CheckedContinuation<Bool, Never>?>(continuation)
            let finish: @Sendable (Bool) -> Void = { ok in
                pending.withLock { result in
                    result?.resume(returning: ok)
                    result = nil
                }
            }
            call(finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(HomeKitStore.writeTimeout.components.seconds)) {
                finish(false)
            }
        }
    }

    private func selectAreas(_ areaIDs: [UInt32], on device: MTRDevice, endpoint: UInt16) async -> Bool {
        guard let service = MTRClusterServiceArea(device: device, endpointID: NSNumber(value: endpoint), queue: .main) else {
            return false
        }
        return await withCommandTimeout { finish in
            let params = MTRServiceAreaClusterSelectAreasParams()
            params.newAreas = areaIDs.map { NSNumber(value: $0) }
            params.serverSideProcessingTimeout = 5
            service.selectAreas(with: params, expectedValues: nil, expectedValueInterval: nil) { response, error in
                finish(error == nil && response?.status.uint8Value == MTRServiceAreaSelectAreasStatus.success.rawValue)
            }
        }
    }

    private func invoke(_ command: RoomFixture.Vacuum.Command, on device: MTRDevice, reading: Reading) async -> Bool {
        await withCommandTimeout { finish in
            let endpoint = NSNumber(value: reading.endpoint)
            if command == .start {
                guard let mode = reading.cleaningMode,
                      let run = MTRClusterRVCRunMode(device: device, endpointID: endpoint, queue: .main) else {
                    finish(false)
                    return
                }
                let params = MTRRVCRunModeClusterChangeToModeParams()
                params.newMode = NSNumber(value: mode)
                params.serverSideProcessingTimeout = 5
                run.changeToMode(with: params, expectedValues: nil, expectedValueInterval: nil) { response, error in
                    finish(error == nil && response?.status.intValue == 0)
                }
            } else {
                guard let operational = MTRClusterRVCOperationalState(device: device, endpointID: endpoint, queue: .main) else {
                    finish(false)
                    return
                }
                let complete: @Sendable (MTRRVCOperationalStateClusterOperationalCommandResponseParams?, Error?) -> Void = { response, error in
                    finish(error == nil && response?.commandResponseState.errorStateID.intValue == 0)
                }
                switch command {
                case .pause:
                    let params = MTRRVCOperationalStateClusterPauseParams()
                    params.serverSideProcessingTimeout = 5
                    operational.pause(with: params, expectedValues: nil, expectedValueInterval: nil, completion: complete)
                case .resume:
                    let params = MTRRVCOperationalStateClusterResumeParams()
                    params.serverSideProcessingTimeout = 5
                    operational.resume(with: params, expectedValues: nil, expectedValueInterval: nil, completion: complete)
                case .dock:
                    let params = MTRRVCOperationalStateClusterGoHomeParams()
                    params.serverSideProcessingTimeout = 5
                    operational.goHome(with: params, expectedValues: nil, expectedValueInterval: nil, completion: complete)
                case .start: break
                }
            }
        }
    }

    nonisolated struct Reading: Sendable {
        var endpoint: UInt16
        var cleaningMode: UInt8?
        /// The RVC Clean Mode for each type it can be set to (26).
        var cleanModes: [RoomFixture.Vacuum.CleaningType: UInt8]
        var vacuum: RoomFixture.Vacuum
        var awaitingAreaReport: Bool
    }

    /// The XPC proxy synchronizes its own state. Only synchronous cache reads cross the actor,
    /// while controller lifetime, observer registration, and commands stay on the main actor.
    private nonisolated struct ReadHandle: @unchecked Sendable {
        let device: MTRDevice
    }

    @concurrent nonisolated private static func read(_ handle: ReadHandle) async -> Reading? {
        let device = handle.device
        let values = device.readAttributePaths(attributes.map { cluster, attribute in
            MTRAttributeRequestPath(endpointID: nil, clusterID: NSNumber(value: cluster), attributeID: NSNumber(value: attribute))
        })
        guard device.state != .unreachable else { return nil }
        return reading(from: values)
    }

    /// Everything the popover shows, asked for on every endpoint at once. A path the vacuum
    /// doesn't have is left out of the answer, so what's optional can't fail or hold up the rest.
    nonisolated private static var attributes: [(cluster: UInt32, attribute: UInt32)] {
        typealias Attribute = MTRAttributeIDType
        let operational = MTRClusterIDType.rvcOperationalStateID.rawValue
        let run = MTRClusterIDType.rvcRunModeID.rawValue
        let area = MTRClusterIDType.serviceAreaID.rawValue
        let clean = MTRClusterIDType.rvcCleanModeID.rawValue
        let power = MTRClusterIDType.powerSourceID.rawValue
        let commands = Attribute.globalAttributeAcceptedCommandListID.rawValue
        return [
            (operational, Attribute.clusterRVCOperationalStateAttributeOperationalStateID.rawValue), (operational, commands),
            (run, Attribute.clusterRVCRunModeAttributeSupportedModesID.rawValue),
            (run, Attribute.clusterRVCRunModeAttributeCurrentModeID.rawValue), (run, commands),
            (MTRClusterIDType.descriptorID.rawValue, Attribute.clusterDescriptorAttributeServerListID.rawValue),
            (area, Attribute.clusterServiceAreaAttributeSupportedAreasID.rawValue),
            (area, Attribute.clusterServiceAreaAttributeSupportedMapsID.rawValue),
            (area, Attribute.clusterServiceAreaAttributeSelectedAreasID.rawValue), (area, commands),
            // Optional (26).
            (operational, Attribute.clusterRVCOperationalStateAttributeOperationalErrorID.rawValue),
            (area, Attribute.clusterServiceAreaAttributeCurrentAreaID.rawValue),
            (area, Attribute.clusterServiceAreaAttributeProgressID.rawValue),
            (clean, Attribute.clusterRVCCleanModeAttributeSupportedModesID.rawValue),
            (clean, Attribute.clusterRVCCleanModeAttributeCurrentModeID.rawValue), (clean, commands),
            (power, Attribute.clusterPowerSourceAttributeBatPercentRemainingID.rawValue),
            (power, Attribute.clusterPowerSourceAttributeBatChargeLevelID.rawValue),
            (power, Attribute.clusterPowerSourceAttributeEndpointListID.rawValue)
        ]
    }

    /// A vacuum's state from an attribute report; nil when it isn't one vacuum's.
    nonisolated static func reading(from values: [[String: Any]]) -> Reading? {
        typealias Attribute = MTRAttributeIDType
        let operational = MTRClusterIDType.rvcOperationalStateID.rawValue
        let run = MTRClusterIDType.rvcRunModeID.rawValue
        let area = MTRClusterIDType.serviceAreaID.rawValue
        let descriptor = MTRClusterIDType.descriptorID.rawValue
        let stateID = Attribute.clusterRVCOperationalStateAttributeOperationalStateID.rawValue
        let commandsID = Attribute.globalAttributeAcceptedCommandListID.rawValue
        let modesID = Attribute.clusterRVCRunModeAttributeSupportedModesID.rawValue
        let currentModeID = Attribute.clusterRVCRunModeAttributeCurrentModeID.rawValue
        let supportedAreasID = Attribute.clusterServiceAreaAttributeSupportedAreasID.rawValue
        let supportedMapsID = Attribute.clusterServiceAreaAttributeSupportedMapsID.rawValue
        let selectedAreasID = Attribute.clusterServiceAreaAttributeSelectedAreasID.rawValue
        let serversID = Attribute.clusterDescriptorAttributeServerListID.rawValue
        let statePaths = values.compactMap { value -> MTRAttributePath? in
            guard let path = value[MTRAttributePathKey] as? MTRAttributePath,
                  path.cluster.uint32Value == operational, path.attribute.uint32Value == stateID else { return nil }
            return path
        }
        // A robot has one endpoint with the RVC Operational State cluster. An ambiguous report
        // must not command an arbitrarily chosen endpoint.
        guard statePaths.count == 1, let endpoint = statePaths.first?.endpoint else { return nil }
        func value(_ cluster: UInt32, _ attribute: UInt32) -> Any? {
            let entry = values.first { entry in
                guard let path = entry[MTRAttributePathKey] as? MTRAttributePath else { return false }
                return path.endpoint == endpoint && path.cluster.uint32Value == cluster && path.attribute.uint32Value == attribute
            }
            return scalar(entry)
        }

        let state = (value(operational, stateID) as? NSNumber).flatMap { vacuumState($0.uint8Value) }
        let operationalCommands = commandIDs(value(operational, commandsID))
        let runCommands = commandIDs(value(run, commandsID))
        let modes = value(run, modesID) as? [[String: Any]] ?? []
        let cleaning = modes.lazy.compactMap { mode(tag: .cleaning, in: scalar($0)) }.first
        let idle = modes.lazy.compactMap { mode(tag: .idle, in: scalar($0)) }.first
        let currentMode = (value(run, currentModeID) as? NSNumber)?.uint8Value
        var commands: [RoomFixture.Vacuum.Command] = []
        if [.stopped, .charging, .docked].contains(state), cleaning != nil, let idle, currentMode == idle,
           runCommands.contains(MTRCommandIDType.clusterRVCRunModeCommandChangeToModeID.rawValue) {
            commands.append(.start)
        }
        if [.running, .seekingCharger].contains(state),
           operationalCommands.contains(MTRCommandIDType.clusterRVCOperationalStateCommandPauseID.rawValue) {
            commands.append(.pause)
        }
        if state == .paused, operationalCommands.contains(MTRCommandIDType.clusterRVCOperationalStateCommandResumeID.rawValue) {
            commands.append(.resume)
        }
        if [.running, .paused].contains(state),
           operationalCommands.contains(MTRCommandIDType.clusterRVCOperationalStateCommandGoHomeID.rawValue) {
            commands.append(.dock)
        }
        let areas = serviceAreas(value(area, supportedAreasID), maps: value(area, supportedMapsID))
        let selected = unsignedIDs(value(area, selectedAreasID))
        let areaCommandReport = unsignedIDs(value(area, commandsID))
        let supportsSelection = areaCommandReport?.contains(MTRCommandIDType.clusterServiceAreaCommandSelectAreasID.rawValue) == true
        let advertisesAreas = unsignedIDs(value(descriptor, serversID))?.contains(area)
        let needsAreaReport = areas == nil || areaCommandReport == nil || selected == nil
        let awaitingAreaReport = needsAreaReport && (advertisesAreas != false || areaCommandReport != nil || areas != nil)
        var vacuum = RoomFixture.Vacuum(state: state, commands: commands, areas: areas ?? [],
                                        selectedAreaIDs: selected, canSelectAreas: supportsSelection && areas?.isEmpty == false && selected != nil)
        // A vacuum that hasn't said whether it has areas keeps its plain Start.
        vacuum.awaitingAreas = needsAreaReport && (advertisesAreas == true || areaCommandReport != nil || areas != nil)

        // Optional (26): each stays empty when it isn't reported or can't be read.
        let clean = MTRClusterIDType.rvcCleanModeID.rawValue
        let cleanModes = cleaningModes(value(clean, Attribute.clusterRVCCleanModeAttributeSupportedModesID.rawValue))
        let currentClean = (value(clean, Attribute.clusterRVCCleanModeAttributeCurrentModeID.rawValue) as? NSNumber)?.uint8Value
        vacuum.cleaningType = currentClean.flatMap { cleanModes.types[$0] }
        let changesType = commandIDs(value(clean, commandsID))
            .contains(MTRCommandIDType.clusterRVCCleanModeCommandChangeToModeID.rawValue)
        if changesType {
            vacuum.cleaningTypes = RoomFixture.Vacuum.CleaningType.allCases.filter { cleanModes.modes[$0] != nil }
        }
        vacuum.currentAreaID = unsignedID(value(area, Attribute.clusterServiceAreaAttributeCurrentAreaID.rawValue))
        vacuum.areaProgress = areaProgress(value(area, Attribute.clusterServiceAreaAttributeProgressID.rawValue))
        vacuum.problem = problem(value(operational, Attribute.clusterRVCOperationalStateAttributeOperationalErrorID.rawValue),
                                 failed: state == .error)
        let battery = battery(in: values, endpoint: endpoint.uint16Value)
        (vacuum.battery, vacuum.lowBattery) = (battery.level, battery.low)
        return Reading(endpoint: endpoint.uint16Value, cleaningMode: cleaning, cleanModes: changesType ? cleanModes.modes : [:],
                       vacuum: vacuum, awaitingAreaReport: awaitingAreaReport)
    }

    /// Each clean mode's type, and the one mode a type is set with: the one tagged Auto, else the first.
    nonisolated private static func cleaningModes(_ supported: Any?)
        -> (types: [UInt8: RoomFixture.Vacuum.CleaningType], modes: [RoomFixture.Vacuum.CleaningType: UInt8]) {
        var types: [UInt8: RoomFixture.Vacuum.CleaningType] = [:]
        var modes: [RoomFixture.Vacuum.CleaningType: UInt8] = [:]
        var auto: Set<RoomFixture.Vacuum.CleaningType> = []
        for entry in supported as? [[String: Any]] ?? [] {
            guard let option = modeOption(scalar(entry)) else { continue }
            let vacuums = option.tags.contains(MTRRVCCleanModeModeTag.vacuum.rawValue)
            let mops = option.tags.contains(MTRRVCCleanModeModeTag.mop.rawValue)
            guard vacuums || mops else { continue }
            let type: RoomFixture.Vacuum.CleaningType = vacuums && mops ? .vacuumAndMop : vacuums ? .vacuum : .mop
            types[option.mode] = type
            if option.tags.contains(MTRRVCCleanModeModeTag.auto.rawValue), auto.insert(type).inserted {
                modes[type] = option.mode
            } else if modes[type] == nil {
                modes[type] = option.mode
            }
        }
        return (types, modes)
    }

    /// Matter ProgressStruct fields are AreaID (0) and Status (1).
    nonisolated private static func areaProgress(_ value: Any?) -> [UInt32: RoomFixture.Vacuum.AreaProgress] {
        var progress: [UInt32: RoomFixture.Vacuum.AreaProgress] = [:]
        for entry in value as? [[String: Any]] ?? [] {
            guard let fields = scalar(entry) as? [[String: Any]], let id = unsignedID(field(0, in: fields)),
                  let raw = (field(1, in: fields) as? NSNumber)?.uint8Value else { continue }
            switch MTRServiceAreaOperationalStatus(rawValue: raw) {
            case .pending: progress[id] = .waiting
            case .operating: progress[id] = .cleaning
            case .skipped: progress[id] = .skipped
            case .completed: progress[id] = .done
            default: continue
            }
        }
        return progress
    }

    /// ErrorStateStruct's ErrorStateID (0). The general errors (below 0x40) answer a command, so
    /// they count only while the vacuum itself says it's in error.
    nonisolated private static func problem(_ value: Any?, failed: Bool) -> RoomFixture.Vacuum.Problem? {
        let raw = (value as? [[String: Any]]).flatMap { field(0, in: $0) as? NSNumber }?.uint8Value ?? 0
        guard failed || raw >= MTRRVCOperationalStateErrorState.failedToFindChargingDock.rawValue else { return nil }
        return switch MTRRVCOperationalStateErrorState(rawValue: raw) {
        case .stuck: .stuck
        case .dustBinFull: .dustBinFull
        case .dustBinMissing: .dustBinMissing
        case .waterTankEmpty: .waterTankEmpty
        case .waterTankMissing: .waterTankMissing
        case .failedToFindChargingDock: .dockNotFound
        default: .other
        }
    }

    /// The vacuum's own battery. Its Power Source can sit on another endpoint, and a dock or
    /// another device can have one too: the vacuum's endpoint wins, then the only source that says
    /// it powers that endpoint, then the only battery there is, unless it says it powers others.
    nonisolated private static func battery(in values: [[String: Any]], endpoint: UInt16) -> (level: Int?, low: Bool) {
        struct Source {
            var percent: Int?
            var charge: UInt8?
            var powers: [UInt32] = []
        }
        var sources: [UInt16: Source] = [:]
        for entry in values {
            guard let path = entry[MTRAttributePathKey] as? MTRAttributePath,
                  path.cluster.uint32Value == MTRClusterIDType.powerSourceID.rawValue else { continue }
            let at = path.endpoint.uint16Value
            switch path.attribute.uint32Value {
            case MTRAttributeIDType.clusterPowerSourceAttributeBatPercentRemainingID.rawValue:
                // In half percents.
                guard let half = (scalar(entry) as? NSNumber)?.intValue, (0...200).contains(half) else { continue }
                sources[at, default: Source()].percent = half / 2
            case MTRAttributeIDType.clusterPowerSourceAttributeBatChargeLevelID.rawValue:
                sources[at, default: Source()].charge = (scalar(entry) as? NSNumber)?.uint8Value
            case MTRAttributeIDType.clusterPowerSourceAttributeEndpointListID.rawValue:
                sources[at, default: Source()].powers = unsignedIDs(scalar(entry)) ?? []
            default: continue
            }
        }
        let batteries = sources.filter { $0.value.percent != nil || $0.value.charge != nil }
        let naming = batteries.values.filter { $0.powers.contains(UInt32(endpoint)) }
        let source: Source? = if let own = batteries[endpoint] {
            own
        } else if !naming.isEmpty {
            naming.count == 1 ? naming.first : nil
        } else if batteries.count == 1, let only = batteries.values.first, only.powers.isEmpty {
            only
        } else {
            nil
        }
        // Bat Charge Level: OK (0), Warning (1), Critical (2).
        return (source?.percent, source?.charge.map { $0 == 1 || $0 == 2 } ?? false)
    }

    nonisolated private static func vacuumState(_ raw: UInt8) -> RoomFixture.Vacuum.State? {
        switch MTRRVCOperationalStateOperationalState(rawValue: raw) {
        case .stopped: .stopped
        case .running: .running
        case .paused: .paused
        case .error: .error
        case .seekingCharger: .seekingCharger
        case .charging: .charging
        case .docked: .docked
        default: nil
        }
    }

    nonisolated private static func scalar(_ entry: [String: Any]?) -> Any? {
        (entry?[MTRDataKey] as? [String: Any])?[MTRValueKey]
    }

    nonisolated private static func commandIDs(_ value: Any?) -> Set<UInt32> {
        Set((value as? [[String: Any]] ?? []).compactMap { (scalar($0) as? NSNumber)?.uint32Value })
    }

    nonisolated private static func unsignedID(_ value: Any?) -> UInt32? {
        guard let number = value as? NSNumber else { return nil }
        return UInt32(exactly: number.doubleValue)
    }

    nonisolated private static func unsignedIDs(_ value: Any?) -> [UInt32]? {
        guard let entries = value as? [[String: Any]] else { return nil }
        let ids = entries.compactMap { unsignedID(scalar($0)) }
        return ids.count == entries.count && Set(ids).count == ids.count ? ids : nil
    }

    /// Service Area uses nested context-tagged structures in the Matter attribute cache.
    nonisolated static func serviceAreas(_ supported: Any?, maps: Any?) -> [RoomFixture.Vacuum.Area]? {
        guard let entries = supported as? [[String: Any]] else { return nil }
        var mapNames: [UInt32: String] = [:]
        for entry in maps as? [[String: Any]] ?? [] {
            guard let fields = scalar(entry) as? [[String: Any]], let id = unsignedID(field(0, in: fields)),
                  let name = field(1, in: fields) as? String else { continue }
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty { mapNames[id] = label }
        }
        var areas: [RoomFixture.Vacuum.Area] = []
        var seen: Set<UInt32> = []
        for entry in entries {
            guard let fields = scalar(entry) as? [[String: Any]], let id = unsignedID(field(0, in: fields)),
                  seen.insert(id).inserted, let info = field(2, in: fields) as? [[String: Any]] else { return nil }
            let location = field(0, in: info) as? [[String: Any]]
            let name = (location.flatMap { field(0, in: $0) } as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Area \(id)")
            let mapName = unsignedID(field(1, in: fields)).flatMap { mapNames[$0] }
            areas.append(.init(id: id, name: label, mapName: mapName))
        }
        return areas
    }

    /// Matter ModeOptionStruct fields are Label (0), Mode (1), and ModeTags (2).
    /// Select a run mode by standard tags. Labels and vendor tags can vary.
    nonisolated private static func mode(tag: MTRRVCRunModeModeTag, in value: Any?) -> UInt8? {
        guard let option = modeOption(value), option.tags.contains(tag.rawValue) else { return nil }
        return option.mode
    }

    /// A mode and its standard tags, without any vendor's own.
    nonisolated private static func modeOption(_ value: Any?) -> (mode: UInt8, tags: Set<UInt16>)? {
        guard let fields = value as? [[String: Any]],
              let mode = field(1, in: fields) as? NSNumber,
              let tags = field(2, in: fields) as? [[String: Any]] else { return nil }
        return (mode.uint8Value, Set(tags.compactMap { entry in
            guard let parts = scalar(entry) as? [[String: Any]], field(0, in: parts) == nil else { return nil }
            return (field(1, in: parts) as? NSNumber)?.uint16Value
        }))
    }

    nonisolated private static func field(_ tag: UInt8, in fields: [[String: Any]]) -> Any? {
        scalar(fields.first { ($0[MTRContextTagKey] as? NSNumber)?.uint64Value == UInt64(tag) })
    }

    /// Registering a delegate asks the Matter controller to maintain the device's attribute cache.
    /// The popover reads that cache when shown.
    private nonisolated final class DeviceObserver: NSObject, MTRDeviceDelegate {
        func device(_ device: MTRDevice, stateChanged state: MTRDeviceState) {}
        func device(_ device: MTRDevice, receivedAttributeReport attributeReport: [[String: Any]]) {}
        func device(_ device: MTRDevice, receivedEventReport eventReport: [[String: Any]]) {}
    }
}
