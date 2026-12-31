import SwiftUI

// F63 - Air on the Usage tab, and the Air page, laid out as the Lights page
// is: what it's about in one row of squircles, then the whole home by hour (`HomeUsageReadingCard`), by day,
// whose bars pick one, by room, by weekday and by device. A room opens a page of its own. `HomeUsageAir`
// has the numbers; this only draws them.

// MARK: The Usage tab's card (V1, V2)

/// Always the zones, whatever the page is set to. All of it is one button.
struct HomeUsageAirCard: View {
    let chart: HomeUsageReadingChart
    let days: HomeUsageAirDays
    /// Its page is beside the report.
    let isSelected: Bool
    let range: HomeUsageRange
    let calendar: Calendar
    let open: () -> Void

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Air")
        #endif
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider().overlay(Theme.rowDivider).padding(.bottom, 12)
                if let shares = chart.shares { HomeUsageZoneKey(shares: shares, zones: chart.zones).padding(.bottom, 12) }
                // As tall as the lights' over it, and with their gaps.
                HomeUsageZonePlot(columns: days.columns, inset: 0, gap: days.bars.count < 20 ? 4 : 2).equatable().frame(height: 96)
                HomeUsageTrendDates(bars: days.bars.map(\.span), calendar: calendar).padding(.top, 4)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .groupCard()
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text(HomeUsageKind.air.title))
        .accessibilityValue(Text(verbatim: spoken))
        .accessibilityHint(isSelected ? "Shows every type together" : "Opens its page")
        .accessibilityCustomContent(days.bars.contains { $0.span.days.count > 1 } ? "Each week" : "Each day", Text(verbatim: spokenBars))
        .accessibilityAction(.default, open)
        .accessibilityAction(named: isSelected ? "Close Air" : "Open Air", open)
    }

    /// As the lights' card has it, with the arrow beside the number.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 11) {
                squircle
                title.fixedSize()
                Spacer(minLength: 8)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    arrow
                    number
                }
                .fixedSize()
                chevron
            }
            // The largest text needs the whole width for them.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 11) {
                    squircle
                    title
                    Spacer(minLength: 8)
                    chevron
                }
                number
                arrow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 11)
        .padding(.bottom, 9)
        .padding(.horizontal, 14)
        .background(isSelected ? Theme.selection : .clear, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous))
        .padding(.horizontal, -14)
    }

    private var squircle: some View { HomeUsageSquircle(systemImage: HomeUsageKind.air.symbol, color: HomeUsageKind.air.color, tint: HomeUsageKind.air.tint) }
    private var title: some View { Text(HomeUsageKind.air.title).font(.headline) }
    private var chevron: some View { Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
    @ViewBuilder private var arrow: some View { if let trend = days.trend { HomeUsageAirArrow(change: trend, range: range, reading: .zones) } }
    private var number: some View { HomeUsageReadingNumber(value: chart.average, reading: .zones, spoken: "") }

    private var spoken: String {
        ([HomeUsageText.spoken(chart.average, trend: days.trend, range, .zones)]
            + (chart.shares.map { HomeUsageText.shares($0, of: chart.zones).map { "\(HomeUsageText.name($0.zone)) \($0.share)" } } ?? [])).joined(separator: ", ")
    }

    private var spokenBars: String {
        days.bars.map { "\(HomeUsageText.days($0.span, calendar, isSpoken: true)), \(HomeUsageText.spoken($0, .zones))" }.joined(separator: ". ")
    }
}

/// How the last 7 days compare (F50, E6), in gray as the lights' is.
struct HomeUsageAirArrow: View {
    let change: Double
    let range: HomeUsageRange
    let reading: HomeUsageReading

    var body: some View {
        Text(HomeUsageText.change(change, reading))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityLabel(Text(verbatim: HomeUsageText.spokenTrend(change, range, reading)))
    }
}

// MARK: What the page is about (V4)

/// The days and the reading. Every card under them but By Device goes by the reading.
struct HomeUsageAirChoices: View {
    let model: HomeUsageModel
    /// Nil until there are numbers, when only the days can be picked.
    let report: HomeUsageReport?
    /// A room's own page is only about what it measures.
    var room: HomeUsageRoom?

    var body: some View {
        let available = report?.usage.readings?.available(in: room?.id) ?? []
        HomeUsageChoices(model: model) {
            if let reading = model.readings.shown(available) {
                HomeUsageChoice(values: available, value: reading, name: { HomeUsageText.name($0) }, symbol: \.symbol, color: Theme.switchInk, tint: Theme.switchFill) { model.readings.reading = $0 }
                    // The only one there is says what the page is about, with nothing to tap.
                    .allowsHitTesting(available.count > 1)
                    .accessibilityHidden(available.count < 2)
            }
        }
        #if DEBUG
        .homeUsageStep { step in
            guard room == nil, let reading = model.readings.shown(available) else { return }
            if case .nextReading = step { model.readings.reading = available.next(after: reading) }
            if case .reading(let picked) = step { model.readings.reading = picked }
        }
        #endif
    }
}

extension HomeUsageReadingChoice {
    /// The one picked, or the first there is.
    func shown(_ available: [HomeUsageReading]) -> HomeUsageReading? { reading.flatMap { available.contains($0) ? $0 : nil } ?? available.first }
}

// MARK: The cards

/// A room with a page of its own, and the day that was picked where it was tapped.
struct HomeUsageAirPlace: Hashable {
    var room: HomeUsageRoom
    var day: Date?
}

/// The whole home's or the picked room's, or with `place.room` one opened from By Room, which has neither
/// By Room nor By Weekday (V7). The day picked goes with these: another range starts over.
struct HomeUsageAirCards: View, Equatable {
    let report: HomeUsageReport
    let reading: HomeUsageReading
    let place: HomeUsageReadingsPlace
    let squareHeight: CGFloat
    let openRoom: (HomeUsageAirPlace) -> Void
    let openDevice: (HomeUsageDevice) -> Void
    /// A marked change of the room these are about (F47).
    let openMarked: (HomeUsageMarkedPlace) -> Void

    @State private var picked: Date?

    init(report: HomeUsageReport, reading: HomeUsageReading, place: HomeUsageReadingsPlace, squareHeight: CGFloat = 18, day: Date? = nil,
         openRoom: @escaping (HomeUsageAirPlace) -> Void = { _ in }, openDevice: @escaping (HomeUsageDevice) -> Void,
         openMarked: @escaping (HomeUsageMarkedPlace) -> Void = { _ in }) {
        (self.report, self.reading, self.place, self.squareHeight, self.openRoom, self.openDevice, self.openMarked) = (report, reading, place, squareHeight, openRoom, openDevice, openMarked)
        _picked = State(initialValue: day)
    }

    /// Drawn again only for other numbers, another reading, or the day picked here.
    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id && a.reading == b.reading && a.place == b.place && a.squareHeight == b.squareHeight }

    private var calendar: Calendar { report.usage.calendar }
    private var room: String? { place.room?.id }
    /// Only a room's own (M5): the report is about the one that's picked, or it's a page of its own.
    private var marked: [HomeUsageMarkedChange] { room.map { HomeUsageMarkedChange.of($0, report.marked) } ?? (report.usage.isRoom ? report.marked : []) }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Air Cards")
        #endif
        let days = report.air.days(reading, room: room), bar = days?.bar(picked)
        VStack(spacing: 14) {
            HomeUsageReadingCard(report: report, reading: reading, place: place, days: bar?.days)
            if let days { byDay(days, bar) }
            if room == nil, !report.usage.isRoom {
                HomeUsageAirRoomsCard(rooms: bar.map { report.usage.rooms(reading, days: $0.days) } ?? report.air.rooms[reading] ?? [], reading: reading, range: report.usage.range,
                                      calendar: calendar) { openRoom(HomeUsageAirPlace(room: $0, day: bar?.start)) }
            }
            if room == nil, let week = report.air.weeks[reading] { HomeUsageAirWeekCard(week: week, reading: reading, calendar: calendar, height: squareHeight) }
            // Any that ran on the days shown keep the card there on a day none did.
            if !report.devices(.air, room: room).isEmpty {
                HomeUsageDevicesCard(lines: report.devices(.air, room: room, days: bar?.days), isRecorded: bar.map { report.isRecorded(.air, room: room, days: $0.days) } ?? true, calendar: calendar, openDevice: openDevice)
            }
        }
        .onChange(of: report.usage.range) { picked = nil }
    }

    private func byDay(_ days: HomeUsageAirDays, _ bar: HomeUsageTrend.Bar?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeUsageCardTitle("By Day", bar: bar, calendar: calendar, clear: { picked = nil }) {
                if let trend = days.trend { HomeUsageAirArrow(change: trend, range: report.usage.range, reading: reading) }
            }
            HomeUsageAirDaysChart(days: days, reading: reading, height: place.height, calendar: calendar, picked: days.index(picked), marked: marked, openMarked: openMarked) { picked = $0 }
                .padding(.top, 12)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        .sensoryFeedback(.selection, trigger: picked)
        #if DEBUG
        .task {
            let opening = HomeUsageOpening.current
            guard opening.kind == .air, opening.airRoom == nil, let bar = opening.bar, days.bars.indices ~= bar, days.bars[bar].value != nil else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            picked = days.bars[bar].span.start
        }
        .homeUsageStep { step in
            if case .trend(let bar) = step { picked = bar.map { days.bars[$0].span.start } }
        }
        #endif
    }
}

// MARK: By Day (V6)

private struct HomeUsageAirDaysChart: View {
    let days: HomeUsageAirDays
    let reading: HomeUsageReading
    let height: CGFloat
    let calendar: Calendar
    /// The bar that's picked, and picking one by its first day, or none.
    let picked: Int?
    var marked: [HomeUsageMarkedChange] = []
    let openMarked: (HomeUsageMarkedPlace) -> Void
    let pick: (Date?) -> Void

    @State private var width: CGFloat = 0

    private var count: Int { days.bars.count }
    /// A line's days are side by side.
    private var gap: CGFloat { reading != .zones ? 0 : count < 20 ? 4 : 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            plot
                .frame(height: height)
                .accessibilityChildren { spoken }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard width > 0 else { return }
                    toggle(min(max(Int(tap.location.x / (width + gap) * CGFloat(count)), 0), count - 1))
                })
                .padding(.top, marked.isEmpty ? 0 : HomeUsageMarkedIcons.top)
                .overlay { if !marked.isEmpty { HomeUsageMarkedIcons(changes: marked, bars: days.bars.map(\.span), calendar: calendar, open: openMarked) } }
            HomeUsageTrendDates(bars: days.bars.map(\.span), calendar: calendar)
        }
    }

    @ViewBuilder private var plot: some View {
        if reading == .zones { HomeUsageZonePlot(columns: days.columns, inset: 0, gap: gap, picked: picked).equatable() } else {
            HomeUsageReadingPlot(reading: reading, all: days.bars.map { $0.value?.number }, picked: picked).equatable()
        }
    }

    /// A second tap shows every day again. One without a reading has nothing to pick.
    private func toggle(_ index: Int) {
        if index == picked { pick(nil) } else if days.bars[index].value != nil { pick(days.bars[index].span.start) }
    }

    /// Each day for VoiceOver, where it's drawn.
    private var spoken: some View {
        HStack(spacing: gap) {
            ForEach(Array(days.bars.enumerated()), id: \.offset) { index, bar in
                Rectangle()
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: HomeUsageText.days(bar.span, calendar, isSpoken: true)))
                    .accessibilityValue(Text(verbatim: HomeUsageText.spoken(bar, reading)))
                    .accessibilityAddTraits(index == picked ? [.isButton, .isSelected] : bar.value == nil ? [] : .isButton)
                    .accessibilityActions {
                        if bar.value != nil || index == picked { Button(index == picked ? "Show All Days" : bar.span.days.count == 1 ? "Show This Day" : "Show This Week") { toggle(index) } }
                    }
                    .accessibilityAction { toggle(index) }
            }
        }
    }
}

// MARK: By Room (V7)

private struct HomeUsageAirRoomsCard: View {
    let rooms: [HomeUsageReadingRoom]
    let reading: HomeUsageReading
    let range: HomeUsageRange
    let calendar: Calendar
    let open: (HomeUsageRoom) -> Void

    var body: some View {
        // Lines are all on one scale (Q4).
        let scale = HomeUsageReadingScale(rooms.flatMap(\.hours).compactMap(\.self).map { HomeUsageText.shown($0, reading) }, reading)
        VStack(alignment: .leading, spacing: 0) {
            HomeUsageCardTitle("By Room")
            if rooms.isEmpty { Text("No reading").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12) }
            ForEach(rooms) { room in
                HomeUsagePlaceRow(name: room.room.name, value: HomeUsageText.number(room.average, reading), change: room.trend.map { HomeUsageText.change($0, reading) }, spoken: spoken(room),
                                  isFirst: room.id == rooms.first?.id, actionName: "Open Room", action: { open(room.room) }) {
                    Group {
                        if reading == .zones { HomeUsageZonePlot(columns: room.columns, inset: 0).equatable() } else {
                            Canvas { context, size in
                                context.line(room.hours.map { $0.map { HomeUsageText.shown($0, reading) } }, scale, in: size, color: .primary,
                                             style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round), inset: 1)
                            }
                        }
                    }
                    .frame(height: 30)
                }
            }
            if !rooms.isEmpty { HomeUsageHours(calendar: calendar) }
            // Its purifier was off.
            if rooms.contains(where: { $0.columns.contains(.none(.notRecorded)) }) { NotRecordedKey(text: "No reading").padding(.top, 8) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        #if DEBUG
        .homeUsageStep { step in
            if case .airRoom(true) = step, let first = rooms.first { open(first.room) }
        }
        #endif
    }

    private func spoken(_ room: HomeUsageReadingRoom) -> String {
        [HomeUsageText.spoken(room.average, trend: room.trend, range, reading), reading == .zones ? HomeUsageText.worst(room, calendar) : HomeUsageText.highest(room, calendar)]
            .compactMap(\.self).joined(separator: ", ")
    }
}

// MARK: By Weekday (V8)

private struct HomeUsageAirWeekCard: View {
    let week: HomeUsageAirWeek
    let reading: HomeUsageReading
    let calendar: Calendar
    let height: CGFloat

    @ScaledMetric(relativeTo: .caption2) private var labels = 32.0

    private let gap: CGFloat = 2
    private var inset: CGFloat { min(labels, 52) }

    var body: some View {
        // In the unit it's shown in, as the line's scale is.
        let range = week.range.map { HomeUsageText.shown($0.lowerBound, reading)...HomeUsageText.shown($0.upperBound, reading) } ?? 0...0
        let least = HomeUsageReadingScale([range.lowerBound, range.upperBound], reading).low
        VStack(alignment: .leading, spacing: 0) {
            HomeUsageCardTitle("By Weekday")
            HStack(spacing: 0) {
                HomeUsageWeekdayNames(weekdays: week.weekdays, calendar: calendar, width: inset, height: height, gap: gap)
                HomeUsageSquares(color: Theme.accent, squares: week.squares.map { $0.map(shown) }, most: range.upperBound, least: least, isGood: reading == .zones, inset: gap, gap: gap)
                    .equatable()
                    .frame(height: (height + gap) * CGFloat(week.squares.count) - gap)
                    .accessibilityChildren { spoken }
            }
            .padding(.top, 12)
            HomeUsageHours(calendar: calendar).padding(.leading, inset)
            FlowKey {
                if reading == .zones {
                    HomeUsageSwatch(color: .usageGood(50), text: "Half good or less")
                    HomeUsageSwatch(color: .usageGood(100), text: "All good")
                } else if let highest = week.range?.upperBound {
                    HomeUsageSwatch(color: Theme.accent.usageShade(range.lowerBound - least, of: range.upperBound - least), text: "Lowest")
                    HomeUsageSwatch(color: Theme.accent, text: "Highest, \(HomeUsageText.number(highest, reading))")
                }
                if week.squares.joined().contains(.notRecorded) { NotRecordedKey(text: "No reading") }
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
    }

    private func shown(_ square: HomeUsage.Square) -> HomeUsage.Square {
        if case .amount(let value) = square { .amount(HomeUsageText.shown(value, reading)) } else { square }
    }

    /// A weekday at a time: its highest and lowest hours.
    private var spoken: some View {
        VStack(spacing: gap) {
            ForEach(Array(week.weekdays.enumerated()), id: \.offset) { index, weekday in
                Rectangle()
                    .frame(height: height)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: HomeUsageText.weekday(weekday, calendar)))
                    .accessibilityValue(Text(verbatim: HomeUsageText.line(week.numbers(index), reading, calendar)))
            }
        }
    }
}

// MARK: A room (V7)

/// One room's own page, from By Room: its hours, its days and its devices. The reading is the page's it
/// came from; its icons are its own.
struct HomeUsageAirRoomPage: View {
    let model: HomeUsageModel
    let place: HomeUsageAirPlace

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choice: HomeUsageReadingChoice
    @State private var width: CGFloat = 0
    @State private var openDevice: HomeUsageDevice?
    @State private var openMarked: HomeUsageMarkedPlace?

    init(model: HomeUsageModel, place: HomeUsageAirPlace) {
        (self.model, self.place) = (model, place)
        // A launch argument's icons are for the page it opens.
        _choice = State(initialValue: HomeUsageReadingChoice(HomeUsageOpening.current.airRoom == place.room.name ? .current : HomeUsageOpening()))
    }

    private var room: HomeUsageRoom { place.room }

    var body: some View {
        let report: HomeUsageReport? = if case .report(let report) = model.answer { report } else { nil }
        let layout = HomeUsageLayout(width: min(width, 700), isLargeText: typeSize.isAccessibilitySize)
        ScrollView {
            VStack(spacing: 14) {
                HomeUsageAirChoices(model: model, report: report, room: room)
                Group {
                    if let report, let reading = model.readings.shown(report.usage.readings?.available(in: room.id) ?? []) {
                        HomeUsageAirCards(report: report, reading: reading, place: HomeUsageReadingsPlace(labels: layout.labels, height: layout.lineHeight, choice: choice, room: room),
                                          day: place.day) { openDevice = $0 } openMarked: { openMarked = $0 }
                            .equatable()
                    } else {
                        Text(report == nil ? "" : "Nothing recorded for it yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .groupCard()
                    }
                }
                .modifier(HomeUsageBehind(isBehind: model.isBehind))
            }
            .frame(maxWidth: 700)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        #if DEBUG
        .defaultScrollAnchor(HomeUsageOpening.current.scroll.map { UnitPoint(x: 0.5, y: $0) })
        #endif
        .environment(\.showsUsageRoom, false)
        .background(Theme.ground)
        .navigationTitle(room.name)
        .navigationSubtitle(HomeUsageKind.air.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $openDevice) { HomeUsageDevicePage(device: $0) }
        .navigationDestination(item: $openMarked) { HomeUsageMarkedPage(model: model, place: $0) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(LoadsHomeUsage(model: model))
        #if DEBUG
        .task(id: report != nil) {
            guard let report, let place = model.takeOpeningMarked(HomeUsageMarkedChange.of(room.id, report.marked)) else { return }
            // This screen has to be in first.
            try? await Task.sleep(for: .seconds(1))
            openMarked = place
        }
        #endif
    }
}
