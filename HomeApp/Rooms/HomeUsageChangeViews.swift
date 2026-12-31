import SwiftUI

// F50 - what changed: the Lights card on the Usage tab, with an icon
// on each day an automation was added or changed, the list of those, and one opened, before against
// after. `HomeUsageChanges` has every number; this only draws them.

// MARK: The card on the report (C4, C5)

/// A kind's time and what changed in it. Only the lights have one so far; nothing here is about them alone.
struct HomeUsageStoryCard: View {
    /// What's beside the report on iPad.
    enum Selection: Equatable { case kind, changes }

    let kind: HomeUsageReport.Kind
    /// The main lights' where there are both, as the number on top.
    let trend: HomeUsageTrend
    /// Of every light.
    let marks: [HomeUsageTrend.Mark]
    let selection: Selection?
    var range = HomeUsageRange.month
    /// What the hours missing do to the average.
    var note: String?
    let calendar: Calendar
    let openKind: () -> Void
    let openChanges: () -> Void
    let openChange: (String) -> Void

    @State private var width: CGFloat = 0

    private let tall: CGFloat = 96
    private let target: CGFloat = 44
    private var top: CGFloat { marks.isEmpty ? 0 : target }
    private var gap: CGFloat { trend.bars.count < 20 ? 4 : 2 }

    private typealias Group = (position: CGFloat, marks: Range<Int>)
    private var groups: [Group] {
        guard width > 0 else { return [] }
        return HomeUsageTrend.groups(marks.map { min(max(trend.position($0.day) * width, 16), width - 16) }, least: target)
    }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Story")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.rowDivider)
            // Without a sensor it's all one number, which is on top already.
            if trend.parts.count > 1 { HomeUsageTrendNumbers(trend: trend, range: range, shown: trend.stacked).padding(.top, 10) }
            chart.padding(.top, 10)
            HomeUsageTrendDates(bars: trend.bars, calendar: calendar).padding(.top, 4)
            if let note { HomeUsageNote(text: note).padding(.top, 8) }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
        .groupCard()
    }

    // MARK: Its title opens the kind's page

    private var header: some View {
        Button(action: openKind) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 11) {
                    squircle
                    title.fixedSize()
                    Spacer(minLength: 8)
                    numbers(.trailing).fixedSize()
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
                    numbers(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 14)
            .background(selection == .kind ? Theme.selection : .clear, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -14)
        .padding(.top, -2)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(selection == .kind ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(Text(kind.kind.title))
        .accessibilityValue(Text(verbatim: spoken))
        .accessibilityHint(selection == .kind ? "Shows every type together" : "Opens its page")
        .accessibilityAction(.default, openKind)
    }

    private var squircle: some View { HomeUsageSquircle(systemImage: kind.kind.symbol, color: kind.kind.color, tint: kind.kind.tint) }
    private var chevron: some View { Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
    private var title: some View { Text(kind.kind.title).font(.headline) }

    private func numbers(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(kind.perDay.map { HomeUsageText.amount($0, kind.kind) } ?? HomeUsageText.square(.notRecorded, kind.kind)).font(.headline)
            if let secondary = kind.secondary { Text(HomeUsageText.secondary(secondary)).font(.footnote).foregroundStyle(.secondary) }
        }
        .monospacedDigit()
    }

    private var spoken: String {
        [kind.perDay.map { HomeUsageText.spokenPerDay($0, kind.kind) } ?? HomeUsageText.square(.notRecorded, kind.kind), kind.secondary.map(HomeUsageText.spokenSecondary)]
            .compactMap(\.self).joined(separator: ", ")
    }

    // MARK: Its chart opens what changed (C5a)

    private var chart: some View {
        let groups = groups
        return Button(action: openChanges) {
            HomeUsageTrendBars(bars: trend.bars, shown: trend.stacked, colors: trend.stacked.map(trend.color), gap: gap, top: top, lines: groups.map(\.position), lineTop: 38)
                .equatable()
                .frame(height: top + tall)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(selection == .changes ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(marks.isEmpty ? "Time each day" : "Changes")
        .accessibilityValue(Text(verbatim: marks.isEmpty ? HomeUsageText.nothingChanged : trend.parts.map { "\(HomeUsageText.name($0.part)) \(HomeUsageText.spoken(perDay: $0.perDay, trend: $0.trend, range, trend.kind))" }.joined(separator: ". ")))
        .accessibilityCustomContent(trend.bars.contains { $0.days.count > 1 } ? "Each week" : "Each day", Text(verbatim: spokenBars))
        .accessibilityHint(marks.isEmpty ? "Opens its page" : selection == .changes ? "Shows every type together" : "Lists what changed")
        .accessibilityAction(.default, openChanges)
        .overlay(alignment: .topLeading) {
            ForEach(groups, id: \.marks.lowerBound) { icon($0) }
        }
    }

    private var spokenBars: String {
        trend.bars.map { "\(HomeUsageText.days($0, calendar, isSpoken: true)): \(HomeUsageText.spoken($0, trend.stacked.map { trend.parts[$0].part }, trend.stacked, trend.kind))" }.joined(separator: ". ")
    }

    private func icon(_ group: Group) -> some View {
        let own = marks[group.marks], changes = Set(own.flatMap(\.changes).map(\.id))
        return Button { if changes.count == 1, let id = changes.first { openChange(id) } else { openChanges() } } label: {
            SwiftUI.Group {
                if own.count == 1, let mark = own.first {
                    HomeUsageMarkIcon(automation: mark.automation, mark: mark.mark, size: 28)
                } else { HomeUsageMarkCount(count: own.count, size: 28) }
            }
            // Always over its day, so it can't grow over the next one.
            .dynamicTypeSize(.large)
            .frame(width: target, height: target)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .offset(x: group.position - target / 2)
        .accessibilityLabel(Text(verbatim: own.map { HomeUsageText.spoken($0, calendar) }.joined(separator: ". ")))
        .accessibilityHint(changes.count == 1 ? "Shows before and after" : "Lists what changed")
    }
}

// MARK: The list (C5a)

struct HomeUsageChangesCard: View {
    let changes: HomeUsageChanges
    let kind: HomeUsageKind
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                HomeUsageSquircle(systemImage: kind.symbol, color: kind.color, tint: kind.tint).accessibilityHidden(true)
                Text("Changes").font(.headline).accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 9)
            if changes.rows.isEmpty {
                Divider().overlay(Theme.rowDivider)
                Text(HomeUsageText.nothingChanged).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 10)
            }
            ForEach(changes.rows) { change in
                Divider().overlay(Theme.rowDivider)
                HomeUsageChangeRow(change: change, calendar: changes.calendar) { open(change.id) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .groupCard()
    }
}

private struct HomeUsageChangeRow: View {
    let change: HomeUsageChange
    let calendar: Calendar
    let open: () -> Void

    @Environment(\.showsUsageRoom) private var showsRoom

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                HomeUsageChangeHead(change: change, detail: showsRoom ? change.room.name : HomeUsageText.when(change, calendar), calendar: calendar)
                HomeUsageChangeBars(bars: change.bars, changed: change.changedBars).equatable().frame(height: 26)
            }
            .padding(.vertical, 11)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: "\(HomeUsageText.name(change, calendar)), \(change.room.name)"))
        .accessibilityValue(Text(verbatim: "\(HomeUsageText.spokenResult(change)), \(HomeUsageText.when(change, calendar, isSpoken: true))"))
        .accessibilityCustomContent("Each day", Text(verbatim: HomeUsageText.spoken(change.bars, calendar)))
        .accessibilityHint("Shows before and after")
        .accessibilityAction(.default, open)
    }
}

/// The automation, and what's left on beside it or, where there's no room, under it.
private struct HomeUsageChangeHead: View {
    let change: HomeUsageChange
    let detail: String
    let calendar: Calendar

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Group {
                if change.automations.count == 1, let mark = change.marks.last {
                    HomeUsageMarkIcon(automation: mark.automation, mark: mark.mark, size: 44)
                } else { HomeUsageMarkCount(count: change.automations.count, size: 44) }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            VStack(alignment: .leading, spacing: 0) {
                Text(HomeUsageText.name(change, calendar)).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: isLarge ? .leading : .trailing, spacing: 0) {
                if change.result.change != nil {
                    Text(HomeUsageText.result(change)).font(.subheadline.weight(.semibold))
                } else {
                    Text(HomeUsageText.result(change)).font(.footnote).foregroundStyle(.secondary)
                }
                if let note = HomeUsageText.resultNote(change) { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            .monospacedDigit()
            // On one line; the name wraps first.
            .fixedSize(horizontal: !isLarge, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Gray before, blue after (C15), and the days it changed only as a track with a line through it.
struct HomeUsageChangeBars: View, Equatable {
    static let before = Theme.slate, after = Theme.accent

    let bars: [HomeUsageChange.Bar]
    let changed: Range<Int>

    var body: some View {
        // Just over the tallest bar.
        let most = max(bars.filter { $0.side != .during }.compactMap(\.value).max() ?? 0, 1e-6) * 1.04
        Canvas { context, size in
            let gap: CGFloat = 2, step = (size.width + gap) / CGFloat(max(bars.count, 1)), width = step - gap, radius = min(3, width / 3)
            var missing: [CGRect] = []
            for (index, bar) in bars.enumerated() {
                let track = CGRect(x: step * CGFloat(index), y: 0, width: width, height: size.height)
                var context = context
                if bar.isLeftOut { context.opacity = 0.35 }
                if bar.side == .during {
                    context.fill(Path(roundedRect: track, cornerRadius: radius), with: .color(Theme.field))
                } else if let value = bar.value {
                    let height = max(1, size.height * value / most)
                    context.fill(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius).path(in: CGRect(x: track.minX, y: size.height - height, width: width, height: height)),
                                 with: .color(bar.side == .before ? Self.before.opacity(0.7) : Self.after))
                } else if !bar.isPending { missing.append(track) }
            }
            context.hatch(missing, cornerRadius: radius)
            context.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)), with: .color(Theme.hatch))
            guard !changed.isEmpty else { return }
            let x = (step * CGFloat(changed.lowerBound) + step * CGFloat(changed.upperBound) - gap) / 2
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(Color(uiColor: .secondaryLabel)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        .accessibilityHidden(true)
    }
}

// MARK: One change (C13)

struct HomeUsageChangeCards: View {
    let changes: HomeUsageChanges
    let change: HomeUsageChange
    /// For sunrise and sunset; nil until it's known.
    let place: HomeUsagePlace?
    let openDevice: (HomeUsageDevice) -> Void

    @Environment(\.openUsageAutomation) private var openAutomation

    private var calendar: Calendar { changes.calendar }

    var body: some View {
        VStack(spacing: 14) {
            head
            if change.result.isKnown { HomeUsageChangeHours(changes: changes, change: change, place: place) }
            if !change.lights.isEmpty { lights }
            automations
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 4) {
            HomeUsageChangeHead(change: change, detail: "\(change.room.name) · \(HomeUsageText.when(change, calendar))", calendar: calendar)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(Text(verbatim: "\(HomeUsageText.name(change, calendar)), \(change.room.name), \(HomeUsageText.when(change, calendar, isSpoken: true))"))
                .accessibilityValue(Text(verbatim: HomeUsageText.spokenResult(change)))
                .accessibilityCustomContent("Each day", Text(verbatim: HomeUsageText.spoken(change.bars, calendar)))
                .padding(.bottom, 12)
            HomeUsageChangeBars(bars: change.bars, changed: change.changedBars).equatable().frame(height: 96)
            HStack(spacing: 0) {
                if let first = change.bars.first, let last = change.bars.last {
                    Text(HomeUsageText.date(first.date, calendar))
                    Spacer(minLength: 4)
                    Text(HomeUsageText.date(last.date, calendar))
                }
            }
            .modifier(HomeUsageAxisText())
            if change.bars.contains(where: { $0.value == nil && !$0.isPending && $0.side != .during }) { NotRecordedKey().padding(.top, 4) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
    }

    private var lights: some View {
        HomeUsageCard(title: "Lights That Changed") {
            ForEach(change.lights) { light in
                HomeUsageDeviceRow(device: light.device, value: HomeUsageText.change(from: light.before, to: light.after, .lights), small: HomeUsageText.amount(light.after, .lights),
                                   spoken: String(localized: "\(HomeUsageText.spokenChange(from: light.before, to: light.after, .lights)), now \(HomeUsageText.spokenPerDay(light.after, .lights))"),
                                   isFirst: light == change.lights.first) { EmptyView() } action: { openDevice(light.device) }
            }
        }
        // They're all in the room on top.
        .environment(\.showsUsageRoom, false)
    }

    @ViewBuilder private var automations: some View {
        if let opener = openAutomation {
            let own = change.automations.filter { opener.canOpen($0) }
            if !own.isEmpty {
                VStack(spacing: 0) {
                    ForEach(own) { automation in
                        if automation.id != own.first?.id { Divider().overlay(Theme.rowDivider) }
                        Button { opener.open(automation) } label: {
                            HStack(spacing: 10) {
                                Text(own.count == 1 ? String(localized: "Open Automation") : String(localized: "Open \(automation.shortName)"))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .font(.subheadline)
                            .foregroundStyle(Theme.accent)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .groupCard()
            }
        }
    }
}

// MARK: By Hour (C14)

private struct HomeUsageChangeHours: View {
    let changes: HomeUsageChanges
    let change: HomeUsageChange
    let place: HomeUsagePlace?

    @State private var filter = HomeUsageOpening.current.changeFilter
    @State private var hour: Int?
    @State private var numbers = HomeUsageChangeNumbers()
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    /// For the scale, right of the lines.
    private let inset: CGFloat = 46
    private var plot: CGFloat { max(width - inset, 0) }

    var body: some View {
        let sides = numbers.sides(changes, change, filter, place)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("By Hour").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if change.result.isEarly { Text("Early").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(.bottom, 9)
            Divider().overlay(Theme.rowDivider)
            icons.padding(.vertical, 12)
            if let sides {
                totals(sides).padding(.bottom, 12)
                chart(sides)
                HomeUsageHourPicker(calendar: changes.calendar, hint: "Shows before and after at that hour") { hour = $0 }.padding(.trailing, inset)
            } else {
                Text(HomeUsageText.noDaysMatch).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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

    private var icons: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        return layout {
            HomeUsageFilterIcon(values: HomeUsageChangeFilter.Days.allCases, value: filter.days, symbol: "calendar", color: Theme.switchInk, tint: Theme.switchFill,
                                label: "Days", name: HomeUsageText.name) { filter.days = $0 }
            HomeUsageFilterIcon(values: HomeUsageChangeFilter.Hours.allCases, value: filter.hours, symbol: filter.hours == .daytime ? "sun.max.fill" : "moon.fill", color: Theme.indigo, tint: Theme.indigoTint,
                                label: "Hours", name: HomeUsageText.name) { filter.hours = $0 }
        }
    }

    private func totals(_ sides: HomeUsageChanges.Compared) -> some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 18))
        return layout {
            total("Before", sides.before, isDashed: true)
            total("After", sides.after, isDashed: false)
            if !isLarge { Spacer(minLength: 0) }
            Text(HomeUsageText.change(sides, of: change)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func total(_ name: LocalizedStringKey, _ value: Double, isDashed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HomeUsageLineKey(isDashed: isDashed, text: name, color: isDashed ? HomeUsageChangeBars.before : HomeUsageChangeBars.after, isLarge: true)
            Text(HomeUsageText.amount(value, .lights)).font(.headline).monospacedDigit()
        }
        .fixedSize()
    }

    private func chart(_ sides: HomeUsageChanges.Compared) -> some View {
        HomeUsageChangePlot(sides: sides, inset: inset)
            .equatable()
            .frame(height: typeSize.isAccessibilitySize ? 170 : 130)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .contentShape(.rect)
            .gesture(SpatialTapGesture().onEnded { tap in
                if plot > 0, tap.location.x < plot { hour = min(max(Int(tap.location.x / plot * 24), 0), 23) }
            })
            .overlay(alignment: .topLeading) {
                if let hour { HomeUsageHourMark(width: plot / 24 + 1, height: (typeSize.isAccessibilitySize ? 170 : 130) + 4).offset(x: plot / 24 * CGFloat(hour) - 0.5, y: -2) }
            }
            .popover(isPresented: Binding(get: { hour != nil }, set: { if !$0 { hour = nil } }),
                     attachmentAnchor: .rect(.rect(CGRect(x: plot / 24 * CGFloat(hour ?? 0), y: 0, width: plot / 24, height: typeSize.isAccessibilitySize ? 170 : 130)))) {
                if let hour { popover(hour, sides) }
            }
            .accessibilityElement()
            .accessibilityLabel("Left on by hour")
            .accessibilityValue(Text(verbatim: HomeUsageText.spoken(sides)))
    }

    private func popover(_ hour: Int, _ sides: HomeUsageChanges.Compared) -> some View {
        let at = sides.hours[hour]
        // Asleep, or not in the hours that are picked.
        let none = changes.isLeftOut(hour, change, filter) ? String(localized: "Left out") : HomeUsageText.square(.notRecorded, .lights)
        return VStack(alignment: .leading, spacing: 0) {
            Text(HomeUsageText.hours(hour, changes.calendar)).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
            Divider().overlay(Theme.rowDivider)
            HomeUsageMomentRow(color: HomeUsageChangeBars.before, name: String(localized: "Before"), value: at.map { HomeUsageText.inHour($0.before, .lights) } ?? none)
            Divider().overlay(Theme.rowDivider)
            HomeUsageMomentRow(color: HomeUsageChangeBars.after, name: String(localized: "After"), value: at.map { HomeUsageText.inHour($0.after, .lights) } ?? none)
        }
        .popoverContent(width: 240, padding: 14)
    }
}

/// Worked out again only when something else is picked.
@MainActor
private final class HomeUsageChangeNumbers {
    private struct Key: Equatable {
        var change: HomeUsageChange
        var filter: HomeUsageChangeFilter
        var place: HomeUsagePlace?
    }

    private var kept: (key: Key, sides: HomeUsageChanges.Compared?)?

    func sides(_ changes: HomeUsageChanges, _ change: HomeUsageChange, _ filter: HomeUsageChangeFilter, _ place: HomeUsagePlace?) -> HomeUsageChanges.Compared? {
        let key = Key(change: change, filter: filter, place: place)
        if let kept, kept.key == key { return kept.sides }
        let sun = filter.hours == .all ? nil : place.map { HomeUsageSun($0, days: changes.clock.days, shown: change.before[0]..<change.before[0] + 1, calendar: changes.calendar) }
        let sides = changes.byHour(change, filter, sun: sun)
        kept = (key, sides)
        return sides
    }
}

/// An icon that goes from everything to one half of it, then the other, with its choice under it.
private struct HomeUsageFilterIcon<Value: Hashable>: View {
    let values: [Value]
    let value: Value
    let symbol: String
    let color: Color
    let tint: Color
    let label: LocalizedStringKey
    let name: (Value) -> String
    let pick: (Value) -> Void

    var body: some View {
        HomeUsageCycle(values: values, value: value, name: name, pick: pick) {
            VStack(spacing: 6) {
                HomeUsageStateSquircle(systemImage: symbol, color: color, tint: tint, state: value == values.first ? nil : value == values.dropFirst().first)
                // As wide as its longest name, so the icons stay where they are.
                ZStack {
                    ForEach(values, id: \.self) { Text(name($0)).fontWeight(.semibold).hidden() }
                    Text(name(value)).fontWeight(value == values.first ? .regular : .semibold)
                }
                .font(.caption2)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .fixedSize()
            }
            .padding(3)
            .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: name(value)))
    }
}

private struct HomeUsageChangePlot: View, Equatable {
    let sides: HomeUsageChanges.Compared
    let inset: CGFloat

    /// The scale ends at the first of these over the highest point, in minutes.
    private static let tops = [5.0, 10, 20, 30, 60]

    var body: some View {
        let most = (sides.hours.compactMap { $0.map { max($0.before, $0.after) } }.max() ?? 0) / 60, top = Self.tops.first { $0 >= most } ?? 60
        // Half of 5 is no whole minute.
        let marks = top == 5 ? [0, top] : [0, top / 2, top]
        Canvas { context, size in
            let width = size.width - inset
            func y(_ minutes: Double) -> CGFloat { 7 + (size.height - 14) * (1 - minutes / top) }
            for mark in marks {
                context.fill(Path(CGRect(x: 0, y: y(mark) - 0.25, width: width, height: 0.5)), with: .color(Theme.hatch))
                context.draw(Text(mark == 0 ? "0" : "\(Int(mark)) min").font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: size.width, y: y(mark)), anchor: .trailing)
            }
            func line(_ values: [Double?], _ color: Color, _ style: StrokeStyle) {
                var path = Path(), dots = Path(), last = false
                for (hour, value) in values.enumerated() {
                    guard let value else { last = false; continue }
                    let at = CGPoint(x: width / 24 * (CGFloat(hour) + 0.5), y: y(value / 60))
                    if last { path.addLine(to: at) } else { path.move(to: at) }
                    if !last, hour == 23 || values[hour + 1] == nil { dots.addEllipse(in: CGRect(x: at.x - 2.5, y: at.y - 2.5, width: 5, height: 5)) }
                    last = true
                }
                context.stroke(path, with: .color(color), style: style)
                context.fill(dots, with: .color(color))
            }
            line(sides.hours.map { $0?.before }, HomeUsageChangeBars.before, StrokeStyle(lineWidth: 2, lineJoin: .round, dash: [4, 4]))
            line(sides.hours.map { $0?.after }, HomeUsageChangeBars.after, StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
    }
}
