import SwiftUI

// F54 - the Doors page: which doors it's about in the
// lights' row of squircles, a bar for each day with openings at their real times and unlocked time along
// the bottom, and each door with bars of its own. `HomeUsageDoorPage` has the numbers; this only draws them.

extension HomeUsageDoorChoice {
    var symbol: String { self == .withLocks ? HomeUsageKind.locks.symbol : HomeUsageKind.doors.symbol }
    var color: Color { self == .withLocks ? Theme.unlocked : Theme.doorInk }
    var tint: Color { self == .withLocks ? HomeUsageKind.locks.tint : HomeUsageKind.doors.tint }
}

/// The days, and which doors (R1), as over the lights.
struct HomeUsageDoorChoices: View {
    let model: HomeUsageModel
    /// Nil until there are numbers, when only the days can be picked.
    let report: HomeUsageReport?

    private var choices: [HomeUsageDoorChoice] { HomeUsageDoorChoice.allCases.filter { report?.doors[$0] != nil } }
    private var picked: HomeUsageDoorChoice { choices.contains(model.selection.doors) ? model.selection.doors : .all }

    var body: some View {
        HomeUsageChoices(model: model) {
            if choices.count > 1 {
                HomeUsageChoice(values: choices, value: picked, name: \.name, symbol: \.symbol, color: picked.color, tint: picked.tint) { model.selection.doors = $0 }
            }
        }
        #if DEBUG
        .homeUsageStep { step in
            if case .nextPart = step, choices.count > 1 { model.selection.doors = choices.next(after: picked) }
        }
        #endif
    }
}

/// The days' bars, then By Door.
struct HomeUsageDoorsCards: View, Equatable {
    let report: HomeUsageReport
    let page: HomeUsageDoorPage
    var squareHeight: CGFloat = 18
    let openDevice: (HomeUsageDevice) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsAll = false

    /// Drawn again only for other numbers or other doors.
    static func == (a: Self, b: Self) -> Bool { a.report.id == b.report.id && a.page.choice == b.page.choice && a.squareHeight == b.squareHeight }

    private var usage: HomeUsage { report.usage }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Cards")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 9)
            Divider().overlay(Theme.rowDivider)
            HomeUsageDoorGrid(usage: usage, page: page, squareHeight: squareHeight, openDevice: openDevice).padding(.top, 12)
            ForEach(page.notes, id: \.self) { HomeUsageNote(text: $0).padding(.top, 8) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        HomeUsageCard(title: "By Door") {
            let rows = showsAll ? page.rows : Array(page.rows.prefix(4)), size = HomeUsageDoorBars.Size.row(usage.range)
            ForEach(rows) { row in
                HomeUsageDeviceRow(device: row.door.device, value: HomeUsageText.lead(row.numbers), small: HomeUsageText.openings(row.numbers), spoken: HomeUsageText.spoken(row.numbers),
                                   isFirst: row.id == rows.first?.id) {
                    HomeUsageDoorBars(days: row.days, size: size)
                        .equatable()
                        .frame(height: size.height(row.days.count))
                } action: { openDevice(row.door.device) }
                    .modifier(SpokenDays(row: row, usage: usage))
            }
            HomeUsageHours(calendar: usage.calendar).padding(.bottom, 8)
            if page.rows.count > 4 {
                Divider().overlay(Theme.rowDivider)
                Button(showsAll ? "Show Less" : "Show All \(page.rows.count)") { withAnimation(.snappy) { showsAll.toggle() } }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
            }
        }
    }

    /// The main number, with the openings and how it compares under it (R7).
    private var header: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            // The number gets all the room the title leaves, so it stays on one line.
            Text("By Day").font(.headline).accessibilityAddTraits(.isHeader).fixedSize()
            if !isLarge { Spacer(minLength: 0) }
            VStack(alignment: isLarge ? .leading : .trailing, spacing: 0) {
                Text(HomeUsageText.lead(page.numbers)).font(.title3.weight(.bold))
                if let openings = HomeUsageText.openings(page.numbers, perDay: true) { Text(openings).font(.footnote).foregroundStyle(.secondary) }
                if let trend = page.trend { HomeUsageTrendArrow(change: trend, range: usage.range, kind: .locks) }
            }
            .multilineTextAlignment(isLarge ? .leading : .trailing)
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [HomeUsageText.spoken(page.numbers), page.trend.map { HomeUsageText.spokenTrend($0, usage.range, .locks) }].compactMap(\.self).joined(separator: ", ")))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What a door's bars say: each of seven for who asks for more, and 30 or 90 in short with its numbers.
    private struct SpokenDays: ViewModifier {
        let row: HomeUsageDoorPage.Row
        let usage: HomeUsage

        func body(content: Content) -> some View {
            if usage.range != .week {
                content.accessibilityCustomContent("Days", Text(verbatim: HomeUsageText.days(row)), importance: .high)
            } else {
                content.accessibilityCustomContent("Each day", Text(verbatim: row.days.map {
                    HomeUsageText.weekday(usage.weekday($0.day), usage.calendar) + ", " + HomeUsageText.day($0, usage.calendar)
                }.joined(separator: ". ")))
            }
        }
    }
}

// MARK: The bars (R4, R5, R9)

/// Several days' bars, drawn in one go.
struct HomeUsageDoorBars: View, Equatable {
    struct Size: Equatable {
        var height: CGFloat
        var gap: CGFloat
        var radius: CGFloat
        /// Whether open locks have their symbol.
        var hasSymbols = false

        /// The page's own: as tall as the other pages' squares for a week, thinner for more days.
        static func page(_ range: HomeUsageRange, squareHeight: CGFloat) -> Size {
            let isWide = squareHeight > 18
            return switch range {
            case .week: Size(height: squareHeight, gap: 3, radius: 4, hasSymbols: true)
            case .month: Size(height: isWide ? 9 : 7, gap: 1, radius: 2)
            case .quarter: Size(height: isWide ? 4 : 3, gap: 1, radius: 1)
            }
        }

        /// A door's, under its name.
        static func row(_ range: HomeUsageRange) -> Size {
            switch range {
            case .week: Size(height: 7, gap: 2, radius: 2)
            case .month: Size(height: 3, gap: 1, radius: 1)
            // No gap: it wouldn't show, and openings and unlocked time each need a whole point.
            case .quarter: Size(height: 2, gap: 0, radius: 0)
            }
        }

        func height(_ count: Int) -> CGFloat { (height + gap) * CGFloat(count) - gap }
    }

    let days: [HomeUsageDoorDay]
    let size: Size

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Door Bars")
        #endif
        Canvas { context, canvas in
            let lock: CGFloat = HomeUsageDoorBar.lockHeight(size.height)
            var symbol = context.resolve(Image(systemName: "lock.open.fill"))
            symbol.shading = .color(Theme.unlocked)
            let tall = min(size.height - lock - 4, 13), wide = symbol.size.height > 0 ? tall * symbol.size.width / symbol.size.height : tall
            let frames = days.indices.map { CGRect(x: 0, y: (size.height + size.gap) * CGFloat($0), width: canvas.width, height: size.height) }
            var all = Path()
            for frame in frames { all.addRoundedRect(in: frame, cornerSize: CGSize(width: size.radius, height: size.radius)) }
            let bars = days.map { HomeUsageDoorBar($0, width: canvas.width, symbol: size.hasSymbols ? Double(wide) : nil) }
            func rect(_ place: Range<Double>, _ frame: CGRect, bottom: CGFloat? = nil) -> CGRect {
                CGRect(x: place.lowerBound, y: bottom.map { frame.maxY - $0 } ?? frame.minY, width: place.upperBound - place.lowerBound, height: bottom ?? frame.height)
            }
            var inside = context
            inside.clip(to: all)
            inside.fill(all, with: .color(Theme.field))
            var blank = Path(), open = Path(), unlocked = Path(), unknown: [CGRect] = []
            for (bar, frame) in zip(bars, frames) {
                for place in bar.blank { blank.addRect(rect(place, frame)) }
                for place in bar.openings { open.addRect(rect(place, frame)) }
                for place in bar.unlocked { unlocked.addRect(rect(place, frame, bottom: lock)) }
                unknown += bar.unknown.map { rect($0, frame) }
            }
            inside.fill(blank, with: .color(Theme.surface))
            inside.stroke(blank, with: .color(Theme.rowDivider), lineWidth: 0.5)
            inside.hatch(unknown, cornerRadius: 0)
            inside.fill(open, with: .color(Theme.door))
            // In front of the openings, so it's unbroken.
            inside.fill(unlocked, with: .color(Theme.unlocked))
            for (bar, frame) in zip(bars, frames) {
                for x in bar.symbols { inside.draw(symbol, in: CGRect(x: x, y: frame.minY + (frame.height - lock - tall) / 2, width: wide, height: tall)) }
            }
        }
    }
}

/// The page's bars with their days, and an hour's popover.
struct HomeUsageDoorGrid: View {
    let usage: HomeUsage
    let page: HomeUsageDoorPage
    let squareHeight: CGFloat
    let openDevice: (HomeUsageDevice) -> Void

    private struct Pick: Equatable {
        /// Its place in the page's days.
        var row: Int
        var hour: Int
    }

    @State private var pick: Pick?
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .caption2) private var weekdays = 32.0
    @ScaledMetric(relativeTo: .caption2) private var dates = 44.0

    private var calendar: Calendar { usage.calendar }
    private var isWeek: Bool { usage.range == .week }
    private var size: HomeUsageDoorBars.Size { .page(usage.range, squareHeight: squareHeight) }
    /// The days' room, leaving the bars most of it at large text sizes.
    private var inset: CGFloat { isWeek ? min(weekdays, 52) : min(dates, 64) }
    private var step: CGFloat { (width - inset) / 24 }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Grid")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                labels.padding(.trailing, 4).frame(width: inset, height: size.height(page.days.count), alignment: .leading).accessibilityHidden(true)
                HomeUsageDoorBars(days: page.days, size: size)
                    .equatable()
                    .accessibilityChildren { spoken }
            }
            .frame(height: size.height(page.days.count))
            // Over the bars, so picking an hour doesn't draw them all again.
            .overlay(alignment: .topLeading) {
                if let pick {
                    let frame = frame(pick)
                    RoundedRectangle(cornerRadius: 4).stroke(Color.primary, lineWidth: 2)
                        .frame(width: frame.width + 1, height: frame.height + 3)
                        .offset(x: frame.minX - 0.5, y: frame.minY - 1.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(.rect)
            .gesture(SpatialTapGesture().onEnded { tap in
                guard step > 0, tap.location.x >= inset else { return }
                let hour = Int((tap.location.x - inset) / step), row = Int(tap.location.y / (size.height + size.gap))
                guard 0..<24 ~= hour, page.days.indices ~= row else { return }
                pick = Pick(row: row, hour: hour)
            })
            .popover(isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }),
                     attachmentAnchor: .rect(.rect(pick.map(frame) ?? .zero)), arrowEdge: .top) {
                if let pick, page.days.indices ~= pick.row {
                    HomeUsageDoorPopover(moment: usage.moment(page, day: page.days[pick.row].day, hour: pick.hour), calendar: calendar) { device in
                        self.pick = nil
                        openDevice(device)
                    }
                }
            }
            HomeUsageHours(calendar: calendar).padding(.leading, inset)
            HomeUsageDoorKey(numbers: page.numbers, hasSymbols: size.hasSymbols).padding(.top, 8)
        }
        #if DEBUG
        .task {
            guard let square = HomeUsageOpening.current.square, HomeUsageOpening.current.kind == .doors else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            pick = page.days.lastIndex { usage.weekday($0.day) == square.weekday }.map { Pick(row: $0, hour: square.hour) }
        }
        .homeUsageStep { step in
            if case .square(let square) = step { pick = square.map { Pick(row: $0.row, hour: $0.hour) } }
        }
        #endif
    }

    private func frame(_ pick: Pick) -> CGRect {
        CGRect(x: inset + step * CGFloat(pick.hour), y: (size.height + size.gap) * CGFloat(pick.row), width: step, height: size.height)
    }

    // MARK: The days' names

    /// Each weekday, or the first, middle and last dates.
    private var labels: some View {
        VStack(alignment: .leading, spacing: isWeek ? size.gap : 0) {
            if isWeek {
                ForEach(page.days, id: \.day) { label(HomeUsageText.shortWeekday(usage.weekday($0.day), calendar)).frame(height: size.height) }
            } else if let first = page.days.first, let last = page.days.last {
                label(date(first))
                Spacer(minLength: 0)
                label(date(page.days[page.days.count / 2]))
                Spacer(minLength: 0)
                label(date(last))
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func date(_ day: HomeUsageDoorDay, isWide: Bool = false) -> String { HomeUsageText.date(usage.clock.days[day.day].start, calendar, isWide: isWide) }

    // MARK: VoiceOver (R11)

    /// Each day where it's drawn, and in a week each of its hours.
    private var spoken: some View {
        VStack(spacing: size.gap) {
            ForEach(Array(page.days.enumerated()), id: \.element.day) { index, day in
                let name = HomeUsageText.weekday(usage.weekday(day.day), calendar) + ", " + date(day, isWide: true)
                if isWeek {
                    HStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Rectangle()
                                .accessibilityElement()
                                .accessibilityLabel(Text(verbatim: HomeUsageText.weekday(usage.weekday(day.day), calendar) + ", " + HomeUsageText.hours(hour, calendar)))
                                .accessibilityValue(Text(verbatim: HomeUsageText.hour(usage.moment(page, day: day.day, hour: hour))))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction { pick = Pick(row: index, hour: hour) }
                        }
                    }
                    .frame(height: size.height)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text(verbatim: name + ". " + HomeUsageText.day(day, calendar)))
                } else {
                    Rectangle()
                        .frame(height: size.height)
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: name))
                        .accessibilityValue(Text(verbatim: HomeUsageText.day(day, calendar)))
                }
            }
        }
    }
}

/// What the bars' colors and the symbol stand for (R5).
private struct HomeUsageDoorKey: View {
    let numbers: HomeUsageDoorPage.Numbers
    let hasSymbols: Bool

    var body: some View {
        RoomFlowLayout(spacing: 14, lineSpacing: 6) {
            if numbers.hasSensors {
                item("Open") { swatch(Theme.door) }
                item("Closed") { swatch(Theme.field) }
            } else {
                // With only locks an empty bar is a locked one.
                item("Locked") { swatch(Theme.field) }
            }
            if numbers.hasLocks {
                item("Unlocked") {
                    VStack(spacing: 1) {
                        if hasSymbols { Image(systemName: "lock.open.fill").font(.system(size: 9)).foregroundStyle(Theme.unlocked) }
                        Rectangle().fill(Theme.unlocked).frame(width: 14, height: 4)
                    }
                }
            }
            NotRecordedKey(text: "Not Recorded")
        }
        // The bars say it to VoiceOver themselves.
        .accessibilityHidden(true)
    }

    private func swatch(_ color: Color) -> some View { RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 12, height: 12) }

    private func item(_ text: LocalizedStringKey, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 6) {
            mark()
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: An hour's popover

struct HomeUsageDoorPopover: View {
    let moment: HomeUsageDoorMoment
    let calendar: Calendar
    let openDevice: (HomeUsageDevice) -> Void

    private var when: String {
        [moment.choice == .all ? nil : moment.choice.name, HomeUsageText.date(moment.day, calendar)].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        // All of it scrolls, as a square's own popover does.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(HomeUsageText.title(moment, calendar)).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(when).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
                Divider().overlay(Theme.rowDivider)
                if let empty = moment.empty {
                    Text(HomeUsageText.square(empty, nil))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 10)
                } else {
                    ForEach(moment.lines) { line in
                        // A lock without a door sensor says only locked or unlocked.
                        let words = [line.states.open.map(HomeUsageText.open), line.states.unlocked.map { HomeUsageText.unlocked($0, isBeside: line.states.open != nil) }].compactMap(\.self)
                        HomeUsageDeviceRow(device: line.device, value: words[0], small: words.count > 1 ? words[1] : nil, spoken: words.joined(separator: ", "),
                                           note: HomeUsageText.recorded(line.states.recorded), isFirst: line == moment.lines.first) { EmptyView() } action: { openDevice(line.device) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 420)
        .popoverContent(width: 300, padding: 14, fitsHeight: false)
    }
}
