import SwiftUI

/// Keep Lights On When the Door Is Shut, opened (F3.37, K7): how often the lights went out on someone and the
/// latest times, what Vacant waits for, and what that leaves on.
struct VacantDoorParts: View {
    let plan: StandardPlan

    var body: some View {
        if let seen = plan.seen {
            let count = Text("Lights went out on someone \(UsageText.times(seen.count))").fontWeight(.semibold)
            Text("\(count) \(seen.span), as the room read vacant. The door stayed shut, and the room read occupied again before it opened.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                title("Latest")
                ForEach(Array(seen.latest.enumerated()), id: \.offset) { _, time in
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(time.when).fontWeight(.medium)
                            Spacer(minLength: 8)
                            Text(time.after).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(time.when).fontWeight(.medium)
                            Text(time.after).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .purpleBox()
        }
        if let door = plan.door {
            VStack(alignment: .leading, spacing: 4) {
                title("Vacant, Only If")
                Text(door.text).chipText(isOn: true)
            }
            .purpleBox()
        }
        ForEach(plan.notes, id: \.self) { Text($0).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }

    private func title(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// Both counts in the opened Vacant, before it waited for the door and since, or only the last 7 days (F3.37, K12).
struct ShutDoorCounts: View {
    let story: ShutDoorStory

    private var most: Int { [story.before, story.since].compactMap(\.self).flatMap { [$0.out, $0.left] }.max() ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if story.since != nil {
                group("Lights Out on Someone, 7 Days", \.out)
                group("Left On Behind a Shut Door, 7 Days", \.left)
            }
            if let note = story.note { Text(note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group(_ title: LocalizedStringKey, _ value: KeyPath<ShutDoorUse.Counts, Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                if let before = story.before { row("Before", before[keyPath: value], isGood: false) }
                if let since = story.since { row(story.before == nil ? "Last 7 Days" : "Since", since[keyPath: value], isGood: since[keyPath: value] == 0 && (story.before?[keyPath: value] ?? 0) > 0) }
            }
        }
    }

    private func row(_ label: LocalizedStringKey, _ count: Int, isGood: Bool) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).fixedSize()
            GeometryReader { space in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.light)
                    .frame(width: most == 0 ? 0 : space.size.width * CGFloat(count) / CGFloat(most), height: 10)
                    .frame(maxHeight: .infinity)
            }
            .accessibilityHidden(true)
            Text(count, format: .number)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(isGood ? Theme.good : .primary)
                .fixedSize()
                .gridColumnAlignment(.trailing)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
