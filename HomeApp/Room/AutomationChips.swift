import SwiftUI

// The draft card's chips (12, A5): each part of When, Only If and Do is a chip that opens a
// popover to change it, as Budget's chips do. Gray words between chips read the step as a
// sentence. A chip the checks flag (a wait HomeKit can't do, a device not responding) is amber.

/// A chip with its popover; on iPhone too.
struct DraftChip<Popover: View>: View {
    let label: Text
    var systemImage: String?
    var iconColor: Color = .secondary
    var flagged = false
    /// Debug screenshots only: opens the popover once the chip shows.
    var opensOnAppear = false
    @ViewBuilder let popover: () -> Popover

    @State private var shown = false

    var body: some View {
        Button { shown = true } label: {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(flagged ? Theme.warning : iconColor)
                        .accessibilityHidden(true)
                }
                label
                    .foregroundStyle(flagged ? Theme.warning : .primary)
            }
            .font(.subheadline)
            .padding(.horizontal, 11)
            .frame(minHeight: 34)
            .background(flagged ? Theme.warningBackground : Theme.field, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.cardEdge, lineWidth: 0.5) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens it to change")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 12) {
                popover()
            }
            .popoverContent()
        }
        .task {
            guard opensOnAppear else { return }
            try? await Task.sleep(for: .milliseconds(600))
            shown = true
        }
    }
}

/// Gray words between chips.
private struct Joiner: View {
    let text: Text

    var body: some View {
        text.font(.subheadline).foregroundStyle(.secondary)
            .frame(minHeight: 34)
    }
}

// MARK: When

struct WhenChips: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    /// What starts it, for a start this room can't read.
    var startName: String?

    var body: some View {
        RoomFlowLayout(spacing: 6, lineSpacing: 6) {
            if case .unknown(let text) = draft.start {
                DraftChip(label: Text(startName ?? text), systemImage: "questionmark.circle", flagged: true) {
                    WhenSourceEditor(draft: $draft, vocabulary: vocabulary)
                }
            } else {
                // The device (or the clock, or the sun), then its state: each its own chip.
                let source = AutomationLabels.whenSource(draft.start, vocabulary)
                DraftChip(label: Text(source.0), systemImage: source.1) {
                    WhenSourceEditor(draft: $draft, vocabulary: vocabulary)
                }
                if case .power = draft.start {
                    // Read, not set here (F3b, R17): its state is plain, and only the source can change.
                    Joiner(text: Text(AutomationLabels.whenState(draft.start, vocabulary)))
                } else {
                    DraftChip(label: Text(AutomationLabels.whenState(draft.start, vocabulary)), systemImage: nil) {
                        WhenStateEditor(draft: $draft, vocabulary: vocabulary)
                    }
                }
                if case .presence(let id, let detected, let wait?) = draft.start {
                    DraftChip(label: Text("For \(wait) min"), systemImage: "hourglass", flagged: true) {
                        Text("Wait").font(.headline)
                        Button("Remove the Wait", systemImage: "hourglass", role: .destructive) {
                            draft.start = .presence(sensorID: id, detected: detected)
                        }
                    }
                }
            }
        }
    }
}

/// + Add on When, while a blank draft has nothing starting it (30, A5): the same sources as the
/// left chip's popover, as Only If's and Do's + Add list theirs.
struct AddStartMenu: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    /// Named, on one whose start this app can't see (F3g, N6).
    var isChoosing = false

    var body: some View {
        Menu {
            ForEach(WhenOptions.sources(vocabulary, isTimer: draft.isTimer), id: \.self) { source in
                let label = AutomationLabels.sourceName(source, vocabulary)
                Button(label.0, systemImage: label.1) {
                    draft.begin(with: WhenOptions.start(for: source, from: draft.start, vocabulary: vocabulary))
                }
            }
        } label: {
            if isChoosing { Label("Choose a Start", systemImage: "bolt").frame(minHeight: 44).contentShape(.rect) } else { SquircleLabel(systemImage: "plus") }
        }
        .accessibilityLabel(isChoosing ? Text("Choose a Start") : Text("Add Start"))
    }
}

/// The left chip's popover: the room's sensors and buttons, then Time and Sunrise or Sunset.
private struct WhenSourceEditor: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Text("When").font(.headline)
        let current = WhenOptions.source(of: draft.start)
        ForEach(WhenOptions.sources(vocabulary, isTimer: draft.isTimer), id: \.self) { source in
            let label = AutomationLabels.sourceName(source, vocabulary)
            Button {
                draft.begin(with: WhenOptions.start(for: source, from: draft.start, vocabulary: vocabulary))
                dismiss()
            } label: {
                HStack {
                    Label(label.0, systemImage: label.1)
                    Spacer(minLength: 12)
                    if source == current {
                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                    }
                }
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(source == current ? .isSelected : [])
        }
    }
}

/// The right chip's popover: only the states the chosen device has, or the time or sun controls.
private struct WhenStateEditor: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Text(AutomationLabels.whenSource(draft.start, vocabulary).0).font(.headline)
        switch draft.start {
        case .presence, .button:
            ForEach(Array(WhenOptions.states(of: draft.start, vocabulary: vocabulary).enumerated()), id: \.offset) { _, state in
                Button {
                    draft.start = keepingWait(state)
                    dismiss()
                } label: {
                    HStack {
                        Text(AutomationLabels.whenState(state, vocabulary))
                        Spacer(minLength: 12)
                        if sameState(state) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        case .reading(let id, let above, let value) where vocabulary.sensor(id)?.kind == .airQuality:
            // Air quality's levels as a list, like a sensor's states (17).
            ForEach(Array(AirQualityLevels.states.enumerated()), id: \.offset) { _, state in
                Button {
                    draft.start = .reading(sensorID: id, above: state.above, value: state.value)
                    dismiss()
                } label: {
                    HStack {
                        Text(AirQualityLevels.label(above: state.above, value: state.value))
                        Spacer(minLength: 12)
                        if state.above == above, state.value == value {
                            Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                        }
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.above == above && state.value == value ? .isSelected : [])
            }
        case .reading(let id, let above, let value):
            let kind = vocabulary.sensor(id)?.kind
            Picker("Direction", selection: Binding(get: { above }, set: { draft.start = .reading(sensorID: id, above: $0, value: value) })) {
                Text("Rises Above").tag(true)
                Text("Falls Below").tag(false)
            }
            .pickerStyle(.segmented)
            Stepper(value: Binding(get: { value }, set: { draft.start = .reading(sensorID: id, above: above, value: $0) }),
                    in: 0...10_000, step: kind == .lightLevel ? 5 : 1) {
                Text(AutomationLabels.reading(value, kind))
            }
        case .time(let time):
            DatePicker("Time", selection: Binding(get: { time.date }, set: { draft.start = .time(TimeOfDay(date: $0)) }),
                       displayedComponents: .hourAndMinute)
        case .sun(let sun, let offset):
            Picker("Event", selection: Binding(get: { sun }, set: { draft.start = .sun($0, offsetMinutes: offset) })) {
                Text("Sunrise").tag(AutomationDraft.Sun.sunrise)
                Text("Sunset").tag(AutomationDraft.Sun.sunset)
            }
            .pickerStyle(.segmented)
            Stepper(value: Binding(get: { offset }, set: { draft.start = .sun(sun, offsetMinutes: $0) }),
                    in: -AutomationChecks.sunOffsetLimit...AutomationChecks.sunOffsetLimit, step: 15) {
                Text(AutomationLabels.sun(sun, offset: offset))
            }
        case .power, .lastPersonLeaves, .unknown:
            EmptyView()
        }
    }

    private func keepingWait(_ state: AutomationDraft.Start) -> AutomationDraft.Start {
        if case .presence(let id, let detected, _) = state, case .presence(_, _, let wait) = draft.start {
            return .presence(sensorID: id, detected: detected, waitMinutes: wait)
        }
        return state
    }

    private func sameState(_ state: AutomationDraft.Start) -> Bool {
        switch (state, draft.start) {
        case (.presence(_, let a, _), .presence(_, let b, _)): a == b
        case (.button(_, let a), .button(_, let b)): a == b
        default: false
        }
    }
}

// MARK: Only If

struct ConditionChips: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    /// The chips as they were when the hours were opened. A time picked on the way to another can be past a
    /// break, and the chip its popover is on stays until that's closed.
    @State private var held: OnlyIf?

    private enum Chip: Hashable { case stretch(Int), condition(Int) }

    var body: some View {
        let shown = held.flatMap { $0.fits(draft.conditions) ? $0 : nil } ?? OnlyIf(draft.conditions)
        if draft.conditions.isEmpty {
            Text("Any Time")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            RoomFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(shown.stretches.indices.map(Chip.stretch) + shown.others.map(Chip.condition), id: \.self) { chip in
                    switch chip {
                    case .stretch(let index):
                        hoursChip(shown.hours(index, in: draft.conditions), shown) {
                            StretchEditor(draft: $draft, shown: shown, index: index)
                        }
                    case .condition(let index):
                        conditionChip(index, shown)
                    }
                }
            }
        }
    }

    /// A time it runs, read out as from one time to the other.
    private func hoursChip(_ hours: SuggestionHours, _ shown: OnlyIf, @ViewBuilder editor: @escaping () -> some View) -> some View {
        let (label, image) = AutomationLabels.condition(.between(hours.from, hours.to), vocabulary)
        return DraftChip(label: Text(label).accessibilityLabel(Text(verbatim: SuggestionText.hours(hours))), systemImage: image) {
            editor()
                .onAppear { held = shown }
                .onDisappear { held = nil }
        }
    }

    @ViewBuilder private func conditionChip(_ index: Int, _ shown: OnlyIf) -> some View {
        switch draft.conditions.indices.contains(index) ? draft.conditions[index] : nil {
        case nil:
            EmptyView()
        case .between(let from, let to)?:
            hoursChip(SuggestionHours(from: from, to: to), shown) { VStack(alignment: .leading, spacing: 12) { ConditionEditor(draft: $draft, index: index, vocabulary: vocabulary) } }
        case .reading(let id, let above, let value, let orEqual)?:
            // A sensor's condition: the sensor, then its state, as in When.
            let sensor = vocabulary.sensor(id)
            HStack(spacing: 6) {
                DraftChip(label: Text(sensor?.name ?? String(localized: "Sensor")),
                          systemImage: sensor.map { AutomationLabels.symbol($0.kind) } ?? "sensor") {
                    ConditionSensorPicker(draft: $draft, index: index, vocabulary: vocabulary)
                }
                DraftChip(label: Text(AutomationLabels.readingState(above: above, value: value, orEqual: orEqual, sensor?.kind)), systemImage: nil) {
                    ConditionEditor(draft: $draft, index: index, vocabulary: vocabulary)
                }
            }
            .fixedSize()
        case let condition?:
            let (label, image) = AutomationLabels.condition(condition, vocabulary)
            DraftChip(label: Text(label), systemImage: image) {
                ConditionEditor(draft: $draft, index: index, vocabulary: vocabulary)
            }
        }
    }
}

/// One stretch of hours that a break divides (F3.18, V3). The day's own start and end change here; the break's
/// edges only on the timeline.
private struct StretchEditor: View {
    @Binding var draft: AutomationDraft
    let shown: OnlyIf
    let index: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hours = shown.hours(index, in: draft.conditions)
        VStack(alignment: .leading, spacing: 12) {
            Text("Only If").font(.headline)
            time("From", hours.from, changes: shown.changesStart(index, in: draft.conditions)) { OnlyIf.setting(from: $0, in: $1) }
            time("To", hours.to, changes: shown.changesEnd(index, in: draft.conditions)) { OnlyIf.setting(to: $0, in: $1) }
            Text("There’s a break in the day. Change it on the room’s timeline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Each says what it takes away.
            ForEach(shown.removals(index, in: draft.conditions), id: \.self) { removal in
                Button(removal.text, systemImage: "minus.circle", role: .destructive) {
                    dismiss()
                    draft.conditions = removal.applied(to: draft.conditions)
                }
            }
        }
    }

    @ViewBuilder private func time(_ title: LocalizedStringKey, _ time: TimeOfDay, changes: Bool,
                                   set: @escaping (TimeOfDay, [AutomationDraft.Condition]) -> [AutomationDraft.Condition]) -> some View {
        if changes {
            DatePicker(title, selection: Binding(get: { time.date }, set: { draft.conditions = set(TimeOfDay(date: $0), draft.conditions) }),
                       displayedComponents: .hourAndMinute)
        } else {
            LabeledContent(title) { Text(time.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary) }
        }
    }
}

private struct ConditionEditor: View {
    @Binding var draft: AutomationDraft
    let index: Int
    let vocabulary: AutomationVocabulary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if draft.conditions.indices.contains(index) {
            Text("Only If").font(.headline)
            switch draft.conditions[index] {
            case .between(let from, let to):
                DatePicker("From", selection: Binding(get: { from.date }, set: { set(.between(TimeOfDay(date: $0), to)) }),
                           displayedComponents: .hourAndMinute)
                DatePicker("To", selection: Binding(get: { to.date }, set: { set(.between(from, TimeOfDay(date: $0))) }),
                           displayedComponents: .hourAndMinute)
            case .dark(let dark):
                Picker("When", selection: Binding(get: { dark }, set: { set(.dark($0)) })) {
                    Text("Dark").tag(true)
                    Text("Daylight").tag(false)
                }
                .pickerStyle(.segmented)
            case .anyoneHome(let home):
                Picker("Who", selection: Binding(get: { home }, set: { set(.anyoneHome($0)) })) {
                    Text("Someone Home").tag(true)
                    Text("No One Home").tag(false)
                }
                .pickerStyle(.segmented)
            case .reading(let id, let above, let value, let orEqual):
                let kind = vocabulary.sensor(id)?.kind
                Picker("Direction", selection: Binding(get: { above }, set: { set(.reading(sensorID: id, above: $0, value: value, orEqual: orEqual)) })) {
                    // "At or below" stays that, whichever way it's turned (F3c, N10).
                    Text(orEqual ? "At or Above" : "Above").tag(true)
                    Text(orEqual ? "At or Below" : "Below").tag(false)
                }
                .pickerStyle(.segmented)
                Stepper(value: Binding(get: { value }, set: { set(.reading(sensorID: id, above: above, value: $0, orEqual: orEqual)) }),
                        in: 0...10_000, step: kind == .lightLevel ? 5 : 1) {
                    Text(AutomationLabels.reading(value, kind))
                }
            case .days(let days):
                DayPicker(days: Binding(get: { days }, set: { set(.days($0)) }))
            case .contact(let id, let open):
                if vocabulary.contacts.count > 1 {
                    Picker("Sensor", selection: Binding(get: { id }, set: { set(.contact(sensorID: $0, open: open)) })) {
                        ForEach(vocabulary.contacts) { Text($0.name).tag($0.id) }
                    }
                }
                Picker("State", selection: Binding(get: { open }, set: { set(.contact(sensorID: id, open: $0)) })) {
                    Text("Open").tag(true)
                    Text("Closed").tag(false)
                }
                .pickerStyle(.segmented)
            case .television(let id, let on):
                if vocabulary.televisions.count > 1 {
                    Picker("TV", selection: Binding(get: { id }, set: { set(.television(id: $0, on: on)) })) {
                        ForEach(vocabulary.televisions) { Text($0.name).tag($0.id) }
                    }
                }
                Picker("State", selection: Binding(get: { on }, set: { set(.television(id: id, on: $0)) })) {
                    Text("On").tag(true)
                    Text("Off").tag(false)
                }
                .pickerStyle(.segmented)
                Text("Checked only when this starts. Turning the TV on or off later changes nothing.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .someoneHere(let id):
                let sensors = vocabulary.presence.filter { $0.kind == .occupancy }
                if sensors.count > 1 {
                    Picker("Sensor", selection: Binding(get: { id }, set: { set(.someoneHere(sensorID: $0)) })) {
                        ForEach(sensors) { Text($0.name).tag($0.id) }
                    }
                }
                Text("Only while the occupancy sensor detects someone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .vacant(let id):
                let sensors = vocabulary.presence.filter { $0.kind == .occupancy }
                if sensors.count > 1 {
                    Picker("Sensor", selection: Binding(get: { id }, set: { set(.vacant(sensorID: $0)) })) {
                        ForEach(sensors) { Text($0.name).tag($0.id) }
                    }
                }
                Text("Only while the occupancy sensor detects no one. Someone lying still can look the same.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .noMotion(let id):
                let sensors = vocabulary.presence.filter { $0.kind == .motion }
                if sensors.count > 1 {
                    Picker("Sensor", selection: Binding(get: { id }, set: { set(.noMotion(sensorID: $0)) })) {
                        ForEach(sensors) { Text($0.name).tag($0.id) }
                    }
                }
                Text("Only while the motion sensor detects nothing. Someone sitting still can look the same.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .outside:
                Text("A break in the day. Change it on the room’s timeline.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .setInHome:
                Text("Set in the Home app. It's kept as it is when you save.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                dismiss()
                draft.conditions.remove(at: index)
            }
        }
    }

    private func set(_ condition: AutomationDraft.Condition) {
        guard draft.conditions.indices.contains(index) else { return }
        draft.conditions[index] = condition
    }
}

/// Seven toggles, Sunday first as `Calendar` counts; filled when on.
private struct DayPicker: View {
    @Binding var days: Set<Int>

    var body: some View {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        HStack(spacing: 4) {
            ForEach(1...7, id: \.self) { day in
                let on = days.contains(day)
                Button {
                    if on { days.remove(day) } else { days.insert(day) }
                } label: {
                    Text(symbols[day - 1])
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(on ? Color.white : Theme.accent)
                        .background(on ? Theme.accent : Theme.field, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(Calendar.current.weekdaySymbols[day - 1]))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

struct AddConditionMenu: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary

    var body: some View {
        let kinds = Set(draft.conditions.map(\.kind))
        let choices: [(LocalizedStringKey, String, AutomationDraft.Condition)] = [
            ("Time Window", "clock", .between(TimeOfDay(hour: 21, minute: 0), TimeOfDay(hour: 6, minute: 0))),
            ("Dark or Daylight", "moon", .dark(true)),
            ("Someone Home", "house", .anyoneHome(true)),
            ("Days", "calendar", .days(Set(2...6))),
        ] + (vocabulary.readings.first.map { [("A Reading", AutomationLabels.symbol($0.kind),
                                                .reading(sensorID: $0.id, above: false, value: AutomationOptions.defaultValue($0.kind)))] } ?? [])
            + (vocabulary.presence.first { $0.kind == .occupancy }.map { [("Occupied", "figure.walk", .someoneHere(sensorID: $0.id)), ("Vacant", "figure.walk.departure", .vacant(sensorID: $0.id))] } ?? [])
            + (vocabulary.presence.first { $0.kind == .motion }.map { [("No Motion", "figure.stand", .noMotion(sensorID: $0.id))] } ?? [])
            + (vocabulary.contacts.first.map { [("Door or Window", "door.left.hand.open", .contact(sensorID: $0.id, open: true))] } ?? [])
            + (vocabulary.televisions.first.map { [("TV", "tv", .television(id: $0.id, on: false))] } ?? [])
        // Not one that what's there rules out: the room can't be occupied and vacant (F3.36, V3).
        let open = choices.filter { choice in
            !kinds.contains(choice.2.kind) && !draft.conditions.contains { $0.isOpposite(of: choice.2) }
        }
        Menu {
            ForEach(Array(open.enumerated()), id: \.offset) { _, choice in
                Button(choice.0, systemImage: choice.1) { draft.conditions.append(choice.2) }
            }
        } label: {
            SquircleLabel(systemImage: "plus")
        }
        .accessibilityLabel(Text("Add Condition"))
        .disabled(open.isEmpty || draft.isTimer)
    }
}

/// A sensor condition's left chip: the room's readings; a sensor of another kind starts at its
/// own default value.
private struct ConditionSensorPicker: View {
    @Binding var draft: AutomationDraft
    let index: Int
    let vocabulary: AutomationVocabulary
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if draft.conditions.indices.contains(index), case .reading(let current, let above, let value, let orEqual) = draft.conditions[index] {
            Text("Only If").font(.headline)
            ForEach(vocabulary.readings) { sensor in
                Button {
                    let keeps = sensor.kind == vocabulary.sensor(current)?.kind
                    draft.conditions[index] = .reading(sensorID: sensor.id, above: above,
                                                       value: keeps ? value : AutomationOptions.defaultValue(sensor.kind), orEqual: orEqual)
                    dismiss()
                } label: {
                    HStack {
                        Label(sensor.name, systemImage: AutomationLabels.symbol(sensor.kind))
                        Spacer(minLength: 12)
                        if sensor.id == current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Button("Remove", systemImage: "minus.circle", role: .destructive) {
                dismiss()
                draft.conditions.remove(at: index)
            }
        }
    }
}

// MARK: Do

struct StepChips: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary

    var body: some View {
        RoomFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(Array(draft.steps.enumerated()), id: \.element.id) { index, step in
                let target = vocabulary.target(step.channelID)
                // The device, then what it's set to, as in When; kept together on one line.
                // Both open the accessory's popover, the room view's layout with the step's values (12d).
                HStack(spacing: 6) {
                    DraftChip(label: Text(target?.name ?? String(localized: "Device")),
                              systemImage: target.map { AutomationLabels.symbol($0) } ?? "questionmark.circle",
                              iconColor: target.map { AutomationLabels.color($0.styled) } ?? .secondary,
                              flagged: target?.reachable == false) {
                        StepPopover(draft: $draft, index: index, vocabulary: vocabulary)
                    }
                    DraftChip(label: Text(AutomationLabels.step(step, kind: target?.kind)), systemImage: nil,
                              opensOnAppear: index == 0 && Self.opensFirstStep) {
                        StepPopover(draft: $draft, index: index, vocabulary: vocabulary)
                    }
                }
                .fixedSize()
                // A scene this app doesn't own is shown, not changed (M1).
                .disabled(draft.lockedScene != nil)
            }
            if let minutes = draft.turnOffAfterMinutes {
                DraftChip(label: Text("Turn Off After \(minutes) min"), systemImage: "timer") {
                    Text("Turn Off After").font(.headline)
                    Stepper(value: Binding(get: { minutes }, set: { draft.turnOffAfterMinutes = $0 }), in: AutomationChecks.turnOffAfterRange, step: 5) {
                        Text("\(minutes) min")
                    }
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { draft.turnOffAfterMinutes = nil }
                }
            }
        }
    }

    /// `-sampleStepPopover` with `-sampleHome -sampleDraft`: the first step's popover, for screenshots.
    private static var opensFirstStep: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains("-sampleStepPopover")
        #else
        false
        #endif
    }
}

/// A step's popover (12d): the room view's accessory popover with the step's target state. On
/// shows the level slider straight away for a light with one; Keep Current Level leaves the level
/// unset. Change Device moves the step to another of the room's devices (a level stays only if
/// the new one has one), then Remove.
struct StepPopover: View {
    @Binding var draft: AutomationDraft
    let index: Int
    let vocabulary: AutomationVocabulary
    @Environment(\.dismiss) private var dismiss

    /// Where the slider sits while the level is kept: the last level chosen, else the light's own.
    @State private var lastLevel: Int?
    /// A humidifier's last target chosen, for Keep Current Target turned off again (22).
    @State private var lastTarget: Int?
    /// More's page (15f): the wheel or the warm-to-cool bar, as in the room's light popover.
    @State private var showsColorPage = false

    var body: some View {
        if draft.steps.indices.contains(index) {
            let step = draft.steps[index]
            let target = vocabulary.target(step.channelID)
            let kind = target?.styled ?? .light
            let purifier = kind == .purifier
            let air = purifier || kind == .fan || kind == .humidifier
            let header = AccessoryPopoverHeader(name: target?.name ?? String(localized: "Device"),
                                                systemImage: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(kind),
                                                color: kind == .humidifier ? Theme.waterGlyph : air ? Theme.airGlyph : AutomationLabels.color(kind),
                                                tint: kind == .humidifier ? Theme.waterSquircle : air ? Theme.airSquircle : AutomationLabels.tint(kind),
                                                active: step.position.map { $0 > 0 } ?? (step.on != false), status: AutomationLabels.stepStatus(step, kind: kind))
            let power = Binding(get: { step.on ?? true }, set: { (on: Bool) in setOn(on) })
            if showsColorPage, let capability = Self.capability(target) {
                LightColorPage(capability: capability, selected: step.color, enabled: true, pick: pickColor) {
                    showsColorPage = false
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if kind == .light || kind == .outlet {
                // The light row (12d option A): the power squircle, and the level row, which
                // sets the level (and On) when dragged even while the level is kept.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    LightRowControl(name: String(localized: "Brightness"),
                                    symbol: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(kind),
                                    isOn: step.on != false,
                                    level: target?.hasLevel == true ? sliderLevel(step, target) : nil,
                                    faded: step.level == nil && step.on != false,
                                    setPower: { setOn($0) },
                                    setLevel: target?.hasLevel == true ? { level in
                                        draft.steps[index].on = true
                                        draft.steps[index].level = level
                                    } : nil)
                    // The room popover's whites and colors (15f): what the step sets, not the
                    // light now. Adaptive isn't offered: an automation can't turn it on.
                    if let capability = Self.capability(target) {
                        LightColorSwatches(capability: capability, selected: step.on != false ? step.color : nil,
                                           enabled: true, pick: pickColor) { showsColorPage = true }
                    }
                    extras(step, target, kind)
                }
            } else if purifier {
                // The room's purifier popover with the step's target (17): power + Speed in teal,
                // then Auto / Manual while it turns on. A speed is Manual.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    LightRowControl(name: String(localized: "Speed"),
                                    symbol: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(kind),
                                    isOn: step.on != false,
                                    level: target?.hasLevel == true ? sliderLevel(step, target) : nil,
                                    faded: step.level == nil && step.on != false && step.mode != .auto,
                                    setPower: { setOn($0) },
                                    setLevel: target?.hasLevel == true ? { level in
                                        draft.steps[index].on = true
                                        draft.steps[index].level = level
                                        if target?.hasMode == true { draft.steps[index].mode = .manual }
                                    } : nil,
                                    palette: .air, auto: step.on != false && step.mode == .auto, levelStep: target?.levelStep)
                    if target?.hasMode == true, step.on != false {
                        Picker("Mode", selection: Binding(get: { step.mode ?? .manual }, set: { setMode($0) })) {
                            Text("Auto").tag(PurifierMode.auto)
                            Text("Manual").tag(PurifierMode.manual)
                        }
                        .pickerStyle(.segmented)
                    }
                    extras(step, target, kind)
                }
            } else if kind == .fan {
                // The room's fan popover with the step's target (18): power + Speed in teal, then
                // the same toggle row (Oscillate, Direction; no Child Lock) while it turns on.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    LightRowControl(name: target?.hasLevel == true ? String(localized: "Speed") : String(localized: "Power"),
                                    symbol: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(kind),
                                    isOn: step.on != false,
                                    level: target?.hasLevel == true ? sliderLevel(step, target) : nil,
                                    faded: step.level == nil && step.on != false,
                                    setPower: { setOn($0) },
                                    setLevel: target?.hasLevel == true ? { level in
                                        draft.steps[index].on = true
                                        draft.steps[index].level = level
                                    } : nil,
                                    palette: .air, levelStep: target?.levelStep, fan: true)
                    if step.on != false, let target {
                        let state = Self.fanToggles(step, target)
                        FanToggleRow(toggles: FanLogic.toggles(state, role: AppRole.current, inRoom: false), state: state,
                                     running: true) { toggle, on in
                            guard draft.steps.indices.contains(index) else { return }
                            draft.steps[index] = AutomationOptions.settingFanToggle(draft.steps[index], toggle, on)
                        }
                    }
                    extras(step, target, kind)
                }
            } else if kind == .humidifier {
                // The room's humidifier popover with the step's target (22): power + Target in
                // teal, Mist, then Mute in the shared toggle row (no Child Lock in steps).
                humidifierControls(header: header, step: step, target: target)
            } else if kind == .shade {
                // How far open it goes (F3.19): the squircle closes or opens it, a drag sets it partway.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    LightRowControl(name: String(localized: "Position"), symbol: AutomationLabels.symbol(kind),
                                    isOn: (step.position ?? 0) > 0, level: step.position ?? 0,
                                    setPower: { setPosition($0 ? 100 : 0) }, setLevel: { setPosition($0) },
                                    palette: .shade, levelStep: target?.levelStep, shade: true)
                    extras(step, target, kind)
                }
            } else if kind.secured != nil {
                // It only ever locks or closes (F3.32, L2), so there's nothing to set.
                VStack(alignment: .leading, spacing: 14) {
                    header
                    extras(step, target, kind)
                }
            } else {
                AccessoryControlPopover(header: header, power: power, level: levelControl(step, target)) {
                    extras(step, target, kind)
                }
            }
        }
    }

    @ViewBuilder
    private func humidifierControls(header: AccessoryPopoverHeader, step: AutomationDraft.Step,
                                    target: AutomationVocabulary.Target?) -> some View {
        let state = target?.humidifier
        let on = step.on != false
        VStack(alignment: .leading, spacing: 14) {
            header
            LightRowControl(name: state?.target == nil ? String(localized: "Power") : String(localized: "Target"),
                            symbol: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(.humidifier),
                            isOn: on,
                            level: state?.target == nil ? nil : (step.target ?? lastTarget ?? state?.target),
                            faded: step.target == nil && on,
                            setPower: { setOn($0) },
                            setLevel: state?.target == nil ? nil : { value in
                                guard draft.steps.indices.contains(index) else { return }
                                draft.steps[index].on = true
                                draft.steps[index].target = value
                            },
                            palette: .water,
                            humidity: state.map { HumidityBar(range: $0.targetRange, step: $0.targetStep) })
            if on, target?.hasLevel == true {
                LightRowControl(name: String(localized: "Mist"), symbol: "wind", isOn: true,
                                level: sliderLevel(step, target), faded: step.level == nil,
                                setPower: { _ in },
                                setLevel: { level in
                                    guard draft.steps.indices.contains(index) else { return }
                                    draft.steps[index].on = true
                                    draft.steps[index].level = level
                                },
                                palette: .water, levelStep: target?.levelStep, squircleSwitches: false)
            }
            if on, let state {
                let toggles = HumidifierLogic.toggles(state, role: AppRole.current, inRoom: false)
                FanToggleRow(toggles: toggles, state: FanState(), running: true,
                             muted: Self.humidifierMute(step, state), palette: .water) { toggle, value in
                    guard draft.steps.indices.contains(index) else { return }
                    draft.steps[index] = AutomationOptions.settingFanToggle(draft.steps[index], toggle, value)
                }
            }
            extras(step, target, .humidifier)
        }
    }

    /// What a humidifier step's Mute shows (22): the step's own, else the humidifier's now. No Not Set.
    static func humidifierMute(_ step: AutomationDraft.Step, _ state: HumidifierState) -> Bool {
        step.mute ?? state.mute ?? false
    }

    /// What a fan step's toggles show (18): the step's own values, else the fan's now. No Not Set.
    static func fanToggles(_ step: AutomationDraft.Step, _ target: AutomationVocabulary.Target) -> FanState {
        FanState(swing: target.swing.map { step.swing ?? $0 }, reversed: target.reversed.map { step.reversed ?? $0 })
    }

    /// A white or a color for the step: it turns the light on and keeps its brightness. Saved, a
    /// white is the light's Color Temperature and a color its Hue and Saturation, each in place of
    /// the other.
    private func pickColor(_ choice: LightColorChoice) {
        guard draft.steps.indices.contains(index), choice != .adaptive else { return }
        draft.steps[index].on = true
        draft.steps[index].color = choice
    }

    /// The light's whites and colors, without Adaptive; nil for a light without either.
    static func capability(_ target: AutomationVocabulary.Target?) -> LightColor? {
        guard let target, target.kind == .light, var color = target.color else { return nil }
        color.supportsAdaptive = false
        if color.mode == .adaptive { color.mode = color.supportsColor ? .color : .white }
        return color
    }

    private func setPosition(_ position: Int) {
        guard draft.steps.indices.contains(index) else { return }
        draft.steps[index].position = position
    }

    private func setOn(_ on: Bool) {
        guard draft.steps.indices.contains(index), draft.steps[index].secured == nil else { return }
        if !on, let level = draft.steps[index].level { lastLevel = level }
        draft.steps[index].on = on
        if !on {
            draft.steps[index].level = nil
            draft.steps[index].color = nil
            draft.steps[index].mode = nil
            draft.steps[index].swing = nil
            draft.steps[index].reversed = nil
            draft.steps[index].target = nil
            draft.steps[index].mute = nil
        }
    }

    /// Auto leaves the speed to the purifier; Manual sets one (the last chosen, else its own) (17).
    private func setMode(_ mode: PurifierMode) {
        guard draft.steps.indices.contains(index) else { return }
        let target = vocabulary.target(draft.steps[index].channelID)
        draft.steps[index].on = true
        draft.steps[index].mode = mode
        if mode == .auto {
            if let level = draft.steps[index].level { lastLevel = level }
            draft.steps[index].level = nil
        } else if target?.hasLevel == true, draft.steps[index].level == nil {
            draft.steps[index].level = sliderLevel(draft.steps[index], target)
        }
    }

    /// Keep Current Level, what else it sets, Change Device and Remove.
    @ViewBuilder
    private func extras(_ step: AutomationDraft.Step, _ target: AutomationVocabulary.Target?, _ kind: Device.Kind) -> some View {
        // A humidifier's target (22): kept, it's left as the humidifier has it.
        if kind == .humidifier, let current = target?.humidifier?.target, step.on != false {
            Toggle("Keep Current Target", isOn: Binding(get: { step.target == nil }, set: { keep in
                guard draft.steps.indices.contains(index) else { return }
                if keep {
                    lastTarget = draft.steps[index].target ?? lastTarget
                    draft.steps[index].target = nil
                } else {
                    draft.steps[index].target = lastTarget ?? current
                }
            }))
            .font(.subheadline)
            .tint(AutomationLabels.color(kind))
        }
        if target?.hasLevel == true, step.on != false, step.mode != .auto {
            Toggle(kind == .light || kind == .outlet ? LocalizedStringKey("Keep Current Level")
                   : kind == .humidifier ? LocalizedStringKey("Keep Current Mist") : LocalizedStringKey("Keep Current Speed"),
                   isOn: Binding(get: { step.level == nil }, set: { keep in
                if keep {
                    lastLevel = draft.steps[index].level ?? lastLevel
                    draft.steps[index].level = nil
                } else {
                    draft.steps[index].level = sliderLevel(step, target)
                }
            }))
            .font(.subheadline)
            .tint(AutomationLabels.color(kind))
        }
        if let other = step.other {
            LabeledContent("Also Sets", value: other)
                .font(.footnote)
        }
        Divider()
        if let target {
            Button("Use Current Settings", systemImage: "arrow.counterclockwise") {
                guard draft.steps.indices.contains(index) else { return }
                var current = AutomationOptions.currentStep(target)
                current.other = draft.steps[index].other
                draft.steps[index] = current
            }
            .disabled(!target.reachable)
        }
        deviceMenu(current: step.channelID)
        Button("Remove", systemImage: "minus.circle", role: .destructive) {
            dismiss()
            draft.steps.remove(at: index)
        }
    }

    private func sliderLevel(_ step: AutomationDraft.Step, _ target: AutomationVocabulary.Target?) -> Int {
        step.level ?? lastLevel ?? target?.level ?? 100
    }

    /// The level slider while the step turns on a device with one; dimmed while the level is kept,
    /// and moving it sets the level.
    private func levelControl(_ step: AutomationDraft.Step, _ target: AutomationVocabulary.Target?) -> AccessoryLevel? {
        guard let target, target.hasLevel, step.on != false else { return nil }
        let value = Binding<Double>(get: { Double(sliderLevel(step, target)) }, set: { new in
            guard draft.steps.indices.contains(index) else { return }
            draft.steps[index].level = min(max(Int(new.rounded()), 1), 100)
        })
        return AccessoryLevel(value: value, name: target.styled == .light || target.styled == .outlet
                                ? String(localized: "Brightness") : String(localized: "Speed"),
                              color: AutomationLabels.color(target.styled), disabled: step.level == nil)
    }

    private func deviceMenu(current: String) -> some View {
        let used = Set(draft.steps.map(\.channelID)).subtracting([current])
        let choices = vocabulary.offered.filter { !used.contains($0.id) && $0.id != current }
        return Menu {
            ForEach(choices) { target in
                Button(target.name, systemImage: AutomationLabels.symbol(target)) {
                    draft.steps[index] = AutomationOptions.step(draft.steps[index], movedTo: target)
                }
            }
        } label: {
            Label("Change Device", systemImage: "arrow.left.arrow.right")
        }
        .disabled(choices.isEmpty)
    }
}

struct AddStepMenu: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary

    var body: some View {
        let used = Set(draft.steps.map(\.channelID))
        let open = vocabulary.offered.filter { !used.contains($0.id) }
        Menu {
            ForEach(open) { target in
                Button(target.name, systemImage: AutomationLabels.symbol(target)) {
                    draft.steps.append(AutomationOptions.currentStep(target))
                }
            }
            if draft.turnOffAfterMinutes == nil, !draft.isTimer {
                Divider()
                Button("Turn Off After…", systemImage: "timer") { draft.turnOffAfterMinutes = 10 }
            }
        } label: {
            SquircleLabel(systemImage: "plus")
        }
        .accessibilityLabel(Text("Add Action"))
    }
}

// MARK: Labels

extension TimeOfDay {
    init(date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        self.init(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    /// Today at this time, for a date picker and for formatting.
    var date: Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
    }
}

/// The chips' words, in the user's own format (the description for the model uses fixed ones).
enum AutomationLabels {
    /// When's left chip: the device's name and symbol, "Time", or "Sunrise" / "Sunset".
    static func whenSource(_ start: AutomationDraft.Start, _ vocabulary: AutomationVocabulary) -> (String, String) {
        switch start {
        case .sun(let sun, _): sun == .sunset ? (String(localized: "Sunset"), "sunset") : (String(localized: "Sunrise"), "sunrise")
        case .power(let id, _):
            (vocabulary.target(id)?.name ?? String(localized: "Device"),
             vocabulary.target(id).map { symbol($0) } ?? "power")
        case .lastPersonLeaves: (String(localized: "Last Person"), "figure.walk.departure")
        case .unknown(let text): (text, "questionmark.circle")
        default: WhenOptions.source(of: start).map { sourceName($0, vocabulary) } ?? (String(localized: "Start"), "questionmark.circle")
        }
    }

    /// A source as the left chip's popover lists it.
    static func sourceName(_ source: WhenOptions.Source, _ vocabulary: AutomationVocabulary) -> (String, String) {
        switch source {
        case .presence(let id), .reading(let id):
            let sensor = vocabulary.sensor(id)
            return (sensor?.name ?? String(localized: "Sensor"), sensor.map { symbol($0.kind) } ?? "sensor")
        case .button(let id): return (vocabulary.button(id)?.name ?? String(localized: "Button"), "button.programmable")
        case .time: return (String(localized: "Time"), "clock")
        case .sun: return (String(localized: "Sunrise or Sunset"), "sun.horizon")
        }
    }

    /// When's right chip: the device's state ("Detects Motion", "Rises Above 50 lux",
    /// "Double Press"), the time, or the sun's offset.
    static func whenState(_ start: AutomationDraft.Start, _ vocabulary: AutomationVocabulary) -> String {
        switch start {
        case .presence(let id, let detected, _):
            if vocabulary.sensor(id)?.kind == .motion {
                return detected ? String(localized: "Detects Motion") : String(localized: "Detects No Motion")
            }
            return detected ? String(localized: "Detects Someone") : String(localized: "Detects No One")
        case .reading(let id, let above, let value):
            if vocabulary.sensor(id)?.kind == .airQuality { return AirQualityLevels.label(above: above, value: value) }
            let reading = reading(value, vocabulary.sensor(id)?.kind)
            return above ? String(localized: "Rises Above \(reading)") : String(localized: "Falls Below \(reading)")
        case .button(_, let press):
            return press.title
        case .time(let time): return time.date.formatted(date: .omitted, time: .shortened)
        case .sun(_, let offset):
            guard offset != 0 else { return String(localized: "On Time") }
            let amount = Duration.seconds(abs(offset) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
            return offset < 0 ? String(localized: "\(amount) Before") : String(localized: "\(amount) After")
        case .power(_, let on): return on ? String(localized: "Turns On") : String(localized: "Turns Off")
        case .lastPersonLeaves: return String(localized: "Leaves Home")
        case .unknown(let text): return text
        }
    }

    static func sun(_ sun: AutomationDraft.Sun, offset: Int) -> String {
        let event = sun == .sunset ? String(localized: "Sunset") : String(localized: "Sunrise")
        guard offset != 0 else { return event }
        let amount = Duration.seconds(abs(offset) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        return offset < 0 ? String(localized: "\(amount) Before \(event)") : String(localized: "\(amount) After \(event)")
    }

    static func reading(_ value: Double, _ kind: SensorReading.Kind?) -> String {
        switch kind {
        case .temperature:
            Measurement(value: value, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
        case .humidity: (value / 100).formatted(.percent.precision(.fractionLength(0)))
        case .lightLevel: "\(value.formatted(.number.precision(.fractionLength(0)))) lux"
        default: value.formatted()
        }
    }

    static func symbol(_ kind: SensorReading.Kind) -> String {
        switch kind {
        case .lightLevel: "sun.max"
        case .temperature: "thermometer.medium"
        case .humidity: "humidity"
        case .occupancy: "figure.stand"
        case .motion: "figure.walk.motion"
        case .airQuality: "aqi.medium"
        }
    }

    /// A step's device: its chosen icon (12d), else its kind's, as the room shows it (37).
    static func symbol(_ target: AutomationVocabulary.Target) -> String {
        // A plug that's a light keeps the plug's icon, as its card does (F62).
        let kind = target.kind == .outlet && target.shownAs == .light ? .outlet : target.shown
        return LightIcons.shared.symbol(channelID: target.id, kind: kind, default: symbol(kind))
    }

    static func symbol(_ kind: Device.Kind) -> String {
        switch kind {
        case .light: "lightbulb.fill"
        case .outlet: Device.outletSymbol
        case .powerSwitch: Device.switchSymbol
        case .fan: "fan.fill"
        case .purifier: "air.purifier.fill"
        case .humidifier: "humidifier.fill"
        case .television: "tv.fill"
        case .speaker: "hifispeaker.fill"
        case .shade: "blinds.horizontal.closed"
        case .lock: "lock.fill"
        case .garageDoor: "door.garage.closed"
        }
    }

    /// Each kind of device in its own color: lights amber, air teal, TVs violet.
    static func color(_ kind: Device.Kind) -> Color {
        switch kind {
        case .light, .outlet: Theme.light
        case .powerSwitch, .shade: Theme.switchInk
        case .lock, .garageDoor: Theme.lockInk
        case .fan, .purifier: Theme.air
        case .humidifier: Theme.water
        case .television, .speaker: Theme.media
        }
    }

    /// A step's right chip: "On · 35%", "On", "Off", or "35%" when it sets only a level. A
    /// humidifier's is its target: "On · 50%", "On · Continuous" (22).
    static func step(_ step: AutomationDraft.Step, kind: Device.Kind? = nil) -> String {
        if kind == .humidifier, step.on != false, let target = step.target {
            let text = HumidifierLogic.targetText(target)
            return step.on == true ? String(localized: "On · \(text)") : text
        }
        if let position = step.position { return ShadeLogic.word(position) }
        if let secured = step.secured { return AutomationText.secured(secured) }
        if step.on != false, step.mode == .auto { return step.on == true ? String(localized: "On · Auto") : String(localized: "Auto") }
        return switch (step.on, step.level) {
        case (false, _): String(localized: "Off")
        case (true, let level?): String(localized: "On · \(level)%")
        case (nil, let level?): "\(level)%"
        case (true, nil): String(localized: "On")
        case (nil, nil): "–"
        }
    }

    /// The step popover's status line: what the step will do.
    static func stepStatus(_ step: AutomationDraft.Step, kind: Device.Kind? = nil) -> String {
        if kind == .humidifier { return humidifierStatus(step) }
        // Partway could be opening or closing, so it's only "Sets 40% Open" (F3.19).
        if let position = step.position {
            return position <= 0 ? String(localized: "Closes") : position >= 100 ? String(localized: "Opens") : String(localized: "Sets \(position)% Open")
        }
        if let secured = step.secured { return secured == .locked ? String(localized: "Locks") : String(localized: "Closes") }
        var status = powerStatus(step)
        // A fan's Oscillate and Direction, when the step sets them (18).
        if step.on != false, let swing = step.swing {
            status += " · " + (swing ? String(localized: "Oscillating") : String(localized: "Not Oscillating"))
        }
        if step.on != false, let reversed = step.reversed {
            status += " · " + (reversed ? String(localized: "Air Up") : String(localized: "Air Down"))
        }
        guard step.on != false, let color = step.color else { return status }
        return "\(status) · \(colorName(color))"
    }

    /// A humidifier step's status (22): "Turns On · Target 50% · Mist 40% · Muted".
    static func humidifierStatus(_ step: AutomationDraft.Step) -> String {
        var parts: [String] = switch step.on {
        case .some(false): [String(localized: "Turns Off")]
        case .some(true): [String(localized: "Turns On")]
        case .none: []
        }
        guard step.on != false else { return parts.joined() }
        if let target = step.target {
            parts.append(target >= 100 ? String(localized: "Continuous") : String(localized: "Target \(target)%"))
        }
        if let level = step.level { parts.append(String(localized: "Mist \(level)%")) }
        if let mute = step.mute { parts.append(mute ? String(localized: "Muted") : String(localized: "Not Muted")) }
        return parts.isEmpty ? String(localized: "Leaves It as It Is") : parts.joined(separator: " · ")
    }

    /// "Warm White", "Soft Purple".
    static func colorName(_ color: LightColorChoice) -> String {
        switch color {
        case let .color(hue, saturation): LightColor.name(hue: hue, saturation: saturation)
        case .white(let kelvin): LightColor.whiteName(kelvin)
        case .adaptive: String(localized: "Adaptive")
        }
    }

    private static func powerStatus(_ step: AutomationDraft.Step) -> String {
        if step.on != false, step.mode == .auto { return String(localized: "Turns On in Auto") }
        return switch (step.on, step.level) {
        case (false, _): String(localized: "Turns Off")
        case (true, let level?): String(localized: "Turns On at \(level)%")
        case (nil, let level?): String(localized: "Sets \(level)%")
        case (true, nil): String(localized: "Turns On")
        case (nil, nil): String(localized: "Leaves It as It Is")
        }
    }

    static func tint(_ kind: Device.Kind) -> Color {
        switch kind {
        case .light, .outlet: Theme.lightTint
        case .powerSwitch, .shade: Theme.switchFill
        case .lock, .garageDoor: Theme.lockFill
        case .fan, .purifier: Theme.airTint
        case .humidifier: Theme.waterTint
        case .television, .speaker: Theme.mediaTint
        }
    }

    static func condition(_ condition: AutomationDraft.Condition, _ vocabulary: AutomationVocabulary) -> (String, String) {
        switch condition {
        case .between(let from, let to):
            let style = Date.FormatStyle(date: .omitted, time: .shortened)
            return ("\(from.date.formatted(style)) – \(to.date.formatted(style))", "clock")
        case .dark(let dark):
            return dark ? (String(localized: "Dark"), "moon") : (String(localized: "Daylight"), "sun.max")
        case .anyoneHome(let home):
            return home ? (String(localized: "Someone Home"), "house") : (String(localized: "No One Home"), "house.slash")
        case .reading(let id, let above, let value, let orEqual):
            let sensor = vocabulary.sensor(id)
            let state = readingState(above: above, value: value, orEqual: orEqual, sensor?.kind)
            let name = sensor?.name ?? String(localized: "Sensor")
            return ("\(name) \(state)",
                    sensor.map { symbol($0.kind) } ?? "sensor")
        case .days(let days):
            return (dayList(days), "calendar")
        case .outside(let from, let to):
            let style = Date.FormatStyle(date: .omitted, time: .shortened)
            return (String(localized: "Not \(from.date.formatted(style)) – \(to.date.formatted(style))"), "pause.circle")
        case .contact(let id, let open):
            let name = vocabulary.contact(id)?.name ?? String(localized: "Contact Sensor")
            return open ? (String(localized: "\(name) Open"), "door.left.hand.open") : (String(localized: "\(name) Closed"), "door.left.hand.closed")
        case .someoneHere(let id):
            // The room's only one is the room; otherwise it says which (F3n, O7).
            if vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id] { return (String(localized: "Occupied"), "figure.walk") }
            return (String(localized: "\(vocabulary.sensor(id)?.name ?? String(localized: "Sensor")) Occupied"), "figure.walk")
        case .vacant(let id):
            if vocabulary.presence.filter({ $0.kind == .occupancy }).map(\.id) == [id] { return (String(localized: "Vacant"), "figure.walk.departure") }
            return (String(localized: "\(vocabulary.sensor(id)?.name ?? String(localized: "Sensor")) Vacant"), "figure.walk.departure")
        case .noMotion(let id):
            if vocabulary.presence.filter({ $0.kind == .motion }).map(\.id) == [id] { return (String(localized: "No Motion"), "figure.stand") }
            return (String(localized: "\(vocabulary.sensor(id)?.name ?? String(localized: "Sensor")) No Motion"), "figure.stand")
        case .television(let id, let on):
            // The one TV needs no name.
            let name = vocabulary.televisions.count > 1 ? vocabulary.television(id)?.name ?? String(localized: "TV") : String(localized: "TV")
            return (on ? String(localized: "\(name) is on") : String(localized: "\(name) is off"), on ? "tv" : "tv.slash")
        case .setInHome:
            return (String(localized: "Set in Home"), "house.circle")
        }
    }

    /// A sensor condition's right chip: "Above 50 lux", "Below 20°".
    static func readingState(above: Bool, value: Double, orEqual: Bool = false, _ kind: SensorReading.Kind?) -> String {
        let text = reading(value, kind)
        if orEqual { return above ? String(localized: "At or Above \(text)") : String(localized: "At or Below \(text)") }
        return above ? String(localized: "Above \(text)") : String(localized: "Below \(text)")
    }

    static func dayList(_ days: Set<Int>) -> String {
        if days == Set(2...6) { return String(localized: "Weekdays") }
        if days == [1, 7] { return String(localized: "Weekends") }
        if days == Set(1...7) { return String(localized: "Every Day") }
        let symbols = Calendar.current.shortWeekdaySymbols
        return days.sorted().map { symbols[$0 - 1] }.formatted(.list(type: .and, width: .narrow))
    }
}
