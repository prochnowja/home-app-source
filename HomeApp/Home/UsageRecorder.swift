#if targetEnvironment(macCatalyst)
import Darwin
import HomeKit
import Observation
import UIKit

/// Records when devices change, on the Mac mini only (P3). `HomeKitStore` passes on HomeKit's
/// notifications, and every 5 minutes this reads every value again to catch missed ones. It only
/// reads: nothing here changes an accessory or the home.
@Observable
final class UsageRecorder {
    static let enabledKey = "recordUsageOnThisMac"
    /// The one that records, for writes the store makes outside itself.
    private(set) static weak var current: UsageRecorder?
    static let directory = URL.applicationSupportDirectory.appending(path: "Home App/Usage", directoryHint: .isDirectory)
    /// The media bridge's log of what played, on the same Mac (`Tools/MediaBridge`).
    static let mediaDirectory = URL.applicationSupportDirectory.appending(path: "HomeApp Media Bridge/Usage", directoryHint: .isDirectory)

    private(set) var enabled = UserDefaults.standard.bool(forKey: UsageRecorder.enabledKey)
    private(set) var lastEvent: Date?
    private(set) var eventsToday = 0
    private(set) var writeFailed = false
    /// Another copy of the app on this Mac is recording.
    private(set) var otherCopy = false
    /// Called when recording starts and every 5 minutes, once the log is written, so it can be
    /// read into what the Usage pages show.
    @ObservationIgnored var logged: () -> Void = {}
    /// The scene a room shows, as its key (P3d, H7); nil when it can't be told.
    @ObservationIgnored var shownScene: (_ room: String, _ cameOn: Date) async -> String? = { _, _ in nil }
    /// Whether everything a scene sets matches, read from the accessories; nil when it can't be told.
    @ObservationIgnored var matches: (_ scene: UUID) async -> Bool? = { _ in nil }
    /// The keys of the scenes chosen as a room's bedtime or Good Morning scene.
    @ObservationIgnored var taggedScenes: () -> Set<String> = { [] }

    @ObservationIgnored private var home: HMHome?
    @ObservationIgnored private var file: UsageLogFile?
    @ObservationIgnored private var lock: FileHandle?
    @ObservationIgnored private var logic: UsageLogic?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var countedDay: Date?
    /// Events the disk refused, written with the next ones.
    @ObservationIgnored private var unwritten: [UsageEvent] = []
    @ObservationIgnored private var accessoryIDs: Set<UUID> = []
    @ObservationIgnored private var quitObserver: (any NSObjectProtocol)?
    /// Keeps App Nap and automatic termination away while recording with no window in front.
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    /// Re-reads under way, so a slow one isn't asked again and a notification beside one is marked.
    @ObservationIgnored private var reading: [UUID: Date] = [:]
    @ObservationIgnored private var homeAppAtLastSweep: Bool?
    @ObservationIgnored private var hub = UsageHub()
    /// Whether many devices are quiet at once (P3g), as saved after each re-read.
    @ObservationIgnored private var outage = UsageOutage()
    /// Devices that came on, until their room settles and its scene is read.
    @ObservationIgnored private var sceneWatch = UsageSceneWatch()
    @ObservationIgnored private var sceneTask: Task<Void, Never>?
    /// The last run time seen of each scene (F23a).
    @ObservationIgnored private var sceneRuns = UsageSceneRuns()
    @ObservationIgnored private var runsTask: Task<Void, Never>?
    @ObservationIgnored private var runWatch = UsageRunWatch()
    @ObservationIgnored private var likelyTask: Task<Void, Never>?
    /// The watched scenes' own IDs; one whose name another shares isn't in it.
    @ObservationIgnored private var watchedIDs: [String: UUID] = [:]
    /// How long after a change HomeKit's run times are looked at.
    private static let runsDelay: Duration = .seconds(5)

    /// One accessory's re-read: it isn't responding when every value failed.
    private final class Sweep {
        let accessory: String
        let room: String?
        /// The 5-minute re-read it's part of; nil when only this accessory is read.
        let round: UsageRound?
        var asked: [UUID: Date] = [:]
        var remaining = 0
        var succeeded = false

        init(accessory: String, room: String?, round: UsageRound?) {
            self.accessory = accessory
            self.room = room
            self.round = round
        }
    }
    /// How long HomeKit has to answer a read.
    private static let readTimeout: Duration = .seconds(120)

    init() {
        Self.current = self
        // Quitting ends the averages and gaps in progress properly.
        quitObserver = NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    var isRecording: Bool { logic?.isRecording == true }
    /// What the heartbeat says about the last re-read (P3g).
    var outageReport: UsageOutage.Report { outage.report }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { stop() }
    }

    // MARK: From HomeKitStore

    func homeLoaded(_ home: HMHome) {
        if let old = self.home, old.uniqueIdentifier != home.uniqueIdentifier { stop() }
        self.home = home
        let now = Set(home.accessories.map(\.uniqueIdentifier))
        // One taken out of the home stops being known, rather than staying as it was.
        for id in accessoryIDs.subtracting(now) {
            write(logic?.notResponding(id.uuidString, room: nil, at: .now, sinceLastContact: false))
        }
        accessoryIDs = now
        if enabled { start() }
    }

    func homeLost() {
        stop()
        home = nil
    }

    func changed(_ value: Double, source: UsageSource, characteristic: UUID, notifications: UsageEvent.Notifications, at date: Date) {
        guard isRecording else { return }
        write(logic?.reading(UsageReading(source: source, value: value, at: date, how: .notification,
                                          notifications: notifications, homeApp: Self.homeAppIsOpen() ? .open : .closed,
                                          duringReread: reading[characteristic] != nil)))
    }

    /// The store reads an accessory again itself (the window came back, its services changed), so
    /// the recorder does too: what each notification is compared with stays the recorder's own.
    func readAgain(_ accessory: HMAccessory) {
        guard isRecording else { return }
        reread(accessory, homeApp: homeApp(now: Self.homeAppIsOpen()))
    }

    /// Home App on this Mac changed a value itself.
    func wrote(_ value: Double, to characteristic: HMCharacteristic, at date: Date) {
        guard isRecording, let service = characteristic.service, let accessory = service.accessory,
              let source = Self.source(accessory, service, characteristic) else { return }
        write(logic?.reading(UsageReading(source: source, value: value, at: date, how: .app,
                                          notifications: Self.notifications(characteristic),
                                          homeApp: Self.homeAppIsOpen() ? .open : .closed)))
    }

    func reachabilityChanged(_ accessory: UUID, room: UUID?, reachable: Bool, at date: Date) {
        guard isRecording else { return }
        if reachable {
            // Its next value, asked for now, ends the gap.
            if let found = home?.accessories.first(where: { $0.uniqueIdentifier == accessory }) { reread(found, homeApp: homeApp(now: Self.homeAppIsOpen())) }
        } else {
            write(logic?.notResponding(accessory.uuidString, room: room?.uuidString, at: date, sinceLastContact: false))
        }
    }

    func hubChanged(_ state: HMHomeHubState, home: UUID, at date: Date) {
        guard home == self.home?.uniqueIdentifier else { return }
        note(Self.hub(state), at: date)
    }

    private func note(_ state: UsageEvent.Hub, at date: Date) {
        guard isRecording else { return }
        write(hub.look(state, at: date))
    }

    // MARK: Running

    private func start() {
        guard let home, !isRecording else { return }
        if file == nil { file = try? UsageLogFile(directory: Self.directory) }
        guard let file else {
            writeFailed = true
            return
        }
        if lock == nil { lock = file.lock() }
        otherCopy = lock == nil
        guard !otherCopy else {
            // Takes over once the other copy quits.
            loop?.cancel()
            loop = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                self?.start()
            }
            return
        }
        if logic == nil { logic = UsageLogic(lastSeen: file.lastSeen()) }
        countToday(.now)
        write(logic?.start(at: .now))
        hub = UsageHub()
        note(Self.hub(home.homeHubState), at: .now)
        loadSceneRuns()
        outage = UsageOutage.saved(outageKey.flatMap(UserDefaults.standard.data(forKey:)))
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .automaticTerminationDisabled, .suddenTerminationDisabled],
            reason: "Recording device usage")
        loop = Task { [weak self] in
            self?.lookAtScenes()
            self?.sweep()
            self?.logged()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(UsageLogic.interval), tolerance: .seconds(1)) } catch { return }
                guard let self else { return }
                self.write(self.logic?.tick(at: .now))
                self.lookAtScenes()
                self.logged()
                self.sweep()
            }
        }
    }

    private func stop() {
        loop?.cancel()
        loop = nil
        write(logic?.stop(at: .now))
        sceneTask?.cancel()
        sceneTask = nil
        sceneWatch = UsageSceneWatch()
        runsTask?.cancel()
        runsTask = nil
        likelyTask?.cancel()
        likelyTask = nil
        runWatch.forget()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        // A re-read under way gets no line: its answers don't count from here on, and the devices still
        // to answer haven't failed.
        reading = [:]
        homeAppAtLastSweep = nil
        otherCopy = false
        try? lock?.close()
        lock = nil
    }

    private func sweep() {
        guard let home else { return }
        let isOpen = Self.homeAppIsOpen()
        let state = homeApp(now: isOpen)
        homeAppAtLastSweep = isOpen
        let round = UsageRound()
        for accessory in home.accessories { reread(accessory, homeApp: state, round: round) }
        // Nothing to wait for.
        if round.isOver { finish(round, at: .now) }
    }

    /// A change a re-read finds happened since the last sweep, so Home counts as open or closed
    /// only if it was at both.
    private func homeApp(now isOpen: Bool) -> UsageEvent.HomeApp {
        if let before = homeAppAtLastSweep, before != isOpen { return .mixed }
        return isOpen ? .open : .closed
    }

    private func reread(_ accessory: HMAccessory, homeApp: UsageEvent.HomeApp, round: UsageRound? = nil) {
        let sweep = Sweep(accessory: accessory.uniqueIdentifier.uuidString, room: accessory.room?.uniqueIdentifier.uuidString, round: round)
        var isBeingRead = false
        for service in accessory.services {
            for characteristic in service.characteristics {
                guard let source = Self.source(accessory, service, characteristic) else { continue }
                if characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification), !characteristic.isNotificationEnabled {
                    characteristic.enableNotification(true) { error in
                        if let error { Log.debug("usage: notification not enabled: \(error.localizedDescription)") }
                    }
                }
                guard characteristic.properties.contains(HMCharacteristicPropertyReadable) else { continue }
                let id = characteristic.uniqueIdentifier
                guard reading[id] == nil else {
                    isBeingRead = true
                    continue
                }
                let asked = Date.now
                reading[id] = asked
                sweep.asked[id] = asked
                sweep.remaining += 1
                let notifications = Self.notifications(characteristic)
                characteristic.readValue { [weak self] error in
                    let value = error == nil ? (characteristic.value as? NSNumber)?.doubleValue : nil
                    let date = Date.now, answered = error == nil
                    let refusal = error.map(UsageRound.name)
                    Task { @MainActor in
                        guard let self else { return }
                        // Stopped, or asked again, since.
                        guard self.reading[id] == asked else { return }
                        self.reading[id] = nil
                        if answered { sweep.succeeded = true }
                        if let refusal { sweep.round?.refused(refusal) }
                        if let value {
                            self.write(self.logic?.reading(UsageReading(source: source, value: value, at: date, how: .reread,
                                                                        notifications: notifications, homeApp: homeApp)))
                        }
                        sweep.remaining -= 1
                        if sweep.remaining == 0 { self.finish(sweep, at: date) }
                    }
                }
            }
        }
        guard sweep.remaining > 0 else {
            if isBeingRead { round?.skip(sweep.accessory) }
            return
        }
        round?.ask()
        // A read HomeKit never answers counts as failed.
        Task { [weak self] in
            try? await Task.sleep(for: Self.readTimeout)
            guard let self, sweep.remaining > 0 else { return }
            let unanswered = sweep.asked.filter { self.reading[$0.key] == $0.value }
            guard !unanswered.isEmpty else { return }
            for id in unanswered.keys { self.reading[id] = nil }
            sweep.remaining = 0
            sweep.round?.timedOut(unanswered.count)
            self.finish(sweep, at: .now)
        }
    }

    private func finish(_ sweep: Sweep, at date: Date) {
        if !sweep.succeeded { write(logic?.notResponding(sweep.accessory, room: sweep.room, at: date, sinceLastContact: true)) }
        guard let round = sweep.round else { return }
        round.finished(sweep.accessory, answered: sweep.succeeded)
        if round.isOver { finish(round, at: date) }
    }

    /// Every device of a 5-minute re-read has answered, failed or run out of time (P3g).
    private func finish(_ round: UsageRound, at date: Date) {
        guard isRecording, let home else { return }
        let state = Self.hub(home.homeHubState)
        note(state, at: date)
        write([round.event(at: date, hub: state)])
        outage.add(round.answers, home: Set(home.accessories.map(\.uniqueIdentifier.uuidString)), hub: state, at: date)
        if let outageKey, let data = try? JSONEncoder().encode(outage) { UserDefaults.standard.set(data, forKey: outageKey) }
    }

    private var outageKey: String? { home.map { "usageOutage-" + UsageID.home($0.uniqueIdentifier.uuidString) } }

    // MARK: Scenes (P3d, H7)

    /// Waits for each room where a light or air device came on to settle, then logs the scene it
    /// shows. It only reads.
    private func watchScenes(_ events: [UsageEvent]) {
        for event in events { sceneWatch.note(event) }
        guard isRecording, sceneTask == nil, sceneWatch.next != nil else { return }
        sceneTask = Task { [weak self] in
            while let next = self?.sceneWatch.next {
                let wait = next.timeIntervalSinceNow
                if wait > 0 {
                    // More may change meanwhile, so it looks again after.
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    continue
                }
                await self?.logScene()
                if Task.isCancelled { return }
            }
            self?.sceneTask = nil
        }
    }

    private func logScene() async {
        guard let (room, since) = sceneWatch.settled(at: .now) else { return }
        let key = await shownScene(room, since)
        guard !Task.isCancelled, isRecording else { return }
        let arrivals = sceneWatch.take(room, since: since)
        guard let key else { return }
        let now = Date.now
        write(arrivals.map { arrival in
            var event = UsageEvent(kind: .scene, at: now, service: arrival.service, room: room, device: arrival.device, what: arrival.what)
            event.after = arrival.at
            event.scene = key
            return event
        })
    }

    // MARK: When scenes run (F23a)

    private var sceneRunsKey: String? { home.map { "sceneRunsSeen-" + UsageID.home($0.uniqueIdentifier.uuidString) } }

    private func loadSceneRuns() {
        sceneRuns = sceneRunsKey.flatMap(UserDefaults.standard.data(forKey:)).flatMap { try? JSONDecoder().decode(UsageSceneRuns.self, from: $0) } ?? UsageSceneRuns()
    }

    /// The home's scenes, an automation's own "… Actions" scenes too, but not the actions HomeKit
    /// keeps inside an automation, which aren't a scene.
    private var scenes: [HMActionSet] { home?.actionSets.filter { $0.actionSetType != HMActionSetTypeTriggerOwned } ?? [] }

    private func lookAtScenes() {
        lookAtRuns()
        followScenes()
    }

    /// Logs each run time HomeKit has that's new. It only reads.
    private func lookAtRuns() {
        guard isRecording else { return }
        var runs = sceneRuns
        let events = runs.look(scenes.compactMap { scene in scene.lastExecutionDate.map { (UsageID.scene(scene.name), $0) } }, at: .now)
        guard !events.isEmpty else { return }
        sceneRuns = runs
        write(events)
        // Only once they're in the log: after a crash they're looked at again, and a run is saved once.
        if unwritten.isEmpty, let sceneRunsKey, let data = try? JSONEncoder().encode(runs) { UserDefaults.standard.set(data, forKey: sceneRunsKey) }
    }

    /// What each scene sets now, for the watch (F3e, L1).
    private func followScenes() {
        var ids: [String: UUID] = [:], values: [String: [UsageRunWatch.Field: Double]] = [:]
        for (key, scenes) in Dictionary(grouping: scenes, by: { UsageID.scene($0.name) }) where scenes.count == 1 && UsageRunWatch.isWatched(scenes[0].name) {
            ids[key] = scenes[0].uniqueIdentifier
            for case let action as HMCharacteristicWriteAction<NSCopying> in scenes[0].actions {
                guard let service = action.characteristic.service, let what = UsageNames.value(action.characteristic.characteristicType),
                      let value = (action.targetValue as? NSNumber)?.doubleValue else { continue }
                values[key, default: [:]][.init(service: service.uniqueIdentifier.uuidString, what: what)] = value
            }
        }
        watchedIDs = ids
        if runWatch.scenes != values { runWatch.scenes = values }
    }

    /// Whether a scene that may have run is one to save (L10), as the home and its tags are now.
    private func isSaved(_ scene: String) -> Bool {
        guard let id = watchedIDs[scene], let name = scenes.first(where: { $0.uniqueIdentifier == id })?.name else { return false }
        let automations = (home?.triggers ?? []).filter { $0.actionSets.contains { $0.uniqueIdentifier == id } }
        return UsageRunWatch.isSaved(name, automations: automations.map(UsageRunWatch.Start.starts), isTagged: taggedScenes().contains(scene))
    }

    /// After a device changed: a scene may have run.
    private func watchRuns(_ events: [UsageEvent]) {
        for event in events { runWatch.note(event) }
        guard isRecording, events.contains(where: { $0.kind == .change }) else { return }
        if runsTask == nil {
            runsTask = Task { [weak self] in
                do { try await Task.sleep(for: Self.runsDelay) } catch { return }
                self?.runsTask = nil
                self?.lookAtRuns()
            }
        }
        guard likelyTask == nil, runWatch.next != nil else { return }
        likelyTask = Task { [weak self] in
            while let next = self?.runWatch.next {
                let wait = next.timeIntervalSinceNow
                if wait > 0 {
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    continue
                }
                await self?.logLikelyRuns()
                if Task.isCancelled { return }
            }
            self?.likelyTask = nil
        }
    }

    /// The scenes that have just come to match, when HomeKit has no run for them (B2).
    private func logLikelyRuns() async {
        let ran = await UsageRunWatch.ran(runWatch.settled(at: .now).filter { isSaved($0.scene) }) { [weak self] scene in
            guard let self, let id = watchedIDs[scene] else { return nil }
            return await matches(id)
        }
        guard !ran.isEmpty, !Task.isCancelled, isRecording else { return }
        lookAtRuns()
        for run in ran {
            guard let id = watchedIDs[run.scene], !UsageRunWatch.isExplained(run.at, by: otherRuns(than: id)) else { continue }
            write([.sceneRun(run.scene, ran: run.at, isLikely: true, at: .now)])
        }
    }

    /// When any scene, or an automation that doesn't run this one, last ran. An automation that does
    /// run it says nothing against it: its time is there though HomeKit may have none for the scene.
    private func otherRuns(than scene: UUID) -> [Date] {
        let automations = (home?.triggers ?? []).filter { trigger in !trigger.actionSets.contains { $0.uniqueIdentifier == scene } }
        return (scenes + automations.flatMap(\.actionSets)).compactMap(\.lastExecutionDate)
    }

    // MARK: The log

    private func write(_ events: [UsageEvent]?) {
        guard let events, !events.isEmpty, let file else { return }
        defer {
            watchScenes(events)
            watchRuns(events)
        }
        do {
            try file.append(unwritten + events)
            unwritten = []
            writeFailed = false
        } catch {
            unwritten += events
            writeFailed = true
            Log.debug("usage: couldn't write the log")
            return
        }
        for event in events where event.kind.isCounted {
            if countedDay.map({ !Calendar.current.isDate($0, inSameDayAs: event.at) }) ?? true {
                countedDay = event.at
                eventsToday = 0
            }
            eventsToday += 1
            lastEvent = event.at
        }
    }

    private func countToday(_ now: Date) {
        let events = (file?.events(on: now) ?? []).filter(\.kind.isCounted)
        countedDay = now
        eventsToday = events.count
        lastEvent = events.last?.at
    }

    // MARK: Reading HomeKit

    private static func hub(_ state: HMHomeHubState) -> UsageEvent.Hub {
        switch state {
        case .connected: .connected
        case .disconnected: .disconnected
        case .notAvailable: .notAvailable
        @unknown default: .unknown
        }
    }

    nonisolated static func notifications(_ characteristic: HMCharacteristic) -> UsageEvent.Notifications {
        guard characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification) else { return .unsupported }
        return characteristic.isNotificationEnabled ? .on : .off
    }

    /// Nil for a value the app doesn't watch.
    static func source(_ accessory: HMAccessory, _ service: HMService, _ characteristic: HMCharacteristic) -> UsageSource? {
        guard HomeKitStore.shownTypes.contains(characteristic.characteristicType.uppercased()),
              let what = UsageNames.value(characteristic.characteristicType) else { return nil }
        return UsageSource(accessory: accessory.uniqueIdentifier.uuidString, service: service.uniqueIdentifier.uuidString,
                           room: accessory.room?.uniqueIdentifier.uuidString,
                           device: UsageNames.device(service.serviceType), what: what)
    }

    /// Whether this user has Apple's Home app open, from the process list: `NSWorkspace` isn't
    /// available to Mac Catalyst apps.
    private static func homeAppIsOpen() -> Bool {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&query, 4, nil, &size, nil, 0) == 0, size > 0 else { return false }
        // Room for processes that start between the two calls.
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = processes.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&query, 4, &processes, &size, nil, 0) == 0 else { return false }
        return processes.prefix(size / MemoryLayout<kinfo_proc>.stride).contains { process in
            withUnsafeBytes(of: process.kp_proc.p_comm) { $0.prefix { $0 != 0 }.elementsEqual("Home".utf8) }
        }
    }
}
#endif
