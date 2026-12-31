import SwiftUI

// F34 - the first card on the Air page (F63): a room's air
// quality, humidity or temperature as a line, over the hours of what may change it. `HomeUsageReadingChart`
// has every number; this only draws them. Zones are columns instead, and for the whole home it's the
// average of all rooms (F36).

/// What the card is set to. It goes with the page (Q1a, Q5). A room's page from By Room has icons and an
/// hour of its own (F63).
@Observable
final class HomeUsageReadingChoice {
    var reading: HomeUsageReading?
    /// An icon stays set while another reading is shown, also one that doesn't have that choice.
    var states: HomeUsageReadingStates
    /// The hour that's marked; its popover may be closed.
    var hour: Int?
    init(_ opening: HomeUsageOpening = .current) {
        reading = opening.reading
        states = opening.readingStates
    }

    func clearHours() {
        states = [:]
        hour = nil
    }

    func clear() {
        reading = nil
        clearHours()
    }
}

/// How the card fits its page, and what it's set to.
struct HomeUsageReadingsPlace: Equatable {
    /// The names' column.
    var labels: CGFloat = 84
    /// The line's.
    var height: CGFloat = 104
    var choice = HomeUsageReadingChoice()
    /// The room, on a page opened from By Room (F63).
    var room: HomeUsageRoom?

    static func == (a: Self, b: Self) -> Bool { a.labels == b.labels && a.height == b.height && a.choice === b.choice && a.room == b.room }
}

extension HomeUsageReading {
    var symbol: String {
        let kind: SensorReading.Kind? = switch self {
        case .airQuality: .airQuality
        case .humidity: .humidity
        case .temperature: .temperature
        case .zones: nil
        }
        guard let kind else { return "chart.bar.fill" }
        return SensorReading(id: "", kind: kind, value: 0, sensorName: "").systemImage
    }
}

extension HomeUsageReadingRow.Kind {
    /// All Together's colors, with the humidifier's own blue beside the purifier's teal.
    var color: Color {
        switch self {
        case .purifier: HomeUsageType.air.color
        case .humidifier: Theme.water
        case .heating: HomeUsageType.heating.color
        case .inUse: HomeUsageType.inUse.color
        case .door: HomeUsageType.doors.color
        }
    }

    var tint: Color {
        switch self {
        case .purifier: HomeUsageType.air.tint
        case .humidifier: Theme.waterTint
        case .heating: HomeUsageType.heating.tint
        case .inUse: HomeUsageType.inUse.tint
        case .door: HomeUsageType.doors.tint
        }
    }

    var symbol: String {
        switch self {
        case .purifier: "air.purifier.fill"
        case .humidifier: "humidifier.fill"
        case .heating: HomeUsageType.heating.symbol
        case .inUse: HomeUsageType.inUse.symbol
        case .door: HomeUsageType.doors.symbol
        }
    }
}

extension HomeUsageZone {
    var color: Color { Theme.zones[rawValue - 1] }
}

/// Whole Home, or one room (F63, V5).
struct HomeUsageReadingCard: View {
    let report: HomeUsageReport
    let reading: HomeUsageReading
    let place: HomeUsageReadingsPlace
    /// The day or week that's picked in By Day.
    var days: Range<Int>?

    @State private var charts = HomeUsageReadingCharts()

    private var title: String {
        (place.room ?? (report.usage.isRoom ? report.usage.readings?.rooms.first?.room : nil))?.name ?? String(localized: "Whole Home")
    }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Readings")
        #endif
        let choice = place.choice
        if let chart = charts.chart(report, reading, choice.states, room: place.room?.id, days: days) {
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageCardTitle(verbatim: title) { HomeUsageReadingNumber(value: chart.average, reading: reading, none: HomeUsageText.none(chart), spoken: HomeUsageText.spokenAverage(chart)) }
                HomeUsageReadingRoomCard(report: report, chart: chart, place: place)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .groupCard()
            .sensoryFeedback(.selection, trigger: choice.states)
            #if DEBUG
            .homeUsageStep { step in
                if case .fan(let state) = step { choice.states[.purifier] = state }
            }
            #endif
        }
    }
}

/// The chart that's shown, worked out again only when something changed.
@MainActor
private final class HomeUsageReadingCharts {
    private struct Key: Equatable {
        var report: UUID
        var reading: HomeUsageReading
        var states: HomeUsageReadingStates
        var room: String?
        var days: Range<Int>?
    }

    private var kept: (key: Key, chart: HomeUsageReadingChart?)?

    func chart(_ report: HomeUsageReport, _ reading: HomeUsageReading, _ states: HomeUsageReadingStates, room: String?, days: Range<Int>?) -> HomeUsageReadingChart? {
        // As it opens, it's in the report already.
        if room == nil, days == nil, states.isEmpty { return report.air.charts[reading] }
        let key = Key(report: report.id, reading: reading, states: states, room: room, days: days)
        if let kept, kept.key == key { return kept.chart }
        let chart = report.usage.chart(reading, states, isCombined: room == nil && !report.usage.isRoom, room: room, days: days)
        kept = (key, chart)
        return chart
    }
}

/// The card's only average, with its unit on the same line (Q6, Q8). Also on the Usage tab's card (F63).
struct HomeUsageReadingNumber: View {
    let value: Double?
    let reading: HomeUsageReading
    /// Why there's no number.
    var none = HomeUsageText.square(.notRecorded, nil)
    let spoken: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(HomeUsageText.number(value, reading)).font(.title3.weight(.bold))
                    if let unit = HomeUsageText.unit(reading) { Text(unit).font(.footnote).foregroundStyle(.secondary) }
                }
            } else {
                Text(verbatim: "–").font(.title3.weight(.bold))
                Text(none).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }
}

// MARK: One room, or all of them as one

private struct HomeUsageReadingRoomCard: View {
    let report: HomeUsageReport
    let chart: HomeUsageReadingChart
    let place: HomeUsageReadingsPlace

    /// The popover's: how far down the rows it was tapped, and the side with more room.
    private struct Pick: Equatable {
        var y: CGFloat?
        var edge = Edge.top
    }

    @State private var pick: Pick?
    @State private var size = CGSize.zero
    @State private var rowsPlace = HomeUsageHoursPlace()
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var scale = 1.0

    private var calendar: Calendar { report.usage.calendar }
    private var choice: HomeUsageReadingChoice { place.choice }
    private var isLarge: Bool { typeSize.isAccessibilitySize }
    private var inset: CGFloat { isLarge ? 0 : min(place.labels * scale, 150) }
    private var step: CGFloat { max(size.width - inset, 0) / 24 }
    private var marked: Int? { isLarge ? choice.hour : nil }

    var body: some View {
        if !chart.lanes.isEmpty {
            HomeUsageButtonRows(items: chart.lanes) { HomeUsageReadingIcon(lane: $0, reading: chart.reading) { choice.states[$0] = $1 } }
                .padding(.vertical, 12)
        }
        if let shares = chart.shares {
            HomeUsageZoneKey(shares: shares, zones: chart.zones).padding(.top, chart.lanes.isEmpty ? 12 : 0).padding(.bottom, 12)
        }
        rows.padding(.top, chart.lanes.isEmpty && chart.shares == nil ? 12 : 0)
        HomeUsageHourPicker(calendar: calendar, hint: "Shows everything at that hour") { show($0) }.padding(.leading, inset)
        key.padding(.vertical, 8)
        #if DEBUG
            .task {
                // On the page that's opened by an argument, not the one under it.
                guard let hour = HomeUsageOpening.current.readingHour, HomeUsageOpening.current.airRoom == place.room?.name else { return }
                // The screen has to be in first.
                try? await Task.sleep(for: .seconds(1.5))
                show(hour)
            }
        #endif
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 3) {
            line.padding(.bottom, 5)
            ForEach(chart.lanes) { lane in
                HomeUsageHoursRow(strip: lane.strip, color: lane.row.kind.color, height: 24, labels: inset, marked: marked, pick: { tap($0, at: $1) }) {
                    Text(HomeUsageText.name(lane.row.kind))
                        .hoursLabel(height: 34)
                        .accessibilityValue(Text(verbatim: HomeUsageText.row(lane, calendar)))
                }
                .font(.footnote.weight(.semibold))
            }
        }
        // Over the rows, so picking an hour doesn't draw them all again.
        .overlay(alignment: .topLeading) {
            if let hour = choice.hour, !isLarge {
                HomeUsageHourMark(width: step + 1, height: size.height + 4).offset(x: inset + step * CGFloat(hour) + 0.5, y: -2)
            }
        }
        .hoursArea(size: $size, place: rowsPlace)
        .popover(isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }),
                 attachmentAnchor: .rect(.rect(.hours(choice.hour ?? 0, y: pick?.y, inset: inset, size: size))), arrowEdge: pick?.edge ?? .top) {
            if let hour = choice.hour { HomeUsageReadingPopover(moment: report.usage.moment(hour, in: chart), calendar: calendar) }
        }
    }

    private var line: some View {
        let label = HomeUsageText.label(chart.reading)
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text(label.name).font(.footnote.weight(.semibold))
                Text(label.detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: isLarge ? .infinity : nil, alignment: .leading)
            .frame(width: isLarge ? nil : inset, alignment: .leading)
            .accessibilityHidden(true)
            plot
                .frame(height: place.height)
                .overlay {
                    if let marked {
                        GeometryReader { proxy in
                            HomeUsageHourMark(width: proxy.size.width / 24 + 1, height: proxy.size.height + 4)
                                .offset(x: proxy.size.width / 24 * CGFloat(marked) + 0.5, y: -2)
                        }
                    }
                }
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in
                    let width = size.width - inset
                    if width > 0 { self.tap(min(max(Int(tap.location.x / width * 24), 0), 23), at: tap.location.y) }
                })
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: HomeUsageText.name(chart.reading)))
                .accessibilityValue(Text(verbatim: HomeUsageText.line(chart.line, chart.reading, calendar)))
        }
    }

    @ViewBuilder private var plot: some View {
        if chart.reading == .zones { HomeUsageZonePlot(columns: chart.columns, all: chart.matching == nil ? nil : chart.all).equatable() } else { HomeUsageReadingPlot(reading: chart.reading, all: chart.all, matching: chart.matching).equatable() }
    }

    /// The hour stays marked after its popover closes, so another reading can be compared at it. A
    /// tap on it then clears it.
    private func tap(_ hour: Int, at y: CGFloat) {
        if choice.hour == hour { choice.hour = nil } else { show(hour, at: y) }
    }

    private func show(_ hour: Int, at y: CGFloat? = nil) {
        choice.hour = hour
        pick = Pick(y: y, edge: rowsPlace.edge)
    }

    private var key: some View {
        FlowKey {
            if chart.matching != nil {
                if chart.reading == .zones {
                    HomeUsageLineKey(isDashed: true, text: "Good or better, all hours", color: .primary)
                } else {
                    HomeUsageLineKey(isDashed: false, text: "Hours that match")
                    HomeUsageLineKey(isDashed: true, text: "All hours")
                }
            }
            if let rooms = HomeUsageText.rooms(chart.rooms) { Text(rooms).font(.caption).foregroundStyle(.secondary) }
            // A purifier that was off has no reading either.
            if chart.columns.contains(.none(.notRecorded)) { NotRecordedKey(text: "No reading") } else if chart.lanes.contains(where: { $0.strip.squares.contains(.notRecorded) }) {
                NotRecordedKey()
            }
        }
    }
}

/// An icon that goes from all hours to only when it's on, then only when it's off (Q5).
private struct HomeUsageReadingIcon: View {
    let lane: HomeUsageReadingChart.Lane
    let reading: HomeUsageReading
    let set: (HomeUsageReadingRow.Kind, Bool?) -> Void

    private var row: HomeUsageReadingRow { lane.row }
    private var kind: HomeUsageReadingRow.Kind { row.kind }
    private var name: String { HomeUsageText.name(kind) }

    var body: some View {
        let choices: [Bool?] = [nil] + row.choices(reading)
        HomeUsageCycle(values: choices, value: lane.state, name: { HomeUsageText.state($0, row) }, pick: { set(kind, $0) }) {
            VStack(spacing: 6) {
                HomeUsageStateSquircle(systemImage: kind.symbol, color: kind.color, tint: kind.tint, state: lane.state)
                // As wide as its longest name, so the icons stay where they are.
                ZStack {
                    ForEach([true, false], id: \.self) { Text(HomeUsageText.state($0, row)).fontWeight(.semibold).hidden() }
                    Text(name).hidden()
                    if let state = lane.state { Text(HomeUsageText.state(state, row)).fontWeight(.semibold) } else { Text(name) }
                }
                .font(.caption2)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: HomeUsageText.state(lane.state, row)))
    }
}

/// On has a ring around it, off only an outline.
struct HomeUsageStateSquircle: View {
    let systemImage: String
    let color: Color
    let tint: Color
    let state: Bool?

    var body: some View {
        HomeUsageSquircle(systemImage: systemImage, color: color, tint: state == false ? .clear : tint)
            .overlay {
                switch state {
                case true?: RoomShortcutShape().stroke(color, lineWidth: 2).padding(-3)
                case false?: RoomShortcutShape().stroke(color, lineWidth: 1.5)
                case nil: EmptyView()
                }
            }
    }
}

/// A line of the key, as the chart draws it.
struct HomeUsageLineKey: View {
    let isDashed: Bool
    let text: LocalizedStringKey
    /// Unless it's the line's own.
    var color: Color?
    var isLarge = false

    var body: some View {
        HStack(spacing: 6) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 1))
                path.addLine(to: CGPoint(x: 18, y: 1))
            }
            .stroke(color ?? (isDashed ? HomeUsageReadingPlot.dashed : Color.primary), style: isDashed ? HomeUsageReadingPlot.dashes : StrokeStyle(lineWidth: 2))
            .frame(width: 18, height: 2)
            Text(text).font(isLarge ? .footnote : .caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The zones the room reported, each with its share (Z3).
struct HomeUsageZoneKey: View {
    let shares: HomeUsageZoneShares
    let zones: [HomeUsageZone]

    var body: some View {
        RoomFlowLayout(spacing: 12, lineSpacing: 4) {
            ForEach(HomeUsageText.shares(shares, of: zones), id: \.zone) { zone, share in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(zone.color).frame(width: 10, height: 10)
                    Text(HomeUsageText.name(zone)).foregroundStyle(.secondary)
                    Text(share).fontWeight(.semibold).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.footnote)
    }
}

// MARK: The line

nonisolated extension GraphicsContext {
    /// The middle of each hour's or day's column, nil where there's no reading.
    func points(_ values: [Double?], _ scale: HomeUsageReadingScale, in size: CGSize, inset: CGFloat = 0) -> [CGPoint?] {
        values.enumerated().map { hour, value in
            // The squares' own places: a gap of 2 before each.
            value.map { CGPoint(x: size.width / CGFloat(values.count) * (CGFloat(hour) + 0.5) + 1, y: min(max(size.height * (1 - scale.place($0)), inset), size.height - inset)) }
        }
    }

    static func runs(_ points: [CGPoint?], through rect: CGRect) -> Bool {
        points.indices.contains { hour in
            guard let from = points[hour] else { return false }
            let to = (hour + 1 < points.count ? points[hour + 1] : nil) ?? from
            // Close enough for two hours beside each other.
            return (0...8).contains { rect.contains(CGPoint(x: from.x + (to.x - from.x) * CGFloat($0) / 8, y: from.y + (to.y - from.y) * CGFloat($0) / 8)) }
        }
    }

    /// Broken where there's no reading, with a dot for an hour that has none beside it. `inset` keeps
    /// it off the edges.
    func line(_ values: [Double?], _ scale: HomeUsageReadingScale, in size: CGSize, color: Color, style: StrokeStyle, inset: CGFloat = 0) {
        var path = Path(), dots = Path()
        let points = points(values, scale, in: size, inset: inset)
        for (hour, at) in points.enumerated() {
            guard let at else { continue }
            let hasBefore = hour > 0 && points[hour - 1] != nil, hasAfter = hour + 1 < points.count && points[hour + 1] != nil
            if hasBefore { path.addLine(to: at) } else { path.move(to: at) }
            if !hasBefore, !hasAfter { dots.addEllipse(in: CGRect(x: at.x - 2.5, y: at.y - 2.5, width: 5, height: 5)) }
        }
        stroke(path, with: .color(color), style: style)
        fill(dots, with: .color(color))
    }
}

/// A reading by hour, or by day (F63, V10).
struct HomeUsageReadingPlot: View, Equatable {
    let reading: HomeUsageReading
    let all: [Double?]
    var matching: [Double?]?
    /// The day that's picked; the rest is dimmed.
    var picked: Int?
    /// The dashed line's color and the other's beside it: before and after a change (F47).
    var allColor = Self.dashed
    var color = Color.primary
    /// Room under the top rule for its label, so no line runs through it (F47).
    var hasHeadroom = false

    static let dashed = Color(uiColor: .secondaryLabel)
    static let dashes = StrokeStyle(lineWidth: 1.5, dash: [4, 4])

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Reading Line")
        #endif
        func shown(_ values: [Double?]) -> [Double?] { values.map { $0.map { HomeUsageText.shown($0, reading) } } }
        let all = shown(all), matching = matching.map(shown)
        let values = (all + (matching ?? [])).compactMap(\.self), fitted = HomeUsageReadingScale(values, reading)
        // Without a reading there's no scale either, only its rules.
        let hasScale = !values.isEmpty
        return Canvas { context, size in
            var scale = fitted
            if hasHeadroom, let most = values.max(), size.height > 0 {
                // The label's height, what's over and under it, and half the line.
                scale = fitted.leaving((context.resolve(Text(verbatim: "0").font(.caption2)).measure(in: size).height + 6) / size.height, over: most)
            }
            let labels = [(0.0, scale.high), (0.5, (scale.low + scale.high) / 2), (1.0, scale.low)].map { at, value in
                (y: min(size.height * at, size.height - 0.5),
                 text: context.resolve(Text(value.formatted(.number.precision(.fractionLength(0...1)))).font(.caption2).foregroundStyle(.secondary)))
            }
            for label in labels { context.fill(Path(CGRect(x: 0, y: label.y, width: size.width, height: 0.5)), with: .color(Theme.hatch)) }
            let lines = [all, matching ?? []].map { context.points($0, scale, in: size) }
            /// Under its rule, else over it, where no line runs through it.
            func places(onRight: Bool) -> [(rect: CGRect, isClear: Bool)] {
                labels.map { label in
                    let text = label.text.measure(in: size)
                    let all = [label.y + 2, label.y - 2 - text.height].filter { $0 >= 0 && $0 + text.height <= size.height }.map { y in
                        CGRect(x: onRight ? size.width - text.width : 0, y: y, width: text.width, height: text.height)
                    }
                    let clear = all.first { rect in !lines.contains { GraphicsContext.runs($0, through: rect.insetBy(dx: -3, dy: -2)) } }
                    return (clear ?? all.first ?? .zero, clear != nil)
                }
            }
            // On the right, unless only the left is clear.
            let right = places(onRight: true), left = places(onRight: false)
            for (label, place) in zip(labels, right.allSatisfy(\.isClear) || !left.allSatisfy(\.isClear) ? right : left) {
                // Nothing is needed at a bottom of 0.
                if hasScale, label.y < size.height - 1 || scale.low != 0 { context.draw(label.text, in: place.rect) }
            }
            let solid = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            if let matching {
                context.line(all, scale, in: size, color: allColor, style: Self.dashes)
                context.line(matching, scale, in: size, color: color, style: solid)
            } else {
                var line = context
                if picked != nil { line.opacity = 0.35 }
                line.line(all, scale, in: size, color: .primary, style: solid)
            }
            if let picked, let at = lines[0][picked] {
                context.fill(Path(ellipseIn: CGRect(x: at.x - 7, y: at.y - 7, width: 14, height: 14)), with: .color(Theme.surface))
                context.fill(Path(ellipseIn: CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)), with: .color(.primary))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

// MARK: Zones (F36, Z2, Z4)

private extension GraphicsContext {
    /// Hours or days split by the time in each zone, best at the bottom. Hours over the rows are at the
    /// squares' own places, with `inset` before the first.
    func columns(_ columns: [HomeUsageReadingChart.Column], colors: [Color], in size: CGSize, inset: CGFloat, gap: CGFloat, seam: CGFloat, picked: Int?) {
        let width = (size.width - inset - gap * CGFloat(columns.count - 1)) / CGFloat(columns.count)
        var missing: [CGRect] = []
        for (hour, column) in columns.enumerated() {
            let frame = CGRect(x: inset + (width + gap) * CGFloat(hour), y: 0, width: width, height: size.height)
            let whole = Path(roundedRect: frame, cornerRadius: min(3, width / 3))
            switch column {
            case .shares(let shares):
                var inside = self
                if let picked, picked != hour { inside.opacity = 0.35 }
                inside.clip(to: whole)
                var bottom = size.height
                for zone in HomeUsageZone.allCases where shares[zone] > 0 {
                    let height = size.height * shares[zone], top = bottom - height
                    // A thin line of the card between two, where there's room for it.
                    let line = top > 0.5 && height > 2 * seam ? seam : 0
                    inside.fill(Path(CGRect(x: frame.minX, y: top + line, width: width, height: height - line)), with: .color(colors[zone.rawValue - 1]))
                    bottom = top
                }
            case .none(.notRecorded): missing.append(frame)
            // As the rows' squares: blank, so it isn't taken for a zone.
            case .none(.unmatched), .none(.amount), .none(.nothing): fill(whole, with: .color(Theme.field.opacity(0.35)))
            case .none(.pending), .none(.skipped): stroke(whole, with: .color(Theme.rowDivider), lineWidth: 0.5)
            }
        }
        hatch(missing, cornerRadius: min(3, width / 3))
    }
}

struct HomeUsageZonePlot: View, Equatable {
    let columns: [HomeUsageReadingChart.Column]
    /// Good or better over all hours, with an icon set.
    var all: [Double?]?
    /// Before the first column.
    var inset: CGFloat = 2
    var gap: CGFloat = 2
    var seam: CGFloat = 1
    /// The day that's picked; the others are dimmed (F63, V6).
    var picked: Int?

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Zones")
        #endif
        let colors = Theme.zones
        Canvas { context, size in
            context.columns(columns, colors: colors, in: size, inset: inset, gap: gap, seam: seam, picked: picked)
            guard let all else { return }
            let scale = HomeUsageReadingScale([], .zones)
            // On an edge of the card's color, since the zones under it are light and dark.
            context.line(all, scale, in: size, color: Theme.surface, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round), inset: 2)
            context.line(all, scale, in: size, color: .primary, style: HomeUsageReadingPlot.dashes, inset: 2)
        }
    }
}

// MARK: An hour's popover (Q7)

struct HomeUsageReadingPopover: View {
    let moment: HomeUsageReadingMoment
    let calendar: Calendar

    var body: some View {
        // All of it scrolls, as the other popovers do.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageMomentHeader(moment: moment.when, calendar: calendar, when: HomeUsageText.when(moment, calendar))
                if let zones = moment.zones {
                    // The zones say it; what's left out of them is under the last.
                    let shares = HomeUsageText.shares(zones, of: HomeUsageZone.allCases.filter { zones[$0] > 0 })
                    ForEach(shares, id: \.zone) { zone, share in
                        Divider().overlay(Theme.rowDivider)
                        HomeUsageMomentRow(color: zone.color, name: HomeUsageText.name(zone), value: share)
                    }
                    if let off = HomeUsageText.off(moment) {
                        Text(off).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 7)
                    }
                } else if moment.when.averaged > 0 {
                    Divider().overlay(Theme.rowDivider)
                    HomeUsageMomentRow(color: Color(uiColor: .label), name: HomeUsageText.name(moment.reading), note: HomeUsageText.off(moment), value: HomeUsageText.value(moment),
                                       spoken: moment.value.map { HomeUsageText.spokenValue($0, moment.reading) })
                }
                ForEach(moment.lines) { line in
                    Divider().overlay(Theme.rowDivider)
                    HomeUsageMomentRow(color: line.row.kind.color, name: HomeUsageText.name(line), value: HomeUsageText.value(line))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 420)
        .popoverContent(width: 300, padding: 14, fitsHeight: false)
    }
}
