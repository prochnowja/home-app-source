import SwiftUI

// 21 - Apple TV and HomePod Popover, and 21b - Closer to Apple Home (option A):
// one popover for every TV and speaker, from the Mac mini or
// HomeKit. The header is the TV with its HomePods, the name and status, and, on an Apple TV the Mac
// can switch, a power button (21c). While something plays or is paused: its picture, title,
// progress, buttons and volume. Then the device's rows.

struct MediaPopover: View {
    let device: Device
    var removal: AccessoryRemoval?

    #if DEBUG
    @Environment(MediaBridgeClient.self) private var bridge: MediaBridgeClient?
    #endif
    @Environment(\.deviceRoom) private var room
    @Environment(\.lightAccessoryStore) private var store
    /// What was asked of the television (21e).
    @State private var request = TelevisionRequest()
    @State private var page = DevicePage.opensPage
    @State private var picture: Picture?
    /// This popover, to the bridge client's artwork.
    @State private var popoverID = UUID()
    /// What last played while it's open, so a HomePod paused here can be resumed here.
    @State private var lastPlaying: String?
    // The sample home has no Mac: these only change here.
    @State private var samplePower: Bool?
    @State private var samplePlaying: Bool?
    @State private var sampleVolume: Int?

    /// Which picture the popover needs. A new one, or the Mac coming back, asks again.
    private struct ArtworkRequest: Equatable {
        let item: MediaArtworkRequests.Item
        let connected: Bool
    }

    private struct Picture {
        let item: MediaArtworkRequests.Item
        let image: UIImage
    }

    var body: some View {
        let state = MediaPopoverState(shownDevice, power: power, asked: request.asked)
        Group {
            if let page {
                DevicePageView(device: device, page: page) { self.page = nil }
            } else {
                ViewThatFits(in: .vertical) {
                    main(state).fixedSize(horizontal: false, vertical: true)
                    // Taller than the screen: the buttons and volume stay in view (21d).
                    VStack(alignment: .leading, spacing: 16) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                // The Input row takes the title's room on iPhone (21e).
                                top(state, smallPicture: state.inputs != nil)
                                rows
                            }
                        }
                        controls(state)
                    }
                }
            }
        }
        .task(id: device.television?.id) {
            // It may have been switched with its own remote (21e, T10).
            if let id = device.television?.id { store?.readTelevision(id) }
        }
        .onChange(of: device.bridgePlayback, initial: true) { _, playback in
            if let playback, playback.isPlaying { lastPlaying = playback.source?.id }
        }
        #if DEBUG
        .onChange(of: artworkRequest(state), initial: true) { _, request in
            guard let bridge else { return }
            if let request {
                bridge.openArtwork(request.item, for: popoverID)
            } else {
                bridge.closeArtwork(for: popoverID)
            }
        }
        // The item too: the next track on an album can have the very same picture.
        .onChange(of: bridge?.artwork.picture, initial: true) { _, new in
            guard let new, let image = UIImage(data: new.data) else { return }
            picture = Picture(item: new.item, image: image)
        }
        .onDisappear { bridge?.closeArtwork(for: popoverID) }
        #endif
    }

    private func main(_ state: MediaPopoverState) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            top(state)
            controls(state)
            rows
        }
    }

    /// The header, and what's playing.
    @ViewBuilder private func top(_ state: MediaPopoverState, smallPicture: Bool = false) -> some View {
        HStack(spacing: 14) {
            MediaPopoverIcon(device: device, state: state)
                .accessibilityHidden(true)
            AccessoryPopoverTitle(name: state.name, status: state.status, large: true, playing: state.playing)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .accessibilitySortPriority(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let power = state.power { MediaPowerButton(power: power, setPower: setPower) }
        }
        // VoiceOver reads the name and status before the Power button, as in the other popovers.
        .accessibilityElement(children: .contain)
        // The Mac's devices aren't in Apple Home, which the chip opens.
        if device.bridgePlayback == nil, !device.reachable, device.television == nil { UnreachableChip(device: device) }
        if let playback = state.nowPlaying {
            if let image = image(of: playback) {
                MediaArtwork(image: image, music: playback.mediaKind == "music", playing: playback.isPlaying, small: smallPicture)
            }
            if playback.title != nil || playback.detailLine != nil || playback.live || playback.elapsed(at: .now) != nil {
                RoomNowPlaying(playback: playback)
            }
        }
    }

    @ViewBuilder private func controls(_ state: MediaPopoverState) -> some View {
        if let transport = state.transport, !transport.isEmpty, let source = state.nowPlaying?.source {
            MediaTransportRow(transport: transport, pending: isPending(source.id)) { send($0, to: source.id) }
        }
        if let inputs = state.inputs { TelevisionInputRow(inputs: inputs) { change(.input($0)) } }
        if let volume = state.volume {
            MediaVolumeSlider(level: shown(volume).level) { setVolume($0, of: volume.targets.map(\.id)) }
        }
        if let failure = failure(state) {
            Text(failure)
                .font(.footnote)
                .foregroundStyle(Theme.warning)
        }
    }

    /// The device's rows.
    @ViewBuilder private var rows: some View {
        if room != nil || removal != nil { Divider() }
        VStack(alignment: .leading, spacing: 0) {
            DeviceSettingRows(device: device) { page = $0 }
            if let removal { AccessoryRemovalRow(accessory: removal) }
        }
    }

    // MARK: The Mac's state, or the sample's

    /// The row, with a HomePod paused here kept, and the sample home's play and volume as its
    /// device would report them.
    private var shownDevice: Device {
        let device = device.holding(lastPlaying)
        guard samplePlaying != nil || sampleVolume != nil, var playback = device.bridgePlayback else { return device }
        if let samplePlaying { playback.state = samplePlaying ? .playing : .paused }
        if let sampleVolume { playback.volume = sampleVolume }
        var shown = device
        shown.bridgePlayback = playback
        shown.mediaPlaying = playback.isPlaying
        if device.speakersPlaying, !playback.isPlaying {
            shown.speakersPlaying = false
            shown.speakersHeld = true
        }
        return shown
    }

    private var power: MediaPopoverState.Power? {
        guard let power = device.bridgePower else { return nil }
        #if DEBUG
        if let bridge {
            return .init(power, pending: bridge.pendingPower[power.bridgeID],
                         failed: bridge.powerFailed.contains(power.bridgeID))
        }
        #endif
        return .init(BridgePower(bridgeID: power.bridgeID, isOn: samplePower ?? power.isOn))
    }

    private func setPower(_ power: MediaPopoverState.Power) {
        switch power.target {
        case .television: change(.power(power.request))
        case .bridge(let id):
            #if DEBUG
            if let bridge {
                bridge.setPower(id, on: power.request)
                return
            }
            #endif
            samplePower = power.request
        }
    }

    /// The television's power or input (21e): shown as asked until it answers, and back if it refuses.
    private func change(_ change: TelevisionChange) {
        guard let id = device.television?.id, let store else { return }
        Task {
            let succeeded = await request.change(change, of: id, in: store)
            #if DEBUG
            // The sample home's Apple TV stops with its television, as a real one does.
            if succeeded, change == .power(false), bridge == nil { samplePlaying = false }
            #else
            _ = succeeded
            #endif
        }
    }

    private func isPending(_ id: String) -> Bool {
        #if DEBUG
        if let bridge { return bridge.requests.pending[id] != nil }
        #endif
        return false
    }

    private func send(_ command: MediaCommand, to id: String) {
        #if DEBUG
        if let bridge {
            bridge.send(command, to: id)
            return
        }
        #endif
        switch command {
        case .play: samplePlaying = true
        case .pause, .stop: samplePlaying = false
        default: break
        }
    }

    private func shown(_ volume: MediaVolume) -> MediaVolume {
        #if DEBUG
        if let bridge { return bridge.requests.shown(volume) }
        #endif
        return volume
    }

    private func setVolume(_ level: Int, of ids: [String]) {
        #if DEBUG
        if let bridge {
            bridge.setVolume(level, of: ids)
            return
        }
        #endif
        sampleVolume = level
    }

    /// One line for the last power change, command or volume that failed.
    private func failure(_ state: MediaPopoverState) -> String? {
        if let failure = request.asked.failure { return failure }
        if state.power?.failed == true { return String(localized: "The Apple TV didn’t respond.") }
        #if DEBUG
        guard let bridge else { return nil }
        if let source = state.nowPlaying?.source, bridge.requests.failed.contains(source.id) {
            return source.hardware == .appleTV ? String(localized: "The Apple TV didn’t respond.") : String(localized: "The speaker didn’t respond.")
        }
        if let volume = state.volume, volume.targets.contains(where: { bridge.requests.failed.contains($0.id) }) {
            return String(localized: "The speaker didn’t respond.")
        }
        #endif
        return nil
    }

    // MARK: The picture

    #if DEBUG
    private func artworkRequest(_ state: MediaPopoverState) -> ArtworkRequest? {
        guard let bridge, let playback = state.nowPlaying, let id = playback.source?.id, let key = playback.artwork else { return nil }
        return ArtworkRequest(item: .init(id: id, key: key), connected: bridge.connected)
    }
    #endif

    /// Only this item's own picture, never the last one's.
    private func image(of playback: MediaPlayback) -> UIImage? {
        guard let source = playback.source, let key = playback.artwork else { return nil }
        #if DEBUG
        if bridge == nil { return SampleArtwork.image(for: key) }
        #endif
        return picture?.item == .init(id: source.id, key: key) ? picture?.image : nil
    }
}

/// The header's icon on its 56pt squircle, the TV above its HomePods.
private struct MediaPopoverIcon: View {
    let device: Device
    let state: MediaPopoverState

    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        // Past this it takes the name's room at accessibility text sizes.
        let size = 56 * min(scale, 1.25)
        let backing = state.lit ? Theme.mediaSquircle : Theme.off, waves = state.lit ? Theme.mediaGlyph : .secondary
        Group {
            if let screen = state.screen {
                TelevisionGlyph(screen: screen, speakers: device.tvSpeakerSymbols, playing: state.playing, size: size, backing: backing, waves: waves)
            } else {
                RoomMediaGlyph(device: device, playing: state.playing, size: size, backing: backing, waves: waves, stacked: true)
            }
        }
            .foregroundStyle(state.lit ? Theme.mediaGlyph : .secondary)
            .frame(width: size, height: size)
            .background(state.lit ? Theme.mediaSquircle : Theme.off, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// Turns the television (21e) or the Apple TV on or off, at the top right (21c): violet while it's on.
private struct MediaPowerButton: View {
    let power: MediaPopoverState.Power
    let setPower: (MediaPopoverState.Power) -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let size = 36 * min(scale, 1.4)
        Button { setPower(power) } label: {
            Image(systemName: "power")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(power.isOn ? Theme.mediaGlyph : .secondary)
                .frame(width: size, height: size)
                .background(power.isOn ? Theme.mediaSquircle : Theme.off, in: .circle)
                // A 44pt target around the 36pt circle, without moving the circle off the edge.
                .padding(4)
                .contentShape(.circle)
        }
        .buttonStyle(MediaButtonStyle())
        .padding(-4)
        .disabled(power.pending)
        .accessibilityLabel("Power")
        .accessibilityValue(power.isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
        .animation(.easeOut(duration: 0.15), value: power.isOn)
    }
}
