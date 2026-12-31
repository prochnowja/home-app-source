import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// P3e: "Recorder last seen…" only when iCloud has said so since the app came to the front.
struct RecorderWarningTests {
    private let hour: TimeInterval = 3600

    private func ago(_ seconds: TimeInterval) -> Date { .now.addingTimeInterval(-seconds) }

    nonisolated private static func incoming(_ heartbeat: UsageHeartbeat) throws -> UsageStore.Incoming {
        .init(name: UsageStore.heartbeatName, payload: try UsagePayload.encode(heartbeat), systemFields: Data([1]))
    }

    private func isLate(_ status: RecorderStatus?) -> Bool { if case .late = status { true } else { false } }

    /// An iPhone that was last open hours ago, with what it had then.
    private func library(_ heartbeat: UsageHeartbeat) async throws -> (library: UsageLibrary, store: UsageStore) {
        let library = UsageLibrary(container: HomeData.container(inMemory: true)), store = try #require(await library.openStore())
        try await store.received([Self.incoming(heartbeat)], deleted: [])
        return (library, store)
    }

    private func icon(_ status: RecorderStatus?) -> QuietEntry { .make(listed: 0, dismissed: 0, recorder: status) }

    // MARK: Opening the app after hours

    @Test func openingAfterHoursAwayWaitsForTheNewHeartbeat() async throws {
        let (library, store) = try await library(UsageHeartbeat(home: ago(9 * hour)))
        // An answer from just before it was put away, with the recorder already late then.
        library.cameToFront(at: ago(9 * hour))
        await library.answered(ago(8.7 * hour))
        library.wentAway()
        #expect(await library.recorderStatus() == .behind)
        library.cameToFront()
        #expect(await library.recorderStatus() == .behind)
        library.asking = {
            // Still asking: only what's here from before.
            #expect(await library.recorderStatus() == .checking)
            // The first part came in, without the heartbeat, which the Mac sends last.
            try? await store.received([.init(name: "block-1", payload: Data([1]), systemFields: Data([1]))], deleted: [])
            library.syncChanged(nil, true)
            #expect(await library.recorderStatus() == .checking)
            let asked = Date.now
            try? await store.received([Self.incoming(UsageHeartbeat(home: .now))], deleted: [])
            library.syncChanged(nil, true)
            #expect(await library.recorderStatus() == .upToDate)
            await library.answered(asked)
            return true
        }
        await library.refresh()
        #expect(await library.recorderStatus() == .upToDate)
    }

    @Test func aFailedCheckBlamesNobody() async throws {
        let (library, _) = try await library(UsageHeartbeat(home: ago(9 * hour)))
        library.cameToFront()
        library.asking = { false }
        await library.refresh()
        #expect(await library.recorderStatus() == .behind)
        #expect(library.fetch?.failed == true && library.fetch?.hasAnswer == false)
        // Neither does one that sent something, or a status without an answer.
        library.syncChanged(.upToDate(.now), true)
        #expect(await library.recorderStatus() == .behind)
        #expect(library.fetch?.failed == true)
    }

    @Test func aRecorderThatStoppedIsReportedAfterTheCheck() async throws {
        let seen = ago(9 * hour), (library, _) = try await library(UsageHeartbeat(home: seen))
        library.cameToFront()
        library.asking = {
            await library.answered(.now)
            return true
        }
        await library.refresh()
        let status = await library.recorderStatus()
        #expect(isLate(status) && icon(status) == .icon)
        // A failure right after doesn't take it back, and it isn't asked again for 5 minutes.
        #expect(library.fetch?.isDue(.now) == false && library.fetch?.isDue(.now.addingTimeInterval(301)) == true)
        library.asking = { false }
        #expect(await isLate(library.recorderStatus()))
    }

    @Test func aSlowAnswerCountsFromWhenItWasAsked() async throws {
        // Heard from 5 minutes before it was asked; the answer took 12 minutes more.
        let (library, _) = try await library(UsageHeartbeat(home: ago(17 * 60)))
        library.cameToFront(at: ago(13 * 60))
        await library.answered(ago(12 * 60))
        #expect(await library.recorderStatus() == .behind)
    }

    @Test func goingAwayAndBackTakesANewCheck() async throws {
        let (library, _) = try await library(UsageHeartbeat(home: ago(9 * hour)))
        library.cameToFront(at: ago(60))
        await library.answered(ago(50))
        #expect(await isLate(library.recorderStatus()))
        library.wentAway()
        #expect(!library.isInFront)
        #expect(await library.recorderStatus() == .behind)
        // One the engine made while the app was away doesn't count either.
        await library.answered(ago(20))
        library.cameToFront(at: ago(10))
        #expect(await library.recorderStatus() == .behind)
        // Hearing it's in front twice changes nothing.
        await library.answered(ago(5))
        library.cameToFront()
        #expect(await isLate(library.recorderStatus()))
    }

    @Test func aCheckFromBeforeTheAppWasPutAwayIsMadeAgain() async throws {
        let (library, _) = try await library(UsageHeartbeat(home: ago(9 * hour)))
        library.cameToFront(at: ago(60))
        var asks = 0
        library.asking = {
            asks += 1
            library.wentAway()
            library.cameToFront()
            await library.answered(ago(30))
            return true
        }
        await library.refresh()
        // Away only for a moment: it isn't asked again so soon, and there's no warning from that answer.
        #expect(asks == 1)
        #expect(await library.recorderStatus() == .behind)
        #expect(library.fetch?.isDue(.now) == false)
        #expect(library.fetch?.isDue(.now.addingTimeInterval(301)) == true)
    }

    @Test func anAnswerFromBeforeDoesntPutOffAsking() {
        let now = Date.now
        func fetch(asked: TimeInterval?, answered: TimeInterval) -> UsageFetch {
            UsageFetch(lastSuccess: now.addingTimeInterval(-answered), asked: asked.map { now.addingTimeInterval(-$0) }, front: now.addingTimeInterval(-10))
        }
        // The engine's own, just before the app came back.
        #expect(fetch(asked: 9 * hour, answered: 60).isDue(now) && fetch(asked: nil, answered: 60).isDue(now))
        // This device asked less than 5 minutes ago.
        #expect(!fetch(asked: 60, answered: 60).isDue(now) && !fetch(asked: 299, answered: 299).isDue(now) && fetch(asked: 300, answered: 300).isDue(now))
        // Since it came back.
        #expect(!fetch(asked: 9 * hour, answered: 5).isDue(now))
    }

    // MARK: One moment

    /// The heartbeat is read, and before that's compared, a newer one is saved and iCloud has answered.
    @Test func theHeartbeatAndTheAnswerAreFromOneMoment() async throws {
        let (library, store) = try await library(UsageHeartbeat(home: ago(9 * hour)))
        library.cameToFront(at: ago(60))
        await library.answered(ago(50))
        let status = Task { await library.recorderStatus() }
        await Task.yield()
        hold(store)
        library.syncChanged(.upToDate(.now), true)
        #expect(await status.value == .upToDate)
    }

    /// Keeps the main thread busy while the read ends and the newer heartbeat is saved.
    private func hold(_ store: UsageStore) {
        Thread.sleep(forTimeInterval: 0.3)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            try? await store.received([Self.incoming(UsageHeartbeat(home: .now))], deleted: [])
            done.signal()
        }
        done.wait()
    }

    @Test func aPageChecksUntilItShowsTheNewUse() {
        let now = Date.now, old = UsageHeartbeat(home: ago(9 * hour), media: ago(9 * hour)), new = UsageHeartbeat(home: ago(60), media: ago(9 * hour))
        func freshness(_ shown: UsageHeartbeat, _ seen: Date?, _ checked: UsageHeartbeat?) -> UsageFreshness {
            .make(lastSeen: seen, heartbeat: shown, fetch: UsageFetch(lastSuccess: now, front: ago(5), heartbeat: checked), now: now)
        }
        #expect(freshness(old, old.home, new) == .checking)
        #expect(freshness(new, new.home, new) == .upToDate)
        // The TVs' log really stopped.
        #expect(freshness(new, new.media, new) == .recorderLate(new.media ?? now))
        #expect(freshness(old, old.home, old) == .recorderLate(old.home ?? now))
    }

    // MARK: Many quiet devices

    @Test func anOldCountOfQuietDevicesDoesntRaiseTheIcon() async throws {
        let quiet = UsageHeartbeat(home: ago(600), asked: 50, quiet: 24, since: ago(2 * hour), hub: .connected)
        let (library, _) = try await library(quiet)
        library.cameToFront()
        #expect(await icon(library.recorderStatus()) == .none)
        await library.answered(.now)
        let status = await library.recorderStatus()
        #expect(status == .quiet(24, since: try #require(quiet.since)) && icon(status) == .icon)
        // On the Mac that records it's the log's own.
        #expect(RecorderStatus.make(quiet, fetch: nil, now: .now) == status)
    }

    @Test func roomsForgetsTheWarningWhenTheAppGoesAway() {
        let model = NotRespondingModel(defaults: nil)
        model.setRecorder(.late(ago(hour)))
        #expect(model.entry == .icon)
        model.forgetRecorder()
        #expect(model.recorder == .behind && model.entry == .none)
        model.setRecorder(.upToDate)
        model.forgetRecorder()
        #expect(model.recorder == .upToDate)
    }

    // MARK: What counts as an answer

    private actor Heard {
        var answers: [Date] = []
        var statuses: [UsageSyncStatus] = []
        var isFull = false
        func answer(_ date: Date) { answers.append(date) }
        func status(_ status: UsageSyncStatus?) { if let status { statuses.append(status) } }
        func fill(_ full: Bool) { isFull = full }
        func check() throws { if isFull { throw CocoaError(.fileWriteOutOfSpace) } }
    }

    private func sync() async -> (sync: UsageSync, store: UsageStore, heard: Heard) {
        let store = UsageStore(modelContainer: HomeData.container(inMemory: true)), heard = Heard()
        let sync = UsageSync(store: store, role: .reader, save: { records, deleted in
            try await heard.check()
            try await store.received(records, deleted: deleted)
        }, answered: { await heard.answer($0) }, changed: { status, _ in await heard.status(status) })
        return (sync, store, heard)
    }

    @Test func onlyAWholePassIsAnAnswer() async throws {
        let (sync, _, heard) = await sync()
        // The zone couldn't be fetched, which the engine also ends as usual.
        await sync.passBegan()
        await sync.zoneEnded(failed: true)
        await sync.passEnded(wasAsked: false)
        #expect(await heard.answers.isEmpty)
        #expect(await UsageSync.worked(sync.lastPass, asked: .distantPast) == false)
        // It never got to the zone, so it doesn't say why.
        await sync.passBegan()
        await sync.passEnded(wasAsked: false)
        #expect(await heard.answers.isEmpty)
        let began = Date.now
        await sync.passBegan(at: began)
        await sync.zoneEnded(failed: false)
        await sync.passEnded(wasAsked: false)
        #expect(await heard.answers == [began])
        // One that was asked for is for the one who asked to say.
        await sync.passBegan()
        await sync.zoneEnded(failed: false)
        await sync.passEnded(wasAsked: true)
        #expect(await heard.answers == [began])
    }

    @Test func aPassThatWasAlreadyUnderWayDoesntAnswer() {
        let now = Date.now
        #expect(UsageSync.worked(nil, asked: now) == nil)
        #expect(UsageSync.worked(.init(began: now.addingTimeInterval(-1), hasZone: true), asked: now) == nil)
        #expect(UsageSync.worked(.init(began: now), asked: now) == true)
        #expect(UsageSync.worked(.init(began: now, failed: true), asked: now) == false)
    }

    @Test func aFailedSaveIsntAnAnswerUntilItsSaved() async throws {
        let (sync, store, heard) = await sync()
        await heard.fill(true)
        await sync.passBegan()
        await sync.fetched([try Self.incoming(UsageHeartbeat(home: .now))], deleted: [])
        try await sync.saveState(Data([7]))
        await sync.zoneEnded(failed: false)
        await sync.passEnded(wasAsked: false)
        #expect(await heard.answers.isEmpty)
        #expect(await heard.statuses == [.failed])
        // The engine's place isn't kept past what's missing.
        #expect(await store.value("engine") == nil)
        // The next pass has nothing new, and it's still missing.
        await sync.passBegan()
        await sync.zoneEnded(failed: false)
        await sync.passEnded(wasAsked: false)
        #expect(await heard.answers.isEmpty)
        #expect(await store.heartbeat() == nil)
        await heard.fill(false)
        let began = Date.now
        await sync.passBegan(at: began)
        await sync.zoneEnded(failed: false)
        await sync.passEnded(wasAsked: false)
        #expect(await store.heartbeat() != nil)
        #expect(await store.value("engine") == Data([7]))
        #expect(await heard.answers == [began])
    }
}
