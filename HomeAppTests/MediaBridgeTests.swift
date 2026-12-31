import Foundation
import Testing
@testable import HomeApp

struct MediaBridgeTests {
    @Test func decodesSnapshotAndChangeMessages() throws {
        let json = """
        {
          "id": "tv-1", "name": "Old Room", "hardware": "appleTV", "reachable": true,
          "state": "playing", "mediaKind": "video", "appName": "TV", "title": "Sample Show",
          "secondLine": "Episode 4", "position": 45, "length": 120, "readAt": 100, "roomName": "Den"
        }
        """
        let decoder = JSONDecoder()
        let snapshot = try decoder.decode(MediaBridgeMessage.self, from: Data("""
        {"type":"snapshot","devices":[\(json)]}
        """.utf8))
        let change = try decoder.decode(MediaBridgeMessage.self, from: Data("""
        {"type":"device","device":\(json)}
        """.utf8))
        guard case .snapshot(let devices) = snapshot, case .device(let device) = change else {
            Issue.record("Unexpected message type")
            return
        }
        #expect(devices == [device])
        #expect(device.roomName == "Den")
        #expect(device.mediaKind == "video")
        #expect(device.secondLine == "Episode 4")
        #expect(device.row(bridgeConnected: true).bridgePlayback?.elapsed(at: Date(timeIntervalSince1970: 110)) == 55)
    }

    @Test func snapshotSkipsOnlyTheDeviceItCannotRead() throws {
        let message = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data("""
        {"type":"snapshot","devices":[
          {"id":"tv","name":"Sample TV","hardware":"appleTV","reachable":true,"state":"idle","readAt":1},
          {"id":"new","name":"Future Thing","hardware":"visionPro","reachable":true,"state":"idle","readAt":1}
        ]}
        """.utf8))
        guard case .snapshot(let devices) = message else {
            Issue.record("Unexpected message type")
            return
        }
        #expect(devices.map(\.id) == ["tv"])
    }

    // 13: the bridge stays off until switched on, only the Setup role sees the switch, and a
    // launch keeps the switch and doesn't clear it.
    @Test func mediaFromMacIsOffByDefaultAndItsSwitchIsSetupOnly() throws {
        let defaults = try #require(UserDefaults(suiteName: "media-bridge-\(UUID().uuidString)"))
        #expect(MediaBridgeAccess.isOn(defaults) == false)
        #expect(MediaBridgeAccess.showsSwitch(role: .setup))
        #expect(!MediaBridgeAccess.showsSwitch(role: .everyday))
        #expect(!MediaBridgeAccess.showsSwitch(role: .kid))
        defaults.set(true, forKey: MediaBridgeAccess.enabledKey)
        StaleDefaults.remove(from: defaults)
        #expect(MediaBridgeAccess.isOn(defaults))
        #expect(!StaleDefaults.keys.contains(MediaBridgeAccess.enabledKey))
    }

    @Test func powerShowsOnlyForAReachableAppleTVTheMacCanSwitch() throws {
        func decoded(_ hardware: String, power: String?) throws -> MediaBridgeDevice {
            let value = power.map { "\"\($0)\"" } ?? "null"
            return try JSONDecoder().decode(MediaBridgeDevice.self, from: Data("""
            {"id":"tv","name":"Sample TV","hardware":"\(hardware)","reachable":true,"state":"idle",
             "readAt":1,"power":\(value)}
            """.utf8))
        }
        #expect(try decoded("appleTV", power: "on").row(bridgeConnected: true).bridgePower
            == BridgePower(bridgeID: "tv", isOn: true))
        #expect(try decoded("appleTV", power: "off").row(bridgeConnected: true).bridgePower?.isOn == false)
        #expect(try decoded("appleTV", power: nil).row(bridgeConnected: true).bridgePower == nil)
        #expect(try decoded("appleTV", power: "standby").row(bridgeConnected: true).bridgePower == nil)
        #expect(try decoded("appleTV", power: "on").row(bridgeConnected: false).bridgePower == nil)
        #expect(try decoded("homePod", power: "on").row(bridgeConnected: true).bridgePower == nil)
        let missing = try JSONDecoder().decode(MediaBridgeDevice.self, from: Data("""
        {"id":"tv","name":"Sample TV","hardware":"appleTV","reachable":true,"state":"idle","readAt":1}
        """.utf8))
        #expect(missing.row(bridgeConnected: true).bridgePower == nil)
    }

    @Test func powerRequestAndErrorMessages() throws {
        let encoded = try JSONEncoder().encode(MediaBridgePowerRequest(id: "tv", on: false))
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(payload["type"] as? String == "power")
        #expect(payload["id"] as? String == "tv")
        #expect(payload["on"] as? Bool == false)
        let error = try JSONDecoder().decode(MediaBridgeMessage.self, from: Data(#"{"type":"powerError","id":"tv"}"#.utf8))
        guard case .powerError(let id) = error else {
            Issue.record("Unexpected message type")
            return
        }
        #expect(id == "tv")
    }

    @Test func tvKeepsItsPowerWhenItShowsASpeakersPlayback() {
        var tv = device("tv", .appleTV, room: "Den")
        tv.power = "on"
        let speaker = device("speaker", .homePod, room: "Den", state: .playing)
        let rooms = MediaBridgeRooms.merging([tv, speaker], into: [room("home-kit-1", "Den")], connected: true)
        let arranged = RoomArrangement.arrange(rooms[0], RoomChoices())
        let row = arranged.media.first { $0.kind == .television }
        #expect(row?.bridgePlayback?.title == "speaker")
        #expect(row?.bridgePower == BridgePower(bridgeID: "tv", isOn: true))
    }

    /// F3l, O1: which rooms have an Apple TV, for a TV that isn't in Apple Home, also before the Mac answers.
    @Test func roomsWithAnAppleTVAreKept() throws {
        var away = device("tv", .appleTV, room: "Den")
        #expect(MediaBridgeRooms.televisions([away, device("pod", .homePod, room: "Office"), device("loose", .appleTV)]) == ["tv": "Den"])
        // After the Mac restarts its list is empty, or has only some of them.
        #expect(MediaBridgeRooms.televisions([], kept: ["tv": "Den"]) == ["tv": "Den"])
        #expect(MediaBridgeRooms.televisions([device("other", .appleTV, room: "Loft")], kept: ["tv": "Den"]) == ["tv": "Den", "other": "Loft"])
        // Moved, and taken out of its room.
        away.roomName = "Loft"
        #expect(MediaBridgeRooms.televisions([away], kept: ["tv": "Den"]) == ["tv": "Loft"])
        away.roomName = nil
        #expect(MediaBridgeRooms.televisions([away], kept: ["tv": "Den"]).isEmpty)
        let suite = "media-bridge-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(MediaBridgeAccess.televisions(defaults).isEmpty)
        MediaBridgeAccess.keep(televisions: ["tv": "Den", "other": "Loft"], defaults)
        #expect(MediaBridgeAccess.televisions(defaults) == ["tv": "Den", "other": "Loft"])
    }

    @Test func roomRemovalSendsExplicitNull() throws {
        let encoded = try JSONEncoder().encode(MediaBridgePlacement(id: "speaker", roomName: nil))
        let payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(payload["type"] as? String == "placement")
        #expect(payload["id"] as? String == "speaker")
        #expect(payload["roomName"] is NSNull)
    }

    @Test func placesByExplicitUniqueRoomNameAndKeepsHomeKitAccessories() {
        let original = Device(id: "home-kit", name: "Den Speaker", kind: .speaker, reachable: true, channels: [])
        let rooms = [room("home-kit-1", "Den", media: [original]), room("home-kit-2", "Office"),
                     room("home-kit-3", "Hall"), room("home-kit-4", "Hall")]
        let merged = MediaBridgeRooms.merging([
            device("tv", .appleTV, room: "Den"),
            device("unplaced", .homePod),
            device("orphan", .homePod, room: "Previous Room"),
            device("ambiguous", .homePod, room: "Hall"),
            device("wrongCase", .homePod, room: "office")
        ], into: rooms, connected: true)
        #expect(merged[0].media.map(\.id) == ["home-kit", "media-bridge:tv"])
        #expect(merged.dropFirst().allSatisfy { $0.media.isEmpty })
        #expect(Set(MediaBridgeRooms.placeableRoomNames(in: rooms)) == ["Den", "Office"])
        let otherID = MediaBridgeRooms.merging([device("tv", .appleTV, room: "Den")],
                                              into: [room("different-id", "Den")], connected: true)
        #expect(otherID.first?.media.first?.id == "media-bridge:tv")
    }

    @Test func tvAndSpeakerPlaybackDriveTheGroupedShortcut() throws {
        let samples: [(tv: MediaPlayback.State, speaker: MediaPlayback.State, playing: Bool, title: String)] = [
            (.playing, .playing, true, "tv"),
            (.paused, .playing, true, "speaker"),
            (.paused, .idle, false, "tv")
        ]
        for sample in samples {
            let devices = [
                device("generic", .airPlay, room: "Office", state: .playing),
                device("tv", .appleTV, room: "Den", state: sample.tv),
                device("speaker", .homePodMini, room: "Den", state: sample.speaker),
                device("second", .homePod, room: "Den")
            ]
            let rooms = MediaBridgeRooms.merging(devices, into: [room("1", "Den"), room("2", "Office")], connected: true)
            let arranged = RoomArrangement.arrange(rooms[0], RoomChoices()).media
            let tv = try #require(arranged.first)
            #expect(arranged.count == 1)
            #expect(tv.mediaHardware == .appleTV)
            #expect(tv.subtitle == "HomePods")
            #expect(tv.tvSpeakerSymbols == ["homepodmini", "homepod"])
            #expect(tv.mediaPlaying == sample.playing)
            #expect(tv.bridgePlayback?.title == sample.title)
            #expect(RoomArrangement.arrange(rooms[1], RoomChoices()).media.first?.kind == .speaker)
        }
    }

    @Test func bridgedSpeakerKeepsItsReadOnlyShortcutBesideAGenericTV() throws {
        let tv = Device(id: "home-kit", name: "TV", kind: .television, reachable: true,
                        channels: [Channel(id: "power", name: "TV", isOn: true)])
        let room = try #require(MediaBridgeRooms.merging([device("speaker", .homePod, room: "Den", state: .playing)],
                                                         into: [room("1", "Den", media: [tv])], connected: true).first)
        let arranged = RoomArrangement.arrange(room, RoomChoices()).media
        #expect(arranged.map(\.id) == ["home-kit", "media-bridge:speaker"])
        #expect(arranged.last?.bridgePlayback?.isPlaying == true)
    }

    @Test func disconnectKeepsPlacementButStopsPlayback() throws {
        let devices = [device("tv", .appleTV, room: "Den", state: .playing),
                       device("speaker", .homePod, room: "Den", state: .playing)]
        let room = try #require(MediaBridgeRooms.merging(devices, into: [room("1", "Den")], connected: false).first)
        let tv = try #require(RoomArrangement.arrange(room, RoomChoices()).media.first)
        #expect(tv.id == "media-bridge:tv")
        #expect(tv.hasTVSpeakers)
        #expect(!tv.reachable)
        #expect(tv.mediaPlaying == false)
        #expect(tv.bridgePlayback?.availability == .bridgeOffline)
    }

    @Test func setupCodeRequiresFingerprintAndHeaderSafeBearer() {
        #if DEBUG
        let fingerprint = String(repeating: "ab", count: 32)
        let bearer = String(repeating: "abc_012-", count: 4)
        let decoded = MediaBridgeCredential("v1.\(fingerprint).\(bearer)")
        #expect(decoded?.fingerprint == Data(repeating: 0xab, count: 32))
        #expect(decoded?.bearer == bearer)
        #expect(MediaBridgeCredential("v1.\(fingerprint).\(bearer)\r\n") == nil)
        #expect(MediaBridgeCredential("v1.\(fingerprint.dropLast()).\(bearer)") == nil)
        #endif
    }

    private func room(_ id: String, _ name: String, media: [Device] = []) -> RoomSnapshot {
        RoomSnapshot(id: id, name: name, sensors: [], scenes: [], lights: [], air: [], media: media)
    }

    private func device(_ id: String, _ hardware: Device.MediaHardware, room: String? = nil,
                        state: MediaPlayback.State = .idle) -> MediaBridgeDevice {
        MediaBridgeDevice(id: id, name: "Old Name", hardware: hardware, reachable: true, state: state,
                          mediaKind: nil, appName: nil, title: id, secondLine: nil, position: nil, length: nil,
                          readAt: 100, roomName: room)
    }
}
