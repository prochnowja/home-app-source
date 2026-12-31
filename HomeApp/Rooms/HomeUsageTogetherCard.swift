import SwiftUI

// P3 - All Together (T1 to T5; option B): a row of 24 hours
// for each type of device, all on one clock. `HomeUsageTogether` has the numbers; this only draws them.

extension HomeUsageType {
    /// The kinds' own colors.
    var color: Color {
        switch self {
        case .inUse: Theme.good
        case .shade: Theme.accent
        case .brightness: Theme.daylight
        default: kind?.color ?? Theme.accent
        }
    }

    var tint: Color {
        switch self {
        case .inUse: Theme.goodBackground
        case .shade: Theme.switchFill
        case .brightness: Theme.daylightTint
        default: kind?.tint ?? Theme.off
        }
    }

    /// Its icon's, where the row's color is too pale for one.
    var ink: Color {
        switch self {
        case .shade: Theme.switchInk
        case .brightness: Theme.daylightInk
        case .doors: Theme.doorInk
        default: color
        }
    }

    var symbol: String {
        switch self {
        case .shade: "blinds.horizontal.closed"
        case .brightness: "sun.max.fill"
        case .mainLights, .secondaryLights: lights.symbol
        default: kind?.symbol ?? "person.fill"
        }
    }
}

struct HomeUsageTogetherCard: View, Equatable {
    let report: HomeUsageReport
    /// The room the numbers are for; nil for all of them.
    let room: String?
    /// The names' column.
    let labels: CGFloat
    /// Room for a room's buttons beside its rows (R11).
    var isWide = false
    let model: HomeUsageModel
    var openDevice: (HomeUsageDevice) -> Void = { _ in }

    private struct Pick: Equatable {
        var hour: Int
        /// How far down the rows it was tapped; nil when it wasn't.
        var y: CGFloat?
        /// The side of the rows with more of the screen left, so the popover shows the most.
        var edge = Edge.top
        var moment: HomeUsageTogether.Moment
    }

    @State private var open: HomeUsageType?
    @State private var pick: Pick?
    @State private var size = CGSize.zero
    @State private var place = HomeUsageHoursPlace()
    /// Only When (R6). It goes with the page, and with the room.
    @State private var when = HomeUsageOpening.current.when
    @State private var narrowed = HomeUsageNarrowed()
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var scale = 1.0

    /// Drawn again only for other numbers. What's hidden is observed.
    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id && a.room == b.room && a.labels == b.labels && a.isWide == b.isWide && a.model === b.model }

    private var calendar: Calendar { report.usage.calendar }
    private var hasPatterns: Bool { report.usage.patterns != nil }
    private var hasWhen: Bool { report.usage.hasWhen }
    private var reading: HomeUsageNarrowed.Reading { narrowed.reading(report, when, model.place) }
    private var starts: Set<HomeUsageType> { HomeUsagePatterns.startsHidden(report.usage) }
    private var hidden: Set<HomeUsageType> { model.hidden[room, initial: starts] }
    /// At the largest text a name goes over its row, which then has the whole width.
    private var isLarge: Bool { typeSize.isAccessibilitySize }
    private var inset: CGFloat { isLarge ? 0 : min(labels * scale, 150) }
    private var step: CGFloat { max(size.width - inset, 0) / 24 }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Together")
        #endif
        let reading = reading, hidden = hidden, lanes = reading.together.lanes.filter { !hidden.contains($0.type) }
        HomeUsageCard(title: room == nil ? "Whole Home" : "All Together") {
            if hasWhen, isWide {
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 0) { choices(reading, hidden) }.frame(width: 270)
                    VStack(alignment: .leading, spacing: 0) { chart(reading, lanes) }.padding(.top, 12)
                }
            } else {
                choices(reading, hidden)
                chart(reading, lanes)
            }
            HomeUsageSunRow(model: model)
        }
        #if DEBUG
        .task {
            guard let hour = HomeUsageOpening.current.hour else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            show(hour)
        }
        .onAppear {
            guard open == nil, let type = HomeUsageOpening.current.type else { return }
            open = type
            // Locks starts hidden, and an argument can't tap its icon.
            if hidden.contains(type) { model.hidden.toggle(type, in: room, initial: starts) }
        }
        .homeUsageStep { step in
            if case .type(let type) = step { toggle(type) }
            if case .hour(let hour) = step { if let hour { show(hour) } else { pick = nil } }
        }
        #endif
    }

    @ViewBuilder private func choices(_ reading: HomeUsageNarrowed.Reading, _ hidden: Set<HomeUsageType>) -> some View {
        let types = reading.together.lanes.map(\.type)
        HomeUsageTypeButtons(types: types, hidden: hidden) { type in
            withAnimation(.snappy) { model.hidden.toggle(type, in: room, initial: starts) }
        } only: { type in
            withAnimation(.snappy) { model.hidden.showOnly(type, of: types, in: room, initial: starts) }
        }
        .padding(.vertical, 12)
        if !reading.topics.isEmpty {
            Divider().overlay(Theme.rowDivider)
            HomeUsageWhenButtons(topics: reading.topics, when: when.only(reading.topics), match: reading.together.match) { new in
                withAnimation(.snappy) { when = new }
            }
            if !isWide { Divider().overlay(Theme.rowDivider).padding(.bottom, 12) }
        }
    }

    @ViewBuilder private func chart(_ reading: HomeUsageNarrowed.Reading, _ lanes: [HomeUsageTogether.Lane]) -> some View {
        if lanes.isEmpty {
            HomeUsageNote(text: String(localized: "Everything is hidden. Tap an icon to show it.")).padding(.bottom, 8)
        } else {
            if let sun = reading.sun { HomeUsageSunTimes(sun: sun, calendar: calendar, isLarge: isLarge).padding(.leading, inset) }
            rows(lanes, sun: reading.sun)
            hours.padding(.leading, inset)
            key(lanes).padding(.vertical, 8)
        }
    }

    // MARK: Rows

    private func rows(_ lanes: [HomeUsageTogether.Lane], sun: HomeUsageSun?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lanes) { lane in
                let isOpen = open == lane.type, canOpen = room == nil || !lane.devices.isEmpty
                let isTall = lane.type == .brightness, labelHeight: CGFloat = isTall && !isLarge ? 52 : 34
                HomeUsageHoursRow(strip: lane.strip, color: lane.type.color, height: isTall ? HomeUsageLightBars.height : 24, labels: inset, marked: marked,
                                  isBars: isTall, lights: lane.lights, sun: isLarge ? sun : nil, pick: { show($0, at: $1) }) {
                    if canOpen {
                        Button { toggle(lane.type) } label: {
                            HStack(spacing: 4) {
                                Text(lane.type.title)
                                Image(systemName: "chevron.forward")
                                    .imageScale(.small)
                                    .foregroundStyle(.tertiary)
                                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                            }
                            .hoursLabel(height: labelHeight)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: lane.type.spokenTitle))
                        .accessibilityValue(Text(verbatim: spoken(lane.strip, lane.type) + ". "
                            + (isOpen ? String(localized: "Expanded") : String(localized: "Collapsed"))))
                        .accessibilityHint(room == nil ? "Shows its rooms" : "Shows its devices")
                    } else {
                        Text(lane.type.title)
                            .hoursLabel(height: labelHeight)
                            .accessibilityLabel(Text(verbatim: lane.type.spokenTitle))
                            .accessibilityValue(Text(verbatim: HomeUsageText.wholeRow(lane.strip.squares, lane.type, calendar, lights: lane.lights)))
                    }
                }
                .font(.footnote.weight(.semibold))
                if isOpen, canOpen {
                    ForEach(room == nil ? lane.rooms : lane.devices) { row in
                        HomeUsageHoursRow(strip: row.strip, color: lane.type.color, height: 18, labels: inset, marked: marked, sun: isLarge ? sun : nil, pick: { show($0, at: $1) }) {
                            let spoken = Text(verbatim: spoken(row.strip, lane.type, isOne: room != nil))
                            if room == nil {
                                Button { model.pick(HomeUsageRoom(id: row.id, name: row.name)) } label: { Text(row.name).hoursLabel(height: 30, indent: 10) }
                                    .buttonStyle(.plain)
                                    .accessibilityValue(spoken)
                                    .accessibilityHint("Picks this room")
                            } else if let device = report.usage.device(row.id) {
                                Button { openDevice(device) } label: { Text(row.name).hoursLabel(height: 30, indent: 10) }
                                    .buttonStyle(.plain)
                                    .accessibilityValue(spoken)
                                    .accessibilityHint("Opens its usage")
                            } else {
                                Text(row.name).hoursLabel(height: 24, indent: 10).accessibilityValue(spoken)
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay { if !isLarge { HomeUsageSunLines(sun: sun).padding(.leading, inset) } }
        // Over the rows, so picking an hour doesn't draw them all again.
        .overlay(alignment: .topLeading) {
            if let pick, !isLarge {
                HomeUsageHourMark(width: step + 1, height: size.height + 4)
                    .offset(x: inset + step * CGFloat(pick.hour) + 0.5, y: -2)
            }
        }
        .hoursArea(size: $size, place: place)
        // Newer numbers came in under it.
        .onChange(of: report.id) { if let pick { show(pick.hour, at: pick.y) } }
        .onChange(of: when) { if let pick { show(pick.hour, at: pick.y) } }
        .popover(isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }),
                 attachmentAnchor: .rect(.rect(anchor)), arrowEdge: pick?.edge ?? .top) {
            if let pick { HomeUsageTogetherPopover(moment: pick.moment, usage: report.usage, isRoom: room != nil) }
        }
    }

    private func spoken(_ strip: HomeUsageTogether.Strip, _ type: HomeUsageType, isOne: Bool = false) -> String {
        type == .doors || type == .locks ? HomeUsageText.openRow(strip, type, report.usage, isOne: isOne)
            : HomeUsageText.wholeRow(strip.squares, type, calendar, isOne: isOne)
    }

    private var anchor: CGRect { .hours(pick?.hour ?? 0, y: pick?.y, inset: inset, size: size) }

    /// The hour each row marks for itself, where names between the rows are in the way of one mark.
    private var marked: Int? { isLarge ? pick?.hour : nil }

    private func toggle(_ type: HomeUsageType) { withAnimation(.snappy) { open = open == type ? nil : type } }

    private func show(_ hour: Int, at y: CGFloat? = nil) {
        let shown = Set(HomeUsageType.allCases).subtracting(hidden)
        pick = Pick(hour: hour, y: y, edge: hasWhen && place.edge == .bottom ? .bottom : .top, moment: reading.together.moment(hour, of: shown, in: report.usage, isRoom: room != nil))
    }

    // MARK: Under the rows

    private var hours: some View { HomeUsageHourPicker(calendar: calendar, hint: "Shows everything on then") { show($0) } }

    private func key(_ lanes: [HomeUsageTogether.Lane]) -> some View {
        let isMissing = lanes.contains { $0.strip.squares.contains(.notRecorded) }
        let hasDots = lanes.contains { !$0.strip.dots.isEmpty }, hasLocks = lanes.contains { $0.type == .locks }
        let longer: LocalizedStringKey = hasLocks || lanes.contains { $0.type == .doors } ? "Stronger color means on or open for longer." : "Stronger color means on for longer."
        return Group {
            if hasPatterns {
                VStack(alignment: .leading, spacing: 6) {
                    if let brightness = lanes.first(where: { $0.type == .brightness }) {
                        RoomFlowLayout(spacing: 14, lineSpacing: 6) {
                            if let lights = brightness.lights {
                                HomeUsageSwatch(color: Theme.daylight, text: "Daylight in the room")
                                HomeUsageSwatch(color: Theme.light, text: "Added by lights")
                                if zip(brightness.strip.squares, lights).contains(where: { if case .amount = $0 { $1 == nil } else { false } }) {
                                    HomeUsageSwatch(color: Theme.mixedLight, text: "Not told apart")
                                }
                            } else { HomeUsageSwatch(color: Theme.daylight, text: "Room brightness") }
                        }
                    }
                    FlowKey {
                        keyText(lanes.contains { $0.type == .shade } ? "Stronger color means on for longer or open further." : longer)
                        if hasDots { LeftOpenKey(hasLocks: hasLocks) }
                        if isMissing { NotRecordedKey() }
                    }
                }
            } else {
                FlowKey {
                    keyText(longer)
                    if hasDots { LeftOpenKey(hasLocks: hasLocks) }
                    if isMissing { NotRecordedKey() }
                }
            }
        }
    }

    private func keyText(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// What a dot means (F21, D5). The rows say it to VoiceOver themselves.
private struct LeftOpenKey: View {
    let hasLocks: Bool

    var body: some View {
        HStack(spacing: 6) {
            HomeUsageDot()
            Text(hasLocks ? "Left open or unlocked" : "Left open").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

/// A color of the brightness bars, and what it stands for.
struct HomeUsageSwatch: View {
    let color: Color
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 12, height: 12)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// A row's name, wrapped rather than cut off, all of it to tap.
    func hoursLabel(height: CGFloat, indent: CGFloat = 0) -> some View {
        multilineTextAlignment(.leading)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, indent)
            .padding(.trailing, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .contentShape(.rect)
    }
}

/// The coordinates of all the rows.
nonisolated private let hoursSpace = "HomeUsageHours"

/// Where the rows are on the screen. Not state, so scrolling draws nothing again.
final class HomeUsageHoursPlace {
    fileprivate(set) var above: CGFloat = 0, below: CGFloat = 0
    /// The side of the rows with more of the screen left, so a popover shows the most.
    var edge: Edge { above > below ? .bottom : .top }
}

extension View {
    /// Around all the rows, for `HomeUsageHoursRow`'s taps and the popover's place.
    func hoursArea(size: Binding<CGSize>, place: HomeUsageHoursPlace) -> some View {
        coordinateSpace(.named(hoursSpace))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size.wrappedValue = $0 }
            .onGeometryChange(for: [CGFloat].self) { proxy in
                let frame = proxy.frame(in: .scrollView)
                return [frame.minY, (proxy.bounds(of: .scrollView)?.height ?? 0) - frame.maxY]
            } action: { (place.above, place.below) = ($0[0], $0[1]) }
    }
}

extension CGRect {
    /// An hour beside all the rows, or the one that was tapped when they may not leave room on the
    /// screen.
    static func hours(_ hour: Int, y: CGFloat?, inset: CGFloat, size: CGSize) -> CGRect {
        let step = max(size.width - inset, 0) / 24
        let column = CGRect(x: inset + step * CGFloat(hour), y: 0, width: step, height: size.height)
        guard size.height > 320 else { return column }
        return CGRect(x: column.minX, y: min(max(y ?? 12, 12), size.height - 12) - 12, width: step, height: 24)
    }
}

/// The hours under the rows. VoiceOver goes through them here instead of 24 squares in every row.
struct HomeUsageHourPicker: View {
    let calendar: Calendar
    let hint: LocalizedStringKey
    let show: (Int) -> Void

    /// The hour VoiceOver is on.
    @State private var hour = 12

    var body: some View {
        HomeUsageHours(calendar: calendar).overlay {
            Color.clear
                .accessibilityElement()
                .accessibilityLabel("Hour")
                .accessibilityValue(Text(verbatim: HomeUsageText.hours(hour, calendar)))
                .accessibilityHint(hint)
                .accessibilityAddTraits(.isButton)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: hour = min(hour + 1, 23)
                    case .decrement: hour = max(hour - 1, 0)
                    @unknown default: break
                    }
                }
                .accessibilityAction { show(hour) }
        }
    }
}

/// A name, and 24 hours beside it, or under it at the largest text.
struct HomeUsageHoursRow<Label: View>: View {
    let strip: HomeUsageTogether.Strip
    let color: Color
    let height: CGFloat
    /// The names' column; none at the largest text.
    let labels: CGFloat
    let marked: Int?
    /// Bars for a light level, not squares (R4), with what the lights add.
    var isBars = false
    var lights: [Double?]?
    /// Its own lines, where names between the rows are in the way of one.
    var sun: HomeUsageSun?
    /// The hour, and how far down all the rows.
    let pick: (Int, CGFloat) -> Void
    @ViewBuilder let label: Label

    @State private var frame = CGRect.zero
    private var width: CGFloat { frame.width }

    var body: some View {
        let layout = labels == 0 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            label.frame(width: labels == 0 ? nil : labels)
            squares
                .frame(height: height)
                .overlay { HomeUsageSunLines(sun: sun) }
                .overlay(alignment: .topLeading) {
                    if let marked {
                        HomeUsageHourMark(width: width / 24 + 1, height: height + 4).offset(x: width / 24 * CGFloat(marked) + 0.5, y: -2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: labels == 0 ? nil : .infinity)
                .contentShape(.rect)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(hoursSpace)) } action: { frame = $0 }
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard width > 0 else { return }
                    pick(min(max(Int(tap.location.x / width * 24), 0), 23), frame.minY + tap.location.y)
                })
                // Its name says the busiest hour, and the hours below open the popover.
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var squares: some View {
        if isBars { HomeUsageLightBars(strip: strip, lights: lights).equatable() } else {
            HomeUsageSquares(color: color, squares: [strip.squares], most: strip.most, inset: 2, gap: 2, dots: strip.dots).equatable()
        }
    }
}

/// Around the hour that's picked.
struct HomeUsageHourMark: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 5).stroke(Color.primary, lineWidth: 2)
            .frame(width: width, height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Icons with their names, in one line while those fit, else in fewer columns.
struct HomeUsageButtonRows<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let button: (Item) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if items.count <= 6 { line } else { lines(of: 4) }
            lines(of: 3)
            lines(of: 2)
            // The largest text on a small iPhone.
            lines(of: 1)
        }
    }

    private var line: some View {
        HStack(alignment: .top, spacing: 4) { ForEach(items) { button($0) } }
    }

    private func lines(of count: Int) -> some View {
        HomeUsageButtonGrid(count: count) { ForEach(items) { button($0) } }
    }
}

/// Columns of the same width, each at least as wide as the widest button, so that `ViewThatFits` knows
/// when they don't fit: a `Grid` adds up each column's own width, then shares the row out evenly.
private struct HomeUsageButtonGrid: Layout {
    let count: Int
    private let gap = CGSize(width: 4, height: 8)

    private func column(_ width: CGFloat?, _ subviews: Subviews) -> CGFloat {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        guard let width, width.isFinite else { return widest }
        return max((width - gap.width * CGFloat(count - 1)) / CGFloat(count), widest)
    }

    private func heights(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: count).map { start in
            subviews[start..<min(start + count, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = column(proposal.width, subviews), heights = heights(width, subviews)
        return CGSize(width: (width + gap.width) * CGFloat(count) - gap.width, height: heights.reduce(0, +) + gap.height * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = column(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in heights(width, subviews).enumerated() {
            for index in row * count..<min((row + 1) * count, subviews.count) {
                subviews[index].place(at: CGPoint(x: bounds.minX + (width + gap.width) * CGFloat(index - row * count), y: y), proposal: ProposedViewSize(width: width, height: height))
            }
            y += height + gap.height
        }
    }
}

// MARK: Showing and hiding (T2)

private struct HomeUsageTypeButtons: View {
    let types: [HomeUsageType]
    let hidden: Set<HomeUsageType>
    let toggle: (HomeUsageType) -> Void
    let only: (HomeUsageType) -> Void

    var body: some View {
        HomeUsageButtonRows(items: types) { button($0) }
    }

    private func button(_ type: HomeUsageType) -> some View {
        let isShown = !hidden.contains(type)
        return Button { toggle(type) } label: {
            VStack(spacing: 4) {
                HomeUsageSquircle(systemImage: type.symbol, color: isShown ? type.ink : Color(uiColor: .tertiaryLabel), tint: isShown ? type.tint : .clear)
                    .overlay { if !isShown { RoomShortcutShape().stroke(Theme.rowDivider, lineWidth: 1) } }
                Text(type.title)
                    .font(.caption2)
                    .foregroundStyle(isShown ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        // Touch and hold shows only this one.
        .buttonStyle(RoomShortcutStyle { only(type) })
        .sensoryFeedback(.selection, trigger: isShown)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: type.spokenTitle))
        .accessibilityValue(isShown ? "Shown" : "Hidden")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { toggle(type) }
        .accessibilityAction(named: "Show Only This") { only(type) }
    }
}

// MARK: An hour's popover (T4)

struct HomeUsageTogetherPopover: View {
    let moment: HomeUsageTogether.Moment
    let usage: HomeUsage
    let isRoom: Bool

    private var calendar: Calendar { usage.calendar }

    var body: some View {
        // All of it scrolls, as a square's own popover does.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageMomentHeader(moment: moment, calendar: calendar)
                if moment.lines.isEmpty, moment.averaged > 0 {
                    Divider().overlay(Theme.rowDivider)
                    Text(HomeUsageText.square(.nothing, .lights))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                }
                ForEach(moment.lines) { line in
                    Divider().overlay(Theme.rowDivider)
                    row(line)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 420)
        .popoverContent(width: 300, padding: 14, fitsHeight: false)
    }

    private func row(_ line: HomeUsageTogether.Moment.Line) -> some View {
        HomeUsageMomentRow(color: line.type.color, name: HomeUsageText.name(line, isRoom: isRoom), note: HomeUsageText.left(line, usage) ?? HomeUsageText.lightKind(line),
                           value: HomeUsageText.value(line), detail: HomeUsageText.detail(line))
    }
}

/// The hour, and the days it's about.
struct HomeUsageMomentHeader: View {
    let moment: HomeUsageTogether.Moment
    let calendar: Calendar
    /// Instead of the days.
    var when: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(HomeUsageText.hours(moment.hour, calendar)).font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(when ?? HomeUsageText.when(moment, calendar)).font(.footnote).foregroundStyle(.secondary)
            if let recorded = moment.recorded {
                Text("\(recorded / 60) min of it recorded").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 8)
    }
}

/// A row's color and name, with its number on the right.
struct HomeUsageMomentRow: View {
    let color: Color
    let name: String
    /// Under the name.
    var note: String?
    let value: String
    /// Under the number.
    var detail: String?
    /// The number for VoiceOver, where it's said differently.
    var spoken: String?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 11, height: 11)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    Text(name)
                    if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 0) {
                    Text(value).accessibilityLabel(Text(verbatim: spoken ?? value))
                    if let detail { Text(detail).font(.footnote) }
                }
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                // On one line; the name wraps first.
                .layoutPriority(1)
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}
