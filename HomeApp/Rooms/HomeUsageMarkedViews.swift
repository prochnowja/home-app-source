import SwiftUI

// F47 - a marked change on the Air page: its icon over By Day, and
// the Change page, as on Lights: gray before, blue after, then the hours. `HomeUsageMarkedChange` has every
// number; this only draws them.

// MARK: The icons over By Day (M5)

/// Each change's icon on its day with a dashed line under it, over a chart of `height` that begins `top`
/// further down. Those too close to tap apart are one with their number.
struct HomeUsageMarkedIcons: View {
    /// Room for the icons, as over the lights' bars.
    static let top: CGFloat = 48

    let changes: [HomeUsageMarkedChange]
    let bars: [HomeUsageTrend.Bar]
    let calendar: Calendar
    let open: (HomeUsageMarkedPlace) -> Void

    @State private var width: CGFloat = 0

    private let target: CGFloat = 44
    private typealias Group = (position: CGFloat, marks: Range<Int>)

    /// An icon stays within the card; its line is where its day is.
    private var groups: [Group] {
        guard width > 0 else { return [] }
        return HomeUsageTrend.groups(changes.map { min(max(place($0), 18), width - 18) }, least: target)
    }

    private func place(_ change: HomeUsageMarkedChange) -> CGFloat { HomeUsageTrend.position(change.day, in: bars) * width }

    var body: some View {
        let groups = groups
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var dashes = Path()
                for group in groups {
                    let x = group.marks.count == 1 ? place(changes[group.marks.lowerBound]) : group.position
                    dashes.move(to: CGPoint(x: x, y: 40))
                    dashes.addLine(to: CGPoint(x: x, y: size.height))
                }
                context.stroke(dashes, with: .color(Color(uiColor: .secondaryLabel)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            // A tap between the icons is for the day under it.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(groups, id: \.marks.lowerBound) { icon($0) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder private func icon(_ group: Group) -> some View {
        let own = changes[group.marks]
        SwiftUI.Group {
            if own.count == 1, let change = own.first {
                Button { open(change.place) } label: { label { HomeUsageMarkedIcon(change: change) } }
                    .accessibilityLabel(Text(verbatim: HomeUsageText.spoken(change, calendar)))
                    .accessibilityHint("Shows before and after")
            } else {
                Menu {
                    ForEach(own) { change in
                        Button("\(change.mark.title), \(HomeUsageText.date(change.date, calendar))", systemImage: change.mark.symbol) { open(change.place) }
                    }
                } label: { label { HomeUsageMarkCount(count: own.count) } }
                    .menuIndicator(.hidden)
                    .accessibilityLabel(Text(verbatim: own.map { HomeUsageText.spoken($0, calendar) }.joined(separator: ". ")))
                    .accessibilityActions { ForEach(own) { change in Button("Open \(HomeUsageText.spoken(change, calendar))") { open(change.place) } } }
            }
        }
        .buttonStyle(.plain)
        .offset(x: group.position - target / 2)
    }

    private func label(@ViewBuilder _ icon: () -> some View) -> some View {
        icon()
            // Always over its day, so it can't grow over the next one.
            .dynamicTypeSize(.large)
            .frame(width: target, height: target)
            .contentShape(.rect)
    }
}

/// What changed, in the accent as a change on the lights has it.
struct HomeUsageMarkedIcon: View {
    let change: HomeUsageMarkedChange

    var body: some View {
        IconSquare(systemImage: change.mark.symbol, color: Theme.accent, tint: Theme.selection, active: true, size: 32).accessibilityHidden(true)
    }
}

// MARK: The Change page (M6)

/// Which change is open: the numbers under it can be worked out again meanwhile.
struct HomeUsageMarkedPlace: Hashable {
    var id: String
    var room: HomeUsageRoom
}

extension HomeUsageReport {
    /// Nil when it isn't on the days shown any more, or was deleted.
    func marked(_ place: HomeUsageMarkedPlace) -> HomeUsageMarkedChange? { marked.first { $0.id == place.id } }
}

extension HomeUsageMarkedChange {
    var place: HomeUsageMarkedPlace { HomeUsageMarkedPlace(id: id, room: room) }
    var kind: HomeUsageReadingRow.Kind { device.subject.kind == .humidifier ? .humidifier : .purifier }

    /// The one picked, or the first of its own.
    func shown(_ picked: Setting?) -> Setting { picked.flatMap { settings.contains($0) ? $0 : nil } ?? settings[0] }
}

extension HomeUsageMarkedChange.Setting {
    var symbol: String {
        switch self {
        case .misting: "humidifier.fill"
        case .notMisting: "humidifier"
        case .fanOn: "air.purifier.fill"
        }
    }

    var color: Color {
        switch self {
        case .misting: HomeUsageReadingRow.Kind.humidifier.color
        case .notMisting: Theme.slate
        case .fanOn: HomeUsageReadingRow.Kind.purifier.color
        }
    }

    var tint: Color {
        switch self {
        case .misting: HomeUsageReadingRow.Kind.humidifier.tint
        case .notMisting: Theme.slateTint
        case .fanOn: HomeUsageReadingRow.Kind.purifier.tint
        }
    }
}

/// The days, and which readings are compared.
struct HomeUsageMarkedChoices: View {
    let model: HomeUsageModel
    /// Nil when it isn't on the days shown, which only the days can change.
    let change: HomeUsageMarkedChange?

    var body: some View {
        HomeUsageChoices(model: model) {
            if let change, !change.comparisons.isEmpty {
                let setting = change.shown(model.markedSetting)
                HomeUsageChoice(values: change.settings, value: setting, name: { HomeUsageText.name($0) }, symbol: \.symbol, color: setting.color, tint: setting.tint) { model.markedSetting = $0 }
                    // A purifier's only one says what the numbers are about, with nothing to tap.
                    .allowsHitTesting(change.settings.count > 1)
                    .accessibilityHidden(change.settings.count < 2)
            }
        }
    }
}

/// Over the Air page or a room's own; beside the report on a wide screen the same cards are in its column.
struct HomeUsageMarkedPage: View {
    let model: HomeUsageModel
    let place: HomeUsageMarkedPlace

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0

    var body: some View {
        let report: HomeUsageReport? = if case .report(let report) = model.answer { report } else { nil }
        let change = report?.marked(place)
        let layout = HomeUsageLayout(width: width, isLargeText: typeSize.isAccessibilitySize)
        ScrollView {
            VStack(spacing: 14) {
                HomeUsageMarkedChoices(model: model, change: change)
                HomeUsageMarkedCards(change: change, setting: model.markedSetting, calendar: report?.usage.calendar ?? .current, height: layout.lineHeight, isWide: layout.isWide)
                    .modifier(HomeUsageBehind(isBehind: model.isBehind))
            }
            .frame(maxWidth: layout.isWide ? 1000 : 700)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        #if DEBUG
        .defaultScrollAnchor(HomeUsageOpening.current.scroll.map { UnitPoint(x: 0.5, y: $0) })
        #endif
        .background(Theme.ground)
        .navigationTitle("Change")
        .navigationSubtitle(place.room.name)
        .navigationBarTitleDisplayMode(.inline)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(LoadsHomeUsage(model: model))
    }
}

struct HomeUsageMarkedCards: View {
    /// Nil when it isn't on the days shown any more, or was deleted.
    let change: HomeUsageMarkedChange?
    let setting: HomeUsageMarkedChange.Setting?
    let calendar: Calendar
    /// Of the lines by hour.
    let height: CGFloat
    /// Two columns, where there's room.
    var isWide = false

    var body: some View {
        if let change {
            let setting = change.shown(setting), comparison = change.comparisons[setting]
            let head = HomeUsageMarkedHead(change: change, setting: setting, comparison: comparison, calendar: calendar)
            let rest = VStack(spacing: 14) {
                if let comparison, comparison.before != nil {
                    HomeUsageMarkedHours(comparison: comparison, calendar: calendar, height: height).id(setting)
                }
                HomeUsageMarkedPurifier(purifier: comparison?.purifier, others: change.others, calendar: calendar)
            }
            if isWide, comparison?.before != nil {
                HStack(alignment: .top, spacing: HomeUsageLayout.gap) {
                    head.frame(maxWidth: .infinity)
                    rest.frame(maxWidth: .infinity)
                }
            } else {
                head
                rest
            }
        } else {
            Text(HomeUsageText.notShown)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .groupCard()
        }
    }
}

/// What changed, both numbers and the difference, and each day.
private struct HomeUsageMarkedHead: View {
    let change: HomeUsageMarkedChange
    let setting: HomeUsageMarkedChange.Setting
    let comparison: HomeUsageMarkedChange.Comparison?
    let calendar: Calendar

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title.padding(.bottom, 12)
            Divider().overlay(Theme.rowDivider).padding(.bottom, 12)
            if let comparison {
                numbers(comparison)
                if let why = HomeUsageText.why(comparison) { note(why).padding(.top, 8) }
                if !comparison.bars.isEmpty { days(comparison.bars).padding(.top, 14) }
            } else { note(HomeUsageText.noReading) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var title: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            IconSquare(systemImage: change.mark.symbol, color: change.kind.color, tint: change.kind.tint, active: true, size: 44).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            VStack(alignment: .leading, spacing: 0) {
                Text(change.mark.title).font(.subheadline.weight(.semibold))
                Text("\(change.room.name) · \(HomeUsageText.date(change.date, calendar))").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if comparison != nil { Text(HomeUsageText.name(setting)).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: !isLarge, vertical: true) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(Text(verbatim: "\(change.mark.title), \(change.device.name), \(change.room.name), \(HomeUsageText.date(change.date, calendar, isWide: true))\(comparison == nil ? "" : ", " + HomeUsageText.name(setting))"))
    }

    private func numbers(_ comparison: HomeUsageMarkedChange.Comparison) -> some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 18))
        return layout {
            if let before = comparison.before {
                number("Before", before, HomeUsageChangeBars.before)
                number("After", comparison.after, HomeUsageChangeBars.after)
                if !isLarge { Spacer(minLength: 0) }
            }
            Text(HomeUsageText.result(comparison.result, setting))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PM2.5")
        .accessibilityValue(Text(verbatim: HomeUsageText.spoken(comparison, setting)))
        .accessibilityCustomContent("Each day", Text(verbatim: HomeUsageText.spoken(comparison.bars, .airQuality, calendar)))
    }

    private func number(_ name: LocalizedStringKey, _ value: Double?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HomeUsageSwatch(color: color, text: name)
            Text(value.map { HomeUsageText.number($0, .airQuality) } ?? "–").font(.headline).monospacedDigit()
        }
        .fixedSize()
    }

    private func days(_ bars: [HomeUsageChange.Bar]) -> some View {
        let changed = bars.firstIndex { $0.side == .during }
        return VStack(alignment: .leading, spacing: 4) {
            HomeUsageChangeBars(bars: bars, changed: changed.map { $0..<$0 + 1 } ?? 0..<0).equatable().frame(height: 96)
            HStack(spacing: 0) {
                if let first = bars.first, let last = bars.last {
                    Text(HomeUsageText.date(first.date, calendar))
                    Spacer(minLength: 4)
                    Text(HomeUsageText.date(last.date, calendar))
                }
            }
            .modifier(HomeUsageAxisText())
            if bars.contains(where: { $0.value == nil && $0.side != .during }) { NotRecordedKey(text: "No reading").padding(.top, 4) }
        }
    }
}

/// The same readings by clock hour, before dashed.
private struct HomeUsageMarkedHours: View {
    let comparison: HomeUsageMarkedChange.Comparison
    let calendar: Calendar
    let height: CGFloat

    @State private var hour: Int?
    @State private var width: CGFloat = 0

    private var step: CGFloat { width / 24 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("By Hour").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(HomeUsageText.label(.airQuality).detail).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.bottom, 9)
            Divider().overlay(Theme.rowDivider).padding(.bottom, 14)
            HomeUsageReadingPlot(reading: .airQuality, all: comparison.hoursBefore, matching: comparison.hoursAfter.isEmpty ? .init(repeating: nil, count: 24) : comparison.hoursAfter,
                                 allColor: HomeUsageChangeBars.before, color: HomeUsageChangeBars.after, hasHeadroom: true)
                .equatable()
                .frame(height: height)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in if width > 0 { hour = min(max(Int(tap.location.x / step), 0), 23) } })
                .overlay(alignment: .topLeading) {
                    if let hour { HomeUsageHourMark(width: step + 1, height: height + 4).offset(x: step * CGFloat(hour) - 0.5, y: -2) }
                }
                .popover(isPresented: Binding(get: { hour != nil }, set: { if !$0 { hour = nil } }), attachmentAnchor: .rect(.rect(CGRect(x: step * CGFloat(hour ?? 0), y: 0, width: step, height: height)))) {
                    if let hour { popover(hour) }
                }
                .accessibilityElement()
                .accessibilityLabel("PM2.5 by hour")
                .accessibilityValue(Text(verbatim: spoken))
            HomeUsageHourPicker(calendar: calendar, hint: "Shows before and after at that hour") { hour = $0 }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        #if DEBUG
        .task {
            guard let opening = HomeUsageOpening.current.changeHour else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            hour = opening
        }
        #endif
    }

    private var spoken: String {
        let before = String(localized: "Before: \(HomeUsageText.line(comparison.hoursBefore, .airQuality, calendar))")
        return comparison.hoursAfter.isEmpty ? before : before + ". " + String(localized: "After: \(HomeUsageText.line(comparison.hoursAfter, .airQuality, calendar))")
    }

    private func popover(_ hour: Int) -> some View {
        func value(_ hours: [Double?]) -> (shown: String, spoken: String) {
            guard hours.indices ~= hour, let value = hours[hour] else { return (String(localized: "No reading"), String(localized: "No reading")) }
            return (HomeUsageText.value(value, .airQuality), HomeUsageText.spokenValue(value, .airQuality))
        }
        let before = value(comparison.hoursBefore), after = value(comparison.hoursAfter)
        return VStack(alignment: .leading, spacing: 0) {
            Text(HomeUsageText.hours(hour, calendar)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
            Divider().overlay(Theme.rowDivider)
            HomeUsageMomentRow(color: HomeUsageChangeBars.before, name: String(localized: "Before"), value: before.shown, spoken: before.spoken)
            Divider().overlay(Theme.rowDivider)
            HomeUsageMomentRow(color: HomeUsageChangeBars.after, name: String(localized: "After"), value: after.shown, spoken: after.spoken)
        }
        .popoverContent(width: 240, padding: 14)
    }
}

/// The purifier's speed on both sides, and what else was different (M11).
private struct HomeUsageMarkedPurifier: View {
    let purifier: HomeUsageMarkedChange.Purifier?
    let others: [HomeUsageMarkedChange.Other]
    let calendar: Calendar

    private struct Row: Identifiable {
        var id: String
        var name: String
        var detail: String?
        var value: String
    }

    private var rows: [Row] {
        var rows: [Row] = []
        if let purifier {
            if let speed = purifier.speed { rows.append(Row(id: "speed", name: String(localized: "Speed, before and after"), value: HomeUsageText.speed(speed))) } else if purifier.before != nil || purifier.after != nil {
                rows.append(Row(id: "before", name: String(localized: "Speed Before"), value: HomeUsageText.speed(purifier.before)))
                if purifier.hasAfter { rows.append(Row(id: "after", name: String(localized: "Speed After"), value: HomeUsageText.speed(purifier.after))) }
            }
            if let modes = purifier.modes { rows.append(Row(id: "mode", name: String(localized: "Mode"), value: HomeUsageText.modes(modes))) }
        }
        return rows + others.map { Row(id: $0.id, name: $0.mark.title, detail: $0.device, value: HomeUsageText.date($0.date, calendar)) }
    }

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            HomeUsageCard(title: rows.count > others.count ? "Purifier" : "Also Changed") {
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider().overlay(Theme.rowDivider) }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            names(row)
                            Spacer(minLength: 10)
                            Text(row.value).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            names(row)
                            Text(row.value).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                    .monospacedDigit()
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private func names(_ row: Row) -> some View {
        Text(row.name)
        if let detail = row.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
    }
}
