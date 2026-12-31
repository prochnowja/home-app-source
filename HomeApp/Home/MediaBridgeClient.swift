#if DEBUG
import CryptoKit
import Foundation
import Network
import Observation
import Security

/// One feed for the app. Playback and placement are cached in memory while the Mac is away.
@Observable
final class MediaBridgeClient {
    private static let service = "_homeapp-media._tcp"
    private static let keychainQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "HomeApp") + ".media-bridge",
        kSecAttrAccount as String: "setup-code"
    ]

    private(set) var enabled = MediaBridgeAccess.isOn()
    private(set) var devices: [MediaBridgeDevice] = []
    private(set) var lastHeard: Date?
    private(set) var connected = false
    private(set) var needsCode = true
    private(set) var placementFailed = false
    private(set) var pendingPlacements: [String: MediaBridgePlacement] = [:]
    /// Apple TVs waiting for the Mac to confirm a power change, with the state asked for.
    private(set) var pendingPower: [String: Bool] = [:]
    /// Apple TVs whose last power change failed, until the next request.
    private(set) var powerFailed: Set<String> = []
    /// The HomePods' temperature and humidity from the Mac (20), each dropped 15 minutes after the
    /// Mac read it, connected or not.
    private(set) var climate: [MediaBridgeClimate] = []

    /// Playback commands and volumes on their way (21b).
    private(set) var requests = MediaPlayerRequests()
    /// The open popover's picture; in memory only while it's open.
    private(set) var artwork = MediaArtworkRequests()
    @ObservationIgnored private var commandTokens: [String: UUID] = [:]
    @ObservationIgnored private var volumeSenders: Set<String> = []

    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var endpoints: [NWEndpoint] = []
    @ObservationIgnored private var attempted: Set<NWEndpoint> = []
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var connectionID: UUID?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var credential: MediaBridgeCredential?
    @ObservationIgnored private var powerRequests: [String: UUID] = [:]
    @ObservationIgnored private var climateExpiry: Task<Void, Never>?

    init() {
        if enabled { StandardSetStore.shared.setBridgeTVs(Set(televisions.values)) }
    }

    /// Each Apple TV's room by its id, also while the Mac hasn't found it again after a restart (F3l, O1).
    @ObservationIgnored private var televisions = MediaBridgeAccess.televisions()

    /// Which rooms have an Apple TV, for the rows of a room whose TV isn't in Apple Home (F3l, O1).
    private func noteTelevisions() {
        keep(MediaBridgeRooms.televisions(devices, kept: televisions))
    }
    private func keep(_ now: [String: String]) {
        if televisions != now {
            televisions = now
            MediaBridgeAccess.keep(televisions: now)
        }
        StandardSetStore.shared.setBridgeTVs(Set(now.values))
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: MediaBridgeAccess.enabledKey)
        if value {
            loadCredential()
            startBrowsing()
        } else {
            stopBrowsing()
            devices = []
            keep([:])
            setClimate([])
            lastHeard = nil
            credential = nil
        }
    }

    func setForeground(_ value: Bool) {
        guard foreground != value else { return }
        foreground = value
        if value && enabled {
            loadCredential()
            startBrowsing()
        } else {
            stopBrowsing()
        }
    }

    /// The code is kept in iCloud Keychain so one family member's devices share it. A code saved by
    /// an earlier build (this device only) is moved there the next time it's read.
    private func loadCredential() {
        var query = Self.keychainQuery
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        let found = status == errSecSuccess ? items as? [[String: Any]] ?? [] : []
        let synced = found.first { ($0[kSecAttrSynchronizable as String] as? Bool) == true }
        let chosen = synced ?? found.first
        let stored = (chosen?[kSecValueData as String] as? Data).flatMap { String(data: $0, encoding: .utf8) }
        credential = stored.flatMap(MediaBridgeCredential.init)
        needsCode = credential == nil
        if synced == nil, let stored, credential != nil, (try? storeCode(stored)) != nil {
            var local = Self.keychainQuery
            local[kSecAttrSynchronizable as String] = false
            SecItemDelete(local as CFDictionary)
        }
    }

    private func storeCode(_ code: String) throws {
        var query = Self.keychainQuery
        query[kSecAttrSynchronizable as String] = true
        let data = [kSecValueData as String: Data(code.utf8)]
        var status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(data) { _, new in new }
            // Synced items can't be this-device-only; the bridge's certificate fingerprint in the
            // code still pins the Mac, and the bearer only reads the home network feed.
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SetupError.keychain }
    }

    func saveSetupCode(_ input: String) throws {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let credential = MediaBridgeCredential(code) else { throw SetupError.invalidCode }
        try storeCode(code)
        var local = Self.keychainQuery
        local[kSecAttrSynchronizable as String] = false
        SecItemDelete(local as CFDictionary)
        if self.credential != credential {
            stopBrowsing()
            devices = []
            setClimate([])
            lastHeard = nil
        }
        self.credential = credential
        needsCode = false
        startBrowsing()
    }

    func place(_ id: String, in roomName: String?) {
        guard let connection, let connectionID, connected, pendingPlacements[id] == nil else { return }
        let request = MediaBridgePlacement(id: id, roomName: roomName)
        guard let payload = try? JSONEncoder().encode(request) else { return }
        placementFailed = false
        pendingPlacements[id] = request
        connection.send(content: payload, contentContext: context(.text), isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.reconnect(connectionID) }
        })
    }

    func setPower(_ id: String, on: Bool) {
        guard let connection, let connectionID, connected, pendingPower[id] == nil,
              let payload = try? JSONEncoder().encode(MediaBridgePowerRequest(id: id, on: on)) else { return }
        powerFailed.remove(id)
        pendingPower[id] = on
        let request = UUID()
        powerRequests[id] = request
        // The Mac waits up to 15 seconds for the TV. With no answer by then, stop waiting here too.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, self.powerRequests[id] == request, self.pendingPower[id] != nil else { return }
            self.pendingPower[id] = nil
            self.powerFailed.insert(id)
        }
        connection.send(content: payload, contentContext: context(.text), isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.reconnect(connectionID) }
        })
    }

    // MARK: The player (21b)

    /// Sends one request on the feed; false when the Mac isn't there.
    @discardableResult
    private func post(_ request: MediaBridgePlayerRequest) -> Bool {
        guard let connection, let connectionID, connected, let payload = try? JSONEncoder().encode(request) else { return false }
        connection.send(content: payload, contentContext: context(.text), isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.reconnect(connectionID) }
        })
        return true
    }

    func send(_ command: MediaCommand, to id: String) {
        guard connected, requests.begin(command, on: id), post(.command(command, to: id)),
              requests.pending[id] == command else { return }
        let token = UUID()
        commandTokens[id] = token
        // The Mac gives the device 6 seconds; after 10 with no new state, it didn't work.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.commandTokens[id] == token else { return }
            self.requests.expire(command, on: id)
        }
    }

    /// Follows a drag: the newest level goes out about three times a second, and the last always does.
    func setVolume(_ level: Int, of ids: [String]) {
        guard connected else { return }
        for id in ids {
            requests.hold(level, on: id)
            guard volumeSenders.insert(id).inserted else { continue }
            Task { [weak self] in
                var sent: Int?
                while let self, let wanted = self.requests.unsent(on: id, after: sent) {
                    self.post(.volume(wanted, of: id))
                    sent = wanted
                    try? await Task.sleep(for: .milliseconds(300))
                }
                guard let self else { return }
                self.volumeSenders.remove(id)
                guard let sent else { return }
                self.reported(id)
                // A device that rounds to its own steps never reports this exact level.
                try? await Task.sleep(for: .seconds(6))
                if !self.volumeSenders.contains(id) { self.requests.release(sent, on: id) }
            }
        }
    }

    private func reported(_ id: String) {
        guard let device = devices.first(where: { $0.id == id }) else { return }
        requests.reported(device.row(bridgeConnected: connected).bridgePlayback, from: id,
                          sending: volumeSenders.contains(id))
    }

    /// Only an open popover asks for its picture, and `closeArtwork` drops it again.
    func openArtwork(_ item: MediaArtworkRequests.Item, for popover: UUID) {
        if artwork.open(item, for: popover) { post(.artwork(of: item.id)) }
    }

    func closeArtwork(for popover: UUID) { artwork.close(for: popover) }

    private func startBrowsing() {
        guard enabled, foreground, credential != nil, browser == nil else { return }
        let parameters = NWParameters()
        parameters.prohibitedInterfaceTypes = [.cellular]
        let browser = NWBrowser(for: .bonjour(type: Self.service, domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            let endpoints = results.map(\.endpoint).sorted { $0.debugDescription < $1.debugDescription }
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                self.endpoints = endpoints
                self.connectNext()
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed = state else { return }
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                self.stopBrowsing()
                self.scheduleRetry()
            }
        }
        browser.start(queue: .main)
    }

    private func stopBrowsing() {
        retry?.cancel()
        retry = nil
        disconnect()
        browser?.cancel()
        browser = nil
        endpoints = []
        attempted = []
    }

    private func connectNext() {
        guard connection == nil, retry == nil, let credential,
              let endpoint = endpoints.first(where: { !attempted.contains($0) }) else { return }
        attempted.insert(endpoint)
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            // The locally generated certificate is the identity in the pasted setup code.
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            let fingerprint = chain?.first.map { SHA256.hash(data: SecCertificateCopyData($0) as Data) }
            complete(fingerprint.map { Data($0) == credential.fingerprint } ?? false)
        }, .main)

        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = 512 * 1024
        options.setAdditionalHeaders([("Authorization", "Bearer " + credential.bearer)])
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.prohibitedInterfaceTypes = [.cellular]
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let connection = NWConnection(to: endpoint, using: parameters)
        let id = UUID()
        self.connection = connection
        connectionID = id
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                switch state {
                case .ready: self.receive(id)
                case .failed, .cancelled: self.reconnect(id)
                default: break
                }
            }
        }
        connection.start(queue: .main)
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.reconnect(id)
        }
    }

    private func receive(_ id: UUID) {
        connection?.receiveMessage { [weak self] data, context, _, error in
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            let closed = metadata?.opcode == .close || error != nil || context == nil
            let text = metadata?.opcode == .text ? data : nil
            let message = text.flatMap { try? JSONDecoder().decode(MediaBridgeMessage.self, from: $0) }
            let climate = text.flatMap { try? JSONDecoder().decode(MediaBridgeClimateMessage.self, from: $0) }
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                if closed {
                    self.reconnect(id)
                } else {
                    if let message { self.apply(message, connectionID: id) }
                    if let climate { self.apply(climate) }
                    self.receive(id)
                }
            }
        }
    }

    private func apply(_ message: MediaBridgeMessage, connectionID: UUID) {
        switch message {
        case .snapshot(let devices):
            lastHeard = .now
            var seen: Set<String> = []
            let next = devices.filter { seen.insert($0.id).inserted }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            // Only a change redraws the rooms that read it (32, S2).
            if self.devices != next { self.devices = next }
            noteTelevisions()
            for device in self.devices where pendingPower[device.id] == device.isOn {
                pendingPower[device.id] = nil
            }
            if !connected {
                connected = true
                watchdog?.cancel()
                monitor(connectionID)
            }
            for device in self.devices { reported(device.id) }
        case .device(let device):
            guard connected else { return }
            lastHeard = .now
            if let index = devices.firstIndex(where: { $0.id == device.id }) {
                if devices[index] != device { devices[index] = device }
            } else {
                devices.append(device)
                devices.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
            noteTelevisions()
            if let request = pendingPlacements[device.id], request.roomName == device.roomName {
                pendingPlacements[device.id] = nil
            }
            if let on = pendingPower[device.id], device.isOn == on {
                pendingPower[device.id] = nil
            }
            reported(device.id)
        case .placementError(let id):
            guard connected else { return }
            lastHeard = .now
            pendingPlacements[id] = nil
            placementFailed = true
        case .powerError(let id):
            guard connected else { return }
            lastHeard = .now
            if let id {
                pendingPower[id] = nil
                powerFailed.insert(id)
            } else {
                powerFailed.formUnion(pendingPower.keys)
                pendingPower = [:]
            }
        case .commandError(let id):
            guard connected else { return }
            lastHeard = .now
            if let id { requests.fail(id) }
        case .artwork(let id, let key, let data):
            guard connected else { return }
            lastHeard = .now
            guard artwork.received(id: id, key: key, data: data), let item = artwork.wanted else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.artwork.wanted == item else { return }
                self.post(.artwork(of: item.id))
            }
        }
    }

    /// A `climate` message, or a snapshot's list, replaces what's shown (20). It arrives after the
    /// snapshot that marks the connection as connected, since both come from one message.
    private func apply(_ message: MediaBridgeClimateMessage) {
        guard connected else { return }
        lastHeard = .now
        setClimate(message.climate)
    }

    /// Keeps the fresh readings and drops each one when it reaches 15 minutes (A6).
    private func setClimate(_ readings: [MediaBridgeClimate]) {
        climateExpiry?.cancel()
        climateExpiry = nil
        let fresh = MediaBridgeClimateRooms.fresh(readings, at: .now)
        if climate != fresh { climate = fresh }
        guard let expiry = MediaBridgeClimateRooms.nextExpiry(of: fresh) else { return }
        climateExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, expiry.timeIntervalSinceNow + 1)))
            guard !Task.isCancelled, let self else { return }
            self.setClimate(self.climate)
        }
    }

    private func monitor(_ id: UUID) {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.connectionID == id else { return }
                if let lastHeard = self.lastHeard, Date.now.timeIntervalSince(lastHeard) > 15 {
                    self.reconnect(id)
                    return
                }
                self.ping(id)
            }
        }
    }

    private func ping(_ id: UUID) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .ping)
        metadata.setPongHandler(.main) { [weak self] error in
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                if error == nil { self.lastHeard = .now } else { self.reconnect(id) }
            }
        }
        let context = NWConnection.ContentContext(identifier: "media-ping", metadata: [metadata])
        connection?.send(content: Data(), contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func context(_ opcode: NWProtocolWebSocket.Opcode) -> NWConnection.ContentContext {
        NWConnection.ContentContext(identifier: "media-message",
                                    metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
    }

    private func disconnect() {
        connectionID = nil
        connection?.cancel()
        connection = nil
        watchdog?.cancel()
        watchdog = nil
        connected = false
        if !pendingPlacements.isEmpty { placementFailed = true }
        pendingPlacements = [:]
        powerFailed.formUnion(pendingPower.keys)
        pendingPower = [:]
        requests.disconnect()
        artwork.disconnect()
    }

    private func reconnect(_ id: UUID) {
        guard connectionID == id else { return }
        disconnect()
        connectNext()
        if connection == nil { scheduleRetry() }
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.attempted = []
            self.startBrowsing()
            self.connectNext()
        }
    }

    enum SetupError: Error {
        case invalidCode, keychain
    }
}

nonisolated struct MediaBridgeCredential: Equatable, Sendable {
    let fingerprint: Data
    let bearer: String

    init?(_ code: String) {
        let parts = code.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "v1", parts[1].utf8.count == 64,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (32...128).contains(parts[2].utf8.count),
              parts[2].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        let hex = Array(parts[1])
        fingerprint = Data(stride(from: 0, to: 64, by: 2).compactMap { index in
            UInt8(String(hex[index...index + 1]), radix: 16)
        })
        bearer = String(parts[2])
    }
}
#endif
