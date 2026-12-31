import SwiftUI

// F3.38 - Room Template Editor (E1 to E4): the rules the rooms' suggestions start from, along the day. Nothing
// here writes to Apple Home (E12).

/// A room as the page lists it.
struct TemplateRoom: Identifiable, Equatable {
    var id: String
    var name: String
    var look: TemplateLook
    /// Its suggestions, the number on its card (F43).
    var count: Int
}

/// Templates… in Rooms' ••• menu: tabs on iPhone, the same list at the side on iPad.
struct TemplatesPage: View {
    let store: RoomTemplateStore
    /// Every room once, in Rooms' order.
    let rooms: [TemplateRoom]
    let hasThermostat: Bool
    let openRoom: (TemplateRoom) -> Void

    @State private var page: TemplatePage
    /// The + list or the value that's open.
    @State private var open: Opened?
    @State private var isResetting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Opened: Hashable {
        case add(TemplatePart)
        case value(TemplateRule, TemplateValue)
    }

    init(store: RoomTemplateStore, rooms: [TemplateRoom], hasThermostat: Bool, page: TemplatePage = .home, open: Opened? = nil, openRoom: @escaping (TemplateRoom) -> Void) {
        (self.store, self.rooms, self.hasThermostat, self.openRoom) = (store, rooms, hasThermostat, openRoom)
        _page = State(initialValue: page)
        _open = State(initialValue: open)
    }

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .regular, !typeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        sideList
                        content
                    }
                } else {
                    content.safeAreaInset(edge: .top, spacing: 0) { tabs }
                }
            }
            .background(Theme.ground)
            .navigationTitle("Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Reset This Template…", systemImage: "arrow.counterclockwise") { isResetting = true }
                            .disabled(!store.now.isEdited(page))
                    } label: {
                        Label("More", systemImage: "ellipsis")
                    }
                    .confirmationDialog("Reset \(page.name)?", isPresented: $isResetting, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) { withAnimation(.snappy) { store.reset(page) } }
                    } message: {
                        Text("Its rules and values go back to the ones the app came with. The automations you have stay as they are.")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationSizing(.page)
    }

    // MARK: Which template

    private var shown: Binding<TemplatePage> {
        Binding { page } set: { new in
            open = nil
            page = new
        }
    }

    @ViewBuilder private var tabs: some View {
        Group {
            // A segment's text can't grow or wrap.
            if typeSize > .xxLarge {
                Picker("Template", selection: shown) { ForEach(TemplatePage.allCases) { Text($0.name).tag($0) } }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Picker("Template", selection: shown) { ForEach(TemplatePage.allCases) { Text($0.shortName).tag($0) } }
                    .pickerStyle(.segmented)
            }
        }
        .labelsHidden()
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.ground)
    }

    private var sideList: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(TemplatePage.allCases) { one in
                    Button { shown.wrappedValue = one } label: {
                        Text(one.name)
                            .font(.body.weight(one == page ? .semibold : .regular))
                            .foregroundStyle(one == page ? Theme.accent : .primary)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .padding(.horizontal, 14)
                            .background(one == page ? Theme.selection : .clear, in: .rect(cornerRadius: 12, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(one == page ? .isSelected : [])
                }
            }
            .padding(12)
        }
        .frame(width: 230)
    }

    // MARK: The day

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TemplateDayLine {
                    ForEach(page.parts, id: \.self) { part in
                        TemplatePartCard(store: store, page: page, part: part, rooms: rooms, open: $open)
                            .modifier(TemplateStop())
                    }
                }
                if page == .home {
                    if hasThermostat {
                        HStack(alignment: .top, spacing: 10) {
                            IconSquare(systemImage: "thermometer.medium", color: Theme.orange, tint: Theme.orangeTint, active: true, size: 32)
                            Text("Adaptive Temperature in the Home app sets the thermostat for home, night and away. Nothing here changes it.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .groupCard()
                    }
                } else { roomsCard }
            }
            .padding(16)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        // From its top again for each.
        .id(page)
    }

    @ViewBuilder private var roomsCard: some View {
        let its = rooms.filter { $0.look.page == page }
        if !its.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Rooms")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                ForEach(its) { room in
                    Rectangle().fill(Theme.rowDivider).frame(height: 0.5)
                    Button { openRoom(room) } label: { TemplateRoomRow(room: room) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the room")
                }
            }
            .groupCard()
        }
    }
}

private struct TemplateRoomRow: View {
    let room: TemplateRoom

    var body: some View {
        HStack(spacing: 8) {
            Text(room.name).frame(maxWidth: .infinity, alignment: .leading)
            if room.count > 0 {
                Text("\(room.count) to review")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.ai)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Theme.aiTint, in: .capsule)
            } else if room.look.matches {
                Text("Matches").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

// MARK: - The line

/// The cards on a line with the room timeline's colors. None at the accessibility sizes, as there.
private struct TemplateDayLine<Cards: View>: View {
    @ViewBuilder let cards: Cards
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { cards }
            .padding(.leading, typeSize.isAccessibilitySize ? 0 : 26)
            .background(alignment: .topLeading) {
                if !typeSize.isAccessibilitySize {
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.light, Theme.daylight, Theme.media], startPoint: .top, endPoint: .bottom))
                        .frame(width: 3)
                        .padding(.vertical, 12)
                        .offset(x: 7)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct TemplateStop: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.overlay(alignment: .topLeading) {
            if !typeSize.isAccessibilitySize {
                Circle()
                    .fill(Theme.surface)
                    .strokeBorder(Theme.accent, lineWidth: 3)
                    .frame(width: 13, height: 13)
                    .offset(x: -24, y: 18)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - A part of the day

private struct TemplatePartCard: View {
    let store: RoomTemplateStore
    let page: TemplatePage
    let part: TemplatePart
    let rooms: [TemplateRoom]
    @Binding var open: TemplatesPage.Opened?

    /// What the home has nothing of has no row.
    private func isInHome(_ rule: TemplateRule) -> Bool { rule.device.map { device in rooms.contains { $0.look.devices.contains(device) } } ?? true }

    private var all: [TemplateRule] { (page.rules(in: part) + page.types(in: part)).filter(isInHome) }

    var body: some View {
        let shown = all.filter { store.now.has(page, $0) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(part.name).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if let hours = page.hours(part) { Text(hours).font(.footnote).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !page.rules(in: part).isEmpty || !page.types(in: part).isEmpty { add }
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .frame(minHeight: 48)
            if let note = page.note(part) {
                plain(note)
            } else if shown.isEmpty {
                plain(String(localized: "Nothing here yet."))
            }
            ForEach(shown) { rule in
                Rectangle().fill(Theme.rowDivider).frame(height: 0.5)
                TemplateRuleRow(store: store, page: page, part: part, rule: rule, open: $open)
            }
        }
        .groupCard()
    }

    private func plain(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
    }

    private var add: some View {
        TemplateCircleButton(systemImage: "plus", color: Theme.accent, tint: Theme.selection, label: Text("Add to \(part.name)")) { open = .add(part) }
            .popover(isPresented: $open.shows(.add(part))) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Add to \(part.name)").font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
                    let left = all.filter { !store.now.has(page, $0) }
                    if left.isEmpty {
                        Text("Everything your home has is here.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(left) { rule in
                        Rectangle().fill(Theme.rowDivider).frame(height: 0.5)
                        Button {
                            open = nil
                            withAnimation(.snappy) { store.set(page, rule, isOn: true) }
                        } label: {
                            HStack(spacing: 10) {
                                TemplateIcon(rule: rule)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(rule.name)
                                    Text(roomsText(rule)).font(.footnote).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "plus").font(.footnote.weight(.bold)).foregroundStyle(Theme.accent).accessibilityHidden(true)
                            }
                            .font(.subheadline)
                            .padding(.vertical, 6)
                            .frame(minHeight: 48)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Add \(rule.name), \(roomsText(rule))"))
                        .accessibilityAddTraits(.isButton)
                    }
                }
                .popoverContent()
            }
    }

    /// How many of the template's rooms have one.
    private func roomsText(_ rule: TemplateRule) -> String {
        let count = rooms.count { room in (page == .home || room.look.page == page) && rule.device.map(room.look.devices.contains) != false }
        return count == 0 ? String(localized: "No rooms") : count == 1 ? String(localized: "1 room") : String(localized: "\(count) rooms")
    }
}

// MARK: - A rule

private struct TemplateRuleRow: View {
    let store: RoomTemplateStore
    let page: TemplatePage
    let part: TemplatePart
    let rule: TemplateRule
    @Binding var open: TemplatesPage.Opened?

    @ScaledMetric private var iconSide = 32.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TemplateIcon(rule: rule)
                Text(rule.name).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                TemplateCircleButton(systemImage: "minus", color: .secondary, tint: Theme.field, label: Text("Remove \(rule.name) from \(part.name)")) {
                    open = nil
                    withAnimation(.snappy) { store.set(page, rule, isOn: false) }
                }
            }
            let values = rule.values(on: page)
            if !values.isEmpty {
                RoomFlowLayout(spacing: 6, lineSpacing: 0) { ForEach(values, id: \.self) { chip($0) } }
                    .padding(.leading, iconSide + 10)
                    .padding(.trailing, 9)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
    }

    private func chip(_ value: TemplateValue) -> some View {
        let isChanged = store.now.edited(page, rule, value) != nil, text = rule.text(value, store.now.value(page, rule, value))
        return Button { open = .value(rule, value) } label: {
            HStack(spacing: 6) {
                Text(text)
                if isChanged { Circle().frame(width: 7, height: 7) }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.selection, in: .rect(cornerRadius: 9, style: .continuous))
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(rule.name), \(value.name)"))
        .accessibilityValue(isChanged ? Text("\(text), changed") : Text(text))
        .popover(isPresented: $open.shows(.value(rule, value))) {
            TemplateValuePopover(store: store, page: page, rule: rule, value: value) { open = nil }
        }
    }
}

private extension Binding where Value == TemplatesPage.Opened? {
    func shows(_ one: TemplatesPage.Opened) -> Binding<Bool> {
        Binding<Bool> { wrappedValue == one } set: { if !$0, wrappedValue == one { wrappedValue = nil } }
    }
}

/// A − or a +: 26 points in a target of 44.
private struct TemplateCircleButton: View {
    let systemImage: String
    let color: Color
    let tint: Color
    let label: Text
    let action: () -> Void

    @ScaledMetric private var side = 26.0

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: side * 0.46, weight: .bold))
                .foregroundStyle(color)
                .frame(width: side, height: side)
                .background(tint, in: .circle)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct TemplateIcon: View {
    let rule: TemplateRule

    var body: some View {
        let (symbol, color, tint) = look
        IconSquare(systemImage: symbol, color: color, tint: tint, active: true, size: 32)
    }

    private var look: (String, Color, Color) {
        switch rule {
        case .mainLights, .lightsSunset: ("lightbulb.fill", Theme.levelInk, Theme.lightTint)
        case .accentLights: ("lightbulb.2.fill", Theme.levelInk, Theme.lightTint)
        case .lightsOff: ("lightbulb.slash.fill", Theme.levelInk, Theme.lightTint)
        case .plugsOn, .plugsOff, .plugsSunset: ("powerplug.fill", Theme.levelInk, Theme.lightTint)
        case .fansOn, .fansOff: ("fan.fill", Theme.airInk, Theme.airTint)
        case .purifiers, .purifiersAuto: ("air.purifier.fill", Theme.airInk, Theme.airTint)
        case .nightHumidifier, .humidifiersOn, .humidifiersOff: ("humidifier.fill", Theme.waterInk, Theme.waterTint)
        case .dusk: ("sunset.fill", Theme.indigo, Theme.indigoTint)
        case .shades: ("blinds.horizontal.closed", Theme.indigo, Theme.indigoTint)
        case .lightsBedtime: ("moon.fill", Theme.indigo, Theme.indigoTint)
        case .door, .vacantDoor: ("door.left.hand.closed", Theme.accent, Theme.selection)
        case .mainEnd, .dayStart: ("clock", Theme.accent, Theme.selection)
        case .motionOnly: ("figure.walk.motion", Theme.accent, Theme.selection)
        case .lockLeaving, .lockNight: ("lock.fill", Theme.lockInk, Theme.lockFill)
        case .garageLeaving, .garageNight: ("door.garage.closed", Theme.lockInk, Theme.lockFill)
        }
    }
}

// MARK: - A value

/// A slider with its value, or a list, and back to the default. Kept as it's changed.
private struct TemplateValuePopover: View {
    let store: RoomTemplateStore
    let page: TemplatePage
    let rule: TemplateRule
    let value: TemplateValue
    let close: () -> Void

    /// While the slider moves; kept once it rests.
    @State private var dragged: Int?

    private var usual: Int { rule.usual(value, on: page) }
    private var now: Int { dragged ?? store.now.value(page, rule, value) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(rule.name), \(value.name)").font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
            if let range = value.range { slider(range) } else { list }
            Rectangle().fill(Theme.rowDivider).frame(height: 0.5)
            Button("Reset to \(rule.option(value, usual))") {
                dragged = nil
                store.set(page, rule, value, to: nil)
            }
            .font(.subheadline)
            .foregroundStyle(now == usual ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Theme.accent))
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .disabled(now == usual)
        }
        .popoverContent()
    }

    @ViewBuilder private func slider(_ range: ClosedRange<Int>) -> some View {
        Text(rule.text(value, now)).font(.title2.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
        // Usual Level is no place on it: from what a light gets that no scene sets.
        Slider(value: Binding { Double(now == 0 ? BedroomTemplate.mainLevel : now) } set: { dragged = Int($0.rounded()) },
               in: Double(range.lowerBound)...Double(range.upperBound), step: Double(value.step)) {
            Text(value.name)
        }
        .tint(Theme.accent)
        .accessibilityValue(rule.text(value, now))
        .padding(.vertical, 8)
        .task(id: dragged) {
            guard dragged != nil, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            keep()
        }
        .onDisappear(perform: keep)
        if value == .level, page == .common {
            Text("Usual Level is what your other scenes set the light to, or \(BedroomTemplate.mainLevel)%.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.bottom, 10)
        }
    }

    private func keep() {
        guard let new = dragged else { return }
        store.set(page, rule, value, to: new)
        dragged = nil
    }

    private var list: some View {
        ForEach(value.options, id: \.self) { option in
            Rectangle().fill(Theme.rowDivider).frame(height: 0.5)
            Button {
                store.set(page, rule, value, to: option)
                close()
            } label: {
                HStack {
                    Text(rule.option(value, option)).frame(maxWidth: .infinity, alignment: .leading)
                    if option == now { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent).accessibilityHidden(true) }
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(option == now ? .isSelected : [])
        }
    }
}
