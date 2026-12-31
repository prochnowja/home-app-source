import Foundation
import Observation

/// How the scan reaches the lights (15): the room's writes, and saving a scene.
struct LightMatchWriter {
    var write: @MainActor ([ChannelWrite]) async -> [String]
    /// Creates or replaces the scene of that name with these writes; false if HomeKit refused.
    var saveScene: @MainActor (String, [ChannelWrite]) async -> Bool
}

/// One run of Match Lights: Find (save each light's state, flash each alone to find its patch),
/// Match (step each light until its patch looks like the target's) and Done (Undo, nudges, Save
/// Scene). Cancel, Stop and the app going to the background put the saved states back. Writes go
/// one batch at a time, each waited for, so HomeKit is never flooded.
@MainActor
@Observable
final class LightMatchSession {
    enum Phase: Equatable {
        /// Waiting for Start Scan.
        case ready
        case finding
        /// Spots found: rings can be moved and the target picked.
        case found
        case matching
        case done
        /// Cancelled or stopped: the lights were put back (or `failures` says which weren't).
        case stopped
        /// The camera can't be used; nothing was changed.
        case unavailable(String)
    }

    /// Settling times: a light's fade and the camera catching up.
    struct Timing {
        var settleCamera: Duration = .seconds(1)
        var settleFind: Duration = .seconds(2)
        var settleStep: Duration = .milliseconds(1500)
        var nudgeGap: Duration = .milliseconds(300)
        var framesPerReading = 5
    }

    let groupName: String
    let symbol: String
    let members: [MatchMember]
    /// Each light as it was before the scan.
    let saved: [String: LightSetting]

    private(set) var phase: Phase = .ready
    private(set) var current: [String: LightSetting]
    private(set) var spots: [String: SpotPoint] = [:]
    private(set) var found: Set<String> = []
    /// The light being found or matched now.
    private(set) var active: String?
    /// Readings with every light on at its saved values (the "before" dots), and the latest.
    private(set) var before: [String: LinearRGB] = [:]
    private(set) var latest: [String: LinearRGB] = [:]
    private(set) var progress: [String: MemberProgress] = [:]
    private(set) var goal: MatchGoal?
    var target: MatchTarget
    private(set) var restoring = false
    private(set) var failures: [String] = []
    private(set) var savingScene = false
    private(set) var sceneSaved = false
    private(set) var sceneFailed = false
    /// The camera is running (its preview can show).
    private(set) var cameraReady = false

    @ObservationIgnored let source: any WallSource
    @ObservationIgnored private let writer: LightMatchWriter
    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var nudging: Task<Void, Never>?
    @ObservationIgnored private var dirty: Set<String> = []
    /// Something was written since the saved states were taken.
    @ObservationIgnored private(set) var touched = false
    /// A put-back that didn't fully land (the app went to the background): tried again on return.
    @ObservationIgnored private(set) var restorePending = false

    init(groupName: String, symbol: String, members: [MatchMember], saved: [String: LightSetting],
         source: any WallSource, writer: LightMatchWriter, timing: Timing = Timing()) {
        self.groupName = groupName
        self.symbol = symbol
        self.members = members
        self.saved = saved
        current = saved
        self.source = source
        self.writer = writer
        self.timing = timing
        // The last member is the usual pick (the brief), else the average.
        target = members.last.map { .member($0.id) } ?? .average
    }

    convenience init(device: Device, source: any WallSource, writer: LightMatchWriter, timing: Timing = Timing()) {
        let channels = device.channels.filter { $0.color != nil || $0.level != nil }
        self.init(groupName: device.name, symbol: device.icon, members: channels.map(MatchMember.init),
                  saved: Dictionary(channels.map { ($0.id, LightSetting($0)) }, uniquingKeysWith: { first, _ in first }),
                  source: source, writer: writer, timing: timing)
    }

    var sceneName: String { String(localized: "\(groupName) Matched") }
    var isRunning: Bool { phase == .finding || phase == .matching }
    /// Lights in Adaptive Lighting now; the app can't turn it back on after.
    var adaptiveNames: [String] { members.filter { saved[$0.id]?.color == .adaptive }.map(\.name) }
    var canWarmWhite: Bool { members.contains(where: \.supportsWhite) }

    func member(_ id: String) -> MatchMember? { members.first { $0.id == id } }

    // MARK: Camera

    func prepare() async {
        if let problem = await source.prepare() {
            phase = .unavailable(problem)
        } else {
            cameraReady = true
        }
    }

    // MARK: Find

    func startScan() {
        guard phase == .ready || phase == .stopped else { return }
        phase = .finding
        failures = []
        sceneSaved = false
        run = Task { await find() }
    }

    private func find() async {
        do {
            // Every light on at its own values, so the camera settles on the scene as it is.
            try await send(members.map { ChannelWrite(channelID: $0.id, on: true) })
            try await pause(timing.settleCamera)
            await source.lock()
            try await send(members.map { ChannelWrite(channelID: $0.id, on: false) })
            try await pause(timing.settleFind)
            guard let dark = await averageFrame() else { throw CancellationError() }
            var lit: [String: WallFrame] = [:]
            for member in members {
                active = member.id
                try await send([ChannelWrite(channelID: member.id, on: true)])
                try await pause(timing.settleFind)
                lit[member.id] = await averageFrame()
                try await send([ChannelWrite(channelID: member.id, on: false)])
            }
            active = nil
            let spots = LightMatcher.findSpots(dark: dark, lit: lit)
            found = Set(spots.keys)
            for (index, member) in members.enumerated() {
                self.spots[member.id] = spots[member.id] ?? LightMatcher.fallbackSpot(index: index, of: members.count)
            }
            // All back on as they were (lights that were off come on for the match).
            for member in members { current[member.id]?.isOn = true }
            try await send(LightMatcher.writes(current, members: members))
            try await pause(timing.settleFind)
            // Darker until no patch clips, so a bright one reads true.
            var readings = await read()
            var tries = 0
            while readings.values.contains(where: { $0.maxChannel >= LightMatcher.clipLevel }), tries < 6,
                  await source.lowerExposure() {
                tries += 1
                try await pause(.milliseconds(300))
                readings = await read()
            }
            try Task.checkCancellation()
            before = readings
            latest = readings
            updateGoal()
            phase = .found
        } catch {
            // Cancelled: `stop` puts the lights back. No frames: the camera stopped.
            guard !Task.isCancelled else { return }
            active = nil
            await restore()
            source.unlock()
            phase = .unavailable(String(localized: "The camera stopped sending pictures. Your lights were put back."))
        }
    }

    /// A ring moved by hand: read its new patch.
    func moveSpot(_ id: String, to point: SpotPoint) {
        guard phase == .found else { return }
        spots[id] = SpotPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        found.insert(id)
    }

    func refreshReadings() async {
        guard phase == .found else { return }
        let readings = await read()
        guard phase == .found else { return }
        before = readings
        latest = readings
        updateGoal()
    }

    func updateGoal() {
        goal = LightMatcher.goal(target, members: members, readings: before, settings: current)
    }

    // MARK: Match

    func startMatch() {
        guard phase == .found else { return }
        phase = .matching
        run = Task { await match() }
    }

    private func match() async {
        do {
            if target == .warmWhite {
                for member in members where member.supportsWhite {
                    current[member.id]?.color = .white(kelvin: 2700)
                }
                try await send(LightMatcher.writes(current, members: members.filter(\.supportsWhite)))
                try await pause(timing.settleFind)
                latest = await read()
            } else {
                latest = before
            }
            guard var goal = LightMatcher.goal(target, members: members, readings: latest, settings: current) else {
                phase = .done
                source.unlock()
                return
            }
            self.goal = goal
            for member in members {
                progress[member.id] = MemberProgress(knob: LightMatcher.knob(for: member, isTarget: target == .member(member.id), goal: goal))
            }
            // Two passes: a light matched first can drift as its neighbors change.
            for pass in 0..<2 {
                if pass == 1 {
                    goal = LightMatcher.lowered(goal, members: members, readings: latest, settings: current)
                    self.goal = goal
                }
                for member in members {
                    guard var state = progress[member.id] else { continue }
                    if pass == 1 {
                        guard let reading = latest[member.id] else { continue }
                        if LightMatcher.isMatched(reading, goal, brightnessOnly: state.knob == .brightnessOnly) {
                            state.outcome = .matched
                            progress[member.id] = state
                            continue
                        }
                        guard state.steps < LightMatcher.maxSteps else { continue }
                        state.outcome = nil
                    }
                    active = member.id
                    while state.outcome == nil {
                        try Task.checkCancellation()
                        guard let reading = latest[member.id], let setting = current[member.id] else {
                            state.outcome = .closeEnough
                            break
                        }
                        progress[member.id] = state
                        guard let next = LightMatcher.step(member, setting: setting, reading: reading, goal: goal, progress: &state) else { break }
                        current[member.id] = next
                        progress[member.id] = state
                        try await send(LightMatcher.writes([member.id: next], members: [member]))
                        try await pause(timing.settleStep)
                        latest = await read()
                    }
                    progress[member.id] = state
                }
                latest = await read()
            }
            try Task.checkCancellation()
            active = nil
            phase = .done
            source.unlock()
        } catch {
            // Stopped: `stop` puts the lights back.
        }
    }

    // MARK: Done

    /// A small change by hand, sent at once; taps coalesce so only the latest goes.
    func nudge(_ id: String, _ nudge: MatchNudge) {
        guard phase == .done, let member = member(id), let setting = current[id] else { return }
        let next = LightMatcher.nudged(setting, member, nudge)
        guard next != setting else { return }
        current[id] = next
        sceneSaved = false
        dirty.insert(id)
        guard nudging == nil else { return }
        nudging = Task {
            while !dirty.isEmpty, !Task.isCancelled {
                let ids = dirty
                dirty = []
                touched = true
                failures = await writer.write(LightMatcher.writes(current.filter { ids.contains($0.key) }, members: members))
                try? await Task.sleep(for: timing.nudgeGap)
            }
            nudging = nil
        }
    }

    func saveScene() async {
        guard phase == .done, !savingScene else { return }
        savingScene = true
        sceneFailed = false
        let ok = await writer.saveScene(sceneName, LightMatcher.writes(current, members: members))
        savingScene = false
        sceneSaved = ok
        sceneFailed = !ok
    }

    /// Undo after Done: every light back as it was, and Done again.
    func undo() async {
        guard phase == .done else { return }
        await restore()
        phase = .stopped
    }

    // MARK: Stop

    /// Cancel or Stop: ends the run, waits for its last write, then puts every light back.
    func stop() async {
        run?.cancel()
        await run?.value
        run = nil
        if touched { await restore() }
        active = nil
        source.unlock()
        switch phase {
        case .finding, .found, .matching: phase = .stopped
        default: break
        }
    }

    /// The app is going to the background: the camera is gone, so a scan can't go on.
    func appWillLeave() async {
        guard isRunning || phase == .found else { return }
        await stop()
    }

    /// Back from the background: a put-back that didn't land is tried again.
    func appDidReturn() async {
        guard restorePending, !restoring else { return }
        await restore()
    }

    /// Closing the screen: a scan or a found state is undone; a match that's done stays.
    func close() async {
        if phase == .done {
            nudging?.cancel()
            await nudging?.value
        } else {
            await stop()
        }
        source.stop()
    }

    private func restore() async {
        nudging?.cancel()
        await nudging?.value
        nudging = nil
        dirty = []
        restoring = true
        failures = await writer.write(LightMatcher.writes(saved, members: members))
        restorePending = !failures.isEmpty
        if failures.isEmpty { touched = false }
        current = saved
        restoring = false
    }

    // MARK: Helpers

    private func send(_ writes: [ChannelWrite]) async throws {
        try Task.checkCancellation()
        guard !writes.isEmpty else { return }
        touched = true
        let failed = await writer.write(writes)
        if !failed.isEmpty { failures = failed }
        try Task.checkCancellation()
    }

    private func pause(_ duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }

    private func averageFrame() async -> WallFrame? {
        LightMatcher.average(await source.frames(timing.framesPerReading))
    }

    private func read() async -> [String: LinearRGB] {
        guard let frame = await averageFrame() else { return latest }
        return spots.mapValues { LightMatcher.reading(frame, at: $0) }
    }
}
