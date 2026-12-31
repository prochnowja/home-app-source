import SwiftUI

// 31 - Combine a Wall Switch With Its Relay: Automations ›
// on every device's popover opens this page inside the same popover. It lists
// every automation whose start, conditions or actions use the device or its relay, each with its
// switch as in the room's Automations list; a tap opens it in the room's builder where the room
// has one. Nothing else about an automation changes here.

/// The Automations page: Back and "Automations", then the rows.
struct DeviceAutomationsPage: View {
    let automations: [RoomAutomation]
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Automations", back: back)
            if automations.isEmpty {
                Text("None use it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    DeviceAutomationRows(automations: automations)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 420)
            }
        }
    }
}

/// The rows, also under a relay's own control on its page: each automation's group icon, name and
/// what starts it, and its switch.
struct DeviceAutomationRows: View {
    let automations: [RoomAutomation]
    /// Opening one closes what they're in: a popover, but not a page of its own (F50, E7).
    var closes = true

    @Environment(\.deviceRoom) private var room
    @Environment(\.openAutomation) private var openAutomation
    @Environment(\.dismiss) private var dismiss
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?

    var body: some View {
        // With the home, a copy of the bedtime scene's actions is known too (F3g, N7).
        let parts = RoomParts.now(room?.room, usage, home: room?.home())
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(automations.enumerated()), id: \.element.id) { index, automation in
                if index > 0 { Divider().overlay(Theme.rowDivider) }
                row(automation, parts.part(of: automation))
            }
        }
    }

    private func row(_ automation: RoomAutomation, _ part: RoomPart?) -> some View {
        let opens = openAutomation != nil && automation.draft != nil
        let known = room.map { StandardSetStore.shared.choices(in: $0.room.id).standard } ?? [:]
        let name = room.map { StandardKind.shownName(automation, in: $0.room.name, known: known) } ?? AccentNames.shown(automation.name)
        let hours = room.flatMap { StandardKind.shownHours(automation, in: $0.room.name, known: known, AutomationVocabulary(room: $0.room)) }
        let color = part?.color ?? .standard
        return HStack(spacing: 10) {
            Button {
                guard let openAutomation else { return }
                if closes { dismiss() }
                openAutomation.open(automation)
            } label: {
                HStack(spacing: 10) {
                    IconSquare(systemImage: AutomationIcons.shared.symbol(for: automation, part: part), color: color.color, tint: color.tint,
                               active: automation.isEnabled, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        ForEach(DeviceAutomations.lines(hours ?? automation.whenText, automation), id: \.self) { line in
                            Text(line)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!opens)
            .accessibilityHint(opens ? Text("Opens it in the draft card") : Text(verbatim: ""))
            if automation.draft?.hasUnseenStart == true { UnseenStartMark(size: 32) } else {
                DeviceSwitch(label: name, isOn: automation.isEnabled, color: Theme.good) { on in
                    await room?.setEnabled(on, automation.id)
                }
                .labelsHidden()
                .disabled(room == nil)
            }
        }
        .padding(.vertical, 6)
    }
}

/// A page's header inside a popover, as Change Icon's: Back, then the title.
struct DevicePageHeader: View {
    let title: LocalizedStringKey
    let back: () -> Void

    var body: some View {
        HStack {
            Button("Back", systemImage: "chevron.backward", action: back)
                .labelStyle(.iconOnly)
                .fontWeight(.semibold)
            Text(title).font(.headline)
                .accessibilityAddTraits(.isHeader)
        }
    }
}
