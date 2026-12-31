import Foundation

// 21 - Apple TV and HomePod Popover, and 21b - Closer to Apple Home (option A):
// what the popover shows for a TV or speaker, worked out in one place so the title, the status line,
// the icon and // what's playing always agree.

/// A volume slider: the devices it sets, and where it stands (21b).
nonisolated struct MediaVolume: Equatable, Sendable {
    struct Target: Equatable, Sendable {
        let id: String
        var level: Int
    }

    var targets: [Target]

    /// The devices' average, when several speakers share the slider.
    var level: Int {
        targets.isEmpty ? 0 : Int((Double(targets.map(\.level).reduce(0, +)) / Double(targets.count)).rounded())
    }
}

/// The player's buttons (21b): each only when what's playing offers it.
nonisolated struct MediaTransport: Equatable, Sendable {
    /// Play, pause, or stop for something that can only be stopped.
    var main: MediaCommand?
    var back: MediaCommand?
    var forward: MediaCommand?

    var isEmpty: Bool { main == nil && back == nil && forward == nil }

    init(_ playback: MediaPlayback) {
        let offered = playback.controls
        func first(_ choices: MediaCommand...) -> MediaCommand? { choices.first(where: offered.contains) }
        main = playback.isPlaying ? first(.pause, .stop) : first(.play)
        // Tracks for music, 10-second skips for anything else; the other pair when only it is
        // offered (a podcast can call itself music and only skip).
        let tracks: [MediaCommand] = [.previous, .next], skips: [MediaCommand] = [.skipBackward, .skipForward]
        let preferred = playback.mediaKind == "music" ? [tracks, skips] : [skips, tracks]
        let pair = preferred.first { !offered.isDisjoint(with: $0) }
        back = pair.flatMap { offered.contains($0[0]) ? $0[0] : nil }
        forward = pair.flatMap { offered.contains($0[1]) ? $0[1] : nil }
    }
}

struct MediaPopoverState: Equatable {
    /// What the Power button turns on and off; nil shows no button.
    struct Power: Equatable {
        enum Target: Equatable {
            /// The Apple TV, through the Mac.
            case bridge(String)
            /// The television, in Apple Home (21e, T7).
            case television(String)
        }

        let target: Target
        /// The state asked for while a change is pending, else the reported one.
        let isOn: Bool
        let pending: Bool
        /// The last change failed.
        let failed: Bool

        init(_ power: BridgePower, pending: Bool? = nil, failed: Bool = false) {
            self.init(target: .bridge(power.bridgeID), isOn: pending ?? power.isOn, pending: pending != nil, failed: failed)
        }

        init(target: Target, isOn: Bool, pending: Bool, failed: Bool) {
            self.target = target
            self.isOn = isOn
            self.pending = pending
            self.failed = failed
        }

        /// What a tap asks for.
        var request: Bool { !isOn }
    }

    /// What was asked of the television and hasn't come back yet, or was refused (21e).
    struct Asked: Equatable {
        var power: Bool?
        var input: Int?
        var failed = false

        var pending: Bool { power != nil || input != nil }
        var failure: String? { failed ? String(localized: "The TV didn’t respond.") : nil }
    }

    /// The television's screen in the icon (21e, T2, T4): filled while it's on, with its input's mark.
    struct Screen: Equatable {
        enum Mark: Equatable { case appleTV, symbol(String) }
        var isOn = false
        /// Nothing when the input isn't known.
        var mark: Mark?
    }

    /// The Input row (21e, T6).
    struct Inputs: Equatable {
        struct Choice: Equatable, Identifiable {
            let id: Int
            let title: String
        }

        let televisionID: String
        let choices: [Choice]
        let current: Int?
        let canPick: Bool
        /// No name says which one is the Apple TV, so it can be chosen (T5), and which was.
        let asksForAppleTV: Bool
        let appleTV: Int?

        var title: String? { choices.first { $0.id == current }?.title }
    }

    let name: String
    let status: String
    let power: Power?
    /// The icon's violet: the TV is on, or, without power control, it's playing.
    let lit: Bool
    /// The icon's sound waves.
    let playing: Bool
    /// The television's screen; nil for a row without one, which keeps its own icon.
    let screen: Screen?
    /// Nil while the television is off, doesn't answer, or doesn't list any.
    let inputs: Inputs?
    /// What's under the header; nil when nothing is playing or paused.
    let nowPlaying: MediaPlayback?
    /// What's playing's buttons, and the volume (its own, else the TV's folded HomePods').
    let transport: MediaTransport?
    let volume: MediaVolume?

    /// `power` is the Apple TV's.
    init(_ device: Device, power: Power? = nil, asked: Asked = Asked(), choices: TelevisionInputChoices = .shared) {
        if let television = device.television, television.responds {
            self.init(device, television: television.asking(power: asked.power, input: asked.input), power: power, asked: asked,
                      appleTV: choices.choices[television.id])
        } else {
            self.init(withoutTelevision: device, power: power)
        }
    }

    /// A row without a television in Apple Home, or with one that doesn't answer.
    private init(withoutTelevision device: Device, power: Power?) {
        let playback = device.bridgePlayback
        // A television that doesn't answer leaves its last state behind (21e, T10), so only what the Mac or a
        // speaker says counts.
        let isSilent = device.television != nil
        // The row's own state is the Apple TV's where there is one, else the television's.
        let isBox = device.mediaHardware == .appleTV
        let available = playback.map { $0.availability == .available } ?? (device.reachable && (!isSilent || isBox))
        let soundOn = device.reachable && device.mediaPlaying == true && (!isSilent || isBox || playback != nil || device.speakersPlaying)
        // An Apple TV's own name can say the wrong room.
        name = !isSilent && playback != nil && device.mediaHardware == .appleTV ? String(localized: "Apple TV") : device.name
        self.power = power

        // Its power can lag behind: with a speaker playing too, an Apple TV that says it plays does (21e).
        let tvOff = power?.isOn == false && !(isSilent && device.appleTVPlaysOnSpeakers)
        // With the TV off, only its folded speakers can still be playing.
        playing = soundOn && (!tvOff || device.speakersPlaying)
        lit = isSilent ? playing : power?.isOn ?? soundOn
        screen = isSilent ? Screen() : nil
        inputs = nil
        if tvOff, device.speakersPlaying, let speakers = device.subtitle {
            status = String(localized: "Off · Playing on \(speakers)")
        } else if tvOff, device.speakersHeld, let speakers = device.subtitle {
            status = String(localized: "Off · Paused on \(speakers)")
        } else if isSilent {
            let speakers = device.subtitle ?? String(localized: "Speakers")
            let isHeard = available && !tvOff && (device.mediaPlaying == true || playback?.state == .paused)
            status = if device.speakersPlaying { String(localized: "Playing on \(speakers)") }
                else if device.speakersHeld { String(localized: "Paused on \(speakers)") }
                else if tvOff { String(localized: "Off") }
                else if playback == nil, !isBox { String(localized: "No Response") }
                else if isBox, isHeard { String(localized: "\(device.mediaStatus) · Apple TV") }
                else { device.mediaStatus }
        } else {
            let word = tvOff ? String(localized: "Off") : device.mediaStatus
            status = available ? [word, device.subtitle].compactMap { $0 }.joined(separator: " · ") : word
        }

        nowPlaying = !tvOff || device.speakersPlaying && playback?.isPlaying == true || device.speakersHeld ? Self.shown(playback) : nil
        transport = nowPlaying.map(MediaTransport.init)
        volume = nowPlaying == nil ? nil : Self.volume(of: device)
    }

    /// A television that answers, with its Apple TV and speakers (21e).
    private init(_ device: Device, television: RoomTelevision, power: Power?, asked: Asked, appleTV: Int?) {
        name = device.name
        self.power = television.canSwitch
            ? Power(target: .television(television.id), isOn: television.isOn, pending: asked.pending, failed: asked.failed) : power
        let input = television.input
        let isAppleTV = input.map { television.isAppleTV($0, chosen: appleTV) } ?? false
        // The Apple TV isn't what's on the screen then, so its player is hidden (T8).
        let isElsewhere = input != nil && !isAppleTV
        let speakersPlay = device.reachable && device.speakersPlaying && device.mediaPlaying == true
        // An Apple TV that's off can still say it's playing, but not with a speaker playing too: then its power lags.
        let boxIsOff = power?.isOn == false && !device.appleTVPlaysOnSpeakers
        let playback = device.bridgePlayback
        // Without an Apple TV from the Mac, the television's own word counts only while it's on.
        let itPlays = !device.speakersPlaying && !boxIsOff && (playback?.isPlaying ?? (television.isOn && device.mediaPlaying == true))
        // On any input (T3): it can still be heard, and the input can be out of date.
        playing = speakersPlay || itPlays
        lit = television.isOn || playing

        let speakers = device.subtitle ?? String(localized: "Speakers")
        if !television.isOn {
            status = if speakersPlay { String(localized: "Off · Playing on \(speakers)") }
                else if itPlays { String(localized: "Off · Playing on Apple TV") }
                else if device.speakersHeld { String(localized: "Off · Paused on \(speakers)") }
                else { String(localized: "Off") }
        } else if speakersPlay {
            status = String(localized: "On · Playing on \(speakers)")
        } else if device.speakersHeld {
            status = String(localized: "On · Paused on \(speakers)")
        } else if let input, isElsewhere {
            status = String(localized: "On · \(television.title(of: input))")
        } else {
            let isPaused = playback?.availability == .available && playback?.state == .paused && !boxIsOff
            let word = itPlays ? String(localized: "Playing") : isPaused ? String(localized: "Paused") : String(localized: "On")
            status = isAppleTV ? String(localized: "\(word) · Apple TV") : word
        }

        screen = Screen(isOn: television.isOn, mark: input.map { isAppleTV ? .appleTV : .symbol($0.symbol) })
        let listed = television.listedInputs
        inputs = !television.isOn || listed.isEmpty ? nil : Inputs(
            televisionID: television.id, choices: listed.map { .init(id: $0.id, title: television.title(of: $0)) }, current: input?.id,
            canPick: television.canPickInput && !asked.pending, asksForAppleTV: device.mediaHardware == .appleTV && !television.namesAppleTV, appleTV: appleTV)

        let showsPlayer = device.speakersPlaying || device.speakersHeld || (television.isOn ? !isElsewhere && !boxIsOff : playing)
        nowPlaying = showsPlayer ? Self.shown(playback) : nil
        transport = nowPlaying.map(MediaTransport.init)
        volume = nowPlaying != nil || television.isOn ? Self.volume(of: device) : nil
    }

    /// What's playing or paused, when there's something to show for it.
    private static func shown(_ playback: MediaPlayback?) -> MediaPlayback? {
        guard let playback, playback.availability == .available, playback.isPlaying || playback.state == .paused,
              playback.title != nil || playback.detailLine != nil || playback.elapsed(at: .now) != nil
                || !MediaTransport(playback).isEmpty else { return nil }
        return playback
    }

    private static func volume(of device: Device) -> MediaVolume? {
        if let playback = device.bridgePlayback, playback.availability == .available, let source = playback.source, let level = playback.volume {
            return MediaVolume(targets: [.init(id: source.id, level: level)])
        }
        return device.speakerVolumes.isEmpty ? nil : MediaVolume(targets: device.speakerVolumes)
    }
}

extension MediaPlayback {
    /// "Season 2, Episode 4 · TV", under the title.
    var detailLine: String? {
        let fields = [secondLine, appName].compactMap { $0 }.filter { !$0.isEmpty }
        return fields.isEmpty ? nil : fields.joined(separator: " · ")
    }
}

extension Device {
    /// The Apple TV says it's playing, and so does one of its folded speakers.
    var appleTVPlaysOnSpeakers: Bool {
        !speakersPlaying && bridgePlayback?.isPlaying == true && speakerPlaybacks.contains(where: \.isPlaying)
    }

    /// Whether a tap opens the TV's popover (21e). A television on its own with nothing but its power still
    /// switches with a tap.
    var tapOpensTelevision: Bool {
        guard let television else { return false }
        return !television.responds || !television.inputs.isEmpty || mediaHardware == .appleTV || bridgePlayback != nil || hasFoldedSpeakers
    }

    /// The row while its popover is open (21b): a folded speaker that was playing there and is now
    /// paused stays, so Play resumes it. The row itself goes back to the TV as soon as it pauses.
    func holding(_ sourceID: String?) -> Device {
        guard let sourceID, bridgePlayback?.isPlaying != true,
              let paused = speakerPlaybacks.first(where: { $0.source?.id == sourceID }),
              paused.availability == .available, paused.state == .paused else { return self }
        var held = self
        held.bridgePlayback = paused
        held.reachable = true
        held.mediaPlaying = false
        held.speakersPlaying = false
        held.speakersHeld = true
        return held
    }

    /// A TV's or speaker's state: "Playing", "Paused", "No Response".
    var mediaStatus: String {
        if let bridgePlayback { return bridgePlayback.statusText }
        if !reachable { return String(localized: "No Response") }
        if let mediaPlaying { return mediaPlaying ? String(localized: "Playing") : String(localized: "Not Playing") }
        return channels.isEmpty ? String(localized: "Playback Status Unavailable") : valueText
    }
}
