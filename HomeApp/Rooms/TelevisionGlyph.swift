import SwiftUI

/// The television with its HomePods below it (21e, option A): its screen is
/// filled while it's on, with its input's mark, and an outline while it's off. It takes the ink around it.
struct TelevisionGlyph: View {
    let screen: MediaPopoverState.Screen
    /// The speakers' SF Symbols, as `Device.tvSpeakerSymbols` has them.
    let speakers: [String]
    let playing: Bool
    let size: CGFloat
    /// The squircle behind it, which the mark and the speakers are cut out of.
    let backing: Color
    let waves: Color

    var body: some View {
        ZStack {
            VStack(spacing: size * 0.05) {
                picture
                // One speaker stands where the television's foot is.
                Capsule().frame(width: size * 0.19, height: line).opacity(speakers.count == 1 ? 0 : 1)
            }
            .offset(y: speakers.isEmpty ? 0 : -size * 0.09)
            ForEach(speakers.indices, id: \.self) { index in
                Image(systemName: speakers[index] + ".fill")
                    .font(.system(size: size * 0.23, weight: .semibold))
                    .background {
                        RoundedRectangle(cornerRadius: size * 0.08, style: .continuous).fill(backing).padding(-size * 0.028)
                    }
                    .offset(x: speakerX(index), y: size * 0.22)
            }
            if playing {
                MediaWaves(sources: waveSources, size: size, color: waves)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var line: CGFloat { size * 0.04 }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.08, style: .continuous)
        return ZStack {
            if screen.isOn { shape } else { shape.strokeBorder(lineWidth: line) }
            if screen.isOn, let mark = screen.mark {
                Group {
                    switch mark {
                    case .appleTV:
                        HStack(spacing: size * 0.01) {
                            Image(systemName: "apple.logo").font(.system(size: size * 0.21, weight: .medium))
                            Text(verbatim: "tv").font(.system(size: size * 0.24, weight: .medium)).padding(.bottom, size * 0.02)
                        }
                    case .symbol(let name):
                        Image(systemName: name).font(.system(size: size * 0.23, weight: .semibold))
                    }
                }
                .foregroundStyle(backing)
                .fixedSize()
            }
        }
        .frame(width: size * 0.71, height: size * 0.47)
    }

    private func speakerX(_ index: Int) -> CGFloat { speakers.count == 1 ? 0 : (index == 0 ? -1 : 1) * size * 0.215 }

    private var waveSources: [MediaWaves.Source] {
        guard !speakers.isEmpty else {
            return [-1, 1].map { .init(x: $0 * size * 0.09, y: size * 0.31, side: $0) }
        }
        if speakers.count == 1 { return [-1, 1].map { .init(x: $0 * size * 0.11, y: size * 0.22, side: $0) } }
        return [-1, 1].map { .init(x: $0 * size * 0.32, y: size * 0.22, side: $0) }
    }
}
