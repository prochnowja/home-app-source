import SwiftData
import SwiftUI
import UIKit

// P4 - Suggest Changes: a suggestion in the room's Automations list (S12): a row under the
// automation it changes, at its group's end or in Suggestions at the top (W2a, H1), and the card it
// opens into, where it's tweaked (T1 to T3) and made (T4 to T9). The card changes the home only through
// `SuggestionStore.make` and `undo`, from their buttons and the row's Add.

/// One suggestion in the list: its row, or its card while it's open.
struct SuggestionListItem: View {
    let suggestion: Suggestion
    /// Where it would be made.
    let home: any HomeStore
    /// Opens it in the automation editor; nil when that can't show it.
    let edit: (() -> Void)?
    /// Runs a write once the automation it's for isn't open in the editor.
    let write: (@escaping () -> Void) -> Void

    /// Nothing opens while a save or a Build runs.
    var isEnabled = true
    /// Opens it once nothing is open in the editor: one at a time (W2a, H5).
    var opening: (@escaping () -> Void) -> Void = { $0() }

    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.modelContext) private var context

    var body: some View {
        if let outcome = suggestion.outcome, suggestion.isPlainlyMade || suggestion.isBeingUndone {
            // What it did is in the automation's own row above it.
            made(outcome)
        } else if suggestions?.opened == suggestion.id || !suggestion.isOpen && !isWriting {
            // One that needs a look says so until it's dismissed.
            SuggestionCard(suggestion: suggestion.withShownNames, home: home, edit: edit, write: write)
        } else {
            PurpleRow(title: suggestion.withShownNames.title, isEnabled: isEnabled, canAdd: suggestions?.isBusy == false,
                      addsNow: suggestion.addsAsShown, isAdding: isWriting) {
                opening { withAnimation(.snappy) { suggestions?.opened = suggestion.id } }
            } add: {
                add()
            } dismiss: {
                withAnimation(.snappy) { suggestions?.dismiss(suggestion.id) }
            }
        }
    }

    private var isWriting: Bool { suggestions?.writing == suggestion.id }

    /// Add on the folded row (W3): the editor closes first and asks if there's work in it, as it
    /// does before the row opens.
    private func add() {
        guard let suggestions else { return }
        opening { Task { await suggestions.add(suggestion.id, in: home, pauses: SuggestionCard.pauses(context), shown: SuggestionCard.shown(context), record: SuggestionCard.record(context)) } }
    }

    private func made(_ outcome: SuggestionOutcome) -> ChangeLine {
        let title = suggestion.draft?.isNew == true ? String(localized: "Automation added") : String(localized: "Changed")
        let isFree = suggestions?.isBusy == false && isEnabled
        return ChangeLine(title: title, lines: outcome.lines.dropFirst().map { outcome.isCareful ? $0 : AccentNames.shown($0, in: suggestion.room) }, isWriting: suggestions?.writing == suggestion.id, canWrite: isFree,
                          undo: outcome.undo == nil ? nil : { undo() },
                          dismiss: suggestion.saysMore ? { withAnimation(.snappy) { suggestions?.finish(suggestion.id) } } : nil)
    }

    private func undo() {
        guard let suggestions else { return }
        write { Task { await suggestions.undo(suggestion.id, in: home, pauses: SuggestionCard.pauses(context), record: SuggestionCard.record(context)) } }
    }
}

struct SuggestionCard: View {
    let suggestion: Suggestion
    let home: any HomeStore
    let edit: (() -> Void)?
    let write: (@escaping () -> Void) -> Void

    @Environment(SuggestionStore.self) private var suggestions: SuggestionStore?
    @Environment(\.modelContext) private var context
    /// The chip whose From and To, or brightness, shows.
    @State private var editing: String?
    /// The slider's, while it's dragged.
    @State private var level = 0.0
    @State private var showsChanges = Self.startsWithChanges

    /// For screenshots of a tweaked card (`-sampleSuggestionState`).
    private static var startsWithChanges: Bool {
        #if DEBUG
        SampleSuggestions.cardState != nil
        #else
        false
        #endif
    }

    private var isWriting: Bool { suggestions?.writing == suggestion.id }
    private var canTweak: Bool { suggestion.isOpen && !isWriting && suggestion.draft?.cannot == nil }

    var body: some View {
        let why = Array(suggestion.why.enumerated())
        VStack(alignment: .leading, spacing: 8) {
            header
            VStack(alignment: .leading, spacing: 6) { ForEach(why.prefix(2), id: \.offset) { reason($0, $1) } }
            if let cannot = suggestion.draft?.cannot {
                Text(cannot).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            WhatChanges(isShown: $showsChanges) {
                ForEach(why.dropFirst(2), id: \.offset) { reason($0, $1) }
                ForEach(suggestion.changes) { change in changeBoxes(change) }
                SuggestionStrip(suggestion: suggestion).purpleBox()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { links }
                    VStack(alignment: .leading, spacing: 4) { links }
                }
            }
            if let outcome = suggestion.outcome, outcome.state != .making { result(outcome) }
            buttons
        }
        .font(.subheadline)
        .purpleCard()
    }

    @ViewBuilder private func reason(_ index: Int, _ line: String) -> some View {
        if index == suggestion.partnerLine, let partner = suggestion.partnerID { link(line, to: partner) } else {
            Text(line).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Header

    /// The title, and what there is to know before the tap beside it (T3a).
    private var header: some View {
        HStack(alignment: .top, spacing: 4) {
            PurpleHeader(title: suggestion.title) { withAnimation(.snappy) { suggestions?.opened = nil } }
            if !suggestion.cautions.isEmpty, suggestion.isOpen {
                AccessoryWarnings(warnings: [.checkFirst(suggestion.cautions)], isInCorner: false)
            }
        }
    }

    /// The sentence about the card this one goes with, which opens it (T0c).
    private func link(_ line: String, to partner: UUID) -> some View {
        Button { withAnimation(.snappy) { suggestions?.show(partner) } } label: {
            Text(line)
                .foregroundStyle(Theme.ai)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -12)
        .accessibilityHint("Opens that suggestion")
    }

    // MARK: The change (T1, T2)

    /// The automation with its lines; on a card for several lights, each light in a box of its
    /// own with its square beside it.
    @ViewBuilder private func changeBoxes(_ change: Suggestion.Change) -> some View {
        let hasSquares = suggestion.draft?.hasSquares == true && canTweak
        let lines = change.lines.enumerated().map { index, line in Line(index: index, text: line, mark: change.marks.first { $0.line == index }) }
            // Once it's made, only what was in it.
            .filter { canTweak || $0.mark?.isIncluded != false }
        let own = lines.filter { !hasSquares || $0.mark?.light == nil }
        box {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(change.name).fontWeight(.semibold)
                if let tag = change.tag {
                    Text(tag == .new ? "New" : "Scene")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.ai)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.aiTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .accessibilityElement(children: .combine)
            ForEach(own) { line($0) }
        }
        if hasSquares {
            ForEach(lines.filter { $0.mark?.light != nil }) { line in
                let isIncluded = line.mark?.isIncluded != false
                HStack(alignment: .center, spacing: 8) {
                    box { self.line(line) }.opacity(isIncluded ? 1 : 0.45)
                    if let light = line.mark?.light { square(light, isIncluded: isIncluded) }
                }
            }
        }
    }

    private struct Line: Identifiable {
        var index: Int
        var text: String
        var mark: Suggestion.Change.Mark?
        var id: Int { index }
    }

    private func box(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4, content: content)
            .purpleBox()
    }

    @ViewBuilder private func line(_ line: Line) -> some View {
        let id = "\(line.mark?.light ?? "hours") \(line.index)", isLeftOut = line.mark?.isIncluded == false
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "+").fontWeight(.semibold).foregroundStyle(Theme.good).accessibilityHidden(true)
            if canTweak, !isLeftOut, let mark = line.mark, let chip = mark.chip, let range = line.text.range(of: mark.chipText, options: .backwards) {
                RoomFlowLayout(spacing: 6, lineSpacing: 6) {
                    let before = line.text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                    if !before.isEmpty { Text(before).frame(minHeight: 28) }
                    self.chip(mark.chipText, chip, id: id)
                }
            } else {
                Text(line.text)
            }
        }
        if canTweak, !isLeftOut, editing == id, let chip = line.mark?.chip {
            switch chip {
            case .hours(let hours): hourPickers(hours)
            case .level: brightness(line.mark?.light ?? "")
            }
        }
    }

    private func chip(_ text: String, _ chip: Suggestion.Change.Mark.Chip, id: String) -> some View {
        PurpleChip(text: text, isEditing: editing == id) {
            if case .level(let now) = chip { level = Double(now) }
            withAnimation(.snappy) { editing = editing == id ? nil : id }
        }
    }

    private func hourPickers(_ hours: SuggestionHours) -> some View {
        VStack(spacing: 4) {
            DatePicker("From", selection: Binding(get: { hours.from.date }, set: { new in tweak { $0.set(SuggestionHours(from: TimeOfDay(date: new), to: hours.to)) } }),
                       displayedComponents: .hourAndMinute)
            DatePicker("To", selection: Binding(get: { hours.to.date }, set: { new in tweak { $0.set(SuggestionHours(from: hours.from, to: TimeOfDay(date: new))) } }),
                       displayedComponents: .hourAndMinute)
        }
        .padding(.top, 6)
    }

    private func brightness(_ light: String) -> some View {
        AccessoryLevelSlider(level: AccessoryLevel(value: $level, name: String(localized: "Brightness"), color: Theme.light) { percent in
            tweak { $0.set(percent, for: light) }
        })
        .padding(.top, 6)
    }

    private func square(_ light: String, isIncluded: Bool) -> some View {
        IncludeSquare(name: suggestion.lights.first { $0.id == light }?.name ?? "", isIncluded: isIncluded) { tweak { $0.include(light, !isIncluded) } }
    }

    private func tweak(_ change: (inout SuggestionDraft) -> Void) { suggestions?.tweak(suggestion.id, change) }

    // MARK: Making it (T4 to T9)

    private func result(_ outcome: SuggestionOutcome) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: outcome.isCareful ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(outcome.isCareful ? Theme.warning : Theme.good)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(outcome.title).fontWeight(.semibold)
                ForEach(outcome.lines, id: \.self) { Text($0) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func make() {
        guard let suggestions else { return }
        editing = nil
        write { Task { await suggestions.make(suggestion.id, in: home, pauses: Self.pauses(context), shown: Self.shown(context), record: Self.record(context)) } }
    }

    private func undo() {
        guard let suggestions else { return }
        write { Task { await suggestions.undo(suggestion.id, in: home, pauses: Self.pauses(context), record: Self.record(context)) } }
    }

    /// Every room's, so one that's paused isn't read as one that's off.
    static func pauses(_ context: ModelContext) -> SuggestionStore.Pauses {
        { RoomLightsEditing.all(in: context).map { RoomLightsEditing.pauses(of: $0) } }
    }

    /// The room's own choices, so a plug counts as what it's shown as here too (F62).
    static func shown(_ context: ModelContext) -> SuggestionStore.Shown {
        { roomID in
            let existing = RoomLightsEditing.find(roomID, in: RoomLightsEditing.all(in: context))
            return (RoomLightsEditing.choices(of: existing), RoomLightsEditing.state(of: existing))
        }
    }

    /// As the builder notes the actions it made (M1).
    static func record(_ context: ModelContext) -> SuggestionStore.RecordActions {
        { triggerID, actionSetID in AutomationSummaries.store(nil, fingerprint: nil, actionSetID: actionSetID, for: triggerID, in: context) }
    }

    /// Side by side where the titles fit, else under each other.
    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions }
            VStack(spacing: 8) { actions }
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var links: some View {
        if suggestion.isOpen, !isWriting, let edit {
            textButton("Open in Editor", action: edit).accessibilityHint("Opens the automation with this filled in")
        }
        textButton("Copy") { UIPasteboard.general.string = suggestion.copyText }
            .accessibilityHint("Copies the facts, the answer and the checks")
    }

    @ViewBuilder private var actions: some View {
        if isWriting {
            ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel(Text("Saving"))
        } else if suggestion.isOpen {
            if let draft = suggestion.draft, draft.cannot == nil {
                PurpleButton(title: Text(draft.makeTitle), isMain: true, isOn: draft.isReady && suggestions?.isBusy != true, action: make)
                    .accessibilityHint(draft.isReady ? Text("Changes your home") : Text(verbatim: draft.whyNotReady ?? ""))
            }
            PurpleButton(title: Text("Dismiss")) { withAnimation(.snappy) { suggestions?.dismiss(suggestion.id) } }
                .accessibilityHint("Removes the suggestion")
        } else {
            if suggestion.outcome?.undo != nil {
                PurpleButton(title: Text("Undo"), isOn: suggestions?.isBusy != true, action: undo).accessibilityHint("Puts your home back as it was")
            }
            PurpleButton(title: Text("Dismiss")) { withAnimation(.snappy) { suggestions?.finish(suggestion.id) } }
                .accessibilityHint("Removes the suggestion, and keeps the change")
        }
    }

    private func textButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(Theme.ai).multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// The day in 24 hours: gold where the light was on in the empty room, with the automations' hours
/// under it.
private struct SuggestionStrip: View {
    let suggestion: Suggestion

    private static let gap: CGFloat = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: Self.gap) {
                ForEach(Array(suggestion.tints.enumerated()), id: \.offset) { _, tint in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(tint > 0 ? Theme.light.opacity(0.15 + 0.85 * tint) : Theme.field)
                        .frame(height: 20)
                }
            }
            ForEach(suggestion.bars) { bar in
                VStack(alignment: .leading, spacing: 2) {
                    GeometryReader { geometry in
                        ForEach(bar.pieces, id: \.self) { piece in
                            Capsule()
                                .fill(bar.isNew ? Theme.ai : Theme.accent)
                                .frame(width: max(3, geometry.size.width * CGFloat(piece.count) / 1440), height: 3)
                                .offset(x: geometry.size.width * CGFloat(piece.lowerBound) / 1440)
                        }
                    }
                    .frame(height: 3)
                    Text(bar.label).foregroundStyle(bar.isNew ? Theme.ai : Theme.accent)
                }
            }
            axis
        }
        .font(.caption2)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("On in the empty room, by hour"))
        .accessibilityValue(Text(verbatim: spoken))
    }

    private var axis: some View {
        HStack(spacing: 0) {
            ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                Text(SuggestionText.time(TimeOfDay(hour: hour % 24, minute: 0)))
                    .fixedSize()
                if hour < 24 { Spacer(minLength: 0) }
            }
        }
        .foregroundStyle(.secondary)
        // It's a scale: past this the five times would run into each other.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// The hours it was on for the longest, then the automations' hours.
    private var spoken: String {
        let busiest = suggestion.hours.enumerated().filter { $0.element > 0 }.sorted { $0.element > $1.element }.prefix(3).sorted { $0.offset < $1.offset }
        let hours = busiest.map { "\(SuggestionText.time(TimeOfDay(hour: $0.offset, minute: 0))), \(UsageText.spoken($0.element))" }
        return ((hours.isEmpty ? [String(localized: "None")] : hours) + suggestion.bars.map { "\($0.label), \($0.spoken)" }).joined(separator: "; ")
    }
}
