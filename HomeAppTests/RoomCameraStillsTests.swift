import Foundation
import Testing
@testable import HomeApp

struct RoomCameraStillsTests {
    private let doorbell = RoomCamera(id: "doorbell", name: "Front Doorbell", controls: .liveAndSnapshot, reachable: true)

    @Test func aFollowedCameraKeepsTakingStillsUntilItsCardLeaves() async {
        let stills = RoomCameraStills(interval: .milliseconds(20))
        let camera = FakeCamera()
        let card = Task { await stills.follow(doorbell) { _ in camera.request() } }
        await waitUntil { camera.asked >= 3 }
        #expect(camera.asked >= 3)
        #expect(stills.still(for: doorbell.id).frame != nil)

        card.cancel()
        await card.value
        let asked = camera.asked
        try? await Task.sleep(for: .milliseconds(100))
        #expect(camera.asked == asked)
        // The last still stays for when the card comes back.
        #expect(stills.still(for: doorbell.id).frame != nil)
    }

    @Test func twoCardsShareOneCameraAndOneLeavingKeepsTheOther() async {
        let stills = RoomCameraStills(interval: .milliseconds(20))
        let first = FakeCamera()
        let second = FakeCamera()
        // The interval is far off, so only a second loop could ask again.
        let slow = RoomCameraStills(interval: .seconds(60))
        let a = Task { await slow.follow(doorbell) { _ in first.request() } }
        await waitUntil { first.asked == 1 }
        let b = Task { await slow.follow(doorbell) { _ in second.request() } }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(first.asked + second.asked == 1)
        a.cancel()
        b.cancel()

        let one = Task { await stills.follow(doorbell) { _ in first.request() } }
        let other = Task { await stills.follow(doorbell) { _ in second.request() } }
        await waitUntil { first.asked + second.asked >= 3 }
        one.cancel()
        await one.value
        let asked = second.asked
        await waitUntil { second.asked >= asked + 2 }
        #expect(second.asked >= asked + 2)
        other.cancel()
    }

    @Test func comingBackSoonWaitsUntilTheStillIsDue() async {
        let stills = RoomCameraStills(interval: .seconds(60))
        let camera = FakeCamera()
        for _ in 0..<2 {
            let card = Task { await stills.follow(doorbell) { _ in camera.request() } }
            await waitUntil { camera.asked == 1 }
            try? await Task.sleep(for: .milliseconds(30))
            card.cancel()
            await card.value
        }
        #expect(camera.asked == 1)
    }

    @Test func aCameraThatStopsAnsweringKeepsItsStillAndIsAskedLessOften() async {
        let stills = RoomCameraStills(interval: .milliseconds(20), longestInterval: .seconds(60), timeout: .milliseconds(10))
        let camera = FakeCamera()
        let card = Task { await stills.follow(doorbell) { _ in camera.request() } }
        await waitUntil { stills.still(for: doorbell.id).takenAt != nil }
        let still = stills.still(for: doorbell.id)
        camera.answers = false
        try? await Task.sleep(for: .milliseconds(50))
        let asked = camera.asked
        let takenAt = still.takenAt
        await waitUntil { still.checkedAt > (takenAt ?? .distantFuture) }
        // At the usual interval 500 ms would be 25 requests; the wait doubles instead.
        try? await Task.sleep(for: .milliseconds(500))
        #expect(camera.asked - asked <= 6)
        #expect(still.frame != nil)
        #expect(still.takenAt == takenAt)
        card.cancel()
    }

    @Test func losingTheHomeDropsEveryStill() {
        let stills = RoomCameraStills()
        stills.record(.sample, for: doorbell.id)
        #expect(stills.still(for: doorbell.id).frame != nil)
        #expect(stills.still(for: doorbell.id).oldSince == nil)
        stills.clear()
        #expect(stills.still(for: doorbell.id).frame == nil)
    }

    @Test func aClosedCardShowsAReachableCameraThatTakesSnapshots() {
        let live = RoomCamera(id: "live", name: "Live", controls: .live, reachable: true)
        let offline = RoomCamera(id: "offline", name: "Offline", controls: .snapshot, reachable: false)
        #expect(RoomCameraViewer.stillCamera(in: [live, offline, doorbell]) == doorbell)
        #expect(RoomCameraViewer.stillCamera(in: [live, offline]) == nil)
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Counts the stills asked of it, and answers each at once unless told not to.
private final class FakeCamera {
    var asked = 0
    var answers = true

    func request() -> any RoomCameraRequest {
        asked += 1
        return FakeStill(answers: answers)
    }
}

private final class FakeStill: RoomCameraRequest {
    let answers: Bool
    var receive: ((RoomCameraEvent) -> Void)?
    private(set) var isFinished = false

    init(answers: Bool) { self.answers = answers }

    func start() { if answers { receive?(.picture(.sample)) } }
    func stop() { isFinished = true }
}
