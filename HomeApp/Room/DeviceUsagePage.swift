import Charts
import SwiftUI

// P3 - Usage Recording, Round 2 (option A): Usage › in a device's
// popover opens this page in place, like Automations. The numbers are all worked out in
// `UsagePageMaker`; this only draws them. Home Usage opens it as a screen of its own (P3d).

struct DeviceUsagePage: View {
    let subject: UsageSubject
    /// Back to the popover's first page; nil on a screen that has its own Back and scrolls itself.
    let back: (() -> Void)?

    @Environment(UsageLibrary.self) private var library: UsageLibrary?
    @State private var span = UsagePage.Span.opens
    @State private var answer: UsageLibrary.Answer?

    private struct Request: Equatable {
        var subject: UsageSubject
        var revision: Int
        var fetch: UsageFetch?
        var status: UsageSyncStatus?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let back { DevicePageHeader(title: "Usage", back: back) }
            switch answer {
            case .pages(let today, let week, let freshness):
                Picker("Days", selection: $span) {
                    Text("Today").tag(UsagePage.Span.today)
                    Text("7 Days").tag(UsagePage.Span.week)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                let content = UsagePageContent(page: span == .today ? today : week, freshness: freshness)
                if back == nil { content } else {
                    ScrollView { content }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: 440)
                }
            case .unavailable(.duplicate):
                message("Another device in this room has the same name, so this one’s usage can’t be told apart. Rename one of them in Apple Home.")
            case .unavailable(.notRecorded):
                message("Nothing recorded for it yet.")
            case .empty(let reason):
                message(reason.text)
            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .modifier(AsksForUsage())
        .task(id: Request(subject: subject, revision: library?.revision ?? 0, fetch: library?.fetch, status: library?.status)) {
            // The recorder's time moves on, and midnight passes, with the page open.
            while !Task.isCancelled {
                answer = await library?.pages(for: subject) ?? .empty(.notSetUp)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Asks iCloud when a page opens or the app comes back to it, and again while it stays open.
struct AsksForUsage: ViewModifier {
    @Environment(UsageLibrary.self) private var library: UsageLibrary?

    func body(content: Content) -> some View {
        let isInFront = library?.isInFront == true
        content.task(id: isInFront) {
            while isInFront, !Task.isCancelled {
                await library?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

extension UsageEmpty {
    var text: LocalizedStringKey {
        switch self {
        case .notSetUp: "This version of the app isn’t set up to get usage from iCloud."
        case .noAccount: "Sign in to iCloud on this device to see usage."
        case .fetching: "Getting usage from iCloud…"
        case .failed: "Couldn’t get usage from iCloud. Check this device’s internet connection."
        case .nothingSent: "The Mac that records usage hasn’t sent any yet."
        case .nothingRecorded: "Nothing recorded yet."
        }
    }
}

private extension UsagePage.Span {
    /// `-sampleUsageRange week` with `-sampleHome` (debug): the page opens on 7 Days.
    static var opens: Self {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-sampleHome") else { return .today }
        return UserDefaults.standard.string(forKey: "sampleUsageRange").flatMap(Self.init(rawValue:)) ?? .today
        #else
        return .today
        #endif
    }
}

private struct UsagePageContent: View {
    let page: UsagePage
    let freshness: UsageFreshness

    private var hasGaps: Bool {
        page.charts.contains { chart in
            switch chart {
            case .strip(let strip): !strip.gaps.isEmpty
            case .line(let line): !line.gaps.isEmpty
            case .bars(let bars): bars.days.contains { $0.label == nil && !$0.isPending }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(page.total)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Text(page.caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            ForEach(Array(page.charts.enumerated()), id: \.offset) { _, chart in
                UsageChartView(chart: chart)
            }
            if hasGaps {
                NotRecordedKey()
            }
            if !page.rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(page.rows) { row in
                        if row.id != page.rows.first?.id { Divider().overlay(Theme.rowDivider) }
                        UsageRowView(row: row)
                    }
                }
            }
            if let note = page.note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            UsageRecorderLine(freshness: freshness)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the hatching means.
struct NotRecordedKey: View {
    var text: LocalizedStringKey = "Not recorded"

    var body: some View {
        Label {
            Text(text)
        } icon: {
            UsageHatch()
                .frame(width: 14, height: 10)
                .background(Theme.field)
                .clipShape(.rect(cornerRadius: 2))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

/// How recent the usage is (V4), the same on every page that shows any.
struct UsageRecorderLine: View {
    let freshness: UsageFreshness

    var body: some View {
        switch freshness {
        case .recorderLate(let seen):
            Text("Recorder last seen \(UsageText.ago(seen)). Newer use is missing.")
                .font(.footnote)
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.warningBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .upToDate: line("Recorder is up to date", dot: Theme.good)
        case .checking: line("Checking for newer use…", dot: Theme.hatch)
        case .behind: line("This device hasn’t got the latest use from iCloud.", dot: Theme.hatch)
        }
    }

    private func line(_ text: LocalizedStringKey, dot: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

private struct UsageRowView: View {
    let row: UsagePage.Row

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(row.title)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.value)
                .monospacedDigit()
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Charts

extension UsageChart.Tone {
    var color: Color {
        switch self {
        case .light: Theme.light
        case .powerSwitch: Theme.switchInk
        case .air: Theme.air
        case .water, .cool: Theme.water
        case .media: Theme.media
        case .open: Theme.warningBar
        case .heat: Theme.orange
        }
    }
}

/// A chart under its title. VoiceOver reads its totals as one element.
private struct UsageChartView: View {
    let chart: UsageChart

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch chart {
            case .strip(let strip): UsageStripChart(strip: strip)
            case .line(let line): UsageLineChart(line: line)
            case .bars(let bars): UsageBarChart(bars: bars)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(spoken))
    }

    private var title: String {
        switch chart {
        case .strip(let strip): strip.title
        case .line(let line): line.title
        case .bars(let bars): bars.title
        }
    }

    private var spoken: String {
        switch chart {
        case .strip(let strip): strip.spoken
        case .line(let line): line.spoken
        case .bars(let bars): bars.spoken
        }
    }
}

private struct UsageStripChart: View {
    let strip: UsageChart.Strip

    var body: some View {
        // Something open for a few seconds still has to be seen.
        Chart(Array(strip.drawn(least: strip.day.count / 200).enumerated()), id: \.offset) { _, piece in
            // A low, pale line where it was on at a level that wasn't recorded.
            RectangleMark(xStart: .value("From", date(piece.range.lowerBound)), xEnd: .value("To", date(piece.range.upperBound)),
                          yStart: .value("Off", 0), yEnd: .value("Level", max(piece.level ?? 0, 8)))
                .foregroundStyle(strip.tone.color.opacity(piece.level == nil ? 0.45 : 1))
        }
        .chartYScale(domain: 0...100)
        .chartYAxis(.hidden)
        .modifier(DayAxis(day: strip.day, gaps: strip.gaps))
        .frame(height: 70)
    }
}

private struct UsageLineChart: View {
    let line: UsageChart.Line

    var body: some View {
        Chart(Array(line.points.enumerated()), id: \.offset) { _, point in
            LineMark(x: .value("Time", date(point.second)), y: .value("Value", point.value), series: .value("Part", point.part))
                .foregroundStyle(line.tone.color)
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .chartYScale(domain: domain)
        .chartYAxis(.hidden)
        .modifier(DayAxis(day: line.day, gaps: line.gaps))
        .frame(height: 80)
    }

    /// Just past its lowest and highest.
    private var domain: ClosedRange<Double> {
        let values = line.points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 1
        let room = max((high - low) * 0.1, 0.5)
        return max(0, low - room)...high + room
    }
}

private func date(_ second: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(second)) }

/// Midnight to midnight, on the page's field color, with what wasn't recorded hatched.
private struct DayAxis: ViewModifier {
    let day: Range<Int>
    let gaps: [Range<Int>]

    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        let marks = marks
        content
            .chartXScale(domain: date(day.lowerBound)...date(day.upperBound))
            .chartXAxis {
                AxisMarks(values: marks) { value in
                    AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == marks.count - 1 ? .topTrailing : .top) {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.hour())
                                .font(.caption2)
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        }
                    }
                }
            }
            .chartPlotStyle { plot in
                plot.background(Theme.field).clipShape(.rect(cornerRadius: 6))
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let plot = proxy.plotFrame.map({ geometry[$0] }) {
                        ForEach(gaps, id: \.lowerBound) { gap in
                            if let from = proxy.position(forX: date(gap.lowerBound)), let to = proxy.position(forX: date(gap.upperBound)) {
                                UsageHatch()
                                    .frame(width: max(to - from, 1), height: plot.height)
                                    .offset(x: plot.minX + from, y: plot.minY)
                            }
                        }
                    }
                }
            }
    }

    /// By the clock, so they're right on a day of 23 or 25 hours too.
    private var marks: [Date] {
        let start = date(day.lowerBound)
        let hours = typeSize.isAccessibilitySize ? [12] : [6, 12, 18]
        return [start] + hours.compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: start) } + [date(day.upperBound)]
    }
}

private struct UsageBarChart: View {
    let bars: UsageChart.Bars

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let top = max(bars.days.map(\.value).max() ?? 0, 0.1)
        Chart(bars.days, id: \.start) { day in
            BarMark(x: .value("Day", name(day)), y: .value("Total", day.value), width: .ratio(0.62))
                .foregroundStyle(bars.tone.color)
                .cornerRadius(4)
                .annotation(position: .top, spacing: 2) {
                    if let label = day.label {
                        Text(label)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    }
                }
        }
        .chartXScale(domain: bars.days.map(name))
        // Room for the number over the tallest.
        .chartYScale(domain: 0...top * 1.2)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let key = value.as(String.self), let day = bars.days.first(where: { name($0) == key }) {
                        Text(date(day.start), format: .dateTime.weekday(typeSize > .xxLarge ? .narrow : .abbreviated))
                            .font(.caption2)
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plot = proxy.plotFrame.map({ geometry[$0] }) {
                    ForEach(bars.days.filter { $0.label == nil && !$0.isPending }, id: \.start) { day in
                        if let range = proxy.positionRange(forX: name(day)) {
                            let width = (range.upperBound - range.lowerBound) * 0.62
                            UsageHatch()
                                .background(Theme.field)
                                .clipShape(.rect(cornerRadius: 4))
                                .frame(width: width, height: plot.height)
                                .offset(x: plot.minX + (range.lowerBound + range.upperBound - width) / 2, y: plot.minY)
                        }
                    }
                }
            }
        }
        .frame(height: 120)
    }

    /// Each day apart, whatever its weekday's name in the language.
    private func name(_ day: UsageChart.Bars.Day) -> String { String(day.start) }
}

/// Slanted lines: time that wasn't recorded.
struct UsageHatch: View {
    var body: some View {
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: -size.height, to: size.width, by: 5) {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(lines, with: .color(Theme.hatch), lineWidth: 1.2)
        }
        .accessibilityHidden(true)
    }
}
