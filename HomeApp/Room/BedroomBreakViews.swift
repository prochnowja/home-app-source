import SwiftUI
import UIKit

// F3f - Breaks and Doors in the Timeline: a break's card between the blocks before and after it, the
// popover that adds or changes one, and the press and hold on the rail (X7 to X10).
// Nothing here writes to the home; the room's list hands each change to `StandardSetStore.make`.

/// A press and hold that says where it was. It doesn't keep the page from scrolling, and SwiftUI's own
/// `LongPressGesture` has no place, so it's UIKit's.
struct HoldGesture: UIGestureRecognizerRepresentable {
    let held: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.4
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { held(context.converter.localLocation) }
    }
}

/// A break in the day: its label, what stops, and Play and Stop. A tap on the rest of it changes it.
struct BreakCard: View {
    let pause: StandardRoom.DayBreak
    let isWriting: Bool
    let isEnabled: Bool
    /// Nil where automations aren't changed.
    let open: (() -> Void)?
    let play: () -> Void
    let stop: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var height = 84.0

    var body: some View {
        HStack(spacing: 10) {
            if let open {
                Button(action: open) { label.contentShape(.rect) }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .accessibilityHint("Opens it to change")
                if isWriting {
                    ProgressView().frame(minWidth: 44, minHeight: 44).accessibilityLabel(Text("Saving"))
                } else { controls }
            } else { label }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .background { BreakStripes(isOn: pause.isOn) }
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .groupCard()
    }

    private var label: some View {
        HStack(spacing: 10) {
            IconSquare(systemImage: "moon.zzz", color: Theme.media, tint: Theme.mediaTint, active: pause.isOn, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(pause.value.label).font(.subheadline.weight(.semibold)).foregroundStyle(pause.isOn ? .primary : .secondary)
                Text(pause.text).font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(pause.value.label), \(SuggestionText.hours(pause.value.hours)), \(pause.text)"))
    }

    private var controls: some View {
        HStack(spacing: 2) {
            segment(.play, String(localized: "Play"), isOn: pause.isOn, play)
            segment(.stop, String(localized: "Stop"), isOn: !pause.isOn, stop)
        }
        .padding(3)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .fixedSize()
        .disabled(!isEnabled)
    }

    private func segment(_ kind: AutomationState.Kind, _ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button { if !isOn { action() } } label: { AutomationStateFace(kind: kind, isSelected: isOn) }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(title), \(pause.value.label)"))
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Diagonal stripes, violet while the break is on and gray while it's stopped.
private struct BreakStripes: View {
    let isOn: Bool

    var body: some View {
        let color = isOn ? Theme.mediaTint : Theme.off
        Canvas { context, size in
            var lines = Path()
            for x in stride(from: -size.height, through: size.width + size.height, by: 28) {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            context.stroke(lines, with: .color(color), lineWidth: 10)
        }
        .background(color.opacity(0.45))
        .accessibilityHidden(true)
    }
}

/// Add Break, and the same to change one (X7, X8, X10).
struct BreakEditor: View {
    /// The one that's changed, as it shows now; nil for a new one.
    let old: StandardRoom.DayBreak?
    let choices: [StandardRoom.BreakChoice]
    /// Use Two Automations, for one that's still kept the way it was before F3i; nil for any other (Z10).
    let useTwo: BreakEdit?
    /// What would change, with why it can't.
    let plan: (BreakEdit) -> StandardPlan?
    /// Writes it. What went wrong, in lines; none when it's done.
    let save: (BreakEdit) async -> [String]
    let close: () -> Void

    @State private var label: String
    @State private var from: TimeOfDay
    @State private var to: TimeOfDay
    @State private var stops: Set<String>
    @State private var isSaving = false
    @State private var failure: [String] = []

    @Environment(\.dynamicTypeSize) private var typeSize

    init(old: StandardRoom.DayBreak?, from: TimeOfDay, to: TimeOfDay, choices: [StandardRoom.BreakChoice], useTwo: BreakEdit?,
         plan: @escaping (BreakEdit) -> StandardPlan?, save: @escaping (BreakEdit) async -> [String], close: @escaping () -> Void) {
        (self.old, self.choices, self.useTwo, self.plan, self.save, self.close) = (old, choices, useTwo, plan, save, close)
        _label = State(initialValue: old?.value.label ?? String(localized: "Nap"))
        _from = State(initialValue: old?.value.from ?? from)
        _to = State(initialValue: old?.value.to ?? to)
        _stops = State(initialValue: old?.value.stops ?? Set(choices.filter { $0.turnsLightsOn && $0.why == nil }.map(\.id)))
    }

    private var edit: BreakEdit {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return BreakEdit(old: old?.value, new: StandardBreak(label: name.isEmpty ? StandardBreak.usualLabel : name, from: from, to: to, stops: stops), isOn: old?.isOn ?? true)
    }

    /// It scrolls when it's taller than the screen. Always the same scroll view, so the label's field keeps the keyboard.
    var body: some View {
        ScrollView { content }
            .scrollBounceBehavior(.basedOnSize)
            .interactiveDismissDisabled(isSaving)
    }

    private var content: some View {
        let edit = edit, problem = plan(edit).map(\.problem) ?? String(localized: "The break changed since this was opened. Close it and look again.")
        return VStack(alignment: .leading, spacing: 0) {
            Text(old == nil ? "Add Break" : "Change Break")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            row {
                Text("Label")
            } value: {
                TextField("Label", text: $label, prompt: Text("Break"))
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .submitLabel(.done)
                    .frame(minHeight: 44)
            }
            Divider().overlay(Theme.rowDivider)
            row {
                Text("Hours")
            } value: {
                stacked(spacing: 6) {
                    time("From", $from)
                    Text("to").fixedSize().foregroundStyle(.secondary).accessibilityHidden(true)
                    time("To", $to)
                }
            }
            ForEach(choices) { choice in
                Divider().overlay(Theme.rowDivider)
                self.choice(choice)
            }
            ForEach(isSaving ? [] : failure.isEmpty ? [problem].compactMap(\.self) : failure, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(failure.isEmpty ? Color.secondary : Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            buttons(edit, isReady: problem == nil).padding(.top, 12)
        }
        .font(.subheadline)
        .disabled(isSaving)
        .onChange(of: edit.new) { failure = [] }
    }

    /// Side by side, or under each other at the largest sizes.
    private func row<Title: View, Value: View>(@ViewBuilder _ title: () -> Title, @ViewBuilder value: () -> Value) -> some View {
        stacked(spacing: typeSize.isAccessibilitySize ? 4 : 8) {
            title().frame(maxWidth: .infinity, alignment: .leading)
            value()
        }
        .frame(minHeight: 48)
    }

    private func stacked(spacing: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        return layout(content)
    }

    private func time(_ title: LocalizedStringKey, _ time: Binding<TimeOfDay>) -> some View {
        DatePicker(title, selection: Binding(get: { time.wrappedValue.date }, set: { time.wrappedValue = TimeOfDay(date: $0) }), displayedComponents: .hourAndMinute)
            .labelsHidden()
    }

    private func choice(_ choice: StandardRoom.BreakChoice) -> some View {
        row {
            VStack(alignment: .leading, spacing: 1) {
                Text(choice.name)
                Text(choice.when).font(.footnote).foregroundStyle(.secondary)
                if let why = choice.why { Text(why).font(.footnote).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
        } value: {
            Picker(choice.name, selection: Binding(get: { stops.contains(choice.id) }, set: { if $0 { stops.insert(choice.id) } else { stops.remove(choice.id) } })) {
                Text("Runs").tag(false)
                Text("Stops").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(choice.why != nil)
        }
    }

    @ViewBuilder private func buttons(_ edit: BreakEdit, isReady: Bool) -> some View {
        if isSaving {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel(Text("Saving"))
        } else {
            stacked(spacing: 8) {
                SquircleButton(label: "Cancel", systemImage: "xmark", look: .tinted(color: .secondary, tint: Theme.off), showsTitle: true, action: close)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                SquircleButton(label: old == nil ? "Add Break" : "Save", systemImage: old == nil ? "plus" : "checkmark", look: .filled, showsTitle: true) { write(edit) }
                    .disabled(!isReady || (old != nil && edit.new == old?.value))
                    .accessibilityHint("Changes your home")
            }
            if let useTwo {
                Button { write(useTwo) } label: {
                    Text("Use Two Automations").foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("One until the break and one after it")
            }
            if let old {
                Button(role: .destructive) { write(BreakEdit(old: old.value, new: nil, isOn: false)) } label: {
                    Text("Delete Break").foregroundStyle(Theme.over).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Takes it out of the automations")
            }
        }
    }

    private func write(_ edit: BreakEdit) {
        isSaving = true
        Task {
            failure = await save(edit)
            isSaving = false
            if failure.isEmpty { close() }
        }
    }
}
