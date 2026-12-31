import Foundation
import Testing
@testable import HomeApp

struct RoomCameraViewerTests {
    private let screenID = UUID()
    private let doorbell = RoomCamera(id: "doorbell", name: "Front Doorbell", controls: .liveAndSnapshot, reachable: true)
    private let sideDoor = RoomCamera(id: "side-door", name: "Side Door", controls: .live, reachable: true)

    @Test func viewingPrefersLiveAndKeepsSnapshotOnlyCameras() {
        #expect(RoomCamera.Controls(live: true, snapshot: true) == .liveAndSnapshot)
        #expect(RoomCamera.Controls(live: true, snapshot: false) == .live)
        #expect(RoomCamera.Controls(live: false, snapshot: true) == .snapshot)
        #expect(RoomCamera.Controls(live: false, snapshot: false) == nil)
        #expect(doorbell.mode == .live)
        var snapshot = sideDoor
        snapshot.controls = .snapshot
        #expect(snapshot.mode == .snapshot)
    }

    @Test func hidingClearsPictureAndAnOldCallbackCannotChangeTheReopenedCard() {
        let viewer = RoomCameraViewer()
        let card = card(in: "Main")
        let first = FakeRequest()
        viewer.toggle(in: card, cameras: [doorbell]) { _ in first }
        let oldCallback = first.receive
        first.receive?(.picture(.sample))
        #expect(showsPicture(viewer, card))

        viewer.toggle(in: card, cameras: [doorbell]) { _ in nil }
        #expect(viewer.session(for: card) == nil)
        #expect(!showsPicture(viewer, card))
        #expect(first.stops == 1)

        let second = FakeRequest()
        viewer.toggle(in: card, cameras: [doorbell]) { _ in second }
        second.receive?(.picture(.sample))
        oldCallback?(.ended)
        #expect(second.starts == 1)
        #expect(showsPicture(viewer, card))
    }

    @Test func twoCardsStreamIndependently() {
        let viewer = RoomCameraViewer()
        let main = card(in: "Main")
        let other = card(in: "Downstairs")
        let first = FakeRequest(finishesWhenStopped: false)
        let next = FakeRequest()
        viewer.open(doorbell, in: main) { _ in first }
        viewer.open(sideDoor, in: other) { _ in next }

        #expect(first.stops == 0)
        #expect(next.starts == 1)
        #expect(viewer.session(for: main) != nil)
        viewer.close(in: main)
        #expect(first.stops == 1)
        #expect(next.stops == 0)
        #expect(viewer.session(for: other) != nil)
    }

    @Test func leavingBeforeAStopCompletesDoesNotStartThePendingCamera() async {
        let viewer = RoomCameraViewer()
        let card = card(in: "Main")
        let first = FakeRequest(finishesWhenStopped: false)
        let next = FakeRequest()
        viewer.open(doorbell, in: card) { _ in first }
        viewer.open(doorbell, in: card) { _ in next }
        viewer.close(on: screenID)
        first.finished = true

        await Task.yield()
        #expect(next.starts == 0)
        #expect(viewer.session(for: card) == nil)
    }

    @Test func reachabilityChangesStopViewingWithoutAnAutomaticRestart() {
        let viewer = RoomCameraViewer()
        let card = card(in: "Main")
        let first = FakeRequest()
        viewer.open(doorbell, in: card) { _ in first }

        var offline = doorbell
        offline.reachable = false
        viewer.update(in: card, cameras: [offline])
        #expect(first.stops == 1)
        guard case .unreachable = viewer.session(for: card)?.phase else { Issue.record("Expected No Response"); return }

        viewer.update(in: card, cameras: [doorbell])
        guard case .unreachable = viewer.session(for: card)?.phase else { Issue.record("Expected a manual retry"); return }
        let retry = FakeRequest()
        viewer.open(doorbell, in: card) { _ in retry }
        #expect(retry.starts == 1)
    }

    @Test func aStartThatNeverRespondsStopsAndOffersRetry() async {
        let viewer = RoomCameraViewer(timeout: .milliseconds(15))
        let card = card(in: "Main")
        let first = FakeRequest()
        viewer.open(doorbell, in: card) { _ in first }
        await waitUntil { first.stops == 1 }
        guard case .failed = viewer.session(for: card)?.phase else { Issue.record("Expected a retryable failure"); return }

        let retry = FakeRequest()
        viewer.open(doorbell, in: card) { _ in retry }
        #expect(retry.starts == 1)
    }

    @Test func aPendingSnapshotCannotOverwriteAnotherCamera() {
        let viewer = RoomCameraViewer()
        let card = card(in: "Main")
        var snapshot = doorbell
        snapshot.controls = .snapshot
        let first = FakeRequest(finishesWhenStopped: false)
        let next = FakeRequest()
        viewer.open(snapshot, in: card) { _ in first }
        let oldCallback = first.receive
        viewer.open(sideDoor, in: card) { _ in next }
        oldCallback?(.picture(.sample))
        #expect(viewer.session(for: card)?.camera == sideDoor)
        #expect(next.starts == 1)
        #expect(!showsPicture(viewer, card))
    }

    @Test func aTimedOutSnapshotCanRetryTheSameCameraBeforeItsCallbackArrives() async {
        let viewer = RoomCameraViewer(timeout: .milliseconds(15))
        let card = card(in: "Main")
        var camera = doorbell
        camera.controls = .snapshot
        let first = FakeRequest(finishesWhenStopped: false)
        viewer.open(camera, in: card) { _ in first }
        let oldCallback = first.receive
        await waitUntil { first.stops == 1 }
        guard case .failed = viewer.session(for: card)?.phase else { Issue.record("Expected a retryable failure"); return }

        let retry = FakeRequest()
        viewer.open(camera, in: card) { _ in retry }
        oldCallback?(.picture(.sample))
        #expect(retry.starts == 1)
        #expect(!showsPicture(viewer, card))
        retry.receive?(.picture(.sample))
        #expect(showsPicture(viewer, card))
    }

    @Test func theSameCameraInASecondCardClosesTheFirstAndWaitsForItsStream() async {
        let viewer = RoomCameraViewer()
        let main = card(in: "Main")
        let other = card(in: "Downstairs")
        let first = FakeRequest(finishesWhenStopped: false)
        let next = FakeRequest()
        viewer.open(doorbell, in: main) { _ in first }
        viewer.open(doorbell, in: other) { _ in next }

        #expect(viewer.session(for: main) == nil)
        #expect(first.stops == 1)
        #expect(next.starts == 0)

        first.finished = true
        await waitUntil { next.starts == 1 }
        #expect(next.starts == 1)
        #expect(viewer.session(for: other) != nil)
    }

    @Test func aFailedCameraLeavesTheOtherFeedPlaying() {
        let viewer = RoomCameraViewer()
        let entry = card(in: "Main")
        let back = card(in: "Main", room: "Back")
        let working = FakeRequest()
        let failing = FakeRequest()
        viewer.open(doorbell, in: entry) { _ in working }
        viewer.open(sideDoor, in: back) { _ in failing }
        working.receive?(.picture(.sample))
        failing.receive?(.ended)

        #expect(showsPicture(viewer, entry))
        guard case .failed = viewer.session(for: back)?.phase else { Issue.record("Expected a failure"); return }
        #expect(working.stops == 0)

        let retry = FakeRequest()
        viewer.open(sideDoor, in: back) { _ in retry }
        #expect(retry.starts == 1)
        #expect(working.stops == 0)
        #expect(showsPicture(viewer, entry))
    }

    @Test func showAllOpensEachRoomOnceAndHideAllStopsEveryFeed() {
        let viewer = RoomCameraViewer()
        let entryMain = card(in: "Main")
        let entryPorch = card(in: "Porch")
        let back = card(in: "Main", room: "Back")
        var offline = sideDoor
        offline.reachable = false
        var still = sideDoor
        still.id = "back-door"
        still.controls = .snapshot
        var requests: [String: FakeRequest] = [:]
        let make: RoomCameraViewer.MakeRequest = { camera in
            let request = FakeRequest()
            requests[camera.id] = request
            return request
        }
        viewer.showAll([
            .init(card: entryMain, cameras: [doorbell], makeRequest: make),
            .init(card: entryPorch, cameras: [doorbell], makeRequest: make),
            .init(card: back, cameras: [offline, still], makeRequest: make),
        ])

        #expect(viewer.showsAll)
        #expect(viewer.session(for: entryMain)?.camera == doorbell)
        #expect(viewer.session(for: entryPorch) == nil)
        #expect(viewer.session(for: back)?.camera == still)
        #expect(requests["doorbell"]?.starts == 1)
        #expect(requests["back-door"]?.starts == 1)

        viewer.hideAll()
        #expect(!viewer.showsAll)
        #expect(viewer.sessions.isEmpty)
        #expect(requests["doorbell"]?.stops == 1)
        #expect(requests["back-door"]?.stops == 1)
    }

    @Test func duringShowAllAnOffscreenCardPausesAndResumes() {
        let viewer = RoomCameraViewer()
        let entry = card(in: "Main")
        var requests: [FakeRequest] = []
        viewer.showAll([.init(card: entry, cameras: [doorbell]) { _ in
            let request = FakeRequest()
            requests.append(request)
            return request
        }])
        requests.first?.receive?(.picture(.sample))

        viewer.leave(entry)
        #expect(requests.first?.stops == 1)
        #expect(viewer.session(for: entry)?.isSuspended == true)
        #expect(!showsPicture(viewer, entry))

        viewer.resume(entry)
        #expect(requests.count == 2)
        #expect(requests.last?.starts == 1)
        #expect(viewer.session(for: entry)?.isSuspended == false)
    }

    @Test func withoutShowAllAnOffscreenCardCloses() {
        let viewer = RoomCameraViewer()
        let entry = card(in: "Main")
        let first = FakeRequest()
        viewer.open(doorbell, in: entry) { _ in first }
        viewer.leave(entry)
        #expect(viewer.session(for: entry) == nil)
        #expect(first.stops == 1)
    }

    @Test func leavingTheForegroundStopsEveryFeedAndEndsShowAll() {
        let viewer = RoomCameraViewer()
        let entry = card(in: "Main")
        let back = card(in: "Main", room: "Back")
        let first = FakeRequest()
        let second = FakeRequest()
        viewer.showAll([
            .init(card: entry, cameras: [doorbell]) { _ in first },
            .init(card: back, cameras: [sideDoor]) { _ in second },
        ])
        viewer.close(on: screenID)
        #expect(viewer.sessions.isEmpty)
        #expect(!viewer.showsAll)
        #expect(first.stops == 1)
        #expect(second.stops == 1)
    }

    private func card(in area: String, room: String = "Entry") -> RoomCameraViewer.Card {
        .init(screenID: screenID, roomID: room, areaID: area)
    }

    private func showsPicture(_ viewer: RoomCameraViewer, _ card: RoomCameraViewer.Card) -> Bool {
        if case .picture(.sample) = viewer.session(for: card)?.phase { return true }
        return false
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        // As in RoomCameraStillsTests: a full run can keep the main thread busy for seconds.
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class FakeRequest: RoomCameraRequest {
    let finishesWhenStopped: Bool
    var receive: ((RoomCameraEvent) -> Void)?
    private(set) var starts = 0
    private(set) var stops = 0
    var finished = false
    var isFinished: Bool { finished }

    init(finishesWhenStopped: Bool = true) {
        self.finishesWhenStopped = finishesWhenStopped
    }

    func start() { starts += 1 }

    func stop() {
        stops += 1
        finished = finishesWhenStopped
    }
}
