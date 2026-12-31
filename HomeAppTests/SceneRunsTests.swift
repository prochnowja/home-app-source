import CloudKit
import Foundation
import HomeKit
import SwiftData
import Testing
@testable import HomeApp

/// F23a - See When Scenes Run: noticing runs, likely ones, how they're stored, and each room's
/// bedtime scene. Made-up scenes only.
@MainActor
struct SceneRunsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    private func second(_ seconds: Double) -> Int { Int(at(seconds).timeIntervalSince1970) }
    private let bedtime = UsageID.scene("Example Bedtime"), other = UsageID.scene("Example Reading")

    // MARK: HomeKit's times (B1)

    @Test func eachNewRunTimeIsLoggedOnceAtItsOwnTime() {
        var runs = UsageSceneRuns()
        // The first look finds an old one: saved once, at its true time.
        let first = runs.look([(bedtime, at(-5000))], at: at(0))
        #expect(first == [.sceneRun(bedtime, ran: at(-5000), at: at(0))])
        #expect(first[0].after == at(-5000) && first[0].at == at(0) && first[0].service == nil && first[0].what == "ran")
        #expect(runs.look([(bedtime, at(-5000))], at: at(300)).isEmpty)
        #expect(runs.look([(bedtime, at(400)), (other, at(390))], at: at(405)).map(\.after) == [at(390), at(400)])
        // An earlier time than the last isn't a new run, nor is one that hasn't come yet.
        #expect(runs.look([(bedtime, at(100)), (other, at(9000))], at: at(600)).isEmpty)
        #expect(runs.look([(other, at(9000))], at: at(9001)).count == 1)
    }

    @Test func aRelaunchLogsNothingAgainAndOnlyTheLastRunMissedWhileOff() throws {
        var runs = UsageSceneRuns()
        _ = runs.look([(bedtime, at(0))], at: at(5))
        var next = try JSONDecoder().decode(UsageSceneRuns.self, from: JSONEncoder().encode(runs))
        #expect(next.look([(bedtime, at(0))], at: at(90_000)).isEmpty)
        #expect(next.look([(bedtime, at(80_000))], at: at(90_000)).map(\.after) == [at(80_000)])
    }

    @Test func twoScenesWithOneNameDontTakeTurnsBeingNew() {
        var runs = UsageSceneRuns()
        #expect(runs.look([(bedtime, at(50)), (bedtime, at(10))], at: at(60)).map(\.after) == [at(10), at(50)])
        for minute in 2...4 { #expect(runs.look([(bedtime, at(50)), (bedtime, at(10))], at: at(Double(minute) * 60)).isEmpty) }
    }

    // MARK: Likely runs (B2)

    private func change(_ seconds: Double, _ service: String, _ old: Double?, _ new: Double, what: String = "power",
                        how: UsageEvent.How = .notification) -> UsageEvent {
        UsageEvent(kind: .change, at: at(seconds), accessory: service, service: service, room: "den", device: "light", what: what, old: old, new: new, how: how)
    }

    /// Lamp and fan off, night light at 10%.
    private func watch() -> UsageRunWatch {
        var watch = UsageRunWatch()
        watch.scenes = [bedtime: [.init(service: "lamp", what: "power"): 0, .init(service: "fan", what: "power"): 0,
                                  .init(service: "night", what: "brightness"): 10]]
        return watch
    }

    private func settled(_ events: [UsageEvent], at seconds: Double) -> [Double] {
        var watch = watch()
        for event in events { watch.note(event) }
        return watch.settled(at: at(seconds)).map { $0.at.timeIntervalSince(start) }
    }

    @Test func valuesThatComeToMatchTogetherLookLikeTheScene() {
        var watch = watch()
        watch.note(change(0, "lamp", 1, 0))
        // Brightness is reported a little off from what was set.
        watch.note(change(3, "night", 60, 11, what: "brightness"))
        #expect(watch.next == at(13))
        #expect(watch.settled(at: at(12)).isEmpty)
        let found = watch.settled(at: at(13))
        #expect(found.map(\.scene) == [bedtime] && found.map(\.at) == [at(0)])
        // Once.
        #expect(watch.next == nil && watch.settled(at: at(100)).isEmpty)
    }

    /// F3e, L11: a pale strip set to 29° says 28 or 27, and a color that's really another isn't the scene's.
    @Test func aStripThatReportsItsHueALittleOffStillCountsForTheScene() {
        for (hue, counts) in [(28.0, true), (27, true), (26, false)] {
            var watch = UsageRunWatch()
            watch.scenes = [bedtime: [field("lamp"): 1, field("strip", "hue"): 29.000001192092608]]
            watch.note(change(0, "lamp", 0, 1))
            watch.note(change(1, "strip", 200, hue, what: "hue"))
            #expect(watch.settled(at: at(11)) == (counts ? [.init(scene: bedtime, at: at(0))] : []))
        }
    }

    @Test func whatSomeoneDoesByHandIsntTheScene() {
        // One light, or one after another.
        #expect(settled([change(0, "lamp", 1, 0)], at: 60).isEmpty)
        #expect(settled([change(0, "lamp", 1, 0), change(8, "fan", 1, 0), change(16, "night", 50, 10, what: "brightness")], at: 60).isEmpty)
        #expect(settled([change(0, "lamp", 1, 0), change(40, "fan", 1, 0)], at: 60).isEmpty)
        // Found by a re-read, so not known to be together, or already so.
        #expect(settled([change(0, "lamp", 1, 0, how: .reread), change(1, "fan", 1, 0, how: .reread)], at: 60).isEmpty)
        #expect(settled([change(0, "lamp", nil, 0), change(1, "fan", nil, 0)], at: 60).isEmpty)
        // Still what the scene sets.
        #expect(settled([change(0, "lamp", 0, 0), change(1, "night", 10, 11, what: "brightness")], at: 60).isEmpty)
        // Turned back on, and something the scene doesn't set.
        #expect(settled([change(0, "lamp", 1, 0), change(1, "fan", 1, 0), change(4, "fan", 0, 1)], at: 60).isEmpty)
        #expect(settled([change(0, "lamp", 1, 0), change(1, "tv", 1, 0)], at: 60).isEmpty)
    }

    @Test func unwatchedScenesAndGapsLeaveNothingWaiting() {
        var unwatched = UsageRunWatch()
        unwatched.note(change(0, "lamp", 1, 0))
        unwatched.note(change(1, "fan", 1, 0))
        #expect(unwatched.next == nil)
        var watch = watch()
        watch.note(change(0, "lamp", 1, 0))
        watch.note(change(1, "fan", 1, 0))
        watch.note(UsageEvent(kind: .gap, at: at(2), from: at(1), to: at(2)))
        #expect(watch.next == nil)
        // Gone from the home while it was waiting.
        watch.note(change(3, "lamp", 1, 0))
        watch.scenes = [:]
        #expect(watch.next == nil && watch.settled(at: at(60)).isEmpty)
    }

    // MARK: Every scene (F3e)

    private func field(_ service: String, _ what: String = "power") -> UsageRunWatch.Field { .init(service: service, what: what) }

    @Test func everySceneButAnAutomationsOwnIsWatched() {
        #expect(UsageRunWatch.isWatched("Example Morning") && UsageRunWatch.isWatched("Actions"))
        #expect(!UsageRunWatch.isWatched("Den - Occupied Actions") && !UsageRunWatch.isWatched("Den - Occupied Actions 2"))
        // One value alone says nothing, so that scene isn't kept.
        var watch = UsageRunWatch()
        watch.scenes = [bedtime: [field("lamp"): 1], other: [field("lamp"): 1, field("fan"): 1]]
        #expect(Set(watch.scenes.keys) == [other])
    }

    @Test func aSceneASensorsAutomationRunsIsNotSaved() {
        func isSaved(_ automations: [UsageRunWatch.Start]...) -> Bool {
            UsageRunWatch.isSaved("Den Vacant 2", automations: automations, isTagged: false)
        }
        // Run only by people, by a button, at a time, with the sun, or as they come and go.
        #expect(isSaved() && isSaved([.button]) && isSaved([.time]) && isSaved([.sun]) && isSaved([.people]))
        #expect(isSaved([.time], [.button, .sun]))
        #expect(!isSaved([.device]))
        // One of several is enough, whether it's a start of the same automation or another.
        #expect(!isSaved([.time], [.device]) && !isSaved([.time, .device]))
        // HomeKit often doesn't give a start: an automation without any, or one this app doesn't know.
        #expect(!isSaved([]) && !isSaved([.unknown]) && !isSaved([.time], []))
    }

    @Test func aBedtimeOrMorningSceneIsSavedWhateverRunsIt() {
        #expect(UsageRunWatch.isSaved("Den Vacant", automations: [[.device], []], isTagged: true))
        #expect(UsageRunWatch.isSaved("Example Is Up", automations: [[.device]], isTagged: false))
        #expect(UsageRunWatch.isSaved("Wake Example", automations: [[]], isTagged: false))
    }

    @Test func whatStartsAnAutomationIsReadFromHomeKitsEvents() {
        #expect(UsageRunWatch.Start(HMCalendarEvent(fire: DateComponents(hour: 20))) == .time)
        #expect(UsageRunWatch.Start(HMSignificantTimeEvent(significantEvent: .sunset, offset: nil)) == .sun)
        #expect(UsageRunWatch.Start(HMPresenceEvent(presenceEventType: .everyEntry, presenceUserType: .homeUsers)) == .people)
        #expect(UsageRunWatch.Start(HMDurationEvent(duration: 60)) == .unknown)
        let trigger = HMEventTrigger(name: "Example", events: [HMCalendarEvent(fire: DateComponents(hour: 20))], predicate: nil)
        #expect(UsageRunWatch.Start.starts(trigger) == [.time])
    }

    @Test func aSceneInsideOneThatIsNotSavedIsNotSavedForIt() async {
        // A room empties: its automation's scene turns off the lamp and the fan, and a smaller scene
        // someone could run matches too.
        let vacant = UsageID.scene("Den Vacant 2")
        var watch = UsageRunWatch()
        watch.scenes = [vacant: [field("lamp"): 0, field("lamp", "brightness"): 0, field("fan"): 0], other: [field("lamp"): 0, field("lamp", "brightness"): 0]]
        watch.note(change(0, "lamp", 1, 0))
        watch.note(change(0, "lamp", 50, 0, what: "brightness"))
        watch.note(change(1, "fan", 1, 0))
        let settled = watch.settled(at: at(60)).filter { $0.scene != vacant }
        #expect(settled.map(\.scene) == [other])
        #expect(await UsageRunWatch.ran(settled) { _ in true }.isEmpty)
    }

    @Test func aMorningSceneThatTurnsThingsOnIsFoundAtItsFirstChange() {
        var watch = UsageRunWatch()
        watch.scenes = [other: [field("lamp"): 1, field("lamp", "brightness"): 50, field("mist", "active"): 0]]
        watch.note(change(0, "lamp", 0, 1))
        watch.note(change(0.2, "lamp", 0, 50, what: "brightness"))
        watch.note(change(1, "mist", 1, 0, what: "active"))
        #expect(watch.settled(at: at(11)) == [.init(scene: other, at: at(0))])
        // The same lamp turned on at another level isn't it.
        watch.note(change(100, "lamp", 0, 1))
        watch.note(change(100, "lamp", 0, 100, what: "brightness"))
        #expect(watch.settled(at: at(200)).isEmpty)
    }

    @Test func aSceneInsideALargerOneNamesIt() {
        let small = [field("lamp"): 0.0, field("fan"): 0], large = small.merging([field("tv"): 0]) { a, _ in a }
        var watch = UsageRunWatch()
        watch.scenes = [bedtime: small, other: large]
        watch.note(change(0, "lamp", 1, 0))
        watch.note(change(1, "fan", 1, 0))
        // The larger one is still changing, so the smaller one waits for it.
        watch.note(change(5, "tv", 1, 0))
        #expect(watch.next == at(15) && watch.settled(at: at(14)).isEmpty)
        #expect(watch.settled(at: at(15)) == [.init(scene: bedtime, at: at(0), within: [other]), .init(scene: other, at: at(0))].sorted { $0.scene < $1.scene })
        #expect(watch.next == nil)
    }

    @Test func aSlowLargerSceneIsntTakenForTheSmallerOne() async {
        let small = [field("lamp"): 0.0, field("fan"): 0], large = small.merging([field("tv"): 0, field("shade", "targetPosition"): 0]) { a, _ in a }
        var watch = UsageRunWatch()
        watch.scenes = [bedtime: small, other: large]
        watch.note(change(0, "lamp", 1, 0))
        watch.note(change(1, "fan", 1, 0))
        watch.note(change(9, "tv", 1, 0))
        #expect(watch.settled(at: at(12)).isEmpty)
        watch.note(change(14, "shade", 100, 0, what: "targetPosition"))
        // The larger took too long to be sure of, and it matches, so nothing is saved.
        let found = watch.settled(at: at(24))
        #expect(found == [.init(scene: bedtime, at: at(0), within: [other])])
        #expect(await UsageRunWatch.ran(found) { _ in true }.isEmpty)
        // Had the shade stayed open, it would have been the smaller one.
        #expect(await UsageRunWatch.ran(found) { $0 == bedtime } == found)
    }

    @Test func aLargerSceneThatNeverSettlesHoldsNothingForGood() {
        var watch = UsageRunWatch()
        watch.scenes = [bedtime: [field("lamp"): 0, field("fan"): 0], other: [field("lamp"): 0, field("fan"): 0, field("strip", "hue"): 200]]
        watch.note(change(0, "lamp", 1, 0))
        watch.note(change(0, "fan", 1, 0))
        for second in 1...40 { watch.note(change(Double(second), "strip", Double(second), Double(second + 1), what: "hue")) }
        #expect(watch.next == at(30))
        #expect(watch.settled(at: at(30)).map(\.scene) == [bedtime])
    }

    @Test func onlyWhatMatchesAndCantBeAnotherIsSaved() async {
        let small = UsageRunWatch.Candidate(scene: bedtime, at: at(0), within: [other]), large = UsageRunWatch.Candidate(scene: other, at: at(0))
        func ran(_ candidates: [UsageRunWatch.Candidate], _ answers: [String: Bool]) async -> [UsageRunWatch.Candidate] {
            await UsageRunWatch.ran(candidates) { answers[$0] }
        }
        #expect(await ran([small, large], [bedtime: true, other: true]) == [large])
        #expect(await ran([small, large], [bedtime: true, other: false]) == [small])
        #expect(await ran([small, large], [bedtime: false, other: false]).isEmpty)
        // One that can't be told is never saved, and may be the one that ran.
        #expect(await ran([small, large], [bedtime: true]).isEmpty)
        // Two that set the same: neither.
        let twin = UsageRunWatch.Candidate(scene: other, at: at(0), within: [bedtime])
        #expect(await ran([small, twin], [bedtime: true, other: true]).isEmpty)
        // Each is asked about once.
        var asked: [String] = []
        _ = await UsageRunWatch.ran([small, twin]) { asked.append($0); return true }
        #expect(asked.sorted() == [bedtime, other].sorted())
    }

    @Test func whatCantBeToldIsAskedOnceMore() async {
        func ask(_ answers: [Bool?]) async -> (answer: Bool?, times: Int) {
            var times = 0
            let answer = await UsageRunWatch.askingTwice(pause: .zero) {
                times += 1
                return answers[times - 1]
            }
            return (answer, times)
        }
        for (answers, answer, times) in [([true], true, 1), ([false], false, 1), ([nil, true], true, 2), ([nil, nil], nil, 2)] as [([Bool?], Bool?, Int)] {
            let asked = await ask(answers)
            #expect(asked.answer == answer && asked.times == times)
        }
    }

    @Test func scenesThatSetTheSameNameEachOther() {
        var watch = UsageRunWatch()
        // 50 and 51 both match either.
        watch.scenes = [bedtime: [field("lamp"): 1, field("lamp", "brightness"): 50], other: [field("lamp"): 1, field("lamp", "brightness"): 51]]
        watch.note(change(0, "lamp", 0, 1))
        watch.note(change(0, "lamp", 0, 50, what: "brightness"))
        let found = watch.settled(at: at(10))
        #expect(Set(found.map(\.scene)) == [bedtime, other])
        #expect(found.allSatisfy { $0.within == [$0.scene == bedtime ? other : bedtime] })
        // Different levels aren't the same scene.
        watch.scenes = [bedtime: [field("lamp"): 1, field("lamp", "brightness"): 50], other: [field("lamp"): 1, field("lamp", "brightness"): 80]]
        watch.note(change(100, "lamp", 0, 1))
        watch.note(change(100, "lamp", 0, 50, what: "brightness"))
        #expect(watch.settled(at: at(110)) == [.init(scene: bedtime, at: at(100))])
    }

    /// F3e, L11: 30 is within 2 of both, so neither is taken for the other.
    @Test func twoScenesOneHueCouldMeanNameEachOther() async {
        for (hue, isShared) in [(31.0, true), (32, true), (33, false)] {
            var watch = UsageRunWatch()
            watch.scenes = [bedtime: [field("lamp"): 1, field("strip", "hue"): 28], other: [field("lamp"): 1, field("strip", "hue"): hue]]
            watch.note(change(0, "lamp", 0, 1))
            watch.note(change(0, "strip", 200, 30, what: "hue"))
            let found = watch.settled(at: at(10))
            #expect(found.first { $0.scene == bedtime }?.within == (isShared ? [other] : []))
            if isShared { #expect(await UsageRunWatch.ran(found) { _ in true }.isEmpty) }
        }
    }

    @Test func aRestartOrADeviceComingBackIsntARun() {
        var watch = watch()
        // The first values after a start or a gap.
        for service in ["lamp", "fan"] {
            watch.note(UsageEvent(kind: .baseline, at: at(0), accessory: service, service: service, room: "den", device: "light", what: "power", new: 0))
        }
        #expect(watch.next == nil)
        // Waiting when recording stopped.
        watch.note(change(5, "lamp", 1, 0))
        watch.note(change(5, "fan", 1, 0))
        watch.forget()
        #expect(watch.next == nil && watch.settled(at: at(60)).isEmpty)
    }

    @Test func aRunHomeKitHasATimeForExplainsTheChange() {
        #expect(UsageRunWatch.isExplained(at(0), by: [at(-4000), at(-2)]))
        #expect(!UsageRunWatch.isExplained(at(0), by: [at(-4000), at(60)]))
        #expect(!UsageRunWatch.isExplained(at(0), by: []))
    }

    // MARK: In the blocks (B3)

    private func blocks() -> UsageBlocks { UsageBlocks(oldest: UsageBlock.index(at: second(-40 * 24 * 3600))) }
    private func runs(_ blocks: UsageBlocks, _ scene: String) -> [UsageSceneRun] { UsageHistory(Array(blocks.loaded.values)).runs(of: scene) }

    @Test func aRunIsSavedOnceAndALikelyOneGivesWay() {
        for likelyFirst in [true, false] {
            var blocks = blocks()
            for isLikely in [likelyFirst, !likelyFirst, likelyFirst] { blocks.addRun(bedtime, at: second(isLikely ? 4 : 0), isLikely: isLikely) }
            #expect(runs(blocks, bedtime) == [.init(at: second(0))], "\(likelyFirst)")
        }
        // Another scene's, or another evening's, is its own.
        var blocks = blocks()
        blocks.addRun(bedtime, at: second(0), isLikely: true)
        blocks.addRun(other, at: second(0), isLikely: false)
        blocks.addRun(bedtime, at: second(24 * 3600), isLikely: false)
        #expect(runs(blocks, bedtime) == [.init(at: second(0), isLikely: true), .init(at: second(24 * 3600))])
    }

    @Test func aLikelyRunGivesWayAcrossTwoBlocks() {
        let edge = (UsageBlock.index(at: second(0)) + 1) * UsageBlock.seconds
        var blocks = blocks()
        blocks.addRun(bedtime, at: edge + 5, isLikely: true)
        blocks.addRun(bedtime, at: edge - 5, isLikely: false)
        #expect(runs(blocks, bedtime) == [.init(at: edge - 5)])
        blocks.addRun(bedtime, at: edge + 6, isLikely: true)
        #expect(runs(blocks, bedtime) == [.init(at: edge - 5)])
    }

    @Test func aRunFromBeforeRecordingBeganIsLeftOut() {
        var fresh = UsageBlocks()
        fresh.addRun(bedtime, at: second(0), isLikely: false)
        #expect(fresh.changed.isEmpty)
        fresh.append("lamp", "power", from: second(0), to: second(60), value: 1, changed: false, app: nil)
        fresh.addRun(bedtime, at: second(-24 * 3600), isLikely: false)
        fresh.addRun(bedtime, at: second(30), isLikely: false)
        #expect(runs(fresh, bedtime) == [.init(at: second(30))] && fresh.changed.count == 1)
    }

    /// A block as an app from before F23a knows it.
    private struct OldBlock: Codable, Equatable {
        var v: Int
        var i: Int
        var r: [String: String]
        var p: [String: [String: [Int]]]
        var a: [String: [String: [Int?]]]
        var n: [String]?
        var s: [String: [Int: String]]?
    }

    @Test func olderBlocksAndOlderAppsBothRead() throws {
        var plain = UsageBlocks()
        plain.append("lamp", "power", from: second(0), to: second(60), value: 1, changed: true, app: nil)
        plain.setScene(other, of: "lamp", at: second(0))
        let index = UsageBlock.index(at: second(0)), before = plain.block(index)
        let old = try UsagePayload.encode(UsagePayload.decode(OldBlock.self, from: UsagePayload.encode(before)))
        let read = try UsagePayload.decode(UsageBlock.self, from: old)
        #expect(read == before && read.runs.isEmpty && read.likelyRuns.isEmpty)
        // The same bytes, so nothing is sent again.
        #expect(try UsagePayload.encode(read) == old)

        plain.addRun(bedtime, at: second(10), isLikely: false)
        plain.addRun(other, at: second(20), isLikely: true)
        let new = plain.block(index), data = try UsagePayload.encode(new)
        #expect(try UsagePayload.decode(UsageBlock.self, from: data) == new)
        #expect(try UsagePayload.decode(OldBlock.self, from: data) == UsagePayload.decode(OldBlock.self, from: old))
    }

    // MARK: From the log to the store

    private func makeStore() async -> UsageStore {
        let container = HomeData.container(inMemory: true)
        return await Task.detached { UsageStore(modelContainer: container) }.value
    }

    /// The Mac is off for two days, and a scene runs meanwhile.
    @Test func aRunMissedWhileOffIsSavedAndMakesUpNothingElse() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SceneRunsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let day = 24 * 3600.0, back = 3 * day
        var events = [UsageEvent(kind: .baseline, at: at(0), accessory: "lamp", service: "lamp", room: "den", device: "light", what: "power", new: 1)]
        events += stride(from: 0.0, through: 3600, by: 300).map { UsageEvent(kind: .heartbeat, at: at($0)) }
        events += [UsageEvent(kind: .gap, at: at(back), from: at(3600), to: at(back)),
                   .sceneRun(UsageID.scene("Secret Bedtime"), ran: at(1.5 * day), at: at(back + 1)),
                   // From long before recording began.
                   .sceneRun(other, ran: at(-20 * day), at: at(back + 1)),
                   UsageEvent(kind: .heartbeat, at: at(back + 2))]
        try UsageLogFile(directory: folder).append(events)
        let store = await makeStore()
        func pass() async throws -> UsageImportStatus { try await store.importLogs(home: folder, media: folder, identities: [], now: at(back + 10)) }
        let status = try await pass()
        #expect(status.unreadable == 0 && status.lines == events.count)
        let snapshot = await store.snapshot(UsageBlock.index(at: second(-21 * day))...UsageBlock.index(at: second(back)))
        #expect(snapshot.history.runs(of: UsageID.scene("Secret Bedtime")) == [.init(at: second(1.5 * day))])
        #expect(snapshot.history.runs(of: other).isEmpty)
        // The lamp still isn't known while the Mac was off, and recording still began when it did.
        #expect(snapshot.history.activity(.on, of: [UsageID.home("lamp")]).recorded == [second(0)..<second(3600)])
        #expect(await store.firstBlock() == UsageBlock.index(at: second(0)))
        // A day with nothing but the run has no totals.
        for name in await store.dayNames() { #expect(await store.day(name)?.totals.isEmpty == false) }
        // Read again from the start, it's the same, and no name is in it.
        let name = UsageStore.blockName(UsageBlock.index(at: second(1.5 * day))), payload = try #require(await store.payload(name))
        try await store.setValue("import", nil)
        _ = try await pass()
        #expect(await store.payload(name) == payload)
        #expect(!String(decoding: try (payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self).localizedCaseInsensitiveContains("secret"))
    }

    // MARK: Bedtime scenes (B4, B5)

    @Test func aRoomHasOneAndItMovesAndGoes() {
        var tags = UsageBedtimes()
        tags.set(bedtime, in: "den", at: at(0))
        tags.set(bedtime, in: "loft", at: at(0))
        tags.set(other, in: "den", at: at(10))
        #expect(tags.scene(in: "den") == other && tags.scene(in: "loft") == bedtime && tags.scenes(in: ["den", "loft"]) == [bedtime, other])
        // A room that was renamed leaves its old choice behind.
        #expect(tags.scenes(in: ["loft"]) == [bedtime])
        tags.set(nil, in: "den", at: at(20))
        #expect(tags.scene(in: "den") == nil && tags.scenes(in: ["den", "loft"]) == [bedtime])
    }

    @Test func theLaterChoiceOfEachRoomStandsWhicheverSideAsks() {
        var pad = UsageBedtimes(), phone = UsageBedtimes()
        pad.set(bedtime, in: "den", at: at(0))
        phone.set(other, in: "den", at: at(50))
        phone.set(other, in: "loft", at: at(0))
        pad.set(nil, in: "loft", at: at(5))
        let merged = pad.merged(with: phone)
        #expect(merged == phone.merged(with: pad))
        #expect(merged.scene(in: "den") == other && merged.scene(in: "loft") == nil)
        // In the same second, both sides still pick the same one.
        var a = UsageBedtimes(), b = UsageBedtimes()
        a.set(bedtime, in: "den", at: at(0))
        b.set(other, in: "den", at: at(0))
        #expect(a.merged(with: b) == b.merged(with: a))
        // A device whose clock is behind can still change what it sees.
        var late = merged
        late.set(bedtime, in: "den", at: at(-500))
        #expect(merged.merged(with: late).scene(in: "den") == bedtime)
    }

    @Test func theMacAndThePadEndUpWithTheSameTags() async throws {
        let mac = await makeStore(), pad = await makeStore()
        #expect(try await pad.setBedtime(bedtime, in: "den", now: at(0)))
        #expect(try await mac.setBedtime(other, in: "loft", now: at(0)))
        let fromPad = try #require(await pad.payload(UsageStore.bedtimesName))
        try await mac.mergeShared(.init(name: UsageStore.bedtimesName, payload: fromPad, systemFields: Data([1])))
        // The Mac's own room is still to be sent, on top of iCloud's version.
        #expect(await mac.pending().saves == [UsageStore.bedtimesName])
        #expect(await mac.outgoing([UsageStore.bedtimesName])[UsageStore.bedtimesName]?.systemFields == Data([1]))
        let fromMac = try #require(await mac.payload(UsageStore.bedtimesName))
        try await pad.received([.init(name: UsageStore.bedtimesName, payload: fromMac, systemFields: Data([2]))], deleted: [])
        #expect(await pad.pending().saves.isEmpty)
        #expect(await pad.bedtimes() == mac.bedtimes())
        #expect(await pad.bedtimes().scenes(in: ["den", "loft"]) == [bedtime, other])
    }

    @Test func aNewerVersionsTagsArentWrittenOver() async throws {
        let store = await makeStore()
        var newer = UsageBedtimes()
        newer.version = 2
        let payload = try UsagePayload.encode(newer)
        try await store.received([.init(name: UsageStore.bedtimesName, payload: payload, systemFields: Data([1]))], deleted: [])
        #expect(try await !store.setBedtime(bedtime, in: "den"))
        #expect(await store.payload(UsageStore.bedtimesName) == payload)
    }

    @Test func anIPadSendsOnlyTheTags() async throws {
        let store = await makeStore()
        let pad = UsageSync(store: store, role: .reader) { _, _ in }, mac = UsageSync(store: store, role: .writer) { _, _ in }
        #expect(pad.isSent(UsageStore.bedtimesName))
        #expect(!pad.isSent("block-1") && !pad.isSent(UsageStore.heartbeatName) && mac.isSent("block-1"))
        // Another device got there first: both choices stand.
        _ = try await store.setBedtime(bedtime, in: "den", now: at(0))
        var theirs = UsageBedtimes()
        theirs.set(other, in: "loft", at: at(0))
        let incoming = UsageStore.Incoming(name: UsageStore.bedtimesName, payload: try UsagePayload.encode(theirs), systemFields: Data([7]))
        #expect(try await !pad.refused([.init(name: UsageStore.bedtimesName, code: .serverRecordChanged, systemFields: Data([7]), incoming: incoming)]))
        #expect(await store.bedtimes().scenes(in: ["den", "loft"]) == [bedtime, other])
        #expect(await store.pending().saves == [UsageStore.bedtimesName])
        // The Mac hasn't made the zone yet: the choice waits.
        #expect(try await !pad.refused([.init(name: UsageStore.bedtimesName, code: .zoneNotFound)]))
        #expect(await store.bedtimes().scenes(in: ["den", "loft"]) == [bedtime, other])
    }

    @Test func aChoiceThatCantBeSentIsKeptAndTriedAgain() async throws {
        let store = await makeStore(), pad = UsageSync(store: store, role: .reader) { _, _ in }
        // Nothing chosen, nothing to try.
        await pad.sendShared()
        #expect(await !pad.isRetrying)
        _ = try await store.setBedtime(bedtime, in: "den", now: at(0))
        // No iCloud here, as when it's offline.
        await pad.sendShared()
        #expect(await pad.hasUnsent)
        #expect(await pad.isRetrying)
        // Usage was deleted in iCloud's settings: the choice made since isn't dropped.
        #expect(try await !pad.refused([.init(name: UsageStore.bedtimesName, code: .userDeletedZone)]))
        #expect(await pad.hasUnsent)
    }

    private func scene(_ name: String, kind: RoomScene.Kind = .other) -> RoomScene { RoomScene(id: name, name: name, kind: kind) }

    @Test func aLikelySceneIsOfferedAndNothingIsTagged() {
        let night = scene("Lights Out", kind: .sleep), good = scene("Good Night"), bed = scene("Example's  Bedtime")
        #expect(UsageBedtimes.offered([night, good, bed]) == bed)
        #expect(UsageBedtimes.offered([night, good]) == good)
        #expect(UsageBedtimes.offered([scene("Reading"), night]) == night)
        #expect(UsageBedtimes.offered([scene("Reading")]) == nil)
        var room = RoomSnapshot(id: "r", name: "Den", sensors: [], scenes: [night, bed], lights: [], air: [], media: [])
        #expect(room.bedtimeScene(UsageBedtimes()) == nil)
        var tags = UsageBedtimes()
        tags.set(UsageID.scene("lights out"), in: UsageID.room("den"), at: at(0))
        #expect(room.bedtimeScene(tags) == night)
        // Renamed or deleted: the room has none, so one is offered again.
        room.scenes = [bed]
        #expect(room.bedtimeScene(tags) == nil)
    }

    // MARK: The page (B6)

    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// A day and hour of March 2027; the 10th is a Wednesday, and the clocks change on the 14th.
    private func march(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute))!
    }
    private func run(_ date: Date, likely: Bool = false) -> UsageSceneRun { .init(at: Int(date.timeIntervalSince1970), isLikely: likely) }

    /// Without the narrow space some locales put before AM and PM.
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{202F}", with: " ") }

    @Test func thePageSaysWhenItRan() {
        let now = march(10, 9)
        let list = SceneRunList([run(march(9, 20, 12)), run(march(8, 20, 5), likely: true), run(march(7, 7)), run(march(7, 20)), run(march(1, 20))],
                                lastRun: nil, now: now, calendar: calendar)
        #expect(plain(list.lastText) == "Last night, 8:12 PM")
        #expect(list.rows.map(\.name) == ["Last night", "Monday", "Sunday"])
        #expect(list.rows.map { plain($0.times) } == ["8:12 PM", "8:05 PM likely", "7:00 AM, 8:00 PM"])
        #expect(list.hasLikely)
        let likely = SceneRunList([run(march(9, 14), likely: true)], lastRun: nil, now: now, calendar: calendar)
        #expect(plain(likely.lastText) == "Yesterday, 2:00 PM, likely")
        #expect(SceneRunList([], lastRun: nil, now: now, calendar: calendar).lastText == nil)
        let often = SceneRunList((6...9).map { run(march(10, $0 - 1)) }, lastRun: nil, now: now, calendar: calendar)
        let mixed = SceneRunList((6...8).map { run(march(10, $0), likely: $0 == 7) }, lastRun: nil, now: now, calendar: calendar)
        #expect(mixed.rows.map(\.times) == ["3 times, 1 likely"])
        #expect(often.rows.map(\.times) == ["4 times"] && often.rows.map(\.name) == ["Today"])
        // Over the clock change, days are still days.
        let spring = SceneRunList([run(march(13, 21)), run(march(14, 21))], lastRun: nil, now: march(15, 8), calendar: calendar)
        #expect(spring.rows.map(\.name) == ["Last night", "Saturday"])
    }

    @Test func thisDevicesOwnTimeCountsOnce() {
        let now = march(10, 9), ran = march(9, 20, 12)
        #expect(SceneRunList([run(ran)], lastRun: ran.addingTimeInterval(2), now: now, calendar: calendar).rows.map { plain($0.times) } == ["8:12 PM"])
        // It's newer than what the Mac has sent, or it settles a likely one.
        #expect(plain(SceneRunList([run(march(8, 20))], lastRun: ran, now: now, calendar: calendar).lastText) == "Last night, 8:12 PM")
        let settled = SceneRunList([run(ran.addingTimeInterval(20), likely: true)], lastRun: ran, now: now, calendar: calendar)
        #expect(settled.rows.map { plain($0.times) } == ["8:12 PM"] && !settled.hasLikely)
    }
}

nonisolated extension UsageBedtimes {
    /// The tagged scenes of these rooms.
    func scenes(in rooms: Set<String>) -> Set<String> { Set(rooms.compactMap(scene(in:))) }
}
