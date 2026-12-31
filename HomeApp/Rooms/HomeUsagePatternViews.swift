import SwiftUI

// Room Patterns (F16, F17): what a room with a shade or a light
// sensor adds to `HomeUsageTogetherCard`: the brightness bars and Only When. Sunrise and sunset are
// in every room's card and the whole home's.

/// The numbers the card shows, narrowed by Only When, worked out again only when something changed.
@MainActor
final class HomeUsageNarrowed {
    struct Key: Equatable {
        var report: UUID
        var when: HomeUsageWhen
        var place: HomeUsagePlace?
    }

    struct Reading {
        var together: HomeUsageTogether
        var topics: [HomeUsageWhen.Topic] = []
        var sun: HomeUsageSun?
    }

    private var kept: (key: Key, reading: Reading)?

    func reading(_ report: HomeUsageReport, _ when: HomeUsageWhen, _ place: HomeUsagePlace?) -> Reading {
        let usage = report.usage
        let key = Key(report: report.id, when: when, place: place)
        if let kept, kept.key == key { return kept.reading }
        let sun = kept?.key.report == key.report && kept?.key.place == place ? kept?.reading.sun
            : place.map { HomeUsageSun($0, days: usage.clock.days, shown: usage.shown, calendar: usage.calendar) }
        // The sun alone doesn't bring Only When to a room that has nothing else to go by.
        let topics = usage.topics(nil).isEmpty ? [] : usage.topics(sun)
        let together = when.only(topics).isActive
            ? HomeUsageTogether(usage, kinds: Set(report.together.lanes.compactMap(\.type.kind)), when: when, sun: sun) : report.together
        let reading = Reading(together: together, topics: topics, sun: sun)
        kept = (key, reading)
        return reading
    }
}

// MARK: Brightness (R4, R5)

/// Taller bars for the light level. A low one stays readable: heights go by the square root.
struct HomeUsageLightBars: View, Equatable {
    let strip: HomeUsageTogether.Strip
    /// What the lights add; nil until that's learned.
    let lights: [Double?]?

    static let height: CGFloat = 46

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Bars")
        #endif
        Canvas { context, size in
            // The same places as the squares in the rows around it.
            let gap: CGFloat = 2, width = (size.width - gap * 24) / 24
            var missing: [CGRect] = []
            for (hour, square) in strip.squares.enumerated() {
                let frame = CGRect(x: gap + (width + gap) * CGFloat(hour), y: 0, width: width, height: size.height)
                let cell = Path(roundedRect: frame, cornerRadius: 3)
                switch square {
                case .notRecorded: missing.append(frame)
                case .unmatched: context.fill(cell, with: .color(Theme.field.opacity(0.35)))
                case .pending, .skipped:
                    context.stroke(Path(roundedRect: frame.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 3), with: .color(Theme.rowDivider), lineWidth: 0.5)
                case .nothing: context.fill(cell, with: .color(Theme.field))
                case .amount(let lux):
                    context.fill(cell, with: .color(Theme.field))
                    let height = max(size.height * (min(lux / max(strip.most, 1e-6), 1)).squareRoot(), 2)
                    var bar = context
                    bar.clip(to: cell)
                    let all = CGRect(x: frame.minX, y: size.height - height, width: width, height: height)
                    // In a room that's told apart elsewhere, daylight's blue would say it's all daylight.
                    guard let lights else { bar.fill(Path(all), with: .color(Theme.daylight)); continue }
                    guard let added = lights[hour] else { bar.fill(Path(all), with: .color(Theme.mixedLight)); continue }
                    bar.fill(Path(all), with: .color(Theme.daylight))
                    let top = height * min(max(added / lux, 0), 1)
                    bar.fill(Path(CGRect(x: all.minX, y: all.minY, width: width, height: top)), with: .color(Theme.light))
                }
            }
            context.hatch(missing, cornerRadius: 3)
        }
    }
}

// MARK: Only When (R6)

struct HomeUsageWhenButtons: View {
    let topics: [HomeUsageWhen.Topic]
    let when: HomeUsageWhen
    let match: HomeUsageTogether.Match?
    let set: (HomeUsageWhen) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Only When").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if match != nil {
                    Button("Clear") { set(HomeUsageWhen()) }
                        .font(.subheadline)
                        .foregroundStyle(Theme.accent)
                        .buttonStyle(.plain)
                }
            }
            .frame(minHeight: 24)
            RoomFlowLayout(spacing: 6, lineSpacing: 6) { ForEach(topics) { chip($0) } }
            if let match {
                Text(HomeUsageText.match(match))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
    }

    private func chip(_ topic: HomeUsageWhen.Topic) -> some View {
        let choice = when[topic], isOn = choice != nil
        return Button {
            var when = when
            when[topic] = when.next(topic)
            set(when)
        } label: {
            Text(HomeUsageWhen.title(topic, choice))
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Theme.accent : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: 36)
                .background(isOn ? Theme.selection : Theme.field, in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: choice)
        .accessibilityHint(Text(verbatim: String(localized: "Next, \(HomeUsageWhen.title(topic, when.next(topic)))")))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Sunrise and sunset (R9)

/// The times over the rows, each above its line where there's room.
struct HomeUsageSunTimes: View {
    let sun: HomeUsageSun
    let calendar: Calendar
    /// In a line of text at the largest sizes, when each row has its own lines.
    let isLarge: Bool

    var body: some View {
        if sun.sunrise != nil || sun.sunset != nil {
            Group {
                if isLarge {
                    VStack(alignment: .leading, spacing: 2) { times }.font(.footnote)
                } else {
                    HomeUsageSunLayout(hours: [sun.sunrise, sun.sunset].compactMap(\.self)) { times }.font(.caption2.weight(.medium))
                }
            }
            .foregroundStyle(.secondary)
            .padding(.bottom, 3)
        }
    }

    @ViewBuilder private var times: some View {
        if let sunrise = sun.sunrise { time(sunrise, "sunrise.fill", String(localized: "Sunrise")) }
        if let sunset = sun.sunset { time(sunset, "sunset.fill", String(localized: "Sunset")) }
    }

    private func time(_ hours: Double, _ symbol: String, _ name: String) -> some View {
        let time = HomeUsageText.clock(time: hours, calendar)
        return HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(Theme.daylightInk)
            Text(verbatim: isLarge ? "\(name) \(time)" : time).fixedSize(horizontal: !isLarge, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(name) \(time)"))
    }
}

/// Each centered on its hour, but inside the row and clear of the one before.
private struct HomeUsageSunLayout: Layout {
    let hours: [Double]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        var from = bounds.minX
        for (index, view) in subviews.enumerated() where index < hours.count {
            let after = widths.dropFirst(index + 1).reduce(0) { $0 + $1 + 6 }
            let center = bounds.minX + bounds.width * hours[index] / 24 - widths[index] / 2
            let x = max(min(center, bounds.maxX - widths[index] - after), from)
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: .unspecified)
            from = x + widths[index] + 6
        }
    }
}

/// Dashed lines down through the rows.
struct HomeUsageSunLines: View {
    let sun: HomeUsageSun?

    var body: some View {
        if let sun {
            Canvas { context, size in
                for hours in [sun.sunrise, sun.sunset].compactMap(\.self) {
                    var line = Path()
                    line.move(to: CGPoint(x: size.width * hours / 24, y: 0))
                    line.addLine(to: CGPoint(x: size.width * hours / 24, y: size.height))
                    context.stroke(line, with: .color(Theme.sunLine), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Asks once, only when tapped. Not on the Mac, which only records.
struct HomeUsageSunRow: View {
    let model: HomeUsageModel

    @Environment(\.openURL) private var openURL

    var body: some View {
        #if !targetEnvironment(macCatalyst)
        if model.place == nil {
            Divider().overlay(Theme.rowDivider)
            Button { model.findPlace() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sunrise.fill").foregroundStyle(Theme.daylightInk)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Show Sunrise and Sunset").font(.subheadline).foregroundStyle(Theme.accent)
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if model.placeState == .finding { ProgressView() }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(model.placeState == .finding)
            if model.placeState == .denied {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
            }
        }
        #endif
    }

    private var detail: LocalizedStringKey {
        switch model.placeState {
        case .denied: "Location is off for Home App. Allow it in Settings, then tap here again."
        case .failed: "Your location wasn’t found. Try again in a moment."
        case nil, .finding: "Do this at home. It uses your approximate location once and keeps it on this device."
        }
    }
}
