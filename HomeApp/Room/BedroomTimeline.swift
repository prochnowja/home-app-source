import SwiftUI

private nonisolated let railSpace = "bedroomRail"

/// The thick line beside cards that aren't at a time.
private struct RailBar: View {
    let color: Color
    var body: some View { Capsule().fill(color).frame(width: 6).accessibilityHidden(true) }
}

/// Cards after the timeline, under a header like Automations', in line with the timeline's and with a line of
/// their own beside them (F3.29, T17). No line at the accessibility sizes, as there.
struct RailGroup<Cards: View>: View {
    let title: LocalizedStringKey
    let color: Color
    @ViewBuilder let cards: Cards

    @Environment(\.dynamicTypeSize) private var typeSize
    /// As the timeline's.
    @ScaledMetric(relativeTo: .caption) private var timeWidth = 52.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 2)
            if typeSize.isAccessibilitySize { cards } else {
                cards
                    .padding(.leading, timeWidth + 28)
                    .background(alignment: .topLeading) { RailBar(color: color).offset(x: timeWidth + 11) }
            }
        }
        .padding(.top, 8)
    }
}

/// F3a - Bedroom Template: the rail a bedroom's automations hang on (T2, T4, T6). Times down the
/// left, a dot where something runs at a set time, and today's sunrise and sunset, with a card where
/// something starts at them (F3n). What runs all day is apart from it, beside a bar of its own, and thick
/// amber bars on the rail say when the rest can run (F3.29).
/// At the accessibility sizes the time goes above its card and there's no rail.
struct BedroomTimeline<Card: View, Editor: View>: View {
    let day: BedroomDay
    /// The automations that are on, by ID: only those have a bar (F3.29, T5).
    var playing: Set<String> = []
    /// Something can be added: press and hold a time or the rail (F3f, X7; F3.29, T9).
    let canHold: Bool
    /// Where it was held, while New Automation is open.
    @Binding var hold: BedroomHold?
    var isAllDayFirst = BedroomDay.isAllDayFirst
    @ViewBuilder let card: (BedroomDay.Stop) -> Card
    @ViewBuilder let editor: (BedroomHold) -> Editor

    /// Where each stop is, for the time a press on the rail means.
    @State private var frames: [BedroomDay.Stop.ID: ClosedRange<CGFloat>] = [:]
    @State private var railHeight: CGFloat = 0

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var timeWidth = 52.0
    @ScaledMetric(relativeTo: .caption) private var timeTop = 15.0

    /// The rail's middle, past the times.
    private var railX: CGFloat { timeWidth + 14 }
    private var cardX: CGFloat { timeWidth + 28 }

    var body: some View {
        // No line between the two (F3.29, T2).
        VStack(alignment: .leading, spacing: 36) {
            ForEach(BedroomDay.Section.order(isAllDayFirst: isAllDayFirst), id: \.self) { section in
                let stops = day.stops(in: section)
                if !stops.isEmpty {
                    switch section {
                    case .allDay: allDay(stops)
                    case .devices: EmptyView()
                    case .line: if typeSize.isAccessibilitySize { list(stops) } else { line(stops) }
                    }
                }
            }
        }
    }

    // MARK: All Day (F3.29, T2)

    @ViewBuilder private func allDay(_ stops: [BedroomDay.Stop]) -> some View {
        let cards = VStack(alignment: .leading, spacing: 12) { ForEach(stops) { card($0) } }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("All Day").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                cards
            }
        } else {
            ZStack(alignment: .topLeading) {
                time(String(localized: "All Day")).padding(.top, timeTop).accessibilityAddTraits(.isHeader)
                cards.padding(.leading, cardX)
            }
            .background(alignment: .topLeading) { bar(Theme.accent).offset(x: railX - 3) }
            .accessibilityElement(children: .contain)
        }
    }

    private func bar(_ color: Color) -> some View { RailBar(color: color) }

    // MARK: The day's line

    /// At the accessibility sizes.
    private func list(_ stops: [BedroomDay.Stop]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(stops) { stop in
                if stop.isMarker, case .sun(let sun) = stop.part {
                    Label { Text(verbatim: "\(sun.title), \(text(stop))") } icon: { Image(systemName: symbol(sun)) }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if case .sun(let sun) = stop.part {
                            // The card's title says both to VoiceOver (F3n, O6).
                            Label { Text(text(stop)) } icon: { Image(systemName: symbol(sun)) }.font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                        } else if stop.time != nil {
                            Text(stop.pause.map { SuggestionText.hours($0.value.hours) } ?? text(stop)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader).accessibilityHidden(isStretch(stop))
                        }
                        card(stop)
                    }
                }
            }
            // There's no rail to hold here.
            if canHold {
                Button("New Automation", systemImage: "plus") { hold = .usual() }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .popover(item: $hold) { editor($0) }
            }
        }
    }

    private func line(_ stops: [BedroomDay.Stop]) -> some View {
        let marks = marks(stops)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(stops) { stop in
                let isQuiet = canHold && day.isQuiet(after: stop.id)
                Group {
                    if stop.isMarker, case .sun(let sun) = stop.part { marker(sun, stop) } else { row(stop) }
                }
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                    let frame = proxy.frame(in: .named(railSpace))
                    return frame.minY...max(frame.minY, frame.maxY)
                } action: { frames[stop.id] = $0 }
                // Room to press where nothing is for a while: 56 points clear of the times around it (F3.29, T12).
                .frame(minHeight: isQuiet && stop.pause == nil ? (stop.isMarker ? 70 : 84) : nil, alignment: .top)
                .padding(.bottom, isQuiet && stop.pause != nil ? 48 : 0)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { railHeight = $0 }
        // When automations can run (F3.29, T5). The cards say the hours to VoiceOver.
        .background(alignment: .topLeading) {
            let bars = BedroomRail.bars(stops, playing: playing, marks, end: railHeight - 8)
            ZStack(alignment: .topLeading) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                    self.bar(Theme.light)
                        .frame(height: bar.y.upperBound - bar.y.lowerBound)
                        // Beside the break's own.
                        .offset(x: railX - 3 - (bar.isBeside ? 8 : 0), y: bar.y.lowerBound)
                }
            }
        }
        .background(alignment: .topLeading) {
            Capsule()
                .fill(LinearGradient(stops: [.init(color: Theme.light, location: 0), .init(color: Theme.daylight, location: 0.25),
                                             .init(color: Theme.daylight, location: 0.72), .init(color: Theme.media, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 3)
                .padding(.vertical, 8)
                .offset(x: railX - 1.5)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) { if canHold { holdStrip(marks, stops) } }
        .coordinateSpace(.named(railSpace))
    }

    /// The times and the rail, up to the cards.
    private func holdStrip(_ marks: [BedroomRail.Mark], _ stops: [BedroomDay.Stop]) -> some View {
        Color.clear
            .frame(width: cardX)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(HoldGesture { point in
                guard let held = BedroomRail.hold(at: point.y, marks) else { return }
                hold = held
            })
            .overlay(alignment: .topLeading) {
                if let hold {
                    ZStack(alignment: .topLeading) {
                        // One that's shown is there already.
                        if case .time(let held) = hold.start, !marks.contains(where: { abs($0.y - hold.y) <= BedroomRail.reach }) {
                            time(SuggestionText.time(held), color: Theme.accent).offset(y: hold.y - 8)
                        }
                        Circle()
                            .fill(Theme.accent.opacity(0.25))
                            .strokeBorder(Theme.accent, lineWidth: 2)
                            .frame(width: 34, height: 34)
                            .offset(x: railX - 17, y: hold.y - 17)
                    }
                    .allowsHitTesting(false)
                }
            }
            .sensoryFeedback(.impact, trigger: hold) { $1 != nil }
            .popover(item: $hold, attachmentAnchor: .rect(.rect(CGRect(x: railX - 17, y: (hold?.y ?? 0) - 17, width: 34, height: 34)))) { editor($0) }
            .accessibilityElement()
            .accessibilityLabel(Text("The Day’s Line"))
            .accessibilityAction(named: Text("New Automation")) { hold = .usual(y: railHeight / 2) }
    }

    /// The times that are on the rail, at their heights.
    private func marks(_ stops: [BedroomDay.Stop]) -> [BedroomRail.Mark] {
        stops.flatMap { stop -> [BedroomRail.Mark] in
            guard let time = stop.time, let frame = frames[stop.id] else { return [] }
            if let pause = stop.pause {
                return [.init(y: frame.lowerBound + 10, minutes: pause.value.from.minutes, part: stop.part), .init(y: frame.upperBound - 10, minutes: pause.value.to.minutes, part: stop.part)]
            }
            return [.init(y: stop.isMarker ? (frame.lowerBound + frame.upperBound) / 2 : frame.lowerBound + timeTop + 8, minutes: time.minutes, part: stop.part)]
        }
    }

    private func isStretch(_ stop: BedroomDay.Stop) -> Bool { if case .stretch = stop.part { true } else { false } }
    /// An amber bar starts there, which says it instead of a dot.
    private func startsBar(_ stop: BedroomDay.Stop) -> Bool { isStretch(stop) && stop.automations.contains { playing.contains($0.id) } }

    private func row(_ stop: BedroomDay.Stop) -> some View {
        ZStack(alignment: .topLeading) {
            card(stop).padding(.leading, cardX)
            if let pause = stop.pause {
                // Its hours are at both ends.
                time(stop).padding(.top, timeTop).accessibilityHidden(true)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    time(pause.value.to)
                }
                .padding(.bottom, timeTop)
                .accessibilityHidden(true)
                Capsule()
                    .fill(pause.isOn ? Theme.media : Color(.systemGray3))
                    .frame(width: 6)
                    .padding(.vertical, 10)
                    .offset(x: railX - 3)
                    .accessibilityHidden(true)
            } else if case .sun(let sun) = stop.part {
                // The card's title says both to VoiceOver (F3n, O6).
                time(stop).padding(.top, timeTop).accessibilityHidden(true)
                badge(sun)
                    .offset(x: railX - 12, y: timeTop - 4)
                    .accessibilityHidden(true)
            } else if stop.time != nil {
                // A stretch's card says both to VoiceOver (F3.29, T5).
                time(stop).padding(.top, timeTop).accessibilityAddTraits(.isHeader).accessibilityHidden(isStretch(stop))
                // A scene's is dashed and gray: nothing runs then by itself (F3.17, H1).
                if !startsBar(stop) {
                    Circle()
                        .fill(Theme.surface)
                        .strokeBorder(isByHand(stop) ? Color.secondary : Theme.accent, style: isByHand(stop) ? StrokeStyle(lineWidth: 2, dash: [2.5, 2]) : StrokeStyle(lineWidth: 3))
                        .frame(width: 12, height: 12)
                        .offset(x: railX - 6, y: timeTop + 2)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func isByHand(_ stop: BedroomDay.Stop) -> Bool { if case .scene = stop.part { true } else { false } }
    private func time(_ stop: BedroomDay.Stop) -> some View { time(text(stop)) }
    private func time(_ time: TimeOfDay) -> some View { self.time(SuggestionText.time(time)) }

    private func time(_ text: String, color: Color = .secondary) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(width: timeWidth, alignment: .trailing)
    }

    private func marker(_ sun: AutomationDraft.Sun, _ stop: BedroomDay.Stop) -> some View {
        HStack(spacing: 0) {
            time(stop)
            badge(sun).padding(.horizontal, 2)
            Text(sun.title).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(sun.title), \(text(stop))"))
    }

    private func badge(_ sun: AutomationDraft.Sun) -> some View {
        Image(systemName: symbol(sun))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(sun == .sunrise ? Theme.lampGlyph : Theme.mediaGlyph)
            .frame(width: 24, height: 24)
            .background(sun == .sunrise ? Theme.lampSquircle : Theme.mediaSquircle, in: Circle())
    }

    private func text(_ stop: BedroomDay.Stop) -> String { stop.time.map(SuggestionText.time) ?? "" }
    private func symbol(_ sun: AutomationDraft.Sun) -> String { sun == .sunrise ? "sunrise.fill" : "sunset.fill" }
}

extension AutomationDraft.Sun {
    var title: String { self == .sunrise ? String(localized: "Sunrise") : String(localized: "Sunset") }
}

/// A part of the day with nothing in it yet, as quiet as a stopped automation.
struct BedroomBlank: View {
    let systemImage: String
    let title: LocalizedStringKey
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            IconSquare(systemImage: systemImage, color: .secondary, tint: Theme.off, active: false, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                if !text.isEmpty { Text(text).font(.footnote).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

private extension StandardPlan.Line.Mark {
    var sign: String {
        switch self {
        case .adds: "+"
        case .removes: "−"
        case .changes: "→"
        }
    }
}

/// What an opened row of a bedroom would do (F3a, T7 to T11): its chips, everything it changes, the
/// devices that can be left out, and what stays as it is.
struct BedroomRowChanges: View {
    let plan: StandardPlan
    let tweak: ((inout StandardTweak) -> Void) -> Void

    @State private var editing: Chip?
    /// Until it's tapped, open where it has a level to see (F49, B4).
    @State private var showsDevices: Bool?

    private enum Chip { case time, hours, lux, speed }

    private var isMove: Bool { if case .convert = plan.row { true } else { false } }
    /// The lights at bedtime have it above, with the bedroom it's from.
    private var time: TimeOfDay? { plan.row == .types(.bedtime) ? nil : plan.time }
    private var hasNoChips: Bool { time == nil && plan.hours == nil && plan.lux == nil && plan.speed == nil && plan.sunsetOffset == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // First, so it's one tap away on a phone too (F3g, N2).
            if let inDark = plan.secondaryInDark {
                VStack(alignment: .leading, spacing: 6) {
                    text(String(localized: "Accent lights")).fontWeight(.medium)
                    ComeOnPicker(inDark: Binding(get: { inDark }, set: { new in tweak { $0.secondaryInDark = new } }))
                }
                .purpleBox()
            }
            if let isAtSunset = plan.isAtSunset {
                VStack(alignment: .leading, spacing: 6) {
                    text(String(localized: "Close")).fontWeight(.medium)
                    ShutPicker(isAtSunset: Binding(get: { isAtSunset }, set: { new in tweak { ($0.time, $0.isAtSunset) = (new ? nil : StandardRoom.usualShut, new) } }))
                }
                .purpleBox()
            }
            if let minutes = plan.turnOffAfter {
                VStack(alignment: .leading, spacing: 6) {
                    text(String(localized: "Off After the Last Motion")).fontWeight(.medium)
                    QuietPicker(minutes: Binding(get: { minutes }, set: { new in tweak { $0.turnOffAfter = new } }), saved: nil, pauses: StandardSetStore.shared.uses[plan.roomID]?.pauses)
                }
                .purpleBox()
            }
            if plan.row == .vacantAtStart { VacantAtStartParts(plan: plan, tweak: tweak) } else if plan.row == .vacantDoor { VacantDoorParts(plan: plan) } else if case .convert = plan.row { steps } else {
                if !hasNoChips || !plan.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        chips
                        ForEach(plan.notes, id: \.self) { text($0).foregroundStyle(.secondary) }
                    }
                    .purpleBox()
                }
            }
            if !plan.warnings.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").fontWeight(.semibold).foregroundStyle(Theme.warning).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) { ForEach(plan.warnings, id: \.self) { text($0) } }
                }
                .accessibilityElement(children: .combine)
                .purpleBox()
            }
            // A move's steps have said it.
            if !plan.lines.isEmpty, !isMove, plan.row != .vacantAtStart {
                VStack(alignment: .leading, spacing: 6) { ForEach(plan.lines, id: \.text) { line($0) } }.purpleBox()
            }
            if plan.secondaryInDark != nil { roles } else if !plan.lights.isEmpty { devices }
            ForEach(plan.kept) { kept in
                VStack(alignment: .leading, spacing: 1) {
                    text(kept.name).fontWeight(.medium)
                    text(kept.why).foregroundStyle(.secondary)
                }
                .purpleBox()
            }
        }
    }

    // MARK: Move to a Scene (T11)

    @ViewBuilder private var steps: some View {
        let draft = plan.changes.first?.draft, old = plan.changes.first?.name ?? ""
        VStack(alignment: .leading, spacing: 10) {
            step(1, String(localized: "Its actions move to a scene"), String(localized: "\(draft?.sceneName ?? ""), which you’ll also see in Apple Home."))
            if let name = draft?.name, name != old {
                step(2, String(localized: "The automation gets a matching name"), String(localized: "\(old) becomes \(name)."))
                step(3, String(localized: "What it does stays the same"), String(localized: "The change this is for comes next, as a row of its own."))
            } else {
                step(2, String(localized: "What it does stays the same"), String(localized: "The change this is for comes next, as a row of its own."))
            }
        }
        .purpleBox()
        text(String(localized: "The move can’t be undone. Dismiss it and this one stays with the Home app.")).foregroundStyle(.secondary)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number, format: .number).fontWeight(.semibold).foregroundStyle(Theme.ai)
            VStack(alignment: .leading, spacing: 1) {
                text(title).fontWeight(.medium)
                text(detail).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Chips

    @ViewBuilder private var chips: some View {
        RoomFlowLayout(spacing: 6, lineSpacing: 6) {
            if let time {
                chip(.time, SuggestionText.time(time), label: String(localized: "Time"))
                if plan.scenes.count + (plan.offersNewScene ? 1 : 0) > 1 { scenes }
            }
            if let offset = plan.sunsetOffset { sunset(offset) }
            if let hours = plan.hours { chip(.hours, SuggestionText.hours(hours), label: String(localized: "Hours")) }
            if let lux = plan.lux { chip(.lux, String(localized: "Below \(lux.formatted(.number.precision(.fractionLength(0)))) lux"), label: String(localized: "Light level")) }
            if plan.televisions > 0 { Text("TV is off").frame(minHeight: 28) }
            if let speed = plan.speed { chip(.speed, "\(speed)%", label: String(localized: "Speed")) }
        }
        switch editing {
        case .time?:
            if let time = plan.time {
                DatePicker("Time", selection: Binding(get: { time.date }, set: { new in tweak { $0.time = TimeOfDay(date: new) } }), displayedComponents: .hourAndMinute)
            }
        case .hours?:
            if let hours = plan.hours {
                DatePicker("From", selection: Binding(get: { hours.from.date }, set: { new in tweak { $0.hours = SuggestionHours(from: TimeOfDay(date: new), to: hours.to) } }),
                           displayedComponents: .hourAndMinute)
                DatePicker("To", selection: Binding(get: { hours.to.date }, set: { new in tweak { $0.hours = SuggestionHours(from: hours.from, to: TimeOfDay(date: new)) } }),
                           displayedComponents: .hourAndMinute)
            }
        case .lux?:
            if let lux = plan.lux {
                Stepper(value: Binding(get: { lux }, set: { new in tweak { $0.lux = new } }), in: 5...1000, step: 5) {
                    Text("Below \(lux.formatted(.number.precision(.fractionLength(0)))) lux")
                }
            }
        case .speed?:
            if let speed = plan.speed {
                Stepper(value: Binding(get: { speed }, set: { new in tweak { $0.speed = new } }), in: 5...100, step: 5) { Text(verbatim: "\(speed)%") }
            }
        case nil: EmptyView()
        }
        if plan.row == .darkLights, plan.lux == nil {
            HStack(spacing: 8) {
                text(String(localized: "After Sunset")).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                IncludeSquare(name: String(localized: "After Sunset"), isIncluded: plan.tweak.isAfterSunset) { tweak { $0.isAfterSunset.toggle() } }
            }
        }
    }

    private func chip(_ kind: Chip, _ value: String, label: String) -> some View {
        PurpleChip(text: value, isEditing: editing == kind) { withAnimation(.snappy) { editing = editing == kind ? nil : kind } }
            .accessibilityLabel(Text(verbatim: "\(label), \(value)"))
    }

    /// Which scene Good Morning runs.
    private var scenes: some View {
        let name = plan.scene?.name ?? String(localized: "New Scene")
        return Menu {
            Picker("Scene", selection: Binding(get: { plan.scene?.id }, set: { id in tweak { $0.scene = id.map { .existing($0) } ?? .new } })) {
                ForEach(plan.scenes) { Text($0.name).tag(String?.some($0.id)) }
                if plan.offersNewScene { Text("New Scene").tag(String?.none) }
            }
        } label: { menuLabel(name) }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityLabel(Text(verbatim: "\(String(localized: "Scene")), \(name)"))
    }

    /// When the one at dusk checks (F3m, M4).
    private func sunset(_ offset: Int) -> some View {
        let name = StandardRoom.afterSunset(offset)
        return Menu {
            Picker("When", selection: Binding(get: { offset }, set: { new in tweak { $0.sunsetOffset = new } })) {
                ForEach(RoomDayUse.Rule.duskOffsets, id: \.self) { offset in
                    if offset == 0 { Text("At Sunset").tag(offset) } else { Text("\(offset) Minutes After Sunset").tag(offset) }
                }
            }
        } label: { menuLabel(name) }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityLabel(Text(verbatim: "\(String(localized: "When")), \(name)"))
    }

    private func menuLabel(_ name: String) -> some View {
        Text(name)
            .fontWeight(.medium)
            .foregroundStyle(Theme.ai)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background(Theme.aiTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.vertical, 8)
            .contentShape(.rect)
    }

    // MARK: What changes

    /// What each light is for, and why. A tap changes it (F3g, N3).
    private var roles: some View {
        ForEach(plan.lights) { light in
            HStack(spacing: 8) {
                Group {
                    if let level = light.level, light.isIncluded {
                        NewLightLevel(light: light, level: level, why: light.why) { new in tweak { $0.levels[light.id] = new } }
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            text(light.name).fontWeight(.medium)
                            if let why = light.why { text(why).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let role = light.role {
                    PurpleChip(text: role.name, isEditing: false) { tweak { $0.roles[light.id] = role.next(canLeaveOut: light.canLeaveOut) } }
                        .accessibilityLabel(Text(verbatim: "\(light.name), \(role.name)"))
                }
            }
            .purpleBox()
        }
    }

    private var devices: some View {
        WhatChanges(title: plan.row == .matchTemplate ? "What’s Different" : [.startDay, .matchHours, .doorShut, .lightLevel].contains(plan.row) ? "Automations" : "Devices", isShown: Binding(get: { showsDevices ?? (plan.hasNewLevel || plan.row == .matchTemplate) }, set: { showsDevices = $0 })) {
            ForEach(plan.lights) { light in
                HStack(spacing: 8) {
                    Group {
                        if let level = light.level, light.isIncluded {
                            NewLightLevel(light: light, level: level) { new in tweak { $0.levels[light.id] = new } }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            text(light.text)
                        }
                    }
                    .purpleBox()
                    .opacity(light.isIncluded ? 1 : 0.45)
                    IncludeSquare(name: light.name, isIncluded: light.isIncluded) { tweak { $0.lights[light.id] = !light.isIncluded } }
                }
            }
        }
    }

    private func line(_ line: StandardPlan.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: line.mark.sign)
                .fontWeight(.semibold)
                .foregroundStyle(line.mark == .adds ? Theme.good : .secondary)
                .accessibilityHidden(true)
            text(line.text)
        }
    }

    private func text(_ line: String) -> Text { Text(line) }
}
