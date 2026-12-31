@preconcurrency import AVFoundation
import Observation
import Synchronization
import UIKit

/// Where the scan's frames come from (15): the back camera, or in Debug the virtual wall.
@MainActor
protocol WallSource: AnyObject {
    /// Asks for the camera and starts it; a sentence for the person when it can't.
    func prepare() async -> String?
    /// Locks exposure, white balance and focus where they settled, so readings compare fairly.
    func lock() async
    /// Darker by a step, when a patch clips; false when it can't go darker.
    func lowerExposure() async -> Bool
    /// The next `count` frames.
    func frames(_ count: Int) async -> [WallFrame]
    /// Back to automatic exposure, white balance and focus.
    func unlock()
    /// Unlocks and stops.
    func stop()
}

/// The back wide camera, its frames brought down to the matcher's grid as they arrive. Frames
/// are never stored or sent; only the latest grid is kept, in memory.
@MainActor
final class WallCamera: WallSource {
    let engine = CaptureEngine()

    func prepare() async -> String? {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { return Self.deniedText }
        default:
            return Self.deniedText
        }
        guard await engine.configure() else {
            return String(localized: "This device has no back camera to scan the wall with.")
        }
        await engine.start()
        return nil
    }

    func lock() async { await engine.lock() }
    func lowerExposure() async -> Bool { await engine.lowerExposure() }
    func frames(_ count: Int) async -> [WallFrame] { await engine.frames(count) }
    func unlock() { engine.unlock() }
    func stop() { engine.stop() }

    private static var deniedText: String {
        String(localized: "Camera access is off. Turn it on in Settings › Apps › Home App to scan the wall.")
    }
}

/// The capture session, on its own queue. `@unchecked Sendable`: the session and device are only
/// touched on `queue`, and the latest frame is behind a `Mutex`.
nonisolated final class CaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private(set) var device: AVCaptureDevice?
    private let queue = DispatchQueue(label: "HomeApp.WallCamera")
    private let output = AVCaptureVideoDataOutput()
    private let latest = Mutex<(count: Int, frame: WallFrame?)>((0, nil))
    private var configured = false

    func configure() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.configureOnQueue())
            }
        }
    }

    private func configureOnQueue() -> Bool {
        if configured { return true }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        // Small frames are plenty for a 64 × 48 grid.
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return false
        }
        session.addOutput(output)
        // Frames stay in the sensor's own orientation, which is what capture-device points (and
        // so the preview's conversions) use.
        if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
        session.commitConfiguration()
        self.device = device
        configured = true
        return true
    }

    func start() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if !self.session.isRunning { self.session.startRunning() }
                continuation.resume()
            }
        }
    }

    func lock() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                guard let device = self.device, (try? device.lockForConfiguration()) != nil else {
                    continuation.resume()
                    return
                }
                defer { device.unlockForConfiguration() }
                if device.isWhiteBalanceModeSupported(.locked) {
                    let gains = Self.clamped(device.deviceWhiteBalanceGains, max: device.maxWhiteBalanceGain)
                    device.setWhiteBalanceModeLocked(with: gains)
                }
                if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                if device.isExposureModeSupported(.custom) {
                    device.setExposureModeCustom(duration: device.exposureDuration, iso: device.iso) { _ in
                        continuation.resume()
                    }
                } else {
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                    continuation.resume()
                }
            }
        }
    }

    /// ISO down first (less noise lost), then the exposure time, by 30% a step.
    func lowerExposure() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let device = self.device, device.isExposureModeSupported(.custom),
                      (try? device.lockForConfiguration()) != nil else {
                    continuation.resume(returning: false)
                    return
                }
                defer { device.unlockForConfiguration() }
                let format = device.activeFormat
                var iso = device.iso
                var duration = device.exposureDuration
                if iso > format.minISO * 1.05 {
                    iso = max(format.minISO, iso * 0.7)
                } else if CMTimeCompare(duration, format.minExposureDuration) > 0 {
                    duration = CMTimeMaximum(format.minExposureDuration, CMTimeMultiplyByFloat64(duration, multiplier: 0.7))
                } else {
                    continuation.resume(returning: false)
                    return
                }
                device.setExposureModeCustom(duration: duration, iso: iso) { _ in
                    continuation.resume(returning: true)
                }
            }
        }
    }

    func unlock() {
        queue.async { self.unlockOnQueue() }
    }

    func stop() {
        queue.async {
            self.unlockOnQueue()
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func unlockOnQueue() {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
    }

    func frames(_ count: Int) async -> [WallFrame] {
        var collected: [WallFrame] = []
        var seen = latest.withLock { $0.count }
        let deadline = ContinuousClock.now + .seconds(3)
        while collected.count < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
            if Task.isCancelled { break }
            let (number, frame) = latest.withLock { ($0.count, $0.frame) }
            if number != seen, let frame {
                collected.append(frame)
                seen = number
            }
        }
        return collected
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let frame = LightMatcher.frame(bgra: UnsafeRawBufferPointer(start: base, count: bytesPerRow * height),
                                       width: width, height: height, bytesPerRow: bytesPerRow)
        latest.withLock { $0 = ($0.count + 1, frame) }
    }

    private static func clamped(_ gains: AVCaptureDevice.WhiteBalanceGains, max: Float) -> AVCaptureDevice.WhiteBalanceGains {
        AVCaptureDevice.WhiteBalanceGains(redGain: min(Swift.max(gains.redGain, 1), max),
                                          greenGain: min(Swift.max(gains.greenGain, 1), max),
                                          blueGain: min(Swift.max(gains.blueGain, 1), max))
    }
}

// MARK: Virtual wall (Debug, the simulator)

/// The virtual wall as a frame source and as the lights: writes change its strips after a short
/// delay, as HomeKit's would.
@MainActor
@Observable
final class VirtualWallSource: WallSource {
    private(set) var wall: VirtualWall
    /// The latest frame, for the preview.
    private(set) var frame: WallFrame
    /// How long a write takes to show.
    var delay: Duration = .milliseconds(150)
    @ObservationIgnored private(set) var locked = false

    init(wall: VirtualWall = .sample()) {
        self.wall = wall
        frame = wall.frame()
    }

    func prepare() async -> String? { nil }
    func lock() async { locked = true }
    func lowerExposure() async -> Bool { false }
    func unlock() { locked = false }
    func stop() { locked = false }

    func frames(_ count: Int) async -> [WallFrame] {
        try? await Task.sleep(for: .milliseconds(30 * count))
        frame = wall.frame()
        return Array(repeating: frame, count: count)
    }

    func write(_ writes: [ChannelWrite]) async -> [String] {
        try? await Task.sleep(for: delay)
        for write in writes {
            guard var setting = wall.settings[write.channelID] else { continue }
            if let on = write.on { setting.isOn = on }
            if let level = write.level { setting.level = level }
            if let color = write.color, color != .adaptive { setting.color = color }
            wall.settings[write.channelID] = setting
        }
        frame = wall.frame()
        return []
    }
}
