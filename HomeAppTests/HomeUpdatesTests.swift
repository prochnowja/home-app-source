import Foundation
import Testing
@testable import HomeApp

/// 32 - Faster Home Updates: HomeKit's callbacks are gathered into one rebuild (A1, A2), and each
/// room's automations are kept until something that can change them happens (A3).
@MainActor
struct HomeUpdatesTests {
    private typealias Work = RebuildCoalescer<Int>.Work

    /// The flushes a scheduler made, in order.
    private final class Flushes {
        var all: [Work] = []
    }

    private func scheduler() -> (RebuildScheduler<Int>, Flushes) {
        let scheduler = RebuildScheduler<Int>(delay: .zero)
        let flushes = Flushes()
        scheduler.onFlush = { flushes.all.append($0) }
        return (scheduler, flushes)
    }

    // MARK: Coalescing (A1, A2)

    @Test func aBurstOfCallbacksFlushesOnceWithEveryAccessory() async {
        let (scheduler, flushes) = scheduler()
        for id in [1, 2, 1, 3, 2] { scheduler.mark(id) }
        await scheduler.settle()
        #expect(flushes.all == [.partial([1, 2, 3])])
        #expect(scheduler.pending == nil)
    }

    @Test func callbacksAfterAFlushMakeTheirOwnFlush() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        await scheduler.settle()
        scheduler.mark(2)
        scheduler.mark(3)
        await scheduler.settle()
        #expect(flushes.all == [.partial([1]), .partial([2, 3])])
    }

    @Test func aFullRebuildAbsorbsPartialOnes() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        scheduler.markFull()
        scheduler.mark(2)
        await scheduler.settle()
        #expect(flushes.all == [.full])
    }

    @Test func aReloadAbsorbsFullAndPartialOnes() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        scheduler.markReload()
        scheduler.markFull()
        scheduler.mark(2)
        await scheduler.settle()
        #expect(flushes.all == [.reload])
    }

    @Test func nothingFlushesAfterAReset() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        scheduler.markFull()
        scheduler.reset()
        await scheduler.settle()
        #expect(flushes.all.isEmpty)
        #expect(scheduler.pending == nil)
    }

    @Test func aMarkAfterAResetFlushesOnlyWhatCameAfter() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        scheduler.reset()
        scheduler.mark(2)
        await scheduler.settle()
        #expect(flushes.all == [.partial([2])])
    }

    @Test func aDirectFullRebuildCoversWhatWasWaitingButNotAReload() async {
        let (scheduler, flushes) = scheduler()
        scheduler.mark(1)
        scheduler.markFull()
        scheduler.fullRebuildDone()
        await scheduler.settle()
        #expect(flushes.all.isEmpty)

        scheduler.markReload()
        scheduler.fullRebuildDone()
        await scheduler.settle()
        #expect(flushes.all == [.reload])
    }

    @Test func theCoalescerSaysWhenAFlushNeedsScheduling() {
        var coalescer = RebuildCoalescer<Int>()
        let first = coalescer.mark(1), second = coalescer.mark(2), full = coalescer.markFull()
        #expect(first && !second && !full)
        let taken = coalescer.take(), again = coalescer.take()
        #expect(taken == .full && again == nil)
        let reload = coalescer.markReload(), afterReload = coalescer.mark(3)
        #expect(reload && !afterReload)
        let last = coalescer.take()
        #expect(last == .reload)
    }

    @Test func theFlushWaitsForTheDelay() async throws {
        let scheduler = RebuildScheduler<Int>(delay: .milliseconds(500))
        let flushes = Flushes()
        scheduler.onFlush = { flushes.all.append($0) }
        scheduler.mark(1)
        try await Task.sleep(for: .milliseconds(10))
        scheduler.mark(2)
        #expect(flushes.all.isEmpty)
        await scheduler.settle()
        #expect(flushes.all == [.partial([1, 2])])
    }

    // MARK: The automations cache (A3)

    private let room = "room"
    private let accessories: Set<UUID> = [UUID(), UUID()]
    private let context = "America/Chicago|en_US|gregorian"

    private func filled() -> RoomAutomationCache<String> {
        var cache = RoomAutomationCache<String>()
        cache.store("automations", room: room, accessories: accessories, context: context)
        return cache
    }

    @Test func aValueUpdateKeepsTheCache() {
        var cache = filled()
        for change in [RoomAutomationCache<String>.Change.value, .reachability, .cameraProfiles, .zone] {
            cache.note(change)
            #expect(cache.entry(room: room, accessories: accessories, context: context) == "automations", "\(change)")
        }
    }

    @Test func aTriggerActionSetOrRecordedSetChangeDropsIt() {
        for change in [RoomAutomationCache<String>.Change.trigger, .actionSet, .recordedActionSets] {
            var cache = filled()
            cache.note(change)
            #expect(cache.entry(room: room, accessories: accessories, context: context) == nil, "\(change)")
            #expect(cache.count == 0)
        }
    }

    @Test func groupsMembershipNamesAndTheAppsOwnChangesDropIt() {
        for change in [RoomAutomationCache<String>.Change.serviceGroup, .membership, .name, .ownChange] {
            var cache = filled()
            cache.note(change)
            #expect(cache.entry(room: room, accessories: accessories, context: context) == nil, "\(change)")
        }
    }

    @Test func onlyValueLikeChangesKeepIt() {
        let kept = RoomAutomationCache<String>.Change.allCases.filter { !$0.invalidates }
        #expect(Set(kept.map { "\($0)" }) == ["value", "reachability", "cameraProfiles", "zone"])
    }

    @Test func anEntryIsOnlyForTheSameAccessoriesAndTimeSettings() {
        let cache = filled()
        #expect(cache.entry(room: "other", accessories: accessories, context: context) == nil)
        #expect(cache.entry(room: room, accessories: accessories.union([UUID()]), context: context) == nil)
        #expect(cache.entry(room: room, accessories: [], context: context) == nil)
        #expect(cache.entry(room: room, accessories: accessories, context: "Europe/Paris|fr_FR|gregorian") == nil)
    }

    // MARK: The re-read burst (A7)

    @Test func theBurstEndsWithTheFirstRebuildAfterEveryReadIsBack() {
        var burst = ReadBurst()
        burst.begin()
        let first = burst.readStarted(), second = burst.readStarted()
        let whileTwo = burst.rebuilt()
        burst.readFinished(generation: first)
        let whileOne = burst.rebuilt()
        burst.readFinished(generation: second)
        let whenBack = burst.rebuilt()
        #expect(!whileTwo && !whileOne && whenBack)
        #expect(!burst.isActive)
        #expect(burst.reads == 2 && burst.rebuilds == 3)
        let afterEnd = burst.rebuilt()
        #expect(!afterEnd)
    }

    @Test func readsFromBeforeAResetDontCount() {
        var burst = ReadBurst()
        burst.begin()
        let old = burst.readStarted()
        burst.reset()
        burst.begin()
        let new = burst.readStarted()
        burst.readFinished(generation: old)
        #expect(burst.outstanding == 1)
        burst.readFinished(generation: new)
        let ended = burst.rebuilt()
        #expect(ended)
    }
}
