import SwiftUI

// 21b - Closer to Apple Home (option A): the popover's picture,
// buttons and volume. Each shows only when what's playing offers it.

/// What's playing's picture: wide for video, square for music, with the picture's own shape inside.
struct MediaArtwork: View {
    let image: UIImage
    let music: Bool
    /// Dimmed while it's paused.
    let playing: Bool
    /// About 100pt tall, where the title wouldn't fit below it (21e).
    var small = false

    var body: some View {
        // The space comes first and the picture fits inside, so a poster can't push past it.
        Color.clear
            .aspectRatio(music ? 1 : 16 / 9, contentMode: .fit)
            .frame(maxWidth: small ? (music ? 100 : 178) : music ? 200 : .infinity)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .frame(maxWidth: .infinity)
            .opacity(playing ? 1 : 0.6)
            .accessibilityHidden(true)
    }
}

/// Back, a large play or pause, and forward.
struct MediaTransportRow: View {
    let transport: MediaTransport
    /// A play, pause or stop is on its way.
    let pending: Bool
    let send: (MediaCommand) -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let hasSides = transport.back != nil || transport.forward != nil
        HStack(spacing: 26) {
            // With one of the two, its twin's space stays, so play is still in the middle.
            if hasSides { side(transport.back) }
            if let main = transport.main {
                Button { send(main) } label: {
                    Image(systemName: main.symbol)
                        .font(.system(size: 30 * size, weight: .semibold))
                        .foregroundStyle(Theme.mediaGlyph)
                        .frame(width: 68 * size, height: 68 * size)
                        .background(Theme.mediaSquircle, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(MediaButtonStyle())
                .disabled(pending)
                .accessibilityLabel(Text(main.title))
            }
            if hasSides { side(transport.forward) }
        }
        .frame(maxWidth: .infinity)
    }

    private var size: CGFloat { min(scale, 1.4) }

    @ViewBuilder private func side(_ command: MediaCommand?) -> some View {
        if let command {
            Button { send(command) } label: {
                Image(systemName: command.symbol)
                    .font(.system(size: 26 * size, weight: .medium))
                    .frame(width: 48 * size, height: 48 * size)
                    .contentShape(.rect)
            }
            .buttonStyle(MediaButtonStyle())
            .accessibilityLabel(Text(command.title))
        } else {
            Color.clear.frame(width: 48 * size, height: 48 * size).accessibilityHidden(true)
        }
    }
}

/// The volume of what's playing, or of the TV's HomePods.
struct MediaVolumeSlider: View {
    let level: Int
    let set: (Int) -> Void

    var body: some View {
        Slider(value: Binding(get: { Double(level) }, set: { value in
            let new = Int(value.rounded())
            if new != level { set(new) }
        }), in: 0...100) {
            Text("Volume")
        } minimumValueLabel: {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary).accessibilityHidden(true)
        } maximumValueLabel: {
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .tint(Theme.media)
        .accessibilityValue("\(level)%")
    }
}

/// Dimmed while a change is pending, as on the room card.
struct MediaButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!isEnabled ? 0.55 : configuration.isPressed ? 0.6 : 1)
    }
}

extension MediaCommand {
    var symbol: String {
        switch self {
        case .play: "play.fill"
        case .pause: "pause.fill"
        case .stop: "stop.fill"
        case .skipBackward: "gobackward.10"
        case .skipForward: "goforward.10"
        case .previous: "backward.fill"
        case .next: "forward.fill"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .play: "Play"
        case .pause: "Pause"
        case .stop: "Stop"
        case .skipBackward: "Back 10 Seconds"
        case .skipForward: "Forward 10 Seconds"
        case .previous: "Previous Track"
        case .next: "Next Track"
        }
    }
}
