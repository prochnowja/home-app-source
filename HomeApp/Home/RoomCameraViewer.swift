import Foundation
import HomeKit
import Observation

enum RoomCameraFrame {
    case live(HMCameraStream)
    case snapshot(HMCameraSnapshot)
    case sample
}

enum RoomCameraEvent {
    case picture(RoomCameraFrame)
    case ended
}

@MainActor
protocol RoomCameraRequest: AnyObject {
    var receive: ((RoomCameraEvent) -> Void)? { get set }
    var isFinished: Bool { get }
    func start()
    func stop()
}

/// The camera cards open in the selected home. Each card keeps its own camera and viewing state,
/// so opening, switching, retrying or closing one leaves the others alone. A room that belongs to
/// two zones has two distinct cards, but one camera profile is only ever requested by one card.
@Observable
final class RoomCameraViewer {
    nonisolated struct Card: Hashable {
        let screenID: UUID
        let roomID: String
        let areaID: String?
    }

    enum Phase {
        case choose, connecting, picture(RoomCameraFrame), unreachable, failed
    }

    typealias MakeRequest = (RoomCamera) -> (any RoomCameraRequest)?

    /// One open camera card.
    @Observable
    final class Session {
        let card: Card
        fileprivate(set) var camera: RoomCamera?
        fileprivate(set) var phase: Phase = .choose
        /// Stopped while scrolled offscreen during Show All; it restarts when it's visible again.
        fileprivate(set) var isSuspended = false
        @ObservationIgnored fileprivate var request: (any RoomCameraRequest)?
        @ObservationIgnored fileprivate var operation: Task<Void, Never>?
        @ObservationIgnored fileprivate var generation = UUID()
        @ObservationIgnored fileprivate var makeRequest: MakeRequest?

        fileprivate init(card: Card) {
            self.card = card
        }
    }

    /// One room card to open with Show All Cameras.
    struct Entry {
        let card: Card
        let cameras: [RoomCamera]
        let makeRequest: MakeRequest
    }

    private(set) var sessions: [Card: Session] = [:]
    /// Show All Cameras is on: offscreen cards pause instead of closing, until Hide All Cameras.
    private(set) var showsAll = false

    /// The cards stopped while Home Usage covers their screen, by screen (P3d).
    @ObservationIgnored private var covered: (screenID: UUID, cards: [Card])?

    /// The stills closed cameras show (7d).
    let stills: RoomCameraStills

    private let timeout: Duration
    /// Live requests HomeKit is still stopping, by camera profile. A new request for the same
    /// profile waits for them, so their delegate is never replaced mid-stream.
    @ObservationIgnored private var stopping: [String: any RoomCameraRequest] = [:]

    init(timeout: Duration = .seconds(12), stills: RoomCameraStills = RoomCameraStills()) {
        self.timeout = timeout
        self.stills = stills
    }

    isolated deinit { close() }

    func session(for card: Card) -> Session? { sessions[card] }

    func toggle(in card: Card, cameras: [RoomCamera], makeRequest: @escaping MakeRequest) {
        if sessions[card] != nil {
            close(in: card)
        } else if cameras.count == 1, let camera = cameras.first {
            open(camera, in: card, makeRequest: makeRequest)
        } else if !cameras.isEmpty {
            let session = Session(card: card)
            session.makeRequest = makeRequest
            sessions[card] = session
        }
    }

    func open(_ camera: RoomCamera, in card: Card, makeRequest: @escaping MakeRequest) {
        let session = sessions[card] ?? Session(card: card)
        stopRequest(session)
        for other in sessions.values where other !== session && other.camera?.id == camera.id {
            close(in: other.card)
        }
        sessions[card] = session
        session.camera = camera
        session.makeRequest = makeRequest
        session.isSuspended = false
        guard camera.reachable else {
            session.phase = .unreachable
            return
        }
        session.phase = .connecting
        let current = session.generation
        if isWaitingForStreamToStop(camera.id) {
            session.operation = Task { [weak self, weak session, timeout] in
                let deadline = ContinuousClock.now + timeout
                while !Task.isCancelled {
                    guard let self, let session, session.generation == current,
                          self.sessions[card] === session else { return }
                    if !self.isWaitingForStreamToStop(camera.id) {
                        self.start(makeRequest(camera), in: session, generation: current)
                        return
                    }
                    if ContinuousClock.now >= deadline {
                        self.fail(session)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        } else {
            start(makeRequest(camera), in: session, generation: current)
        }
    }

    func update(in card: Card, cameras: [RoomCamera]) {
        guard let session = sessions[card] else { return }
        guard !cameras.isEmpty else { close(in: card); return }
        guard let camera = session.camera else { return }
        guard let latest = cameras.first(where: { $0.id == camera.id && $0.mode == camera.mode }) else {
            close(in: card)
            return
        }
        if !latest.reachable {
            stopRequest(session)
            session.isSuspended = false
            session.phase = .unreachable
        }
        if latest != camera { session.camera = latest }
    }

    /// Opens every listed room card together. A room listed under two areas opens once, and a
    /// room with several cameras opens on its first reachable one, preferring live video.
    func showAll(_ entries: [Entry]) {
        showsAll = true
        var rooms = Set(sessions.keys.map(\.roomID))
        for entry in entries where !entry.cameras.isEmpty {
            if let session = sessions[entry.card] {
                if session.camera == nil, let camera = Self.preferred(in: entry.cameras) {
                    open(camera, in: entry.card, makeRequest: entry.makeRequest)
                } else if session.isSuspended {
                    resume(entry.card)
                }
                continue
            }
            guard !rooms.contains(entry.card.roomID), let camera = Self.preferred(in: entry.cameras) else { continue }
            rooms.insert(entry.card.roomID)
            open(camera, in: entry.card, makeRequest: entry.makeRequest)
        }
    }

    func hideAll() {
        close()
    }

    /// A card scrolled offscreen or left the page: during Show All it pauses, otherwise it closes.
    func leave(_ card: Card) {
        guard let session = sessions[card], covered?.screenID != card.screenID else { return }
        guard showsAll else { close(in: card); return }
        switch session.phase {
        case .connecting, .picture:
            stopRequest(session)
            session.isSuspended = true
            session.phase = .connecting
        case .choose, .unreachable, .failed:
            break
        }
    }

    /// Another screen covers this one for a while (P3d): its open cameras stop, and stay open.
    /// Said before the screen goes, since its cards leaving would close them; saying it again is fine.
    func cover(_ screenID: UUID) {
        guard covered?.screenID != screenID else { return }
        let running = sessions.values.filter { session in
            guard session.card.screenID == screenID, !session.isSuspended else { return false }
            return switch session.phase {
            case .connecting, .picture: true
            case .choose, .unreachable, .failed: false
            }
        }
        for session in running {
            stopRequest(session)
            session.isSuspended = true
            session.phase = .connecting
        }
        covered = (screenID, running.map(\.card))
    }

    /// The screen shows again: what ran there runs again. A screen left for good while it was
    /// covered (Back held down to skip it) closes.
    func uncover(_ screenID: UUID) {
        guard let covered else { return }
        self.covered = nil
        guard covered.screenID == screenID else {
            for card in sessions.keys where card.screenID == covered.screenID { close(in: card) }
            return
        }
        covered.cards.forEach(resume)
    }

    /// A paused card is visible again: restart its camera.
    func resume(_ card: Card) {
        guard let session = sessions[card], session.isSuspended, covered?.screenID != card.screenID,
              let camera = session.camera, let makeRequest = session.makeRequest else { return }
        open(camera, in: card, makeRequest: makeRequest)
    }

    func close(in card: Card) {
        guard let session = sessions[card] else { return }
        stopRequest(session)
        sessions[card] = nil
        if sessions.isEmpty { showsAll = false }
    }

    func close(on screenID: UUID) {
        for card in sessions.keys where card.screenID == screenID { close(in: card) }
        showsAll = false
    }

    func close() {
        for card in sessions.keys { close(in: card) }
        showsAll = false
    }

    static func preferred(in cameras: [RoomCamera]) -> RoomCamera? {
        cameras.first { $0.reachable && $0.mode == .live }
            ?? cameras.first(where: \.reachable)
            ?? cameras.first
    }

    /// The camera whose still a closed card shows: the first reachable one that takes snapshots.
    static func stillCamera(in cameras: [RoomCamera]) -> RoomCamera? {
        cameras.first { $0.reachable && $0.controls != .live }
    }

    private func isWaitingForStreamToStop(_ cameraID: String) -> Bool {
        if stopping[cameraID]?.isFinished == true { stopping[cameraID] = nil }
        return stopping[cameraID] != nil
    }

    private func start(_ next: (any RoomCameraRequest)?, in session: Session, generation current: UUID) {
        guard let next else { fail(session); return }
        session.request = next
        next.receive = { [weak self, weak session] event in
            guard let self, let session, session.generation == current else { return }
            switch event {
            case .picture(let frame):
                session.operation?.cancel()
                session.operation = nil
                session.phase = .picture(frame)
                if let camera = session.camera, camera.mode == .snapshot { self.stills.record(frame, for: camera.id) }
            case .ended:
                self.fail(session)
            }
        }
        session.operation = Task { [weak self, weak session, timeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, let session, session.generation == current else { return }
            self.fail(session)
        }
        next.start()
    }

    private func fail(_ session: Session) {
        stopRequest(session)
        session.phase = .failed
    }

    private func stopRequest(_ session: Session) {
        session.generation = UUID()
        session.operation?.cancel()
        session.operation = nil
        for (id, request) in stopping where request.isFinished { stopping[id] = nil }
        guard let request = session.request, let camera = session.camera else { return }
        session.request = nil
        request.receive = nil
        request.stop()
        if camera.mode == .live, !request.isFinished { stopping[camera.id] = request }
    }
}
