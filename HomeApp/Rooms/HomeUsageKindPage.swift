import SwiftUI

// P3d - a kind's page: its grid of days by hours with the squircle that narrows it (H4, H5), a
// square's popover (H6), and its devices. The lights, the doors and the air have pages of their own
// (`HomeUsageLightsPage`, `HomeUsageDoorsPage`, `HomeUsageAirPage`); air has this one where nothing
// measures it, as in a home with only fans (F63).

extension HomeUsageKind {
    /// The colors the devices' own Usage pages use, but for doors and locks: amber looks like the
    /// lights' gold beside it (T5), so they're slate and dark brown all over Home Usage (F54, R10).
    var color: Color {
        switch self {
        case .lights: UsageChart.Tone.light.color
        case .media: UsageChart.Tone.media.color
        case .air: UsageChart.Tone.air.color
        case .heating: UsageChart.Tone.heat.color
        case .doors: Theme.door
        case .locks: Theme.unlocked
        }
    }

    var tint: Color {
        switch self {
        case .lights: Theme.lightTint
        case .media: Theme.mediaTint
        case .air: Theme.airTint
        case .heating: Theme.orangeTint
        case .doors: Theme.slateTint
        case .locks: Theme.unlockedTint
        }
    }

    var symbol: String {
        switch self {
        case .lights: "lightbulb.fill"
        case .media: "tv.fill"
        case .air: "wind"
        case .heating: "thermometer.medium"
        case .doors: "door.left.hand.closed"
        case .locks: "lock.fill"
        }
    }

}

extension HomeUsageLights {
    /// The same two as in a room's automations (F3g).
    var symbol: String { self == .secondary ? "lightbulb.2.fill" : "lightbulb.fill" }
}

extension Color {
    /// A square's or an hour's color, from faint to full.
    func usageShade(_ value: Double, of most: Double) -> Color {
        Theme.field.mix(with: self, by: 0.12 + 0.88 * min(value / max(most, 1e-6), 1))
    }

    /// The share of the time in Good or better, 0 to 100: yellow for half or less, to Excellent's green for all of it (F63, V8).
    static func usageGood(_ value: Double) -> Color {
        HomeUsageZone.fair.color.mix(with: HomeUsageZone.excellent.color, by: min(max((value - 50) / 50, 0), 1))
    }
}

struct HomeUsageKindCards: View, Equatable {
    let report: HomeUsageReport
    let kind: HomeUsageKind
    let pages: [HomeUsageReport.Page]
    let scenes: UsageSceneNames
    let part: HomeUsagePart
    var squareHeight: CGFloat = 18
    let pick: (HomeUsagePart) -> Void
    let openDevice: (HomeUsageDevice) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// Drawn again only for other numbers or another part of them.
    static func == (a: Self, b: Self) -> Bool {
        a.report.id == b.report.id && a.kind == b.kind && a.part == b.part && a.scenes == b.scenes && a.squareHeight == b.squareHeight
    }

    private var calendar: Calendar { report.usage.calendar }
    private var page: HomeUsageReport.Page { pages.first { $0.part == part } ?? pages[0] }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Cards")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, 9)
            Divider().overlay(Theme.rowDivider)
            HomeUsageGrid(report: report, kind: kind, page: page, scenes: scenes, height: squareHeight, openDevice: openDevice)
                .padding(.top, 12)
            ForEach(page.notes, id: \.self) { HomeUsageNote(text: $0).padding(.top, 8) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        #if DEBUG
        .homeUsageStep { step in
            if case .nextPart = step { pick(pages[((pages.firstIndex(of: page) ?? 0) + 1) % pages.count].part) }
        }
        #endif
        // One thermostat's list would only say the card above again.
        if !page.lines.isEmpty, kind != .heating || page.lines.count > 1 {
            HomeUsageDevicesCard(lines: page.lines, calendar: calendar, openDevice: openDevice)
        }
    }

    // MARK: The squircle (H5)

    private var header: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            HStack(spacing: 11) {
                if pages.count > 1 { cycle } else {
                    Image(systemName: kind.symbol).font(.title3).foregroundStyle(kind.color)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(kind.title).font(.headline).accessibilityAddTraits(.isHeader)
                    if pages.count > 1 {
                        HStack(spacing: 7) {
                            Text(name(page.part)).font(.footnote).foregroundStyle(.secondary)
                            // Apps can be too many to say anything as dots.
                            if pages.count <= 6 {
                                HomeUsageDots(count: pages.count, current: pages.firstIndex(of: page))
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            number(isLarge ? .leading : .trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(page.perDay.map { HomeUsageText.amount($0, kind) } ?? HomeUsageText.square(.notRecorded, kind))
                .font(.title3.weight(.bold))
                .accessibilityLabel(Text(verbatim: page.perDay.map { HomeUsageText.spokenAmount($0, kind) } ?? HomeUsageText.square(.notRecorded, kind)))
            if page.perDay != nil { Text("per day").font(.footnote).foregroundStyle(.secondary) }
            if let change = page.change {
                Text(HomeUsageText.change(change, kind))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(verbatim: HomeUsageText.spokenChange(change, kind)))
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private var cycle: some View {
        HomeUsageCycle(values: pages.map(\.part), value: page.part, name: name, symbol: symbol, pick: pick) {
            HomeUsageSquircle(systemImage: symbol(page.part), color: kind.color, tint: kind.tint)
        }
        .accessibilityLabel("Show: \(name(page.part))")
    }

    private func name(_ part: HomeUsagePart) -> String {
        switch part {
        case .all: String(localized: "All")
        case .occupied: String(localized: "Occupied")
        case .vacant: String(localized: "Vacant")
        case .app(let name): name
        case .speakers: String(localized: "Speakers")
        case .noApp: String(localized: "No App")
        case .purifiers: String(localized: "Air Purifiers")
        case .fans: String(localized: "Fans")
        case .humidifiers: String(localized: "Humidifiers")
        }
    }

    private func symbol(_ part: HomeUsagePart) -> String {
        switch part {
        case .app: "play.tv.fill"
        case .speakers: "hifispeaker.fill"
        case .purifiers: "air.purifier.fill"
        case .fans: "fan.fill"
        case .humidifiers: "humidifier.fill"
        case .all, .occupied, .vacant, .noApp: kind.symbol
        }
    }

}

/// By Device: each with how long it was on, over its hours.
struct HomeUsageDevicesCard: View {
    let lines: [HomeUsageReport.Page.Line]
    /// Without any lines, whether that's because none ran.
    var isRecorded = true
    let calendar: Calendar
    let openDevice: (HomeUsageDevice) -> Void

    @State private var showsAll = false

    var body: some View {
        HomeUsageCard(title: "By Device") {
            if lines.isEmpty {
                Text(isRecorded ? "Nothing on." : "Not recorded").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            let shown = showsAll ? lines : Array(lines.prefix(4))
            ForEach(shown) { line in
                let kind = line.device.kind
                HomeUsageDeviceRow(device: line.device, value: HomeUsageText.amount(line.total, kind),
                                   small: line.change.map { HomeUsageText.change($0, kind) },
                                   spoken: ([HomeUsageText.spokenAmount(line.total, kind)]
                                       + [line.change.map { HomeUsageText.spokenChange($0, kind) }].compactMap(\.self)).joined(separator: ", "),
                                   isFirst: line == shown.first) {
                    HomeUsageStrip(kind: kind, hours: line.hours)
                } action: { openDevice(line.device) }
            }
            if !lines.isEmpty { HomeUsageHours(calendar: calendar).padding(.bottom, 8) }
            if lines.count > 4 {
                Divider().overlay(Theme.rowDivider)
                Button(showsAll ? "Show Less" : "Show All \(lines.count)") { withAnimation(.snappy) { showsAll.toggle() } }
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
            }
        }
    }
}

/// Something that goes through its choices: a tap goes to the next, touch and hold lists them all.
struct HomeUsageCycle<Value: Hashable, Label: View>: View {
    let values: [Value]
    let value: Value
    let name: (Value) -> String
    var symbol: ((Value) -> String)?
    let pick: (Value) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        let next = values.next(after: value)
        Menu {
            Picker("Show", selection: Binding(get: { value }, set: { pick($0) })) {
                ForEach(values, id: \.self) { each in
                    if let symbol { SwiftUI.Label(name(each), systemImage: symbol(each)).tag(each) } else { Text(name(each)).tag(each) }
                }
            }
        } label: {
            label
        } primaryAction: {
            pick(next)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .sensoryFeedback(.selection, trigger: value)
        .accessibilityHint("Next, \(name(next)). Touch and hold for the list.")
    }
}

nonisolated extension Array where Element: Equatable {
    /// The one after this, and the first after the last.
    func next(after value: Element) -> Element { self[((firstIndex(of: value) ?? 0) + 1) % count] }
}

/// One of the squircles over the Lights, Doors and Air pages, with what it's on under it (F50, E1; F54, R1; F63, V4).
struct HomeUsageChoice<Value: Hashable>: View {
    let values: [Value]
    let value: Value
    let name: (Value) -> String
    let symbol: (Value) -> String
    let color: Color
    let tint: Color
    let pick: (Value) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HomeUsageCycle(values: values, value: value, name: name, symbol: symbol, pick: pick) {
            VStack(spacing: 5) {
                HomeUsageSquircle(systemImage: symbol(value), color: color, tint: tint)
                Text(name(value))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
            }
            .frame(minWidth: 60)
            .contentShape(.rect)
        }
        .accessibilityLabel(Text(verbatim: name(value)))
        .accessibilityAction(named: Text("Show \(name(values.next(after: value)))")) { pick(values.next(after: value)) }
    }
}

/// Those squircles in a row, the days first. Every card under them follows.
struct HomeUsageChoices<Content: View>: View {
    let model: HomeUsageModel
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: typeSize.isAccessibilitySize ? 14 : 18) {
            HomeUsageChoice(values: HomeUsageRange.allCases, value: model.range, name: { String(localized: "\($0.days) Days") }, symbol: { _ in "calendar" },
                            color: Theme.slate, tint: Theme.slateTint) { model.range = $0 }
            content
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One for each choice, the current one darker.
struct HomeUsageDots: View {
    let count: Int
    let current: Int?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { Circle().fill($0 == current ? Color.primary : Theme.hatch).frame(width: 5, height: 5) }
        }
        .accessibilityHidden(true)
    }
}

/// The room card's squircle, for a menu's label.
struct HomeUsageSquircle: View {
    let systemImage: String
    let color: Color
    let tint: Color

    @ScaledMetric(relativeTo: .body) private var side = 44.0

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: min(side, 56) * 0.42, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: min(side, 56), height: min(side, 56))
            .background(tint, in: RoomShortcutShape())
            .contentShape(RoomShortcutShape())
    }
}

// MARK: The grid (H4)

struct HomeUsageGrid: View {
    let report: HomeUsageReport
    let kind: HomeUsageKind
    /// The lights that the page is about, where there are main and secondary ones (F41, U2).
    var lights = HomeUsageLights.all
    let page: HomeUsageReport.Page
    let scenes: UsageSceneNames
    let height: CGFloat
    let openDevice: (HomeUsageDevice) -> Void

    private struct Pick: Equatable {
        var row: Int
        var hour: Int
    }

    @State private var pick: Pick?
    @State private var size = CGSize.zero
    @ScaledMetric(relativeTo: .caption2) private var labels = 32.0

    private let gap: CGFloat = 2
    private var calendar: Calendar { report.usage.calendar }
    /// The weekdays' room, leaving the squares most of it at large text sizes.
    private var inset: CGFloat { min(labels, 52) }
    private var step: CGFloat { (size.width - inset) / 24 }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Grid")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HomeUsageWeekdayNames(weekdays: page.rows.map(\.weekday), calendar: calendar, width: inset, height: height, gap: gap)
                HomeUsageSquares(color: kind.color, squares: page.squares, most: page.most, inset: gap, gap: gap)
                    .equatable()
                    .frame(height: (height + gap) * CGFloat(page.rows.count) - gap)
                    .accessibilityChildren { spoken }
            }
            // Over the squares, so picking one doesn't draw them all again.
            .overlay(alignment: .topLeading) {
                if let pick {
                    let square = frame(pick)
                    RoundedRectangle(cornerRadius: 4).stroke(Color.primary, lineWidth: 2)
                        .frame(width: square.width + 1, height: square.height + 3)
                        .offset(x: square.minX + 0.5, y: square.minY - 1.5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .contentShape(.rect)
            .gesture(SpatialTapGesture().onEnded { tap in
                let hour = Int((tap.location.x - inset) / step), row = Int(tap.location.y / (height + gap))
                guard tap.location.x >= inset, 0..<24 ~= hour, page.rows.indices ~= row else { return }
                pick = Pick(row: row, hour: hour)
            })
            .popover(isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }),
                     attachmentAnchor: .rect(.rect(pick.map(frame) ?? .zero)), arrowEdge: .top) {
                if let pick {
                    HomeUsageMomentPopover(moment: report.usage.moment(kind, page.part, lights, row: page.rows[pick.row], hour: pick.hour),
                                           calendar: calendar, scenes: scenes) { device in
                        self.pick = nil
                        openDevice(device)
                    }
                }
            }
            HomeUsageHours(calendar: calendar).padding(.leading, inset)
            key.padding(.top, 8)
        }
        #if DEBUG
        .task {
            guard let square = HomeUsageOpening.current.square, HomeUsageOpening.current.kind == kind else { return }
            // The screen has to be in first.
            try? await Task.sleep(for: .seconds(1.5))
            pick = Pick(row: square.weekday, hour: square.hour)
        }
        .homeUsageStep { step in
            if case .square(let square) = step { pick = square.map { Pick(row: $0.row, hour: $0.hour) } }
        }
        #endif
    }

    private func frame(_ pick: Pick) -> CGRect {
        CGRect(x: inset + step * CGFloat(pick.hour), y: (height + gap) * CGFloat(pick.row), width: step, height: height)
    }

    /// The rows and squares for VoiceOver, where they're drawn.
    private var spoken: some View {
        VStack(spacing: gap) {
            ForEach(Array(page.rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Rectangle()
                            .padding(.leading, gap)
                            .accessibilityElement()
                            .accessibilityLabel(Text(verbatim: HomeUsageText.weekday(row.weekday, calendar) + ", " + HomeUsageText.hours(hour, calendar)))
                            .accessibilityValue(Text(verbatim: HomeUsageText.square(page.squares[index][hour], kind)))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { pick = Pick(row: index, hour: hour) }
                    }
                }
                .frame(height: height)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: HomeUsageText.weekday(row.weekday, calendar) + ". " + HomeUsageText.row(page.squares[index], kind, calendar)))
            }
        }
    }

    /// What the colors stand for; each view has its own scale.
    private var key: some View {
        FlowKey {
            if page.most > 0 {
                HStack(spacing: 6) {
                    Text("None")
                    LinearGradient(stops: [.init(color: Theme.field, location: 0), .init(color: kind.color.usageShade(0, of: 1), location: 0.08),
                                           .init(color: kind.color, location: 1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 64, height: 10)
                        .clipShape(.rect(cornerRadius: 3))
                    Text(HomeUsageText.perHour(page.most, kind))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: String(localized: "Colors go from none to \(HomeUsageText.perHour(page.most, kind))")))
            }
            if page.squares.joined().contains(.notRecorded) { NotRecordedKey() }
        }
    }
}

/// The names beside a grid's rows.
struct HomeUsageWeekdayNames: View {
    let weekdays: [Int]
    let calendar: Calendar
    let width: CGFloat
    let height: CGFloat
    let gap: CGFloat

    var body: some View {
        VStack(spacing: gap) {
            ForEach(weekdays, id: \.self) { weekday in
                Text(HomeUsageText.shortWeekday(weekday, calendar))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(width: width, height: height, alignment: .leading)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Side by side where it fits, else one above the other.
struct FlowKey<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { content }.fixedSize()
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }
}

/// Rows of 24 squares, drawn in one go: a view for each took most of the time to open or change one.
struct HomeUsageSquares: View, Equatable {
    let color: Color
    let squares: [[HomeUsage.Square]]
    let most: Double
    /// What the palest color stands for.
    var least = 0.0
    /// The time in Good or better, from yellow to green (F63, V8).
    var isGood = false
    /// Before the first square, and between them.
    var inset: CGFloat = 0
    let gap: CGFloat
    /// The hours of the first row with a dot: something was left open (F21, D5).
    var dots: Set<Int> = []

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Squares")
        #endif
        Canvas { context, size in
            let width = (size.width - inset - gap * 23) / 24, height = (size.height - gap * CGFloat(squares.count - 1)) / CGFloat(squares.count)
            var missing: [CGRect] = []
            for (row, squares) in squares.enumerated() {
                for (hour, square) in squares.enumerated() {
                    let frame = CGRect(x: inset + (width + gap) * CGFloat(hour), y: (height + gap) * CGFloat(row), width: width, height: height)
                    switch square {
                    case .amount(let value): context.fill(Path(roundedRect: frame, cornerRadius: 3), with: .color(isGood ? .usageGood(value) : color.usageShade(value - least, of: most - least)))
                    case .nothing: context.fill(Path(roundedRect: frame, cornerRadius: 3), with: .color(Theme.field))
                    case .notRecorded: missing.append(frame)
                    // Blank, so it isn't taken for nothing on.
                    case .unmatched: context.fill(Path(roundedRect: frame, cornerRadius: 3), with: .color(Theme.field.opacity(0.35)))
                    case .pending, .skipped:
                        context.stroke(Path(roundedRect: frame.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 3), with: .color(Theme.rowDivider), lineWidth: 0.5)
                    }
                }
            }
            context.hatch(missing, cornerRadius: 3)
            for hour in dots {
                let center = CGPoint(x: inset + (width + gap) * CGFloat(hour) + width / 2, y: height / 2)
                HomeUsageDot.draw(at: center, in: context)
            }
        }
    }
}

/// Marks an hour something was left open or unlocked in, on any color.
struct HomeUsageDot: View {
    static func draw(at center: CGPoint, in context: GraphicsContext) {
        func circle(_ side: CGFloat) -> Path { Path(ellipseIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)) }
        context.fill(circle(6), with: .color(Theme.surface))
        context.fill(circle(4), with: .color(.primary))
    }

    var body: some View { Circle().fill(Color.primary).frame(width: 7, height: 7) }
}

extension GraphicsContext {
    /// Time that wasn't recorded, as `UsageHatch` draws it, in all of these at once.
    func hatch(_ frames: [CGRect], cornerRadius: CGFloat) {
        guard !frames.isEmpty else { return }
        var shapes = Path(), lines = Path()
        for frame in frames {
            shapes.addRoundedRect(in: frame, cornerSize: CGSize(width: cornerRadius, height: cornerRadius))
        }
        // One pattern over all of them, so a square's lines don't end up in the one beside it.
        let all = shapes.boundingRect
        for x in stride(from: all.minX - all.height, to: all.maxX, by: 5) {
            lines.move(to: CGPoint(x: x, y: all.maxY))
            lines.addLine(to: CGPoint(x: x + all.height, y: all.minY))
        }
        var context = self
        context.opacity = 0.7
        context.drawLayer { layer in
            layer.clip(to: shapes)
            layer.fill(shapes, with: .color(Theme.field))
            layer.stroke(lines, with: .color(Theme.hatch), lineWidth: 1.2)
        }
    }
}

/// One device's 24 hours, on its own scale or the one its card has.
struct HomeUsageStrip: View {
    let kind: HomeUsageKind
    let hours: [Double?]
    var most: Double?
    var height: CGFloat = 14

    var body: some View {
        HomeUsageSquares(color: kind.color, squares: [HomeUsage.squares(hours)], most: most ?? hours.compactMap(\.self).max() ?? 0, gap: 2)
            .equatable()
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// Midnight to midnight, under the squares.
struct HomeUsageHours: View {
    let calendar: Calendar

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let hours = typeSize.isAccessibilitySize ? [0, 12, 24] : [0, 6, 12, 18, 24]
        HStack(spacing: 0) {
            ForEach(hours, id: \.self) { hour in
                if hour > 0 { Spacer(minLength: 2) }
                Text(HomeUsageText.clock(hour, calendar))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.top, 4)
        .accessibilityHidden(true)
    }
}

// MARK: A square's popover (H6)

struct HomeUsageMomentPopover: View {
    let moment: HomeUsage.Moment
    let calendar: Calendar
    let scenes: UsageSceneNames
    let openDevice: (HomeUsageDevice) -> Void

    private var part: String? {
        switch moment.part {
        case .occupied: String(localized: "Occupied")
        case .vacant: String(localized: "Vacant")
        case .app(let name): name
        case .speakers: String(localized: "Speakers")
        case .noApp: String(localized: "No App")
        case .purifiers: String(localized: "Air Purifiers")
        case .fans: String(localized: "Fans")
        case .humidifiers: String(localized: "Humidifiers")
        case .all: nil
        }
    }

    private var when: String {
        [moment.lights == .all ? nil : moment.lights.name, part, moment.averaged > 0 || moment.day != nil ? HomeUsageText.when(moment, calendar) : nil].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        // All of it scrolls, so at large text the title is still at the top.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(HomeUsageText.title(moment, calendar)).font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if !when.isEmpty { Text(when).font(.footnote).foregroundStyle(.secondary) }
                    if let recorded = moment.recorded, recorded >= Int(HomeUsageTally.least) {
                        Text("\(recorded / 60) min of it recorded").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
                Divider().overlay(Theme.rowDivider)
                if moment.lines.isEmpty {
                    Text(HomeUsageText.square(moment.square, moment.kind))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 10)
                } else {
                    ForEach(moment.lines) { line in
                        HomeUsageDeviceRow(device: line.device, value: HomeUsageText.inHour(line.amount, moment.kind),
                                           spoken: HomeUsageText.spokenAmount(line.amount, moment.kind),
                                           note: HomeUsageText.scene(line.scene, scenes),
                                           isFirst: line == moment.lines.first) { EmptyView() } action: { openDevice(line.device) }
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
