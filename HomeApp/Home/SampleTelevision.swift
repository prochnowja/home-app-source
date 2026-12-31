import Foundation

/// `-sampleTV <state>` (debug only, with `-sampleHome`, 21e): the Living Room's television is in Apple Home,
/// with a game console on a second input. Without it, the room keeps the Apple TV's own squircle.
nonisolated enum SampleTelevision {
    enum State: String, CaseIterable {
        /// On the Apple TV, playing or paused; on the console; and on an input it doesn't say.
        case playing, paused, game, blank
        /// Off, with music on the HomePods or without.
        case music, off
        /// Fully off with "on" left behind (T10), refusing every change, and with no input that says it's the Apple TV (T5).
        case noResponse, failed, choose
        /// Only its power, without inputs.
        case powerOnly
    }

    static let state: State? = {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return nil }
        return UserDefaults.standard.string(forKey: "sampleTV").flatMap(State.init(rawValue:))
        #else
        return nil
        #endif
    }()

    static let id = "sample-television"
    static let roomName = "Living Room"

    static func television(_ state: State) -> RoomTelevision {
        var television = RoomTelevision(id: id, name: "Sample TV", reachable: true, power: true, canSwitch: true, inputs: [
            .init(id: 1, name: "Apple TV", port: "HDMI 1", kind: .hdmi),
            .init(id: 2, name: "Game Console", port: "HDMI 2", kind: .hdmi),
            .init(id: 3, name: "AirPlay", kind: .airPlay),
            .init(id: 4, name: "HDMI 4", kind: .hdmi, isShown: false),
        ], inputID: 1, canPickInput: true)
        switch state {
        case .playing, .paused, .failed: break
        case .game: television.inputID = 2
        case .blank: television.inputID = nil
        case .music, .off: television.power = false
        case .noResponse: television.answers = false
        case .choose: television.inputs[0].name = "HDMI 1"
        case .powerOnly: (television.inputs, television.inputID, television.canPickInput) = ([], nil, false)
        }
        return television
    }

    static func room(_ room: RoomSnapshot) -> RoomSnapshot {
        guard let state, room.name == roomName else { return room }
        var room = room
        room.televisions = [television(state)]
        return room
    }

    /// What the Mac says of the Apple TV and the HomePods in that state.
    static func feed(_ devices: [MediaBridgeDevice], _ state: State) -> [MediaBridgeDevice] {
        devices.map { device in
            switch (device.id, state) {
            case ("sample-tv", .playing), ("sample-tv", .failed), ("sample-tv", .choose), ("sample-tv", .powerOnly): return device
            case ("sample-tv", .paused): return with(device, state: .paused, power: "on")
            case ("sample-tv", .game), ("sample-tv", .blank): return with(device, state: .idle, power: "on", volume: nil)
            case ("sample-tv", _): return with(device, state: .idle, power: "off", volume: nil)
            case ("sample-left", .music):
                return MediaBridgeDevice(id: device.id, name: device.name, hardware: device.hardware, reachable: true, state: .playing,
                                         mediaKind: "music", appName: "Music", title: "Morning Light", secondLine: "Sample Artist", position: 60, length: 181,
                                         readAt: device.readAt, roomName: device.roomName, controls: ["play", "pause", "previous", "next"], live: false,
                                         volume: 38, artwork: "sample-song")
            case ("sample-left", _), ("sample-right", _): return with(device, state: device.state, volume: 38)
            default: return device
            }
        }
    }

    private static func with(_ device: MediaBridgeDevice, state: MediaPlayback.State, power: String? = nil, volume: Double? = 38) -> MediaBridgeDevice {
        MediaBridgeDevice(id: device.id, name: device.name, hardware: device.hardware, reachable: device.reachable, state: state, mediaKind: device.mediaKind,
                          appName: device.appName, title: device.title, secondLine: device.secondLine, position: device.position, length: device.length,
                          readAt: device.readAt, roomName: device.roomName, power: power, controls: device.controls, live: device.live, volume: volume,
                          artwork: device.artwork)
    }
}
