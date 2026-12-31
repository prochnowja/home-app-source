import SwiftUI

/// Run Vacant at Day Start, opened: when it runs, what has to hold, and what it does (F3.36, V7). A tap on the
/// time changes it, and a tap on the door takes it out or puts it back.
struct VacantAtStartParts: View {
    let plan: StandardPlan
    let tweak: ((inout StandardTweak) -> Void) -> Void

    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let time = plan.time {
                part("When") {
                    PurpleChip(text: String(localized: "At \(SuggestionText.time(time))"), isEditing: isEditing) { withAnimation(.snappy) { isEditing.toggle() } }
                }
                if isEditing {
                    DatePicker("Time", selection: Binding(get: { time.date }, set: { new in tweak { $0.time = TimeOfDay(date: new) } }), displayedComponents: .hourAndMinute)
                }
            }
            part("Only If") {
                RoomFlowLayout(spacing: 6, lineSpacing: 6) {
                    Text("Vacant").chipText(isOn: true)
                    if let door = plan.door { chip(door) }
                }
            }
            ForEach(plan.notes, id: \.self) { Text($0).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if let scene = plan.share?.nameAfter { part("Do") { Text(scene).fixedSize(horizontal: false, vertical: true) } }
        }
        .purpleBox()
    }

    private func part(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// Filled while it's part of it.
    private func chip(_ door: StandardPlan.Door) -> some View {
        Button { tweak { $0.lights[door.id] = !door.isIncluded } } label: {
            Text(door.text).chipText(isOn: door.isIncluded).padding(.vertical, 8).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -8)
        .accessibilityAddTraits(door.isIncluded ? .isSelected : [])
        .accessibilityHint(door.isIncluded ? Text("Leaves it out") : Text("Includes it"))
    }
}

extension Text {
    /// As a `PurpleChip` looks, or clear.
    func chipText(isOn: Bool) -> some View {
        fontWeight(.medium)
            .foregroundStyle(isOn ? Theme.ai : .secondary)
            .padding(.horizontal, 9)
            .frame(minHeight: 28)
            .background(isOn ? Theme.aiTint : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay { if !isOn { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ai.opacity(0.35)) } }
    }
}
