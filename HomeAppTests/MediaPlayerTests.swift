import SwiftUI
import Testing
@testable import HomeApp

/// 21b - Closer to Apple Home: what the player offers (B2), where its commands go (B3), old and new
/// bridges and apps together (B5), and changes on their way. Everything uses made-up devices.
@MainActor
struct MediaPlayerTests {
    // MARK: B2 Only what's offered

    @Test func theMainButtonFollowsTheStateAndWhatsOffered() {
        #expect(transport(["play", "pause"]).main == .pause)
        #expect(transport(["play", "pause"], state: .paused).main == .play)
        #expect(transport(["pause", "stop"]).main == .pause)
        #expect(transport(["stop"]).main == .stop)
        #expect(transport(["play"]).main == nil)
        #expect(transport(["pause", "stop"], state: .paused).main == nil)
        #expect(transport([]).isEmpty)
    }

    @Test func skipsFollowTheMedia() {
        let both = ["skipBackward", "skipForward", "previous", "next"]
        #expect(sides(both, kind: "video") == [.skipBackward, .skipForward])
        #expect(sides(both, kind: "tv") == [.skipBackward, .skipForward])
        #expect(sides(both, kind: nil) == [.skipBackward, .skipForward])
        #expect(sides(both, kind: "music") == [.previous, .next])
        // Only the other pair is offered: a podcast that calls itself music.
        #expect(sides(["skipBackward", "skipForward"], kind: "music") == [.skipBackward, .skipForward])
        #expect(sides(["previous", "next"], kind: "video") == [.previous, .next])
        // Never half of each.
        #expect(sides(["skipForward", "previous"], kind: "video") == [nil, .skipForward])
        #expect(sides([], kind: "video") == [nil, nil])
    }

    @Test func liveVolumeAndArtworkShowOnlyWhenReported() throws {
        let full = try row([tv(controls: ["pause"], live: true, volume: 40, artwork: "key")])
        let state = state(full)
        #expect(state.nowPlaying?.live == true)
        #expect(state.nowPlaying?.artwork == "key")
        #expect(state.volume == MediaVolume(targets: [.init(id: "tv", level: 40)]))

        let bare = self.state(try row([tv()]))
        #expect(bare.nowPlaying?.live == false)
        #expect(bare.nowPlaying?.artwork == nil)
        #expect(bare.volume == nil)
        #expect(bare.transport?.isEmpty == true)
    }

    @Test func aTVWithNoVolumeSetsItsHomePods() throws {
        let speakers = [speaker("left", volume: 30), speaker("right", volume: 41)]
        let volume = try #require(state(try row([tv()] + speakers)).volume)
        #expect(volume.targets.map(\.id) == ["left", "right"])
        #expect(volume.level == 36)
        // Its own volume comes first.
        #expect(state(try row([tv(volume: 12)] + speakers)).volume?.targets.map(\.id) == ["tv"])
        // A speaker that can't be set is left out.
        #expect(state(try row([tv(), speaker("left", volume: nil), speaker("right", volume: 41)])).volume?.targets.map(\.id) == ["right"])
        #expect(state(try row([tv(), speaker("left", volume: nil)])).volume == nil)
    }

    @Test func offAndNotPlayingShowNoPlayer() throws {
        for device in [tv(state: .idle, controls: ["play"], volume: 40), tv(state: .paused, power: "off", controls: ["play"], volume: 40)] {
            let state = state(try row([device, speaker("left", volume: 30)]))
            #expect(state.nowPlaying == nil)
            #expect(state.transport == nil)
            #expect(state.volume == nil)
        }
    }

    @Test func buttonsShowEvenWithNoTitle() throws {
        let device = MediaBridgeDevice(id: "tv", name: "Old Name", hardware: .appleTV, reachable: true, state: .playing,
                                       mediaKind: nil, appName: nil, title: nil, secondLine: nil, position: nil,
                                       length: nil, readAt: 100, roomName: "Den", controls: ["pause"])
        #expect(state(try row([device])).transport?.main == .pause)
    }

    // MARK: B3 Commands go to what's shown

    @Test func theTVsOwnPlaybackIsControlledOnTheTV() throws {
        let state = state(try row([tv(controls: ["pause"]), speaker("left", state: .playing, controls: ["stop"], volume: 30)]))
        #expect(state.nowPlaying?.source == .init(id: "tv", hardware: .appleTV))
        #expect(state.transport?.main == .pause)
    }

    @Test(arguments: ["off", "on"])
    func aHomePodsPlaybackIsControlledOnTheHomePod(power: String) throws {
        let state = state(try row([
            tv(state: power == "off" ? .idle : .paused, power: power, controls: ["play"], volume: 80),
            speaker("left", state: .playing, kind: "music", controls: ["pause", "previous", "next"], volume: 30)
        ]))
        #expect(state.nowPlaying?.source == .init(id: "left", hardware: .homePod))
        #expect(state.transport?.main == .pause)
        #expect(state.transport?.back == .previous)
        #expect(state.volume?.targets == [.init(id: "left", level: 30)])
    }

    /// Pausing the HomePods from the TV's popover keeps their player, so Play resumes them.
    @Test(arguments: ["off", "on"])
    func aHomePodPausedInThePopoverStaysThere(power: String) throws {
        func row(_ speakerState: MediaPlayback.State, tv tvState: MediaPlayback.State = .paused) throws -> Device {
            try self.row([
                tv(state: power == "off" ? .idle : tvState, power: power, controls: ["play", "pause"]),
                speaker("left", state: speakerState, kind: "music", controls: ["play", "pause"], volume: 30)
            ])
        }
        let held = state(try row(.paused).holding("left"))
        #expect(held.nowPlaying?.source?.id == "left")
        #expect(held.transport?.main == .play)
        #expect(held.volume?.targets.map(\.id) == ["left"])
        #expect(!held.playing)
        #expect(held.status == (power == "off" ? "Off · Paused on HomePod" : "Paused · HomePod"))
        // Opened after the pause, or once the HomePod has nothing: the TV's own.
        #expect(state(try row(.paused).holding(nil)).nowPlaying?.source?.id == (power == "off" ? nil : "tv"))
        #expect(state(try row(.idle).holding("left")).nowPlaying?.source?.id != "left")
        // The TV starting to play takes over.
        if power == "on" {
            #expect(state(try row(.paused, tv: .playing).holding("left")).nowPlaying?.source?.id == "tv")
        }
    }

    // MARK: B5 Old and new together

    @Test func anOldBridgeMeansNoControls() throws {
        let old = try decode(#"{"id":"tv","name":"TV","hardware":"appleTV","reachable":true,"state":"playing","title":"Sample","readAt":1}"#)
        let playback = try #require(old.row(bridgeConnected: true).bridgePlayback)
        #expect(playback.controls.isEmpty)
        #expect(!playback.live)
        #expect(playback.volume == nil && playback.artwork == nil)
        #expect(playback.title == "Sample")
    }

    @Test func aNewerBridgesFieldsAndMessagesAreIgnored() throws {
        let device = try decode(#"""
        {"id":"tv","name":"TV","hardware":"appleTV","reachable":true,"state":"playing","readAt":1,"live":null,
         "volume":37.6,"artwork":"key","controls":["pause","warpSpeed","next"],"somethingNew":{"a":[1]}}
        """#)
        let playback = try #require(device.row(bridgeConnected: true).bridgePlayback)
        #expect(playback.controls == [.pause, .next])
        #expect(playback.volume == 38)
        // The client skips a message it can't read, as an older app does with this one's.
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MediaBridgeMessage.self, from: Data(#"{"type":"somethingNew","id":"tv"}"#.utf8))
        }
        // No controls at all, from a device the Mac can't reach.
        let gone = try decode(#"{"id":"tv","name":"TV","hardware":"appleTV","reachable":false,"state":"idle","readAt":1,"controls":null,"volume":null}"#)
        #expect(gone.row(bridgeConnected: true).bridgePlayback?.controls.isEmpty == true)
    }

    @Test func requestsAndRepliesMatchTheBridge() throws {
        func fields(_ request: MediaBridgePlayerRequest) throws -> NSDictionary {
            try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary)
        }
        #expect(try fields(.command(.skipForward, to: "tv")) == ["type": "command", "id": "tv", "command": "skipForward"])
        #expect(try fields(.volume(140, of: "tv")) == ["type": "volume", "id": "tv", "level": 100])
        #expect(try fields(.artwork(of: "tv")) == ["type": "artwork", "id": "tv"])

        let picture = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data(#"{"type":"artwork","id":"tv","artwork":"key","data":"AQID"}"#.utf8))
        guard case .artwork("tv", "key", let data) = picture else { Issue.record("Unexpected message"); return }
        #expect(data == Data([1, 2, 3]))
        let none = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data(#"{"type":"artwork","id":"tv","artwork":null,"data":null}"#.utf8))
        guard case .artwork("tv", nil, nil) = none else { Issue.record("Unexpected message"); return }
        let failure = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data(#"{"type":"commandError","id":"tv","command":"pause"}"#.utf8))
        guard case .commandError("tv") = failure else { Issue.record("Unexpected message"); return }
    }

    // MARK: Changes on their way

    @Test func playAndPauseWaitForTheNewState() {
        var requests = MediaPlayerRequests()
        let playing = tv().row(bridgeConnected: true).bridgePlayback, paused = tv(state: .paused).row(bridgeConnected: true).bridgePlayback
        do { let began = requests.begin(.pause, on: "tv"); #expect(began) }
        do { let began = requests.begin(.pause, on: "tv"); #expect(!began) }
        requests.reported(playing, from: "tv", sending: false)
        #expect(requests.pending["tv"] == .pause)
        requests.reported(paused, from: "tv", sending: false)
        #expect(requests.pending.isEmpty)
        // Its late timeout, and another device's failure, leave it alone.
        requests.expire(.pause, on: "tv")
        requests.fail("other")
        #expect(requests.failed == ["other"])

        do { let began = requests.begin(.play, on: "tv"); #expect(began) }
        requests.expire(.play, on: "tv")
        #expect(requests.failed.contains("tv"))
        do { let began = requests.begin(.skipForward, on: "tv"); #expect(began) }
        #expect(requests.pending.isEmpty)
        #expect(!requests.failed.contains("tv"))
        do { let began = requests.begin(.pause, on: "tv"); #expect(began) }
        requests.disconnect()
        #expect(requests.pending.isEmpty)
        #expect(requests.failed.contains("tv"))
    }

    @Test func aDraggedVolumeHoldsUntilTheDeviceReportsIt() {
        var requests = MediaPlayerRequests()
        let volume = MediaVolume(targets: [.init(id: "left", level: 30), .init(id: "right", level: 40)])
        #expect(requests.shown(volume).level == 35)
        requests.hold(60, on: "left")
        requests.hold(60, on: "right")
        #expect(requests.shown(volume).level == 60)
        // An earlier step's report, and any report while changes still go out, don't move it.
        requests.reported(speaker("left", volume: 45).row(bridgeConnected: true).bridgePlayback, from: "left", sending: false)
        requests.reported(speaker("left", volume: 60).row(bridgeConnected: true).bridgePlayback, from: "left", sending: true)
        #expect(requests.volumes["left"] == 60)
        requests.reported(speaker("left", volume: 59).row(bridgeConnected: true).bridgePlayback, from: "left", sending: false)
        #expect(requests.volumes == ["right": 60])
        // One that rounds elsewhere goes back to its own level.
        requests.release(55, on: "right")
        #expect(requests.volumes == ["right": 60])
        requests.release(60, on: "right")
        #expect(requests.shown(volume) == volume)
        #expect(requests.failed.isEmpty)
        requests.hold(70, on: "left")
        requests.fail("left")
        #expect(requests.shown(volume) == volume)
        #expect(requests.failed == ["left"])
    }

    @Test func theLastDraggedLevelAlwaysGoesOut() {
        var requests = MediaPlayerRequests()
        requests.hold(40, on: "tv")
        #expect(requests.unsent(on: "tv", after: nil) == 40)
        requests.hold(48, on: "tv")
        requests.hold(55, on: "tv")
        #expect(requests.unsent(on: "tv", after: 40) == 55)
        #expect(requests.unsent(on: "tv", after: 55) == nil)
        requests.fail("tv")
        #expect(requests.unsent(on: "tv", after: 40) == nil)
    }

    @Test func artworkIsKeptOnlyForTheOpenPopoversItem() {
        var artwork = MediaArtworkRequests()
        let first = UUID(), second = UUID(), data = Data([1])
        // Nobody asked.
        var retry = artwork.received(id: "tv", key: "a", data: data)
        #expect(!retry)
        #expect(artwork.picture == nil)

        var ask = artwork.open(.init(id: "tv", key: "a"), for: first)
        #expect(ask)
        // Another device's, or an earlier item's.
        retry = artwork.received(id: "left", key: "a", data: data)
        #expect(!retry)
        retry = artwork.received(id: "tv", key: "old", data: data)
        #expect(!retry)
        #expect(artwork.picture == nil)
        retry = artwork.received(id: "tv", key: "a", data: data)
        #expect(!retry)
        let shown = artwork.picture
        #expect(shown?.data == data)
        ask = artwork.open(.init(id: "tv", key: "a"), for: first)
        #expect(!ask)

        // The next track with the same picture is still a new picture to show.
        ask = artwork.open(.init(id: "tv", key: "b"), for: first)
        #expect(ask)
        retry = artwork.received(id: "tv", key: "b", data: data)
        #expect(!retry)
        #expect(artwork.picture != shown)

        // Another popover opened first: the closing one leaves it alone.
        ask = artwork.open(.init(id: "left", key: "c"), for: second)
        artwork.close(for: first)
        #expect(artwork.wanted?.id == "left")
        // Not ready: one more try, then none.
        retry = artwork.received(id: "left", key: "c", data: nil)
        #expect(retry)
        retry = artwork.received(id: "left", key: "c", data: nil)
        #expect(!retry)
        // The Mac came back: ask again.
        artwork.disconnect()
        ask = artwork.open(.init(id: "left", key: "c"), for: second)
        #expect(ask)
        artwork.close(for: second)
        #expect(artwork == MediaArtworkRequests())
    }

    // MARK: 21c Long titles

    /// A long title scrolls on one line, as in Apple Home, and wraps at accessibility text sizes.
    @Test func aLongTitleStaysOnOneLine() throws {
        func height(_ title: String, _ size: DynamicTypeSize) throws -> CGFloat {
            let playback = try #require(MediaBridgeDevice(
                id: "tv", name: "Old Name", hardware: .appleTV, reachable: true, state: .playing, mediaKind: "video",
                appName: "TV", title: title, secondLine: nil, position: nil, length: nil, readAt: 100,
                roomName: "Den").row(bridgeConnected: true).bridgePlayback)
            return UIHostingController(rootView: RoomNowPlaying(playback: playback).dynamicTypeSize(size))
                .sizeThatFits(in: CGSize(width: 332, height: 1000)).height
        }
        let long = "How We Restored an Old Wooden Sailboat and Took It Around the Lake"
        #expect(try height(long, .large) == height("Boat", .large))
        #expect(try height(long, .accessibility1) > height("Boat", .accessibility1))
    }

    /// iOS would move "Wooden" down to join a last word on its own. Measured from the drawn text.
    @Test func theDetailFillsItsFirstLine() throws {
        let filled = "How We Restored Our Grandpa’s Old Wooden", width: CGFloat = 332
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        func measure(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        try #require(measure(filled) < width && measure(filled + " Sailboat") > width)

        let playback = try #require(MediaBridgeDevice(
            id: "tv", name: "Old Name", hardware: .appleTV, reachable: true, state: .playing, mediaKind: "video",
            appName: nil, title: nil, secondLine: filled + " Sailboat", position: nil, length: nil, readAt: 100,
            roomName: "Den").row(bridgeConnected: true).bridgePlayback)
        let host = UIHostingController(rootView: RoomNowPlaying(playback: playback)
            .frame(width: width, alignment: .leading).background(.white).environment(\.colorScheme, .light))
        host.safeAreaRegions = []
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: host.sizeThatFits(in: CGSize(width: width, height: 1000)))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try #require(UIGraphicsImageRenderer(bounds: window.bounds, format: format)
            .image { host.view.layer.render(in: $0.cgContext) }.cgImage)
        var pixels = [UInt8](repeating: 255, count: image.width * image.height)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                                             bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let widest = pixels.indices.filter { pixels[$0] < 190 }.map { $0 % image.width }.max() ?? 0
        #expect(CGFloat(widest) > measure(filled) - 6)
    }

    // MARK: 21d The popover on iPhone

    /// The popover gets the height it needs wherever the icon is, and leaves the icon only when it
    /// must. A made-up iPhone's safe area.
    @Test func thePopoverGetsItsHeightWhereverTheIconIs() {
        let screen = CGRect(x: 0, y: 60, width: 400, height: 780)
        func place(_ y: CGFloat, _ height: CGFloat) -> CGRect {
            MediaPopoverAnchor.rect(for: CGRect(x: 250, y: y, width: 58, height: 58), in: screen, height: height)
        }
        for y in stride(from: CGFloat(60), through: 780, by: 20) {
            let anchor = place(y, 660)
            #expect(max(anchor.minY - screen.minY, screen.maxY - anchor.maxY) >= 659, "icon at \(y)")
            #expect(screen.contains(anchor) && anchor.minX == 250)
        }
        // Room beside the icon: it stays on it.
        #expect(place(60, 660).height == 58)
        #expect(place(760, 660).height == 58)
        // Lower half opens upward, upper half downward, moved just enough.
        #expect(place(500, 660).minY == 720)
        #expect(place(300, 660).minY == 180)
        #expect(place(500, 330).height == 58)
        // Taller than the screen: all of it.
        #expect(place(500, 2000).minY == screen.maxY)
        #expect(place(300, 2000).minY == screen.minY)
    }

    /// The real popover, opened from an icon near the top, middle and bottom of the screen: all of
    /// the player shows, and none of it leaves the safe area.
    @Test(arguments: [0.05, 0.3, 0.5, 0.7, 0.93])
    func theOpenPopoverShowsAllOfThePlayer(place: Double) async throws {
        let device = MediaBridgeDevice(
            id: "tv", name: "Old Name", hardware: .appleTV, reachable: true, state: .playing, mediaKind: "video",
            appName: "TV", title: "Sample Show", secondLine: "Season 2, Episode 4", position: 400, length: 1300,
            readAt: 100, roomName: "Den", power: "on",
            controls: ["play", "pause", "skipBackward", "skipForward"], volume: 38, artwork: "sample-show")
        let shown = try row([device, speaker("left", volume: 30)])
        // With the room, so the Automations row counts too.
        let room = DeviceRoomContext(room: RoomSnapshot(id: "1", name: "Den", sensors: [], scenes: [], lights: [], air: [], media: []),
                                     choices: RoomChoices(), write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in },
                                     setRelay: { _, _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: GeometryReader { space in
            RoomAccessoryShortcut(device: shown, roomName: "Den", writing: false, initiallyShowingDetails: true) { _ in }
                .position(x: space.size.width * 0.7, y: space.size.height * place)
                .environment(\.deviceRoom, room)
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKeyAndVisible()
        }

        // Until it's up and has stopped changing size.
        var popover = CGRect.zero
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(200))
            guard let view = host.presentedViewController?.view, view.window != nil else { continue }
            let frame = view.convert(view.bounds, to: nil)
            if frame == popover, frame.height > 0 { break }
            popover = frame
        }
        try #require(popover.height > 0)
        let needed = UIHostingController(rootView: MediaPopover(device: shown)
            .popoverContent(width: 380, padding: 24, fitsHeight: false).environment(\.deviceRoom, room))
            .sizeThatFits(in: CGSize(width: popover.width, height: 5000)).height
        #expect(popover.height >= needed - 1)
        // Not squeezed beside the icon either.
        #expect(popover.width >= min(380, window.bounds.width - 40))
        #expect(window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: -1, dy: -1).contains(popover))
    }

    // MARK: Helpers

    private func decode(_ json: String) throws -> MediaBridgeDevice {
        try JSONDecoder().decode(MediaBridgeDevice.self, from: Data(json.utf8))
    }

    private func transport(_ controls: [String], state: MediaPlayback.State = .playing, kind: String? = "video") -> MediaTransport {
        MediaTransport(tv(state: state, kind: kind, controls: controls).row(bridgeConnected: true).bridgePlayback!)
    }

    private func sides(_ controls: [String], kind: String?) -> [MediaCommand?] {
        let transport = transport(controls, kind: kind)
        return [transport.back, transport.forward]
    }

    private func state(_ device: Device) -> MediaPopoverState {
        MediaPopoverState(device, power: device.bridgePower.map { .init($0) })
    }

    /// The room card's row for an Apple TV and the speakers folded into it.
    private func row(_ devices: [MediaBridgeDevice]) throws -> Device {
        let room = RoomSnapshot(id: "1", name: "Den", sensors: [], scenes: [], lights: [], air: [], media: [])
        let merged = MediaBridgeRooms.merging(devices, into: [room], connected: true)
        return try #require(RoomArrangement.arrange(merged[0], RoomChoices()).media.first)
    }

    private func tv(state: MediaPlayback.State = .playing, power: String? = "on", kind: String? = "video",
                    controls: [String]? = nil, live: Bool? = nil, volume: Double? = nil, artwork: String? = nil) -> MediaBridgeDevice {
        device("tv", .appleTV, state, power, kind, controls, live, volume, artwork)
    }

    private func speaker(_ id: String, state: MediaPlayback.State = .idle, kind: String? = nil, controls: [String]? = nil,
                         volume: Double?) -> MediaBridgeDevice {
        device(id, .homePod, state, nil, kind, controls, nil, volume, nil)
    }

    private func device(_ id: String, _ hardware: Device.MediaHardware, _ state: MediaPlayback.State, _ power: String?,
                        _ kind: String?, _ controls: [String]?, _ live: Bool?, _ volume: Double?, _ artwork: String?) -> MediaBridgeDevice {
        MediaBridgeDevice(id: id, name: "Old Name", hardware: hardware, reachable: true, state: state, mediaKind: kind,
                          appName: nil, title: id, secondLine: nil, position: nil, length: nil, readAt: 100,
                          roomName: "Den", power: power, controls: controls, live: live, volume: volume, artwork: artwork)
    }
}
