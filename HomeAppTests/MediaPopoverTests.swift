import Foundation
import Testing
@testable import HomeApp

/// 21 - Apple TV and HomePod Popover: the icon's power (A2), and the title, status line and what's
/// playing in each state (A4). Everything uses made-up devices.
@MainActor
struct MediaPopoverTests {
    // MARK: A2 Power

    @Test func aTapAsksForTheOtherState() {
        #expect(MediaPopoverState.Power(BridgePower(bridgeID: "tv", isOn: true)).request == false)
        #expect(MediaPopoverState.Power(BridgePower(bridgeID: "tv", isOn: false)).request == true)
    }

    @Test func aPendingChangeShowsTheStateAskedFor() throws {
        let row = try tv(state: .playing, power: "on")
        let state = state(row, pending: false)
        #expect(state.power?.pending == true)
        #expect(state.power?.isOn == false)
        #expect(!state.lit)
        // The TV hasn't reported yet: its own show isn't the HomePods'.
        #expect(state.status == "Off · HomePods")
        #expect(state.nowPlaying == nil)
        #expect(!state.playing)

        // The same with the HomePods playing too, as the TV's sound.
        let withSound = self.state(try tv(state: .playing, power: "on", speakers: .playing), pending: false)
        #expect(withSound.status == "Off · HomePods")
        #expect(withSound.nowPlaying == nil)
        #expect(!withSound.playing)

        let settled = self.state(row)
        #expect(settled.power?.pending == false)
        #expect(settled.lit)
    }

    @Test func aFailedChangeKeepsTheReportedState() throws {
        let state = state(try tv(state: .playing, power: "on"), failed: true)
        #expect(state.power?.failed == true)
        #expect(state.power?.isOn == true)
        #expect(state.power?.pending == false)
        #expect(state.status == "Playing · HomePods")
        #expect(self.state(try tv(state: .playing, power: "on")).power?.failed == false)
    }

    @Test func onlyATVTheMacCanSwitchHasPower() throws {
        #expect(state(try tv(state: .playing, power: nil)).power == nil)
        #expect(state(try tv(state: .playing, power: "on", connected: false)).power == nil)
        #expect(state(speaker(state: .playing).row(bridgeConnected: true)).power == nil)
    }

    // MARK: A4 Title and status line

    @Test(arguments: [(MediaPlayback.State.playing, "Playing · HomePods", true),
                      (.paused, "Paused · HomePods", true),
                      (.idle, "Not Playing · HomePods", false),
                      (.unavailable, "Playback Status Unavailable · HomePods", false)])
    func aTVThatsOn(playback: MediaPlayback.State, status: String, showsPlayback: Bool) throws {
        let state = state(try tv(state: playback, power: "on"))
        #expect(state.name == "Apple TV")
        #expect(state.status == status)
        #expect((state.nowPlaying?.title == "tv") == showsPlayback)
        #expect((state.nowPlaying != nil) == showsPlayback)
        #expect(state.lit)
        #expect(state.playing == (playback == .playing))
    }

    @Test func aTVThatsOff() throws {
        for playback in [MediaPlayback.State.idle, .paused] {
            let state = state(try tv(state: playback, power: "off"))
            #expect(state.status == "Off · HomePods")
            #expect(state.nowPlaying == nil)
            #expect(!state.lit)
            #expect(!state.playing)
        }
        let alone = state(bridged("tv", .appleTV, power: "off").row(bridgeConnected: true))
        #expect(alone.status == "Off")
    }

    @Test func aTVThatsOffWithItsHomePodsPlaying() throws {
        let state = state(try tv(state: .idle, power: "off", speakers: .playing))
        #expect(state.name == "Apple TV")
        #expect(state.status == "Off · Playing on HomePods")
        #expect(state.nowPlaying?.title == "left")
        #expect(state.power?.isOn == false)
        #expect(!state.lit)
        #expect(state.playing)
        // Turning it on while they play keeps their song.
        let pending = self.state(try tv(state: .idle, power: "off", speakers: .playing), pending: true)
        #expect(pending.status == "Playing · HomePods")
        #expect(pending.nowPlaying?.title == "left")
        #expect(pending.lit)
    }

    @Test func withoutPowerControlTheIconIsVioletWhilePlaying() throws {
        #expect(state(try tv(state: .playing, power: nil)).lit)
        #expect(!state(try tv(state: .paused, power: nil)).lit)
        let speaker = state(speaker(state: .playing).row(bridgeConnected: true))
        #expect(speaker.name == "left")
        #expect(speaker.status == "Playing")
        #expect(speaker.lit)
    }

    @Test func unreachableStatesReadAlone() throws {
        let away = state(try tv(state: .playing, power: "on", connected: false))
        #expect(away.name == "Apple TV")
        #expect(away.status == "Mac mini not reachable")
        #expect(away.nowPlaying == nil)
        #expect(!away.lit)
        let gone = state(bridged("tv", .appleTV, state: .playing, reachable: false).row(bridgeConnected: true))
        #expect(gone.status == "No Response")
        #expect(gone.nowPlaying == nil)
    }

    @Test func homeKitOnlyDevicesKeepTheirNameAndStatus() {
        var tv = Device(id: "tv", name: "Sample TV", kind: .television, reachable: true, channels: [], subtitle: "HomePods")
        #expect(state(tv).name == "Sample TV")
        #expect(state(tv).status == "Playback Status Unavailable · HomePods")
        #expect(!state(tv).lit)
        tv.mediaPlaying = true
        #expect(state(tv).status == "Playing · HomePods")
        #expect(state(tv).lit)
        tv.reachable = false
        #expect(state(tv).status == "No Response")
        #expect(!state(tv).lit)
    }

    @Test func nothingToShowLeavesNoEmptyBlock() {
        let blank = MediaBridgeDevice(id: "tv", name: "Old Name", hardware: .appleTV, reachable: true, state: .playing,
                                      mediaKind: nil, appName: nil, title: nil, secondLine: nil, position: nil,
                                      length: nil, readAt: 100, power: "on")
        let state = state(blank.row(bridgeConnected: true))
        #expect(state.status == "Playing")
        #expect(state.nowPlaying == nil)
    }

    // MARK: Helpers

    private func state(_ device: Device, pending: Bool? = nil, failed: Bool = false) -> MediaPopoverState {
        MediaPopoverState(device, power: device.bridgePower.map { .init($0, pending: pending, failed: failed) })
    }

    /// The room card's row for an Apple TV with two HomePods folded into it.
    private func tv(state: MediaPlayback.State, power: String?, speakers: MediaPlayback.State = .idle,
                    connected: Bool = true) throws -> Device {
        let room = RoomSnapshot(id: "1", name: "Den", sensors: [], scenes: [], lights: [], air: [], media: [])
        let merged = MediaBridgeRooms.merging([bridged("tv", .appleTV, state: state, power: power),
                                               speaker(state: speakers), bridged("right", .homePod)],
                                              into: [room], connected: connected)
        return try #require(RoomArrangement.arrange(merged[0], RoomChoices()).media.first)
    }

    private func speaker(state: MediaPlayback.State) -> MediaBridgeDevice { bridged("left", .homePod, state: state) }

    /// Its title is its ID, so a test can tell whose playback shows.
    private func bridged(_ id: String, _ hardware: Device.MediaHardware, state: MediaPlayback.State = .idle,
                         power: String? = nil, reachable: Bool = true) -> MediaBridgeDevice {
        MediaBridgeDevice(id: id, name: hardware == .appleTV ? "Old Room" : id, hardware: hardware, reachable: reachable,
                          state: state, mediaKind: nil, appName: nil, title: id, secondLine: nil, position: nil,
                          length: nil, readAt: 100, roomName: "Den", power: power)
    }
}
