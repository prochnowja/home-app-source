import Foundation
import HomeKit

// 21e - TV Squircle Update: a television's power and inputs in Apple Home. The usage log records none of this
// beyond the power it already had (T12), so nothing here is in `shownTypes`.

extension HomeKitStore {
    /// How long a television has to answer.
    private static let answerTimeout: Duration = .seconds(10)

    nonisolated static func televisionService(of accessory: HMAccessory) -> HMService? {
        isTelevision(accessory) ? accessory.services.first { $0.serviceType == HMServiceTypeTelevision } : nil
    }

    /// The television as it reads now; nil without a power.
    func television(_ service: HMService, of accessory: HMAccessory) -> RoomTelevision? {
        guard let power = Self.characteristic(HMCharacteristicTypeActive, in: service) else { return nil }
        let current = Self.characteristic(HMCharacteristicTypeActiveIdentifier, in: service)
        return RoomTelevision(id: service.uniqueIdentifier.uuidString, name: accessory.name, reachable: accessory.isReachable,
                              power: Self.number(power.value).map { $0 != 0 }, answers: televisionAnswers.answers(service.uniqueIdentifier),
                              canSwitch: power.properties.contains(HMCharacteristicPropertyWritable),
                              inputs: accessory.services.compactMap(Self.input).sorted { $0.id < $1.id },
                              inputID: Self.number(current?.value).map { Int($0) },
                              canPickInput: current?.properties.contains(HMCharacteristicPropertyWritable) == true)
    }

    private static func input(_ service: HMService) -> TelevisionInput? {
        guard service.serviceType == HMServiceTypeInputSource else { return nil }
        func value(_ type: String) -> Any? { characteristic(type, in: service)?.value }
        let own = (value(HMCharacteristicTypeName) as? String).flatMap { $0.isEmpty ? nil : TelevisionInput.port($0) }
        let given = (value(HMCharacteristicTypeConfiguredName) as? String).flatMap { $0.isEmpty ? nil : TelevisionInput.port($0) }
        guard let id = number(value(HMCharacteristicTypeIdentifier)), let name = given ?? own else { return nil }
        let kind: TelevisionInput.Kind = switch number(value(HMCharacteristicTypeInputSourceType)).flatMap({ HMCharacteristicValueInputSourceType(rawValue: Int($0)) }) {
        case .homeScreen: .homeScreen
        case .tuner: .tuner
        case .hdmi: .hdmi
        case .airPlay: .airPlay
        case .application: .app
        default: .other
        }
        let isHidden = number(value(HMCharacteristicTypeCurrentVisibilityState)) == Double(HMCharacteristicValueCurrentVisibilityState.hidden.rawValue)
        let isSetUp = number(value(HMCharacteristicTypeIsConfigured)) != 0
        return TelevisionInput(id: Int(id), name: name, port: own, kind: kind, isShown: isSetUp && !isHidden)
    }

    // MARK: Reading

    /// As the app opens or comes back: its power and input, and its inputs' names where HomeKit has none yet.
    func watchTelevision(_ accessory: HMAccessory) {
        guard let service = Self.televisionService(of: accessory) else { return }
        if let current = Self.characteristic(HMCharacteristicTypeActiveIdentifier, in: service),
           current.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
            current.enableNotification(true) { error in
                if let error { Log.debug("notification not enabled: \(error.localizedDescription)") }
            }
        }
        readTelevision(service, of: accessory)
        readInputs(of: accessory, only: { $0.value == nil })
    }

    func readTelevision(_ id: String) {
        guard let home else { return }
        readTelevision(id, among: home.accessories)
    }

    func readTelevision(_ id: String, roomID: String) {
        readTelevision(id, among: home.flatMap { fixtureRoom(roomID, in: $0) }?.accessories ?? [])
    }

    private func readTelevision(_ id: String, among accessories: [HMAccessory]) {
        guard let (accessory, service) = Self.found(id, among: accessories) else { return }
        readTelevision(service, of: accessory)
        // An input renamed or hidden on the television since.
        let changing = [HMCharacteristicTypeConfiguredName, HMCharacteristicTypeCurrentVisibilityState, HMCharacteristicTypeIsConfigured]
        readInputs(of: accessory, only: { $0.value == nil || changing.contains($0.characteristicType) })
    }

    /// Its power and input. One whose power fails, or isn't said in time, doesn't answer; HomeKit refusing the app
    /// says nothing about the television.
    func readTelevision(_ service: HMService, of accessory: HMAccessory) {
        let television = service.uniqueIdentifier, accessoryID = accessory.uniqueIdentifier
        let asked = Date.now
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.answerTimeout)
            guard !Task.isCancelled, let self else { return }
            let before = televisionAnswers
            televisionAnswers.silent(television, asked: asked)
            if televisionAnswers != before { rebuildSoon(accessoryID) }
        }
        for type in [HMCharacteristicTypeActive, HMCharacteristicTypeActiveIdentifier] {
            guard let field = Self.characteristic(type, in: service), field.properties.contains(HMCharacteristicPropertyReadable) else { continue }
            let isPower = type == HMCharacteristicTypeActive
            field.readValue { [weak self] error in
                let isRefused = (error as? HMError).map { [.missingEntitlement, .operationCancelled].contains($0.code) } ?? false
                let failed = error != nil
                Task { @MainActor in
                    guard !isRefused else { return timeout.cancel() }
                    guard let self else { return }
                    if !failed {
                        self.televisionAnswers.heard(television, isPower: isPower, at: .now)
                    } else if isPower {
                        self.televisionAnswers.silent(television, asked: asked)
                    }
                    self.rebuildSoon(accessoryID)
                }
            }
        }
    }

    private func readInputs(of accessory: HMAccessory, only wanted: (HMCharacteristic) -> Bool) {
        let accessoryID = accessory.uniqueIdentifier
        let types = [HMCharacteristicTypeIdentifier, HMCharacteristicTypeName, HMCharacteristicTypeConfiguredName, HMCharacteristicTypeInputSourceType,
                     HMCharacteristicTypeCurrentVisibilityState, HMCharacteristicTypeIsConfigured]
        for service in accessory.services where service.serviceType == HMServiceTypeInputSource {
            for field in service.characteristics where types.contains(field.characteristicType)
                && field.properties.contains(HMCharacteristicPropertyReadable) && wanted(field) {
                field.readValue { [weak self] error in
                    guard error == nil else { return }
                    Task { @MainActor in self?.rebuildSoon(accessoryID) }
                }
            }
        }
    }

    // MARK: Writing (T6, T7)

    func setTelevision(_ id: String, _ change: TelevisionChange) async -> Bool {
        guard let home else { return false }
        return await setTelevision(id, change, among: home.accessories)
    }

    func setTelevision(_ id: String, _ change: TelevisionChange, roomID: String) async -> Bool {
        await setTelevision(id, change, among: home.flatMap { fixtureRoom(roomID, in: $0) }?.accessories ?? [])
    }

    private func setTelevision(_ id: String, _ change: TelevisionChange, among accessories: [HMAccessory]) async -> Bool {
        guard let (accessory, service) = Self.found(id, among: accessories), let now = television(service, of: accessory) else { return false }
        let field: HMCharacteristic?, value: NSNumber
        switch change {
        case .power(let on):
            guard now.canSwitch else { return false }
            (field, value) = (Self.characteristic(HMCharacteristicTypeActive, in: service), NSNumber(value: on ? 1 : 0))
        case .input(let input):
            guard now.canPickInput, now.inputs.contains(where: { $0.id == input }) else { return false }
            (field, value) = (Self.characteristic(HMCharacteristicTypeActiveIdentifier, in: service), NSNumber(value: input))
        }
        guard let field else { return false }
        let succeeded = await Self.write(value, to: field, timeout: Self.writeTimeout)
        if succeeded { televisionAnswers.heard(service.uniqueIdentifier, isPower: field.characteristicType == HMCharacteristicTypeActive, at: .now) }
        rebuild()
        // Once it has had time to switch: asked at once, it can still give the old state.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.readTelevision(service, of: accessory)
        }
        return succeeded
    }

    private static func found(_ id: String, among accessories: [HMAccessory]) -> (HMAccessory, HMService)? {
        accessories.lazy.compactMap { accessory in televisionService(of: accessory).map { (accessory, $0) } }.first { $0.1.uniqueIdentifier.uuidString == id }
    }
}
