import Foundation
import HomeKit
import Observation

/// The stills closed cameras show (7d): each camera on screen takes a new one about every
/// 10 seconds, and only the latest is kept, in memory. A camera shown by several cards is asked
/// once. A camera that doesn't answer keeps its last still, with its age, and is asked less often.
@Observable
final class RoomCameraStills {
    typealias MakeRequest = (RoomCamera) -> (any RoomCameraRequest)?

    /// One camera's latest still.
    @Observable
    final class Still {
        fileprivate(set) var frame: RoomCameraFrame?
        fileprivate(set) var takenAt: Date?
        /// When the camera was last asked, so an old still's age is current each time it's shown.
        fileprivate(set) var checkedAt = Date.distantPast

        /// When the still was taken, once it's too old to pass for a current one.
        var oldSince: Date? {
            guard let takenAt, checkedAt.timeIntervalSince(takenAt) > 30 else { return nil }
            return takenAt
        }
    }

    private struct Following {
        var requests: [UUID: MakeRequest] = [:]
        var loop: Task<Void, Never>?
    }

    private let interval: Duration
    private let longestInterval: Duration
    private let timeout: Duration
    @ObservationIgnored private var stills: [String: Still] = [:]
    @ObservationIgnored private var following: [String: Following] = [:]

    init(interval: Duration = .seconds(10), longestInterval: Duration = .seconds(60), timeout: Duration = .seconds(10)) {
        self.interval = interval
        self.longestInterval = longestInterval
        self.timeout = timeout
    }

    isolated deinit { clear() }

    func still(for cameraID: String) -> Still {
        if let still = stills[cameraID] { return still }
        let still = Still()
        stills[cameraID] = still
        return still
    }

    /// Keeps the camera's still current until the calling task is cancelled.
    func follow(_ camera: RoomCamera, makeRequest: @escaping MakeRequest) async {
        guard !Task.isCancelled else { return }
        let follower = UUID()
        following[camera.id, default: Following()].requests[follower] = makeRequest
        if following[camera.id]?.loop == nil {
            following[camera.id]?.loop = Task { [weak self] in await self?.refresh(camera) }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        following[camera.id]?.requests[follower] = nil
        if following[camera.id]?.requests.isEmpty == true {
            following[camera.id]?.loop?.cancel()
            following[camera.id] = nil
        }
    }

    /// Takes in a still, unless the camera already has a newer one.
    func record(_ frame: RoomCameraFrame, for cameraID: String) {
        let still = still(for: cameraID)
        let takenAt = if case .snapshot(let snapshot) = frame { snapshot.captureDate } else { Date.now }
        still.checkedAt = .now
        if let current = still.takenAt, current >= takenAt { return }
        still.frame = frame
        still.takenAt = takenAt
    }

    /// Drops every still, when the app loses access to the home.
    func clear() {
        for entry in following.values { entry.loop?.cancel() }
        following = [:]
        stills = [:]
    }

    private func refresh(_ camera: RoomCamera) async {
        let still = still(for: camera.id)
        still.checkedAt = .now
        // Scrolling a card away and back doesn't ask again before the still is due.
        if let takenAt = still.takenAt {
            let due = interval - .seconds(Date.now.timeIntervalSince(takenAt))
            if due > .zero { try? await Task.sleep(for: min(due, interval)) }
        }
        var wait = interval
        while !Task.isCancelled {
            let started = ContinuousClock.now
            let answered = await take(camera)
            guard !Task.isCancelled else { return }
            if !answered { still.checkedAt = .now }
            wait = answered ? interval : min(wait * 2, longestInterval)
            try? await Task.sleep(until: started + wait, clock: .continuous)
        }
    }

    /// Asks the camera for one still, and gives up after the timeout. Whether it answered.
    private func take(_ camera: RoomCamera) async -> Bool {
        guard let request = following[camera.id]?.requests.values.first?(camera) else { return false }
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        var picture: RoomCameraFrame?
        request.receive = { event in
            if case .picture(let frame) = event { picture = frame }
            answer.finish()
        }
        let timer = Task { [timeout] in
            try? await Task.sleep(for: timeout)
            answer.finish()
        }
        request.start()
        for await _ in answers {}
        timer.cancel()
        request.receive = nil
        request.stop()
        guard !Task.isCancelled, let picture else { return false }
        record(picture, for: camera.id)
        return true
    }
}
