import SwiftUI

struct RoomMediaGlyph: View {
    let device: Device
    let playing: Bool
    let size: CGFloat
    /// The squircle behind it, which the TV's speakers are cut out of, and the waves' color, where
    /// they aren't the room card's (the popover's header, 21).
    var backing: Color? = nil
    var waves: Color? = nil
    /// The popover's header (21b): the TV sits above its speakers instead of behind them.
    var stacked = false

    var body: some View {
        ZStack {
            if device.kind == .speaker {
                Image(systemName: device.mediaHardware?.symbol ?? "hifispeaker")
                    .font(.system(size: size * 0.39, weight: .semibold))
            } else if device.hasTVSpeakers {
                Image(systemName: device.mediaHardware?.symbol ?? "tv")
                    .font(.system(size: size * 0.40, weight: .semibold))
                    .offset(y: -size * (stacked ? 0.17 : 0.07))
                ForEach(device.tvSpeakerSymbols.indices, id: \.self) { index in
                    Image(systemName: device.tvSpeakerSymbols[index])
                        .font(.system(size: size * (stacked ? 0.24 : 0.19), weight: .semibold))
                        .padding(size * 0.025)
                        .background(backing ?? (playing || device.isOn && device.reachable ? device.tint : Theme.off),
                                    in: RoundedRectangle(cornerRadius: size * 0.045))
                        .offset(x: speakerOffset(index), y: size * speakerY)
                }
            } else {
                Image(systemName: device.mediaHardware?.symbol ?? "tv")
                    .font(.system(size: size * 0.39, weight: .semibold))
            }
            if playing {
                MediaWaves(sources: (device.tvSpeakerSymbols.count == 2 ? [-1.0, 1.0] : [1.0]).enumerated().map { index, side in
                    .init(x: waveOrigin(index, side: side), y: size * (device.hasTVSpeakers ? speakerY : 0), side: side)
                }, size: size, color: waves ?? device.color)
            }
        }
        .accessibilityHidden(true)
    }

    private var speakerY: CGFloat { stacked ? 0.22 : 0.13 }

    private func speakerOffset(_ index: Int) -> CGFloat {
        guard device.tvSpeakerSymbols.count == 2 else { return 0 }
        return (index == 0 ? -1 : 1) * size * (stacked ? 0.15 : 0.18)
    }

    private func waveOrigin(_ index: Int, side: CGFloat) -> CGFloat {
        if device.hasTVSpeakers { return speakerOffset(index) + side * size * (stacked ? 0.12 : 0.07) }
        return size * (device.kind == .speaker ? 0.15 : 0.20)
    }
}

/// Sound waves leaving each speaker, from the icon's center.
struct MediaWaves: View {
    struct Source {
        let x: CGFloat
        let y: CGFloat
        /// -1 to the left, 1 to the right.
        let side: CGFloat
    }

    let sources: [Source]
    let size: CGFloat
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.offScreen) private var offScreen

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || offScreen)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { context, bounds in
                for source in sources {
                    let side = source.side
                    let x = bounds.width / 2 + source.x, y = bounds.height / 2 + source.y
                    for index in 0..<2 {
                        let phase = reduceMotion ? 0.25 + Double(index) * 0.45
                            : (time / 1.4 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                        let reach = size * (0.025 + phase * 0.10)
                        let height = size * (0.042 + phase * 0.04)
                        let startX = x + side * reach
                        var wave = Path()
                        wave.move(to: CGPoint(x: startX, y: y - height))
                        wave.addQuadCurve(to: CGPoint(x: startX, y: y + height),
                                          control: CGPoint(x: startX + side * size * 0.07, y: y))
                        let opacity = reduceMotion ? 1 : min(phase * 6, (1 - phase) * 4, 1)
                        context.stroke(wave, with: .color(color.opacity(opacity)),
                                       style: StrokeStyle(lineWidth: size * 0.025, lineCap: .round))
                    }
                }
            }
        }
        .frame(width: size, height: size)
    }
}
