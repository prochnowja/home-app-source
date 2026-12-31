import Foundation
import Testing
import UIKit
@testable import HomeApp

/// 21e - TV Squircle Update: one squircle for a television, its Apple TV and its speakers. Everything uses made-up devices.
@MainActor
struct TelevisionTests {
    // MARK: T1 One device

    @Test func theTelevisionJoinsItsAppleTVAndHomePods() throws {
        let rows = rows([box(), pod("left"), pod("right")], [tv()])
        #expect(rows.count == 1)
        #expect(rows[0].id == "media-bridge:tv" && rows[0].television?.id == "tv1" && rows[0].subtitle == "HomePods")
        #expect(state(rows[0]).name == "TV")
    }

    @Test func withoutSpeakersItsJustTheTelevision() throws {
        let row = try #require(rows([box()], [tv()]).first)
        #expect(row.television != nil && row.tvSpeakerSymbols.isEmpty)
        #expect(state(row).screen == .init(isOn: true, mark: .appleTV))
    }

    @Test func withoutAnAppleTVTheHomePodsStillJoin() throws {
        let rows = rows([pod("left", .playing), pod("right")], [tv(power: false)])
        #expect(rows.count == 1)
        #expect(rows[0].id == "a1-media" && rows[0].hasFoldedSpeakers)
        let state = state(rows[0])
        #expect(state.status == "Off · Playing on HomePods" && state.nowPlaying?.title == "left" && state.playing && state.lit)
        // Paused here, it can be resumed here.
        let paused = try #require(self.rows([pod("left", .paused), pod("right")], [tv(power: false)]).first)
        #expect(self.state(paused.holding("left")).status == "Off · Paused on HomePods")
        #expect(self.state(paused.holding("left")).nowPlaying?.title == "left")
        #expect(self.state(paused).nowPlaying == nil)
    }

    @Test func aRoomWithoutItsTelevisionKeepsTodaysSquircle() throws {
        let row = try #require(rows([box(.playing), pod("left"), pod("right")], []).first)
        let state = state(row)
        #expect(row.television == nil && state.screen == nil && state.inputs == nil)
        #expect(state.name == "Apple TV" && state.status == "Playing · HomePods" && state.power?.target == .bridge("tv"))
        // Speakers beside a TV that isn't in `televisions` keep their own.
        let old = room([Device(id: "x-media", name: "Old TV", kind: .television, reachable: true, channels: [])], [], [pod("left")])
        #expect(RoomArrangement.arrange(old, RoomChoices()).media.count == 2)
    }

    @Test func onlyTheFirstOfTwoTelevisionsJoins() {
        let two = [tv(), tv("tv2", power: false)]
        let withBox = rows([box(), pod("left")], two)
        #expect(withBox.map(\.id) == ["a2-media", "media-bridge:tv"] && withBox.map { $0.television?.id } == [nil, "tv1"])
        let without = rows([], two)
        #expect(without.map(\.id) == ["a1-media", "a2-media"] && without.map { $0.television?.id } == ["tv1", nil])
    }

    @Test func aHiddenTelevisionStaysHidden() {
        let room = room(devices([tv()]), [tv()], [pod("left")])
        var choices = RoomChoices()
        choices.hiddenChannelIDs = ["tv1"]
        let rows = RoomArrangement.arrange(room, choices).media
        #expect(rows.map(\.id) == ["media-bridge:left"] && rows[0].television == nil)
    }

    // MARK: T2 to T4, T8, T11 Every state in the mockup

    @Test(arguments: [(MediaPlayback.State.playing, "Playing · Apple TV", true, true), (.paused, "Paused · Apple TV", false, true), (.idle, "On · Apple TV", false, false)])
    func onTheAppleTV(playback: MediaPlayback.State, status: String, playing: Bool, player: Bool) throws {
        let state = state(try row(box(playback), tv()))
        #expect(state.status == status && state.playing == playing && state.lit && (state.nowPlaying != nil) == player)
        #expect(state.screen == .init(isOn: true, mark: .appleTV) && state.inputs?.title == "Apple TV" && state.volume != nil)
    }

    @Test func onAnotherInput() throws {
        // The Apple TV's player is hidden, but what plays still shows its waves.
        for (playback, speaker) in [(MediaPlayback.State.idle, MediaPlayback.State.idle), (.playing, .idle), (.playing, .playing)] {
            let state = state(try row(box(playback), tv(input: 2), speaker: speaker))
            #expect(state.status == "On · Game Console" && state.playing == (playback == .playing) && state.lit && state.nowPlaying == nil && state.transport == nil)
            #expect(state.screen?.mark == .symbol("gamecontroller.fill") && state.inputs?.current == 2 && state.volume != nil)
        }
        // Music on the HomePods isn't the Apple TV's.
        let music = state(try row(box(.idle), tv(input: 2), speaker: .playing))
        #expect(music.status == "On · Playing on HomePods" && music.playing && music.nowPlaying?.title == "left" && music.screen?.mark == .symbol("gamecontroller.fill"))
    }

    @Test func anAppleTVWhosePowerLagsBehindItsPlaying() throws {
        // Off, it says it plays, and so do the HomePods: it's playing, with the television on, elsewhere, off or silent.
        var silent = tv()
        silent.answers = false
        for (television, status, player) in [(tv(), "Playing · Apple TV", true), (tv(input: 2), "On · Game Console", false),
                                             (tv(power: false), "Off · Playing on Apple TV", true), (silent, "Playing · Apple TV", true)] {
            let shown = state(try row(box(.playing, power: "off"), television, speaker: .playing))
            #expect(shown.playing && shown.lit && shown.status == status && (shown.nowPlaying != nil) == player, "\(status)")
            // Without a speaker playing, it's what an Apple TV that's off can leave behind.
            #expect(!state(try row(box(.playing, power: "off"), television)).playing, "\(status)")
        }
    }

    @Test func anInputItDoesntSay() throws {
        for input in [nil, 99] as [Int?] {
            let playing = state(try row(box(.playing), tv(input: input)))
            #expect(playing.status == "Playing" && playing.nowPlaying != nil && playing.screen == .init(isOn: true, mark: nil))
            #expect(playing.inputs?.current == nil && playing.inputs?.choices.count == 2)
            #expect(state(try row(box(.idle), tv(input: input))).status == "On")
        }
    }

    @Test func offWithAndWithoutMusic() throws {
        let off = state(try row(box(power: "off"), tv(power: false)))
        #expect(off.status == "Off" && !off.lit && !off.playing && off.screen == .init(isOn: false, mark: nil) && off.inputs == nil && off.volume == nil)
        let music = state(try row(box(power: "off"), tv(power: false), speaker: .playing))
        #expect(music.status == "Off · Playing on HomePods" && music.lit && music.playing && music.screen?.isOn == false && music.nowPlaying?.title == "left")
        // An Apple TV that's off can still say it's playing; one that's on is.
        #expect(!state(try row(box(.playing, power: "off"), tv(power: false))).lit)
        #expect(state(try row(box(.playing), tv(power: false))).status == "Off · Playing on Apple TV")
    }

    @Test func musicOnTheHomePodsWhileItsOn() throws {
        #expect(state(try row(box(.idle), tv(), speaker: .playing)).status == "On · Playing on HomePods")
    }

    @Test func aTelevisionWithOnlyItsPower() throws {
        var television = tv(input: nil)
        television.inputs = []
        let state = state(try row(box(.playing), television))
        #expect(state.inputs == nil && state.status == "Playing" && state.screen == .init(isOn: true, mark: nil) && state.nowPlaying != nil)
        #expect(state.power?.target == .television("tv1"))
    }

    // MARK: T5 Which input is the Apple TV

    @Test func theNameSaysWhichInputIsTheAppleTV() {
        func input(_ name: String, _ kind: TelevisionInput.Kind = .hdmi) -> TelevisionInput { .init(id: 1, name: name, kind: kind) }
        for name in ["Apple TV", "AppleTV 4K", "Den apple tv"] { #expect(input(name).saysAppleTV, "\(name)") }
        for name in ["Apple", "TV", "AirPlay", "HDMI 1"] { #expect(!input(name).saysAppleTV, "\(name)") }
        #expect(!input("Apple TV", .app).saysAppleTV)
        for name in ["PS5", "PS 5", "PlayStation 5", "Xbox", "Nintendo Switch", "Switch 2", "Wii U", "Game Console"] { #expect(input(name).isConsole, "\(name)") }
        for name in ["HDMI Switch", "HDMI 1", "Tops5", "Switcher", "AVR"] { #expect(!input(name).isConsole, "\(name)") }
    }

    @Test func whereNoNameSaysItCanBeChosen() throws {
        let choices = TelevisionInputChoices(defaults: nil)
        var television = tv(input: 1)
        television.inputs[0].name = "HDMI 1"
        let row = try row(box(.playing), television)
        let before = MediaPopoverState(row, power: row.bridgePower.map { .init($0) }, choices: choices)
        #expect(before.inputs?.asksForAppleTV == true && before.status == "On · HDMI 1" && before.nowPlaying == nil)
        choices.set(1, for: "tv1")
        let after = MediaPopoverState(row, power: row.bridgePower.map { .init($0) }, choices: choices)
        #expect(after.status == "Playing · Apple TV" && after.screen?.mark == .appleTV && after.nowPlaying != nil && after.inputs?.appleTV == 1)
        // A name that says so counts more than an old choice.
        choices.set(2, for: "tv1")
        let named = try self.row(box(.playing), tv(input: 1))
        #expect(MediaPopoverState(named, choices: choices).status == "Playing · Apple TV" && MediaPopoverState(named, choices: choices).inputs?.asksForAppleTV == false)
    }

    @Test func aChoiceIsKeptOnThisDevice() throws {
        let name = "TelevisionTests"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        TelevisionInputChoices(defaults: defaults).set(3, for: "tv1")
        #expect(TelevisionInputChoices(defaults: defaults).choices == ["tv1": 3])
    }

    // MARK: T6 The Input menu

    @Test func theMenuLeavesOutHiddenInputsButNotTheCurrentOne() throws {
        #expect(state(try row(box(), tv())).inputs?.choices.map(\.id) == [1, 2])
        #expect(state(try row(box(), tv(input: 3))).inputs?.choices.map(\.id) == [1, 2, 3])
    }

    @Test func twoInputsWithOneNameSayTheirPort() throws {
        var television = tv()
        television.inputs[1].name = "Apple TV"
        let state = state(try row(box(.playing), television))
        #expect(state.inputs?.choices.map(\.title) == ["Apple TV · HDMI 1", "Apple TV · HDMI 2"] && state.status == "Playing · Apple TV")
        #expect(TelevisionInput.port("HDMI2") == "HDMI 2" && TelevisionInput.port("AirPlay") == "AirPlay")
    }

    @Test func aChangeShowsAsAskedAndGoesBackWhenRefused() throws {
        let row = try row(box(.playing), tv())
        let switching = MediaPopoverState(row, asked: .init(input: 2))
        #expect(switching.inputs?.current == 2 && switching.inputs?.canPick == false && switching.power?.pending == true)
        let turningOff = MediaPopoverState(row, asked: .init(power: false))
        #expect(turningOff.power?.isOn == false && turningOff.power?.pending == true)
        let refused = MediaPopoverState(row, asked: .init(failed: true))
        #expect(refused.inputs?.current == 1 && refused.power?.isOn == true && refused.power?.failed == true && refused.power?.pending == false)
    }

    @Test(arguments: [TelevisionChange.power(false), .input(2)])
    func aRefusedChangeSaysSoAndGoesBack(change: TelevisionChange) async throws {
        var refusing = tv()
        refusing.answers = false
        let store = SampleHomeStore(room: room([], [refusing], [])), request = TelevisionRequest()
        let row = try row(box(.playing), tv())
        func shown() -> MediaPopoverState { MediaPopoverState(row, asked: request.asked, choices: TelevisionInputChoices(defaults: nil)) }
        let asking = Task { await request.change(change, of: "tv1", in: store) }
        while !request.asked.pending { await Task.yield() }
        #expect(change == .input(2) ? shown().inputs?.current == 2 : shown().power?.isOn == false)
        // Another one waits its turn.
        #expect(await !request.change(.input(3), of: "tv1", in: store))
        #expect(await !asking.value)
        #expect(request.asked == .init(failed: true) && request.asked.failure == "The TV didn’t respond.")
        #expect(shown().inputs?.current == 1 && shown().power?.isOn == true && shown().power?.pending == false)
        // The next one that lands clears the line.
        let working = SampleHomeStore(room: room([], [tv()], []))
        #expect(await request.change(change, of: "tv1", in: working))
        #expect(request.asked == .init() && request.asked.failure == nil)
    }

    @Test func aTelevisionWithReadOnlyPowerLeavesTheAppleTVsButton() throws {
        var television = tv()
        television.canSwitch = false
        #expect(state(try row(box(), television)).power?.target == .bridge("tv"))
    }

    @Test func onlyATelevisionWithNothingButPowerSwitchesWithATap() throws {
        var television = tv(input: nil)
        #expect(try #require(rows([], [television]).first).tapOpensTelevision)
        television.inputs = []
        #expect(try !#require(rows([], [television]).first).tapOpensTelevision)
        #expect(try row(box(), television).tapOpensTelevision)
        #expect(try #require(rows([pod("left")], [television]).first).tapOpensTelevision)
        television.answers = false
        #expect(try #require(rows([], [television]).first).tapOpensTelevision)
        #expect(try !#require(rows([box()], []).first).tapOpensTelevision)
    }

    @Test func onlyARoomWithAnAppleTVAsksForItsInput() throws {
        var television = tv(input: 2)
        television.inputs[0].name = "HDMI 1"
        #expect(state(try row(box(), television)).inputs?.asksForAppleTV == true)
        #expect(state(try #require(rows([pod("left")], [television]).first)).inputs?.asksForAppleTV == false)
    }

    // MARK: T12 Home Usage

    @Test(arguments: [true, false])
    func homeUsageKeepsItsOwnDevices(hasBox: Bool) {
        let bridged = (hasBox ? [box()] : []) + [pod("left"), pod("right")]
        func usage(_ televisions: [RoomTelevision]) -> [HomeUsageDevice] {
            HomeUsageDevice.make([room(devices([tv()]), televisions, bridged)], choices: { _ in RoomChoices() }, saved: { _ in SavedState() })
        }
        let now = usage([tv()])
        #expect(now.map(\.name) == (hasBox ? ["tv"] : ["Den TV", "left", "right"]))
        #expect(now.map(\.id) == usage([]).map(\.id) && now.map(\.subject) == usage([]).map(\.subject))
    }

    // MARK: T7, T10 No response

    @Test func aTelevisionThatDoesntAnswerNeverLooksOn() throws {
        var unreachable = tv(), silent = tv(), unsaid = tv()
        (unreachable.reachable, silent.answers, unsaid.power) = (false, false, nil)
        for television in [unreachable, silent, unsaid] {
            // The Apple TV's own power button, and its power doesn't light the icon either.
            let idle = state(try row(box(.idle), television))
            #expect(!idle.lit && idle.screen == .init(isOn: false, mark: nil) && idle.inputs == nil && idle.power?.target == .bridge("tv"))
            let playing = state(try row(box(.playing), television))
            #expect(playing.lit && playing.playing && playing.screen?.isOn == false && playing.status == "Playing · Apple TV" && playing.nowPlaying != nil)
            #expect(state(try row(box(power: "off"), television)).status == "Off")
            #expect(state(try row(box(.idle), television, speaker: .playing)).status == "Playing on HomePods")
            // On its own, with "on" and "playing" left behind.
            var alone = try #require(rows([], [television]).first)
            alone.mediaPlaying = true
            #expect(state(alone).status == "No Response" && !state(alone).lit && !state(alone).playing && state(alone).power == nil)
        }
    }

    @Test func onlyAnAnswerCounts() {
        let id = UUID(), start = Date(timeIntervalSince1970: 0)
        var answers = TelevisionAnswers()
        #expect(!answers.answers(id))
        // Its input or its name isn't its power.
        answers.heard(id, isPower: false, at: start)
        #expect(!answers.answers(id))
        answers.heard(id, isPower: true, at: start)
        #expect(answers.answers(id))
        // It answered after this one was asked.
        answers.silent(id, asked: start - 5)
        #expect(answers.answers(id))
        // Its power fails, whether its input came just before or just after.
        answers.heard(id, isPower: false, at: start + 6)
        answers.silent(id, asked: start + 5)
        #expect(!answers.answers(id))
        answers.heard(id, isPower: false, at: start + 7)
        #expect(!answers.answers(id))
        answers.heard(id, isPower: true, at: start + 20)
        #expect(answers.answers(id))
        answers.lost(id)
        #expect(!answers.answers(id))
    }

    // MARK: T13 The sample home

    @Test(arguments: zip(SampleTelevision.State.allCases, ["Playing · Apple TV", "Paused · Apple TV", "On · Game Console", "On", "Off · Playing on HomePods", "Off",
                                                           "Off", "Playing · Apple TV", "On · HDMI 1", "Playing"]))
    func eachSampleState(sample: SampleTelevision.State, status: String) throws {
        let devices = SampleTelevision.feed([box(.playing, id: "sample-tv"), pod("sample-left"), pod("sample-right")], sample)
        #expect(state(try #require(rows(devices, [SampleTelevision.television(sample)]).first)).status == status)
    }

    @Test func aSampleChangeLands() async throws {
        let store = SampleHomeStore(room: room([], [tv()], []))
        #expect(await store.setTelevision("tv1", .input(2)))
        #expect(await store.setTelevision("tv1", .power(false)))
        #expect(store.room?.televisions.first?.inputID == 2 && store.room?.televisions.first?.power == false)
        #expect(await !store.setTelevision("other", .power(true)))
    }

    @Test func everySymbolIsInTheSDK() {
        let kinds: [TelevisionInput.Kind] = [.homeScreen, .tuner, .hdmi, .airPlay, .app, .other]
        let speakers = [Device.MediaHardware.homePod, .homePodMini, .airPlay].map { $0.symbol + ".fill" }
        for symbol in kinds.map({ TelevisionInput(id: 1, name: "", kind: $0).symbol }) + speakers + ["gamecontroller.fill", "apple.logo"] {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol)")
        }
    }

    // MARK: Helpers

    private func state(_ device: Device) -> MediaPopoverState {
        MediaPopoverState(device, power: device.bridgePower.map { .init($0) }, choices: TelevisionInputChoices(defaults: nil))
    }

    private func tv(_ id: String = "tv1", power: Bool = true, input: Int? = 1) -> RoomTelevision {
        RoomTelevision(id: id, name: "Den TV", reachable: true, power: power, canSwitch: true, inputs: [
            .init(id: 1, name: "Apple TV", port: "HDMI 1", kind: .hdmi), .init(id: 2, name: "Game Console", port: "HDMI 2", kind: .hdmi),
            .init(id: 3, name: "HDMI 3", kind: .hdmi, isShown: false),
        ], inputID: input, canPickInput: true)
    }

    /// Apple Home's own rows for the televisions.
    private func devices(_ televisions: [RoomTelevision]) -> [Device] {
        televisions.map { Device(id: "a\($0.id.dropFirst(2))-media", name: "Den TV", kind: .television, reachable: $0.reachable,
                                 channels: [Channel(id: $0.id, name: "TV", isOn: $0.power == true)]) }
    }

    private func room(_ media: [Device], _ televisions: [RoomTelevision], _ bridged: [MediaBridgeDevice]) -> RoomSnapshot {
        let room = RoomSnapshot(id: "1", name: "Den", sensors: [], scenes: [], lights: [], air: [], media: media, televisions: televisions)
        return MediaBridgeRooms.merging(bridged, into: [room], connected: true)[0]
    }

    private func rows(_ bridged: [MediaBridgeDevice], _ televisions: [RoomTelevision]) -> [Device] {
        RoomArrangement.arrange(room(devices(televisions), televisions, bridged), RoomChoices()).media
    }

    private func row(_ box: MediaBridgeDevice, _ television: RoomTelevision, speaker: MediaPlayback.State = .idle) throws -> Device {
        try #require(rows([box, pod("left", speaker), pod("right")], [television]).first)
    }

    private func box(_ state: MediaPlayback.State = .idle, power: String = "on", id: String = "tv") -> MediaBridgeDevice {
        bridged(id, .appleTV, state, power)
    }

    private func pod(_ id: String, _ state: MediaPlayback.State = .idle) -> MediaBridgeDevice { bridged(id, .homePod, state, nil) }

    private func bridged(_ id: String, _ hardware: Device.MediaHardware, _ state: MediaPlayback.State, _ power: String?) -> MediaBridgeDevice {
        MediaBridgeDevice(id: id, name: id, hardware: hardware, reachable: true, state: state, mediaKind: nil, appName: nil, title: id, secondLine: nil,
                          position: nil, length: nil, readAt: 100, roomName: "Den", power: power, volume: 40)
    }
}
