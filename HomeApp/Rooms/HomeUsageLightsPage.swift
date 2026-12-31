import SwiftData
import SwiftUI

// F50 - the Lights page: what it's about in one row of squircles, then
// the trend, whose bars pick a day, Left On by room, and the weekdays by hours. A room and a light each
// open a page of their own. `HomeUsageTrend` and `HomeUsageLightList` have the numbers; this only draws them.

// MARK: What the page is about (E1)

/// The days, which lights, and whether someone was there. Every card under them follows.
struct HomeUsageLightChoices: View {
    let model: HomeUsageModel
    /// Nil until there are numbers, when only the days can be picked.
    let report: HomeUsageReport?
    /// A room's or a light's own page is only about these; nil for all of them.
    var entries: [HomeUsageEntry]?

    var body: some View {
        HomeUsageChoices(model: model) {
            if let report, report.pages[.lights] != nil {
                if entries.map({ Set($0.map(\.device.isSecondary)).count == 2 }) ?? report.hasBothLights {
                    HomeUsageChoice(values: HomeUsageLights.allCases, value: model.selection.lights, name: \.pageName, symbol: \.symbol,
                                    color: HomeUsageKind.lights.color, tint: HomeUsageKind.lights.tint) { model.selection.lights = $0 }
                }
                let parts = parts(report)
                if parts.count > 1 {
                    let part = model.selection.lightPart(report)
                    HomeUsageChoice(values: parts, value: part, name: HomeUsageText.name, symbol: Self.symbol, color: Self.color(part), tint: Self.tint(part)) { model.selection.parts[.lights] = $0 }
                }
            }
        }
        #if DEBUG
        .homeUsageStep { step in
            guard let report, entries == nil else { return }
            if case .nextPart = step { model.selection.parts[.lights] = parts(report).next(after: model.selection.lightPart(report)) }
            if case .nextLights = step, report.hasBothLights { model.selection.lights = HomeUsageLights.allCases.next(after: model.selection.lights) }
        }
        #endif
    }

    /// The time that's meant to go down comes first.
    private func parts(_ report: HomeUsageReport) -> [HomeUsagePart] {
        let has = Set(entries.map { $0.flatMap(\.tallies.keys) } ?? report.pages(.lights, model.selection.lights)?.map(\.part) ?? [])
        return [.vacant, .occupied, .all].filter(has.contains)
    }

    /// As a room's automations have them.
    private static func symbol(_ part: HomeUsagePart) -> String {
        switch part {
        case .vacant: "figure.walk.departure"
        case .occupied: "person.fill"
        default: "person"
        }
    }

    private static func color(_ part: HomeUsagePart) -> Color {
        switch part {
        case .vacant: Theme.slate
        case .occupied: Theme.good
        default: .secondary
        }
    }

    private static func tint(_ part: HomeUsagePart) -> Color {
        switch part {
        case .vacant: Theme.slateTint
        case .occupied: Theme.goodBackground
        default: Theme.off
        }
    }
}

private extension HomeUsageLights {
    /// Beside "All" for the time, this one says what it's all of.
    var pageName: String { self == .all ? String(localized: "All Lights") : name }
}

/// A room or a light with a page of its own, and the day that was picked where it was tapped.
struct HomeUsageLightPlace: Hashable {
    enum Subject: Hashable { case room(HomeUsageRoom), light(HomeUsageDevice) }
    var subject: Subject
    var day: Date?
}

struct HomeUsageLightDestination: View {
    let model: HomeUsageModel
    let place: HomeUsageLightPlace

    var body: some View {
        switch place.subject {
        case .room(let room): HomeUsageLightRoomPage(model: model, room: room, day: place.day)
        case .light(let device): HomeUsageLightPage(model: model, device: device, day: place.day)
        }
    }
}

// MARK: The cards

/// The trend, Left On and the weekdays (E2). The day picked goes with these: another range or room starts over.
struct HomeUsageLightsCards: View, Equatable {
    let report: HomeUsageReport
    let lights: HomeUsageLights
    let part: HomeUsagePart
    let scenes: UsageSceneNames
    var squareHeight: CGFloat = 18
    let open: (HomeUsageLightPlace) -> Void

    @State private var picked: Date?

    /// Drawn again only for other numbers, another part of them, or the day picked here.
    static func == (a: Self, b: Self) -> Bool {
        a.report.id == b.report.id && a.lights == b.lights && a.part == b.part && a.scenes == b.scenes && a.squareHeight == b.squareHeight
    }

    private var calendar: Calendar { report.usage.calendar }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Cards")
        #endif
        let trend = report.trend(.lights, lights), bar = trend.flatMap { trend in trend.bar(picked).map { trend.bars[$0] } }
        if let trend { HomeUsageTrendCard(trend: trend, range: report.usage.range, part: part, calendar: calendar, picked: $picked) }
        HomeUsageLeftOnCard(list: bar.map { HomeUsageLightList(report.usage, lights, part, days: $0.days) } ?? report.list(lights, part), report: report, lights: lights, part: part,
                            isRoom: report.usage.isRoom, bar: bar, clear: { picked = nil }) { open(HomeUsageLightPlace(subject: $0, day: bar?.start)) }
        if let pages = report.pages(.lights, lights), let page = pages.first(where: { $0.part == part }) {
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageCardTitle("By Weekday")
                HomeUsageGrid(report: report, kind: .lights, lights: lights, page: page, scenes: scenes, height: squareHeight) { open(HomeUsageLightPlace(subject: .light($0))) }
                    .padding(.top, 12)
                ForEach(page.notes, id: \.self) { HomeUsageNote(text: $0).padding(.top, 8) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .groupCard()
        }
    }
}

/// A card's title over its line, with the day that's picked beside it (E4), or something else.
struct HomeUsageCardTitle<Trailing: View>: View {
    private let title: Text
    private let bar: HomeUsageTrend.Bar?
    private let calendar: Calendar
    private let clear: () -> Void
    private let trailing: Trailing

    init(_ title: LocalizedStringKey, bar: HomeUsageTrend.Bar? = nil, calendar: Calendar = .current, clear: @escaping () -> Void = {}, @ViewBuilder trailing: () -> Trailing) {
        (self.title, self.bar, self.calendar, self.clear, self.trailing) = (Text(title), bar, calendar, clear, trailing())
    }

    /// For a room's name.
    init(verbatim title: String, @ViewBuilder trailing: () -> Trailing) {
        (self.title, bar, calendar, clear, self.trailing) = (Text(verbatim: title), nil, .current, {}, trailing())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    name
                    Spacer(minLength: 0)
                    day
                }
                VStack(alignment: .leading, spacing: 14) {
                    name
                    day
                }
            }
            Divider().overlay(Theme.rowDivider)
        }
    }

    private var name: some View { title.font(.headline).accessibilityAddTraits(.isHeader) }

    @ViewBuilder private var day: some View {
        if let bar {
            Button(action: clear) {
                HStack(spacing: 6) {
                    Text(HomeUsageText.picked(bar, calendar))
                    Image(systemName: "xmark").imageScale(.small).fontWeight(.semibold)
                }
                .font(.subheadline)
                .foregroundStyle(Theme.accent)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // As tall as a finger, without moving the title.
            .padding(.vertical, -11)
            .accessibilityLabel(Text(verbatim: HomeUsageText.picked(bar, calendar, isSpoken: true)))
            .accessibilityHint("Shows all days")
            .accessibilityAction(named: "Show All Days", clear)
        } else { trailing }
    }
}

extension HomeUsageCardTitle where Trailing == EmptyView {
    init(_ title: LocalizedStringKey, bar: HomeUsageTrend.Bar? = nil, calendar: Calendar = .current, clear: @escaping () -> Void = {}) {
        self.init(title, bar: bar, calendar: calendar, clear: clear) { EmptyView() }
    }
}

// MARK: Left On (E5)

private struct HomeUsageLeftOnCard: View {
    let list: HomeUsageLightList
    let report: HomeUsageReport
    let lights: HomeUsageLights
    let part: HomeUsagePart
    /// One room's lights, not every room.
    let isRoom: Bool
    /// The day or week that's picked.
    let bar: HomeUsageTrend.Bar?
    let clear: () -> Void
    let open: (HomeUsageLightPlace.Subject) -> Void

    private var range: HomeUsageRange { report.usage.range }
    private var calendar: Calendar { report.usage.calendar }

    var body: some View {
        #if DEBUG
        let _ = HomeUsageProfile.body("Left On")
        #endif
        VStack(alignment: .leading, spacing: 0) {
            HomeUsageCardTitle(part == .vacant ? "Left On" : "On", bar: bar, calendar: calendar, clear: clear)
            if list.rooms.isEmpty {
                Text(part == .vacant ? "Nothing left on." : "Nothing on.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if isRoom {
                let all = list.lights
                ForEach(all) { row($0, isFirst: $0.id == all.first?.id) }
            } else {
                ForEach(list.rooms) { room in
                    let isFirst = room.id == list.rooms.first?.id
                    if let only = room.only { row(only, name: room.room.name, isFirst: isFirst) } else {
                        HomeUsageLightRow(name: room.room.name, perDay: room.perDay, trend: room.trend, range: range, hours: room.hours, most: list.most, isFirst: isFirst, isRoom: true) { open(.room(room.room)) }
                    }
                }
            }
            if !list.rooms.isEmpty { HomeUsageHours(calendar: calendar) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
        #if DEBUG
        .homeUsageStep { step in
            guard !isRoom else { return }
            if case .lightRoom(true) = step, let first = list.rooms.first(where: { $0.only == nil }) { open(.room(first.room)) }
            if case .light = step, let first = list.lights.first { open(.light(first.device)) }
        }
        #endif
    }

    /// `name` is the room's, for its only light.
    private func row(_ light: HomeUsageLightList.Light, name: String? = nil, isFirst: Bool = false) -> some View {
        HomeUsageLightRow(name: name ?? light.device.name, kindName: lights == .all && report.hasBothLights ? light.device.kindName : nil, perDay: light.perDay, trend: light.trend, range: range, hours: light.hours,
                          most: list.most, isFirst: isFirst) { open(.light(light.device)) }
            // Touch and hold picks its kind (F42, A3).
            .modifier(LightKindMenu(device: light.device))
    }
}

/// A room or a light: its name and average day over its hours.
private struct HomeUsageLightRow: View {
    let name: String
    /// Main or Accent, where both are listed (F42, A5).
    var kindName: String?
    let perDay: Double
    let trend: Double?
    let range: HomeUsageRange
    let hours: [Double?]
    let most: Double
    var isFirst = false
    /// What its page is about, for VoiceOver.
    var isRoom = false
    let action: () -> Void

    var body: some View {
        HomeUsagePlaceRow(name: name, detail: kindName, value: HomeUsageText.amount(perDay, .lights), change: trend.map { HomeUsageText.change($0, .lights) },
                          spoken: HomeUsageText.spoken(perDay: perDay, trend: trend, range, .lights), isFirst: isFirst, actionName: isRoom ? "Open Room" : "Open Light", action: action) {
            HomeUsageStrip(kind: .lights, hours: hours, most: most)
        }
    }
}

/// A room or a light with its number over its hours, that opens a page of its own. The Air page's rooms
/// are the same row (F63, V7).
struct HomeUsagePlaceRow<Strip: View>: View {
    let name: String
    var detail: String?
    let value: String
    /// How its last 7 days compare.
    let change: String?
    /// The numbers for VoiceOver.
    let spoken: String
    var isFirst = false
    let actionName: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let strip: Strip

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst { Divider().overlay(Theme.rowDivider) }
            Button(action: action) {
                VStack(alignment: .leading, spacing: 6) {
                    let isLarge = typeSize.isAccessibilitySize
                    let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
                    HStack(spacing: 10) {
                        layout {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(name).font(.subheadline.weight(.medium))
                                if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: isLarge ? .leading : .trailing, spacing: 0) {
                                Text(value).font(.subheadline)
                                if let change { Text(change).font(.footnote).foregroundStyle(.secondary) }
                            }
                            .monospacedDigit()
                        }
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 12)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    strip
                }
                .padding(.vertical, 9)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(verbatim: [name, detail].compactMap(\.self).joined(separator: ", ")))
            .accessibilityValue(Text(verbatim: spoken))
            .accessibilityAction(.default, action)
            .accessibilityAction(named: Text(actionName), action)
        }
    }
}

// MARK: A room (E5a)

/// One room's own page: its lights' trend, and each light by hour.
struct HomeUsageLightRoomPage: View {
    let model: HomeUsageModel
    let room: HomeUsageRoom

    @State private var picked: Date?
    @State private var opened: HomeUsageLightPlace?

    init(model: HomeUsageModel, room: HomeUsageRoom, day: Date? = nil) {
        (self.model, self.room) = (model, room)
        _picked = State(initialValue: day)
    }

    var body: some View {
        let report: HomeUsageReport? = if case .report(let report) = model.answer { report } else { nil }
        let entries = report?.usage.entries(.lights).filter { $0.device.roomID == room.id } ?? []
        ScrollView {
            VStack(spacing: 14) {
                HomeUsageLightChoices(model: model, report: report, entries: entries)
                Group {
                    if let report { usage(report, entries) }
                }
                .modifier(HomeUsageBehind(isBehind: model.isBehind))
            }
            .frame(maxWidth: 700)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .modifier(OpensSuggestedRooms(source: model.source))
        .background(Theme.ground)
        .navigationTitle(room.name)
        .navigationSubtitle(HomeUsageKind.lights.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { HomeUsageLightDestination(model: model, place: $0) }
        .modifier(LoadsHomeUsage(model: model))
        .onChange(of: model.range) { picked = nil }
    }

    @ViewBuilder private func usage(_ report: HomeUsageReport, _ all: [HomeUsageEntry]) -> some View {
        // With one kind here there's nothing to pick, so it's all of them.
        let lights = Set(all.map(\.device.isSecondary)).count == 2 ? model.selection.lights : .all, entries = all.filter { lights.has($0.device) }
        let picks = model.selection.lightPart(report), part = entries.contains { $0.tally(picks) != nil } ? picks : .all
        let trend = HomeUsageTrend.make(entries, report.usage, changes: report.changes, firstDay: report.firstDay)
        let bar = trend.flatMap { trend in trend.bar(picked).map { trend.bars[$0] } }
        if let trend { HomeUsageTrendCard(trend: trend, range: report.usage.range, part: part, calendar: report.usage.calendar, picked: $picked) }
        HomeUsageLeftOnCard(list: HomeUsageLightList(report.usage, lights, part, room: room.id, days: bar?.days, firstDay: report.firstDay), report: report, lights: lights, part: part,
                            isRoom: true, bar: bar, clear: { picked = nil }) { opened = HomeUsageLightPlace(subject: $0, day: bar?.start) }
    }
}

// MARK: A light (E7)

/// One light's own page: its trend, its hours, and the automations that use it.
struct HomeUsageLightPage: View {
    let model: HomeUsageModel
    let device: HomeUsageDevice

    @State private var picked: Date?

    init(model: HomeUsageModel, device: HomeUsageDevice, day: Date? = nil) {
        (self.model, self.device) = (model, device)
        _picked = State(initialValue: day)
    }

    var body: some View {
        let report: HomeUsageReport? = if case .report(let report) = model.answer { report } else { nil }
        let entry = report?.usage.entries.first { $0.device.id == device.id }
        ScrollView {
            VStack(spacing: 14) {
                HomeUsageLightChoices(model: model, report: report, entries: entry.map { [$0] } ?? [])
                Group {
                    if let report, let entry, let trend = HomeUsageTrend.make([entry], report.usage, changes: report.changes, firstDay: report.firstDay) {
                        usage(report, entry, trend)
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
                HomeUsageLightAutomations(device: device, source: model.source)
            }
            .frame(maxWidth: 700)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .modifier(OpensSuggestedRooms(source: model.source))
        .background(Theme.ground)
        .navigationTitle(device.name)
        .navigationSubtitle(device.room)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(LoadsHomeUsage(model: model))
        .onChange(of: model.range) { picked = nil }
    }

    @ViewBuilder private func usage(_ report: HomeUsageReport, _ entry: HomeUsageEntry, _ trend: HomeUsageTrend) -> some View {
        let usage = report.usage, picks = model.selection.lightPart(report), part = entry.tally(picks) == nil ? .all : picks
        let bar = trend.bar(picked).map { trend.bars[$0] }, hours = usage.hours([entry], part, bar?.days ?? usage.shown)
        HomeUsageTrendCard(trend: trend, range: usage.range, part: part, calendar: usage.calendar, picked: $picked)
        VStack(alignment: .leading, spacing: 0) {
            HomeUsageCardTitle("By Hour", bar: bar, calendar: usage.calendar) { picked = nil }
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageStrip(kind: .lights, hours: hours, height: 22)
                HomeUsageHours(calendar: usage.calendar)
            }
            .padding(.top, 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("By Hour")
            .accessibilityValue(Text(verbatim: HomeUsageText.wholeRow(HomeUsage.squares(hours), .lights, usage.calendar, isOne: true)))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .groupCard()
    }
}

/// What its popover's Automations page lists, and Suggest Changes (P4, S1). It follows the room, so it's
/// apart from the numbers.
private struct HomeUsageLightAutomations: View {
    let device: HomeUsageDevice
    let source: RoomsScreen.Source?

    @Query private var allSaved: [RoomLights]
    @Environment(\.modelContext) private var context
    @Environment(\.openUsageAutomation) private var opener
    @State private var writes = RoomLightWrites()
    @State private var suggests = false

    private var room: DeviceRoomContext? {
        guard let store = source?.store(for: device.roomID), let room = store.room else { return nil }
        return DeviceRoomContext.make(room: room, existing: RoomLightsEditing.find(room.id, in: allSaved), store: store, writes: writes, context: context)
    }

    /// In its own room, as from its popover.
    private var openAutomation: OpenAutomation? {
        guard let opener, opener.canOpen(place(id: "", name: "")) else { return nil }
        return OpenAutomation { opener.open(place(id: $0.id, name: $0.name)) }
    }

    private func place(id: String, name: String) -> HomeUsageAutomation {
        HomeUsageAutomation(id: id, name: name, room: HomeUsageRoom(id: device.roomID, name: device.room), symbol: "", services: [])
    }

    var body: some View {
        if let room {
            let row = RoomArrangement.arrange(room.room, room.choices).lights.first { room.room.id + "/" + $0.id == device.id }
            let automations = row.map(room.automations) ?? [], request = room.suggestions(for: device.subject)
            VStack(alignment: .leading, spacing: 0) {
                HomeUsageCardTitle("Automations").padding(.bottom, 4)
                if automations.isEmpty {
                    Text("None use it.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    DeviceAutomationRows(automations: automations, closes: false)
                        .environment(\.deviceRoom, room)
                        .environment(\.openAutomation, openAutomation)
                }
                if let request {
                    Divider().overlay(Theme.rowDivider).padding(.top, 4)
                    Button { suggests = true } label: {
                        HStack(spacing: 10) {
                            IconSquare(systemImage: "sparkles", color: Theme.accent, tint: Theme.selection, active: true, size: 32)
                            Text("Suggest Changes")
                                .font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 44)
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $suggests) {
                        SuggestionPage(request: request, place: .popover) { suggests = false }
                            .fixedSize(horizontal: false, vertical: true)
                            .popoverContent(width: 380, padding: 24, fitsHeight: false)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .groupCard()
        }
    }
}
