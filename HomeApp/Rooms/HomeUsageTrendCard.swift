import SwiftData
import SwiftUI

// F31 - Light Trends (F50): the first card on the
// Lights page and on a light's own. Its time on each day or week, split into Vacant and Occupied, with the
// automations that were added or changed above the bars. A tap on a bar picks it, for the cards under it.
// `HomeUsageTrend` has every number; this only draws them.

struct HomeUsageTrendCard: View {
    let trend: HomeUsageTrend
    let range: HomeUsageRange
    /// What the squircle shows (L4).
    let part: HomeUsagePart
    let calendar: Calendar
    /// The first day of the bar that's picked.
    @Binding var picked: Date?

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The parts it draws, from the bottom up: both for All, with Occupied as the base, since Vacant
    /// is the one that's meant to change.
    private var shown: [Int] {
        let own = trend.parts.indices.filter { trend.parts[$0].part == part }
        return own.isEmpty ? trend.stacked : own
    }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Trend")
        #endif
        let bar = trend.bar(picked)
        VStack(alignment: .leading, spacing: 0) {
            numbers(bar.map { trend.bars[$0] })
            HomeUsageTrendChart(trend: trend, shown: shown, colors: shown.map(trend.color), calendar: calendar, bar: bar) { picked = $0 }
                .padding(.top, 10)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        // It has no title on screen.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Light time")
    }

    /// The range's, or the picked day's, whose name takes the arrow's place.
    private func numbers(_ bar: HomeUsageTrend.Bar?) -> some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
        let change = shown.count == 1 ? trend.parts[shown[0]].trend : trend.trend
        return layout {
            ForEach(shown, id: \.self) { index in
                let part = trend.parts[index], perDay = bar.map { $0.values?[index] } ?? part.perDay
                VStack(alignment: .leading, spacing: 1) {
                    HomeUsagePartName(part: part.part, color: trend.color(index))
                    Text(perDay.map { HomeUsageText.amount($0, trend.kind) } ?? HomeUsageText.square(.notRecorded, trend.kind)).font(.title3.weight(.bold))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: HomeUsageText.name(part.part)))
                .accessibilityValue(Text(verbatim: HomeUsageText.spoken(perDay: perDay, trend: nil, range, trend.kind)))
            }
            if !isLarge { Spacer(minLength: 0) }
            VStack(alignment: isLarge ? .leading : .trailing, spacing: 1) {
                if let bar { Text(HomeUsageText.picked(bar, calendar)).accessibilityLabel(Text(verbatim: HomeUsageText.picked(bar, calendar, isSpoken: true))) }
                else if let change { HomeUsageTrendArrow(change: change, range: range, kind: trend.kind) }
                if bar.map({ $0.days.count > 1 }) ?? true { Text("per day").accessibilityHidden(true) }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How the last 7 days compare (F50, E6): "▼ 56 min", in gray, since more isn't always worse.
struct HomeUsageTrendArrow: View {
    let change: Double
    let range: HomeUsageRange
    let kind: HomeUsageKind

    var body: some View {
        Text(HomeUsageText.change(change, kind))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(verbatim: HomeUsageText.spokenTrend(change, range, kind)))
    }
}

/// Vacant or Occupied beside its color in the bars.
private struct HomeUsagePartName: View {
    let part: HomeUsagePart
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 11, height: 11)
            Text(HomeUsageText.name(part)).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

extension HomeUsageTrend {
    /// Every part, from the bottom of a bar up.
    var stacked: [Int] { parts.indices.reversed() }

    /// The kind's own color for Occupied, or for all of it, and a dimmer one for Vacant.
    func color(_ index: Int) -> Color {
        parts[index].part == .vacant ? Theme.surface.mix(with: kind.color, by: 0.34) : kind.color
    }
}

/// Each part's time per day and how it compares, over the Usage tab's bars.
struct HomeUsageTrendNumbers: View {
    let trend: HomeUsageTrend
    let range: HomeUsageRange
    let shown: [Int]

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            ForEach(shown, id: \.self) { number(trend.parts[$0], color: trend.color($0)) }
        }
    }

    private func number(_ part: HomeUsageTrend.Part, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HomeUsagePartName(part: part.part, color: color)
            // The change goes under its number where there's no room beside it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { amount(part) }
                VStack(alignment: .leading, spacing: 0) { amount(part) }
            }
            .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: HomeUsageText.name(part.part)))
        .accessibilityValue(Text(verbatim: HomeUsageText.spoken(perDay: part.perDay, trend: part.trend, range, trend.kind)))
    }

    @ViewBuilder private func amount(_ part: HomeUsageTrend.Part) -> some View {
        Text(part.perDay.map { HomeUsageText.amount($0, trend.kind) } ?? HomeUsageText.square(.notRecorded, trend.kind)).font(.headline)
        if let change = part.trend { HomeUsageTrendArrow(change: change, range: range, kind: trend.kind) }
    }
}

// MARK: The chart

private struct HomeUsageTrendChart: View {
    let trend: HomeUsageTrend
    let shown: [Int]
    let colors: [Color]
    let calendar: Calendar
    /// The bar that's picked, and picking one by its first day, or none.
    let bar: Int?
    let pick: (Date?) -> Void

    /// Whose popover is open: the first of the marks drawn as one.
    @State private var mark: Int?
    @State private var width: CGFloat = 0
    @Environment(\.openUsageAutomation) private var openAutomation

    private let tall: CGFloat = 150
    private let target: CGFloat = 44
    /// Room for the icons over the bars.
    private var top: CGFloat { trend.marks.isEmpty ? 0 : 48 }
    private var gap: CGFloat { trend.bars.count < 20 ? 4 : 2 }
    private var step: CGFloat { (width + gap) / CGFloat(max(trend.bars.count, 1)) }

    private typealias Group = (position: CGFloat, marks: Range<Int>)
    /// An icon stays within the card; its line is where its day is.
    private var groups: [Group] {
        guard width > 0 else { return [] }
        return HomeUsageTrend.groups(trend.marks.map { min(max(trend.position($0.day) * width, 18), width - 18) }, least: target)
    }

    var body: some View {
        let groups = groups
        VStack(alignment: .leading, spacing: 4) {
            HomeUsageTrendBars(bars: trend.bars, shown: shown, colors: colors, gap: gap, top: top, lines: lines(groups), picked: bar)
                .equatable()
                .frame(height: top + tall)
                .accessibilityChildren { spoken }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in
                    let index = Int(tap.location.x / step)
                    if tap.location.y >= top, trend.bars.indices ~= index { toggle(index) }
                })
                .overlay(alignment: .topLeading) {
                    ForEach(groups, id: \.marks.lowerBound) { icon($0) }
                }
                .popover(isPresented: Binding(get: { mark != nil }, set: { if !$0 { mark = nil } }), attachmentAnchor: .rect(.rect(anchor(groups))), arrowEdge: .bottom) { popover(groups) }
            HomeUsageTrendDates(bars: trend.bars, calendar: calendar)
        }
        #if DEBUG
        .task(id: width > 0) {
            let opening = HomeUsageOpening.current
            guard width > 0, opening.kind == trend.kind, opening.mark != nil || opening.bar != nil else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            if let mark = opening.mark, self.groups.indices ~= mark { self.mark = self.groups[mark].marks.lowerBound }
            if let bar = opening.bar, trend.bars.indices ~= bar, self.bar == nil { toggle(bar) }
        }
        .homeUsageStep { step in
            if case .trend(let picked) = step { pick(picked.map { trend.bars[$0].start }) }
        }
        #endif
    }

    /// A second tap shows every day again. One that wasn't recorded has nothing to pick.
    private func toggle(_ index: Int) {
        if index == bar { pick(nil) } else if trend.bars[index].values != nil { pick(trend.bars[index].start) }
    }

    private func lines(_ groups: [Group]) -> [CGFloat] {
        groups.map { $0.marks.count == 1 ? trend.position(trend.marks[$0.marks.lowerBound].day) * width : $0.position }
    }

    private func anchor(_ groups: [Group]) -> CGRect {
        groups.first { $0.marks.lowerBound == mark }.map { CGRect(x: $0.position - 16, y: 6, width: 32, height: 32) } ?? .zero
    }

    @ViewBuilder private func popover(_ groups: [Group]) -> some View {
        if let group = groups.first(where: { $0.marks.lowerBound == mark }) {
            HomeUsageMarksPopover(marks: Array(trend.marks[group.marks]), kind: trend.kind, calendar: calendar, canOpen: { openAutomation?.canOpen($0) == true }, open: openAutomation.map { opener in
                { automation in
                    mark = nil
                    opener.open(automation)
                }
            })
        }
    }

    private func icon(_ group: Group) -> some View {
        let marks = trend.marks[group.marks], first = group.marks.lowerBound
        return Button { mark = first } label: {
            SwiftUI.Group {
                if marks.count == 1, let mark = marks.first {
                    HomeUsageMarkIcon(automation: mark.automation, mark: mark.mark)
                } else {
                    HomeUsageMarkCount(count: marks.count)
                }
            }
            // Always over its day, so it can't grow over the next one.
            .dynamicTypeSize(.large)
            // Behind it, so the badge stays whole.
            .background {
                if mark == first { RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.primary, lineWidth: 2).padding(-1) }
            }
            .frame(width: target, height: target)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .offset(x: group.position - target / 2)
        .accessibilityLabel(Text(verbatim: marks.map { HomeUsageText.spoken($0, calendar) }.joined(separator: ". ")))
        .accessibilityHint("Shows what changed")
    }

    /// Each bar for VoiceOver, where it's drawn.
    private var spoken: some View {
        HStack(spacing: gap) {
            ForEach(Array(trend.bars.enumerated()), id: \.offset) { index, bar in
                Rectangle()
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: HomeUsageText.days(bar, calendar, isSpoken: true)))
                    .accessibilityValue(Text(verbatim: HomeUsageText.spoken(bar, shown.map { trend.parts[$0].part }, shown, trend.kind)))
                    .accessibilityAddTraits(index == self.bar ? [.isButton, .isSelected] : .isButton)
                    .accessibilityActions {
                        if bar.values != nil { Button(index == self.bar ? "Show All Days" : bar.days.count == 1 ? "Show This Day" : "Show This Week") { toggle(index) } }
                    }
                    .accessibilityAction { toggle(index) }
            }
        }
        .padding(.top, top)
    }
}

/// The first, middle and last day, under the bars.
struct HomeUsageTrendDates: View {
    let bars: [HomeUsageTrend.Bar]
    let calendar: Calendar

    var body: some View {
        HStack(spacing: 0) {
            if let first = bars.first, let last = bars.last {
                Text(HomeUsageText.date(first.start, calendar))
                Spacer(minLength: 4)
                if bars.count > 2, let middle = calendar.date(byAdding: .day, value: (last.days.upperBound - 1 - first.days.lowerBound) / 2, to: first.start) {
                    Text(HomeUsageText.date(middle, calendar))
                    Spacer(minLength: 4)
                }
                Text(HomeUsageText.date(last.end, calendar))
            }
        }
        .modifier(HomeUsageAxisText())
    }
}

struct HomeUsageAxisText: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityHidden(true)
    }
}

/// The bars and the lines through them, drawn in one go.
struct HomeUsageTrendBars: View, Equatable {
    let bars: [HomeUsageTrend.Bar]
    let shown: [Int]
    let colors: [Color]
    let gap: CGFloat
    let top: CGFloat
    let lines: [CGFloat]
    /// Where the lines begin, under their icons.
    var lineTop: CGFloat = 40
    /// The others are dimmed.
    var picked: Int?

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Trend Bars")
        #endif
        // Just over the tallest bar.
        let most = max(bars.compactMap { bar in bar.values.map { values in shown.reduce(0) { $0 + values[$1] } } }.max() ?? 0, 1e-6) * 1.04
        Canvas { context, size in
            let tall = size.height - top, width = (size.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count)
            var missing: [CGRect] = []
            for (index, bar) in bars.enumerated() {
                let x = (width + gap) * CGFloat(index)
                guard let values = bar.values else {
                    if !bar.isPending { missing.append(CGRect(x: x, y: top, width: width, height: tall)) }
                    continue
                }
                var bottom = size.height, context = context
                if let picked, picked != index { context.opacity = 0.35 }
                let pieces = shown.enumerated().map { (color: colors[$0.offset], height: tall * values[$0.element] / most) }.filter { $0.height >= 0.5 }
                for (piece, (color, height)) in pieces.enumerated() {
                    // A hairline between the two, out of the upper one.
                    let space: CGFloat = piece > 0 && height > 2 ? 1 : 0, radius: CGFloat = piece == pieces.count - 1 ? 2 : 0
                    context.fill(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
                        .path(in: CGRect(x: x, y: bottom - height, width: width, height: height - space)), with: .color(color))
                    bottom -= height
                }
            }
            context.hatch(missing, cornerRadius: 3)
            context.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)), with: .color(Theme.hatch))
            var dashes = Path()
            for x in lines {
                dashes.move(to: CGPoint(x: x, y: lineTop))
                dashes.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(dashes, with: .color(Color(uiColor: .secondaryLabel)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }
}

/// An automation's icon as its row has it (34), with a small + where it was added or a pencil
/// where it was changed.
struct HomeUsageMarkIcon: View {
    let automation: HomeUsageAutomation
    let mark: AutomationMark
    var size: CGFloat = 32

    var body: some View {
        IconSquare(systemImage: AutomationIcons.shared.chosen(for: automation.id) ?? automation.symbol, color: (automation.color ?? .standard).color,
                   tint: (automation.color ?? .standard).tint, active: true, size: size)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: mark.changed == nil ? "plus" : "pencil")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(Theme.surface)
                    .frame(width: 16, height: 16)
                    .background(Theme.accent, in: .circle)
                    .background { Circle().fill(Theme.surface).padding(-2) }
                    .offset(x: 5, y: 5)
            }
            .accessibilityHidden(true)
    }
}

/// Several automations at one place (M5).
struct HomeUsageMarkCount: View {
    let count: Int
    var size: CGFloat = 32

    @ScaledMetric private var scale: CGFloat = 1

    var body: some View {
        Text(count, format: .number)
            .font((size > 40 ? Font.title3 : .subheadline).weight(.bold))
            .foregroundStyle(Theme.accent)
            .frame(width: size * scale, height: size * scale)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: Popovers

/// A name and its number on the right, or under it where there's no room.
private struct TrendRow<Value: View>: View {
    let name: Text
    @ViewBuilder let value: Value

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                name
                Spacer(minLength: 10)
                VStack(alignment: .trailing, spacing: 0) { value }
            }
            VStack(alignment: .leading, spacing: 2) {
                name
                value
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .monospacedDigit()
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// The automations of a mark, in order (M6).
private struct HomeUsageMarksPopover: View {
    let marks: [HomeUsageTrend.Mark]
    let kind: HomeUsageKind
    let calendar: Calendar
    let canOpen: (HomeUsageAutomation) -> Bool
    let open: ((HomeUsageAutomation) -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(marks) { mark in
                    if mark.id != marks.first?.id { Divider().overlay(Theme.rowDivider).padding(.bottom, 12) }
                    section(mark)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 420)
        .popoverContent(width: 330, padding: 14, fitsHeight: false)
    }

    private func section(_ mark: HomeUsageTrend.Mark) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HomeUsageMarkIcon(automation: mark.automation, mark: mark.mark).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                VStack(alignment: .leading, spacing: 0) {
                    Text(AccentNames.shown(mark.automation.name)).font(.subheadline.weight(.semibold))
                    Text(HomeUsageText.when(mark, calendar)).font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            Group {
                if let changed = HomeUsageText.changed(mark.mark, calendar) { Text(changed) } else { HomeUsageAutomationText(automation: mark.automation) }
            }
            .font(.subheadline)
            .padding(.top, 8)
            ForEach(mark.changes) { change in
                Divider().overlay(Theme.rowDivider).padding(.vertical, 9)
                result(change, isAlone: mark.changes.count == 1)
            }
            if let open, canOpen(mark.automation) {
                Divider().overlay(Theme.rowDivider).padding(.top, 9)
                Button("Open Automation") { open(mark.automation) }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func whole(_ value: Double) -> String { HomeUsageText.amount(value, kind).replacing(" ", with: "\u{A0}") }

    /// As its row in Changes says it (F50, C16).
    private func result(_ change: HomeUsageChange, isAlone: Bool) -> some View {
        TrendRow(name: isAlone ? Text("Left on per day") : Text("Left on per day, \(change.room.name)")) {
            if change.result.isKnown, let from = change.from, let to = change.to {
                // It wraps only at the arrow, never within an amount.
                Text(verbatim: "\(whole(from)) → \(whole(to))")
                    .accessibilityLabel(Text(verbatim: HomeUsageText.spoken(from: from, to: to, kind)))
            }
            Text(verbatim: [HomeUsageText.result(change), change.result.isEarly ? String(localized: "Early") : nil].compactMap(\.self).joined(separator: " · "))
                .font(change.result.isKnown ? .footnote : .subheadline)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text(verbatim: HomeUsageText.spokenResult(change)))
        }
    }
}

/// What an automation does, as its row in its room says it. Worked out only once it's asked for.
private struct HomeUsageAutomationText: View {
    let automation: HomeUsageAutomation

    @Environment(\.openUsageAutomation) private var opener
    @Query private var summaries: [AutomationSummary]
    @Query private var allSaved: [RoomLights]

    private var text: String? {
        guard let room = opener?.source.store(for: automation.room.id)?.room, let own = room.automations.first(where: { $0.id == automation.id }) else { return nil }
        guard let draft = own.draft else { return own.whenText }
        let summary = summaries.first { $0.triggerID == own.id }
        let description = AutomationText.describe(draft, in: AutomationVocabulary(room: room, existing: allSaved.first { $0.roomID == room.id }))
        return SummaryRule.shown(text: summary?.text, storedFingerprint: summary?.fingerprint, description: description) ?? description
    }

    var body: some View {
        if let text { Text(text) }
    }
}

extension AutomationVocabulary {
    /// The room's, with this device's choices for what's hidden and what each is shown as.
    init(room: RoomSnapshot, existing: RoomLights?) {
        let choices = RoomLightsEditing.choices(of: existing)
        self.init(room: room, hidden: choices.hiddenChannelIDs,
                  shownAs: RoomArrangement.plugs(in: room, choices: choices, saved: RoomLightsEditing.state(of: existing)))
    }
}

/// Opens an automation in its room over Home Usage; Back returns here.
struct OpenUsageAutomation {
    let source: RoomsScreen.Source
    let open: (HomeUsageAutomation) -> Void

    /// Unassigned Devices has no list of automations to open it in.
    @MainActor func canOpen(_ automation: HomeUsageAutomation) -> Bool {
        if case .live(let home) = source { home.unassigned?.id != automation.room.id } else { true }
    }
}

extension EnvironmentValues {
    @Entry var openUsageAutomation: OpenUsageAutomation?
}
