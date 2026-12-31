import Foundation
import HomeKit

/// Adapts the controls on one camera profile. The viewer keeps cancelled live requests around
/// while HomeKit is still stopping, so their delegate cannot be replaced mid-stream.
final class HomeKitCameraRequest: NSObject, RoomCameraRequest {
    private enum Control {
        case live(HMCameraStreamControl)
        case snapshot(HMCameraSnapshotControl)
    }

    private let control: Control
    private var started = false
    private var finished = false
    private var cancelled = false
    private var snapshotRequestedAt: Date?
    var receive: ((RoomCameraEvent) -> Void)?

    var isFinished: Bool {
        if !started || finished { return true }
        if case .live(let control) = control, cancelled { return control.streamState == .notStreaming }
        return false
    }

    /// A snapshot the card is still waiting for. A still would take over its delegate.
    var isAwaitingSnapshot: Bool { started && !finished && !cancelled }

    init?(profile: HMCameraProfile, mode: RoomCamera.Mode) {
        switch mode {
        case .live:
            guard let stream = profile.streamControl else { return nil }
            control = .live(stream)
        case .snapshot:
            guard let snapshot = profile.snapshotControl else { return nil }
            control = .snapshot(snapshot)
        }
    }

    func start() {
        switch control {
        case .live(let control):
            guard control.streamState == .notStreaming else { receive?(.ended); return }
            started = true
            control.delegate = self
            control.startStream()
        case .snapshot(let control):
            started = true
            control.delegate = self
            snapshotRequestedAt = .now
            control.takeSnapshot()
        }
    }

    func stop() {
        cancelled = true
        if started, !finished, case .live(let control) = control { control.stopStream() }
    }
}

extension HomeKitCameraRequest: HMCameraStreamControlDelegate {
    nonisolated func cameraStreamControlDidStartStream(_ control: HMCameraStreamControl) {
        Task { @MainActor in
            guard control.delegate === self, !finished else { return }
            if cancelled {
                control.stopStream()
                return
            }
            guard control.streamState == .streaming, let stream = control.cameraStream else { return }
            if stream.audioStreamSetting != .muted {
                do {
                    try await stream.updateAudioStreamSetting(.muted)
                } catch {
                    receive?(.ended)
                    return
                }
            }
            guard !cancelled, !finished, control.cameraStream === stream else { return }
            receive?(.picture(.live(stream)))
        }
    }

    nonisolated func cameraStreamControl(_ control: HMCameraStreamControl, didStopStreamWithError error: (any Error)?) {
        Task { @MainActor in
            guard control.delegate === self, control.streamState != .starting, control.streamState != .streaming else { return }
            finished = true
            receive?(.ended)
        }
    }
}

extension HomeKitCameraRequest: HMCameraSnapshotControlDelegate {
    nonisolated func cameraSnapshotControl(_ control: HMCameraSnapshotControl, didTake snapshot: HMCameraSnapshot?,
                                          error: (any Error)?) {
        Task { @MainActor in
            // HomeKit has no snapshot cancellation. A late callback can arrive at the next
            // request's delegate. A successful result carries its request time. An error has
            // no request identity, so leave it to the viewer's timeout.
            guard control.delegate === self, !cancelled, !finished, error == nil,
                  let snapshot, let snapshotRequestedAt, snapshot.captureDate >= snapshotRequestedAt else { return }
            finished = true
            receive?(.picture(.snapshot(snapshot)))
        }
    }
}

/// Takes one still for a closed camera (7d). Any picture of the camera will do, including one
/// HomeKit already had: its capture date says how old it is.
final class HomeKitCameraStill: NSObject, RoomCameraRequest, HMCameraSnapshotControlDelegate {
    private let control: HMCameraSnapshotControl
    private(set) var isFinished = false
    var receive: ((RoomCameraEvent) -> Void)?

    init?(profile: HMCameraProfile) {
        guard let control = profile.snapshotControl else { return nil }
        self.control = control
    }

    func start() {
        // An open card's own snapshot comes first; the next still is soon enough.
        if let open = control.delegate as? HomeKitCameraRequest, open.isAwaitingSnapshot {
            finish(.ended)
            return
        }
        control.delegate = self
        control.takeSnapshot()
    }

    func stop() { isFinished = true }

    private func finish(_ event: RoomCameraEvent) {
        guard !isFinished else { return }
        isFinished = true
        receive?(event)
    }

    nonisolated func cameraSnapshotControl(_ control: HMCameraSnapshotControl, didTake snapshot: HMCameraSnapshot?,
                                          error: (any Error)?) {
        Task { @MainActor in
            if error == nil, let snapshot { finish(.picture(.snapshot(snapshot))) } else { finish(.ended) }
        }
    }
}

final class SampleCameraRequest: RoomCameraRequest {
    var receive: ((RoomCameraEvent) -> Void)?
    var isFinished: Bool { true }

    func start() { receive?(.picture(.sample)) }
    func stop() {}
}
