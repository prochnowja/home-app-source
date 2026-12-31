import SwiftUI

/// What's playing or paused, under the media popover's header (21, 21b): its title and detail, then
/// how far along it is, or that it's live.
struct RoomNowPlaying: View {
    let playback: MediaPlayback

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if playback.title != nil || playback.detailLine != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = playback.title {
                        PlayingTitle(text: title)
                    }
                    if let detail = playback.detailLine {
                        FilledText(text: detail, style: .subheadline, color: .secondaryLabel)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            if playback.live {
                LiveBar()
            } else if let duration = playback.duration, playback.position != nil {
                TimelineView(.periodic(from: .now, by: playback.isPlaying ? 1 : 60)) { context in
                    if let elapsed = playback.elapsed(at: context.date) {
                        progress(elapsed: elapsed, duration: duration)
                    }
                }
            }
        }
    }

    private func progress(elapsed: Double, duration: Double) -> some View {
        let elapsedText = Self.time(elapsed), durationText = Self.time(duration)
        return VStack(spacing: 4) {
            ProgressView(value: elapsed, total: duration)
                .tint(Theme.media)
            HStack {
                Text(elapsedText)
                Spacer(minLength: 8)
                Text(verbatim: "-" + Self.time(duration.rounded(.down) - elapsed.rounded(.down)))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback Progress")
        .accessibilityValue(Text("\(elapsedText) elapsed of \(durationText)"))
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }
}

/// The title on one line. A longer one scrolls sideways, as in Apple Home: it
/// rests, passes once, and starts over. With Reduce Motion or accessibility text sizes it wraps.
private struct PlayingTitle: View {
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var length: CGFloat = 0

    /// Between the title's end and its next start.
    private let gap: CGFloat = 48
    /// The text fades out over this much of the popover's margin, so the resting title is untouched.
    private let fade: CGFloat = 12

    var body: some View {
        Group {
            if reduceMotion || typeSize.isAccessibilitySize {
                FilledText(text: text, style: .headline)
            } else {
                ViewThatFits(in: .horizontal) {
                    line
                    scrolling
                }
            }
        }
        .accessibilityRepresentation { Text(text) }
    }

    private var line: some View { Text(text).font(.headline).lineLimit(1) }

    private var scrolling: some View {
        line
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                Passing(distance: length + gap) {
                    HStack(spacing: gap) {
                        line.fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { length = $0 }
                        line.fixedSize()
                    }
                }
                // A new title or text size starts from its beginning.
                .id("\(length) \(text)")
            }
            .padding(.horizontal, fade)
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: fade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: fade)
                }
            }
            .padding(.horizontal, -fade)
    }
}

/// Moves its content toward the leading edge by `distance` at 30 points a second, over and over, resting 2 seconds
/// before each pass. The content repeats after `distance`, so starting over doesn't show.
private struct Passing<Content: View>: View {
    let distance: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.layoutDirection) private var direction
    @State private var passed = false

    var body: some View {
        content
            .offset(x: passed ? (direction == .rightToLeft ? distance : -distance) : 0)
            .animation(.linear(duration: distance / 30).delay(2).repeatForever(autoreverses: false), value: passed)
            .onAppear { passed = true }
    }
}

/// Text that fills each line before it wraps (21c). iOS moves an extra word down so the last line
/// isn't a single word, which left the first line short. SwiftUI's `Text` has no setting
/// for that and ignores the paragraph style's; `UILabel` has `lineBreakStrategy`.
private struct FilledText: UIViewRepresentable {
    let text: String
    let style: UIFont.TextStyle
    var color = UIColor.label

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakStrategy = []
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.textColor = color
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context: Context) -> CGSize? {
        label.sizeThatFits(CGSize(width: proposal.width ?? .infinity, height: .infinity))
    }
}

/// LIVE between two bars, in place of the progress (21b).
private struct LiveBar: View {
    var body: some View {
        HStack(spacing: 10) {
            bar
            Text("LIVE")
                .font(.caption.weight(.semibold))
                .kerning(0.5)
                .foregroundStyle(.secondary)
            bar
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live")
    }

    private var bar: some View {
        Capsule().fill(Theme.off).frame(height: 6)
    }
}
